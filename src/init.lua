local Driver = require "st.driver"
local capabilities = require "st.capabilities"
local socket = require "cosock.socket"
local log = require "log"
local config = require "cvnet_config"
local protocol = require "cvnet_protocol"
local devices = require "devices"
local Transport = require "transport"

local BRIDGE_DNI = "cvnet-ew11-bridge"
local runtimes = {}
local provisioning = {}
local discovery_pending_until = 0

local function set_online(device, online)
  if online then device:online() else device:offline() end
end

local function child_key(device)
  return device.parent_assigned_child_key
end

local function ensure_child(driver, bridge, entry)
  local pending = provisioning[bridge.id]
  if not pending then
    pending = {}
    provisioning[bridge.id] = pending
  end
  local now = socket.gettime()
  if pending[entry.key] and now < pending[entry.key] then return end
  -- Registration is asynchronous. Retry on a fresh status if creation is unconfirmed.
  pending[entry.key] = now + 30
  driver:try_create_device({
    type = "EDGE_CHILD",
    label = entry.label,
    profile = devices.profiles[entry.kind],
    manufacturer = "CVnet",
    model = entry.kind,
    parent_device_id = bridge.id,
    parent_assigned_child_key = entry.key,
    vendor_provided_label = entry.label,
  })
end

local function apply_endpoint(driver, bridge)
  local preferences = bridge.preferences or {}
  local host = preferences.ewHost or ""
  local port = tonumber(preferences.ewPort)
  local old = runtimes[bridge.id]
  local enable_light_control = preferences.enableLightControl == true
  local enable_accessory_control = preferences.enableAccessoryControl == true
  if old and old.transport.host == host and old.transport.port == port
      and old.light_control == enable_light_control and old.accessory_control == enable_accessory_control then return end
  if old then old.transport:stop() end
  runtimes[bridge.id] = nil
  set_online(bridge, false)
  for _, entry in pairs(devices.by_key) do
    local child = bridge:get_child_by_parent_assigned_key(entry.key)
    if child then set_online(child, false) end
  end

  local a, b, c, d = host:match("^(%d%d?%d?)%.(%d%d?%d?)%.(%d%d?%d?)%.(%d%d?%d?)$")
  if not a or tonumber(a) > 255 or tonumber(b) > 255 or tonumber(c) > 255 or tonumber(d) > 255
      or not port or port < 1 or port > 65535 or port % 1 ~= 0 then
    log.info("Enter the EW-11 IPv4 address and TCP port in bridge settings")
    return
  end

  local runtime = {
    states = {}, light_control = enable_light_control, accessory_control = enable_accessory_control,
  }
  runtime.transport = Transport.new(config, host, port, {
    connection = function(online)
      if runtimes[bridge.id] ~= runtime then return end
      set_online(bridge, online)
      if not online then
        runtime.states = {}
        for _, entry in pairs(devices.by_key) do
          local child = bridge:get_child_by_parent_assigned_key(entry.key)
          if child then set_online(child, false) end
        end
      end
    end,
    frame = function(frame)
      if runtimes[bridge.id] ~= runtime then return end
      if frame.destination ~= config.controller or frame.command ~= config.commands.status then return end
      for _, entry in pairs(devices.by_source[frame.source] or {}) do
        local state = devices.decode(entry, frame)
        if state then
          local child = bridge:get_child_by_parent_assigned_key(entry.key)
          -- An unused light slot and an installed light that is off may both be zero.
          local unseen_off = entry.inferred and state.switch == "off"
            and not child and not runtime.states[entry.key]
          if not unseen_off then
            local previous = runtime.states[entry.key]
            runtime.states[entry.key] = state
            if state.floor and (not previous or previous.floor ~= state.floor) then
              log.info("CVnet elevator floor: " .. state.floor)
            end
            if child then
              child:online()
              devices.emit(child, state)
            else
              ensure_child(driver, bridge, entry)
            end
            if entry.kind == "light" and entry.selector and enable_light_control then
              local action = config.all_off
              runtime.states[action.key] = {}
              local button = bridge:get_child_by_parent_assigned_key(action.key)
              if button then button:online() else ensure_child(driver, bridge, action) end
            end
          end
        end
      end
    end,
  })
  runtime.transport.transmit = enable_light_control or enable_accessory_control
  runtimes[bridge.id] = runtime
  runtime.transport:start()
end

local function init(driver, device)
  local key = child_key(device)
  if key then
    local bridge = device:get_parent_device()
    local runtime = bridge and runtimes[bridge.id]
    local pending = bridge and provisioning[bridge.id]
    if pending then pending[key] = nil end
    local entry = devices.by_key[key]
    local state = runtime and runtime.states[key]
    if entry and entry.kind == "thermostat" then
      device:emit_event(capabilities.thermostatMode.supportedThermostatModes({ "off", "heat" },
        { visibility = { displayed = false } }))
    end
    set_online(device, state ~= nil)
    if state then
      devices.emit(device, state)
    end
  elseif device.device_network_id == BRIDGE_DNI then
    discovery_pending_until = 0
    apply_endpoint(driver, device)
  end
