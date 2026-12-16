-- One persistent WebSocket to a Gen2+ Shelly's /rpc. Reads the device's
-- identity, config and full status on every connect, then keeps the status
-- table current from NotifyStatus and NotifyFullStatus. Status is keyed by
-- component key (switch:0, input:1), as the device reports it.
--
-- A wrong or missing password stops the reconnects until the password changes,
-- so the device's failed-login backoff is never fed.
--
-- A battery device sleeps between reports, so for one the connection shows
-- Sleeping instead of retrying, and connects again only when told it woke.
--
-- Some units accept only encrypted connections and answer a plain WebSocket
-- upgrade with a redirect to HTTPS. The connection then opens wss on the port
-- the redirect names, without checking the device's certificate, which Shelly
-- signs with its own CA for each unit. After a few failed wss attempts in a row
-- it tries plain once, so a unit updated or replaced by one that takes plain
-- connections is found again.

require("lib.utils")
require("drivers-common-public.global.timer")

local deferred = require("deferred")
local log = require("lib.logging")
--#ifdef DRIVERCENTRAL
local diagnostics = require("lib.diagnostics")
--#endif
local WebSocket = require("drivers-common-public.module.websocket")
local RpcClient = require("shelly.rpc")
local Https = require("shelly.https")

local NULL = RpcClient.NULL

--- Seconds between reconnects, or between tries of a read the device answered with an error, doubling up to the cap.
local RECONNECT_FIRST_S = 5
local RECONNECT_CAP_S = 300

--- Failed wss attempts in a row before one plain try, for a unit updated or replaced by one that takes plain
--- connections. With the backoff above that is about 35 seconds, longer than a Shelly takes to reboot. One that sleeps
--- is tried once a wake.
local WSS_TRIES_BEFORE_PLAIN = 3

--- Seconds an attempt may take, from opening the socket to the device answering the whole first sync, before it is
--- dropped and tried again. It covers the sync too, so a device that takes the WebSocket but never answers is retried.
local HANDSHAKE_TIMEOUT_S = 15

--- Seconds to wait after the device answers 429 to too many failed logins.
local LOCKOUT_WAIT_S = 60

--- @enum ConnectionStatus
local STATUS = {
  NOT_CONFIGURED = "Not configured: pick a Shelly in Device or enter its IP Address",
  CONNECTING = "Connecting",
  CONNECTED = "Connected",
  PASSWORD_REQUIRED = "Password Required",
  PASSWORD_INCORRECT = "Password Incorrect",
  -- A Gen1 device's login has a name too, and the device doesn't say which of the two it refused.
  LOGIN_INCORRECT = "Username or Password Incorrect",
  LOCKED_OUT = "Too many failed logins, retrying in %d seconds",
  OFFLINE = "Offline, retrying in %d seconds",
  SLEEPING = "Sleeping",
}

--- @class ShellyComponent One of a device's dynamic components, as Shelly.GetComponents lists it.
--- @field key string Its component key, as boolean:200.
--- @field config table|nil
--- @field status table|nil

