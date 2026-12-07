local cosock = require "cosock"
local socket = require "cosock.socket"
local log = require "log"
local protocol = require "cvnet_protocol"

local Transport = {}
Transport.__index = Transport

function Transport.new(config, host, port, callbacks)
  return setmetatable({
    config = config, host = host, port = port, callbacks = callbacks,
    queue = {}, running = true, connected = false,
  }, Transport)
end

function Transport:enqueue(request)
  if not self.transmit then return nil, "transmission is disabled" end
  if not self.connected then return nil, "EW-11 is disconnected" end
  if #self.queue >= self.config.timing.queue_limit then return nil, "queue is full" end
  self.queue[#self.queue + 1] = request
  return true
end

function Transport:serve(client)
  local timing = self.config.timing
  local parse = protocol.parser(self.config.frame, function(reason, bytes)
    log.debug("CVnet rejected " .. reason .. ": " .. protocol.hex(bytes))
  end)
  local pending
  local last_rx = socket.gettime()

  while self.running do
    local bytes, err, partial = client:receive(4096)
    local now = socket.gettime()
    local chunk = bytes or partial
    if chunk and #chunk > 0 then
      last_rx = now
      log.debug("EW-11 RX: " .. protocol.hex(chunk))
      for _, frame in ipairs(parse(chunk)) do
        log.debug(("CVnet source=%02X destination=%02X command=%02X data=%s"):format(
          frame.source, frame.destination, frame.command, protocol.hex(frame.data)))
        self.callbacks.frame(frame)
        if pending and pending.attempts > 0 and pending.matches(frame) then
          pending = nil
        end
      end
    end
    if err and err ~= "timeout" then return err end
    if not self.running then return "stopped" end

    if pending and pending.deadline and now >= pending.deadline then
      if pending.attempts > pending.retries then
        log.error("CVnet response timed out: " .. pending.label)
        pending = nil
      else
        pending.deadline = nil
        pending.ready_at = now + timing.retry_delay
      end
    end
    if not pending and #self.queue > 0 then
      pending = table.remove(self.queue, 1)
      pending.attempts = 0
      pending.ready_at = now
    end
    if pending and not pending.deadline and now >= pending.ready_at and
        now - last_rx >= timing.quiet_time then
      pending.attempts = pending.attempts + 1
      log.debug(("EW-11 TX attempt %d: %s"):format(pending.attempts, protocol.hex(pending.bytes)))
      local sent, send_error = client:send(pending.bytes)
      if sent ~= #pending.bytes then
        -- A partial write makes the remote frame state uncertain. Reconnect without replay.
        return send_error or "partial TCP write"
      end
      if pending.matches then
        pending.deadline = socket.gettime() + timing.response_timeout
      else
        pending = nil
        last_rx = socket.gettime()
      end
    end
  end
  return "stopped"
end

function Transport:stop()
  self.running = false
  self.connected = false
  self.queue = {}
end

function Transport:start()
  cosock.spawn(function()
    local timing = self.config.timing
    local backoff = 1
    while self.running do
      local client, err = socket.tcp()
      if client then
        client:settimeout(timing.connect_timeout)
        local connected
        connected, err = client:connect(self.host, self.port)
        if connected and self.running then
          client:settimeout(timing.read_timeout)
          log.info(("EW-11 connected to %s:%d"):format(self.host, self.port))
          self.connected = true
          self.callbacks.connection(true)
          local ok, result = pcall(self.serve, self, client)
          err = ok and result or ("session: " .. tostring(result))
          self.connected = false
          self.queue = {}
          backoff = 1
        end
        client:close()
      end
      if self.running then
        self.callbacks.connection(false)
        log.error(("EW-11 disconnected (%s); retry in %ds"):format(tostring(err), backoff))
        socket.sleep(backoff)
        backoff = math.min(backoff * 2, timing.reconnect_max)
      end
    end
  end, "cvnet-ew11")
end

return Transport