end

local function removed(_, device)
  local runtime = runtimes[device.id]
  if runtime then runtime.transport:stop() end
  runtimes[device.id] = nil
  provisioning[device.id] = nil
end

local function discover(driver)
  for _, device in ipairs(driver:get_devices()) do
    if device.device_network_id == BRIDGE_DNI then
      return
    end
  end
  local now = socket.gettime()
  if now < discovery_pending_until then return end
  discovery_pending_until = now + 15
  driver:try_create_device({
    type = "LAN",
    device_network_id = BRIDGE_DNI,
    label = "CVnet EW-11 Bridge",
    profile = "cvnet-bridge",
    manufacturer = "CVnet",
    model = "EW-11",
    vendor_provided_label = "CVnet EW-11 Bridge",
  })
end

local function target(device)
  local entry = devices.by_key[child_key(device)]
  local bridge = entry and device:get_parent_device()
  return bridge, entry
end

local function refresh(_, device)
  local bridge, entry = target(device)
  local runtime = bridge and runtimes[bridge.id]
  local state = runtime and runtime.states[entry.key]
  if state then devices.emit(device, state) end
end

local function send(runtime, label, frame, matches)
  frame.data = frame.data .. string.rep("\0", config.frame.payload_size - #frame.data)
  local ok, err = runtime.transport:enqueue({
    label = label,
    bytes = protocol.encode(config.frame, frame),
    retries = config.timing.retries,
    matches = matches,
  })
  if not ok then log.info(("CVnet %s: %s"):format(label, err)) end
end

local function send_to_device(runtime, entry, data, expected_field, expected_value)
  send(runtime, entry.key, {
    destination = entry.source, source = config.controller, command = entry.selector, data = data,
  }, function(frame)
    if frame.source ~= entry.source or frame.destination ~= config.controller then return false end
    local state = devices.decode(entry, frame)
    return state ~= nil and state[expected_field] == expected_value
  end)
end

local function send_light(runtime, entry, turn_on)
  if not runtime.light_control or not entry.selector or not entry.on_value then return end
  local value = turn_on and entry.on_value or 0
  send_to_device(runtime, entry, string.char(value), "switch", turn_on and "on" or "off")
end

local function send_ventilation(runtime, entry, speed)
  if not runtime.accessory_control then return end
  local data = speed > 0 and string.char(1, 1, speed) or "\0"
  send_to_device(runtime, entry, data, "speed", speed)
end

local function switch(turn_on)
  return function(_, device)
    local bridge, entry = target(device)
    local runtime = bridge and runtimes[bridge.id]
    local state = runtime and runtime.states[entry.key]
    if not state then return end
    if entry.kind == "light" then
      send_light(runtime, entry, turn_on)
    elseif entry.kind == "ventilation" then
      send_ventilation(runtime, entry, turn_on and math.max(state.speed, 1) or 0)
    end
  end
end

local function set_level(_, device, command)
  local bridge, entry = target(device)
  local runtime = bridge and runtimes[bridge.id]
  local level = command.args.level
  if not runtime or not runtime.states[entry.key] or entry.kind ~= "ventilation"
      or type(level) ~= "number" or level < 0 or level > 100 then return end
  send_ventilation(runtime, entry, level == 0 and 0 or math.max(1, math.floor(level * 3 / 100 + 0.5)))
end

local function close_valve(_, device)
  local bridge, entry = target(device)
  local runtime = bridge and runtimes[bridge.id]
  if runtime and runtime.accessory_control and runtime.states[entry.key] and entry.kind == "gas" then
    send_to_device(runtime, entry, "\0", "valve", "closed")
  end
end

local function push(_, device)
  local bridge, entry = target(device)
  local runtime = bridge and runtimes[bridge.id]
  if not runtime or not runtime.states[entry.key] then return end
  if entry.kind == "elevator" and runtime.accessory_control then
    -- A call is a pulse. The public mapping defines no reliable acknowledgement.
    local call = config.elevator_call
    send(runtime, entry.key, {
      destination = call.destination, source = call.source, command = call.command, data = call.data,
    })
  elseif entry.kind == "all_off" and runtime.light_control then
    for _, light in ipairs(config.overrides) do
      if light.kind == "light" and runtime.states[light.key] then send_light(runtime, light, false) end
    end
  end
end

local driver = Driver("cvnet-ew11", {
  discovery = discover,
  lifecycle_handlers = { init = init, removed = removed, infoChanged = init },
  capability_handlers = {
    [capabilities.switchLevel.ID] = { [capabilities.switchLevel.commands.setLevel.NAME] = set_level },
    [capabilities.valve.ID] = { [capabilities.valve.commands.close.NAME] = close_valve },
    [capabilities.momentary.ID] = { [capabilities.momentary.commands.push.NAME] = push },
    [capabilities.refresh.ID] = { [capabilities.refresh.commands.refresh.NAME] = refresh },
    [capabilities.switch.ID] = {
      [capabilities.switch.commands.on.NAME] = switch(true),
      [capabilities.switch.commands.off.NAME] = switch(false),
    },
  },
})
driver:run()
