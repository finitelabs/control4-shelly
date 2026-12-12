-- Tests for src/shelly/connection.lua.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_connection.lua

local T = require("testlib")

require("c4_shim")

-- Tests for src/shelly/connection.lua: the connect sequence, live status,
-- reconnect backoff, and how password and lockout answers stop the retries.
-- A fake socket stands in for the WebSocket module and answers the way a
-- Gen2+ device does.
do
  require("drivers-common-public.global.timer")

  local JSON = require("JSON")
  local Connection = require("shelly.connection")

  local FakeSocket = {}
  FakeSocket.__index = FakeSocket

  local function newHarness(opts)
    opts = opts or {}
    local h = { sockets = {}, statuses = {}, syncs = {}, changes = {}, events = {}, lost = 0 }
    h.conn = Connection:new({
      src = "c4-test",
      timerPrefix = "Test",
      onStatus = function(text, connected)
        h.statuses[#h.statuses + 1] = { text = text, connected = connected }
      end,
      onSync = function(_, connected)
        h.syncs[#h.syncs + 1] = connected
      end,
      onChange = function(key, status)
        h.changes[#h.changes + 1] = { key = key, status = status }
      end,
      onEvent = function(event)
        h.events[#h.events + 1] = event
      end,
      onLost = function()
        h.lost = h.lost + 1
      end,
      onComponents = opts.components and function(conn)
        h.components = conn.components
      end or nil,
      newSocket = function(url)
        if opts.poolFull then
          error("no free network binding")
        end
        local s = setmetatable({ url = url, sent = {}, buf = "", deferDelete = opts.deferDelete }, FakeSocket)
        h.sockets[#h.sockets + 1] = s
        return s
      end,
    })
    function h.status()
      return h.statuses[#h.statuses].text
    end
    function h.socket()
      return h.sockets[#h.sockets]
    end
    return h
  end

  function FakeSocket:SetEstablishedFunction(f)
    self.established = f
  end
  function FakeSocket:SetProcessMessageFunction(f)
    self.message = f
  end
  function FakeSocket:SetOfflineFunction(f)
    self.offline = f
  end
  function FakeSocket:SetClosedByRemoteFunction(f)
    self.closedByRemote = f
  end
  function FakeSocket:Start()
    self.started = true
  end
  function FakeSocket:Send(text)
    self.sent[#self.sent + 1] = JSON:decode(text)
  end
  function FakeSocket:delete(onComplete)
    self.deleted = true
    if self.deferDelete then
      self.finishDelete = onComplete
    elseif onComplete then
      onComplete()
    end
  end
  function FakeSocket:last()
    return self.sent[#self.sent]
  end
  function FakeSocket:reply(result)
    self.message(self, JSON:encode({ id = self:last().id, src = "dev", result = result }))
  end
  --- Answer a request that isn't the newest.
  function FakeSocket:replyTo(frame, result)
    self.message(self, JSON:encode({ id = frame.id, src = "dev", result = result }))
  end
  function FakeSocket:fail(code, message)
    self.message(self, JSON:encode({ id = self:last().id, src = "dev", error = { code = code, message = message } }))
  end
  function FakeSocket:notify(text)
    self.message(self, text)
  end

  local INFO = {
    id = "shellyplus1pm-02000000c0de",
    mac = "02000000C0DE",
    model = "SNSW-001P16EU",
    gen = 2,
    app = "Plus1PM",
    ver = "1.4.4",
  }

  --- Run the connect sequence to Connected on the current socket.
  local function sync(h, status, info)
    local s = h.socket()
    s.established(s)
    s:reply(info or INFO)
    s:reply({ sys = { device = { name = "Porch" } } })
    s:reply(status or { ["switch:0"] = { id = 0, output = false, apower = 0 }, wifi = { rssi = -60 } })
  end

  local function challenge(nonce)
    return JSON:encode({
      auth_type = "digest",
      nonce = nonce or "Tk9OQ0U=",
      realm = "shellyplus1pm-02000000c0de",
      algorithm = "SHA-256",
    })
  end

  local function timerPending(name)
    return Timer["Test" .. name] ~= nil
  end

  T.section("not configured")
  do
    local h = newHarness()
    h.conn:configure("", "")
    T.eq("status", h.status(), Connection.STATUS.NOT_CONFIGURED)
    T.eq("no socket", #h.sockets, 0)
  end

  T.section("no network binding free")
  do
    local diagnostics = require("lib.diagnostics")
    local captured = {}
    local capture = diagnostics.captureError
    function diagnostics.captureError(_, message, _, source)
      captured[#captured + 1] = { message = message, source = source }
    end
    local h = newHarness({ poolFull = true })
    local ok = pcall(h.conn.configure, h.conn, "192.0.2.10", "")
    diagnostics.captureError = capture
    T.truthy("doesn't raise", ok)
    T.truthy("tries again later", timerPending("Reconnect"))
    T.eq("and is reported", captured[1] and captured[1].source, "Shelly.Connection.Open")
    T.truthy(
      "with what was raised",
      tostring(captured[1] and captured[1].message):find("no free network binding", 1, true)
    )
    h.conn:stop()
  end

  T.section("a device that opens the socket but never answers")
  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    local s = h.socket()
    s.established(s)
    T.eq("is asked for its info", s:last().method, "Shelly.GetDeviceInfo")
    T.truthy("and given the handshake's time to answer", timerPending("Handshake"))
    ShimFireTimers()
    T.truthy("then tried again", #h.sockets > 1 or timerPending("Reconnect"))
    h.conn:stop()
  end

  T.section("connect sequence")
  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    local s = h.socket()
    T.eq("url", s.url, "ws://192.0.2.10/rpc")
    T.truthy("started", s.started)
    T.eq("connecting", h.status(), Connection.STATUS.CONNECTING)
    s.established(s)
    T.eq("asks for device info first", s:last().method, "Shelly.GetDeviceInfo")
    s:reply(INFO)
    T.eq("then config", s:last().method, "Shelly.GetConfig")
    s:reply({ sys = {} })
    T.eq("then status", s:last().method, "Shelly.GetStatus")
    s:reply({ ["switch:0"] = { output = false }, wifi = { rssi = -60 } })
    T.eq("connected", h.status(), Connection.STATUS.CONNECTED)
    T.eq("connected flag", h.statuses[#h.statuses].connected, true)
    T.eq("onSync says connected", h.syncs[1], true)
    T.eq("info kept", h.conn.info.app, "Plus1PM")
    T.eq("status kept by key", h.conn.status["switch:0"].output, false)
    T.falsy("handshake timer canceled", timerPending("Handshake"))
  end

  T.section("live status")
  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    sync(h, { ["switch:0"] = { output = false, apower = 0, timer_duration = 60 }, wifi = { rssi = -60 } })
    local s = h.socket()
    s:notify(
      '{"src":"dev","dst":"c4-test","method":"NotifyStatus","params":{"ts":2,"switch:0":{"output":true,"apower":12.5,"timer_duration":null}}}'
    )
    local sw = h.conn.status["switch:0"]
    T.eq("delta applied", sw.output, true)
    T.eq("delta number", sw.apower, 12.5)
    T.eq("null removes the key", sw.timer_duration, nil)
    T.eq("change reported", h.changes[1].key, "switch:0")
    T.eq("ts is not a component", #h.changes, 1)
    s:notify('{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"temperature":{"tC":40.1,"tF":104.2}}}}')
    s:notify('{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"temperature":null}}}')
    T.eq("null removes a nested table", h.conn.status["switch:0"].temperature, nil)
    s:notify('{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"errors":["overtemp","overpower"]}}}')
    s:notify('{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"errors":["overpower"]}}}')
    T.eq("an array replaces the old one", table.concat(h.conn.status["switch:0"].errors, ","), "overpower")
    s:notify('{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"errors":[]}}}')
    T.eq("an empty array clears it", #h.conn.status["switch:0"].errors, 0)
    s:notify('{"src":"dev","method":"NotifyFullStatus","params":{"ts":3,"switch:0":{"output":false}}}')
    T.eq("full status replaces", h.conn.status["switch:0"].apower, nil)
    s:notify('{"src":"dev","method":"NotifyStatus","params":{"ts":4,"input:0":{"state":true}}}')
    T.eq("new component added", h.conn.status["input:0"].state, true)
    s:notify(
      '{"src":"dev","method":"NotifyEvent","params":{"ts":5,"events":[{"component":"input:0","id":0,"event":"single_push","ts":5}]}}'
    )
    T.eq("event delivered", h.events[1].event, "single_push")
    h.conn:refresh()
    T.eq("refresh reads status", s:last().method, "Shelly.GetStatus")
    s:reply({ ["switch:0"] = { output = true } })
    T.eq("refresh replaces status", h.conn.status["switch:0"].output, true)
    T.eq("refresh is not a new connection", h.syncs[2], false)
  end

  T.section("reconnect")
  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    sync(h)
    local first = h.socket()
    first.offline(first)
    T.eq("lost reported", h.lost, 1)
    T.truthy("old socket deleted", first.deleted)
    T.eq("retry status", h.status(), string.format(Connection.STATUS.OFFLINE, 5))
    T.truthy("reconnect armed", timerPending("Reconnect"))
    ShimFireTimers()
    T.eq("new socket", #h.sockets, 2)
    local second = h.socket()
    second.offline(second)
    T.eq("lost only once while down", h.lost, 1)
    T.eq("backoff doubles", h.status(), string.format(Connection.STATUS.OFFLINE, 10))
    ShimFireTimers()
    sync(h)
    T.eq("onSync on reconnect says connected", h.syncs[#h.syncs], true)
    h.socket().offline(h.socket())
    T.eq("backoff resets after a sync", h.status(), string.format(Connection.STATUS.OFFLINE, 5))
    first.message(first, '{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"output":true}}}')
    T.eq("an old socket's frames are ignored", h.conn.status["switch:0"].output, false)
  end

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    for _ = 1, 8 do
      h.socket().offline(h.socket())
      ShimFireTimers()
    end
    h.socket().offline(h.socket())
    T.eq("backoff caps at five minutes", h.status(), string.format(Connection.STATUS.OFFLINE, 300))
  end

  do
    local h = newHarness({ deferDelete = true })
    h.conn:configure("192.0.2.10", "")
    local first = h.socket()
    h.conn:configure("192.0.2.11", "")
    T.eq("waits for the old socket to close", #h.sockets, 1)
    first.finishDelete()
    T.eq("then opens the new one", h.socket().url, "ws://192.0.2.11/rpc")
  end

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    local s = h.socket()
    s.established(s)
    T.truthy("a call is waiting", next(h.conn.rpc.pending) ~= nil)
    s.offline(s)
    T.eq("a lost socket fails the waiting calls", next(h.conn.rpc.pending), nil)
  end

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    h.socket().offline(h.socket())
    ShimFireTimers()
    h.socket().offline(h.socket())
    T.eq("backoff grew", h.status(), string.format(Connection.STATUS.OFFLINE, 10))
    h.conn:configure("192.0.2.11", "")
    h.socket().offline(h.socket())
    T.eq("a new address starts the backoff over", h.status(), string.format(Connection.STATUS.OFFLINE, 5))
  end

  T.section("password")
  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    local s = h.socket()
    s.established(s)
    s:reply(INFO)
    s:fail(401, challenge())
    T.eq("password required", h.status(), Connection.STATUS.PASSWORD_REQUIRED)
    T.falsy("no reconnect without a password", timerPending("Reconnect"))
    ShimFireTimers()
    T.eq("no new socket", #h.sockets, 1)
  end

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "wrong")
    local s = h.socket()
    s.established(s)
    s:reply(INFO)
    s:fail(401, challenge())
    T.eq("retried with auth", s:last().auth ~= nil, true)
    s:fail(401, challenge("Tk9OQ0UtMg=="))
    T.eq("password incorrect", h.status(), Connection.STATUS.PASSWORD_INCORRECT)
    T.falsy("no reconnect with a wrong password", timerPending("Reconnect"))
    h.conn:configure("192.0.2.10", "right")
    T.eq("a new password reconnects", #h.sockets, 2)
    T.eq("and starts without a stale challenge", h.conn.rpc.challenge, nil)
  end

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "pw")
    local s = h.socket()
    s.established(s)
    s:fail(429, "Too many failed attempts")
    T.eq("locked out", h.status(), string.format(Connection.STATUS.LOCKED_OUT, 60))
    T.truthy("the socket closes during the lockout", s.deleted)
    T.truthy("retries after the lockout", timerPending("Reconnect"))
    ShimFireTimers()
    T.eq("reconnects after the wait", #h.sockets, 2)
  end

  -- A battery Shelly's webhook wakes the connection at each report; the device counts every refused login.
  do
    local h = newHarness()
    h.conn:setSleepy(true)
    h.conn:configure("192.0.2.10", "wrong")
    local s = h.socket()
    s.established(s)
    s:reply(INFO)
    s:fail(401, challenge())
    s:fail(401, challenge("Tk9OQ0UtMg=="))
    T.eq("a sleeping device's wrong password", h.status(), Connection.STATUS.PASSWORD_INCORRECT)
    h.conn:wake()
    h.conn:wake()
    T.eq("a wake sends the refused password no second time", #h.sockets, 1)
    T.eq("and the status stays", h.status(), Connection.STATUS.PASSWORD_INCORRECT)
    h.conn:refresh()
    T.eq("Refresh Device tries again", #h.sockets, 2)
    s = h.socket()
    s.established(s)
    s:reply(INFO)
    s:fail(401, challenge())
    s:fail(401, challenge("Tk9OQ0UtMw=="))
    h.conn:wake()
    T.eq("and a second refusal holds again", #h.sockets, 2)
    h.conn:configure("192.0.2.10", "right")
    T.eq("a new password connects", #h.sockets, 3)
    h.socket().offline(h.socket())
    h.conn:wake()
    T.eq("and a wake connects again after it", #h.sockets, 4)
  end

  do
    local h = newHarness()
    h.conn:setSleepy(true)
    h.conn:configure("192.0.2.10", "")
    local s = h.socket()
    s.established(s)
    s:reply(INFO)
    s:fail(401, challenge())
    T.eq("a sleeping device with no password typed", h.status(), Connection.STATUS.PASSWORD_REQUIRED)
    h.conn:wake()
    T.eq("is asked again at a wake, as no login is sent", #h.sockets, 2)
  end

  do
    local h = newHarness()
    h.conn:setSleepy(true)
    h.conn:configure("192.0.2.10", "pw")
    local s = h.socket()
    s.established(s)
    s:fail(429, "Too many failed attempts")
    h.conn:wake()
    T.eq("a wake during the lockout opens no socket", #h.sockets, 1)
    T.truthy("and leaves the wait running", timerPending("Reconnect"))
    T.eq("with its status", h.status(), string.format(Connection.STATUS.LOCKED_OUT, 60))
    h.conn:setSleepy(true)
    T.truthy("as does hearing again that the device sleeps", timerPending("Reconnect"))
    ShimFireTimers()
    T.eq("the wait's end connects", #h.sockets, 2)
    h.socket().offline(h.socket())
    T.eq("asleep", h.status(), Connection.STATUS.SLEEPING)
    h.conn:wake()
    T.eq("and a wake connects after it", #h.sockets, 3)
  end

  T.section("a unit that accepts only encrypted connections")
  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    T.eq("plain first", h.socket().url, "ws://192.0.2.10/rpc")
    h.socket().upgradeAnswer = "HTTP/1.1 301 Moved Permanently\r\nLocation: https://192.0.2.10/rpc\r\n\r\n"
    ShimFireTimers()
    T.eq("a redirect to HTTPS connects again at once", #h.sockets, 2)
    T.eq("over wss on 443", h.socket().url, "wss://192.0.2.10/rpc")
    T.eq("and kept on the connection", h.conn.tlsPort, 443)
    T.truthy("the plain socket is closed", h.sockets[1].deleted)
    sync(h)
    T.eq("and it connects there", h.status(), Connection.STATUS.CONNECTED)
    h.socket().offline(h.socket())
    ShimFireTimers()
    T.eq("a reconnect stays on wss", h.socket().url, "wss://192.0.2.10/rpc")
  end

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10:18101", "")
    local s = h.socket()
    s.upgradeAnswer = "HTTP/1.1 302 Found\r\nLocation: https://203.0.113.9:18443/rpc\r\n\r\n"
    s.closedByRemote(s)
    T.eq("a redirect then a close is followed too", #h.sockets, 2)
    T.eq("to the port it names, at the driver's own host", h.socket().url, "wss://192.0.2.10:18443/rpc")
    T.eq("kept", h.conn.tlsPort, 18443)
  end

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "", 443)
    T.eq("a port known from before connects over wss straight away", h.socket().url, "wss://192.0.2.10/rpc")
    h.socket().upgradeAnswer = "HTTP/1.1 301 Moved Permanently\r\nLocation: https://192.0.2.10/rpc\r\n\r\n"
    ShimFireTimers()
    T.eq("a redirect on wss isn't followed again", h.status(), string.format(Connection.STATUS.OFFLINE, 5))
    h.conn:configure("192.0.2.10", "")
    T.eq("configured without one, plain again", h.socket().url, "ws://192.0.2.10/rpc")
  end

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "wrong", 443)
    local s = h.socket()
    s.established(s)
    s:reply(INFO)
    s:fail(401, challenge())
    T.eq("over wss, the password is answered the same way", s:last().auth ~= nil, true)
    s:fail(401, challenge("Tk9OQ0UtMg=="))
    T.eq("and a wrong one shows", h.status(), Connection.STATUS.PASSWORD_INCORRECT)
  end

  T.section("a unit known to take encrypted connections that stops answering on wss")
  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "", 443)
    for i = 1, 3 do
      T.eq("wss try " .. i, h.socket().url, "wss://192.0.2.10/rpc")
      h.socket().offline(h.socket())
      ShimFireTimers()
    end
    T.eq("after three failed wss tries, one plain try", h.socket().url, "ws://192.0.2.10/rpc")
    h.socket().offline(h.socket())
    ShimFireTimers()
    T.eq("which failing too, wss again", h.socket().url, "wss://192.0.2.10/rpc")
    T.eq("with the port kept", h.conn.tlsPort, 443)
    for _ = 1, 3 do
      h.socket().offline(h.socket())
      ShimFireTimers()
    end
    T.eq("and plain once more after three more", h.socket().url, "ws://192.0.2.10/rpc")
    sync(h)
    T.eq("a plain answer connects", h.status(), Connection.STATUS.CONNECTED)
    T.eq("and forgets the port", h.conn.tlsPort, nil)
    h.socket().offline(h.socket())
    ShimFireTimers()
    T.eq("so the reconnect is plain", h.socket().url, "ws://192.0.2.10/rpc")
  end

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "", 8443)
    for _ = 1, 3 do
      h.socket().offline(h.socket())
      ShimFireTimers()
    end
    T.eq("a plain try", h.socket().url, "ws://192.0.2.10/rpc")
    h.socket().upgradeAnswer = "HTTP/1.1 301 Moved Permanently\r\nLocation: https://192.0.2.10:9443/rpc\r\n\r\n"
    h.socket().closedByRemote(h.socket())
    T.eq("that is redirected goes back to wss at once, on the port named", h.socket().url, "wss://192.0.2.10:9443/rpc")
    T.eq("which is kept", h.conn.tlsPort, 9443)
  end

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "", 443)
    for i = 1, 5 do
      sync(h)
      h.socket().offline(h.socket())
      ShimFireTimers()
      T.eq("a unit that answers on wss and then drops stays on wss, drop " .. i, h.socket().url, "wss://192.0.2.10/rpc")
    end
    h.socket().offline(h.socket())
    ShimFireTimers()
    h.socket().offline(h.socket())
    ShimFireTimers()
    T.eq("a drop after connecting doesn't count as a failed try", h.socket().url, "wss://192.0.2.10/rpc")
  end

  T.section("handshake")

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    ShimFireTimers()
    T.eq("silence is retried", h.status(), string.format(Connection.STATUS.OFFLINE, 5))
  end

  T.section("a connect from the Offline status")
  do
    local h = newHarness()
    local moved = false
    local onStatus = h.conn.opts.onStatus
    h.conn.opts.onStatus = function(text, connected)
      onStatus(text, connected)
      -- As the driver does when it finds the device at a new address.
      if text:find("^Offline") and not moved then
        moved = true
        h.conn:configure("192.0.2.41", "")
      end
    end
    h.conn:configure("192.0.2.10", "")
    local s = h.socket()
    s.offline(s)
    T.eq("connects to the new address", h.socket().url, "ws://192.0.2.41/rpc")
    T.falsy("no reconnect left over from the drop", timerPending("Reconnect"))
  end

  T.section("settings read again")
  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    sync(h)
    local s = h.socket()
    local syncs = #h.syncs
    h.conn:reloadConfig()
    T.eq("asks for the settings", s:last().method, "Shelly.GetConfig")
    s:reply({ ["switch:0"] = { id = 0, name = "Porch Light" } })
    T.eq("applies them", h.conn.config["switch:0"].name, "Porch Light")
    T.eq("and tells the driver, as no new connect", h.syncs[#h.syncs], false)
    T.eq("once", #h.syncs, syncs + 1)

    local sent = #s.sent
    h.conn:reloadConfig()
    local old = s
    old.offline(old)
    syncs = #h.syncs
    old:reply({ ["switch:0"] = { id = 0, name = "Stale" } })
    T.eq("an answer from a dropped connection is ignored", h.conn.config["switch:0"].name, "Porch Light")
    T.eq("and tells the driver nothing", #h.syncs, syncs)
    T.truthy("the read was sent before the drop", #old.sent == sent + 1)

    local before = #h.socket().sent
    local waiting = 0
    for _ in pairs(h.conn.rpc.pending) do
      waiting = waiting + 1
    end
    h.conn:reloadConfig()
    T.eq("nothing is asked while not connected", #h.socket().sent, before)
    local after = 0
    for _ in pairs(h.conn.rpc.pending) do
      after = after + 1
    end
    T.eq("and no call is left waiting", after, waiting)
  end

  T.section("a sleeping device")
  do
    local h = newHarness()
    h.conn:setSleepy(true)
    h.conn:configure("192.0.2.16", "")
    sync(h)
    local s = h.socket()
    s.closedByRemote(s)
    T.eq("shows Sleeping, not offline", h.status(), Connection.STATUS.SLEEPING)
    T.falsy("runs no reconnect", timerPending("Reconnect"))
    T.eq("keeps the last readings", h.conn.status["switch:0"].output, false)
    local sockets = #h.sockets
    h.conn:wake()
    T.eq("a wake connects", #h.sockets, sockets + 1)
    h.conn:wake()
    T.eq("once", #h.sockets, sockets + 1)
    h.socket().offline(h.socket())
    T.eq("asleep again before it answered", h.status(), Connection.STATUS.SLEEPING)
    T.falsy("still no reconnect", timerPending("Reconnect"))

    h.conn:apply("NotifyStatus", { ["switch:0"] = { output = true } })
    T.eq("a report from elsewhere updates the status", h.conn.status["switch:0"].output, true)
    T.eq("and is reported as a change", h.changes[#h.changes].key, "switch:0")
    h.conn:apply("NotifyEvent", { events = { { component = "flood:0", event = "alarm" } } })
    T.eq("and an event", h.events[#h.events].event, "alarm")
  end

  T.section("a device found to sleep while it retries")
  do
    local h = newHarness()
    h.conn:configure("192.0.2.16", "")
    h.socket().offline(h.socket())
    T.truthy("retries while not known to sleep", timerPending("Reconnect"))
    h.conn:setSleepy(true)
    T.eq("shows Sleeping once known", h.status(), Connection.STATUS.SLEEPING)
    T.falsy("and stops retrying", timerPending("Reconnect"))
  end

  T.section("dynamic components")
  do
    local h = newHarness({ components = true })
    h.conn:configure("192.0.2.17", "")
    sync(h)
    local s = h.socket()
    T.eq("after a full read, the dynamic components are asked", s:last().method, "Shelly.GetComponents")
    T.eq("only the dynamic ones", s:last().params.dynamic_only, true)
    T.eq("with config and status", table.concat(s:last().params.include, ","), "config,status")
    T.eq("from the first", s:last().params.offset, 0)
    s:reply({
      components = { { key = "boolean:200", config = { id = 200, name = "Gate" }, status = { value = true } } },
      offset = 0,
      total = 2,
    })
    T.eq("a page short of the total asks the next", s:last().params.offset, 1)
    T.eq("and hands nothing on yet", h.components, nil)
    s:reply({
      components = { { key = "button:201", config = { id = 201 }, status = {} } },
      offset = 1,
      total = 2,
    })
    T.eq("the last page hands them all on", #(h.components or {}), 2)
    T.eq("in order", Select(h.components, 2, "key"), "button:201")
    T.eq("their status joins the rest", Select(h.conn.status, "boolean:200", "value"), true)
    local asked = #s.sent
    h.conn:loadComponents()
    T.eq("asked again", #s.sent, asked + 1)
    s:fail(-114, "Method Shelly.GetComponents failed: No handler")
    T.eq("a device with none answers an error, and is left connected", h.conn:isConnected(), true)
    h.conn:setSleepy(true)
    h.conn:loadComponents()
    T.eq("a device that sleeps isn't asked", #s.sent, asked + 1)
  end
  do
    local h = newHarness({ components = true })
    h.conn:configure("192.0.2.19", "")
    sync(h)
    local s = h.socket()
    local older = s:last()
    h.conn:loadComponents()
    local newer = s:last()
    s:replyTo(newer, { components = { { key = "number:200", config = { id = 200 } } }, offset = 0, total = 1 })
    s:replyTo(older, { components = {}, offset = 0, total = 0 })
    T.eq("an older load that ends last doesn't win", Select(h.components, 1, "key"), "number:200")

    h.conn:reloadConfig()
    T.eq("a settings change reads the config", s:last().method, "Shelly.GetConfig")
    s:reply({})
    T.eq("then the components", s:last().method, "Shelly.GetComponents")
    s:reply({ components = {}, offset = 0, total = 0 })
    h.conn:refresh()
    s:reply({})
    T.eq("a refresh reads them too", s:last().method, "Shelly.GetComponents")
    s:reply({ components = {}, offset = 0, total = 0 })
    s.offline(s)
    ShimFireTimers()
    sync(h)
    T.eq("a reconnect reads them again", h.socket():last().method, "Shelly.GetComponents")
  end
  do
    local h = newHarness()
    h.conn:configure("192.0.2.18", "")
    sync(h)
    T.eq("a connection with no use for them doesn't ask", h.socket():last().method, "Shelly.GetStatus")
  end
  do
    T.section("dynamic components join the config, which GetConfig leaves them out of")
    local h = newHarness({ components = true })
    h.conn:configure("192.0.2.20", "")
    sync(h)
    local s = h.socket()
    local syncs = #h.syncs
    local zone = {
      key = "presencezone:200",
      config = { id = 200, name = "Room", enable = true },
      status = { id = 200, value = false, num_objects = 0 },
    }
    s:reply({ components = { zone }, offset = 0, total = 1 })
    T.eq("its config joins the rest", Select(h.conn.config, "presencezone:200", "name"), "Room")
    T.eq("its status too", Select(h.conn.status, "presencezone:200", "num_objects"), 0)
    T.eq("and the driver syncs again to see it", #h.syncs, syncs + 1)
    T.eq("not as a reconnect", h.syncs[#h.syncs], false)

    h.conn:loadComponents()
    s:reply({ components = { zone }, offset = 0, total = 1 })
    T.eq("the same again doesn't sync again", #h.syncs, syncs + 1)

    h.conn:reloadConfig()
    s:reply({ sys = {} })
    T.eq(
      "a fresh GetConfig keeps it until the components are read",
      Select(h.conn.config, "presencezone:200", "name"),
      "Room"
    )
    zone.config.name = "Desk"
    s:reply({ components = { zone }, offset = 0, total = 1 })
    T.eq("a changed config is taken", Select(h.conn.config, "presencezone:200", "name"), "Desk")
    T.eq("and synced", #h.syncs, syncs + 3)

    s:notify('{"src":"dev","method":"NotifyStatus","params":{"presencezone:200":{"value":true,"num_objects":1}}}')
    local changes = #h.changes
    h.conn:refresh()
    s:reply({ wifi = {} })
    T.eq(
      "a fresh GetStatus keeps its live status, not the last read's",
      Select(h.conn.status, "presencezone:200", "value"),
      true
    )
    s:reply({ components = { zone }, offset = 0, total = 1 })
    T.eq("the read's status is taken", Select(h.conn.status, "presencezone:200", "value"), false)
    T.eq("and reported as a change", Select(h.changes, changes + 1, "key"), "presencezone:200")
    T.eq("without a sync", #h.syncs, syncs + 4)

    h.conn:loadComponents()
    s:reply({ components = {}, offset = 0, total = 0 })
    T.eq("one that's gone leaves the config", h.conn.config["presencezone:200"], nil)
    T.eq("and the status", h.conn.status["presencezone:200"], nil)
    T.eq("and syncs", #h.syncs, syncs + 5)
  end
  do
    T.section("a BLU device's key in what a Shelly lists is not kept")
    local h = newHarness({ components = true })
    h.conn:configure("192.0.2.20", "")
    sync(h)
    local s = h.socket()
    -- No Shelly seen sends the key back; one that did would have it dropped here.
    s:reply({
      components = {
        {
          key = "bthomedevice:200",
          config = { id = 200, addr = "7c:c6:b6:00:00:40", name = "Tough", key = "00112233445566778899aabbccddeeff" },
          status = { id = 200, rssi = -50, key = true },
        },
        { key = "text:200", config = { id = 200, name = "Note", key = "kept" } },
      },
      offset = 0,
      total = 2,
    })
    T.eq("the device's config joins the rest", Select(h.conn.config, "bthomedevice:200", "name"), "Tough")
    T.eq("without its key", Select(h.conn.config, "bthomedevice:200", "key"), nil)
    T.eq("nor is it in the components handed on, which are kept", Select(h.components, 1, "config", "key"), nil)
    T.eq("that the Shelly has one still shows", Select(h.conn.status, "bthomedevice:200", "key"), true)
    T.eq("another component's own key field is left alone", Select(h.conn.config, "text:200", "key"), "kept")
    h.conn:stop()
  end
  do
    T.section("dynamic components kept over a restart")
    local zone = { key = "presencezone:200", config = { id = 200, name = "Room" } }
    local h = newHarness({ components = true })
    h.conn:restoreComponents(INFO.mac, { zone })
    h.conn:configure("192.0.2.22", "")
    sync(h)
    T.eq(
      "the first sync has the kept config before they're read",
      Select(h.conn.config, "presencezone:200", "name"),
      "Room"
    )

    local other = newHarness({ components = true })
    other.conn:restoreComponents("02000000BEEF", { zone })
    other.conn:configure("192.0.2.23", "")
    sync(other)
    T.eq("another device's aren't used", other.conn.config["presencezone:200"], nil)

    local moved = newHarness({ components = true })
    moved.conn:restoreComponents(INFO.mac, { zone })
    moved.conn:configure("192.0.2.24", "")
    local stranger = {}
    for k, v in pairs(INFO) do
      stranger[k] = v
    end
    stranger.mac = "02000000BEEF"
    sync(moved, nil, stranger)
    T.eq("a device answering at the address doesn't get them", moved.conn.config["presencezone:200"], nil)
    moved.conn:stop()
    moved.conn:configure("192.0.2.24", "")
    sync(moved)
    T.eq(
      "and they're still there when the driver's own device answers again",
      Select(moved.conn.config, "presencezone:200", "name"),
      "Room"
    )
  end
end

-- Tests for the WebSocket the connection opens to a Shelly, plain or encrypted.
do
  T.section("the WebSocket the connection opens")
  do
    local opened = {}
    package.loaded["drivers-common-public.module.websocket"] = {
      new = function(_, url, headers, wssOptions)
        opened[#opened + 1] = { url = url, headers = headers, wssOptions = wssOptions }
        return nil
      end,
    }
    package.loaded["shelly.connection"] = nil
    local Connection = require("shelly.connection")
    local conn = Connection:new({ src = "c4-test", timerPrefix = "Tls", onStatus = function() end })
    conn:configure("192.0.2.10", "")
    T.eq("plain", opened[1] and opened[1].url, "ws://192.0.2.10/rpc")
    T.eq("with no TLS options", opened[1] and opened[1].wssOptions, nil)
    conn:configure("192.0.2.10", "", 443)
    T.eq("encrypted", opened[2] and opened[2].url, "wss://192.0.2.10/rpc")
    T.eq(
      "without checking the certificate Shelly's own CA signed",
      opened[2] and opened[2].wssOptions and opened[2].wssOptions.VERIFY_MODE,
      "none"
    )
    conn:stop()
    package.loaded["drivers-common-public.module.websocket"] = nil
  end
end

-- Tests through the real WebSocket module: a Shelly that takes only encrypted
-- connections answers the plain upgrade with a redirect and closes the
-- connection, and the module empties its buffer before it reports the close.
do
  T.section("a redirect to HTTPS and a close, through the WebSocket module")
  do
    T.unload("^drivers%-common%-public%.module%.websocket$", "^shelly%.connection$")
    local Connection = require("shelly.connection")
    local log = require("lib.logging")
    local conn = Connection:new({ src = "c4-test", timerPrefix = "Redirect", onStatus = function() end })
    conn:configure("192.0.2.10", "")
    local plain = conn.socket
    T.eq("plain first", plain and plain.url, "ws://192.0.2.10/rpc")
    local binding = plain.netBinding
    OCS[binding](binding, 80, "ONLINE")
    -- As an i4 Gen3 on firmware 2.2.0 with enhanced security answered.
    RFN[binding](
      binding,
      80,
      "HTTP/1.1 307 Temporary Redirect\r\nLocation: https://192.0.2.10/rpc\r\nContent-Length: 0\r\n"
        .. "Cache-Control: no-store\r\nServer: ShellyHTTP/1.0.0\r\nConnection: close\r\n\r\n"
    )
    log:setOutputPrintEnabled(true)
    local _, _, printed = T.capture(function()
      OCS[binding](binding, 80, "OFFLINE")
    end)
    log:setOutputPrintEnabled(false)
    T.eq("the module's buffer is empty by the time it reports the close", plain.buf, "")
    T.eq("the redirect's port is taken all the same", conn.tlsPort, 443)
    T.truthy("and logged", printed:find("accepts only encrypted connections; connecting on port 443", 1, true), printed)
    ShimFireTimers()
    T.eq("the connection opens again over wss", conn.socket and conn.socket.url, "wss://192.0.2.10/rpc")
    conn:stop()
    ShimFireTimers()
  end
end

-- Tests through the real WebSocket module's Send: at Ultra with Print it prints every frame it sends, one that holds
-- a BLU device's key like any other, and below Ultra it prints none.
do
  T.section("a call that holds a key, through the WebSocket module's own send")
  do
    local printed = {}
    local realPrint = print
    print = function(...)
      local parts = {}
      for i = 1, select("#", ...) do
        parts[i] = tostring((select(i, ...)))
      end
      printed[#printed + 1] = table.concat(parts, " ")
    end
    local function said(text)
      for _, line in ipairs(printed) do
        if line:find(text, 1, true) then
          return true
        end
      end
      return false
    end
    -- The module keeps the print it finds when it loads.
    T.unload("^drivers%-common%-public%.module%.websocket$", "^shelly%.connection$")
    local Real = require("drivers-common-public.module.websocket")
    local Connection = require("shelly.connection")
    local JSON = require("JSON")
    local log = require("lib.logging")
    -- Made up: no device has this key.
    local SECRET = "00112233445566778899aabbccddeeff"
    local frames = {}
    local socket = { connected = true, Mask = Real.Mask }
    function socket:sendToNetwork()
      if self.down then
        error("the network is down")
      end
    end
    -- Whether the module was printing what it sends as each frame reached it.
    local dumping = {}
    function socket:Send(text)
      frames[#frames + 1] = JSON:decode(text)
      dumping[#frames] = DEBUG_WEBSOCKET == true
      return Real.Send(self, text)
    end
    function socket:SetEstablishedFunction(f)
      self.established = f
    end
    function socket:SetProcessMessageFunction(f)
      self.message = f
    end
    function socket:SetOfflineFunction() end
    function socket:SetClosedByRemoteFunction() end
    function socket:Start() end
    function socket:delete(done)
      if done then
        done()
      end
    end
    local function reply(result, err)
      socket.message(socket, JSON:encode({ id = frames[#frames].id, src = "dev", result = result, error = err }))
    end
    local conn = Connection:new({
      src = "c4-test",
      timerPrefix = "Secret",
      onStatus = function() end,
      newSocket = function()
        return socket
      end,
    })
    conn:configure("192.0.2.10", "device-password")
    socket.established(socket)
    reply({ id = "shelly2pmg4-02000000c0de", mac = "02000000C0DE", model = "S4SW-002P16EU", gen = 4, app = "S2PMG4" })
    reply({ sys = { device = { name = "Hall" } } })
    reply({ ["switch:0"] = { id = 0, output = false } })
    T.truthy("connected", conn:isConnected())

    log:setLogLevel("4 - Debug")
    log:setLogMode("Print")
    T.eq("below Ultra the module prints nothing it sends", DEBUG_WEBSOCKET, false)
    printed = {}
    conn:call("BTHomeDevice.SetConfig", { id = 240, config = { key = SECRET } })
    T.eq("a call that holds a key is sent", Select(frames[#frames], "params", "config", "key"), SECRET)
    T.falsy("and below Ultra nothing printed holds the key", said(SECRET))
    reply({ restart_required = false })

    log:setLogLevel("6 - Ultra")
    T.eq("at Ultra with Print the module prints what it sends", DEBUG_WEBSOCKET, true)
    printed = {}
    conn:call("Switch.Set", { id = 0, on = true })
    T.truthy("a call's frame is printed whole", said('"method":"Switch.Set"'))

    printed = {}
    conn:call("BTHomeDevice.SetConfig", { id = 240, config = { key = SECRET } })
    T.eq("a call that holds a key is sent the same way", Select(frames[#frames], "params", "config", "key"), SECRET)
    T.eq("with the module printing as it was", dumping[#frames], true)
    T.truthy("so its frame is printed whole too", said(SECRET))
    T.eq("and the printing is left as it was", DEBUG_WEBSOCKET, true)

    local before = #frames
    reply(nil, {
      code = 401,
      message = JSON:encode({ auth_type = "digest", nonce = "Tk9OQ0U=", realm = "shelly2pmg4", algorithm = "SHA-256" }),
    })
    T.eq("a device that asks for the password is sent it again", #frames, before + 1)
    T.truthy("with the answer to its challenge", Select(frames[#frames], "auth") ~= nil)
    T.eq("and the key", Select(frames[#frames], "params", "config", "key"), SECRET)

    socket.down = true
    local ok = pcall(conn.call, conn, "BTHomeDevice.SetConfig", { id = 240, config = { key = SECRET } })
    T.falsy("a send that fails still fails", ok)
    T.eq("and leaves the printing as it was", DEBUG_WEBSOCKET, true)
    socket.down = false

    log:setLogMode("Off")
    log:setLogLevel("3 - Info")
    print = realPrint
    conn:stop()
    ShimFireTimers()
  end
end

T.finish()
