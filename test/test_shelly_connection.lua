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

  T.section("an error in what a socket's callback runs")
  do
    local diagnostics = require("lib.diagnostics")
    local captured = {}
    local capture = diagnostics.captureError
    function diagnostics.captureError(_, message, _, source)
      captured[#captured + 1] = source .. ": " .. tostring(message)
    end
    local function raise()
      error("raised", 0)
    end
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    local s = h.socket()
    h.conn._sync = raise
    pcall(s.established, s)
    h.conn._sync = nil
    sync(h)
    h.conn.opts.onChange = raise
    pcall(s.message, s, '{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"output":true}}}')
    h.conn.opts.onLost = raise
    pcall(s.offline, s)
    h.conn:connect()
    sync(h)
    pcall(h.socket().closedByRemote, h.socket())
    diagnostics.captureError = capture
    T.eq("is reported, as the WebSocket module drops it", captured, {
      "Shelly.WsEstablished: raised",
      "Shelly.WsMessage: raised",
      "Shelly.WsOffline: raised",
      "Shelly.WsClosedByRemote: raised",
    })
    h.conn.opts.onLost = nil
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
    T.eq("refresh reads the settings", s:last().method, "Shelly.GetConfig")
    s:reply({ ["switch:0"] = { id = 0, name = "Gate" } })
    T.eq("then the status", s:last().method, "Shelly.GetStatus")
    s:reply({ ["switch:0"] = { output = true } })
    T.eq("refresh replaces the settings", h.conn.config["switch:0"].name, "Gate")
    T.eq("refresh replaces status", h.conn.status["switch:0"].output, true)
    T.eq("refresh is not a new connection", h.syncs[2], false)
  end

  T.section("what a device tells while it is being read")
  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "")
    local s = h.socket()
    local early = '{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"aenergy":{"total":7}}}}'
    s.established(s)
    s:reply(INFO)
    s:notify(early)
    s:reply({ sys = {} })
    s:notify(early)
    T.eq("a change isn't taken for the whole status", h.conn.status["switch:0"], nil)
    T.eq("nor told to the driver", #h.changes, 0)
    s:notify(
      '{"src":"dev","method":"NotifyEvent","params":{"events":[{"component":"input:0","id":0,"event":"btn_down"}]}}'
    )
    T.eq("an event is, as the full status doesn't have it", Select(h.events, 1, "event"), "btn_down")
    s:reply({ ["switch:0"] = { output = true, aenergy = { total = 7 } } })
    T.eq("the full status has the change", h.conn.status["switch:0"].aenergy.total, 7)
    s:notify(early)
    T.eq("and changes are told from then on", #h.changes, 1)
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
    T.eq("and once more when refused", h.status(), Connection.STATUS.CONNECTING)
    s:fail(401, challenge("Tk9OQ0UtMw=="))
    T.eq("password incorrect", h.status(), Connection.STATUS.PASSWORD_INCORRECT)
    T.falsy("no reconnect with a wrong password", timerPending("Reconnect"))
    h.conn:configure("192.0.2.10", "right")
    T.eq("a new password reconnects", #h.sockets, 2)
    T.eq("and starts without a stale challenge", h.conn.rpc.challenge, nil)
  end

  -- A Shelly tracks only so many of the challenges it gave, each for an hour, so one that drops often mustn't be made to
  -- give a new one at each connect.
  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "pw")
    local s = h.socket()
    s.established(s)
    s:reply(INFO)
    T.eq("the first connect is asked for the login", s:last().auth, nil)
    s:fail(401, challenge())
    s:reply({ sys = {} })
    s:reply({})
    T.eq("connected", h.status(), Connection.STATUS.CONNECTED)
    for drop = 1, 3 do
      local nc = s:last().auth.nc
      s.offline(s)
      ShimFireTimers()
      s = h.socket()
      s.established(s)
      T.eq("after drop " .. drop .. " who answers is asked without it", s:last().auth, nil)
      s:reply(INFO)
      local auth = s:last().auth
      T.eq("and the rest answers the challenge from before", auth and auth.nonce, "Tk9OQ0U=")
      T.truthy("with its count going on", auth and auth.nc > nc)
      s:reply({ sys = {} })
      s:reply({})
      T.eq("so it connects", h.status(), Connection.STATUS.CONNECTED)
    end
    s.offline(s)
    ShimFireTimers()
    s = h.socket()
    s.established(s)
    s:reply(INFO)
    s:fail(401, challenge("Tk9OQ0UtMg=="))
    T.eq("one the Shelly forgot, as in a restart, is answered anew", s:last().auth.nonce, "Tk9OQ0UtMg==")
    s:reply({ sys = {} })
    s:reply({})
    T.eq("and it connects", h.status(), Connection.STATUS.CONNECTED)
  end

  -- A Shelly counts every login it refuses, and past some number takes none for a while, whoever sends it.
  do
    local WRONG = "wrong password: "
    --- Refuse each login on the current socket, until the driver gives up.
    --- @param room? integer How many the Shelly refuses before it takes no more for a while.
    --- @return integer logins How many it refused.
    local function refuse(h, room)
      local s, logins = h.socket(), 0
      while not s.deleted do
        if logins == room then
          s:fail(429, "Too many failed attempts")
        else
          logins = logins + (s:last().auth and 1 or 0)
          s:fail(401, challenge("Tk9OQ0Ut" .. logins))
        end
      end
      return logins
    end
    local function greet(h)
      local s = h.socket()
      s.established(s)
      s:reply(INFO)
      return s
    end

    local h = newHarness()
    h.conn:configure("192.0.2.10", "wrong")
    greet(h)
    T.eq(WRONG .. "is sent twice, as a Shelly can refuse the right one once", refuse(h), 2)
    for press = 1, 3 do
      h.conn:refresh()
      greet(h)
      T.eq(WRONG .. "as for Refresh Device " .. press, refuse(h), 2)
      T.eq(WRONG .. "which shows it again", h.status(), Connection.STATUS.PASSWORD_INCORRECT)
    end
    h.conn:refresh()
    greet(h)
    T.eq(WRONG .. "its first refusal can bring the lockout", refuse(h, 1), 1)
    T.eq(WRONG .. "which is shown as the password's", h.status(), Connection.STATUS.PASSWORD_INCORRECT)
    T.falsy(WRONG .. "so it isn't sent after each lockout", timerPending("Reconnect"))

    -- Changed on the Shelly, where other clients' failed logins have nearly brought the lockout.
    h = newHarness()
    h.conn:configure("192.0.2.10", "old")
    local s = greet(h)
    s:fail(401, challenge())
    s:reply({ sys = {} })
    s:reply({})
    s.offline(s)
    ShimFireTimers()
    s = greet(h)
    s:fail(401, challenge("Tk9OQ0UtMg=="))
    s:fail(429, "Too many failed attempts")
    T.eq(WRONG .. "that brings the lockout waits", h.status(), string.format(Connection.STATUS.LOCKED_OUT, 60))
    ShimFireTimers()
    greet(h)
    T.eq(WRONG .. "and is sent twice after it", refuse(h), 2)
    T.eq(WRONG .. "then shown", h.status(), Connection.STATUS.PASSWORD_INCORRECT)
    T.falsy(WRONG .. "with no further try", timerPending("Reconnect"))

    h = newHarness()
    h.conn:configure("192.0.2.10", "old")
    s = greet(h)
    s:fail(401, challenge())
    s:reply({ sys = {} })
    s:reply({})
    h.conn:reloadConfig()
    s:fail(401, challenge("Tk9OQ0UtMg=="))
    s:fail(429, "Too many failed attempts")
    T.eq(WRONG .. "that brings the lockout while connected stays so", h.status(), Connection.STATUS.CONNECTED)
    ShimFireTimers()
    T.eq(WRONG .. "the settings are asked for again", s:last().method, "Shelly.GetConfig")
    T.eq(WRONG .. "which sends it once", refuse(h), 1)
    T.eq(WRONG .. "and then shows it", h.status(), Connection.STATUS.PASSWORD_INCORRECT)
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

  -- The device checks each request on its own, so a password set or changed in its app refuses the next one.
  for _, case in ipairs({
    { password = "", status = Connection.STATUS.PASSWORD_REQUIRED },
    { password = "old", status = Connection.STATUS.PASSWORD_INCORRECT },
  }) do
    local asks = {
      {
        "a command",
        function(h)
          h.conn:call("Switch.Set", { id = 0, on = true }):next(nil, function(err)
            h.refused = err.code
          end)
        end,
      },
      {
        "a read of the settings",
        function(h)
          h.conn:reloadConfig()
        end,
      },
      {
        "a read of the dynamic components",
        function(h)
          h.conn:loadComponents()
        end,
      },
    }
    for _, asked in ipairs(asks) do
      local what, ask = asked[1], asked[2]
      local h = newHarness({ components = true })
      h.conn:configure("192.0.2.10", case.password)
      sync(h)
      local s = h.socket()
      s:reply({ components = {}, offset = 0, total = 0 })
      ask(h)
      s:fail(401, challenge())
      if case.password ~= "" then
        s:fail(401, challenge("Tk9OQ0UtMg=="))
      end
      local name = string.format("%s refused while connected, with the password '%s'", what, case.password)
      T.eq(name, h.status(), case.status)
      T.eq("lets go of the Shelly", s.deleted and h.lost, 1)
      if what == "a command" then
        T.eq("and its caller hears why", h.refused, 401)
      end
      ShimFireTimers()
      T.eq("and waits for a new password", #h.sockets, 1)
      h.conn:configure("192.0.2.10", "new")
      T.eq("which connects", #h.sockets, 2)
      h.conn:stop()
    end
  end

  do
    local h = newHarness()
    h.conn:configure("192.0.2.10", "pw")
    sync(h)
    local s, code = h.socket(), nil
    h.conn:call("Switch.Set", { id = 0, on = true }):next(nil, function(err)
      code = err.code
    end)
    s:fail(429, "Too many failed attempts")
    T.eq("a command refused for another client's failed logins is told to its caller", code, 429)
    T.eq("and leaves the driver connected", h.conn:isConnected(), true)
    local old
    h.conn:call("Switch.Set", { id = 0, on = true }):next(nil, function(err)
      old = err.code
    end)
    s.offline(s)
    T.eq("a command the drop cuts off fails", old, -1)
    T.eq("which is no refusal", h.status(), string.format(Connection.STATUS.OFFLINE, 5))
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
    s:fail(401, challenge("Tk9OQ0UtMw=="))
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
    s:fail(401, challenge("Tk9OQ0UtNA=="))
    s:fail(401, challenge("Tk9OQ0UtNQ=="))
    h.conn:wake()
    T.eq("and a second refusal holds again", #h.sockets, 2)
    h.conn:configure("192.0.2.10", "right")
    T.eq("a new password connects", #h.sockets, 3)
    h.socket().offline(h.socket())
    h.conn:wake()
    T.eq("and a wake connects again after it", #h.sockets, 4)
  end

  -- About a second after it wakes, a Shelly drops the nonces it gave, whatever was answered with them. Until it is
  -- connected, nothing tells whether it sleeps.
  for _, case in ipairs({ { "a sleeping Shelly", true }, { "a Shelly not known to sleep", false } }) do
    local h = newHarness()
    h.conn:setSleepy(case[2])
    h.conn:configure("192.0.2.10", "right")
    local s = h.socket()
    s.established(s)
    s:reply(INFO)
    s:fail(401, challenge())
    s:fail(401, challenge("Tk9OQ0UtMg=="))
    T.eq(case[1] .. ": a nonce dropped while it was answered is answered anew", s:last().auth.nonce, "Tk9OQ0UtMg==")
    s:reply({ sys = {} })
    s:reply({})
    T.eq(case[1] .. ": so the right password connects", h.status(), Connection.STATUS.CONNECTED)
    s.offline(s)
    if case[2] then
      h.conn:wake()
    else
      ShimFireTimers()
    end
    s = h.socket()
    s.established(s)
    s:reply(INFO)
    s:fail(401, challenge("Tk9OQ0UtMw=="))
    s:fail(401, challenge("Tk9OQ0UtNA=="))
    s:reply({ sys = {} })
    s:reply({})
    T.eq(case[1] .. ": as it does at a later connect", h.status(), Connection.STATUS.CONNECTED)
    h.conn:reloadConfig()
    s:fail(401, challenge("Tk9OQ0UtNQ=="))
    s:fail(401, challenge("Tk9OQ0UtNg=="))
    T.eq(case[1] .. ": once connected, only one that sleeps is answered twice", s.deleted ~= true, case[2])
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
    s:fail(401, challenge("Tk9OQ0UtMw=="))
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
    h.socket().offline(h.socket())
    T.eq("and the waits go on growing, as nothing connected", h.status(), string.format(Connection.STATUS.OFFLINE, 40))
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

  T.section("a sleeping device that takes plain connections, tried encrypted")
  for _, case in ipairs({
    { "after a redirect from something else at its address for a while", nil },
    { "as it took only encrypted ones before", 443 },
  }) do
    local name = case[1] .. ": "
    local h = newHarness()
    h.conn:setSleepy(true)
    h.conn:configure("192.0.2.10", "", case[2])
    if not case[2] then
      h.socket().upgradeAnswer = "HTTP/1.1 301 Moved Permanently\r\nLocation: https://192.0.2.10/rpc\r\n\r\n"
      h.socket().closedByRemote(h.socket())
    end
    for try = 1, 3 do
      T.eq(name .. "encrypted try " .. try, h.socket().url, "wss://192.0.2.10/rpc")
      h.socket().offline(h.socket())
      T.eq(name .. "shown sleeping", h.status(), Connection.STATUS.SLEEPING)
      T.falsy(name .. "which waits for a wake", timerPending("Reconnect"))
      h.conn:wake()
    end
    T.eq(name .. "then plain", h.socket().url, "ws://192.0.2.10/rpc")
    sync(h)
    T.eq(name .. "which connects", h.status(), Connection.STATUS.CONNECTED)
    h.socket().offline(h.socket())
    h.conn:wake()
    T.eq(name .. "and its next wake is tried plain", h.socket().url, "ws://192.0.2.10/rpc")
    h.conn:stop()
  end

  T.section("another Shelly that accepts only encrypted connections, at a sleeping device's address for a while")
  do
    local REDIRECT = "HTTP/1.1 301 Moved Permanently\r\nLocation: https://192.0.2.10/rpc\r\n\r\n"
    local function redirect(h)
      local s = h.socket()
      T.eq("a plain try", s.url, "ws://192.0.2.10/rpc")
      s.upgradeAnswer = REDIRECT
      s.closedByRemote(s)
    end
    for _, encrypted in ipairs({ false, true }) do
      local h = newHarness()
      h.conn.opts.accepts = function(info)
        if info.mac ~= INFO.mac then
          h.conn:stop()
        end
        return info.mac == INFO.mac
      end
      h.conn:setSleepy(true)
      h.conn:configure("192.0.2.10", "")
      if encrypted then
        redirect(h)
      end
      sync(h)
      h.socket().offline(h.socket())
      T.eq("asleep", h.status(), Connection.STATUS.SLEEPING)

      h.conn:refresh()
      if not encrypted then
        redirect(h)
      end
      local s = h.socket()
      T.eq("the other one is reached encrypted", s.url, "wss://192.0.2.10/rpc")
      s.established(s)
      s:reply({ id = "shelly2pmg4-02000000beef", mac = "02000000BEEF", gen = 4 })
      T.truthy("and turned away", s.deleted)

      h.conn:wake()
      T.eq(
        encrypted and "the driver's own, encrypted before, is tried encrypted at its next wake"
          or "the driver's own, plain before, is tried plain at its next wake",
        h.socket().url,
        encrypted and "wss://192.0.2.10/rpc" or "ws://192.0.2.10/rpc"
      )
      sync(h)
      T.eq("and connects", h.status(), Connection.STATUS.CONNECTED)
    end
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

    ShimFireTimers()
    sync(h)
    s = h.socket()
    h.conn:reloadConfig()
    s:fail(-103, "Busy")
    T.eq("an error leaves the driver connected", h.conn:isConnected(), true)
    sent = #s.sent
    ShimFireTimers("TestSettings")
    T.eq("and the settings are asked for again", #s.sent == sent + 1 and s:last().method, "Shelly.GetConfig")
    syncs = #h.syncs
    s:reply({ ["switch:0"] = { id = 0, name = "Back Door" } })
    T.eq("until it answers with them", Select(h.conn.config, "switch:0", "name"), "Back Door")
    T.eq("which the driver is told", #h.syncs, syncs + 1)
    T.falsy("and no more then", timerPending("Settings"))
    h.conn:reloadConfig()
    s:fail(429, "Too many failed attempts")
    T.eq("as after another client's failed logins", h.conn:isConnected() and timerPending("Settings"), true)
    h.conn:refresh()
    s:reply({ ["switch:0"] = { id = 0, name = "Shed" } })
    T.falsy("a refresh that reads them first ends the wait", timerPending("Settings"))
    s:reply({})
    h.conn:reloadConfig()
    s:fail(-103, "Busy")
    s.offline(s)
    T.falsy("as does a drop", timerPending("Settings"))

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

  T.section("settings that change while the device is read")
  do
    local h = newHarness({ components = true })
    h.conn:configure("192.0.2.10", "")
    local s = h.socket()
    s.established(s)
    s:reply(INFO)
    s:reply({ ["input:0"] = { id = 0, type = "switch" } })
    local status = s:last()
    h.conn:reloadConfig()
    T.eq("wait for the read to end", s:last(), status)
    s:reply({ ["input:0"] = { id = 0, state = false } })
    T.eq("and are then read again", s:last().method, "Shelly.GetConfig")
    s:reply({ ["input:0"] = { id = 0, type = "button" } })
    T.eq("so the driver has them", h.conn.config["input:0"].type, "button")
    T.eq("and is told", h.syncs, { true, false })
    T.eq("with the dynamic components after them", s:last().method, "Shelly.GetComponents")

    s.offline(s)
    ShimFireTimers()
    s = h.socket()
    s.established(s)
    h.conn:reloadConfig()
    s.offline(s)
    ShimFireTimers()
    sync(h)
    T.eq(
      "a drop forgets it, as the next connection reads them anyway",
      h.socket():last().method,
      "Shelly.GetComponents"
    )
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
    T.eq("and one that listed some keeps them", #(h.components or {}), 2)
    T.falsy("and isn't asked again", timerPending("Components"))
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
    s:reply({ sys = {} })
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
    T.section("a read of the dynamic components the device answers with an error")
    local gate = { key = "boolean:200", config = { id = 200, name = "Gate" }, status = { value = true } }
    local bell = { key = "button:201", config = { id = 201, name = "Bell" }, status = {} }
    local setTimer, waits = SetTimer, {}
    SetTimer = function(name, ms, ...)
      if name == "TestComponents" then
        waits[#waits + 1] = ms / 1000
      end
      return setTimer(name, ms, ...)
    end
    local h = newHarness({ components = true })
    h.conn:configure("192.0.2.25", "")
    sync(h)
    local s = h.socket()
    for _ = 1, 8 do
      s:fail(-103, "Busy")
      ShimFireTimers("TestComponents")
    end
    T.eq("is tried again, less and less often", waits, { 5, 10, 20, 40, 80, 160, 300, 300 })
    T.eq("over the same connection", h.conn:isConnected() and #h.sockets, 1)
    s:reply({ components = { gate, bell }, offset = 0, total = 2 })
    T.eq("until it answers", #(h.components or {}), 2)
    T.falsy("and no more then", timerPending("Components"))

    h.conn:loadComponents()
    s:reply({ components = { gate }, offset = 0, total = 2 })
    s:fail(-103, "Busy")
    T.eq("an error on a later page keeps the last ones", #h.components, 2)
    T.eq("and starts again at the first wait", waits[#waits], 5)
    ShimFireTimers("TestComponents")
    T.eq("from the first page", s:last().params.offset, 0)
    local older = s:last()
    h.conn:loadComponents()
    s.message(s, JSON:encode({ id = older.id, src = "dev", error = { code = -103, message = "Busy" } }))
    T.falsy("a read a newer one replaced isn't tried again", timerPending("Components"))
    s:fail(-103, "Busy")
    T.truthy("the newer one is", timerPending("Components"))
    h.conn:loadComponents()
    T.falsy("unless one is asked for meanwhile", timerPending("Components"))

    s:fail(-103, "Busy")
    s.offline(s)
    T.falsy("nor is one once the connection drops", timerPending("Components"))
    ShimFireTimers()
    sync(h)
    s = h.socket()
    s:fail(-103, "Busy")
    T.eq("a new connection starts at the first wait", waits[#waits], 5)
    h.conn:loadComponents()
    local zone = { key = "presencezone:200", config = { id = 200, name = "Room" }, status = { value = true } }
    s:reply({ components = { gate, zone }, offset = 0, total = 3 })
    s:fail(-103, "Busy")
    ShimFireTimers("TestComponents")
    s:reply({ components = { gate, bell }, offset = 0, total = 2 })
    T.eq("one only an unfinished read listed leaves no status", h.conn.status["presencezone:200"], nil)

    local rejected
    local onRejection = ON_UNHANDLED_REJECTION
    ON_UNHANDLED_REJECTION = function(err)
      rejected = err
    end
    h.conn.opts.onComponents = function()
      error("raised", 0)
    end
    h.conn:loadComponents()
    s:reply({ components = { gate }, offset = 0, total = 1 })
    ON_UNHANDLED_REJECTION = onRejection
    T.eq("an error in what the driver does with them is reported", rejected, "raised")
    T.falsy("and not tried again", timerPending("Components"))
    SetTimer = setTimer
    h.conn:stop()
  end
  do
    T.section("a change reported between two pages of components")
    local function zone(value, objects)
      return {
        key = "presencezone:200",
        config = { id = 200, name = "Room" },
        status = { id = 200, value = value, num_objects = objects },
      }
    end
    local other = { key = "number:201", config = { id = 201, name = "Level" }, status = { value = 5 } }
    local function load(h, value, objects, between)
      local s = h.socket()
      s:reply({ components = { zone(value, objects) }, offset = 0, total = 2 })
      if between then
        s:notify('{"src":"dev","method":"NotifyStatus","params":{"presencezone:200":' .. between .. "}}")
      end
      s:reply({ components = { other }, offset = 1, total = 2 })
    end
    local function changes(h, from)
      local out = {}
      for i = from + 1, #h.changes do
        out[#out + 1] = h.changes[i].key
      end
      return out
    end

    local h = newHarness({ components = true })
    h.conn:configure("192.0.2.21", "")
    sync(h)
    load(h, false, 0)
    h.conn:loadComponents()
    local from = #h.changes
    load(h, false, 0, '{"value":true,"num_objects":1}')
    T.eq("isn't undone by the first page", Select(h.conn.status, "presencezone:200", "value"), true)
    T.eq("in the components handed on either", Select(h.components, 1, "status", "value"), true)
    T.eq("and is told once", changes(h, from), { "presencezone:200" })

    h.conn:loadComponents()
    load(h, false, 0)
    h.socket().offline(h.socket())
    ShimFireTimers()
    sync(h)
    load(h, true, 2, '{"num_objects":3}')
    T.eq(
      "one that says only part goes over the page read after a reconnect",
      h.conn.status["presencezone:200"],
      { id = 200, value = true, num_objects = 3 }
    )
    local told = h.changes[#h.changes]
    T.eq("and the driver is told all of it", told.key == "presencezone:200" and told.status.value, true)

    h.conn:loadComponents()
    from = #h.changes
    local s = h.socket()
    s:reply({ components = { zone(false, 0) }, offset = 0, total = 2 })
    h.conn:loadComponents()
    load(h, false, 0)
    T.eq(
      "a change only a replaced read saw is told by the one that replaced it",
      changes(h, from),
      { "presencezone:200" }
    )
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
