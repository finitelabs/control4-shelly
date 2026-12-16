-- The driver's one connection to its Shelly, whichever generation it is: a
-- Gen2+ device over its WebSocket, a Gen1 device over HTTP. The generation is
-- the one the driver knew, or else the device's /shelly tells it, which no
-- device of either generation keeps behind its password. Until it does, the
-- Gen2+ connection tries. A /shelly answer from another device than the driver's
-- changes nothing: the connection stays the one for the driver's, which may wake
-- at the address next. Until the driver first reaches a device at a new
-- address, it asks every second for a while, then less often, and connects the
-- moment the device answers, so a sleeping device is caught while it is awake.
-- After Refresh Device it asks a sleeping device it reached before the same way
-- for that while, until the device is set to call the driver again.
--
-- Everything else the driver asks of the connection, and every field it reads,
-- goes to the one in use.

require("lib.utils")
require("drivers-common-public.global.timer")

local log = require("lib.logging")
--#ifdef DRIVERCENTRAL
local diagnostics = require("lib.diagnostics")
--#endif
local http = require("lib.http")
local JSON = require("JSON")
local persist = require("lib.persist")
local Connection = require("shelly.connection")

local STATUS = Connection.STATUS

--- Seconds between tries to read /shelly while the device doesn't answer, doubling up to the cap.
local PROBE_FIRST_S = 5
local PROBE_CAP_S = 300
--- How long the generation probe waits for /shelly, in seconds.
local PROBE_TIMEOUT_S = 5
--- Until the driver first reaches a device at a new address, and after Refresh Device on a sleeping one, it asks this
--- often, in seconds, as a sleeping device answers only in the 2-3 s it is awake after an open, a press or its timer.
local FIRST_PROBE_S = 1
local FIRST_PROBE_TIMEOUT_S = 3
--- For this long after the address is set or Refresh Device is run, in seconds. A device never reached is then asked
--- after PROBE_FIRST_S, doubling; a sleeping one reached before no more, as it calls the driver.
local FIRST_CONTACT_S = 600
--- Persist key for the address the driver last reached its device at.
local REACHED_PERSIST_KEY = "ShellyReachedHost"

--- @class ShellyLink
--- @field gen2 ShellyConnection
--- @field gen1 ShellyGen1Connection
--- @field active table The connection in use.
--- @field gen integer|nil The generation in use, once known.
--- @field firstUntil number|nil When asking fast ends, in ms; nil once the device connects.
--- @field refreshUntil number|nil When asking fast after the last Refresh Device ends, in ms: until then a device that
---   sleeps before it is set to call the driver is asked fast again.
--- @field reached boolean Whether the driver has reached the device at this address.
--- @field lastStatus string|nil The last status of the connection in use.
--- @field opts table The connections, callbacks and settings the link was created with.
--- @field probe fun(host: string, timeout: number): Deferred Asks the device its generation, with its /shelly.
--- @field probeDelay integer Seconds before it is next asked, once the fast asking is over.
--- @field probing integer Counts the times it was asked, so an answer to an earlier one is ignored.
--- @field failures integer Failed connects in a row of the connection in use.
--- @field _host string The address last configured, or "" for none.
--- @field _password string The device password, or "" for none.
--- @field _username string A Gen1 device's login name, or "" for the default.
--- @field _tlsPort integer|nil The port of a Gen2+ unit that takes only encrypted connections.
local Link = {}

Link.STATUS = STATUS

--- Failed connects in a row of the saved generation's connection before the device is asked its generation again.
Link.FAILURES_BEFORE_PROBE = 3

local methods = {}

Link.__index = function(self, key)
  local method = methods[key]
  if method ~= nil then
    return method
  end
  return rawget(self, "active")[key]
end