--- @class ShellyConnection
--- @field host string The device's address.
--- @field info table|nil Shelly.GetDeviceInfo's result.
--- @field config table Shelly.GetConfig's result, with each dynamic component's config once read.
--- @field status table<string, table> Current status by component key.
--- @field components ShellyComponent[] The device's dynamic components, once read.
--- @field componentsMac string|nil The MAC of the device the components are from.
--- @field componentLoads integer|nil Counts the reads of the dynamic components, so a newer one ends an older.
--- @field readStatus table<string, boolean> The components whose status a read changed, until the driver is told.
--- @field connected boolean Whether the device answered the last full sync.
--- @field tlsPort integer|nil The port the device takes encrypted connections on, once it pointed there.
--- @field knownTlsPort integer|nil The tlsPort the driver's own device is known by: as configured, or as it last synced.
--- @field secure boolean Whether the current connection is an encrypted one.
--- @field synced boolean Whether the current connection got through a full sync.
--- @field wssFailures integer Encrypted connections in a row that ended before a sync.
--- @field plainTry boolean Whether the next connection is tried plain, after encrypted ones kept failing.
--- @field opts table The callbacks and settings the connection was created with.
--- @field timerPrefix string The prefix for this connection's timer names.
--- @field newSocket fun(url: string): table|nil Opens a WebSocket to a URL.
--- @field rpc RpcClient The JSON-RPC client on the current socket.
--- @field passwordText string The device password, or "" for none.
--- @field socket table|nil The current WebSocket, if one is open.
--- @field closing boolean Whether an old socket is still closing.
--- @field connectAfterClose boolean Whether to connect once the old socket has closed.
--- @field generation integer Counts sockets, so callbacks from an old one are ignored.
--- @field delay integer Seconds before the next reconnect.
--- @field readWaits table<string, integer> Seconds before the next try of each read that failed, by its timer's name.
--- @field reloadDue boolean Whether the settings changed while the device was being read, so are read once more.
--- @field sleepy boolean Whether the device sleeps between reports, so a lost connection means asleep.
--- @field held boolean Whether a refused login holds it until a new password, a refresh or the lockout's end.
--- @field accepted boolean Whether the device took the password since it was given.
local Connection = {}
Connection.__index = Connection

Connection.STATUS = STATUS

--- Whether a decoded value is a JSON array (or empty), which a delta sends whole.
--- @param value table The decoded value.
--- @return boolean array True for an array or an empty table.
local function isArray(value)
  return #value > 0 or next(value) == nil
end

--- Merge a NotifyStatus delta into a status table, removing keys sent as null.
--- Objects merge key by key; arrays replace the old value.
--- @param target table The table to update.
--- @param delta table The delta.
local function merge(target, delta)
  for k, v in pairs(delta) do
    if v == NULL then
      target[k] = nil
    elseif type(v) == "table" and not isArray(v) and type(target[k]) == "table" then
      merge(target[k], v)
    else
      target[k] = RpcClient.stripNulls(v)
    end
  end
end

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

--- Create a connection. accepts says whether the device that answered is the driver's, before any login is sent to it;
--- it stops the connection to one that isn't.
--- @param opts table { src: string, timerPrefix: string, onStatus: fun(text: string, connected: boolean), accepts?: fun(info: table): boolean, onSync?: fun(conn: ShellyConnection, connected: boolean), onComponents?: fun(conn: ShellyConnection), onChange?: fun(key: string, status: table|nil), onEvent?: fun(event: ShellyNotifyEvent), onLost?: fun(), newSocket?: fun(url: string): WebSocket }
--- @return ShellyConnection connection A new connection.
function Connection:new(opts)
  local instance = setmetatable({}, self)
  instance.opts = opts
  instance.timerPrefix = opts.timerPrefix
  instance.newSocket = opts.newSocket
    or function(url)
      -- Shelly signs each unit's certificate with its own CA, which the controller doesn't trust.
      return WebSocket:new(url, nil, url:match("^wss://") and { VERIFY_MODE = "none" } or nil)
    end
  instance.host = ""
  instance.passwordText = ""
  instance.info = nil
  instance.config = {}
  instance.status = {}
  instance.components = {}
  instance.readStatus = {}
  instance.connected = false
  instance.tlsPort = nil
  instance.knownTlsPort = nil
  instance.secure = false
  instance.synced = false
  instance.wssFailures = 0
  instance.plainTry = false
  instance.socket = nil
  instance.closing = false
  instance.connectAfterClose = false
  instance.generation = 0
  instance.delay = RECONNECT_FIRST_S
  instance.readWaits = {}
  instance.reloadDue = false
  instance.sleepy = false
  instance.held = false
  instance.accepted = false
  instance.rpc = RpcClient:new({
    src = opts.src,
    send = function(text)
      if instance.socket then
        instance.socket:Send(text)
      end
    end,
    password = function()
      return instance.passwordText
    end,
    -- A Shelly that sleeps drops the challenges it gave about a second after it wakes, without calling them stale.
    -- Whether it sleeps isn't known until it takes the password.
    forgetful = function()
      return instance.sleepy or not instance.accepted
    end,
    onNotify = function(method, params)
      -- A change told before the sync's full status would pass for a component's whole status, and that one has it
      -- anyway. An event is told only once.
      if instance.connected or method == "NotifyEvent" then
        instance:_notify(method, params)
      end
    end,
  })
  return instance
