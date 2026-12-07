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
  if old and old.transport.host == host and old.transport.port == port
      and old.transport.transmit == enable_light_control then return end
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

  local runtime = { states = {} }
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
            runtime.states[entry.key] = state
            if child then
              child:online()
              devices.emit(child, state)
            else
              ensure_child(driver, bridge, entry)
            end
          end
        end
      end
    end,
  })
  runtime.transport.transmit = enable_light_control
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

local function switch(turn_on)
  return function(_, device)
    local bridge, entry = target(device)
    if not bridge or entry.kind ~= "light" then return end
    if not entry.selector or not entry.on_value then
      log.info("CVnet light command mapping is unavailable: " .. entry.key)
      return
    end
    local runtime = runtimes[bridge.id]
    if not runtime or not runtime.states[entry.key] then
      log.info("CVnet light command requires a live status frame: " .. entry.key)
      return
    end
    local expected = turn_on and "on" or "off"
    local data = string.char(turn_on and entry.on_value or 0) .. string.rep("\0", config.frame.payload_size - 1)
    local ok, err = runtime.transport:enqueue({
      label = entry.key,
      bytes = protocol.encode(config.frame, {
        destination = entry.source, source = config.controller, command = entry.selector, data = data,
      }),
      retries = config.timing.retries,
      matches = function(frame)
        if frame.source ~= entry.source or frame.destination ~= config.controller then return false end
        local state = devices.decode(entry, frame)
        return state ~= nil and state.switch == expected
      end,
    })
    if not ok then log.info(("CVnet %s: %s"):format(entry.key, err)) end
  end
end

local driver = Driver("cvnet-ew11", {
  discovery = discover,
  lifecycle_handlers = { init = init, removed = removed, infoChanged = init },
  capability_handlers = {
    [capabilities.refresh.ID] = { [capabilities.refresh.commands.refresh.NAME] = refresh },
    [capabilities.switch.ID] = {
      [capabilities.switch.commands.on.NAME] = switch(true),
      [capabilities.switch.commands.off.NAME] = switch(false),
    },
  },
})
driver:run()
