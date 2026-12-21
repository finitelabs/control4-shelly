-- A Gen1 Shelly over HTTP, kept in the same shape as the Gen2 connection, so the
-- rest of the driver reads it the same way: info, config and status by
-- component key, and onSync, onChange, onEvent and onLost as the device changes.
--
-- A Gen1 device keeps no connection open. The driver hears of changes three
-- ways, and reads /status again on each:
--   * CoIoT: the device sends a datagram to its peer on every change, or
--     multicasts it when it has none. The driver sets itself as the peer only
--     when asked to; the device takes a new peer when it next restarts.
--   * Action URLs: when no CoIoT datagram arrives, the driver puts its own URL
--     in each button and output action that has none. An action an installer
--     set is left as it is.
--   * A poll, as a safety net, and every second while a cover moves.
--
-- A battery device sleeps, and answers only while awake. The driver sets its
-- own URL, which names the action, in each action the device reports on, beside
-- anyone else's, and takes what each call brings: the readings the device adds
-- to the report URL's query, the state an open or close action stands for, a
-- press. A call also reads the device while it is still awake. A read that finds
-- it asleep shows Sleeping, and the driver waits for its next call.

require("lib.utils")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

local deferred = require("deferred")
local JSON = require("JSON")
local log = require("lib.logging")
local http = require("lib.http")
local persist = require("lib.persist")
local Gen1 = require("shelly.gen1")
local Connection = require("shelly.connection")
local Wake = require("shelly.wake")

local STATUS = Connection.STATUS

--- Persist key for the CoIoT peer a sleeping device is to take at its next wake: { peer, mac }, so only that device takes it.
local PENDING_PEER_PERSIST_KEY = "ShellyGen1PendingPeer"

--- @param mac any
--- @return string
local function macKey(mac)
  return (tostring(mac or ""):upper():gsub("[:%-]", ""))
end

--- Seconds between reconnects, doubling up to the cap.
local RECONNECT_FIRST_S = 5
local RECONNECT_CAP_S = 300

--- How long a request may take, in seconds.
local REQUEST_TIMEOUT_S = 10

--- The calls that write to a component, with the kind of component. Of one component's, one is on its way at a time:
--- each goes out on a connection of its own, so two sent together may arrive in either order.
local WRITES = {
  ["Switch.Set"] = "switch",
  ["Switch.Toggle"] = "switch",
  ["Light.Set"] = "light",
  ["RGBW.Set"] = "light",
  ["CCT.Set"] = "light",
  ["Cover.Open"] = "cover",
  ["Cover.Close"] = "cover",
  ["Cover.GoToPosition"] = "cover",
  ["Cover.Stop"] = "cover",
  ["Valve.Open"] = "valve",
  ["Valve.Close"] = "valve",
}

--- @class ShellyGen1Write A write that waits for the one before it to end.
--- @field method string
--- @field params table
--- @field d Deferred Its caller's answer.

--- @class ShellyGen1Slot A component with a write on its way.
--- @field out integer The writes on their way: more than one only once a cover was told to stop during another.
--- @field held ShellyGen1Write[] The writes that wait, in order.
--- @field wrote boolean Whether the device took one since its status was last read.

--- @class ShellyGen1Connection
--- @field host string
--- @field username string The device's login name.
--- @field passwordText string The device password, or "" for none.
--- @field info table|nil
--- @field config table
--- @field status table<string, table>
--- @field connected boolean
--- @field tlsPort nil Gen1 has no encrypted connection.
--- @field opts table
--- @field timerPrefix string The prefix for this connection's timer names.
--- @field get fun(url: string, headers: table): Deferred Reads a URL on the device.
--- @field raw table|nil /status as last read.
--- @field settings table /settings as last read.
--- @field shelly table /shelly as last read.
--- @field generation integer Counts connects, so answers to an earlier one are ignored.
--- @field delay integer Seconds before the next reconnect.
--- @field reading boolean Whether a read of /status is under way.
--- @field readAgain boolean Whether a read was asked for while one ran, so it is read once more.
--- @field readFailures integer Reads of /status that failed in a row.
--- @field coiotPayload string|nil The CoIoT payload last taken, so the same one again isn't read twice.
--- @field coiotHeard boolean Whether a CoIoT datagram has come since the device connected.
--- @field onRefused fun()|nil Called when /shelly gives no Gen1 answer, so the device's generation is asked again.
--- @field knownHost string|nil The address the device last answered at, whose /shelly and /settings are kept.
--- @field sleepy boolean Whether the device sleeps between reports, so one that doesn't answer is asleep.
--- @field held boolean Whether the device refused the login, so only a new login or a refresh asks it again.
--- @field waking boolean Whether a sleeping device that said it woke is being read.
--- @field pressExpected table<integer, integer> By input, the press count up to which an action URL told the presses, so
---   a read that counts them doesn't tell them again.
--- @field pressReadAt table<integer, number> By input, when a read last told a press, by C4:GetTime(), so the action
---   URL call for that same press, arriving after the read, doesn't tell it again.
--- @field reports integer Action calls that reported state, so a read sent before one isn't taken.
--- @field patched table<string, table> By component, what action calls reported since the last reading taken, which
---   that reading doesn't show: a status built again from it carries them over.
--- @field reads integer Readings of /status sent, so one answered after a later one isn't taken.
--- @field writes table<string, ShellyGen1Slot> The components with a write on its way, as switch:0.
--- @field written table<string, { on: boolean, reads: integer }> By component, whether the last write to it left it on,
---   and how many readings of /status were sent by then, until a later one is taken: an earlier one may not show it.
--- @field settingsReads integer Readings of /settings sent, and writes it answered.
--- @field settingsTaken integer The one of those that settings is from, so one sent before it isn't taken.
--- @field actionsRun Deferred|nil The last time the actions were set on this connection, under way or over.
--- @field urlObjects boolean|nil Whether the device takes its action URLs as objects, each with a time window; nil until
---   it shows that it does.
--- @field awaitingMode string|nil The mode the settings say, while the last reading shows the lights in another one.
--- @field reloadDue boolean Whether the device restarted and hasn't been read in full since.
--- @field sent table<integer, ShellyRollerSent> By roller, the driver's last command to it, until a reading after it
---   shows the roller at rest.
--- @field calibratingUntil number|nil While a roller calibrates, by C4:GetTime(), when reads that fail count again.
local Gen1Connection = {}
Gen1Connection.__index = Gen1Connection

--- How often /status is read when nothing else said it changed, and while a cover moves.
Gen1Connection.POLL_MS = 30 * ONE_SECOND
Gen1Connection.MOVING_POLL_MS = ONE_SECOND

--- How long after it is asked a dimmer's calibration shows in its status.
Gen1Connection.CALIBRATE_START_MS = 3 * ONE_SECOND

--- The longest a roller's calibration runs. Meanwhile the device answers no request that needs its login.
Gen1Connection.ROLLER_CALIBRATE_MS = 3 * ONE_MINUTE

--- How long the device takes to look for firmware after /ota/check.
Gen1Connection.OTA_CHECK_MS = 5 * ONE_SECOND

--- Reads of /status in a row that may fail before the device counts as lost; one Wi-Fi hiccup isn't.
Gen1Connection.READ_FAILURES = 3

--- How long to wait for a CoIoT datagram before setting action URLs, and at most before trying again when one of them
--- couldn't be set: twice as long each time, as the device may refuse it for good.
Gen1Connection.COIOT_WAIT_MS = 2 * ONE_MINUTE
Gen1Connection.ACTIONS_RETRY_CAP_MS = ONE_HOUR