end

--- @private
function Connection:_setStatus(text, connected)
  self.opts.onStatus(text, connected)
end

--- @private
function Connection:_closeSocket()
  self.generation = self.generation + 1
  CancelTimer(self.timerPrefix .. "Handshake")
  for name in pairs(self.readWaits) do
    CancelTimer(self.timerPrefix .. name)
  end
  self.readWaits = {}
  self.reloadDue = false
  self.rpc:failAll("disconnected")
  self.readStatus = {}
  local socket = self.socket
  self.socket = nil
  if socket then
    -- The module keeps a socket under its URL until the close timer runs, so a
    -- new one for the same device waits for that.
    self.closing = true
    socket:delete(function()
      self.closing = false
      if self.connectAfterClose then
        self.connectAfterClose = false
        self:connect()
      end
    end)
  end
  if self.connected then
    self.connected = false
    if self.opts.onLost then
      self.opts.onLost()
    end
  end
end

--- Point the connection at a device and reconnect.
--- @param host string The device's IP address or host name.
--- @param password string The device password, or "" for none.
--- @param tlsPort? integer The port the device took encrypted connections on before, or nil to try plain first.
function Connection:configure(host, password, tlsPort)
  log:trace("Connection:configure(%s, %s)", host, not IsEmpty(password) and "****" or "")
  self.host = host or ""
  self.passwordText = password or ""
  self.held = false
  self.accepted = false
  self.rpc:resetAuth()
  self.tlsPort = tonumber(tlsPort)
  self.knownTlsPort = self.tlsPort
  self.wssFailures = 0
  self.plainTry = false
  self.delay = RECONNECT_FIRST_S
  self:connect()
end

--- Drop the socket and stop reconnecting.
function Connection:stop()
  CancelTimer(self.timerPrefix .. "Reconnect")
  self.connectAfterClose = false
  self:_closeSocket()
end

--- Open a fresh socket now.
function Connection:connect()
  self:stop()
  if IsEmpty(self.host) then
    self:_setStatus(STATUS.NOT_CONFIGURED, false)
    return
  end
  if self.closing then
    self.connectAfterClose = true
    self:_setStatus(STATUS.CONNECTING, false)
    return
  end
  local url = "ws://" .. self.host .. "/rpc"
  self.secure = self.tlsPort ~= nil and not self.plainTry
  self.synced = false
  if self.secure then
    local host = self.host:gsub(":%d+$", "")
    url = "wss://" .. host .. (self.tlsPort == 443 and "" or (":" .. self.tlsPort)) .. "/rpc"
  end
  -- Opening one takes a network binding and raises when none is free, which a retry may find.
  local ok, socket = pcall(self.newSocket, url)
  if not ok or not socket then
    log:error("Could not open a WebSocket to %s: %s", url, tostring(ok and "none made" or socket))
    if not ok then
      --#ifdef DRIVERCENTRAL
      diagnostics:captureError(tostring(socket), nil, "Shelly.Connection.Open")
      --#endif
    end
    self:_scheduleReconnect()
    return
  end
  local generation = self.generation
  local function current()
    return generation == self.generation
  end
  self.socket = socket
  -- The module empties buf before it calls Offline, so the device's answer to the upgrade is kept here.
  local parse = socket.parseHTTPPacket
  socket.parseHTTPPacket = function(s, ...)
    s.upgradeAnswer = s.buf
    return parse(s, ...)
  end
  local function established()
    if current() then
      -- The handshake timer runs on until the device answers the sync, so one that never answers is tried again.
      self:_sync()
    end
  end
  local function message(_, data)
    if current() then
      self.rpc:handleMessage(data)
    end
  end
  local function dropped()
    if current() then
      if self:_redirectedToHttps(socket) then
        return
      end
      log:info("Lost the connection to %s", self.host)
      self:_closeSocket()
      self:_scheduleReconnect()
    end
  end
  local offline, closed = dropped, dropped
  --#ifdef DRIVERCENTRAL
  -- The module catches what these raise and says nothing of it.
  established = diagnostics:wrap(established, "Shelly.WsEstablished")
  message = diagnostics:wrap(message, "Shelly.WsMessage")
  offline = diagnostics:wrap(offline, "Shelly.WsOffline")
  closed = diagnostics:wrap(closed, "Shelly.WsClosedByRemote")
  --#endif
  socket:SetEstablishedFunction(established)
  socket:SetProcessMessageFunction(message)
  socket:SetOfflineFunction(offline)
  socket:SetClosedByRemoteFunction(closed)
  self:_setStatus(STATUS.CONNECTING, false)
  SetTimer(self.timerPrefix .. "Handshake", HANDSHAKE_TIMEOUT_S * ONE_SECOND, function()
    if current() then
      self:_handshakeTimedOut(socket)
    end
  end)
  socket:Start()
