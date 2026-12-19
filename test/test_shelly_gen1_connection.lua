-- Tests for src/shelly/gen1_connection.lua: the read on connect, Basic auth, commands as Gen1
-- requests, changes and presses found by reading /status again, CoIoT, the action URLs that
-- stand in when no CoIoT arrives, and reconnecting.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_gen1_connection.lua

local T = require("testlib")
require("c4_shim")
require("drivers-common-public.global.timer")

local deferred = require("deferred")
local Connection = require("shelly.connection")
local Gen1Connection = require("shelly.gen1_connection")

local SHELLY =
  { type = "SHSW-25", mac = "02000000B001", auth = true, fw = "20230913-112003/v1.14.0-gcb84623", num_meters = 2 }

local function settings(peer)
  return {
    device = { hostname = "shellyswitch25-02000000B001" },
    mode = "relay",
    relays = { { name = "Ceiling", btn_type = "momentary" }, { btn_type = "toggle" } },
    coiot = { enabled = true, peer = peer or "" },
  }
end

local function status(on, count)
  return {
    relays = { { ison = on == true }, { ison = false } },
    meters = { { power = on and 10 or 0, total = 0 }, { power = 0, total = 0 } },
    inputs = { { input = 0, event = "S", event_cnt = count or 0 }, { input = 0, event = "", event_cnt = 0 } },
    wifi_sta = { ip = "192.0.2.21", rssi = -50 },
    uptime = 10,
  }
end