--- Status text for a Gen1 model the driver doesn't connect to.
Gen1Connection.UNSUPPORTED = "This Gen1 Shelly (%s) isn't supported"

--- The path the driver's action URLs call.
Gen1Connection.ACTION_PATH = "/gen1"

--- How long after a read told a press its action URL call may still come for it: about as long as a sleeping button
--- stays awake.
Gen1Connection.PRESS_READ_MS = 10 * ONE_SECOND

--- Create a connection. accepts gets /shelly and says whether the device is the driver's, before any login is sent to
--- it; it stops the connection to one that isn't.
--- @param opts table { timerPrefix: string, onStatus, accepts?: fun(shelly: table): boolean, onSync?, onChange?, onEvent?, onLost?, onHeard?, get?: fun(url: string, headers: table): Deferred, coiotPeer?: fun(): string|nil, onPeer?: fun(text: string), actionUrl?: fun(mac: string): string|nil, knownMac?: fun(): string|nil, shared?: fun(mac: string): boolean }
--- @return ShellyGen1Connection connection
function Gen1Connection:new(opts)
  local instance = setmetatable({}, self)
  instance.opts = opts
  instance.timerPrefix = opts.timerPrefix
  instance.get = opts.get
    or function(url, headers)
      return http:get(url, headers, { timeout = REQUEST_TIMEOUT_S, privateUrl = true })
    end
  instance.host = ""
  instance.username = "admin"
  instance.passwordText = ""
  instance.info = nil
  instance.config = {}
  instance.status = {}
  instance.settings = {}
  instance.shelly = {}
  instance.raw = nil
  instance.connected = false
  instance.tlsPort = nil
  instance.generation = 0
  instance.delay = RECONNECT_FIRST_S
  instance.reading = false
  instance.readAgain = false
  instance.readFailures = 0
  instance.coiotPayload = nil
  instance.coiotHeard = false
  instance.sleepy = false
  instance.waking = false
  instance.held = false
  instance.pressExpected, instance.pressReadAt = {}, {}
  instance.reports = 0
  instance.patched = {}
  instance.reads = 0
  instance.writes = {}
  instance.written = {}
  instance.settingsReads, instance.settingsTaken = 0, 0
  instance.reloadDue = false
  instance.sent = {}
  return instance
end

--- @private
function Gen1Connection:_setStatus(text, connected)
  self.opts.onStatus(text, connected)
end

--- @private
function Gen1Connection:_timer(name)
  return self.timerPrefix .. name
end

--- Point the connection at a device and connect.
--- @param host string
--- @param password string
--- @param username? string The device's login name; admin when empty.
function Gen1Connection:configure(host, password, username)
  self.host = host or ""
  self.passwordText = password or ""
  self.username = not IsEmpty(username) and username or "admin"
  self.held = false
  self.delay = RECONNECT_FIRST_S
  -- Another address may be another device, which may list its action URLs in the other form.
  self.urlObjects = nil
  self:connect()
end

--- @private
function Gen1Connection:_drop()
  self.generation = self.generation + 1
  self.reading, self.readAgain = false, false
  self.actionsRun = nil
  self.calibratingUntil = nil
  for _, name in ipairs({ "Reconnect", "Poll", "CoIoT", "Calibrate" }) do
    CancelTimer(self:_timer(name))
  end
  local writes = self.writes
  self.writes = {}
  if self.connected then
    self.connected = false
    if self.opts.onLost then
      self.opts.onLost()
    end
  end
  for _, slot in pairs(writes) do
    for _, write in ipairs(slot.held) do
      write.d:reject({ code = -1, message = "not connected" })
    end
  end
end

--- Stop reading the device.
function Gen1Connection:stop()
  self:_drop()
end

--- @private
--- @param path string
--- @param open? boolean Sent without the login, as /shelly needs none.
--- @return Deferred
function Gen1Connection:_get(path, open)
  local headers = {}
  if not open and not IsEmpty(self.passwordText) then
    headers.Authorization = "Basic " .. C4:Base64Encode(self.username .. ":" .. self.passwordText)
  end
  return self.get("http://" .. self.host .. path, headers):next(function(response)
    local body = response.body
    if type(body) == "string" and body:match("^%s*[%[{]") then
      local ok, decoded = pcall(JSON.decode, JSON, body)
      body = ok and decoded or body
    end
    return type(body) == "table" and body or {}
  end, function(err)
    return deferred.new():reject({
      code = tonumber(Select(err, "code")) or 0,
      message = tostring(Select(err, "error") or err),
    })
  end)
end

--- @private
function Gen1Connection:_scheduleReconnect()
  local wait = self.delay
  self.delay = math.min(self.delay * 2, RECONNECT_CAP_S)
  SetTimer(self:_timer("Reconnect"), wait * ONE_SECOND, function()
    self:connect()
  end)
  self:_setStatus(string.format(STATUS.OFFLINE, wait), false)
end

--- @private
function Gen1Connection:_failed(err)
  self.waking = false
  if self.sleepy and Select(err, "code") ~= 401 then
    log:debug("%s is asleep: %s", self.host, tostring(Select(err, "message")))
    self:_drop()
    self.delay = RECONNECT_FIRST_S
    self:_setStatus(STATUS.SLEEPING, false)
    return
  end
  if Select(err, "code") == 401 then
    local text = IsEmpty(self.passwordText) and STATUS.PASSWORD_REQUIRED or STATUS.LOGIN_INCORRECT
    log:warn("%s: %s", self.host, text)
    self:_drop()
    self.held = not IsEmpty(self.passwordText)
    self:_setStatus(text, false)
    return
  end
  log:info("No answer from %s: %s", self.host, tostring(Select(err, "message")))
  self:_drop()
  self:_scheduleReconnect()
end

--- Read the device in full now. It is asked who it is first, without a login, so a login refused while connected comes
--- back here before it is shown: another Shelly may have taken the address.
function Gen1Connection:connect()
  self:_drop()
  if IsEmpty(self.host) then
    self:_setStatus(STATUS.NOT_CONFIGURED, false)
    return
  end
  self:_setStatus(STATUS.CONNECTING, false)
  local generation = self.generation
  local function current()
    return generation == self.generation
  end
  local function onFail(err)
    if current() then
      self:_failed(err)
    end
  end
  self:_get("/shelly", true):next(function(shelly)
    if not current() then
      return
    end
    if tointeger(shelly.gen) or type(shelly.type) ~= "string" then
      -- Not a Gen1 answer: another device, or a Gen2+ one, may answer at the address now.
      log:info("%s gave no Gen1 answer to /shelly; asking it its generation again", self.host)
      self:_drop()
      self:_setStatus(STATUS.CONNECTING, false)
      if self.onRefused then
        self.onRefused()
      end
      return
    end
    if self.opts.accepts and not self.opts.accepts(shelly) then
      self.waking = false
      return
    end
    if not Gen1.supported(shelly.type) then
      log:warn("%s is a Gen1 Shelly of type %s, which this driver doesn't connect to", self.host, tostring(shelly.type))
      self:_drop()
      self:_setStatus(string.format(Gen1Connection.UNSUPPORTED, tostring(shelly.type)), false)
      return
    end
    self.shelly = shelly
    return self:_get("/settings"):next(function(settings)
      if not current() then
        return
      end
      self.settings = settings
      return self:_get("/status"):next(function(raw)
        if current() then
          self:_connected(shelly, settings, raw)
        end
      end, onFail)
    end, onFail)
  end, onFail)
end

