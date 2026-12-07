local protocol = {}

function protocol.hex(bytes)
  return (bytes:gsub(".", function(byte)
    return ("%02X "):format(byte:byte())
  end):gsub(" $", ""))
end

local function checksum(body)
  local value = 0
  for i = 1, #body do value = value + body:byte(i) end
  return value % 256
end

function protocol.encode(format, frame)
  assert(#frame.data == format.payload_size, "incorrect CVnet payload size")
  local body = string.char(format.family, frame.destination, frame.source, frame.command) .. frame.data
  return string.char(format.header) .. body .. string.char(checksum(body), format.footer)
end

function protocol.parser(format, on_invalid)
  local buffer = ""
  local marker = string.char(format.header)
  local size = format.payload_size + 7
  return function(chunk)
    buffer = buffer .. chunk
    local frames = {}
    while #buffer > 0 do
      local start = buffer:find(marker, 1, true)
      if not start then
        buffer = ""
        break
      end
      buffer = buffer:sub(start)
      if #buffer < 2 then break end
      if buffer:byte(2) ~= format.family then
        buffer = buffer:sub(2)
      elseif #buffer < size then
        break
      else
        local raw = buffer:sub(1, size)
        if raw:byte(size) == format.footer and raw:byte(size - 1) == checksum(raw:sub(2, size - 2)) then
          frames[#frames + 1] = {
            raw = raw, destination = raw:byte(3), source = raw:byte(4),
            command = raw:byte(5), data = raw:sub(6, size - 2),
          }
          buffer = buffer:sub(size + 1)
        else
          if on_invalid then on_invalid("checksum/footer", raw) end
          buffer = buffer:sub(2)
        end
      end
    end
    return frames
  end
end

return protocol
