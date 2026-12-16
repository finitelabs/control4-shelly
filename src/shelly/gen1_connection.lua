-- A Gen1 Shelly over HTTP, kept in the same shape as the Gen2 connection, so the
-- rest of the driver reads it the same way: info, config and status by
-- component key, and onSync, onChange, onEvent and onLost as the device changes.
--
-- A Gen1 device keeps no connection open. The driver hears of changes three
-- ways, and reads /status again on each:
--   * CoIoT: the device sends a datagram to its peer on every change. The
--     driver sets itself as the peer when none is set; the device takes a new
--     peer when it next restarts.
--   * Action URLs: when no CoIoT datagram arrives, the driver puts its own URL
--     in each button and output action that has none. An action an installer
--     set is left as it is.
--   * A poll, as a safety net, and every second while a cover moves.
--
-- A battery device sleeps, and answers only while awake. The driver sets its
-- own URL, which names the action, in each action the device reports on, and
-- takes what each call brings: the readings the device adds to the report
-- URL's query, the state an open or close action stands for, a press. A call
-- also reads the device while it is still awake. A read that finds it asleep
-- shows Sleeping, and the driver waits for its next call.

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

--- How long to wait for a CoIoT datagram before setting action URLs.
Gen1Connection.COIOT_WAIT_MS = 2 * ONE_MINUTE

--- Status text for a Gen1 model the driver doesn't connect to.
Gen1Connection.UNSUPPORTED = "This Gen1 Shelly (%s) isn't supported"

--- The path the driver's action URLs call.
Gen1Connection.ACTION_PATH = "/gen1"

--- How long after a read told a press its action URL call may still come for it: about as long as a sleeping button
--- stays awake.
Gen1Connection.PRESS_READ_MS = 10 * ONE_SECOND

--- Create a connection. accepts gets /shelly and says whether the device is the driver's, before any login is sent to
--- it; it stops the connection to one that isn't.
--- @param opts table { timerPrefix: string, onStatus, accepts?: fun(shelly: table): boolean, onSync?, onChange?, onEvent?, onLost?, onHeard?, get?: fun(url: string, headers: table): Deferred, coiotPeer?: fun(): string|nil, onPeer?: fun(text: string), actionUrl?: fun(): string|nil, knownMac?: fun(): string|nil }
--- @return ShellyGen1Connection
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
  self.calibratingUntil = nil
  for _, name in ipairs({ "Reconnect", "Poll", "CoIoT", "Calibrate" }) do
    CancelTimer(self:_timer(name))
  end
  if self.connected then
    self.connected = false
    if self.opts.onLost then
      self.opts.onLost()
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
  self.patched = {}
  self.knownHost = self.host
  self.awaitingMode = nil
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
    self:_connected(shelly, settings, raw)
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

