-- A small HTTP server on the controller that a battery Shelly's webhooks
-- call. It reads the request's query (and a POST's form or JSON body), answers
-- only a request that carries the driver's key, and hands it on. It can listen
-- on more than one port, so webhooks the device still points at an old port
-- reach the driver until they are moved.

local JSON = require("JSON")
local log = require("lib.logging")

--- The most a request may hold before the listener refuses it.
local MAX_REQUEST_BYTES = 4096

--- @class ShellyListenerOpts
--- @field allowed fun(params: table<string, string>): boolean Whether a request with this query may be taken.
--- @field onRequest fun(path: string, params: table<string, string>, address: string): boolean Takes a request; false for a path it doesn't know.
--- @field decodeQuery fun(query: string): table<string, string>

--- @class ShellyListener
--- @field port integer The port the webhooks should call, 0 when there is none.
--- @field ports table<integer, boolean> Every port it listens on.
--- @field online table<integer, boolean> The ports the controller said listen.
--- @field buffers table<integer, string> Bytes so far per client.
--- @field opts ShellyListenerOpts
local Listener = {}
Listener.__index = Listener

--- Create a listener; no port opens before open() or start().
--- @param opts ShellyListenerOpts
--- @return ShellyListener listener
function Listener:new(opts)
  return setmetatable({ opts = opts, port = 0, ports = {}, online = {}, buffers = {} }, self)
end

--- Listen on a port as well as any already open.
--- @param port integer
--- @return boolean ok Whether the port is open.
function Listener:open(port)
  if self.ports[port] then
    return true
  end
  local ok, err = C4:CreateServer(port, "", false)
  if not ok then
    log:debug("Could not listen on port %d: %s", port, tostring(err))
    return false
  end
  self.ports[port] = true
  log:info("Listening for the Shelly's webhooks on port %d", port)
  return true
end

--- Listen on the port the webhooks should call, keeping any other open.
--- @param port integer
--- @return boolean ok Whether the port is open.
function Listener:start(port)
  if not self:open(port) then
    return false
  end
  self.port = port
  return true
end

--- Stop listening on one port.
--- @param port integer
function Listener:close(port)
  if not self.ports[port] then
    return
  end
  self.ports[port] = nil
  self.online[port] = nil
  if self.port == port then
    self.port = 0
  end
  pcall(function()
    C4:DestroyServer(port)
  end)
  log:info("Stopped listening on port %d", port)
end

--- The controller said a port listens.
--- @param port integer
--- @return boolean ours Whether the listener has the port open.
function Listener:confirm(port)
  if not self.ports[port] then
    return false
  end
  self.online[port] = true
  return true
end

--- The open ports the controller has yet to say listen, in order.
--- @return integer[] ports
function Listener:unconfirmed()
  local ports = {}
  for port in pairs(self.ports) do
    if not self.online[port] then
      ports[#ports + 1] = port
    end
  end
  table.sort(ports)
  return ports
end

--- Stop listening on every port.
function Listener:stop()
  self.buffers = {}
  for port in pairs(self.ports) do
    self:close(port)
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
  address = tostring(address or "")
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
  if not self.opts.allowed(params) then
    log:warn("Refused a request from %s without the driver's key", address)
    return respond(handle, 403, "Forbidden")
  end
  if self.opts.onRequest(path, params, address) then
    return respond(handle, 200, "OK")
  end
  return respond(handle, 404, "Not Found")
end

return Listener
