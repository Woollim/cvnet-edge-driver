local capabilities = require "st.capabilities"
local config = require "cvnet_config"

local devices = {
  profiles = { light = "cvnet-light", thermostat = "cvnet-thermostat" },
  by_key = {},
  by_source = {},
}

local function add(entry)
  assert(not devices.by_key[entry.key], "duplicate CVnet child key")
  local group = devices.by_source[entry.source] or {}
  assert(not group[entry.position], "duplicate CVnet payload position")
  devices.by_key[entry.key] = entry
  devices.by_source[entry.source] = group
  group[entry.position] = entry
end

for _, entry in ipairs(config.overrides) do add(entry) end
for _, rule in ipairs(config.discovery) do
  for _, source in ipairs(rule.sources) do
    for position = 1, config.frame.payload_size - rule.stride + 1, rule.stride do
      local group = devices.by_source[source]
      if not group or not group[position] then
        local circuit = (position - 1) // rule.stride + 1
        add({
          key = ("%s-%02x-%d"):format(rule.kind, source, circuit),
          kind = rule.kind,
          label = ("%s %02X-%d"):format(rule.label, source, circuit),
          source = source,
          position = position,
          inferred = true,
        })
      end
    end
  end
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