--- @return boolean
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
  local out = {}
  for k, v in pairs(entry or { id = 0 }) do
    out[k] = v
  end
  for k, v in pairs(patch) do
    out[k] = v
  end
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
--- Take a new reading of /status: each part that changed is told, then each button press.
function Gen1Connection:_take(raw)
  if self:_another(raw) then
    return
  end
  local events = Gen1.events(self.raw, raw)
  local restarted = tonumber(Select(raw, "uptime"))
    and tonumber(Select(self.raw, "uptime"))
    and tonumber(raw.uptime) < tonumber(self.raw.uptime)
  self.raw = raw
  self.patched = {}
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
    if restarted then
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
    if not same(self.status[key], now[key]) then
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
  local now = {}
  for k, v in pairs(cover) do
    now[k] = v
  end
  now.state = "calibrating"
  self.status[key] = now
  if self.opts.onChange then
    self.opts.onChange(key, now)
  end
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
  local generation, reports = self.generation, self.reports
  self:_get("/status"):next(function(raw)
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
      self:_take(raw)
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
      self.reading, self.readAgain = false, false
      self:_schedulePoll()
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

--- Read the device's settings and status again, as after it reports a change to them.
function Gen1Connection:reloadConfig()
  if not self.connected then
    return
  end
  local generation = self.generation
  self:_get("/settings"):next(function(settings)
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
      return self:_get("/settings"):next(function(settings)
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
        log:warn("Could not read the Shelly again after it restarted: %s", tostring(Select(err, "message")))
      end
    end)
end

--- Read the device in full again: its settings, then its status in the mode they say.
function Gen1Connection:refresh()
  if not self.connected then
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
    return self
      :_get("/ota/check")
      :next(function()
        -- The device looks in the background; /ota shows what it found once it has.
        return delay(Gen1Connection.OTA_CHECK_MS)
      end)
      :next(function()
        return self:_get("/ota")
      end)
      :next(function(ota)
        return Gen1.updates(ota)
      end)
  elseif method == "Cover.GetStatus" then
    local id = tointeger(Select(params, "id")) or 0
    return self:_get("/roller/" .. id):next(function(roller)
      return Gen1.cover(roller, id)
    end)
  elseif method == "Light.GetStatus" then
    local id = tointeger(Select(params, "id")) or 0
    -- Its status is taken as any read's is, so a later read starts from what this one saw. It is left alone when
    -- another reading was on its way as this one was sent, when one has been sent since, or when an action's call
    -- has come: answered out of order, the older status would be taken last, and its lower uptime and press
    -- counts would read as a restart and as presses.
    local alone = not self.reading
    self.reads = self.reads + 1
    local generation, reads, reports = self.generation, self.reads, self.reports
    return self:_get("/status"):next(function(raw)
      if alone and generation == self.generation and reads == self.reads and reports == self.reports then
        self:_take(raw)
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
    local key = "cover:" .. (tointeger(Select(params, "id")) or 0)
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
        self:_takeSettings(settings)
        self:read()
      end
      return settings
    end)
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

--- An action URL call arrived: show what it reports, then tell its press. A press the next read also finds is told
--- once.
--- @param params table<string, string> The call's query.
function Gen1Connection:report(params)
  local patches, press = Gen1.report(params)
  if next(patches) then
    self.reports = self.reports + 1
  end
  local keys = {}
  for key in pairs(patches) do
    keys[#keys + 1] = key
  end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local entry = patched(self.status[key], patches[key])
    self.status[key] = entry
    local kept = self.patched[key] or {}
    for k, v in pairs(patches[key]) do
      kept[k] = v
    end
    self.patched[key] = kept
    if self.opts.onChange then
      self.opts.onChange(key, entry)
    end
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

--- Set the driver's URL in each action a sleeping device reports on, while it is awake.
--- @return Deferred done Resolves with the number of actions set.
function Gen1Connection:setUpReports()
  return self:setUpActions(true)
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
--- The device's IP address: IP Address when it is one, else the address the device gave in its last /status.
--- @return string|nil
function Gen1Connection:_address()
  local host = self.host:gsub(":%d+$", "")
  if host:match("^%d+%.%d+%.%d+%.%d+$") then
    return host
  end
  local ip = Select(self.raw, "wifi_sta", "ip")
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
--- @return string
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
  local generation = self.generation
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
  SetTimer(self:_timer("CoIoT"), Gen1Connection.COIOT_WAIT_MS, function()
    if generation == self.generation and not self.coiotHeard then
      self:setUpActions(true)
    end
  end)
end

--- @private
--- @param peer string
--- @return Deferred settings Resolves with the device's settings once set, or with nil when it couldn't be.
function Gen1Connection:_setPeer(peer)
  local generation = self.generation
  return self:_get(Gen1.url("/settings", { { "coiot_peer", peer } })):next(function(settings)
    if generation == self.generation and type(settings) == "table" then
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
    local mac = self.shelly.mac or (self.opts.knownMac and self.opts.knownMac())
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

--- An action's URLs as { url, int } records. Newer firmware lists each URL as an object with its own time window,
--- int, as "hhmm-hhmm"; older firmware lists plain strings.
--- @param urls table
--- @return table[] records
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

--- What to do with one action: set it to the driver's URL, rewrite the driver's own URL in it, or leave it.
--- A URL that carries the driver's key is the driver's, from an older address or port; any other is someone else's,
--- and stays as it is. Each URL keeps its time window.
--- @param urls table[] The action's URLs as { url, int } records.
--- @param url string The driver's URL now.
--- @param key string The driver's key.
--- @param fill boolean Whether an empty action gets the driver's URL.
--- @return table[]|nil urls The action's new URLs as records, or nil to leave it.
local function actionUrls(urls, url, key, fill)
  local kept, ours, stale, empty = {}, false, false, nil
  for _, u in ipairs(urls) do
    if Wake.carries(u.url, key) then
      stale = stale or u.url ~= url
      if not ours then
        kept[#kept + 1] = { url = url, int = u.int }
      end
      ours = true
    elseif not IsEmpty(u.url) then
      kept[#kept + 1] = u
    else
      empty = empty or u
    end
  end
  if ours then
    return stale and kept or nil
  end
  -- An empty slot's time window carries over to the driver's URL.
  return fill and #kept == 0 and { { url = url, int = empty and empty.int } } or nil
end

--- @class ShellyGen1ActionSet One action's URLs to set on the device.
--- @field name string The action's name.
--- @field index integer The action's index, as a channel's.
--- @field urls table[] The URLs the action gets.
--- @field own string The driver's URL among them.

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

--- Put the driver's URL in each button and output action that has none, when fill, and move the driver's own to its
--- URL now. An action with anyone else's URL keeps it as it is.
--- @param fill? boolean Whether empty actions get the driver's URL, as when no CoIoT arrives.
--- @return Deferred done Resolves with the number of actions set.
function Gen1Connection:setUpActions(fill)
  local url = self.opts.actionUrl and self.opts.actionUrl() or nil
  if not url or not self.connected then
    return deferred.new():resolve(0)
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
    return deferred.new():resolve(0)
  end
  local generation = self.generation
  local unit = Select(self.settings, "sensors", "temperature_unit") == "F" and "F" or "C"
  return self:_get("/settings/actions"):next(function(body)
    local due = {}
    local actions = Select(body, "actions") or {}
    if urlObjects(actions) then
      self.urlObjects = true
    end
    for name, entries in pairs(actions) do
      if type(name) == "string" and watched(name) and type(entries) == "table" then
        -- A sleeping device's URL names its action, so a call tells what happened while the device can't be read;
        -- the device adds its readings after it.
        local own = url
        if self.sleepy and Gen1.REPORT_ACTIONS[name] then
          own = url .. "&u=" .. unit .. "&a=" .. name
        end
        for _, entry in ipairs(entries) do
          local urls = type(entry) == "table" and type(entry.urls) == "table" and entry.urls or {}
          local new = actionUrls(urlRecords(urls), own, key, fill == true)
          if new then
            due[#due + 1] = { name = name, index = tointeger(entry.index) or 0, urls = new, own = own }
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
      if not a or generation ~= self.generation then
        if set > 0 then
          log:print("Set %d of the Shelly's action URLs to tell the driver of changes", set)
        end
        return set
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
      local function failed(err)
        log:warn("Could not set the Shelly's %s: %s", a.name, tostring(Select(err, "message")))
        return nextOne(i + 1)
      end
      local function missing()
        log:warn("The Shelly didn't keep the driver's URL in its %s", a.name)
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
    return 0
  end)
end

return Gen1Connection