--- accepts gets a /shelly answer and says whether the device is the driver's; it stops the link to one that isn't.
--- calls says whether a sleeping device was ever set to call the driver, and pending whether it waits to be set again.
--- @param opts table { gen2: ShellyConnection, gen1: ShellyGen1Connection, timerPrefix: string, onStatus: fun(text: string, connected: boolean), accepts?: fun(shelly: table): boolean, calls?: fun(): boolean, pending?: fun(): boolean, onGen?: fun(gen: integer), probe?: fun(host: string, timeout: number): Deferred }
--- @return ShellyLink link
function Link:new(opts)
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
    probeDelay = PROBE_FIRST_S,
    probing = 0,
    failures = 0,
    reached = false,
  }
  instance.probe = opts.probe
    or function(host, timeout)
      -- One that takes only encrypted connections sends it on to its own certificate. No login goes with it.
      local options = { timeout = timeout, ssl_verify_peer = false, ssl_verify_host = false }
      return http:get("http://" .. host .. "/shelly", nil, options):next(function(response)
        local body = response.body
        if type(body) == "string" then
          local ok, decoded = pcall(JSON.decode, JSON, body)
          body = ok and decoded or nil
        end
        return type(body) == "table" and body or {}
      end)
    end
  setmetatable(instance, self)
  for _, conn in ipairs({ opts.gen2, opts.gen1 }) do
    local connOpts = rawget(conn, "opts")
    if type(connOpts) == "table" and connOpts.onStatus then
      local inner = connOpts.onStatus
      connOpts.onStatus = function(text, connected)
        instance:_watch(conn, tostring(text))
        inner(text, connected)
      end
    end
  end
  opts.gen1.onRefused = function()
    instance:_probe("refused")
  end
  return instance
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
--- Whether the connection in use is only waiting for the device: not connected, and not stopped at a login.
--- @return boolean
function methods:_waiting()
  local text = self.lastStatus
  return text == nil or text == STATUS.CONNECTING or text == STATUS.SLEEPING or text:find("^Offline") ~= nil
end

--- @private
--- Whether the driver asks the device fast now, as for its first contact.
--- @return boolean
function methods:_firstContact()
  return self.firstUntil ~= nil and C4:GetTime() < self.firstUntil
end

--- @private
--- Ask the device its generation, and move to the connection for it.
--- @param why string "unknown": the Gen2+ connection tries meanwhile, and no answer asks again until it gets through.
---   "failing": the connection for the saved generation keeps failing; no answer leaves it to keep trying.
---   "refused": the Gen1 connection found no Gen1 device; no answer asks again, as nothing else tries.
function methods:_probe(why)
  self.probing = self.probing + 1
  local probing = self.probing
  local first = why ~= "failing" and self:_firstContact()
  local function retry()
    if probing ~= self.probing or why == "failing" or self.active:isConnected() then
      return
    end
    if (self:_firstContact() or self.gen ~= nil) and not self:_waiting() then
      -- A password or a lockout stops it; a new password configures the link again.
      return
    end
    if
      not self:_firstContact()
      and why == "unknown"
      and self.gen ~= nil
      and (self.reached or not self.active.sleepy)
    then
      -- The device answered, and its connection keeps trying on its own; a sleeping one's doesn't.
      return
    end
    local wait = FIRST_PROBE_S
    if not self:_firstContact() then
      wait = self.probeDelay
      self.probeDelay = math.min(self.probeDelay * 2, PROBE_CAP_S)
    end
    if why == "refused" then
      -- Nothing else tells that the device isn't there: no connection is trying.
      self.opts.onStatus(string.format(STATUS.OFFLINE, wait), false)
    end
    SetTimer(self.opts.timerPrefix .. "Probe", wait * ONE_SECOND, function()
      self:_probe(why)
    end)
  end
  local ok, asked = pcall(self.probe, self._host, first and FIRST_PROBE_TIMEOUT_S or PROBE_TIMEOUT_S)
  if not ok then
    -- The probe never raises on what a device answers, so this is a driver bug.
    --#ifdef DRIVERCENTRAL
    diagnostics:captureError(tostring(asked), nil, "Shelly.Link.Probe")
    --#endif
  end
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
    self.probeDelay = PROBE_FIRST_S
    if self.opts.accepts and not self.opts.accepts(shelly) then
      return
    end
    if self.opts.onGen then
      self.opts.onGen(gen)
    end
    local wanted = gen == 1 and self.gen1 or self.gen2
    if wanted ~= self.active or why == "refused" then
      self:_use(gen == 1 and 1 or 2)
    elseif why ~= "failing" and self:_waiting() and self.lastStatus ~= STATUS.CONNECTING then
      -- It answered, so it is awake now: connect before it sleeps instead of at the connection's next retry.
      self.active:connect()
    end
    self.gen = gen
    if why ~= "failing" and (first or not self.reached) then
      -- Until the connection gets through, as a device that sleeps again in the meantime fails it. The connection
      -- for this generation is in use now, so a later answer only connects it.
      why = "unknown"
      retry()
    end
  end, function(err)
    if probing == self.probing then
      log:debug("No answer from %s to /shelly: %s", self._host, tostring(Select(err, "error") or err))
      retry()
    end
  end)