end

--- If the device answered a plain upgrade with a redirect to HTTPS, connect
--- again over wss on the port the redirect names. The device may close the
--- socket after the redirect or leave it open, so both paths ask.
--- @private
--- @param socket table The socket the answer arrived on. Its upgradeAnswer is what the device sent before the
---   upgrade, kept by connect().
--- @return boolean redirected Whether the answer was a redirect to HTTPS.
function Connection:_redirectedToHttps(socket)
  local answer = socket.upgradeAnswer or ""
  local location = answer:match("^HTTP/1%.%d 30%d") and answer:match("\n[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]:%s*([^\r\n]*)")
  -- Only the port is taken, so a redirect can't send the connection to another host.
  local _, port = Https.parse(location)
  if (self.tlsPort and not self.plainTry) or not port then
    return false
  end
  log:info("%s accepts only encrypted connections; connecting on port %d", self.host, port)
  self.tlsPort = port
  self.plainTry = false
  self.wssFailures = 0
  self:connect()
  return true
end

--- @private
function Connection:_handshakeTimedOut(socket)
  if self:_redirectedToHttps(socket) then
    return
  end
  log:info("No answer from %s", self.host)
  self:_closeSocket()
  self:_scheduleReconnect()
end

--- @private
--- Wait for a device that sleeps to say it woke.
function Connection:_sleep()
  CancelTimer(self.timerPrefix .. "Reconnect")
  self.delay = RECONNECT_FIRST_S
  self:_setStatus(STATUS.SLEEPING, false)
end

--- @private
--- A connection ended or never came: try again later, or at the next wake of a device that sleeps.
function Connection:_scheduleReconnect()
  if self.synced then
    self.wssFailures = 0
  elseif self.plainTry then
    self.plainTry = false
  elseif self.secure then
    self.wssFailures = self.wssFailures + 1
    if self.wssFailures >= WSS_TRIES_BEFORE_PLAIN then
      log:info("No encrypted connection to %s after %d tries; trying plain once", self.host, self.wssFailures)
      self.wssFailures = 0
      self.plainTry = true
    end
  end
  if self.sleepy then
    self:_sleep()
    return
  end
  local wait = self.delay
  self.delay = math.min(self.delay * 2, RECONNECT_CAP_S)
  -- Armed before the status goes out, so a connect from the status callback cancels it.
  SetTimer(self.timerPrefix .. "Reconnect", wait * ONE_SECOND, function()
    self:connect()
  end)
  self:_setStatus(string.format(STATUS.OFFLINE, wait), false)
end

--- @private
function Connection:_failed(err)
  if err.code == -1 then
    return
  end
  if err.code == 401 then
    local text = IsEmpty(self.passwordText) and STATUS.PASSWORD_REQUIRED or STATUS.PASSWORD_INCORRECT
    log:warn("%s: %s", self.host, text)
    self:stop()
    -- With no password no login is sent, so asking again costs nothing; a refused one is held.
    self.held = not IsEmpty(self.passwordText)
    self:_setStatus(text, false)
    return
  end
  if err.code == 429 then
    self:stop()
    self.held = true
    self:_setStatus(string.format(STATUS.LOCKED_OUT, LOCKOUT_WAIT_S), false)
    SetTimer(self.timerPrefix .. "Reconnect", LOCKOUT_WAIT_S * ONE_SECOND, function()
      self.held = false
      self:connect()
    end)
    return
  end
  log:error("%s answered error %s: %s", self.host, err.code, err.message)
  self:_closeSocket()
  self:_scheduleReconnect()
