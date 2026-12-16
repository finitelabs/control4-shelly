-- Tests for src/shelly/link.lua: the generation known or asked, the probe retried while the
-- device doesn't answer, fast first contact with a device that sleeps, another device at the address,
-- and calls and fields going to the connection in use.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_link.lua

local T = require("testlib")
require("c4_shim")
require("drivers-common-public.global.timer")

local deferred = require("deferred")
local persist = require("lib.persist")
local Link = require("shelly.link")

--- The driver got through to its device at `host` before, as a saved generation alone doesn't tell.
local function reachedAt(host)
  persist:set("ShellyReachedHost", host)
end

local function fake(name)
  local c =
    { name = name, configured = {}, stopped = 0, connects = 0, refreshes = 0, connected = false, info = { app = name } }
  c.opts = { onStatus = function() end }
  function c:say(text)
    self.opts.onStatus(text, text == "Connected")
  end
  function c:configure(...)
    self.configured[#self.configured + 1] = { ... }
  end
  function c:stop()
    self.stopped = self.stopped + 1
  end
  function c:connect()
    self.connects = self.connects + 1
  end
  function c:refresh()
    self.refreshes = self.refreshes + 1
  end
  function c:isConnected()
    return self.connected
  end
  function c:wake()
    self.wakes = (self.wakes or 0) + 1
  end
  function c:call(method)
    return deferred.new():resolve(name .. ":" .. method)
  end
  return c
end

local function harness()
  persist:delete("ShellyReachedHost")
  local h = { gen2 = fake("gen2"), gen1 = fake("gen1"), probes = {}, gens = {} }
  h.link = Link:new({
    gen2 = h.gen2,
    gen1 = h.gen1,
    timerPrefix = "L",
    onStatus = function() end,
    accepts = function(shelly)
      if h.own and shelly.mac ~= h.own then
        h.link:stop()
        return false
      end
      return true
    end,
    onGen = function(gen)
      h.gens[#h.gens + 1] = gen
    end,
    probe = function(host, timeout)
      local d = deferred.new()
      h.probes[#h.probes + 1] = { host = host, timeout = timeout, d = d }
      return d
    end,
  })
  return h
end

T.section("the generation from /shelly")
T.eq("Gen2+ says it", Link.genOf({ gen = 3 }), 3)
T.eq("Gen1 gives a type and no gen", Link.genOf({ type = "SHSW-1" }), 1)
T.eq("anything else is unknown", Link.genOf({}), nil)

T.section("a known generation is used without asking")
do
  local h = harness()
  reachedAt("192.0.2.21")
  h.link:configure("192.0.2.21", "pw", nil, 1, "owner")
  T.eq("no probe", #h.probes, 0)
  T.eq("Gen1 configured with the login", h.gen1.configured[1], { "192.0.2.21", "pw", "owner" })
  T.eq("fields come from it", h.link.info.app, "gen1")
  local result
  h.link:call("Switch.Set"):next(function(r)
    result = r
  end)
  T.eq("calls go to it", result, "gen1:Switch.Set")
  reachedAt("192.0.2.22")
  h.link:configure("192.0.2.22", "", 7443, 2)
  T.eq("Gen2 configured with its TLS port", h.gen2.configured[1], { "192.0.2.22", "", 7443 })
  T.truthy("and Gen1 stopped", h.gen1.stopped > 0)
end

T.section("an unknown generation is asked, while Gen2 tries")
do
  local h = harness()
  h.link:configure("192.0.2.21", "", nil, nil, "")
  T.eq("Gen2 tries", #h.gen2.configured, 1)
  T.eq("and the device is asked", h.probes[1].host, "192.0.2.21")
  h.probes[1].d:resolve({ type = "SHSW-25" })
  T.eq("a Gen1 answer is told", h.gens, { 1 })
  T.eq("and moves to Gen1", #h.gen1.configured, 1)
  T.truthy("stopping Gen2", h.gen2.stopped > 0)
end

T.section("no answer asks again later, until Gen2 gets through")
do
  local h = harness()
  h.link:configure("192.0.2.21", "")
  h.probes[1].d:reject({ code = 0, error = "timeout" })
  T.truthy("asks again", Timer["LProbe"] ~= nil)
  ShimFireTimers()
  T.eq("asked twice", #h.probes, 2)
  h.gen2.connected = true
  h.probes[2].d:reject({ code = 0, error = "timeout" })
  T.falsy("not once Gen2 is connected", Timer["LProbe"] ~= nil)
end

T.section("a new address drops the old question")
do
  local h = harness()
  h.link:configure("192.0.2.21", "")
  h.link:configure("192.0.2.40", "", nil, 2)
  h.probes[1].d:resolve({ type = "SHSW-1" })
  T.eq("the old answer is ignored", #h.gen1.configured, 0)
end

T.section("a saved Gen1 connection that finds no Gen1 device asks again, and moves to Gen2")
do
  local h = harness()
  reachedAt("192.0.2.21")
  h.link:configure("192.0.2.21", "", nil, 1)
  T.eq("no probe while the generation is known", #h.probes, 0)
  h.gen1.onRefused()
  T.eq("asked", #h.probes, 1)
  h.probes[1].d:reject({ code = 0 })
  T.truthy("no answer asks again, as nothing else tries", Timer["LProbe"] ~= nil)
  ShimFireTimers()
  h.probes[2].d:resolve({ gen = 2, id = "shellyplus1-02000000c0de" })
  T.eq("the new generation is told", h.gens, { 2 })
  T.eq("and Gen2 connects", #h.gen2.configured, 1)
  T.truthy("Gen1 stopped", h.gen1.stopped > 0)
end

T.section("a saved Gen2 connection that keeps failing asks again, and moves to Gen1")
do
  local h = harness()
  reachedAt("192.0.2.21")
  h.link:configure("192.0.2.21", "", nil, 2)
  h.gen2:say("Offline, retrying in 5 seconds")
  h.gen2:say("Connecting")
  h.gen2:say("Offline, retrying in 10 seconds")
  T.eq("not after two", #h.probes, 0)
  h.gen2:say("Offline, retrying in 20 seconds")
  T.eq("after three in a row", #h.probes, 1)
  h.probes[1].d:resolve({ type = "SHSW-25" })
  T.eq("Gen1 is told", h.gens, { 1 })
  T.eq("and connects", #h.gen1.configured, 1)
  h.gen2:say("Offline, retrying in 40 seconds")
  T.eq("the old connection's statuses count for nothing", #h.probes, 1)
end

T.section("another device's answer leaves the connection on the driver's own generation")
for _, case in ipairs({
  { own = "gen2", gen = 2, other = { type = "SHSW-25", mac = "02000000B0FF" } },
  { own = "gen1", gen = 1, other = { gen = 2, mac = "02000000B0FF" } },
}) do
  local name = "the driver's " .. case.own .. " device: "
  local h = harness()
  h.own = "02000000B001"
  reachedAt("192.0.2.21")
  h.link:configure("192.0.2.21", "", nil, case.gen)
  if case.gen == 1 then
    h.gen1.onRefused()
  else
    for _ = 1, 3 do
      h.gen2:say("Offline, retrying in 5 seconds")
    end
  end
  h.probes[1].d:resolve(case.other)
  T.eq(name .. "the other one's generation isn't told", h.gens, {})
  T.eq(name .. "nor connected to", #h.gen1.configured + #h.gen2.configured, 1)
  T.eq(name .. "which the driver stopped", h[case.own].stopped, 1)
  T.falsy(name .. "and which isn't asked again", Timer["LProbe"] ~= nil)
  h.link:wake()
  T.eq(name .. "a wake goes to its own connection", h[case.own].wakes, 1)
  h.link:refresh()
  T.eq(name .. "and so does a refresh", h[case.own].refreshes, 1)
end

T.section("a device tried again after another one answered")
do
  local h = harness()
  h.own = "02000000B001"
  reachedAt("192.0.2.21")
  h.link:configure("192.0.2.21", "", nil, 2, "", true)
  T.eq("is connected to as its generation says", #h.gen2.configured, 1)
  T.eq("while who answers is asked at once", #h.probes, 1)
  h.probes[1].d:reject({ code = 307 })
  T.falsy("no answer leaves the connection to keep trying", Timer["LProbe"] ~= nil)
  h.link:configure("192.0.2.21", "", nil, 2, "", true)
  h.gen2:say("Connecting")
  h.probes[2].d:resolve({ gen = 2, mac = h.own })
  T.eq("its own answer too", #h.gen2.configured + h.gen2.connects, 2)
  h.link:configure("192.0.2.21", "", nil, 1, "", true)
  T.eq("a Gen1 one isn't asked twice, as its connection asks first", #h.probes, 2)
end

T.section("a connect between failures starts the count again, and a failed check isn't retried")
do
  local h = harness()
  reachedAt("192.0.2.21")
  h.link:configure("192.0.2.21", "", nil, 2)
  h.gen2:say("Offline, retrying in 5 seconds")
  h.gen2:say("Offline, retrying in 10 seconds")
  h.gen2:say("Connected")
  h.gen2:say("Offline, retrying in 5 seconds")
  h.gen2:say("Offline, retrying in 10 seconds")
  T.eq("no probe", #h.probes, 0)
  h.gen2:say("Offline, retrying in 20 seconds")
  h.probes[1].d:reject({ code = 0 })
  T.falsy("the connection keeps trying on its own", Timer["LProbe"] ~= nil)
  h.probes[1] = nil
  h.gen2:say("Offline, retrying in 40 seconds")
  h.gen2:say("Offline, retrying in 80 seconds")
  h.gen2:say("Offline, retrying in 160 seconds")
  h.probes[#h.probes].d:resolve({ gen = 2 })
  T.eq("the same generation stays", #h.gen2.configured, 1)
end

T.section("until it first answers, a device at a new address is asked every second, and connected when it does")
do
  local now = 1000000
  ShimSetClock(function()
    return now
  end)
  local h = harness()
  h.link:configure("192.0.2.21", "")
  T.eq("asked with a short wait", h.probes[1].timeout, 3)
  for i = 1, 4 do
    h.probes[i].d:reject({ code = 0, error = "timeout" })
    ShimFireTimers()
  end
  T.eq("asked again after each miss", #h.probes, 5)
  T.eq("without the wait growing", h.link.probeDelay, 5)

  h.gen2:say("Offline, retrying in 20 seconds")
  h.probes[5].d:resolve({ gen = 3, id = "shellyhtg3-02000000c0de", sleep_mode = true })
  T.eq("an awake Gen2+ device is connected at once", h.gen2.connects, 1)
  T.truthy("and asked again until the connection gets through", Timer["LProbe"] ~= nil)
  h.gen2:say("Connecting")
  ShimFireTimers()
  h.probes[6].d:resolve({ gen = 3 })
  T.eq("a connect under way is left to finish", h.gen2.connects, 1)
  h.gen2.connected = true
  h.gen2:say("Connected")
  ShimFireTimers()
  T.eq("not asked once it is connected", #h.probes, 6)

  h.gen2.connected = false
  h.gen2:say("Offline, retrying in 5 seconds")
  h.link:refresh()
  T.eq("a device reached once isn't asked fast again", #h.probes, 6)
  ShimSetClock(nil)
end

T.section("a sleeping Gen1 device found fast is asked until its connection gets through")
do
  local h = harness()
  h.link:configure("192.0.2.70", "")
  h.probes[1].d:resolve({ type = "SHDW-2", sleep_mode = true })
  T.eq("moves to Gen1, which connects", #h.gen1.configured, 1)
  h.gen1:say("Offline, retrying in 5 seconds")
  ShimFireTimers("LProbe")
  T.eq("asked again after it fell asleep mid-read", #h.probes, 2)
  h.probes[2].d:resolve({ type = "SHDW-2", sleep_mode = true })
  T.eq("and connected again while it is awake", h.gen1.connects, 1)
  h.gen1:say("Offline, retrying in 10 seconds")
  h.gen1:say("Offline, retrying in 20 seconds")
  ShimFireTimers("LProbe")
  T.eq("its failed connects don't end the fast asking", #h.probes, 3)
  h.probes[3].d:reject({ code = 0, error = "timeout" })
  T.truthy("which goes on", Timer["LProbe"] ~= nil)
end

T.section("after 10 minutes the asking slows again, and Refresh Device asks fast once more")
do
  local now = 1000000
  ShimSetClock(function()
    return now
  end)
  local h = harness()
  h.link:configure("192.0.2.21", "")
  now = now + 601 * 1000
  h.probes[1].d:reject({ code = 0, error = "timeout" })
  T.eq("the wait doubles again", h.link.probeDelay, 10)
  ShimFireTimers()
  T.eq("with the usual timeout", h.probes[2].timeout, 5)
  h.link:refresh()
  T.eq("Refresh Device asks at once", h.probes[3].timeout, 3)
  T.eq("and refreshes the connection", h.gen2.refreshes, 1)
  ShimSetClock(nil)
end

T.section("a sign that the device may be awake asks it now instead of at the next try")
do
  local now = 1000000
  ShimSetClock(function()
    return now
  end)
  local h = harness()
  h.link:askAgain()
  T.eq("nothing is asked without an address", #h.probes, 0)
  h.link:configure("flood.local", "")
  h.link:askAgain()
  T.eq("a question under way is left to be answered", #h.probes, 1)
  now = now + 601 * 1000
  h.probes[1].d:reject({ code = 0, error = "timeout" })
  h.link:askAgain()
  T.eq("one waiting for the next try is asked", #h.probes, 2)
  T.falsy("in place of that try", Timer["LProbe"])
  h.probes[2].d:resolve({ type = "SHWT-1" })
  T.eq("and connects as what it answers", #h.gen1.configured, 1)
  h.link:stop()
  h.link:askAgain()
  T.eq("a stopped connection asks nothing", #h.probes, 2)
  ShimSetClock(nil)
end

T.section("a device reached before isn't asked fast")
do
  local h = harness()
  reachedAt("192.0.2.21")
  h.link:configure("192.0.2.21", "", nil, 1)
  h.link:refresh()
  T.eq("no probe", #h.probes, 0)
end

T.section("a generation saved before the driver got through still asks fast, and stops at a login")
do
  local h = harness()
  h.link:configure("192.0.2.70", "", nil, 1)
  T.eq("asked fast though the generation is known", h.probes[1].timeout, 3)
  h.gen1:say("Password required")
  h.probes[1].d:resolve({ type = "SHDW-2", auth = true })
  T.eq("not connected again past the login", h.gen1.connects, 0)
  T.falsy("and not asked again until the login changes", Timer["LProbe"] ~= nil)
  h.link:configure("192.0.2.70", "pw", nil, 1)
  T.eq("a new password asks fast again", #h.probes, 2)
  h.gen1.connected = true
  h.gen1:say("Connected")
  T.eq("the address is kept as reached", persist:get("ShellyReachedHost"), "192.0.2.70")
end

T.section("a sleeping device not reached yet is asked on, however its connects end")
do
  local now = 1000000
  ShimSetClock(function()
    return now
  end)
  local h = harness()
  h.gen2.sleepy = true
  h.link:configure("192.0.2.16", "", nil, 2)
  h.gen2:say("Sleeping")
  h.probes[1].d:resolve({ gen = 2 })
  T.eq("connected while it answers", h.gen2.connects, 1)
  h.gen2:say("Connecting")
  h.gen2:say("Sleeping")
  now = now + 601 * 1000
  ShimFireTimers("LProbe")
  h.probes[2].d:reject({ code = 0, error = "timeout" })
  T.truthy("asleep again before the driver got through: still asked after the 10 minutes", Timer["LProbe"])
  ShimFireTimers("LProbe")
  h.probes[3].d:resolve({ gen = 2 })
  T.eq("and connected at its next answer", h.gen2.connects, 2)
  h.gen2:say("Connecting")
  T.truthy("asked on, as that connect may be cut off too", Timer["LProbe"])
  ShimFireTimers("LProbe")
  h.probes[4].d:resolve({ gen = 2 })
  T.eq("but left to finish meanwhile", h.gen2.connects, 2)
  h.gen2:say("Password Required")
  ShimFireTimers("LProbe")
  h.probes[5].d:resolve({ gen = 2 })
  T.eq("one that wants a password isn't connected to", h.gen2.connects, 2)
  T.falsy("nor asked on", Timer["LProbe"])

  h.link:configure("192.0.2.16", "pw", nil, 2)
  h.gen2.connected = true
  h.gen2:say("Connected")
  h.gen2.connected = false
  h.gen2:say("Sleeping")
  T.falsy("nor is one the driver got through to", Timer["LProbe"])
  local before = #h.probes
  h.link:configure("192.0.2.16", "pw", nil, 2)
  T.eq("nor at the same address again", #h.probes, before)
  h.link:forget()
  h.link:configure("192.0.2.16", "pw", nil, 2)
  T.eq("until the address is for a Shelly that may be another", #h.probes, before + 1)
  ShimSetClock(nil)
end

T.section("a refused Gen1 connection found fast moves once, then only connects")
do
  local h = harness()
  h.link:configure("192.0.2.70", "", nil, 1)
  h.gen1:say("Offline, retrying in 5 seconds")
  h.gen1.onRefused()
  local p = h.probes[#h.probes]
  p.d:resolve({ type = "SHDW-2" })
  local configured = #h.gen1.configured
  h.gen1:say("Connecting")
  ShimFireTimers("LProbe")
  h.probes[#h.probes].d:resolve({ type = "SHDW-2" })
  T.eq("a read under way isn't started over", #h.gen1.configured, configured)
  T.eq("nor connected again", h.gen1.connects, 0)
end

T.finish()