end

--- @private
--- A connection's status: the one in use failing FAILURES_BEFORE_PROBE times in a row asks the device its generation
--- again, as another device may answer at the address now.
--- @param conn table
--- @param text string
function methods:_watch(conn, text)
  if conn ~= self.active then
    return
  end
  self.lastStatus = text
  if text == STATUS.CONNECTED then
    self.failures = 0
    self.firstUntil = nil
    self.gen = self.gen or (conn == self.gen1 and 1 or 2)
    self:_cancelProbe()
    if not self.reached then
      self.reached = true
      persist:set(REACHED_PERSIST_KEY, self._host)
    end
  elseif text == STATUS.SLEEPING and self.reached and self.opts.calls and not self.opts.calls() then
    -- It slept before it was set to call the driver as it wakes, so only asking finds its next wake.
    self.reached = false
    self:forget()
    self:_firstContactNow()
  elseif text == STATUS.SLEEPING and self.refreshUntil and not self.firstUntil then
    if C4:GetTime() < self.refreshUntil and self.opts.pending and self.opts.pending() then
      -- The wake ended before it was set again, which Refresh Device was run for.
      self:_firstContactNow(self.refreshUntil)
    else
      self.refreshUntil = nil
    end
  elseif text:find("^Offline") and not self:_firstContact() then
    -- During first contact the device is asked fast anyway, and a sleeping one fails every connect between wakes.
    self.failures = self.failures + 1
    if self.failures >= Link.FAILURES_BEFORE_PROBE then
      self.failures = 0
      self:_probe("failing")
    end
  end
end

--- The address set next may be another Shelly's, even where the driver reached one before: it is asked fast again.
function methods:forget()
  persist:delete(REACHED_PERSIST_KEY)
end

--- Point the connection at a device and connect.
--- @param host string
--- @param password string
--- @param tlsPort? integer For a Gen2+ unit that takes only encrypted connections.
--- @param gen? integer The device's generation, when known.
--- @param username? string A Gen1 device's login name.
--- @param ask? boolean Whether to ask who answers too, as another device did last. One of another generation would only
---   fail the connection.
function methods:configure(host, password, tlsPort, gen, username, ask)
  -- A new password or username doesn't end what Refresh Device was run for.
  local same = host == self._host
  local refreshUntil, asking = same and self.refreshUntil or nil, same and self:_firstContact()
  self._host = host or ""
  self._password = password or ""
  self._tlsPort = tlsPort
  self._username = username or ""
  self.probeDelay = PROBE_FIRST_S
  self.failures = 0
  self.firstUntil, self.refreshUntil = nil, refreshUntil
  -- The generation is saved when the device first answers, which may be before the driver gets through to it.
  self.reached = not IsEmpty(self._host) and persist:get(REACHED_PERSIST_KEY) == self._host
  self.lastStatus = nil
  self:_cancelProbe()
  self:_use(gen == 1 and 1 or 2)
  if IsEmpty(self._host) then
    return
  end
  if gen ~= 1 and gen ~= 2 then
    self.gen = nil
  end
  if not self.reached then
    self:_firstContactNow()
  elseif asking and refreshUntil then
    self:_firstContactNow(refreshUntil)
  elseif self.gen == nil or (ask and gen ~= 1) then
    -- The Gen1 connection asks on its own, before anything else.
    self:_probe("unknown")
  end
