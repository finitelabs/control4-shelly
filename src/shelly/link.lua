-- The driver's one connection to its Shelly, whichever generation it is: a
-- Gen2+ device over its WebSocket, a Gen1 device over HTTP. The generation is
-- the one the driver knew, or else the device's /shelly tells it, which no
-- device of either generation keeps behind its password. Until it does, the
-- Gen2+ connection tries.
--
-- Everything else the driver asks of the connection, and every field it reads,
-- goes to the one in use.

require("lib.utils")
require("drivers-common-public.global.timer")

local deferred = require("deferred")
local log = require("lib.logging")
local http = require("lib.http")
local JSON = require("JSON")
local Connection = require("shelly.connection")

local STATUS = Connection.STATUS

--- Seconds between tries to read /shelly while the device doesn't answer, doubling up to the cap.
local PROBE_FIRST = 5
local PROBE_CAP = 300

--- @class ShellyLink
--- @field gen2 ShellyConnection
--- @field gen1 ShellyGen1Connection
--- @field active table The connection in use.
--- @field gen integer|nil The generation in use, once known.
local Link = {}

Link.STATUS = STATUS

local methods = {}

Link.__index = function(self, key)
  local method = methods[key]
  if method ~= nil then
    return method
  end
  return rawget(self, "active")[key]
end

--- @param opts table { gen2: ShellyConnection, gen1: ShellyGen1Connection, timerPrefix: string, onStatus: fun(text: string, connected: boolean), onGen?: fun(gen: integer), probe?: fun(host: string): Deferred }
--- @return ShellyLink
function Link.new(opts)
  local instance = {
    gen2 = opts.gen2,
    gen1 = opts.gen1,
    active = opts.gen2,
    gen = nil,
    opts = opts,
    _host = "",
    _password = "",
    _username = "",
    _tlsPort = nil,
    probeDelay = PROBE_FIRST,
    probing = 0,
  }
  instance.probe = opts.probe
    or function(host)
      return http:get("http://" .. host .. "/shelly", nil, { timeout = 5 }):next(function(response)
        local body = response.body
        if type(body) == "string" then
          local ok, decoded = pcall(JSON.decode, JSON, body)
          body = ok and decoded or nil
        end
        return type(body) == "table" and body or {}
      end)
    end
  return setmetatable(instance, Link)
end

--- The generation a /shelly answer tells: Gen2+ gives it, Gen1 gives none.
--- @param shelly table
--- @return integer|nil gen
function Link.genOf(shelly)
  local gen = tointeger(Select(shelly, "gen"))
  if gen then
    return gen
  end
  return type(Select(shelly, "type")) == "string" and 1 or nil
end

--- @private
function methods:_use(gen)
  local next = gen == 1 and self.gen1 or self.gen2
  if next ~= self.active then
    self.active:stop()
  end
  self.gen = gen
  self.active = next
  if gen == 1 then
    self.gen1:configure(self._host, self._password, self._username)
  else
    self.gen2:configure(self._host, self._password, self._tlsPort)
  end
end

--- @private
--- Ask the device its generation, while the Gen2+ connection tries meanwhile. A Gen1 answer moves the driver to Gen1;
--- no answer asks again later, until the device answers either way or the Gen2+ connection gets through.
function methods:_probe()
  self.probing = self.probing + 1
  local probing = self.probing
  local function retry()
    if probing ~= self.probing or self.gen2:isConnected() then
      return
    end
    local wait = self.probeDelay
    self.probeDelay = math.min(self.probeDelay * 2, PROBE_CAP)
    SetTimer(self.opts.timerPrefix .. "Probe", wait * ONE_SECOND, function()
      self:_probe()
    end)
  end
  local ok, asked = pcall(self.probe, self._host)
  if not ok or not asked then
    log:debug("Could not ask %s its generation: %s", self._host, tostring(asked))
    retry()
    return
  end
  asked:next(function(shelly)
    if probing ~= self.probing then
      return
    end
    local gen = Link.genOf(shelly)
    if not gen then
      retry()
      return
    end
    log:info("%s is a Gen%d Shelly", self._host, gen)
    if self.opts.onGen then
      self.opts.onGen(gen)
    end
    if gen == 1 then
      self:_use(1)
    else
      self.gen = gen
    end
  end, function(err)
    if probing == self.probing then
      log:debug("No answer from %s to /shelly: %s", self._host, tostring(Select(err, "error") or err))
      retry()
    end
  end)
end

--- Point the connection at a device and connect.
--- @param host string
--- @param password string
--- @param tlsPort? integer For a Gen2+ unit that takes only encrypted connections.
--- @param gen? integer The device's generation, when known.
--- @param username? string A Gen1 device's login name.
function methods:configure(host, password, tlsPort, gen, username)
  self._host = host or ""
  self._password = password or ""
  self._tlsPort = tlsPort
  self._username = username or ""
  self.probeDelay = PROBE_FIRST
  self:_cancelProbe()
  self:_use(gen == 1 and 1 or 2)
  if not IsEmpty(self._host) and gen ~= 1 and gen ~= 2 then
    self.gen = nil
    self:_probe()
  end
end

--- @private
function methods:_cancelProbe()
  self.probing = self.probing + 1
  CancelTimer(self.opts.timerPrefix .. "Probe")
end

function methods:stop()
  self:_cancelProbe()
  self.active:stop()
end

function methods:connect()
  self.active:connect()
end

function methods:refresh()
  self.active:refresh()
end

--- @return boolean
function methods:isConnected()
  return self.active:isConnected()
end

--- @return Deferred
function methods:call(method, params)
  if not self.active then
    return deferred.new():reject({ code = -1, message = "not connected" })
  end
  return self.active:call(method, params)
end

function methods:reloadConfig()
  self.active:reloadConfig()
end

function methods:setSleepy(sleepy)
  self.active:setSleepy(sleepy)
end

function methods:wake()
  self.active:wake()
end

function methods:apply(method, params)
  self.active:apply(method, params)
end

return Link