local function newHarness(opts)
  opts = opts or {}
  local h = { requests = {}, statuses = {}, syncs = {}, changes = {}, events = {}, lost = 0, heard = 0 }
  h.conn = Gen1Connection:new({
    timerPrefix = "G1",
    onStatus = function(text, connected)
      h.statuses[#h.statuses + 1] = { text = text, connected = connected }
    end,
    onSync = function(_, connected)
      h.syncs[#h.syncs + 1] = connected
    end,
    onChange = function(key, value)
      h.changes[#h.changes + 1] = { key = key, value = value }
    end,
    onEvent = function(event)
      h.events[#h.events + 1] = event
    end,
    onLost = function()
      h.lost = h.lost + 1
    end,
    onHeard = function()
      h.heard = h.heard + 1
    end,
    coiotPeer = function()
      return opts.peer
    end,
    onPeer = function(text)
      h.peerText = text
    end,
    actionUrl = function()
      return opts.actionUrl
    end,
    get = function(url, headers)
      local d = deferred.new()
      h.requests[#h.requests + 1] = { url = url, headers = headers, d = d }
      return d
    end,
  })
  function h.status()
    return h.statuses[#h.statuses].text
  end
  function h.last()
    return h.requests[#h.requests]
  end
  --- Answer the oldest request still waiting.
  function h.answer(body, code)
    for _, r in ipairs(h.requests) do
      if not r.done then
        r.done = true
        if code and code ~= 200 then
          r.d:reject({ code = code, error = "HTTP " .. code })
        else
          r.d:resolve({ code = 200, body = body })
        end
        return r
      end
    end
    error("no request waiting")
  end
  function h.waiting()
    local out = {}
    for _, r in ipairs(h.requests) do
      if not r.done then
        out[#out + 1] = r.url
      end
    end
    return out
  end
  function h.connect(peer)
    h.conn:configure("192.0.2.21", opts.password or "", opts.username)
    h.answer(SHELLY)
    h.answer(settings(peer))
    h.answer(status(false, 0))
  end
  return h
end

--- A CoIoT datagram as a Gen1 device sends one: CoAP NON 0.30, a token of tkl bytes, options 3332, 3412 and 3420,
--- then 0xFF and the payload.
local function coap(mid, payload, tkl)
  tkl = tkl or 0
  local ident = "SHSW-25#02000000B001#2"
  local out = string.char(0x50 + tkl, 0x1E, math.floor(mid / 256), mid % 256) .. string.rep("\255", tkl)
  -- 3332: delta 14 (two more bytes, 3332 - 269), length 13 (one more byte, #ident - 13).
  out = out .. string.char(0xED, math.floor(3063 / 256), 3063 % 256, #ident - 13) .. ident
  -- 3412: delta 13 (one more byte, 80 - 13), length 2; its value holds 0xFF.
  out = out .. string.char(0xD2, 67, 0xFF, 0x00)
  -- 3420: delta 8, length 2.
  out = out .. string.char(0x82, 0xFF, 0xFF)
  return out .. "\255" .. payload
end

local function waitingOta(h)
  for _, url in ipairs(h.waiting()) do
    if url:find("/ota$") then
      return url
    end
  end
end

local function timerPending(name)
  return Timer["G1" .. name] ~= nil
end

T.section("connect reads /shelly, /settings and /status")
do
  local h = newHarness({ password = "pw" })
  h.conn:configure("192.0.2.21", "pw", "")
  T.eq("connecting", h.status(), Connection.STATUS.CONNECTING)
  local first = h.answer(SHELLY)
  T.eq("/shelly first", first.url, "http://192.0.2.21/shelly")
  T.eq("without the login, which it never needs", first.headers.Authorization, nil)
  local second = h.answer(settings())
  T.eq("then /settings", second.url, "http://192.0.2.21/settings")
  T.eq("with Basic auth as admin", second.headers.Authorization, "Basic " .. C4:Base64Encode("admin:pw"))
  h.answer(status(true))
  T.eq("connected", h.status(), Connection.STATUS.CONNECTED)
  T.eq("synced as a fresh connection", h.syncs[1], true)
  T.eq("info", h.conn.info.app, "Shelly25")
  T.eq("config by component", h.conn.config["switch:0"].name, "Ceiling")
  T.eq("status by component", h.conn.status["switch:0"].output, true)
  T.truthy("polling", timerPending("Poll"))
end

T.section("a changed login name is sent")
do
  local h = newHarness({ password = "pw" })
  h.conn:configure("192.0.2.21", "pw", "owner")
  h.answer(SHELLY)
  T.eq("as owner", h.last().headers.Authorization, "Basic " .. C4:Base64Encode("owner:pw"))
end

T.section("a model the driver doesn't connect to")
do
  local h = newHarness()
  h.conn:configure("192.0.2.30", "")
  h.answer({ type = "SHSPOT-1", mac = "02000000B009" })
  T.eq("says so", h.status(), string.format(Gen1Connection.UNSUPPORTED, "SHSPOT-1"))
  T.eq("and reads no more", #h.requests, 1)
  T.falsy("nor retries", timerPending("Reconnect"))
end

T.section("an answer that isn't Gen1 asks the device its generation again")
do
  for _, case in ipairs({
    { "a Gen2+ device", { id = "shellyplus1-02000000c0de", gen = 2, mac = "02000000C0DE" } },
    { "one with no type", { mac = "02000000C0DE" } },
    { "a page that isn't JSON", "<html>not a Shelly</html>" },
  }) do
    local h = newHarness()
    local refused = 0
    h.conn.onRefused = function()
      refused = refused + 1
    end
    h.conn:configure("192.0.2.21", "")
    h.answer(case[2])
    T.eq(case[1] .. ": asked again", refused, 1)
    T.neq(case[1] .. ": not shown as unsupported", h.status():find("supported"), 1)
    T.eq(case[1] .. ": nothing more read", #h.requests, 1)
  end
end

T.section("a login refused stops the retries")
do
  local h = newHarness()
  h.conn:configure("192.0.2.21", "")
  h.answer(SHELLY)
  h.answer(nil, 401)
  T.eq("password required", h.status(), Connection.STATUS.PASSWORD_REQUIRED)
  T.falsy("no retry", timerPending("Reconnect"))
  local w = newHarness({ password = "bad" })
  w.conn:configure("192.0.2.21", "bad")
  w.answer(SHELLY)
  w.answer(nil, 401)
  T.eq("a refused login names both", w.status(), "Username or Password Incorrect")
  -- Each action URL call wakes the connection.
  local sent = #w.requests
  w.conn:wake()
  T.eq("a wake sends the refused login no second time", #w.requests, sent)
  T.eq("and the status stays", w.status(), "Username or Password Incorrect")
  w.conn:refresh()
  T.eq("Refresh Device asks again", #w.requests, sent + 1)
  w.answer(SHELLY)
  w.answer(nil, 401)
  sent = #w.requests
  w.conn:wake()
  T.eq("and a second refusal holds again", #w.requests, sent)
  w.conn:configure("192.0.2.21", "good")
  w.answer(SHELLY)
  w.answer(settings())
  w.answer(status(false, 0))
  T.truthy("a new login connects", w.conn:isConnected())
  sent = #w.requests
  w.conn:wake()
  T.eq("and a wake reads again", #w.requests, sent + 1)
  w.answer(nil, 401)
  T.truthy("a login refused while connected asks who answers", w.last().url:find("/shelly$"))
  T.eq("without a login", w.answer(SHELLY).headers.Authorization, nil)
  w.answer(nil, 401)
  T.eq("and shows it when it is the same Shelly", w.status(), "Username or Password Incorrect")
  sent = #w.requests
  w.conn:wake()
  T.eq("is held too", #w.requests, sent)
  sent = #h.requests
  h.conn:wake()
  T.eq("with no password typed a wake asks again, as no login is sent", #h.requests, sent + 1)
end

T.section("a sleeping device that refused the login isn't asked at its CoIoT reports")
do
  local h = newHarness({ password = "bad" })
  h.conn:setSleepy(true)
  h.connect()
  h.conn:read()
  h.answer(nil, 401)
  h.answer(SHELLY)
  h.answer(nil, 401)
  T.eq("refused", h.status(), "Username or Password Incorrect")
  local sent = #h.requests
  h.conn:coiot(coap(1, '{"G":[[0,9103,1]]}'), "192.0.2.21")
  T.eq("a datagram sends nothing", #h.requests, sent)
  h.conn:configure("192.0.2.21", "good")
  h.answer(SHELLY)
  h.answer(nil, 0)
  T.eq("asleep with the new login", h.status(), Connection.STATUS.SLEEPING)
  sent = #h.requests
  h.conn:coiot(coap(2, '{"G":[[0,9103,2]]}'), "192.0.2.21")
  T.truthy("and its next datagram wakes the driver", #h.requests > sent)
end

T.section("no answer retries, further apart each time")
do
  local h = newHarness()
  h.conn:configure("192.0.2.21", "")
  h.answer(nil, 0)
  T.eq("offline for 5", h.status(), string.format(Connection.STATUS.OFFLINE, 5))
  ShimFireTimers()
  h.answer(nil, 0)
  T.eq("then 10", h.status(), string.format(Connection.STATUS.OFFLINE, 10))
end

T.section("a poll that finds a change tells it, and a press")
do
  local h = newHarness()
  h.connect("192.0.2.1:45001")
  h.changes = {}
  h.conn:read()
  h.answer(status(true, 1))
  local keys = {}
  for _, c in ipairs(h.changes) do
    keys[#keys + 1] = c.key
  end
  table.sort(keys)
  T.eq("only what changed", keys, { "switch:0" })
  T.eq("the new state", h.conn.status["switch:0"].output, true)
  T.eq("the press as a click", { h.events[1].event, h.events[2].event }, { "btn_down", "btn_up" })
  T.eq("on its input", h.events[1].component, "input:0")
  h.changes, h.events = {}, {}
  h.conn:read()
  h.answer(status(true, 1))
  T.eq("the same reading tells nothing", #h.changes, 0)
  T.eq("and no press", #h.events, 0)
end

T.section("a read asked for while one that is lost was under way")
do
  local h = newHarness()
  h.connect("192.0.2.1:45001")
  h.conn:read()
  h.conn:call("Switch.Set", { id = 0, on = true })
  local set = h.last()
  set.done = true
  set.d:resolve({ code = 200, body = { ison = true } })
  h.answer(nil, 0)
  T.eq("is sent at once", h.waiting(), { "http://192.0.2.21/status" })
  h.answer(status(true))
  T.eq("and shows what the command did", h.conn.status["switch:0"].output, true)
  T.truthy("still connected", h.conn:isConnected())
  h.conn:read()
  h.answer(nil, 0)
  T.eq("a lost read nothing followed waits for the poll", h.waiting(), {})
  h.conn:read()
  h.conn:read()
  h.answer(nil, 0)
  T.eq("so does one asked for during the second lost in a row", h.waiting(), {})
  T.truthy("and the Shelly isn't offline yet", h.conn:isConnected())
end

T.section("a connection lost while reading")
do
  local h = newHarness()
  h.connect("192.0.2.1:45001")
  h.conn:read()
  h.answer(nil, 0)
  T.eq("one failed read isn't a lost device", h.lost, 0)
  T.truthy("still connected", h.conn:isConnected())
  T.truthy("and read again at the next poll", timerPending("Poll"))
  h.conn:read()
  h.answer(nil, 0)
  T.eq("nor two", h.lost, 0)
  h.conn:read()
  h.answer(status(false))
  h.conn:read()
  h.answer(nil, 0)
  h.conn:read()
  h.answer(nil, 0)
  T.eq("a good read starts the count again", h.lost, 0)
  h.conn:read()
  h.answer(nil, 0)
  T.eq("the third in a row is lost", h.lost, 1)
  T.falsy("not connected", h.conn:isConnected())
  T.eq("and retried", h.status(), string.format(Connection.STATUS.OFFLINE, 5))
  local p = newHarness()
  p.connect("192.0.2.1:45001")
  p.conn:read()
  p.answer(nil, 401)
  p.answer(SHELLY)
  p.answer(nil, 401)
  T.eq("a refused login isn't retried", p.status(), Connection.STATUS.PASSWORD_REQUIRED)
  T.falsy("however often it was read before", timerPending("Reconnect") or timerPending("Poll"))
end

T.section("commands")
do
  local h = newHarness()
  h.connect("192.0.2.1:45001")
  local done
  h.conn:call("Switch.Set", { id = 1, on = true, toggle_after = 5 }):next(function()
    done = true
  end)
  T.eq("as a Gen1 request", h.last().url, "http://192.0.2.21/relay/1?turn=on&timer=5")
  h.answer({ ison = true })
  T.truthy("resolves", done)
  T.eq("then /status is read", h.last().url, "http://192.0.2.21/status")
  h.answer(status(false))
  local refused
  h.conn:call("RGB.Set", { id = 0 }):next(nil, function(err)
    refused = err
  end)
  T.contains("one Gen1 has none is refused", refused and refused.message, "RGB.Set")
  local profiles
  h.conn:call("Shelly.ListProfiles"):next(function(result)
    profiles = result
  end)
  T.truthy("the 2.5 has roller mode though /settings lists no other", profiles and profiles.profiles.roller)
  local offered
  h.conn:call("Shelly.CheckForUpdate"):next(function(result)
    offered = result
  end)
  T.eq("an update check asks the device to look", h.last().url, "http://192.0.2.21/ota/check")
  h.answer({ status = "idle" })
  T.eq("and waits while it looks", #h.waiting(), 0)
  T.eq("for a few seconds", waitingOta(h), nil)
  ShimFireTimers()
  T.eq("then reads what it found", waitingOta(h), "http://192.0.2.21/ota")
  for _, r in ipairs(h.requests) do
    if not r.done and r.url:find("/status$") then
      r.done = true
      r.d:resolve({ code = 200, body = status(false) })
    end
  end
  h.answer({ has_update = true, new_version = "x/v1.14.1-g1", old_version = SHELLY.fw })
  T.eq("as Gen2's offer", offered, { stable = { version = "1.14.1" } })
  local first, second
  h.conn:call("Shelly.CheckForUpdate"):next(function(result)
    first = result
  end)
  h.answer({ status = "idle" })
  h.conn:call("Shelly.CheckForUpdate"):next(function(result)
    second = result
  end)
  h.answer({ status = "idle" })
  ShimFireTimers()
  for _, r in ipairs(h.requests) do
    if not r.done then
      r.done = true
      local ota = r.url:find("/ota$") and { has_update = false, old_version = SHELLY.fw }
      r.d:resolve({ code = 200, body = ota or status(false) })
    end
  end
  T.truthy("two checks at once both settle", first and second)
  local cover
  h.conn:call("Cover.GetStatus", { id = 0 }):next(function(result)
    cover = result
  end)
  h.conn.status["cover:0"] = { id = 0, state = "stopped", aenergy = { total = 150 } }
  h.answer({ state = "open", positioning = true, current_pos = 30, power = 94 })
  T.eq("a roller read as a cover", cover and cover.state, "opening")
  T.eq("with its power, and the energy last read, which its own answer lacks", { cover.apower, cover.aenergy }, {
    94,
    { total = 150 },
  })
  h.conn.status["cover:0"] = nil
  local failed
  h.conn:call("Switch.Set", { id = 0, on = true }):next(nil, function(err)
    failed = err
  end)
  h.answer(nil, 500)
  T.eq("a refusal rejects with its code", failed and failed.code, 500)
  T.truthy("and keeps the connection", h.conn:isConnected())
  h.conn:stop()
  local closed
  h.conn:call("Switch.Set", { id = 0, on = true }):next(nil, function(err)
    closed = err
  end)
  T.eq("not connected", closed and closed.code, -1)
end

T.section("a switch is told as read after its latest command, changed or not")
do
  local h = newHarness()
  h.connect("192.0.2.1:45001")
  --- @return string told What was told of the switches since last asked, in order.
  local function told()
    local out = {}
    for _, c in ipairs(h.changes) do
      out[#out + 1] = c.key .. (c.value.output and " on" or " off")
    end
    h.changes = {}
    return table.concat(out, ",")
  end
  h.conn:call("Switch.Set", { id = 0, on = false })
  h.answer({ ison = false })
  h.answer(status(false))
  T.eq("by the reading after its answer", told(), "switch:0 off")
  h.conn:read()
  h.answer(status(false))
  T.eq("once", told(), "")
  h.conn:read()
  h.conn:call("Switch.Set", { id = 0, on = false })
  h.answer(status(false))
  T.eq("not by one sent before it", told(), "")
  h.answer({ ison = false })
  h.conn:call("Switch.Toggle", { id = 0 })
  h.conn:call("Switch.Set", { id = 0, on = false })
  h.answer(status(false))
  T.eq("nor by one after it, while a later one is on its way", told(), "")
  h.answer({ ison = true })
  h.conn:read()
  h.answer({ ison = false })
  h.answer(status(false))
  T.eq("nor by one sent before the latest was answered", told(), "")
  h.answer(status(false))
  T.eq("but by the one after", told(), "switch:0 off")
  h.conn:call("Switch.Set", { id = 0, on = true })
  h.answer(nil, 500)
  h.conn:read()
  h.answer(status(false))
  T.eq("and not after a refused one", told(), "")
end

T.section("a mode change takes the new settings before reading the status")
do
  local h = newHarness()
  h.connect("192.0.2.1:45001")
  h.syncs = {}
  h.conn:call("Shelly.SetProfile", { name = "roller" })
  T.eq("asks for the mode", h.last().url, "http://192.0.2.21/settings?mode=roller")
  local s = settings()
  s.mode, s.rollers = "roller", { { button_type = "toggle" } }
  h.answer(s)
  T.truthy("the cover is in the config at once", h.conn.config["cover:0"])
  T.eq("and the outputs gone", h.conn.config["switch:0"], nil)
  T.eq("told as a settings change", h.syncs[1], false)
  T.eq("then the status is read", h.last().url, "http://192.0.2.21/status")
  local raw = status(false)
  raw.rollers = { { state = "stop", positioning = true, current_pos = 0 } }
  h.answer(raw)
  T.eq("read in the new mode", h.conn.status["cover:0"].state, "closed")
end

T.section("a moving cover is read every second")
do
  local h = newHarness()
  h.conn:configure("192.0.2.21", "")
  h.answer(SHELLY)
  local s = settings()
  s.mode = "roller"
  s.rollers = { { button_type = "toggle" } }
  h.answer(s)
  local raw = status(false)
  raw.rollers = { { state = "open", positioning = true, current_pos = 10 } }
  h.answer(raw)
  T.eq("opening", h.conn.status["cover:0"].state, "opening")
  local scheduled = {}
  local saved = SetTimer
  SetTimer = function(name, ms, f)
    scheduled[name] = ms
    return saved(name, ms, f)
  end
  h.conn:read()
  h.answer(raw)
  T.eq("every second while it moves", scheduled["G1Poll"], Gen1Connection.MOVING_POLL_MS)
  raw.rollers[1].state = "stop"
  h.conn:read()
  h.answer(raw)
  T.eq("and back to the slow poll when it stops", scheduled["G1Poll"], Gen1Connection.POLL_MS)
  SetTimer = saved
end

T.section("a roller that calibrates answers nothing for a while, and stays connected")
do
  local now = 1000000
  ShimSetClock(function()
    return now
  end)
  local function rollerHarness()
    local h = newHarness()
    h.conn:configure("192.0.2.21", "")
    h.answer(SHELLY)
    local s = settings()
    s.mode, s.rollers = "roller", { { button_type = "toggle" } }
    h.answer(s)
    local raw = status(false)
    raw.rollers = { { state = "stop", positioning = true, current_pos = 72 } }
    h.answer(raw)
    return h
  end
  local h = rollerHarness()
  local connected = h.status()
  h.changes = {}
  local started
  h.conn:call("Cover.Calibrate", { id = 0 }):next(function()
    started = true
  end)
  T.eq("asks it to calibrate", h.last().url, "http://192.0.2.21/roller/0/calibrate")
  -- A 2.5 drops the request as its calibration starts.
  h.answer(nil, 0)
  T.truthy("taken as started", started)
  T.eq("shown calibrating at once", h.conn.status["cover:0"].state, "calibrating")
  T.eq("and told", h.changes[1] and h.changes[1].value.state, "calibrating")
  for i = 1, 5 do
    T.eq("read again " .. i, h.last().url, "http://192.0.2.21/status")
    h.answer(nil, 0)
    now = now + Gen1Connection.MOVING_POLL_MS
    ShimFireTimers()
  end
  T.eq("still connected", h.status(), connected)
  T.eq("never lost", h.lost, 0)
  T.eq("still calibrating", h.conn.status["cover:0"].state, "calibrating")
  local raw = status(false)
  raw.rollers = { { state = "open", positioning = true, current_pos = 72, power = 94 } }
  h.answer(raw)
  T.eq("its first answer shows it again", h.conn.status["cover:0"].state, "opening")

  h = rollerHarness()
  h.conn:call("Cover.Calibrate", { id = 0 })
  h.answer(nil, 0)
  now = now + Gen1Connection.ROLLER_CALIBRATE_MS
  for _ = 1, Gen1Connection.READ_FAILURES do
    ShimFireTimers()
    h.answer(nil, 0)
  end
  T.eq("past the longest calibration, no answer counts again", h.lost, 1)

  h = rollerHarness()
  h.changes = {}
  local refused
  h.conn:call("Cover.Calibrate", { id = 0 }):next(nil, function(err)
    refused = err.code
  end)
  h.answer(nil, 400)
  T.eq("a calibration it answers with an error is refused", refused, 400)
  T.eq("and not shown calibrating", h.conn.status["cover:0"].state, "stopped")
  T.eq("nor told", #h.changes, 0)
  ShimSetClock(nil)
end

T.section("CoIoT: a device that multicasts is left multicasting")
do
  local h = newHarness({ peer = "192.0.2.1:45001" })
  h.connect("")
  for _, req in ipairs(h.requests) do
    T.falsy("no peer set: " .. req.url, req.url:find("coiot_peer"))
  end
  T.eq("shown as multicast", h.peerText, "multicast")
end

T.section("CoIoT: Gen1: Use This Controller for Updates sets the peer, and a datagram reads the device")
do
  local h = newHarness({ peer = "192.0.2.1:45001" })
  h.connect("")
  T.truthy("started", h.conn:useForCoiot())
  T.eq("sets this controller as the peer", h.last().url, "http://192.0.2.21/settings?coiot_peer=192.0.2.1%3A45001")
  h.answer(settings("192.0.2.1:45001"))
  T.eq("shown, with the restart it needs", h.peerText, "192.0.2.1:45001, after a restart")
  T.truthy("waits for a datagram", timerPending("CoIoT"))
  local before = #h.requests
  h.conn:coiot(coap(0xFF00, '{"G":[[0,1101,1]]}'), "192.0.2.21")
  T.eq("a datagram reads /status", h.last().url, "http://192.0.2.21/status")
  T.eq("once", #h.requests, before + 1)
  T.falsy("and no action URLs are needed", timerPending("CoIoT"))
  h.answer(status(true))
  h.conn:coiot(coap(0xFF01, '{"G":[[0,1101,1]]}', 2), "192.0.2.21")
  T.eq("the same report again, with another id, token and serial, reads nothing", #h.requests, before + 1)
  h.conn:coiot(coap(0xFF02, '{"G":[[0,1101,0]]}'), "192.0.2.21")
  T.eq("a new one reads", #h.requests, before + 2)
  h.answer(status(false))
  T.eq("and is the device's", h.conn:coiot(coap(0xFF04, '{"G":[[0,1101,0]]}', 3), "192.0.2.21"), true)
  T.eq("as is one that reads nothing", #h.requests, before + 2)
  h.conn:coiot("\80\30\255", "192.0.2.21")
  T.eq("what isn't CoAP is not the device's", h.conn:coiot("not coap", "192.0.2.21"), false)
  T.eq("and reads nothing", #h.requests, before + 2)
  before = before + 1
  T.eq("another device's is not this one's", h.conn:coiot(coap(0xFF03, '{"G":[[0,1101,1]]}'), "192.0.2.99"), false)
  T.eq("and reads nothing", #h.requests, before + 1)
end

T.section("CoIoT on a sleeping device: set at its next wake, restarted to take it, and its datagrams wake the driver")
do
  local persist = require("lib.persist")
  persist:delete("ShellyGen1PendingPeer")
  local h = newHarness({ peer = "192.0.2.1:45001" })
  h.conn:setSleepy(true)
  h.connect("")
  h.conn:read()
  h.answer(nil, 0)
  T.eq("asleep", h.status(), "Sleeping")
  local before = #h.requests
  T.truthy("taken while it sleeps", h.conn:useForCoiot())
  T.eq("nothing sent to a device that is asleep", #h.requests, before)
  T.eq("shown waiting for its wake", h.peerText, "192.0.2.1:45001, at its next wake")

  h.conn:coiot(coap(0xFF10, '{"G":[[0,1101,1]]}'), "192.0.2.21")
  T.eq("a datagram from it reads it", h.last().url, "http://192.0.2.21/status")
  h.conn:coiot(coap(0xFF11, '{"G":[[0,1101,1]]}'), "192.0.2.21")
  T.eq("a second one during that read doesn't start it over", #h.requests, before + 1)
  local awake = status(false, 0)
  awake.mac = SHELLY.mac
  h.answer(awake)
  T.eq("connected in that wake", h.status(), "Connected")
  T.eq("the peer is set while it is awake", h.last().url, "http://192.0.2.21/settings?coiot_peer=192.0.2.1%3A45001")
  h.answer(settings("192.0.2.1:45001"))
  T.eq("and it is restarted to take it", h.last().url, "http://192.0.2.21/reboot")
  T.eq("shown", h.peerText, "192.0.2.1:45001")
  T.eq("no longer waiting", persist:get("ShellyGen1PendingPeer"), nil)

  h.conn:coiot(coap(0xFF12, '{"G":[[0,1101,0]]}'), "192.0.2.99")
  T.eq("another device's datagram is not this one's", h.last().url, "http://192.0.2.21/reboot")

  h.answer({ ok = true })
  h.conn:read()
  h.answer(nil, 0)
  local slept = #h.requests
  h.conn:coiot(coap(0xFF13, '{"G":[[0,1101,1]]}'), "192.0.2.21")
  h.answer(awake)
  for i = slept + 1, #h.requests do
    T.falsy(
      "the next wake sets and restarts nothing: " .. h.requests[i].url,
      h.requests[i].url:find("coiot_peer") or h.requests[i].url:find("reboot")
    )
  end
end

T.section("CoIoT on a sleeping device: a peer asked for one device isn't set on another at the address")
do
  local persist = require("lib.persist")
  persist:set("ShellyGen1PendingPeer", { peer = "192.0.2.1:45001", mac = "02000000FFFF" })
  local h = newHarness({ peer = "192.0.2.1:45001" })
  h.conn:setSleepy(true)
  h.connect("")
  for _, r in ipairs(h.requests) do
    T.falsy("not set: " .. r.url, r.url:find("coiot_peer") or r.url:find("reboot"))
  end
  persist:delete("ShellyGen1PendingPeer")
end

T.section("a device the driver stops as it syncs isn't set up further")
do
  local h = newHarness({ peer = "192.0.2.1:45001" })
  h.conn.opts.onSync = function(conn)
    conn:stop()
  end
  h.connect("192.0.2.1:45999")
  local again = newHarness({ peer = "192.0.2.1:45001" })
  again.connect("192.0.2.1:45001")
  again.conn.opts.onSync = h.conn.opts.onSync
  again.conn:read()
  local restarted = status(false, 0)
  restarted.uptime = 3
  again.answer(restarted)
  again.answer(SHELLY)
  again.answer(settings("192.0.2.1:45999"))
  T.falsy("stopped as it was read after a restart", again.conn:isConnected())
  for _, c in ipairs({ h, again }) do
    for _, r in ipairs(c.requests) do
      T.falsy("nothing sent to it: " .. r.url, r.url:find("coiot_peer") or r.url:find("actions"))
    end
  end
end

T.section("a sleeping Shelly that wakes after another one answered at its address")
do
  local h = newHarness({ password = "" })
  h.conn.opts.accepts = function(shelly)
    return shelly.mac == SHELLY.mac
  end
  h.connect()
  h.conn:setSleepy(true)
  h.conn:read()
  h.answer(nil, 0)
  local other = status(false)
  other.mac = "02000000B0FF"
  h.conn:coiot(coap(1, '{"G":[[0,1101,1]]}'), "192.0.2.21")
  h.answer(other)
  h.answer({ type = "SHSW-1", mac = other.mac, auth = false, fw = SHELLY.fw })
  T.eq("the other is turned away", #h.waiting(), 0)
  local sent = #h.requests
  h.conn:coiot(coap(2, '{"G":[[0,1101,1]]}'), "192.0.2.21")
  T.truthy("its own report has it read again", #h.requests > sent)
  h.conn:stop()
end

T.section("another Shelly at the address is told apart by any read")
do
  local other = { type = "SHSW-25", mac = "02000000B0FF", auth = true }
  local function connected()
    local h = newHarness({ password = "pw" })
    h.conn.opts.accepts = function(shelly)
      if shelly.mac == SHELLY.mac then
        return true
      end
      h.turnedAway = shelly.mac
      h.conn:stop()
      return false
    end
    h.connect()
    h.changes, h.heard = {}, 0
    return h
  end
  local reading = status(true, 5)
  reading.mac, reading.uptime = other.mac, 90000
  for _, case in ipairs({
    {
      "a poll's",
      function(h)
        h.conn:read()
        h.answer(reading)
      end,
    },
    {
      "a light's",
      function(h)
        h.conn:call("Light.GetStatus", { id = 0 })
        h.answer(reading)
      end,
    },
    {
      "a refused calibration",
      function(h)
        h.conn:call("Cover.Calibrate", { id = 0 })
        h.answer(nil, 401)
      end,
    },
    {
      "a sleeping device's as it wakes",
      function(h)
        h.conn:setSleepy(true)
        h.conn:read()
        h.answer(nil, 0)
        h.conn:wake()
        T.truthy("the wake reads /status first", h.last().url:find("/status$"))
        h.answer(nil, 401)
      end,
    },
  }) do
    local h = connected()
    case[2](h)
    local asked = h.answer(other)
    T.truthy(case[1] .. " read asks who answers", asked.url:find("/shelly$"))
    T.eq(case[1] .. " without a login", asked.headers.Authorization, nil)
    T.eq(case[1] .. " and the driver turns it away", h.turnedAway, other.mac)
    T.eq(case[1] .. " with nothing it reported taken", { #h.changes, #h.events }, { 0, 0 })
    T.eq(case[1] .. " nor the device heard", h.heard, 0)
    T.eq(case[1] .. " and nothing more asked", #h.waiting(), 0)
    T.falsy(case[1] .. " then or later", timerPending("Poll") or timerPending("Reconnect"))
  end
  local h = connected()
  reading.mac = "02:00:00:00:b0:01"
  h.conn:read()
  h.answer(reading)
  T.truthy("its own MAC written another way is still its own", h.conn:isConnected())
end

T.section("CoIoT on a sleeping device that is awake when it is picked")
do
  local persist = require("lib.persist")
  persist:delete("ShellyGen1PendingPeer")
  local h = newHarness({ peer = "192.0.2.1:45001" })
  h.conn:setSleepy(true)
  h.connect("")
  T.truthy("taken", h.conn:useForCoiot())
  T.eq("set at once", h.last().url, "http://192.0.2.21/settings?coiot_peer=192.0.2.1%3A45001")
  h.answer(settings("192.0.2.1:45001"))
  T.eq("and restarted", h.last().url, "http://192.0.2.21/reboot")
  h.answer(nil, 0)
  T.eq("a restart it refuses asks for one", h.peerText, "192.0.2.1:45001, after a restart")
end

T.section("CoIoT: a datagram from a device that doesn't sleep and isn't connected reads nothing")
do
  local h = newHarness({ peer = "192.0.2.1:45001" })
  h.connect("")
  h.conn:stop()
  local before = #h.requests
  h.conn:coiot(coap(0xFF20, '{"G":[[0,1101,1]]}'), "192.0.2.21")
  T.eq("nothing read", #h.requests, before)
end

T.section("CoIoT: with a host name, only from the address the device gave")
do
  local h = newHarness()
  h.conn:configure("porch.local", "")
  h.answer(SHELLY)
  h.answer(settings("192.0.2.1:45001"))
  h.answer(status(false))
  local before = #h.requests
  h.conn:coiot(coap(0xFF00, '{"G":[[0,1101,1]]}'), "192.0.2.99")
  T.eq("another address reads nothing", #h.requests, before)
  h.conn:coiot(coap(0xFF01, '{"G":[[0,1101,1]]}'), "192.0.2.21")
  T.eq("the device's own reads", h.last().url, "http://porch.local/status")
end

T.section("CoIoT: the driver's own peer on an old port is moved")
do
  local h = newHarness({ peer = "192.0.2.1:45001" })
  h.connect("192.0.2.1:45999")
  T.eq("rewritten to the port now", h.last().url, "http://192.0.2.21/settings?coiot_peer=192.0.2.1%3A45001")
  local same = newHarness({ peer = "192.0.2.1:45001" })
  same.connect("192.0.2.1:45001")
  T.eq("the same peer is left", #same.requests, 3)
  T.eq("and shown", same.peerText, "192.0.2.1:45001")
end

T.section("CoIoT: a peer the installer set is left alone")
do
  local h = newHarness({ peer = "192.0.2.1:45001" })
  local before
  h.conn:configure("192.0.2.21", "")
  h.answer(SHELLY)
  h.answer(settings("192.0.2.50:5683"))
  h.answer(status(false))
  before = #h.requests
  T.eq("no setting sent", before, 3)
  T.eq("shown", h.peerText, "192.0.2.50:5683")
end

T.section("no CoIoT: action URLs fill only the empty actions")
do
  local h = newHarness({ peer = "192.0.2.1:45001", actionUrl = "http://192.0.2.1:40001/gen1?k=abc" })
  h.connect("192.0.2.1:45001")
  ShimFireTimers()
  -- The poll fires too; answer requests in order.
  local urls = h.waiting()
  T.contains("reads the actions", table.concat(urls, " "), "/settings/actions")
  for _, r in ipairs(h.requests) do
    if not r.done and r.url:find("/status$") then
      r.done = true
      r.d:resolve({ code = 200, body = status(false) })
    end
  end
  for _, r in ipairs(h.requests) do
    if not r.done and r.url:find("/settings/actions$") then
      r.done = true
      r.d:resolve({
        code = 200,
        body = {
          actions = {
            btn_on_url = { { index = 0, enabled = false, urls = {} }, { index = 1, enabled = false, urls = { "" } } },
            shortpush_url = { { index = 0, enabled = true, urls = { "http://installer/scene" } } },
            out_on_url = { { index = 0, enabled = false, urls = {} } },
            overpower_url = { { index = 0, enabled = false, urls = {} } },
          },
        },
      })
    end
  end
  local set = {}
  for _ = 1, 10 do
    local w = h.waiting()
    if #w == 0 then
      break
    end
    set[#set + 1] = w[1]:match("name=([%w_]+)") .. ":" .. w[1]:match("index=(%d+)")
    T.contains("each with the driver's URL", w[1], "&urls[]=http%3A%2F%2F192.0.2.1%3A40001%2Fgen1%3Fk%3Dabc")
    h.answer({})
  end
  T.eq("the empty button and output actions", set, { "btn_on_url:0", "btn_on_url:1", "out_on_url:0" })
end

T.section("the driver's own action URLs follow a new address or port")
do
  local h = newHarness({ actionUrl = "http://192.0.2.1:40002/gen1?k=abc" })
  h.connect("")
  local read = h.answer({
    actions = {
      btn_on_url = { { index = 0, enabled = true, urls = { "http://192.0.2.1:40001/gen1?k=abc" } } },
      btn_off_url = {
        { index = 0, enabled = true, urls = { "http://installer/scene", "http://192.0.2.9:40001/gen1?k=abc" } },
      },
      out_on_url = { { index = 0, enabled = true, urls = { "http://192.0.2.1:40002/gen1?k=abc" } } },
      out_off_url = { { index = 0, enabled = true, urls = { "http://installer/off?k=other" } } },
      shortpush_url = { { index = 0, enabled = false, urls = {} } },
    },
  })
  T.eq("read on connect", read.url, "http://192.0.2.21/settings/actions")
  local set = {}
  for _ = 1, 10 do
    local w = h.waiting()
    if #w == 0 then
      break
    end
    set[#set + 1] = w[1]
    h.answer({})
  end
  T.eq("only the actions with a stale URL of the driver's", #set, 2)
  T.contains(
    "the driver's own moved to the new port",
    set[2],
    "name=btn_on_url&enabled=true&urls[]=http%3A%2F%2F192.0.2.1%3A40002%2Fgen1%3Fk%3Dabc"
  )
  T.contains(
    "the installer's kept beside it, as it was",
    set[1],
    "urls[]=http%3A%2F%2Finstaller%2Fscene&urls[]=http%3A%2F%2F192.0.2.1%3A40002%2Fgen1%3Fk%3Dabc"
  )
  T.excludes("an empty action isn't filled while CoIoT may come", table.concat(set, " "), "shortpush")
  T.excludes("another key's URL is someone else's", table.concat(set, " "), "out_off")
end

T.section("action URLs set again while they are being set")
do
  local opts = { actionUrl = "http://192.0.2.1:40001/gen1?k=abc" }
  local h = newHarness(opts)
  h.connect()
  h.answer({ actions = {} })
  local function listed(url)
    return { actions = { out_on_url = { { index = 0, enabled = true, urls = { url } } } } }
  end
  local first, second
  h.conn:setUpActions(true):next(function(n)
    first = n
  end)
  opts.actionUrl = "http://192.0.2.1:40002/gen1?k=abc"
  h.conn:setUpReports():next(function(result)
    second = result.set
  end)
  T.eq("wait for the ones before", #h.waiting(), 1)
  h.answer({ actions = { out_on_url = { { index = 0, enabled = false, urls = {} } } } })
  T.contains("which set the URL they began with", h.waiting()[1], "40001")
  h.answer(listed("http://192.0.2.1:40001/gen1?k=abc"))
  T.eq("and end", first, 1)
  h.answer(listed("http://192.0.2.1:40001/gen1?k=abc"))
  T.contains("then the URL as it is by then goes in", h.waiting()[1], "40002")
  h.answer(listed("http://192.0.2.1:40002/gen1?k=abc"))
  T.eq("last", { second, #h.waiting() }, { 1, 0 })

  local problem
  h.conn:setUpActions(false)
  h.conn:setUpReports():next(nil, function(err)
    problem = err.message
  end)
  h.conn:configure("192.0.2.21", "")
  h.conn:setUpActions(false)
  h.answer({ actions = {} })
  T.contains("ones that wait end with the connection", problem, "the connection ended")
  h.conn:stop()
end

T.section("no action URLs on firmware without them")
do
  local h = newHarness({ actionUrl = "http://192.0.2.1:40001/gen1?k=abc" })
  h.conn:configure("192.0.2.21", "")
  h.answer({ type = "SHSW-1", mac = "02000000B003", fw = "20200601-000000/v1.7.0@abc" })
  h.answer({ coiot = { enabled = false } })
  h.answer(status(false))
  local result
  h.conn:setUpActions():next(function(n)
    result = n
  end)
  T.eq("none set", result, 0)
  T.eq("nothing asked", #h.waiting(), 0)
end

T.section("an EM's toggle is sent as on or off, from the relay's state")
do
  local h = newHarness()
  h.conn:configure("192.0.2.24", "")
  h.answer({ type = "SHEM", mac = "02000000B024", fw = "20200601-000000/v1.7.0@abc" })
  h.answer({ relays = { {} }, coiot = { enabled = false } })
  h.answer({ relays = { { ison = true } }, emeters = {} })
  h.conn:call("Switch.Toggle", { id = 0 })
  T.eq("on turns off", h.last().url, "http://192.0.2.24/relay/0?turn=off")
  h.conn:call("Switch.Toggle", { id = 0 })
  h.answer({ ison = false })
  T.eq("a second, sent with it, turns on again", h.last().url, "http://192.0.2.24/relay/0?turn=on")
  h.conn:call("Switch.Set", { id = 0, on = false })
  h.conn:call("Switch.Toggle", { id = 0 })
  h.answer({ ison = true })
  h.answer({ ison = false })
  T.eq("one after an off turns on", h.last().url, "http://192.0.2.24/relay/0?turn=on")
  h.conn:call("Switch.Set", { id = 0, on = false })
  h.answer({ ison = true })
  h.answer({ ison = false })
  T.eq("then the status is read", h.last().url, "http://192.0.2.24/status")
  h.conn:call("Switch.Toggle", { id = 0 })
  T.eq("one before that is answered turns on too", h.last().url, "http://192.0.2.24/relay/0?turn=on")
  h.answer({ relays = { { ison = false } }, emeters = {} })
  h.answer(nil, 500)
  h.conn:read()
  h.answer({ relays = { { ison = true } }, emeters = {} })
  h.conn:call("Switch.Toggle", { id = 0 })
  T.eq("and one after a reading goes by what that shows", h.last().url, "http://192.0.2.24/relay/0?turn=off")
  h.answer({ ison = false })
  h.answer({ relays = { { ison = false } }, emeters = {} })
  h.conn:call("Switch.Set", { id = 0, on = true })
  h.answer({ ison = true })
  T.eq("an on is read back", h.last().url, "http://192.0.2.24/status")
  local before = h.last()
  before.done = true
  h.conn:call("Switch.Toggle", { id = 0 })
  h.answer({ ison = false })
  before.d:resolve({ code = 200, body = { relays = { { ison = true } }, emeters = {} } })
  T.eq("a reading sent before the next command's answer is read again", h.last().url, "http://192.0.2.24/status")
  h.conn:call("Switch.Toggle", { id = 0 })
  T.eq("and doesn't hide what that command did", h.last().url, "http://192.0.2.24/relay/0?turn=on")
  h.answer({ relays = { { ison = true } }, emeters = {} })
  h.answer(nil, 500)
  h.conn:call("Switch.Toggle", { id = 0 })
  T.eq("which the later one settles", h.last().url, "http://192.0.2.24/relay/0?turn=off")
end

T.section("a dimmer learning its load: its methods, its light read on asking, and a whole status taken")
do
  local h = newHarness()
  -- /status as a Dimmer 2 gives it.
  local function dimmer(calibrated, running, progress, brightness)
    return {
      lights = { { ison = false, brightness = brightness or 70, source = "input" } },
      meters = { { power = 0, total = 0, is_valid = true } },
      inputs = { { input = 0, event = "", event_cnt = 0 }, { input = 0, event = "", event_cnt = 0 } },
      calibrated = calibrated,
      calib_progress = progress,
      calib_status = 0,
      calib_running = running,
    }
  end
  local DIMMER2 = { type = "SHDM-2", mac = "02000000B025", fw = "20230913-114008/v1.14.0-gcb84623", num_meters = 1 }
  local SETTINGS = { lights = { { name = "Den" } }, calibrated = false, coiot = { enabled = false } }
  h.conn:configure("192.0.2.25", "")
  h.answer(DIMMER2)
  h.answer(SETTINGS)
  h.answer(dimmer(false, 0, 0))
  T.eq("it hasn't learned its load", h.conn.status["light:0"].flags, { "uncalibrated" })
  local before = #h.requests
  local methods
  h.conn:call("Shelly.ListMethods", {}):next(function(result)
    methods = result
  end)
  T.eq("its methods say it can", methods, { methods = { "Light.Calibrate" } })
  T.eq("with nothing asked of the device", #h.requests, before)
  local started
  h.conn:call("Light.Calibrate", { id = 0 }):next(function()
    started = true
  end)
  T.eq("told to learn it", h.last().url, "http://192.0.2.25/settings?calibrate=1")
  T.falsy("nothing is read again before the device answers", timerPending("Calibrate"))
  h.answer({ calibrated = false })
  T.truthy("resolves", started)
  T.eq("then /status is read", h.last().url, "http://192.0.2.25/status")
  h.changes = {}
  -- The device has answered, but its status doesn't show it learning yet.
  h.answer(dimmer(false, 0, 0))
  T.eq("which may not show it learning yet", h.conn.status["light:0"].calibration, nil)
  T.eq("so nothing is told", #h.changes, 0)
  T.truthy("and it is read again a moment later", timerPending("Calibrate"))
  before = #h.requests
  ShimFireTimers("G1Calibrate")
  T.eq("with one read", #h.requests, before + 1)
  T.eq("of /status", h.last().url, "http://192.0.2.25/status")
  T.falsy("once", timerPending("Calibrate"))
  h.answer(dimmer(false, 1, 0))
  T.eq("which shows it learning", h.conn.status["light:0"].calibration, { progress = 0 })
  T.eq("told as a change", h.changes[1] and h.changes[1].key, "light:0")
  h.changes = {}
  local light
  h.conn:call("Light.GetStatus", { id = 0 }):next(function(result)
    light = result
  end)
  T.eq("its light is read from /status", h.last().url, "http://192.0.2.25/status")
  T.eq("not answered before the device is", light, nil)
  h.answer(dimmer(true, 0, 100, 10))
  T.eq("and comes back as a light", light and light.id, 0)
  T.eq("with its level", light and light.brightness, 10)
  T.eq("calibrated", light and light.flags, nil)
  T.eq("and not learning", light and light.calibration, nil)
  T.eq("the read is taken as any other, so the status held is the one it saw", h.conn.status["light:0"], light)
  T.eq("and what changed is told", h.changes[1] and h.changes[1].key, "light:0")
  T.eq("once", #h.changes, 1)
  T.eq("with the light it saw", h.changes[1] and h.changes[1].value, light)
  local none = "unset"
  h.changes = {}
  h.conn:call("Light.GetStatus", { id = 3 }):next(function(result)
    none = result
  end)
  h.answer(dimmer(true, 0, 100, 10))
  T.eq("a light the device doesn't have reads as nothing", none, nil)
  T.eq("and a read that shows nothing new tells nothing", #h.changes, 0)

  -- A refresh reads /shelly and /settings and builds the status again from the last /status taken.
  h.conn:refresh()
  h.answer(DIMMER2)
  h.answer(SETTINGS)
  T.eq("a refresh builds on what that read saw", h.conn.status["light:0"].calibration, nil)
  T.eq("so the dimmer still has learned its load", h.conn.status["light:0"].flags, nil)
  T.eq("at the level it was left", h.conn.status["light:0"].brightness, 10)

  h.changes = {}
  local whole = { id = 0, output = true, brightness = 55 }
  h.conn:apply("NotifyFullStatus", { ["light:0"] = whole })
  T.eq("a whole status takes the place of the one held", h.conn.status["light:0"], whole)
  T.eq("and is told", h.changes[1] and h.changes[1].key, "light:0")
  T.eq("with the status", h.changes[1] and h.changes[1].value, whole)
  h.changes = {}
  h.conn:apply("NotifyFullStatus", { ["light:0"] = whole })
  T.eq("and told again when it is the same, as whoever asked for it waits to hear", #h.changes, 1)

  h.conn:call("Light.Set", { id = 0, on = true })
  h.answer({ ison = true, brightness = 10 })
  h.answer(nil, 500)
  h.conn:call("Light.GetStatus", { id = 0 }):next(function(result)
    light = result
  end)
  h.answer(dimmer(true, 0, 100, 30))
  T.eq("its light reads the same after a command that no read has shown", light and light.brightness, 30)
end

T.section("a dimmer told to learn its load isn't read again for it once the driver has another device")
do
  local h = newHarness()
  local function dimmer(running)
    return {
      lights = { { ison = false, brightness = 70, source = "input" } },
      meters = { { power = 0, total = 0, is_valid = true } },
      calibrated = false,
      calib_progress = 0,
      calib_status = 0,
      calib_running = running,
    }
  end
  local function connect(host, mac)
    h.conn:configure(host, "")
    h.answer({ type = "SHDM-2", mac = mac, fw = "20230913-114008/v1.14.0-gcb84623", num_meters = 1 })
    h.answer({ lights = { { name = "Den" } }, calibrated = false, coiot = { enabled = false } })
    h.answer(dimmer(0))
  end
  connect("192.0.2.25", "02000000B025")
  h.conn:call("Light.Calibrate", { id = 0 })
  h.answer({ calibrated = false })
  h.answer(dimmer(0))
  T.truthy("a read waits for the calibration to show", timerPending("Calibrate"))
  h.conn:stop()
  T.falsy("which a stop takes back", timerPending("Calibrate"))

  -- The device's answer comes after the driver has moved to another one.
  connect("192.0.2.25", "02000000B025")
  h.conn:call("Light.Calibrate", { id = 0 })
  T.eq("asked to learn it", h.last().url, "http://192.0.2.25/settings?calibrate=1")
  local asked = h.last()
  h.conn:configure("192.0.2.26", "")
  asked.done = true
  asked.d:resolve({ code = 200, body = { calibrated = false } })
  h.answer({ type = "SHDM-2", mac = "02000000B026", fw = "20230913-114008/v1.14.0-gcb84623", num_meters = 1 })
  h.answer({ lights = { { name = "Hall" } }, calibrated = false, coiot = { enabled = false } })
  h.answer(dimmer(0))
  T.eq("connected to the other device", h.status(), "Connected")
  T.eq("with nothing waiting", #h.waiting(), 0)
  local before = #h.requests
  ShimFireTimers("G1Calibrate")
  T.eq("the first device's calibration reads nothing from the second", #h.requests, before)

  -- A read of the first device's light that is answered after the driver has moved on.
  h.conn:call("Light.GetStatus", { id = 0 })
  local read = h.last()
  read.done = true
  h.conn:configure("192.0.2.27", "")
  h.answer({ type = "SHDM-2", mac = "02000000B027", fw = "20230913-114008/v1.14.0-gcb84623", num_meters = 1 })
  h.answer({ lights = { { name = "Stairs" } }, calibrated = false, coiot = { enabled = false } })
  h.answer(dimmer(0))
  h.changes = {}
  read.d:resolve({ code = 200, body = dimmer(1) })
  T.eq("a late answer from one device isn't taken as another's", h.conn.status["light:0"].calibration, nil)
  T.eq("nor told", #h.changes, 0)
end

T.section("a calibration's read that answers while another read is on its way is left to that read")
do
  local h = newHarness()
  local function dimmer(running, uptime, presses)
    return {
      lights = { { ison = false, brightness = 70, source = "input" } },
      meters = { { power = 0, total = 0, is_valid = true } },
      inputs = { { input = 0, event = "S", event_cnt = presses }, { input = 0, event = "", event_cnt = 0 } },
      calibrated = false,
      calib_progress = 0,
      calib_status = 0,
      calib_running = running,
      uptime = uptime,
    }
  end
  h.conn:configure("192.0.2.28", "")
  h.answer({ type = "SHDM-2", mac = "02000000B028", fw = "20230913-114008/v1.14.0-gcb84623", num_meters = 1 })
  h.answer({ lights = { { name = "Den", btn_type = "one_button" } }, calibrated = false, coiot = { enabled = false } })
  h.answer(dimmer(1, 100, 0))
  -- A poll's read goes out, then the calibration's, and the device answers the later one first.
  h.conn:read()
  local poll = h.last()
  h.conn:call("Light.GetStatus", { id = 0 })
  local asked = h.last()
  T.truthy("two reads are on their way", poll ~= asked and not poll.done and not asked.done)
  h.changes, h.events = {}, {}
  local before = #h.requests
  asked.done = true
  asked.d:resolve({ code = 200, body = dimmer(0, 105, 1) })
  T.eq(
    "the later read's answer isn't taken ahead of the earlier",
    h.conn.status["light:0"].calibration,
    { progress = 0 }
  )
  T.eq("so its press isn't told", #h.events, 0)
  poll.done = true
  poll.d:resolve({ code = 200, body = dimmer(1, 103, 0) })
  T.eq("the earlier read is taken when it answers", h.conn.status["light:0"].calibration, { progress = 0 })
  T.eq("and isn't read as a restart: nothing more is asked of the device", #h.requests, before)
  T.eq("nor as a press", #h.events, 0)
  local told = false
  for _, change in ipairs(h.changes) do
    told = told or change.key == "light:0"
  end
  T.falsy("and the light, unchanged, isn't told", told)

  -- The other way round: the calibration's read goes out first, a poll's after it, and the poll answers first.
  h.conn:call("Light.GetStatus", { id = 0 })
  asked = h.last()
  h.conn:read()
  poll = h.last()
  T.truthy("two reads are on their way again", poll ~= asked and not poll.done and not asked.done)
  poll.done = true
  poll.d:resolve({ code = 200, body = dimmer(0, 110, 1) })
  T.eq("the later read, answered first, shows the run over", h.conn.status["light:0"].calibration, nil)
  h.changes, h.events = {}, {}
  before = #h.requests
  asked.done = true
  asked.d:resolve({ code = 200, body = dimmer(1, 108, 0) })
  T.eq("the earlier read's answer, coming last, isn't taken", h.conn.status["light:0"].calibration, nil)
  T.eq("so it isn't read as a restart", #h.requests, before)
  T.eq("nor as a press", #h.events, 0)
  T.eq("and nothing is told", #h.changes, 0)

  -- An action's call that reports state arrives while the calibration's read is awaited.
  h.conn:call("Light.GetStatus", { id = 0 })
  asked = h.last()
  h.conn:report({ a = "motion_on" })
  asked.done = true
  asked.d:resolve({ code = 200, body = dimmer(1, 112, 1) })
  T.eq("a read sent before an action's call isn't taken either", h.conn.status["light:0"].calibration, nil)
end

T.section("a device with no load to learn lists no such method")
do
  local h = newHarness()
  h.connect("192.0.2.1:45001")
  local methods
  h.conn:call("Shelly.ListMethods", {}):next(function(result)
    methods = result
  end)
  T.eq("none", methods, { methods = {} })
  local refused
  h.conn:call("Light.Calibrate", { id = 0 }):next(nil, function(err)
    refused = err
  end)
  T.eq("and a call to learn one is refused as a method it lacks", refused and refused.code, -32601)
end

T.section("wake reads at once")
do
  local h = newHarness()
  h.connect("192.0.2.1:45001")
  local before = #h.requests
  h.conn:wake()
  T.eq("reads /status", h.last().url, "http://192.0.2.21/status")
  T.eq("once", #h.requests, before + 1)
  h.conn:wake()
  T.eq("a wake while reading waits for it", #h.requests, before + 1)
  h.answer(status(false))
  T.eq("then reads again", #h.requests, before + 2)
end

T.section("a read the device answers, and a CoIoT report from it, both count as hearing it")
do
  local h = newHarness({ peer = "192.0.2.1:45001" })
  h.connect("192.0.2.1:45001")
  local after = h.heard
  h.conn:coiot(coap(0xFF00, '{"G":[[0,1101,1]]}'), "192.0.2.21")
  T.eq("a report from it is heard", h.heard, after + 1)
  h.conn:coiot(coap(0xFF01, '{"G":[[0,1101,1]]}'), "192.0.2.99")
  T.eq("another device's is not", h.heard, after + 1)
  h.answer(status(true))
  T.eq("the read it starts is heard too", h.heard, after + 2)
end

T.section("a restart between readings reads the device in full again")
do
  local h = newHarness()
  h.connect()
  local syncs = #h.syncs
  h.conn:read()
  local later = status(false, 0)
  later.uptime = 400
  h.answer(later)
  T.eq("a reading with uptime rising asks nothing more", #h.waiting(), 0)
  h.conn:read()
  local restarted = status(false, 0)
  restarted.uptime = 3
  h.answer(restarted)
  T.truthy("a lower uptime asks /shelly again", h.waiting()[1] and h.waiting()[1]:find("/shelly$"))
  local updated = {}
  for k, v in pairs(SHELLY) do
    updated[k] = v
  end
  updated.fw = "20240101-000000/v1.14.1-gabc"
  h.answer(updated)
  T.truthy("then /settings", h.waiting()[1] and h.waiting()[1]:find("/settings$"))
  h.answer(settings())
  T.eq("told as a full read", h.syncs[#h.syncs], true)
  T.eq("once", #h.syncs, syncs + 1)
  T.eq("with the firmware it restarted on", h.conn.info.ver, "1.14.1")

  syncs = #h.syncs
  h.conn:refresh()
  T.truthy("Refresh Device asks /shelly too", h.waiting()[1] and h.waiting()[1]:find("/shelly$"))
  h.answer(updated)
  h.answer(settings())
  T.eq("and is a plain read, so Connected doesn't fire", h.syncs[#h.syncs], false)
  T.eq("which then reads the status, and nothing more", h.waiting(), { "http://192.0.2.21/status" })
  local switched = status(true, 0)
  switched.uptime = 400
  h.answer(switched)
  T.eq("so a change the driver missed shows at once", h.conn.status["switch:0"].output, true)
  T.eq("and nothing is set up again on a device that didn't restart", #h.waiting(), 0)
  h.conn:refresh()
  h.answer(nil, 0)
  T.eq("the status is read though the settings couldn't be", h.waiting(), { "http://192.0.2.21/status" })
  h.conn:stop()
end

T.section("a restart whose settings could not be read")
for _, case in ipairs({ { "/shelly fails", false }, { "/settings fails", true } }) do
  local url = "http://192.0.2.1:40001/gen1?k=abc"
  local h = newHarness({ actionUrl = url })
  h.connect()
  h.answer({ actions = {} })
  local syncs = #h.syncs
  --- A reading the device gives a while later.
  local function poll(uptime)
    h.conn:read()
    local raw = status(false, 0)
    raw.uptime = uptime
    h.answer(raw)
  end
  poll(400)
  poll(3)
  if case[2] then
    h.answer(SHELLY)
  end
  h.answer(nil, 0)
  T.eq(case[1] .. ": nothing is asked at once", #h.waiting(), 0)
  T.eq(case[1] .. ": and it stays connected", h.status(), Connection.STATUS.CONNECTED)
  -- Refresh Device reads the settings, but sets up nothing the restart may have lost.
  h.conn:refresh()
  h.answer(SHELLY)
  h.answer(settings())
  T.eq(case[1] .. ": a refresh alone is a plain read", h.syncs[#h.syncs], false)
  local after = status(false, 0)
  after.uptime = 33
  h.answer(after)
  T.contains(case[1] .. ": the reading after it asks again", tostring(h.waiting()[1]), "/shelly")
  h.conn:read()
  T.eq(case[1] .. ": once", #h.waiting(), 2)
  h.answer(SHELLY)
  local raw = status(false, 0)
  raw.uptime = 63
  h.answer(raw)
  h.answer(settings())
  T.eq(case[1] .. ": told as a full read", h.syncs[#h.syncs], true)
  T.contains(case[1] .. ": the action URLs are set up again", tostring(h.waiting()[1]), "/settings/actions")
  h.answer({ actions = {} })
  T.eq(case[1] .. ": with one full read in all", #h.syncs, syncs + 2)
  poll(93)
  T.eq(case[1] .. ": and nothing more is asked", #h.waiting(), 0)
  h.conn:stop()
end

T.section("a restart into another mode, seen before its settings say so")
do
  local h = newHarness()
  local rgbw = { type = "SHRGBW2", mac = "02000000B003", auth = false, fw = SHELLY.fw }
  local function set(mode)
    return { mode = mode, lights = { {} }, coiot = { enabled = true, peer = "" }, device = { hostname = "x" } }
  end
  local function reading(mode, uptime)
    return { mode = mode, lights = { { ison = true, mode = mode, brightness = 50, gain = 50 } }, uptime = uptime }
  end
  h.conn:configure("192.0.2.21", "")
  h.answer(rgbw)
  h.answer(set("color"))
  h.answer(reading("color", 400))
  h.conn:read()
  h.answer(reading("white", 3))
  T.contains("its settings are read", tostring(h.waiting()[1]), "/settings")
  h.answer(set("white"))
  h.conn:read()
  h.answer(reading("white", 33))
  T.contains("then /shelly, for the firmware it restarted on", tostring(h.waiting()[1]), "/shelly")
  h.conn:stop()
end

T.section("settings read before a write and answered after it")
do
  --- Answer the waiting request whose URL matches, out of turn.
  local function reply(h, pattern, body)
    for _, r in ipairs(h.requests) do
      if not r.done and r.url:find(pattern) then
        r.done = true
        r.d:resolve({ code = 200, body = body })
        return
      end
    end
    error("not asked: " .. pattern)
  end
  local roller = settings("192.0.2.200:5683")
  roller.mode, roller.rollers = "roller", { { button_type = "toggle" } }

  local h = newHarness({ peer = "192.0.2.1:45001" })
  h.connect("192.0.2.200:5683")
  h.conn:reloadConfig()
  h.conn:useForCoiot()
  reply(h, "coiot_peer", settings("192.0.2.1:45001"))
  reply(h, "/settings$", settings("192.0.2.200:5683"))
  T.eq("the CoIoT peer stays the one set", h.conn:coiotPeerText(), "192.0.2.1:45001")
  T.contains("and shows", h.peerText, "192.0.2.1:45001")
  h.conn:reloadConfig()
  reply(h, "/settings$", settings("192.0.2.200:5683"))
  T.eq("a read sent after the write is taken", h.conn:coiotPeerText(), "192.0.2.200:5683")

  h.conn:reloadConfig()
  h.conn:call("Shelly.SetProfile", { name = "roller" })
  reply(h, "mode=roller", roller)
  reply(h, "/settings$", settings("192.0.2.200:5683"))
  T.truthy("after a mode change the new mode's parts stay", h.conn.config["cover:0"])
  T.eq("and the old one's are gone", h.conn.config["switch:0"], nil)
  h.conn:stop()

  local url = "http://192.0.2.1:40001/gen1?k=abc"
  h = newHarness({ actionUrl = url })
  h.connect()
  h.answer({ actions = {} })
  h.conn:read()
  local restarted = status(false, 0)
  restarted.uptime = 3
  h.answer(restarted)
  h.answer(SHELLY)
  h.conn:call("Shelly.SetProfile", { name = "roller" })
  reply(h, "mode=roller", roller)
  reply(h, "/settings$", settings())
  T.truthy("a restarted device keeps the mode set since", h.conn.config["cover:0"])
  T.eq("and is told as read in full", h.syncs[#h.syncs], true)
  T.contains("and its action URLs are set up again", table.concat(h.waiting(), " "), "/settings/actions")
  h.conn:stop()

  h = newHarness()
  h.connect()
  h.conn:reloadConfig()
  h.conn:reloadConfig()
  local first, second = h.requests[#h.requests - 1], h.requests[#h.requests]
  second.done, first.done = true, true
  second.d:resolve({ code = 200, body = settings("192.0.2.7:5683") })
  first.d:resolve({ code = 200, body = settings("192.0.2.6:5683") })
  T.eq("of two reads, the one sent last is kept", h.conn:coiotPeerText(), "192.0.2.7:5683")
  h.conn:reloadConfig()
  h.conn:reloadConfig()
  first, second = h.requests[#h.requests - 1], h.requests[#h.requests]
  second.done, first.done = true, true
  second.d:reject({ code = 0, error = "timeout" })
  first.d:resolve({ code = 200, body = settings("192.0.2.8:5683") })
  T.eq("but the one sent first is, when the last fails", h.conn:coiotPeerText(), "192.0.2.8:5683")
  h.conn:stop()
end

T.section("a firmware check under way when the driver is pointed at another device")
for _, case in ipairs({ { "as the device looks", false }, { "as its answer is on the way", true } }) do
  local h = newHarness()
  h.connect()
  local result, failed
  h.conn:call("Shelly.CheckForUpdate"):next(function(updates)
    result = updates
  end, function(err)
    failed = err
  end)
  T.eq(case[1] .. ": the device is told to look", h.last().url, "http://192.0.2.21/ota/check")
  h.answer({ status = "ok" })
  if case[2] then
    ShimFireTimers()
    T.truthy(case[1] .. ": and then asked what it found", waitingOta(h))
  end
  h.conn:configure("192.0.2.99", "")
  if case[2] then
    for _, r in ipairs(h.requests) do
      if r.url:find("/ota$") then
        r.done = true
        r.d:resolve({ code = 200, body = { has_update = true, new_version = "x", old_version = SHELLY.fw } })
      end
    end
  else
    ShimFireTimers()
    T.eq(case[1] .. ": the other device isn't asked", waitingOta(h), nil)
  end
  T.eq(case[1] .. ": there is no answer to act on", result, nil)
  T.eq(case[1] .. ": but a refusal", failed and failed.code, -1)
  h.conn:stop()
end

T.section("writes to one component go out one at a time, the newest last")
do
  --- Send a call, noting how it ends: a result, or the error's code.
  local function send(h, ends, name, method, params)
    h.conn:call(method, params):next(function()
      ends[name] = "taken"
    end, function(err)
      ends[name] = err.code
    end)
  end
  --- What waits for the device, without its address.
  local function waiting(h)
    local paths = {}
    for i, url in ipairs(h.waiting()) do
      paths[i] = url:gsub("^http://[^/]+", "")
    end
    return paths
  end

  local h, ends = newHarness(), {}
  h.connect()
  send(h, ends, "on", "Switch.Set", { id = 0, on = true })
  send(h, ends, "off", "Switch.Set", { id = 0, on = false })
  send(h, ends, "other", "Switch.Set", { id = 1, on = true })
  T.eq("an off waits for the on before it, not for another output", waiting(h), {
    "/relay/0?turn=on",
    "/relay/1?turn=on",
  })
  h.answer({ ison = true })
  T.eq("then goes out, with nothing read in between", waiting(h), { "/relay/1?turn=on", "/relay/0?turn=off" })
  T.eq("the on is answered", ends.on, "taken")
  T.eq("the off not yet", ends.off, nil)
  h.answer({ ison = true })
  h.answer({ ison = false })
  T.eq("until it is taken", ends.off, "taken")
  T.eq("and then the status is read", waiting(h), { "/status" })
  h.answer(status(false))
  h.answer(status(false))
  T.eq("and nothing is left", waiting(h), {})

  ends = {}
  send(h, ends, "first", "Switch.Set", { id = 0, on = true })
  send(h, ends, "second", "Switch.Set", { id = 0, on = false, toggle_after = 5 })
  send(h, ends, "third", "Switch.Set", { id = 0, on = true })
  T.eq("a newer write takes the place of one that waits, whose caller is answered", ends.second, "taken")
  h.answer(nil, 0)
  T.eq("one that fails says so", ends.first, 0)
  T.eq("and the newest still goes out", waiting(h), { "/relay/0?turn=on" })
  h.answer(nil, 500)
  T.eq("with its own answer", ends.third, 500)
  T.eq("and nothing is read, as nothing was taken", waiting(h), {})

  ends = {}
  send(h, ends, "on", "Switch.Set", { id = 0, on = true })
  send(h, ends, "toggle", "Switch.Toggle", { id = 0 })
  send(h, ends, "again", "Switch.Toggle", { id = 0 })
  h.answer({ ison = true })
  T.eq("a toggle counts on the write before it, so it isn't replaced", waiting(h), { "/relay/0?turn=toggle" })
  h.answer({ ison = false })
  T.eq("nor is a second", waiting(h), { "/relay/0?turn=toggle" })
  h.answer(nil, 0)
  T.eq("what the device took is read though the last failed", waiting(h), { "/status" })
  h.answer(status(true))

  ends = {}
  send(h, ends, "on", "Switch.Set", { id = 0, on = true })
  send(h, ends, "off", "Switch.Set", { id = 0, on = false })
  h.conn:configure("192.0.2.21", "")
  T.eq("one that waits ends with the connection", ends.off, -1)
  h.answer({ ison = true })
  T.eq("and isn't sent on the next", waiting(h), { "/shelly" })
  h.conn:stop()

  T.section("a light's writes that wait go out as one")
  h, ends = newHarness(), {}
  local rgbw = { type = "SHRGBW2", mac = "02000000B003", auth = false, fw = SHELLY.fw }
  h.conn:configure("192.0.2.21", "")
  h.answer(rgbw)
  h.answer({ mode = "color", lights = { {} }, coiot = { enabled = true, peer = "" }, device = { hostname = "x" } })
  local lit = { lights = { { ison = true, mode = "color", red = 1, green = 2, blue = 3, gain = 50 } }, uptime = 9 }
  h.answer(lit)
  send(h, ends, "on", "RGBW.Set", { id = 0, on = true })
  send(h, ends, "level", "RGBW.Set", { id = 0, on = true, brightness = 40, transition_duration = 2 })
  send(h, ends, "color", "RGBW.Set", { id = 0, on = true, rgb = { 9, 8, 7 }, white = 0, transition_duration = 0 })
  h.answer({})
  local path = waiting(h)[1]
  T.contains("the color", path, "red=9&green=8&blue=7")
  T.contains("with the level sent before it", path, "gain=40")
  T.contains("at once, as the last asked", path, "transition=0")
  T.eq("both answered", { ends.level, #waiting(h) }, { "taken", 1 })
  send(h, ends, "more", "RGBW.Set", { id = 0, on = true, brightness = 80 })
  send(h, ends, "off", "RGBW.Set", { id = 0, on = false })
  h.answer({})
  T.contains("an off goes out alone", waiting(h)[1], "turn=off")
  T.excludes("with no level", waiting(h)[1], "gain")
  send(h, ends, "dim", "RGBW.Set", { id = 0, on = true, brightness = 10 })
  h.answer({})
  T.contains("and an on after it has only its own level", waiting(h)[1], "gain=10")
  send(h, ends, "picked", "RGBW.Set", { id = 0, on = true, rgb = { 5, 6, 7 }, brightness = 30 })
  send(h, ends, "then off", "RGBW.Set", { id = 0, on = false })
  h.answer({})
  T.contains("an off after a color that waits", waiting(h)[1], "turn=off")
  T.contains("takes the color with it, for the next on", waiting(h)[1], "red=5&green=6&blue=7")
  T.excludes("but not its level", waiting(h)[1], "gain")
  send(h, ends, "late", "RGBW.Set", { id = 0, on = true, brightness = 20 })
  h.conn:call("Shelly.SetProfile", { name = "white" })
  local dim, mode = h.requests[#h.requests - 1], h.requests[#h.requests]
  mode.done, dim.done = true, true
  mode.d:resolve({ code = 200, body = { mode = "white", lights = { {}, {}, {}, {} }, device = { hostname = "x" } } })
  dim.d:resolve({ code = 200, body = {} })
  T.eq("one that waited while the mode changed is refused", ends.late, -32601)
  h.conn:stop()

  T.section("a cover stops at once, whatever is on its way")
  h, ends = newHarness(), {}
  h.conn:configure("192.0.2.21", "")
  h.answer(SHELLY)
  local roller = settings()
  roller.mode, roller.rollers = "roller", { { button_type = "toggle" } }
  h.answer(roller)
  local still = status(false)
  still.rollers = { { state = "stop", positioning = true, current_pos = 50 } }
  h.answer(still)
  send(h, ends, "open", "Cover.Open", { id = 0 })
  send(h, ends, "position", "Cover.GoToPosition", { id = 0, pos = 20 })
  send(h, ends, "stop", "Cover.Stop", { id = 0 })
  T.eq("beside the move before it", waiting(h), { "/roller/0?go=open", "/roller/0?go=stop" })
  T.eq("dropping the one that waited", ends.position, "taken")
  local move, stop = h.requests[#h.requests - 1], h.requests[#h.requests]
  stop.done = true
  stop.d:resolve({ code = 200, body = { state = "stop" } })
  T.eq("is answered itself", ends.stop, "taken")
  T.eq("with nothing read yet", waiting(h), { "/roller/0?go=open" })
  move.done = true
  move.d:resolve({ code = 200, body = { state = "open" } })
  T.eq("and goes out again, as the move may have arrived last", waiting(h), { "/roller/0?go=stop" })
  h.answer({ state = "stop" })
  T.eq("then the status is read", waiting(h), { "/status" })
  h.answer(still)

  send(h, ends, "open", "Cover.Open", { id = 0 })
  send(h, ends, "stop", "Cover.Stop", { id = 0 })
  send(h, ends, "close", "Cover.Close", { id = 0 })
  h.answer({ state = "open" })
  T.eq("another move asked since waits for the stop too", waiting(h), { "/roller/0?go=stop" })
  h.answer({ state = "stop" })
  T.eq("and then goes out, with no second stop", waiting(h), { "/roller/0?go=close" })
  h.answer({ state = "close" })
  T.eq("and the status is read", waiting(h), { "/status" })
  h.conn:stop()
end

T.finish()
