package.path = "src/?.lua;" .. package.path

local clock = 0
local thread
local clients = {}
local noop = function() end
package.preload.log = function() return { debug = noop, info = noop, error = noop } end
package.preload.cosock = function()
  return { spawn = function(worker) thread = worker end }
end
package.preload["cosock.socket"] = function()
  return {
    gettime = function() return clock end,
    tcp = function() return table.remove(clients, 1) end,
    sleep = function(seconds) clock = clock + seconds end,
  }
end

local config = require "cvnet_config"
local protocol = require "cvnet_protocol"
local Transport = require "transport"
local function unhex(hex)
  return (hex:gsub("%s+", ""):gsub("..", function(byte) return string.char(tonumber(byte, 16)) end))
end

local answer = unhex("F7 20 01 21 9F 01 01 00 00 00 00 00 00 E3 AA")
local command = unhex("F7 20 21 01 12 01 00 00 00 00 00 00 00 55 AA")
assert(protocol.encode(config.frame, {
  source = 1, destination = 0x21, command = 0x12, data = "\x01" .. string.rep("\0", 7),
}) == command)
local invalid = 0
local parse = protocol.parser(config.frame, function() invalid = invalid + 1 end)
for i = 1, #answer - 1 do assert(#parse(answer:sub(i, i)) == 0) end
local result = parse(answer:sub(-1) .. command)
assert(#result == 2 and result[1].raw == answer and result[2].destination == 0x21)
local corrupt = answer:sub(1, -3) .. string.char(answer:byte(-2) ~ 1) .. answer:sub(-1)
result = parse("garbage" .. corrupt .. answer)
assert(#result == 1 and result[1].source == 0x21 and invalid == 1)

local function simulate(ack_on)
  clock = 0
  local sent, frames, reads = 0, 0, 0
  local transport = Transport.new(config, "192.0.2.1", 8899, {
    frame = function() frames = frames + 1 end,
    connection = noop,
  })
  transport.connected = true
  local request = {
    label = "test", bytes = "REQUEST", retries = 3,
    matches = function(frame) return frame.source == 0x21 end,
  }
  assert(not transport:enqueue(request))
  transport.transmit = true
  assert(transport:enqueue(request))
  local socket = {
    receive = function()
      reads = reads + 1
      clock = clock + 0.11
      if reads == 65 then return nil, "closed", "" end
      if sent == ack_on and frames == 0 then
        return nil, "timeout", answer
      end
      return nil, "timeout", ""
    end,
    send = function(_, bytes)
      assert(bytes == request.bytes)
      sent = sent + 1
      return #bytes
    end,
  }
  assert(transport:serve(socket) == "closed")
  return sent, frames
end

local sent, frames = simulate(2)
assert(sent == 2 and frames == 1)
sent, frames = simulate(nil)
assert(sent == 4 and frames == 0)

local events, closed = {}, 0
local transport
transport = Transport.new(config, "192.0.2.1", 8899, {
  frame = function(frame)
    assert(frame.source == 0x21)
    transport:stop()
  end,
  connection = function(online) events[#events + 1] = online end,
})
local function mock_client(chunk)
  return {
    settimeout = noop,
    connect = function() return true end,
    receive = function() return nil, "closed", chunk end,
    close = function() closed = closed + 1 end,
  }
end
clients = { mock_client(answer:sub(1, 3)), mock_client(answer) }
transport:start()
thread()
assert(#events == 3 and events[1] and not events[2] and events[3] and closed == 2)
print("PASS: published CVnet command/ACK, ADD, split/merged frames, corruption recovery, transmit gate, retries, timeout cap, reconnect")

-- Exercise the driver lifecycle and frame callback with a simulated hub.
local handlers, callbacks, request
local created, children = {}, {}
local bridge = {
  id = "bridge",
  device_network_id = "cvnet-ew11-bridge",
  preferences = { ewHost = "192.0.2.1", ewPort = 8899 },
  online = noop,
  offline = noop,
  get_child_by_parent_assigned_key = function(_, key) return children[key] end,
}
local driver = {
  run = noop,
  get_devices = function() return { bridge } end,
  try_create_device = function(_, metadata) created[#created + 1] = metadata end,
}
package.preload["st.driver"] = function()
  return function(_, template) handlers = template; return driver end
end
package.preload["st.capabilities"] = function()
  return setmetatable({}, { __index = function(_, capability)
    return {
      ID = capability,
      commands = setmetatable({}, { __index = function(_, name) return { NAME = name } end }),
      switch = function(value) return value end,
    }
  end })
end
package.loaded.transport = {
  new = function(_, host, port, options)
    callbacks = options
    return {
      host = host, port = port, start = noop, stop = noop,
      enqueue = function(self, item)
        if not self.transmit then return nil, "disabled" end
        request = item
        return true
      end,
    }
  end,
}

require "init"
handlers.lifecycle_handlers.init(driver, bridge)
handlers.discovery(driver)
callbacks.connection(true)
assert(#created == 0)
local function status(source, data)
  callbacks.frame({ destination = 1, source = source, command = config.commands.status, data = data })
end
status(0xFF, "\x01")
status(0x21, "\xFF")
assert(#created == 0)
status(0x21, "\xFF\x01")
status(0x21, "\xFF\x00")
assert(#created == 1 and created[1].parent_assigned_child_key == "light-21-2")
assert(created[1].label == "조명 2")
local emitted
local child = {
  id = "child",
  parent_assigned_child_key = "light-21-2",
  get_parent_device = function() return bridge end,
  online = noop,
  offline = noop,
  emit_event = function(_, state) emitted = state end,
}
children["light-21-2"] = child
handlers.lifecycle_handlers.init(driver, child)
assert(emitted == "off")
status(0x21, "\xFF\x01")
assert(#created == 1 and emitted == "on")
print("PASS: frame-driven child discovery, duplicate suppression, cached state, existing child updates")

local on = handlers.capability_handlers.switch.on
on(driver, child)
assert(not request)
bridge.preferences.enableLightControl = true
handlers.lifecycle_handlers.infoChanged(driver, bridge)
on(driver, child)
assert(not request)
status(0x21, "\x00\x00\x01")
on(driver, child)
assert(request and request.bytes == command)
assert(request.matches(parse(answer)[1]))
assert(not request.matches(parse(unhex("F7 20 01 21 9F 01 00 00 00 00 00 00 00 E2 AA"))[1]))
local devices = require "devices"
assert(devices.by_key["light-21-1"].label == "조명 1")
assert(devices.by_key["light-22-2"].label == "조명 10")
assert(devices.by_key["thermostat-4a-1"].label == "보일러 1")
assert(devices.by_key["thermostat-4b-4"].label == "보일러 8")
assert(devices.by_key["light-22-8"].label == "조명 16")
assert(#config.label_overrides.light == 16 and #config.label_overrides.thermostat == 8)
local heating = devices.decode(devices.by_key["thermostat-4a-1"], {
  command = config.commands.status, data = "\x92\x1D",
})
assert(heating.mode == "heat" and heating.setpoint == 18 and heating.temperature == 29)
print("PASS: mapped light opt-in and acknowledgement, heating decode")

local function registrations(key)
  local count = 0
  for _, metadata in ipairs(created) do
    if metadata.parent_assigned_child_key == key then count = count + 1 end
  end
  return count
end

status(0x22, "\x00\x00")
assert(registrations("light-22-2") == 0)
status(0x22, "\x00\x01")
status(0x22, "\x00\x00")
assert(registrations("light-22-2") == 1)
assert(registrations("light-22-1") == 0)
local inferred_child = {
  id = "inferred-child",
  parent_assigned_child_key = "light-22-2",
  get_parent_device = function() return bridge end,
  online = noop,
  offline = function() emitted = "offline" end,
  emit_event = function(_, state) emitted = state end,
}
children["light-22-2"] = inferred_child
handlers.lifecycle_handlers.init(driver, inferred_child)
assert(emitted == "off")
request = nil
on(driver, inferred_child)
assert(not request)
callbacks.connection(false)
assert(emitted == "offline")
status(0x22, "\x00\x00")
assert(emitted == "off" and registrations("light-22-2") == 1)
status(0x4B, "\x00\x00\x92\x1D")
assert(registrations("thermostat-4b-2") == 1)
print("PASS: inferred light and thermostat slots, zero padding, existing child reuse, receive-only inferred lights")

bridge.preferences.enableAccessoryControl = true
handlers.lifecycle_handlers.infoChanged(driver, bridge)
local function endpoint(key)
  return {
    parent_assigned_child_key = key,
    get_parent_device = function() return bridge end,
  }
end
status(0x71, "\x01\x01\x02")
status(0x11, "\x01")
status(0xE1, "\x02\x00\x00\x00\x00\x02" .. "13")
status(0x21, "\x01")
assert(registrations("ventilation") == 1 and registrations("gas") == 1 and registrations("elevator") == 1)
assert(registrations("all-off") == 0)
handlers.capability_handlers.switchLevel.setLevel(driver, endpoint("ventilation"), { args = { level = 67 } })
assert(request.bytes == unhex("F7 20 71 01 11 01 01 02 00 00 00 00 00 A7 AA"))
assert(request.matches(parse(unhex("F7 20 01 71 91 01 01 02 00 00 00 00 00 27 AA"))[1]))
handlers.capability_handlers.valve.close(driver, endpoint("gas"))
assert(request.bytes == unhex("F7 20 11 01 11 00 00 00 00 00 00 00 00 43 AA"))
handlers.capability_handlers.momentary.push(driver, endpoint("elevator"))
assert(request.bytes == unhex("F7 20 01 81 81 02 00 00 00 00 00 00 00 25 AA"))
assert(request.matches == nil)
request = nil
handlers.capability_handlers.momentary.push(driver, endpoint("all-off"))
assert(request == nil)
print("PASS: ventilation speed and ACK, close-only gas, one-shot elevator call, retired all-off ignored")

local off = handlers.capability_handlers.switch.off
status(0x21, "\x01\x01\x01")
status(0x22, "\x01")
local published_lights = {
  { "light-21-1", "F7 20 21 01 11 03 00 00 00 00 00 00 00 56 AA", "F7 20 21 01 11 00 00 00 00 00 00 00 00 53 AA" },
  { "light-21-2", "F7 20 21 01 12 01 00 00 00 00 00 00 00 55 AA", "F7 20 21 01 12 00 00 00 00 00 00 00 00 54 AA" },
  { "light-21-3", "F7 20 21 01 13 01 00 00 00 00 00 00 00 56 AA", "F7 20 21 01 13 00 00 00 00 00 00 00 00 55 AA" },
  { "light-22-1", "F7 20 22 01 11 01 00 00 00 00 00 00 00 55 AA", "F7 20 22 01 11 00 00 00 00 00 00 00 00 54 AA" },
}
for _, example in ipairs(published_lights) do
  on(driver, endpoint(example[1]))
  assert(request.bytes == unhex(example[2]))
  off(driver, endpoint(example[1]))
  assert(request.bytes == unhex(example[3]))
end
print("PASS: four published light circuits, on and off frames")
