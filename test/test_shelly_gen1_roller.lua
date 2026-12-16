-- A Shelly Shade on a calibrated Gen1 roller, from the readings a real Shelly 2.5 (firmware 1.14.0) gave on a motor
-- that took 9.5 seconds from end to end, through the Gen1 connection and the Shelly driver's shades: what the shade's
-- proxy is told of each move. Sent to a level, the 2.5 gives that level as its position from the start.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_gen1_roller.lua

local T = require("testlib")
require("c4_shim")
require("drivers-common-public.global.timer")
local F = require("c4_fixtures")
local deferred = require("deferred")

--- The controller's clock in ms, and the timers armed on it.
local clock, timers, requests = 1000000, {}, 0
function C4:GetTime()
  return clock
end
SetTimer = function(name, ms, fn)
  timers[name] = { at = clock + ms, fn = fn }
end
CancelTimer = function(name)
  timers[name] = nil
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly_shade/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
function C4:UpdateProperty(name, value)
  Properties[name] = value
end

local PROXY, SHELLY = 5001, 5002
local FakeBlindProxy = require("blind_fake_proxy")
local proxy, told, host
function C4:GetProxyDevices()
  return 792
end
function C4:GetDeviceVariable(_, var)
  return proxy:variable(var)
end
function C4:SendToProxy(id, command, params)
  if id == PROXY then
    proxy:take(command, params or {})
    if command == "MOVING" or command == "STOPPED" then
      told[#told + 1] = FakeBlindProxy.describe(command, params)
    end
  elseif id == SHELLY and host then
    RFP[host](host, command, params)
  elseif id == host then
    ReceivedFromProxy(SHELLY, command, params)
  end
end

local bindings = require("lib.bindings")
local Gen1Connection = require("shelly.gen1_connection")
local Shades = require("shelly.shades")

--- The roller's part of a reading.
local function reading(state, pos, power, was)
  return {
    state = state,
    current_pos = pos,
    power = power,
    last_direction = was,
    positioning = true,
    calibrating = false,
    is_valid = true,
    stop_reason = "normal",
    source = "http",
  }
end

--- A roller at rest at `pos` behind a Shelly Shade, which gives a trace's readings by the ms since the trace began.
--- `refuse` answers a command with that HTTP code, and `slow` holds each reading in `waiting` as it was sent.
--- A trace gives a command's first reading before the command, in the same step: the device has it by its next answer.
local function bench(pos)
  local b = { at = reading("stop", pos, 0, "close"), asked = {}, waiting = {} }
  local SHELLY_25 = { type = "SHSW-25", mac = "02000000B001", auth = false, fw = "20230913-112234/v1.14.0-gcb84623" }
  local SETTINGS = { mode = "roller", rollers = { { button_type = "toggle" } }, coiot = { enabled = true, peer = "" } }
  local uptime = clock

  local function answer(url)
    local path = url:gsub("^http://[^/]+", "")
    if path == "/shelly" then
      return SHELLY_25
    elseif path == "/settings" then
      return SETTINGS
    elseif path:find("^/roller/0") then
      return TableDeepCopy(b.at)
    elseif path == "/status" then
      return {
        rollers = { TableDeepCopy(b.at) },
        inputs = {},
        meters = {},
        wifi_sta = { ip = "192.0.2.21", rssi = -50 },
        uptime = math.floor((clock - uptime) / 1000) + 10,
      }
    end
    return {}
  end

  b.conn = Gen1Connection:new({
    timerPrefix = "Roller",
    onStatus = function() end,
    onSync = function(conn)
      b.shades:sync(conn.config, conn.status)
      host = bindings:getDynamicBinding("shade", "cover:0").bindingId
      b.shades:sync(conn.config, conn.status)
    end,
    onChange = function(key, status)
      b.shades:changed(key, status)
    end,
    get = function(url)
      local d = deferred.new()
      local go = url:match("%?(go=.*)$")
      if go then
        b.asked[#b.asked + 1] = go
      end
      local refused = go and b.refuse
      local body = answer(url)
      local function settle()
        if refused then
          d:reject({ code = refused, error = "HTTP " .. refused })
        else
          d:resolve({ code = 200, body = body })
        end
      end
      if b.slow and url:find("/status$") then
        b.waiting[#b.waiting + 1] = settle
      else
        requests = requests + 1
        timers["Request" .. requests] = { at = clock + 60, fn = settle }
      end
      return d
    end,
  })
  b.shades = Shades:new(function(method, params)
    return b.conn:call(method, params)
  end, function()
    return b.conn:isConnected()
  end)

  timers, told, host = {}, {}, nil
  proxy = FakeBlindProxy.new(pos)
  require("lib.persist"):delete("Blind Travel")
  F.dofileBuild(root .. "/drivers/shelly_shade/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()

  --- Let `ms` pass, a hundredth of a second at a time.
  function b.run(ms)
    local till = clock + ms
    while clock < till do
      clock = clock + 10
      while b.trace and b.trace[1] and b.trace.from + b.trace[1][1] <= clock do
        local step = table.remove(b.trace, 1)
        if type(step[2]) == "function" then
          step[2]()
        else
          b.at = reading(step[2], step[3], step[4], step[5])
        end
      end
      for name, timer in pairs(timers) do
        if timers[name] == timer and timer.at <= clock then
          timers[name] = nil
          timer.fn()
        end
      end
    end
  end
  b.conn:configure("192.0.2.21", "", nil)
  b.run(1000)
  told = {}

  --- Play a trace to its end and let the shade come to rest.
  function b.play(trace)
    trace.from = clock
    b.trace = trace
    b.run(trace[#trace][1] + 12000)
    local out = told
    told = {}
    return out
  end
  return b
end

--- Control4 sends the shade to `level`.
local function to(level)
  return function()
    ReceivedFromProxy(PROXY, "SET_LEVEL_TARGET", { LEVEL_TARGET = tostring(level) })
  end
end

T.section("sent to a level: one move to it, and one stop")
do
  local b = bench(0)
  T.eq(
    "from 0 to 50",
    b.play({
      { 0, "open", 50, 0, "close" },
      { 0, to(50) },
      { 590, "open", 50, 89.33, "close" },
      { 1770, "open", 50, 89.15, "close" },
      { 2870, "open", 50, 89.07, "close" },
      { 3950, "open", 50, 88.77, "close" },
      { 4450, "stop", 50, 0, "open" },
    }),
    { "moving 0>50", "stopped 50" }
  )
  T.eq("the roller was sent there", b.asked, { "go=to_pos&roller_pos=50" })
  local learned = Select(require("lib.persist"):get("Blind Travel"), "opening") or 0
  T.truthy("the travel time learned is that of the whole move, to where it stopped", learned > 80 and learned < 120)
  T.eq(
    "from 50 to 20",
    b.play({
      { 0, "close", 20, 0, "open" },
      { 0, to(20) },
      { 430, "close", 20, 89.89, "open" },
      { 840, "close", 20, 89.88, "open" },
      { 1960, "close", 20, 90.09, "open" },
      { 3040, "close", 20, 89.31, "open" },
      { 3360, "stop", 20, 0, "close" },
    }),
    { "moving 50>20", "stopped 20" }
  )
  local turned = b.play({
    { 0, "open", 80, 0, "close" },
    { 0, to(80) },
    { 610, "open", 80, 89.22, "close" },
    { 1690, "open", 80, 88.21, "close" },
    { 2770, "open", 80, 89.47, "close" },
    { 2990, "close", 30, 0, "open" },
    { 2990, to(30) },
    { 3380, "close", 30, 90.02, "open" },
    { 3780, "close", 30, 89.97, "open" },
    { 4870, "close", 30, 90.01, "open" },
    { 5800, "stop", 30, 0, "close" },
  })
  T.eq(
    "from 20 to 80, turned back to 30 on the way: it closes from just above 30 as soon as the roller turns",
    turned,
    {
      "moving 20>80",
      "moving nil>30",
      "moving 31>30",
      "stopped 30",
    }
  )
  T.eq(
    "then closed",
    b.play({
      { 0, "close", 30, 0, "close" },
      { 0, to(0) },
      { 660, "close", 30, 89.99, "close" },
      { 1850, "close", 30, 89.23, "close" },
      { 2910, "close", 30, 90.3, "close" },
      { 3600, "stop", 0, 0, "close" },
    }),
    { "moving 30>0", "stopped 0" }
  )
end

T.section("opened or closed all the way while it goes to a level that way")
for _, case in ipairs({
  { "open", 0, 50, 100, { "moving 0>50", "moving 0>100", "stopped 100" } },
  { "close", 100, 50, 0, { "moving 100>50", "moving 100>0", "stopped 0" } },
}) do
  local state, from, level, final = case[1], case[2], case[3], case[4]
  local b = bench(from)
  T.eq(
    state .. ": the level it was sent to first doesn't come back",
    b.play({
      { 0, state, level, 0, "stop" },
      { 0, to(level) },
      { 590, state, level, 89.33, "stop" },
      { 1500, state, level, 89.07, "stop" },
      { 1500, to(final) },
      { 2400, state, level, 89.15, "stop" },
      { 3500, state, level, 89.07, "stop" },
      { 4600, state, level, 88.98, "stop" },
      { 5700, state, level, 88.77, "stop" },
      { 6800, state, level, 89.02, "stop" },
      { 9000, "stop", final, 0, state },
    }),
    case[5]
  )
end

T.section("opened by Control4, then sent to 50 and closed a second apart")
do
  local b = bench(0)
  local moves = b.play({
    { 0, "open", 0, 0, "close" },
    { 0, to(100) },
    { 550, "open", 0, 89.28, "close" },
    { 1000, "open", 50, 89.32, "close" },
    { 1000, to(50) },
    { 2000, "close", 24, 0, "open" },
    { 2000, to(0) },
    { 2680, "close", 24, 89.77, "open" },
    { 3860, "close", 24, 90.27, "open" },
    { 5110, "stop", 0, 0, "close" },
  })
  T.eq("each told as it is sent, never as at the 50 it was sent to, and one stop", moves, {
    "moving 0>100",
    "moving nil>50",
    "moving 1>0",
    "moving 24>0",
    "stopped 0",
  })
  T.truthy("the proxy shows it stopped", proxy.stopped, proxy.level)
end

T.section("moved from the Shelly app or a wall switch")
do
  local b = bench(0)
  local function seen()
    b.conn:read()
  end
  T.eq(
    "sent to 50 in the app: one move there, and one stop",
    b.play({
      { 0, "open", 50, 0, "close" },
      { 0, seen },
      { 590, "open", 50, 89.33, "close" },
      { 2870, "open", 50, 89.07, "close" },
      { 4450, "stop", 50, 0, "open" },
    }),
    { "moving 0>50", "stopped 50" }
  )
  T.eq(
    "and on to 80, sent there again to 70 on the way",
    b.play({
      { 0, "open", 80, 0, "open" },
      { 0, seen },
      { 590, "open", 80, 89.33, "open" },
      { 1200, "open", 70, 89.07, "open" },
      { 2900, "stop", 70, 0, "open" },
    }),
    { "moving 50>80", "moving nil>70", "stopped 70" }
  )

  b = bench(0)
  T.eq(
    "opened at the wall and closed after four seconds: one turn, where it turned",
    b.play({
      { 0, "open", 0, 89.55, "close" },
      { 0, seen },
      { 740, "open", 0, 90.01, "close" },
      { 1700, "open", 0, 90.12, "close" },
      { 2770, "open", 0, 90.43, "close" },
      { 3960, "close", 47, 5.66, "open" },
      { 3960, seen },
      { 4590, "close", 47, 91.19, "open" },
      { 5860, "close", 47, 91.23, "open" },
      { 8090, "close", 47, 91.48, "open" },
      { 9000, "stop", 0, 0, "close" },
    }),
    { "moving 0>100", "stopped 47", "moving 47>0", "stopped 0" }
  )

  T.eq(
    "opened at the wall after Control4 had sent it to 50 and it stopped there",
    (function()
      b.play({
        { 0, "open", 50, 0, "close" },
        { 0, to(50) },
        { 4450, "stop", 50, 0, "open" },
      })
      return b.play({
        { 0, "open", 50, 0, "open" },
        { 0, seen },
        { 2000, "open", 50, 90, "open" },
        { 4700, "stop", 100, 0, "open" },
      })
    end)(),
    { "moving 50>100", "stopped 100" }
  )
end

T.section("a command the Shelly refuses, and one a reading sent before it is answered after")
do
  local b = bench(0)
  b.refuse = 400
  b.play({ { 0, to(50) } })
  b.refuse = nil
  T.eq("a refused one leaves the shade where it is", proxy.level, 0)
  T.eq("and says nothing of the next time it stands at that level", b.conn.sent, {})

  b = bench(0)
  b.slow = true
  b.conn:read()
  to(50)()
  b.run(100)
  b.at = reading("open", 50, 0, "close")
  table.remove(b.waiting, 1)()
  T.truthy("a reading from before the command doesn't end it", b.conn.sent[0])
  b.slow = false
  table.remove(b.waiting, 1)()
  T.eq("the one after it has the level as its target", b.conn.status["cover:0"].target_pos, 50)
  T.eq("and is where it was", b.conn.status["cover:0"].current_pos, 0)
  local asked
  b.conn:call("Cover.GetStatus", { id = 0 }):next(function(cover)
    asked = cover
  end)
  b.run(100)
  T.eq("and so it is when the shade asks", { asked.current_pos, asked.target_pos }, { 0, 50 })
  b.at = reading("stop", 50, 0, "open")
  b.run(1500)
  T.eq("until it stops there", b.conn.status["cover:0"].current_pos, 50)
  T.eq("with no target left", b.conn.status["cover:0"].target_pos, nil)
  T.eq("nor command", b.conn.sent, {})
end

T.finish()