end

--- Stop and show why when the device refuses the login while connected, as after its password changes: it checks each
--- request on its own. A 429 is left to the caller, as another client's failed logins bring it too.
--- @private
--- @param err any What the call was rejected with.
--- @param generation integer The generation the call was made in.
--- @return boolean refused Whether it was the login.
function Connection:_refused(err, generation)
  if generation ~= self.generation or Select(err, "code") ~= 401 then
    return false
  end
  self:_failed(err)
  return true
end

--- Try a read the device answered with an error again later, as nothing else asks for it until the next reconnect.
--- @private
--- @param name string The name of its timer.
--- @param what string What it reads, for the log.
--- @param err RpcError
--- @param read fun(self: ShellyConnection)
function Connection:_readLater(name, what, err, read)
  local wait = self.readWaits[name]
  if not wait then
    wait = RECONNECT_FIRST_S
    log:warn("Could not read the Shelly's %s, trying again until it answers: %s", what, tostring(err.message))
  end
  self.readWaits[name] = math.min(wait * 2, RECONNECT_CAP_S)
  SetTimer(self.timerPrefix .. name, wait * ONE_SECOND, function()
    read(self)
  end)
end

--- Carry the dynamic components' entries from the table a fresh GetConfig or GetStatus result replaces, which leaves
--- them out, so they stay as last known until the next read of them says otherwise. A config not known yet, after a
--- restart, comes from the components restored.
--- @private
--- @param result table A Shelly.GetConfig or Shelly.GetStatus result.
--- @param previous table The config or status it replaces.
--- @param restored? boolean Whether to fall back on the restored components' config.
--- @return table result The same table.
function Connection:_withComponents(result, previous, restored)
  -- Another device, as at an address the driver is given next, doesn't get this one's components.
  if Select(self.info, "mac") ~= self.componentsMac then
    return result
  end
  for _, component in ipairs(self.components) do
    if result[component.key] == nil then
      result[component.key] = previous[component.key]
        or (restored and type(component.config) == "table" and RpcClient.stripNulls(component.config) or nil)
    end
  end
  return result
end

--- Take the dynamic components a restarted driver kept, so its first sync, before they're read again, doesn't take
--- them for removed. They're used only while the device with that MAC answers.
--- @param mac string|nil The MAC of the device they're from.
--- @param components ShellyComponent[]|nil Their keys and config.
function Connection:restoreComponents(mac, components)
  self.componentsMac = mac
  self.components = type(components) == "table" and components or {}
end

--- @private
--- @param config table|nil A Shelly.GetConfig result.
function Connection:_takeConfig(config)
  CancelTimer(self.timerPrefix .. "Settings")
  self.readWaits.Settings = nil
  self.config = self:_withComponents(config or {}, self.config, true)
end

--- Read the device's settings, then its full status. An error ends the connection, and the next one reads them.
--- @private
--- @param done fun() Called once both are read.
function Connection:_read(done)
  local generation = self.generation
  local function onFail(err)
    if generation == self.generation then
      self:_failed(err)
    end
  end
  self.rpc:call("Shelly.GetConfig"):next(function(config)
    if generation ~= self.generation then
      return
    end
    self:_takeConfig(config)
    self.rpc:call("Shelly.GetStatus"):next(function(status)
      if generation == self.generation then
        self.status = self:_withComponents(status or {}, self.status)
        done()
      end
    end, onFail)
  end, onFail)
end

