-- Tests for src/shelly/link.lua: the generation known or asked, the probe retried while the
-- device doesn't answer, and calls and fields going to the connection in use.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_link.lua

local T = require("testlib")
require("c4_shim")
require("drivers-common-public.global.timer")

local deferred = require("deferred")
local Link = require("shelly.link")

local function fake(name)
  local c = { name = name, configured = {}, stopped = 0, connected = false, info = { app = name } }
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
  function c:isConnected()
    return self.connected
  end
  function c:call(method)
    return deferred.new():resolve(name .. ":" .. method)
  end
  return c
end

local function harness()
  local h = { gen2 = fake("gen2"), gen1 = fake("gen1"), probes = {}, gens = {} }
  h.link = Link:new({
    gen2 = h.gen2,
    gen1 = h.gen1,
    timerPrefix = "L",
    onStatus = function() end,
    onGen = function(gen)
      h.gens[#h.gens + 1] = gen
    end,
    probe = function(host)
      local d = deferred.new()
      h.probes[#h.probes + 1] = { host = host, d = d }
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
  h.link:configure("192.0.2.21", "pw", nil, 1, "owner")
  T.eq("no probe", #h.probes, 0)
  T.eq("Gen1 configured with the login", h.gen1.configured[1], { "192.0.2.21", "pw", "owner" })
  T.eq("fields come from it", h.link.info.app, "gen1")
  local result
  h.link:call("Switch.Set"):next(function(r)
    result = r
  end)
  T.eq("calls go to it", result, "gen1:Switch.Set")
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

T.section("a connect between failures starts the count again, and a failed check isn't retried")
do
  local h = harness()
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

T.finish()