--- @private
--- The device answered: show it from its /shelly, /settings and /status.
--- @param shelly table
--- @param settings table
--- @param raw table
function Gen1Connection:_connected(shelly, settings, raw)
  self.info = Gen1.info(shelly, settings)
  self.config = Gen1.config(settings, raw, shelly)
  local other = Gen1.otherMode(shelly, settings, raw)
  self.status = Gen1.status(other and Gen1.withoutLights(raw) or raw, settings, shelly)
  self.raw = raw
  self.patched, self.written, self.sent = {}, {}, {}
  self.knownHost = self.host
  self.awaitingMode = nil
  self.reloadDue = false
  self.waking = false
  self.connected = true
  self.readFailures = 0
  self.delay = RECONNECT_FIRST_S
  self.coiotHeard = false
  self.pressExpected, self.pressReadAt = {}, {}
  self:_setStatus(STATUS.CONNECTED, true)
  if self.opts.onSync then
    self.opts.onSync(self, true)
  end
  if not self.connected then
    -- The driver stopped it: another device answers at this address.
    return
  end
  if other then
    self.awaitingMode = settings.mode
    self:reloadConfig()
  end
  self:_schedulePoll()
  if not self.sleepy then
    self:_setUpCoiot()
    -- The driver's own action URLs follow a new controller address or port.
    self:setUpActions(false)
  else
    self:_wokeForCoiot()
  end
end

--- @private
--- A sleeping device known at this address woke: read /status first, as it may soon sleep again, and the rest only
--- when its answer isn't the device's.
function Gen1Connection:_wakeKnown()
  self:_drop()
  local generation = self.generation
  local shelly, settings = self.shelly, self.settings
  self:_get("/status"):next(function(raw)
    if generation ~= self.generation then
      return
    end
    if tostring(Select(raw, "mac") or ""):upper() ~= tostring(shelly.mac or ""):upper() then
      self:connect()
      return
    end
    local units = Select(raw, "tmp", "units")
    if units and units ~= (Select(settings, "sensors", "temperature_unit") or "C") then
      -- Its unit changed since its settings were read: they and the driver's URLs follow.
      self:connect()
      return
    end
    local fw = Select(raw, "update", "old_version")
    local running = Gen1.version(fw)
    local updated = running ~= nil and running ~= Gen1.version(shelly.fw)
    self:_connected(updated and TableMerge(shelly, { fw = fw }) or shelly, settings, raw)
    if updated then
      -- Its firmware was updated since /shelly and /settings were read. What it just told is shown before they are read
      -- again, as it may soon sleep.
      self:reloadAll()
    end
  end, function(err)
    if generation ~= self.generation then
      return
    end
    if Select(err, "code") == 401 then
      self:connect()
      return
    end
    self:_failed(err)
  end)
end

--- Whether the device was read in full and hasn't been lost since; no connection stays open to it.
--- @return boolean connected
function Gen1Connection:isConnected()
  return self.connected == true
end

--- @private
--- Whether a cover is on its way, so its position is read every second.
function Gen1Connection:_moving()
  for key, value in pairs(self.status) do
    if
      key:match("^cover:") and (value.state == "opening" or value.state == "closing" or value.state == "calibrating")
    then
      return true
    end
  end
  return false
end

--- @private
function Gen1Connection:_schedulePoll()
  local wait = self:_moving() and Gen1Connection.MOVING_POLL_MS or Gen1Connection.POLL_MS
  SetTimer(self:_timer("Poll"), wait, function()
    self:read()
  end)
end

