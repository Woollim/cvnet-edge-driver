local capabilities = require "st.capabilities"
local config = require "cvnet_config"

local devices = {
  profiles = { light = "cvnet-light", thermostat = "cvnet-thermostat" },
  by_key = {},
  by_source = {},
}

for _, entry in ipairs(config.devices) do
  assert(not devices.by_key[entry.key], "duplicate CVnet child key")
  devices.by_key[entry.key] = entry
  local group = devices.by_source[entry.source] or {}
  group[#group + 1] = entry
  devices.by_source[entry.source] = group
end

function devices.decode(entry, frame)
  local value = frame.data:byte(entry.position)
  if entry.kind == "thermostat" then
    if frame.command ~= config.commands.status or not value then return nil end
    local setpoint = value & 0x7F
    local temperature = frame.data:byte(entry.position + 1)
    if setpoint < 5 or setpoint > 40 or not temperature or temperature > 60 then return nil end
    return { mode = value >= 128 and "heat" or "off", setpoint = setpoint, temperature = temperature }
  end
  if frame.command ~= config.commands.status and frame.command ~= config.commands.light_ack then return nil end
  if value ~= 0 and value ~= 1 then return nil end
  return { switch = value == 1 and "on" or "off" }
end

function devices.emit(child, state)
  if state.mode then
    child:emit_event(capabilities.thermostatMode.thermostatMode(state.mode))
    child:emit_event(capabilities.thermostatHeatingSetpoint.heatingSetpoint({
      value = state.setpoint, unit = "C",
    }))
    child:emit_event(capabilities.temperatureMeasurement.temperature({
      value = state.temperature, unit = "C",
    }))
  else
    child:emit_event(capabilities.switch.switch(state.switch))
  end
end

return devices