end

--- @private
--- Ask the device fast from now.
--- @param ends? number When that ends, in ms; FIRST_CONTACT_S from now when not given.
function methods:_firstContactNow(ends)
  local now = C4:GetTime()
  self.firstUntil = ends or now + FIRST_CONTACT_S * 1000
  self.probeDelay = PROBE_FIRST_S
  local minutes = math.ceil((self.firstUntil - now) / ONE_MINUTE)
  log:info("Asking %s every %d s for %d minutes until it answers", self._host, FIRST_PROBE_S, minutes)
  self:_cancelProbe()
  self:_probe("unknown")
end

--- The device may be awake now: one that is to be asked its generation again later is asked now.
function methods:askAgain()
  local timer = self.opts.timerPrefix .. "Probe"
  if Timer[timer] then
    CancelTimer(timer)
    self:_probe("unknown")
  end
end

--- @private
function methods:_cancelProbe()
  self.probing = self.probing + 1
  CancelTimer(self.opts.timerPrefix .. "Probe")
end

--- Stop asking the device its generation and stop the connection in use.
function methods:stop()
  self:_cancelProbe()
  self.active:stop()
end

--- Connect to the device again now.
function methods:connect()
  self.active:connect()
end

--- Read the device again. One not yet reached at this address, or one asleep, is asked fast again, as it may be about
--- to wake.
function methods:refresh()
  self.active:refresh()
  local asleep = self.active.sleepy and not self.active:isConnected()
  if (asleep or not self.reached) and not IsEmpty(self._host) then
    self:_firstContactNow()
    self.refreshUntil = self.firstUntil
  end
end

--- Whether the connection in use, of either generation, is connected.
--- @return boolean connected
function methods:isConnected()
  return self.active:isConnected()
end

--- Call a method on the device over the connection in use.
--- @param method string The method, such as Switch.Set.
--- @param params? table The method's params.
--- @return Deferred result Resolves with the result, rejects with an RpcError; code -1 while there is no connection.
function methods:call(method, params)
  return self.active:call(method, params)
end

--- Read the device's settings again, as after it reports a change to them.
function methods:reloadConfig()
  self.active:reloadConfig()
end

--- Read the device's dynamic components again, when the connection in use has them.
function methods:loadComponents()
  local active = self.active
  if active.loadComponents then
    active:loadComponents()
  end
end

--- Whether the device sleeps, told to both connections: it may be known before its generation is.
--- @param sleepy boolean
function methods:setSleepy(sleepy)
  self.gen2:setSleepy(sleepy)
  self.gen1:setSleepy(sleepy)
end

--- Set a sleeping device's reports its own way, when the connection in use has one.
--- @return Deferred|nil done Nil when the device takes webhooks instead.
function methods:setUpReports()
  local active = self.active
  return active.setUpReports and active:setUpReports() or nil
end

--- The device woke: connect, unless a connection is open or under way.
function methods:wake()
  self.active:wake()
end

--- Apply a report that arrived another way, as if the device had sent it on its connection.
--- @param method string NotifyStatus or NotifyEvent.
--- @param params table The notification's params.
function methods:apply(method, params)
  self.active:apply(method, params)
end

return Link
