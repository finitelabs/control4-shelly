-- A small HTTP server on the controller that a battery Shelly's webhooks
-- call. It answers only the device's own address, reads the request's query
-- (and a POST's form or JSON body), and hands it on.

local log = require("lib.logging")

--- The most a request may hold before the listener refuses it.
local MAX_REQUEST_BYTES = 4096

--- @class ShellyListener
--- @field port integer The port it listens on, 0 when stopped.
--- @field buffers table<integer, string> Bytes so far per client.
--- @field opts table { allowed: fun(address: string): boolean, onRequest: fun(path: string, params: table<string, string>): boolean, decodeQuery: fun(query: string): table }
local Listener = {}
Listener.__index = Listener

--- @param opts table { allowed, onRequest, decodeQuery }
--- @return ShellyListener listener
function Listener:new(opts)
  return setmetatable({ opts = opts, port = 0, buffers = {} }, self)
end

--- Listen on a port, closing any server the driver had.
--- @param port integer
--- @return boolean ok Whether the controller opened the port.
function Listener:start(port)
  self:stop()
  local ok, err = C4:CreateServer(port, "", false)
  if not ok then
    log:debug("Could not listen on port %d: %s", port, tostring(err))
    return false
  end
  self.port = port
  log:info("Listening for the Shelly's webhooks on port %d", port)
  return true
end

--- Stop listening.
function Listener:stop()
  self.buffers = {}
  if self.port ~= 0 then
    pcall(function()
      C4:DestroyServer()
    end)
  end
  self.port = 0
end

--- @param handle integer
--- @param code integer
--- @param reason string
local function respond(handle, code, reason)
  local response = string.format(
    "HTTP/1.1 %d %s\r\nContent-Type: text/plain\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
    code,
    reason,
    #reason,
    reason
  )
  pcall(function()
    C4:ServerSend(handle, response)
    C4:ServerCloseClient(handle)
  end)
end

--- A client connected or went away.
--- @param handle integer
--- @param status string ONLINE or OFFLINE.
function Listener:connection(handle, status)
  if status ~= "ONLINE" then
    self.buffers[handle] = nil
  end
end

--- Bytes arrived from a client.
--- @param handle integer
--- @param data string
--- @param address string The client's IP address.
function Listener:data(handle, data, address)
  if not self.opts.allowed(tostring(address or "")) then
    self.buffers[handle] = nil
    log:warn("Refused a webhook from %s, which is not the Shelly", tostring(address))
    return respond(handle, 403, "Forbidden")
  end
  local buffer = (self.buffers[handle] or "") .. tostring(data or "")
  self.buffers[handle] = buffer
  if #buffer > MAX_REQUEST_BYTES then
    self.buffers[handle] = nil
    return respond(handle, 413, "Payload Too Large")
  end
  local headerEnd = buffer:find("\r\n\r\n", 1, true)
  if not headerEnd then
    return
  end
  local head = buffer:sub(1, headerEnd - 1)
  local length = tonumber(head:lower():match("\r\ncontent%-length:%s*(%d+)") or "0")
  local body = buffer:sub(headerEnd + 4)
  if #body < length then
    return
  end
  self.buffers[handle] = nil
  local method, target = head:match("^(%u+)%s+(%S+)")
  if method ~= "GET" and method ~= "POST" then
    return respond(handle, 405, "Method Not Allowed")
  end
  local path, query = target:match("^([^?]*)%??(.*)$")
  local params = self.opts.decodeQuery(query)
  if method == "POST" and #body > 0 then
    local fields
    if body:match("^%s*{") then
      local ok, decoded = pcall(JSON.decode, JSON, body)
      fields = ok and type(decoded) == "table" and decoded or {}
    else
      fields = self.opts.decodeQuery(body)
    end
    for name, value in pairs(fields) do
      if type(value) ~= "table" and params[name] == nil then
        params[tostring(name)] = tostring(value)
      end
    end
  end
  if self.opts.onRequest(path, params) then
    return respond(handle, 200, "OK")
  end
  return respond(handle, 404, "Not Found")
end

return Listener