--- @private
function Connection:_sync()
  local generation = self.generation
  -- Without the login, as another device may answer here now. The challenge is kept for the calls after it: a Shelly
  -- counts each one it gave for an hour, and takes no login while it has too many.
  self.rpc:call("Shelly.GetDeviceInfo", nil, true):next(function(info)
    if generation ~= self.generation then
      return
    end
    info = info or {}
    if self.opts.accepts and not self.opts.accepts(info) then
      -- A redirect that led to this one says nothing of the driver's own, which may wake at the address next.
      self.tlsPort = self.knownTlsPort
      return
    end
    self.info = info
    self:_read(function()
      self.connected = true
      self.synced = true
      self.accepted = true
      self.wssFailures = 0
      if not self.secure then
        -- A plain answer means the unit takes plain connections now.
        self.tlsPort = nil
      end
      self.knownTlsPort = self.tlsPort
      self.plainTry = false
      self.delay = RECONNECT_FIRST_S
      CancelTimer(self.timerPrefix .. "Handshake")
      self:_setStatus(STATUS.CONNECTED, true)
      if self.opts.onSync then
        self.opts.onSync(self, true)
      end
      if self.reloadDue then
        self.reloadDue = false
        self:reloadConfig()
      else
        self:loadComponents()
      end
    end)
  end, function(err)
    if generation == self.generation then
      self:_failed(err)
    end
  end)
end

--- Read the settings and the full status again, as after a reconnect.
function Connection:refresh()
  if not (self.socket and self.connected) then
    self.held = false
    self:connect()
    return
  end
  self:_read(function()
    if self.opts.onSync then
      self.opts.onSync(self, false)
    end
    self:loadComponents()
  end)
end

--- Whether the connection is open and the device answered a full sync on it.
--- @return boolean connected
function Connection:isConnected()
  return self.socket ~= nil and self.connected == true
end

--- Call a method on the device over the open connection.
--- @param method string The method, such as Switch.Set.
--- @param params? table The method's params.
--- @return Deferred result Resolves with the result, rejects with an RpcError; code -1 while the device isn't connected.
function Connection:call(method, params)
  if not self:isConnected() then
    return deferred.new():reject({ code = -1, message = "not connected" })
  end
  local generation = self.generation
  return self.rpc:call(method, params):next(nil, function(err)
    self:_refused(err, generation)
    return deferred.new():reject(err)
  end)
end

--- Read the device's settings again, as after it reports a change to them.
function Connection:reloadConfig()
  if not self:isConnected() then
    self.reloadDue = self.socket ~= nil
    return
  end
  local generation = self.generation
  self.rpc:call("Shelly.GetConfig"):next(function(config)
    if generation == self.generation then
      self:_takeConfig(config)
      if self.opts.onSync then
        self.opts.onSync(self, false)
      end
      self:loadComponents()
    end
    return nil
  end, function(err)
    if not self:_refused(err, generation) and generation == self.generation then
      self:_readLater("Settings", "changed settings", err, self.reloadConfig)
    end
    return nil
  end)
end