--- @param a any
--- @param b any
--- @return boolean
local function same(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then
    return a == b
  end
  for k, v in pairs(a) do
    if not same(v, b[k]) then
      return false
    end
  end
  for k in pairs(b) do
    if a[k] == nil then
      return false
    end
  end
  return true
end

--- A component's status with what an action call reported put over it. A call says nothing of an error the
--- component had, so none is kept.
--- @param entry table|nil The component's status, when it has one.
--- @param patch table The fields the call reported.
--- @return table
local function patched(entry, patch)
  local out = TableMerge(entry or { id = 0 }, patch)
  out.errors = nil
  return out
end

--- @private
--- Whether an answer is from another Shelly, which took the address between two reads. If so, connects again, which
--- asks it who it is, so the driver turns it away.
--- @param answer table /shelly or /status
--- @return boolean another
function Gen1Connection:_another(answer)
  local mac, own = macKey(Select(answer, "mac")), macKey(self.shelly.mac)
  if mac == "" or own == "" or mac == own then
    return false
  end
  log:info("Another Shelly (%s) answers at %s now", mac, self.host)
  self:connect()
  return true
end

--- @private
--- A reading with each roller's position told from the level it goes to.
--- @param raw table /status
--- @param read integer Which reading it is, by `reads` as it was sent.
--- @return table raw
function Gen1Connection:_tellRollers(raw, read)
  if type(Select(raw, "rollers")) ~= "table" then
    return raw
  end
  local rollers = {}
  for i, roller in ipairs(raw.rollers) do
    local sent = self.sent[i - 1]
    if Select(roller, "state") == "stop" and sent and sent.reads and read > sent.reads then
      self.sent[i - 1], sent = nil, nil
    end
    rollers[i] = Gen1.roller(roller, Select(self.raw, "rollers", i), sent)
  end
  return TableMerge(raw, { rollers = rollers })
end

--- @private
--- Take a new reading of /status: each part that changed is told, then each button press. A switch is told unchanged
--- too in the first reading sent after the device answered its latest command, as nothing else says the command ended.
--- @param raw table /status
--- @param read integer Which reading it is, as reads counted it when it was sent.
function Gen1Connection:_take(raw, read)
  if self:_another(raw) then
    return
  end
  raw = self:_tellRollers(raw, read)
  local events = Gen1.events(self.raw, raw)
  local restarted = tonumber(Select(raw, "uptime"))
    and tonumber(Select(self.raw, "uptime"))
    and tonumber(raw.uptime) < tonumber(self.raw.uptime)
  self.reloadDue = self.reloadDue or restarted == true
  self.raw = raw
  self.patched = {}
  local ended = {}
  for key, write in pairs(self.written) do
    if read > write.reads then
      self.written[key] = nil
      ended[key] = key:match("^switch:") ~= nil and not self.writes[key]
    end
  end
  local other = Gen1.otherMode(self.shelly, self.settings, raw)
  local now
  if other then
    -- The lights can't be read under the mode the settings say; they keep their last state until both agree.
    now = Gen1.status(Gen1.withoutLights(raw), self.settings, self.shelly)
    for key, value in pairs(self.status) do
      if now[key] == nil and key:match("^%a+:%d+$") and not key:match("^input:") then
        now[key] = value
      end
    end
    if self.awaitingMode ~= self.settings.mode then
      -- Changed without the driver: its settings say which mode it runs in now.
      self.awaitingMode = self.settings.mode
      log:info(
        "%s shows its lights in %s mode, not %s; reading its settings again",
        self.host,
        other,
        self.settings.mode
      )
      self:reloadConfig()
    end
  else
    self.awaitingMode = nil
    now = Gen1.status(raw, self.settings, self.shelly)
    if self.reloadDue then
      self:reloadAll(true)
    end
  end
  local keys = {}
  for key in pairs(now) do
    keys[key] = true
  end
  for key in pairs(self.status) do
    keys[key] = true
  end
  for key in pairs(keys) do
    if ended[key] or not same(self.status[key], now[key]) then
      self.status[key] = now[key]
      if self.opts.onChange then
        self.opts.onChange(key, now[key])
      end
    end
  end
  local told = {}
  for n, expected in pairs(self.pressExpected) do
    local count = tonumber(Select(raw, "inputs", n + 1, "event_cnt"))
    if count and count <= expected then
      told[n] = true
    end
    if not count or count >= expected then
      self.pressExpected[n] = nil
    end
  end
  for _, event in ipairs(events) do
    if not told[event.id] then
      self.pressReadAt[event.id] = C4:GetTime()
      if self.opts.onEvent then
        self.opts.onEvent(event)
      end
    end
  end
end

--- @private
--- Whether a roller may still be calibrating, so the device not answering is expected.
--- @return boolean
function Gen1Connection:_calibrating()
  return self.calibratingUntil ~= nil and C4:GetTime() < self.calibratingUntil
end

--- @private
--- Show a cover calibrating, until a read says otherwise.
--- @param key string
function Gen1Connection:_showCalibrating(key)
  local cover = self.status[key]
  if type(cover) ~= "table" or cover.state == "calibrating" then
    return
  end
  local now = TableMerge(cover, { state = "calibrating" })
  self.status[key] = now
  if self.opts.onChange then
    self.opts.onChange(key, now)
  end
end

--- @private
--- Read /status. An answer without one fails, as from a device that isn't a Shelly and has its address now: a page, or
--- JSON without the MAC that the last reading had.
--- @return Deferred
function Gen1Connection:_readStatus()
  return self:_get("/status"):next(function(raw)
    if next(raw) == nil or macKey(raw.mac) == "" and macKey(Select(self.raw, "mac")) ~= "" then
      return deferred.new():reject({ code = 0, message = "no status in its answer" })
    end
    return raw
  end)
end

--- Read /status now; a read asked for while one runs runs once it ends.
function Gen1Connection:read()
  if not self.connected then
    return
  end
  if self.reading then
    self.readAgain = true
    return
  end
  self.reading = true
  self.reads = self.reads + 1
  CancelTimer(self:_timer("Poll"))
  local generation, read, reports = self.generation, self.reads, self.reports
  self:_readStatus():next(function(raw)
    if generation ~= self.generation then
      return
    end
    self.reading = false
    self.readFailures = 0
    self.calibratingUntil = nil
    if reports ~= self.reports then
      -- An action's call came after this read was sent, so the read may show the state from before it.
      log:trace("Discarding a /status read sent before an action's call")
      self.readAgain = true
    else
      self:_take(raw, read)
      if generation ~= self.generation then
        return
      end
    end
    if self.opts.onHeard then
      self.opts.onHeard()
    end
    if self.readAgain then
      self.readAgain = false
      self:read()
    else
      self:_schedulePoll()
    end
  end, function(err)
    if generation ~= self.generation then
      return
    end
    if Select(err, "code") == 401 then
      self:connect()
      return
    end
    if self:_calibrating() then
      log:debug("%s doesn't answer while a cover calibrates: %s", self.host, tostring(err.message))
      self.reading, self.readAgain = false, false
      self:_schedulePoll()
      return
    end
    self.readFailures = self.readFailures + 1
    if not self.sleepy and self.readFailures < Gen1Connection.READ_FAILURES then
      log:debug("No answer from %s to a read (%d in a row): %s", self.host, self.readFailures, tostring(err.message))
      -- Only after the first lost read in a row: more at once would show Offline before a busy Shelly answers again.
      local again = self.readAgain and self.readFailures == 1
      self.reading, self.readAgain = false, false
      if again then
        self:read()
      else
        self:_schedulePoll()
      end
      return
    end
    self:_failed(err)
  end)
end

--- @private
--- Take new settings: the components and their status follow them, as a mode change needs.
--- @param settings table /settings
--- @param full? boolean Read with /shelly after a restart, so told as a full read.
function Gen1Connection:_takeSettings(settings, full)
  self.settings = settings
  self.info = Gen1.info(self.shelly, settings)
  self.config = Gen1.config(settings, self.raw, self.shelly)
  if Gen1.otherMode(self.shelly, settings, self.raw) then
    -- The last reading is from the old mode: the lights wait for one in the new mode.
    self.awaitingMode = settings.mode
    self.status = Gen1.status(Gen1.withoutLights(self.raw), settings, self.shelly)
  else
    self.awaitingMode = nil
    self.status = Gen1.status(self.raw, settings, self.shelly)
  end
  -- The reading is from before any action call since it, so what those reported is put back over it.
  for key, patch in pairs(self.patched) do
    self.status[key] = patched(self.status[key], patch)
  end
  self:_showPeer()
  if self.opts.onSync then
    self.opts.onSync(self, full == true)
  end
end

--- @private
--- Read /settings while connected.
--- @return Deferred settings Resolves with the newest settings known: those read, unless newer ones came meanwhile.
function Gen1Connection:_readSettings()
  self.settingsReads = self.settingsReads + 1
  local generation, read = self.generation, self.settingsReads
  return self:_get("/settings"):next(function(settings)
    if generation ~= self.generation then
      return settings
    elseif read < self.settingsTaken then
      return self.settings
    end
    self.settingsTaken = read
    return settings
  end)
end

--- @private
--- Settings a write answered are about to be taken: a read sent before it has older ones.
function Gen1Connection:_wroteSettings()
  self.settingsReads = self.settingsReads + 1
  self.settingsTaken = self.settingsReads
end

--- Read the device's settings and status again, as after it reports a change to them.
function Gen1Connection:reloadConfig()
  if not self.connected then
    return
  end
  local generation = self.generation
  self:_readSettings():next(function(settings)
    if generation == self.generation then
      self:_takeSettings(settings)
    end
  end, function(err)
    if generation == self.generation then
      -- The next reading in another mode asks again.
      self.awaitingMode = nil
      log:warn("Could not read the Shelly's settings again: %s", tostring(Select(err, "message")))
    end
  end)
end

--- Read /shelly and the settings again, as after a restart between readings, which may have brought new firmware or
--- a reset.
--- @param restarted? boolean After a restart: the CoIoT peer and action URLs are set up again too.
--- @return Deferred done Resolves once both are read, or couldn't be.
function Gen1Connection:reloadAll(restarted)
  if not self.connected then
    return deferred.new():resolve()
  end
  if restarted then
    self.reloadDue = false
  end
  local generation = self.generation
  return self
    :_get("/shelly", true)
    :next(function(shelly)
      if generation ~= self.generation or self:_another(shelly) then
        return
      end
      if type(shelly) == "table" and type(shelly.type) == "string" then
        self.shelly = shelly
      end
      return self:_readSettings():next(function(settings)
        if generation ~= self.generation then
          return
        end
        self:_takeSettings(settings, restarted == true)
        if restarted and generation == self.generation and not self.sleepy then
          -- A reset device lost its peer and its action URLs; they are set up as after connecting.
          self.coiotHeard = false
          self:_setUpCoiot()
          self:setUpActions(false)
        end
      end)
    end)
    :next(nil, function(err)
      if generation == self.generation then
        -- A device may not answer a moment after it starts: the next reading asks again.
        self.reloadDue = self.reloadDue or restarted == true
        log:warn("Could not read the Shelly again after it restarted: %s", tostring(Select(err, "message")))
      end
    end)
end

--- Read the device in full again: its settings, then its status in the mode they say. One that sleeps is connected to
--- afresh, as it counts as connected until a poll finds it asleep.
function Gen1Connection:refresh()
  if not self.connected or self.sleepy then
    self.held = false
    self:connect()
    return
  end
  self:reloadAll():next(function()
    self:read()
  end)
end

--- @param path string
--- @return Deferred
function Gen1Connection:_command(path)
  local generation = self.generation
  return self:_get(path):next(function(body)
    if generation == self.generation then
      self:read()
    end
    return body
  end, function(err)
    if generation == self.generation and err.code == 401 then
      self:connect()
    end
    return deferred.new():reject(err)
  end)
end

--- @private
--- Write to a component now, then send what waited for it. Once nothing does, the device's status is read.
--- @param key string The component.
--- @param slot ShellyGen1Slot
--- @param method string
--- @param params table
--- @return Deferred
function Gen1Connection:_sendWrite(key, slot, method, params)
  local generation = self.generation
  slot.out = slot.out + 1
  local function settled()
    slot.out = slot.out - 1
    if generation ~= self.generation or slot.out > 0 then
      return
    end
    local write = table.remove(slot.held, 1)
    if write then
      self:_sendWrite(key, slot, write.method, write.params):next(function(body)
        write.d:resolve(body)
      end, function(err)
        write.d:reject(err)
      end)
      return
    end
    self.writes[key] = nil
    if slot.wrote then
      self:read()
    end
  end
  local status = self.status
  if self.written[key] then
    -- No reading shows the last write yet, and some toggles are worked out from the state.
    status = { [key] = { output = self.written[key].on } }
  end
  local path = Gen1.request(method, params, self.shelly, self.settings, status)
  local id, pos = tointeger(Select(params, "id")) or 0, tonumber(Select(params, "pos"))
  local move = path and method:match("^Cover%.") and { pos = pos and round(pos) } or nil
  if move then
    self.sent[id] = move
  end
  -- A light's write that waited through a change of the device's mode has no request any more.
  local answered = path and self:_get(path)
    or deferred.new():reject({ code = -32601, message = "the Shelly is in another mode now" })
  return answered:next(function(body)
    slot.wrote = true
    if move then
      move.reads = self.reads
    end
    if generation == self.generation and type(Select(body, "ison")) == "boolean" then
      self.written[key] = { on = body.ison, reads = self.reads }
    end
    settled()
    return body
  end, function(err)
    if move and Select(err, "code") == 0 then
      -- It got no answer, and may still have arrived.
      move.reads = self.reads
    elseif move and self.sent[id] == move then
      self.sent[id] = nil
    end
    if generation == self.generation and err.code == 401 then
      self:connect()
    else
      settled()
    end
    return deferred.new():reject(err)
  end)
end

--- @private
--- Write to a component, after the write on its way. One that waits gives way to a newer one, and its caller is told
--- it was taken.
--- @param key string The component.
--- @param method string
--- @param params table
--- @return Deferred
function Gen1Connection:_write(key, method, params)
  local slot = self.writes[key]
  if not slot then
    slot = { out = 0, held = {}, wrote = false }
    self.writes[key] = slot
    return self:_sendWrite(key, slot, method, params)
  end
  local write = { method = method, params = params, d = deferred.new() }
  if method == "Switch.Toggle" then
    -- It depends on what the ones before it do.
    slot.held[#slot.held + 1] = write
    return write.d
  end
  local replaced = slot.held
  slot.held = { write }
  for _, before in ipairs(replaced) do
    if WRITES[method] == "light" and before.method == method then
      -- A light's write names only what it changes, so what the other one names still holds: its level only while both
      -- leave it on.
      local kept = TableMerge(before.params, {})
      if not (params.on and before.params.on) then
        kept.brightness = nil
      end
      write.params = TableMerge(kept, write.params)
    end
    before.d:resolve()
  end
  if method == "Cover.Stop" then
    -- The cover can't run on until its move is answered, so this goes out at once. The move may still arrive after it,
    -- so the one that waits stops it again.
    return self:_sendWrite(key, slot, method, params)
  end
  return write.d
end

--- Make a Gen2 call on the device, as the Gen1 request that does the same.
--- @param method string
--- @param params? table
--- @return Deferred result Rejects with { code, message }; code -1 while the device isn't connected.
function Gen1Connection:call(method, params)
  if not self.connected then
    return deferred.new():reject({ code = -1, message = "not connected" })
  end
  if method == "Shelly.ListProfiles" then
    return deferred.new():resolve(Gen1.profiles(self.settings, self.shelly))
  elseif method == "Shelly.ListMethods" then
    return deferred.new():resolve(Gen1.methods(self.shelly))
  elseif method == "Shelly.CheckForUpdate" then
    local generation = self.generation
    -- The driver may have been pointed at another device since, which this answer isn't for.
    local function current(value)
      if generation ~= self.generation then
        return deferred.new():reject({ code = -1, message = "not connected" })
      end
      return value
    end
    return self
      :_get("/ota/check")
      :next(function()
        -- The device looks in the background; /ota shows what it found once it has.
        return delay(Gen1Connection.OTA_CHECK_MS)
      end)
      :next(current)
      :next(function()
        return self:_get("/ota")
      end)
      :next(current)
      :next(function(ota)
        return Gen1.updates(ota)
      end)
  elseif method == "Cover.GetStatus" then
    local id = tointeger(Select(params, "id")) or 0
    return self:_get("/roller/" .. id):next(function(roller)
      roller = Gen1.roller(roller, Select(self.raw, "rollers", id + 1), self.sent[id])
      return Gen1.cover(roller, id, Select(self.status, "cover:" .. id, "aenergy", "total"))
    end)
  elseif method == "Light.GetStatus" then
    local id = tointeger(Select(params, "id")) or 0
    -- Taken only when no other reading or action's call overlapped it: an older status taken last has a lower uptime
    -- and press counts, which would read as a restart and as presses.
    local alone = not self.reading
    self.reads = self.reads + 1
    local generation, reads, reports = self.generation, self.reads, self.reports
    return self:_get("/status"):next(function(raw)
      if alone and generation == self.generation and reads == self.reads and reports == self.reports then
        self:_take(raw, reads)
      end
      return self.status["light:" .. id]
    end)
  elseif method == "TRV.GetStatus" then
    return self:_get("/status"):next(function(status)
      if self.opts.onHeard then
        self.opts.onHeard()
      end
      return Gen1.trv(status)
    end)
  end
  local path = Gen1.request(method, params, self.shelly, self.settings, self.status)
  if not path then
    return deferred.new():reject({ code = -32601, message = "a Gen1 Shelly has no " .. method })
  end
  if method == "Light.Calibrate" then
    -- The device answers before its calibration shows in its status, so that is read again a moment later.
    local generation = self.generation
    return self:_command(path):next(function(body)
      SetTimer(self:_timer("Calibrate"), Gen1Connection.CALIBRATE_START_MS, function()
        if generation == self.generation then
          self:read()
        end
      end)
      return body
    end)
  end
  if method == "Cover.Calibrate" then
    -- The device drops this request as its calibration starts, and answers no other but /shelly until it ends.
    local generation = self.generation
    local id = tointeger(Select(params, "id")) or 0
    local key = "cover:" .. id
    self.sent[id] = { reads = self.reads }
    return self
      :_get(path)
      :next(nil, function(err)
        local code = Select(err, "code")
        if code ~= 0 then
          -- An answer with a status is a refusal.
          if code == 401 and generation == self.generation then
            self:connect()
          end
          return deferred.new():reject(err)
        end
        log:debug("%s dropped the calibration request as it started: %s", self.host, tostring(Select(err, "message")))
        return nil
      end)
      :next(function(body)
        if generation == self.generation then
          self.calibratingUntil = C4:GetTime() + Gen1Connection.ROLLER_CALIBRATE_MS
          self:_showCalibrating(key)
          self:read()
        end
        return body
      end)
  end
  if method == "Shelly.SetProfile" then
    -- /settings answers with the settings in the new mode; they are taken before /status is read in it.
    local generation = self.generation
    return self:_get(path):next(function(settings)
      if generation == self.generation and type(settings.mode) == "string" then
        self:_wroteSettings()
        self:_takeSettings(settings)
        self:read()
      end
      return settings
    end)
  end
  if WRITES[method] then
    return self:_write(WRITES[method] .. ":" .. (tointeger(Select(params, "id")) or 0), method, params)
  end
  return self:_command(path)
end

--- Whether the device sleeps between reports: one that doesn't answer shows Sleeping, and waits for its next call.
--- @param sleepy boolean
function Gen1Connection:setSleepy(sleepy)
  self.sleepy = sleepy == true
  if self.sleepy and not self.connected and Timer[self:_timer("Reconnect")] then
    CancelTimer(self:_timer("Reconnect"))
    self.delay = RECONNECT_FIRST_S
    self:_setStatus(STATUS.SLEEPING, false)
  end
end

--- An action URL call arrived: show what it reports, then tell its alarm or its press. A press the next read also finds
--- is told once.
--- @param params table<string, string> The call's query.
function Gen1Connection:report(params)
  local patches, press, alarm = Gen1.report(params)
  if next(patches) then
    self.reports = self.reports + 1
  end
  local keys = TableKeys(patches)
  table.sort(keys)
  for _, key in ipairs(keys) do
    local entry = patched(self.status[key], patches[key])
    self.status[key] = entry
    self.patched[key] = TableMerge(self.patched[key], patches[key])
    if self.opts.onChange then
      self.opts.onChange(key, entry)
    end
  end
  if alarm and self.opts.onEvent then
    self.opts.onEvent(alarm)
  end
  if press then
    local readAt = self.pressReadAt[0]
    self.pressReadAt[0] = nil
    if readAt and C4:GetTime() - readAt <= Gen1Connection.PRESS_READ_MS then
      -- A read already told this press.
      return
    end
    local last = tonumber(Select(self.raw, "inputs", 1, "event_cnt"))
    if last then
      -- Calls before a read each count one press on from the last.
      self.pressExpected[0] = math.max(self.pressExpected[0] or last, last) + 1
    end
    for _, event in ipairs(Gen1.pressEvents(0, press)) do
      if self.opts.onEvent then
        self.opts.onEvent(event)
      end
    end
  end
end

--- Set the driver's URL in each action a sleeping device reports on, while it is awake. On a device that doesn't sleep,
--- only those that have it already.
--- @return Deferred<ShellyActionsResult, table> done Rejects with { message, blocked } when one of them may still call an
---   older URL of the driver's, or wasn't reached before the device slept.
function Gen1Connection:setUpReports()
  return self:_setActions(self.sleepy):next(function(result)
    if result.problem then
      return deferred.new():reject({ message = result.problem, blocked = result.blocked })
    end
    return result
  end)
end

--- The device said something changed: read it, or connect when it isn't. One that refused the login is left
--- alone, so the refused login isn't sent again at each of its reports.
function Gen1Connection:wake()
  if self.held then
    return
  end
  if self.connected then
    self:read()
  elseif self.sleepy and self.knownHost == self.host and self.shelly.type and next(self.settings) then
    self:_wakeKnown()
  else
    self:connect()
  end
end

--- Apply a report that arrived another way, as the Gen2 connection does.
--- @param method string NotifyStatus, NotifyFullStatus or NotifyEvent.
--- @param params table
function Gen1Connection:apply(method, params)
  if method == "NotifyStatus" or method == "NotifyFullStatus" then
    for key, value in pairs(params or {}) do
      self.status[key] = value
      if self.opts.onChange then
        self.opts.onChange(key, value)
      end
    end
  elseif method == "NotifyEvent" then
    for _, event in ipairs(Select(params, "events") or {}) do
      if self.opts.onEvent then
        self.opts.onEvent(event)
      end
    end
  end
end

--- @private
--- The device's IP address: IP Address when it is one, else the address the device at that name gave in its last /status.
--- @return string|nil
function Gen1Connection:_address()
  local host = self.host:gsub(":%d+$", "")
  if host:match("^%d+%.%d+%.%d+%.%d+$") then
    return host
  end
  local ip = self.knownHost == self.host and Select(self.raw, "wifi_sta", "ip") or nil
  return type(ip) == "string" and ip ~= "" and ip or nil
end

--- A CoIoT datagram arrived. One from another address is not this device's; one that says what the last one said
--- is the device's periodic report, and changes nothing.
--- @param data string
--- @param address string
--- @return boolean heard Whether it is a report of this device's.
function Gen1Connection:coiot(data, address)
  if address ~= self:_address() then
    return false
  end
  local payload = Gen1.coapPayload(data)
  if not payload then
    return false
  end
  if not self.connected then
    -- A sleeping device that sends to this controller says it woke; read it before it sleeps again.
    if self.sleepy and not self.waking and not self.held then
      self.coiotPayload = payload
      self.waking = true
      self:wake()
    end
    return true
  end
  if self.opts.onHeard then
    self.opts.onHeard()
  end
  if not self.coiotHeard then
    self.coiotHeard = true
    CancelTimer(self:_timer("CoIoT"))
    log:info("%s reports changes over CoIoT", self.host)
  end
  if payload ~= self.coiotPayload then
    self.coiotPayload = payload
    self:read()
  end
  return true
end

--- What the device's CoIoT peer is, for the installer: multicast when it has none, as the device then multicasts.
--- @return string text
function Gen1Connection:coiotPeerText()
  local coiot = Select(self.settings, "coiot") or {}
  if coiot.enabled == false then
    return "Off"
  end
  local current = tostring(coiot.peer or "")
  return current ~= "" and current or "multicast"
end

--- @private
function Gen1Connection:_showPeer(text)
  if self.opts.onPeer then
    self.opts.onPeer(text or self:coiotPeerText())
  end
end

--- @private
--- Move the driver's own CoIoT peer to the listener's port now, then wait for a datagram before setting action URLs.
--- An empty peer means the device multicasts, which other systems may rely on, so it and any other host's peer stay.
function Gen1Connection:_setUpCoiot()
  local peer = self.opts.coiotPeer and self.opts.coiotPeer() or nil
  local coiot = Select(self.settings, "coiot") or {}
  local current = tostring(coiot.peer or "")
  local host = peer and peer:match("^([^:]+)")
  -- A peer at this controller on another port is the driver's from before, when its listener had another port.
  local moved = host ~= nil and current ~= peer and current:match("^([^:]+)") == host
  if peer and coiot.enabled ~= false and moved then
    log:print("Moving this Shelly's CoIoT peer to %s; it takes it at its next restart", peer)
    self:_setPeer(peer)
  elseif peer and current ~= peer then
    log:info("The Shelly sends CoIoT to %s, not this controller; leaving it", current ~= "" and current or "multicast")
  end
  self:_showPeer()
  self:_fillActionsIn(Gen1Connection.COIOT_WAIT_MS)
end

--- @private
--- Set action URLs a while from now, unless a CoIoT datagram comes first, and again later while one couldn't be set.
--- @param wait integer In ms.
function Gen1Connection:_fillActionsIn(wait)
  local generation = self.generation
  local function due()
    return generation == self.generation and not self.coiotHeard
  end
  SetTimer(self:_timer("CoIoT"), wait, function()
    if not due() then
      return
    end
    self:_setActions(true):next(function(result)
      if result.problem and due() then
        self:_fillActionsIn(math.min(wait * 2, Gen1Connection.ACTIONS_RETRY_CAP_MS))
      end
    end)
  end)
end

--- @private
--- @param peer string
--- @return Deferred settings Resolves with the device's settings once set, or with nil when it couldn't be.
function Gen1Connection:_setPeer(peer)
  local generation = self.generation
  return self:_get(Gen1.url("/settings", { { "coiot_peer", peer } })):next(function(settings)
    if generation == self.generation and type(settings) == "table" then
      self:_wroteSettings()
      self.settings = settings
    end
    return settings
  end, function(err)
    if generation == self.generation then
      log:warn("Could not set the Shelly's CoIoT peer: %s", tostring(Select(err, "message")))
    end
  end)
end

--- Make this controller the device's CoIoT peer, at the installer's word. The device then stops multicasting CoIoT,
--- so other systems reading it lose its pushed changes; it takes the peer at its next restart.
--- @return boolean started False when not connected or the driver has no CoIoT listener.
function Gen1Connection:useForCoiot()
  local peer = self.opts.coiotPeer and self.opts.coiotPeer() or nil
  if peer and self.sleepy then
    -- A sleeping device is set while it is awake, and restarted then to take it.
    -- The driver's MAC first: what was read last may be of the Shelly it had before this one.
    local mac = self.opts.knownMac and self.opts.knownMac() or self.shelly.mac
    persist:set(PENDING_PEER_PERSIST_KEY, { peer = peer, mac = macKey(mac) })
    if self.connected then
      self:_wokeForCoiot()
    else
      log:print("The Shelly is asleep: it takes %s as its CoIoT peer at its next wake", peer)
      self:_showPeer(peer .. ", at its next wake")
    end
    return true
  end
  peer = self.connected and peer or nil
  if not peer then
    return false
  end
  local generation = self.generation
  self:_setPeer(peer):next(function(settings)
    if settings and generation == self.generation then
      log:print("This Shelly's CoIoT peer is now %s; run Restart Device once for it to take it", peer)
      self:_showPeer(peer .. ", after a restart")
    end
  end)
  return true
end

--- @private
--- A sleeping device woke: set the CoIoT peer the installer asked for and restart it so it takes it, and listen for a
--- peer at this controller set before.
function Gen1Connection:_wokeForCoiot()
  local pending = persist:get(PENDING_PEER_PERSIST_KEY)
  if type(pending) ~= "table" or pending.mac == "" or pending.mac ~= macKey(self.shelly.mac) then
    -- Asked for another device than the one that answers at this address now.
    pending = nil
  end
  local current = tostring(Select(self.settings, "coiot", "peer") or "")
  if pending == nil and current == "" then
    self:_showPeer()
    return
  end
  -- Opens the listener, which a peer at this controller sends to.
  local peer = self.opts.coiotPeer and self.opts.coiotPeer() or nil
  if pending == nil or peer == nil then
    self:_showPeer()
    return
  end
  local generation = self.generation
  self:_setPeer(peer):next(function(settings)
    if not settings or generation ~= self.generation then
      return
    end
    persist:delete(PENDING_PEER_PERSIST_KEY)
    log:print("This Shelly's CoIoT peer is now %s; restarting it to take it", peer)
    self:_showPeer(peer)
    self:_get("/reboot"):next(nil, function(err)
      log:warn("Could not restart the Shelly; restart it to take its CoIoT peer: %s", tostring(Select(err, "message")))
      self:_showPeer(peer .. ", after a restart")
    end)
  end)
end

--- Whether an action is one that says an output, a cover or a button changed.
--- @param name string
--- @return boolean
local function watched(name)
  return Gen1.REPORT_ACTIONS[name] == true
    or name:find("btn") ~= nil
    or name:find("push") ~= nil
    or name:match("^out_o") ~= nil
    or name:match("^roller_") ~= nil
end

--- @class ShellyUrlRecord One URL of an action.
--- @field url string "" for an empty slot.
--- @field int string|nil Its time window, as "hhmm-hhmm".

--- An action's URLs as records. Newer firmware lists each URL as an object with its own time window; older firmware
--- lists plain strings.
--- @param urls any[]
--- @return ShellyUrlRecord[] records
local function urlRecords(urls)
  local out = {}
  for _, u in ipairs(urls) do
    if type(u) == "table" then
      out[#out + 1] = { url = type(u.url) == "string" and u.url or "", int = type(u.int) == "string" and u.int or nil }
    elseif type(u) == "string" then
      out[#out + 1] = { url = u }
    end
  end
  return out
end

--- Whether the device lists its action URLs as objects, so takes them back in that form.
--- @param actions table /settings/actions' actions.
--- @return boolean
local function urlObjects(actions)
  for _, entries in pairs(actions) do
    for _, entry in ipairs(type(entries) == "table" and entries or {}) do
      for _, u in ipairs(type(entry) == "table" and type(entry.urls) == "table" and entry.urls or {}) do
        if type(u) == "table" then
          return true
        end
      end
    end
  end
  return false
end

--- URLs one action takes.
local ACTION_URLS = 5

--- What to do with one action: set it to the driver's URL, rewrite the driver's own URL in it, or leave it.
--- A URL that carries the driver's key is the driver's, from an older address or port, and one a removed Shelly driver
--- left gives way to it; any other is someone else's, and stays as it is. Each URL keeps its time window. An action
--- switched off with someone else's URL in it stays off.
--- @param entry table The action, as /settings/actions lists it.
--- @param url string The driver's URL now.
--- @param key string The driver's key.
--- @param fill boolean Whether an empty action gets the driver's URL, and one with no other's is switched on.
--- @param shared boolean Whether another driver in the project is set up for the device, so no URL counts as left.
--- @param beside boolean Whether the driver's URL also goes in beside someone else's, but for another driver's.
--- @return ShellyUrlRecord[]|nil urls The action's new URLs, or nil to leave it.
--- @return boolean ours Whether it has a URL of the driver's now.
--- @return boolean taken Whether it calls the other driver.
--- @return string|nil blocked Why the driver's URL can't be put beside the others.
local function actionUrls(entry, url, key, fill, shared, beside)
  local kept, ours, stale, others, taken, empty = {}, false, false, 0, false, nil
  for _, u in ipairs(urlRecords(type(entry.urls) == "table" and entry.urls or {})) do
    if Wake.carries(u.url, key) or not shared and Wake.leftover(u.url, url) then
      stale = stale or u.url ~= url
      if not ours then
        kept[#kept + 1] = { url = url, int = u.int }
      end
      ours = true
    elseif not IsEmpty(u.url) then
      kept[#kept + 1] = u
      others = others + 1
      taken = taken or Wake.leftover(u.url, url)
    else
      empty = empty or u
    end
  end
  beside = beside and not taken
  local off = entry.enabled == false
  if off and others > 0 then
    return nil, ours, taken, beside and "it is switched off, with another system's URL in it" or nil
  end
  if ours then
    return (stale or off and fill) and kept or nil, true, taken
  end
  if others == 0 and fill or others > 0 and beside and others < ACTION_URLS then
    -- First, in case the device calls them in turn: one ahead of it that doesn't answer could outlast the wake. An
    -- empty slot's time window carries over to it.
    table.insert(kept, 1, { url = url, int = empty and empty.int })
    return kept, false, taken
  end
  return nil, false, taken, others > 0 and beside and "it holds as many URLs as it takes" or nil
end

--- @class ShellyGen1ActionSet One action's URLs to set on the device.
--- @field name string The action's name.
--- @field index integer The action's index, as a channel's.
--- @field urls ShellyUrlRecord[] The URLs the action gets.
--- @field own string The driver's URL among them.
--- @field ours boolean Whether the action has an older URL of the driver's until then.

--- @class ShellyActionsResult How setting the actions went.
--- @field set integer How many were set.
--- @field blocked boolean|nil Whether the driver's URL can't go in an action a sleeping device reports on, which holds
---   someone else's; nil when that isn't known, as when the actions weren't read or a write got no answer.
--- @field problem string|nil Why an action may still lack the driver's URL as it is now. Firmware without action URLs
---   has none, nor has an empty action the device refuses to set.

--- Whether a set's answer lists the driver's URL in the action. An answer without the actions is taken at its word.
--- @param answer any The set's answer.
--- @param a ShellyGen1ActionSet
--- @return boolean
local function landed(answer, a)
  local actions = Select(answer, "actions")
  if type(actions) ~= "table" then
    return true
  end
  for _, entry in ipairs(type(actions[a.name]) == "table" and actions[a.name] or {}) do
    if type(entry) == "table" and (tointeger(entry.index) or 0) == a.index then
      for _, u in ipairs(urlRecords(type(entry.urls) == "table" and entry.urls or {})) do
        if u.url == a.own then
          return true
        end
      end
    end
  end
  return false
end

--- Why a run that outlived its connection set no more actions.
local ENDED = "the connection ended before they were all set"

--- Put the driver's URL in each button and output action that has none, when fill, and move the driver's own to its
--- URL now, as well as one a removed Shelly driver left. An action keeps anyone else's URL as it is, and only one a
--- sleeping device reports on gets the driver's beside it.
--- @param fill? boolean Whether empty actions get the driver's URL, as when no CoIoT arrives.
--- @return Deferred done Resolves with the number of actions set.
function Gen1Connection:setUpActions(fill)
  return self:_setActions(fill):next(function(result)
    return result.set
  end)
end

--- @private
--- Set the actions, after any run under way: the port may change between two, and the older one could write its last.
--- @param fill? boolean
--- @return Deferred<ShellyActionsResult, nil> result
function Gen1Connection:_setActions(fill)
  local generation = self.generation
  local function run()
    if generation ~= self.generation then
      return { set = 0, problem = ENDED }
    end
    return self:_runActions(fill)
  end
  local last = self.actionsRun
  self.actionsRun = last and last:next(run, run) or run()
  return self.actionsRun
end

--- @private
--- @param fill? boolean
--- @return Deferred<ShellyActionsResult, nil> result
function Gen1Connection:_runActions(fill)
  local url = self.connected and self.opts.actionUrl and self.opts.actionUrl(self.shelly.mac) or nil
  if not url then
    return deferred.new():resolve({ set = 0, problem = "no port is open, or the Shelly isn't connected" })
  end
  local key = url:match("[?&]k=([^&]+)") or ""
  if not Gen1.atLeast(Select(self.info, "ver"), Gen1.ACTIONS_FIRMWARE) then
    if fill then
      log:warn(
        "No CoIoT from the Shelly, and its firmware %s has no action URLs; it is read every %d seconds",
        tostring(Select(self.info, "ver")),
        Gen1Connection.POLL_MS / ONE_SECOND
      )
    end
    return deferred.new():resolve({ set = 0 })
  end
  local generation = self.generation
  local unit = Select(self.settings, "sensors", "temperature_unit") == "F" and "F" or "C"
  return self:_get("/settings/actions"):next(function(body)
    local due, problem, blocked = {}, nil, false
    local shared = self.opts.shared ~= nil and self.opts.shared(Select(self.info, "mac"))
    local actions = Select(body, "actions") or {}
    if urlObjects(actions) then
      self.urlObjects = true
    end
    for name, entries in pairs(actions) do
      if type(name) == "string" and watched(name) and type(entries) == "table" then
        -- A sleeping device's URL names its action, so a call tells what happened while the device can't be read;
        -- the device adds its readings after it.
        local own, reports = url, self.sleepy and Gen1.REPORT_ACTIONS[name]
        if reports then
          own = url .. "&u=" .. unit .. "&a=" .. name
        end
        for _, entry in ipairs(entries) do
          entry = type(entry) == "table" and entry or {}
          local new, ours, taken, why = actionUrls(entry, own, key, fill == true, shared, reports == true)
          if why then
            log:warn("The Shelly's %s doesn't call the driver: %s", name, why)
            blocked = true
          end
          if taken and self.sleepy then
            -- Asked again at each wake: once that driver has another Shelly, this one's calls would reach no one.
            problem = "another Shelly driver in the project has its " .. name
          end
          if new then
            due[#due + 1] = { name = name, index = tointeger(entry.index) or 0, urls = new, own = own, ours = ours }
          end
        end
      end
    end
    table.sort(due, function(a, b)
      return a.name < b.name or (a.name == b.name and a.index < b.index)
    end)
    local set = 0
    local function nextOne(i)
      local a = due[i]
      local ended = generation ~= self.generation
      if not a or ended then
        if set > 0 then
          log:print("Set %d of the Shelly's action URLs to tell the driver of changes", set)
        end
        -- With none left too: the driver may have another Shelly since.
        if ended then
          return { set = set, problem = problem or ENDED }
        end
        return { set = set, problem = problem, blocked = blocked }
      end
      local function write(objects)
        local query = { { "index", a.index }, { "name", a.name }, { "enabled", "true" } }
        for n, u in ipairs(a.urls) do
          if objects then
            query[#query + 1] = { "urls[" .. (n - 1) .. "][url]", u.url }
            query[#query + 1] = { "urls[" .. (n - 1) .. "][int]", u.int or "0000-0000" }
          else
            query[#query + 1] = { "urls[]", u.url }
          end
        end
        return self:_get(Gen1.url("/settings/actions", query))
      end
      --- The device refused the action's URLs, or didn't keep them.
      local function refused()
        if a.ours then
          problem = a.name .. " isn't set"
        elseif #a.urls > 1 then
          blocked = true
        end
      end
      local function failed(err)
        log:warn("Could not set the Shelly's %s: %s", a.name, tostring(Select(err, "message")))
        -- An answer with a status is a refusal.
        local silent = Select(err, "code") == 0
        if silent then
          problem = a.name .. " isn't set"
          -- Not known for this one, as the device may have fallen asleep; another may be blocked all the same.
          blocked = blocked or nil
        else
          refused()
        end
        -- A device that fell asleep would let each of the others time out in turn.
        return nextOne(silent and self.sleepy and #due + 1 or i + 1)
      end
      local function missing()
        log:warn("The Shelly didn't keep the driver's URL in its %s", a.name)
        refused()
        return nextOne(i + 1)
      end
      local objects = self.urlObjects == true
      return write(objects):next(function(answer)
        if landed(answer, a) then
          set = set + 1
          return nextOne(i + 1)
        end
        if objects then
          return missing()
        end
        -- Newer firmware lists an empty action as no URLs too, and ignores urls[]: it takes the object form.
        return write(true):next(function(again)
          if not landed(again, a) then
            return missing()
          end
          self.urlObjects = true
          set = set + 1
          return nextOne(i + 1)
        end, failed)
      end, failed)
    end
    return nextOne(1)
  end, function(err)
    log:warn("Could not read the Shelly's actions: %s", tostring(Select(err, "message")))
    return { set = 0, problem = "they could not be read" }
  end)
end

return Gen1Connection
