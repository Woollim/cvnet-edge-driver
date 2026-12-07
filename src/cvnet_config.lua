-- CSH-5100 installation reference. Confirm the addresses and values on CSH-2120.
return {
  frame = { header = 0xF7, footer = 0xAA, family = 0x20, payload_size = 8 },
  controller = 0x01,
  commands = { status = 0x81, light_ack = 0x9F, accessory_ack = 0x91 },
  elevator_call = { destination = 0x01, source = 0x81, command = 0x81, data = "\x02" },
  timing = {
    connect_timeout = 3,
    read_timeout = 0.10,
    response_timeout = 0.8,
    quiet_time = 0.15,
    retry_delay = 0.35,
    retries = 3,
    reconnect_max = 30,
    queue_limit = 32,
  },
  -- Observed CSH-5100 source addresses and payload slot layouts.
  discovery = {
    { kind = "light", sources = { 0x21, 0x22 }, stride = 1, label = "조명" },
    { kind = "thermostat", sources = { 0x4A, 0x4B }, stride = 2, label = "보일러" },
  },
  -- Labels are ordered by discovery source, then by payload slot.
  label_overrides = {
    light = {
      "조명 1", "조명 2", "조명 3", "조명 4", "조명 5",
      "조명 6", "조명 7", "조명 8", "조명 9", "조명 10",
      "조명 11", "조명 12", "조명 13", "조명 14", "조명 15", "조명 16",
    },
    thermostat = {
      "보일러 1", "보일러 2", "보일러 3", "보일러 4", "보일러 5",
      "보일러 6", "보일러 7", "보일러 8",
    },
  },
  -- Published CSH-5100 light command examples. Off uses a zero payload.
  light_commands = {
    ["light-21-1"] = { selector = 0x11, on_value = 0x03 },
    ["light-21-2"] = { selector = 0x12, on_value = 0x01 },
    ["light-21-3"] = { selector = 0x13, on_value = 0x01 },
    ["light-22-1"] = { selector = 0x11, on_value = 0x01 },
  },
  -- Explicit accessory mappings and optional installation-specific overrides.
  -- Position is one-based within the payload.
  overrides = {
    { key = "ventilation", kind = "ventilation", label = "전열교환기", source = 0x71, position = 1, selector = 0x11 },
    { key = "gas", kind = "gas", label = "가스밸브", source = 0x11, position = 1, selector = 0x11 },
    { key = "elevator", kind = "elevator", label = "엘리베이터 호출", source = 0xE1, position = 7 },
  },
}
