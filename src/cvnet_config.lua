-- CSH-5100 installation reference. Confirm the addresses and values on CSH-2120.
return {
  frame = { header = 0xF7, footer = 0xAA, family = 0x20, payload_size = 8 },
  controller = 0x01,
  commands = { status = 0x81, light_ack = 0x9F, accessory_ack = 0x91 },
  all_off = { key = "all-off", kind = "all_off", label = "제어 가능한 조명 일괄소등" },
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
  -- Existing child identities and published command mappings.
  -- Position is one-based within the payload.
  overrides = {
    { key = "ventilation", kind = "ventilation", label = "전열교환기", source = 0x71, position = 1, selector = 0x11 },
    { key = "gas-1", kind = "gas", label = "가스밸브 잠금", source = 0x11, position = 1, selector = 0x11 },
    { key = "elevator", kind = "elevator", label = "엘리베이터 호출", source = 0xE1, position = 7 },
    { key = "light-1", kind = "light", label = "거실 조명 1", source = 0x21, position = 1, selector = 0x11, on_value = 0x03 },
    { key = "light-2", kind = "light", label = "거실 조명 2", source = 0x21, position = 2, selector = 0x12, on_value = 0x01 },
    { key = "light-3", kind = "light", label = "거실 복도 조명", source = 0x21, position = 3, selector = 0x13, on_value = 0x01 },
    { key = "light-bedroom", kind = "light", label = "안방 조명", source = 0x22, position = 1, selector = 0x11, on_value = 0x01 },
    { key = "thermostat-1", kind = "thermostat", label = "거실 보일러", source = 0x4A, position = 1 },
    { key = "thermostat-bedroom", kind = "thermostat", label = "안방 보일러", source = 0x4A, position = 3 },
    { key = "thermostat-room", kind = "thermostat", label = "방 보일러", source = 0x4A, position = 5 },
    { key = "thermostat-study", kind = "thermostat", label = "서재 보일러", source = 0x4A, position = 7 },
    { key = "thermostat-dressing", kind = "thermostat", label = "드레스룸 보일러", source = 0x4B, position = 1 },
  },
}