--- Read the device's dynamic components, such as the virtual ones made in its app, a page at a time, then hand them to
--- onComponents. Their config and status join the rest, and a change to which there are or to their config syncs
--- again: GetConfig and GetStatus leave out the dynamic ones, such as BLU devices and presence zones. A device that
--- sleeps isn't asked, so it can go back to sleep, and one whose firmware has no dynamic components answers that it has
--- no handler for this, which leaves them unread. Any other error is tried again.
function Connection:loadComponents()
  if not self.opts.onComponents or self.sleepy or not self:isConnected() then
    return
  end
  CancelTimer(self.timerPrefix .. "Components")
  local generation = self.generation
  -- A newer load, after a component is added while this one runs, wins over this one.
  self.componentLoads = (self.componentLoads or 0) + 1
  local load = self.componentLoads
  local found = {}
  local function page(offset)
    local params = { offset = offset, dynamic_only = true, include = { "config", "status" } }
    return self.rpc:call("Shelly.GetComponents", params):next(function(result)
      if generation ~= self.generation or load ~= self.componentLoads then
        return nil
      end
      local list = Select(result, "components")
      list = type(list) == "table" and list or {}
      for _, component in ipairs(list) do
        if type(component) == "table" and type(component.key) == "string" then
          if component.key:match("^bthomedevice:") and type(component.config) == "table" then
            -- A BLU device's key is its Shelly BLU's to hold; none is kept here, should a Shelly ever send it.
            component.config.key = nil
          end
          if type(component.status) == "table" then
            -- Taken as its page comes: what the device reports before the last page is newer, and may hold only what
            -- changed.
            local status = RpcClient.stripNulls(component.status)
            if not same(self.status[component.key], status) then
              self.status[component.key] = status
              self.readStatus[component.key] = true
            end
          end
          found[#found + 1] = component
        end
      end
      local total = tointeger(Select(result, "total"))
      local after = (tointeger(Select(result, "offset")) or offset) + #list
      if total and #list > 0 and after < total then
        return page(after)
      end
      local changed = false
      local now = {}
      for _, component in ipairs(found) do
        now[component.key] = true
        if type(component.config) == "table" then
          local config = RpcClient.stripNulls(component.config)
          if not same(self.config[component.key], config) then
            self.config[component.key] = config
            changed = true
          end
        end
        if type(component.status) == "table" then
          component.status = self.status[component.key]
        end
      end
      local read = self.readStatus
      self.readStatus = {}
      self.readWaits.Components = nil
      for _, component in ipairs(self.components) do
        if not now[component.key] then
          self.config[component.key] = nil
          self.status[component.key] = nil
          changed = true
        end
      end
      for key in pairs(read) do
        -- Listed by a read that didn't get to its end, and gone since.
        if not now[key] then
          self.status[key] = nil
          changed = true
        end
      end
      self.components = found
      self.componentsMac = Select(self.info, "mac")
      self.opts.onComponents(self)
      if changed and self.opts.onSync then
        self.opts.onSync(self, false)
      elseif self.opts.onChange then
        for _, component in ipairs(found) do
          if read[component.key] then
            self.opts.onChange(component.key, self.status[component.key])
          end
        end
      end
      return nil
    end)
  end
  page(0):next(nil, function(err)
    if type(err) ~= "table" then
      -- An error raised in what the driver does with them, which a retry would only raise again.
      error(err, 0)
    end
    if self:_refused(err, generation) or generation ~= self.generation or load ~= self.componentLoads then
      return nil
    end
    if tostring(err.message):find("No handler", 1, true) then
      log:debug("The Shelly has no dynamic components: %s", err.message)
      local mac = Select(self.info, "mac")
      if mac ~= self.componentsMac then
        self.components, self.componentsMac = {}, mac
        self.opts.onComponents(self)
      end
      return nil
    end
    self:_readLater("Components", "dynamic components", err, self.loadComponents)
    return nil
  end)
end

--- Tell whether the device sleeps between reports.
--- @param sleepy boolean
function Connection:setSleepy(sleepy)
  self.sleepy = sleepy == true
  if self.sleepy and not self.held and not self.socket and Timer[self.timerPrefix .. "Reconnect"] then
    self:_sleep()
  end
end

--- The device woke: connect, unless a connection is open or under way, or the device refused the login: a wake
--- must not send a refused password again, nor cut a lockout's wait short.
function Connection:wake()
  if not self.held and not self.socket and not self.closing then
    self:connect()
  end
end

--- Apply a report that arrived another way, as if the device had sent it on the socket.
--- @param method string NotifyStatus or NotifyEvent.
--- @param params table The notification's params.
function Connection:apply(method, params)
  self:_notify(method, params)
end

--- Apply a notification from the device.
--- @param method string NotifyStatus, NotifyFullStatus or NotifyEvent.
--- @param params table The notification's params.
function Connection:_notify(method, params)
  if method == "NotifyStatus" or method == "NotifyFullStatus" then
    for key, value in pairs(params) do
      if key ~= "ts" then
        if method == "NotifyFullStatus" or value == NULL or type(self.status[key]) ~= "table" then
          self.status[key] = value ~= NULL and RpcClient.stripNulls(value) or nil
        else
          merge(self.status[key], value)
        end
        if self.opts.onChange then
          self.opts.onChange(key, self.status[key])
        end
      end
    end
  elseif method == "NotifyEvent" then
    for _, event in ipairs(type(params.events) == "table" and params.events or {}) do
      if self.opts.onEvent then
        self.opts.onEvent(RpcClient.stripNulls(event))
      end
    end
  end
end

return Connection
