-- Tests for src/shelly/wake.lua and src/shelly/listener.lua: telling a battery
-- Shelly apart, the webhooks it should have, a plan that touches only the
-- driver's own within the device's limits, reading a webhook's query, and the
-- listener answering only the device.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_wake.lua

local T = require("testlib")
require("c4_shim")
JSON = require("JSON")

local Wake = require("shelly.wake")
local Listener = require("shelly.listener")

local OWNER = 321
local BASE = "http://192.0.2.1:40321"
local KEY = "0123456789abcdef0123456789abcdef"
local MAC = "02000000a006"

local HT_STATUS = {
  ["temperature:0"] = { id = 0, tC = 21.0 },
  ["humidity:0"] = { id = 0, rh = 45 },
  ["devicepower:0"] = { id = 0, battery = { percent = 90 }, external = { present = false } },
  sys = {},
  wifi = { rssi = -60 },
}

T.section("telling a battery device apart")
do
  T.truthy("H&T Gen3 by its app", Wake.isBattery({ app = "HTG3" }, {}, {}))
  T.truthy("Flood Gen4 by its app", Wake.isBattery({ app = "FloodSensorG4" }, {}, {}))
  T.truthy("a wakeup period", Wake.isBattery({ app = "X" }, { sys = { sleep = { wakeup_period = 3600 } } }, {}))
  T.truthy("a wakeup period on sys", Wake.isBattery({ app = "X" }, { sys = { wakeup_period = 3600 } }, {}))
  T.truthy("a battery devicepower", Wake.isBattery({ app = "X" }, {}, HT_STATUS))
  T.falsy(
    "a devicepower on external power",
    Wake.isBattery({ app = "X" }, {}, { ["devicepower:0"] = { external = { present = true } } })
  )
  T.falsy("a relay", Wake.isBattery({ app = "Plus1PM" }, { sys = {} }, { ["switch:0"] = {} }))
  T.falsy("nothing known yet", Wake.isBattery(nil, nil, nil))
end

T.section("the webhooks a device should have")
local wanted = Wake.wanted(HT_STATUS, OWNER, BASE, KEY, MAC)
do
  T.eq("one per reading component", #wanted, 2)
  T.eq("humidity first, by key", wanted[1].event, "humidity.change")
  T.eq("named with the driver's prefix", wanted[1].name, "c4-321-humidity0-change")
  T.eq("for its component", wanted[1].cid, 0)
  local tail = "&m=" .. MAC .. "&k=" .. KEY
  T.eq("humidity url", wanted[1].url, BASE .. "/shelly?c=humidity:0&e=change&rh=${ev.rh}" .. tail)
  T.eq("temperature url", wanted[2].url, BASE .. "/shelly?c=temperature:0&e=change&tC=${ev.tC}&tF=${ev.tF}" .. tail)
  local flood = Wake.wanted({ ["flood:0"] = {}, ["devicepower:0"] = {} }, OWNER, BASE, KEY, nil, {})
  T.eq("flood alarm and alarm off", #flood, 2)
  T.eq("alarm", flood[1].event, "flood.alarm")
  T.eq("alarm off", flood[2].event, "flood.alarm_off")
  local corded = { ["flood.alarm"] = {}, ["flood.alarm_off"] = {}, ["flood.cable_unplugged"] = {} }
  flood = Wake.wanted({ ["flood:0"] = {} }, OWNER, BASE, KEY, nil, corded)
  T.eq("its cable too, on a Shelly that lists that event", #flood, 3)
  T.eq("last", flood[3].event, "flood.cable_unplugged")
  T.eq("for its own report", flood[3].url, BASE .. "/shelly?c=flood:0&e=cable_unplugged&k=" .. KEY)
  T.truthy("so a Shelly with a flood sensor is asked for its list", Wake.needsSupported({ ["flood:0"] = {} }))
  T.falsy("and no other is", Wake.needsSupported(HT_STATUS))
  local smoke = Wake.wanted({ ["smoke:0"] = {}, ["devicepower:0"] = {} }, OWNER, BASE, KEY)
  T.eq("smoke alarm, alarm off and test", #smoke, 3)
  T.eq("smoke alarm", smoke[1].event, "smoke.alarm")
  T.eq("smoke alarm off", smoke[2].event, "smoke.alarm_off")
  T.eq("smoke test", smoke[3].event, "smoke.alarm_test")
  T.truthy("which isn't added while it isn't known to be told", smoke[3].onlyKept)
  local untold = { ["smoke.alarm"] = {}, ["smoke.alarm_off"] = {} }
  T.eq("nor on one that doesn't tell it", #Wake.wanted({ ["smoke:0"] = {} }, OWNER, BASE, KEY, nil, untold), 2)
  local tested = Wake.parse({ c = "smoke:0", e = "alarm_test" })
  T.eq("a test changes no state", tested and tested.patch, nil)
  T.eq("and is an event", tested and tested.event.event, "alarm_test")
  for _, hook in ipairs(Wake.wanted(HT_STATUS, OWNER, BASE, KEY, MAC)) do
    T.truthy("within the URL limit: " .. hook.name, #hook.url <= 300)
  end
end

T.section("a plan for an empty device")
do
  local plan = Wake.plan({}, wanted, OWNER, KEY)
  T.eq("creates both", #plan.create, 2)
  T.eq("updates none", #plan.update, 0)
  T.eq("deletes none", #plan.delete, 0)
end

local function asHooks(list, firstId)
  local hooks = {}
  for i, want in ipairs(list) do
    hooks[#hooks + 1] =
      { id = firstId + i - 1, name = want.name, cid = want.cid, event = want.event, enable = true, urls = { want.url } }
  end
  return hooks
end

T.section("a plan when the device's list of events isn't known")
do
  local unknown = Wake.wanted({ ["flood:0"] = {} }, OWNER, BASE, KEY)
  local plan = Wake.plan({}, unknown, OWNER, KEY)
  T.eq("adds only the events every one has", #plan.create, 2)
  T.eq("and tells no webhook as left out", #plan.skipped, 0)
  plan = Wake.plan(asHooks(unknown, 1), unknown, OWNER, KEY)
  T.eq("keeps the cable's where it is set", #plan.delete, 0)
  plan = Wake.plan(asHooks(Wake.wanted({ ["flood:0"] = {} }, OWNER, "http://192.0.2.1:1", KEY), 1), unknown, OWNER, KEY)
  T.eq("and moves it with the others", #plan.update, 3)
  plan = Wake.plan(asHooks(unknown, 1), Wake.wanted({ ["flood:0"] = {} }, OWNER, BASE, KEY, nil, {}), OWNER, KEY)
  T.eq("a list without its event removes it", table.concat(plan.delete, ","), "3")
end

T.section("a plan is idempotent")
do
  local plan = Wake.plan(asHooks(wanted, 1), wanted, OWNER, KEY)
  T.eq("creates none", #plan.create, 0)
  T.eq("updates none", #plan.update, 0)
  T.eq("deletes none", #plan.delete, 0)
end

T.section("a plan leaves foreign webhooks alone")
do
  local hooks = {
    { id = 1, name = "porch light", event = "temperature.change", cid = 0, enable = true, urls = { "http://x/y" } },
    { id = 2, name = "c4-999-temperature0-change", event = "temperature.change", cid = 0, urls = { BASE } },
    { id = 3, name = nil, event = "humidity.change", cid = 0, urls = { "http://x/z" } },
  }
  local plan = Wake.plan(hooks, wanted, OWNER, KEY)
  T.eq("creates the driver's", #plan.create, 2)
  T.eq("deletes nothing it didn't make", #plan.delete, 0)
  T.eq("updates nothing it didn't make", #plan.update, 0)
end

T.section("a plan fixes and removes its own")
do
  local hooks = asHooks(wanted, 5)
  hooks[1].urls = { "http://192.0.2.9:40321/shelly?c=humidity:0&e=change&rh=${ev.rh}&k=" .. KEY }
  local mine = BASE .. "/shelly?k=" .. KEY
  hooks[#hooks + 1] = { id = 9, name = "c4-321-illuminance0-change", event = "illuminance.change", urls = { mine } }
  hooks[#hooks + 1] = { id = 10, name = "c4-321-temperature0-change", event = "temperature.change", urls = { mine } }
  local plan = Wake.plan(hooks, wanted, OWNER, KEY)
  T.eq("updates the one with an old address", #plan.update, 1)
  T.eq("by its id", plan.update[1].id, 5)
  T.eq("deletes the one no longer wanted and a duplicate", table.concat(plan.delete, ","), "9,10")
  T.eq("creates none", #plan.create, 0)
end

T.section("a plan has the driver's own webhooks name their Shelly")
do
  local other = Wake.wanted(HT_STATUS, OWNER, BASE, KEY, "02000000a007")
  T.eq("one that names another is set again", #Wake.plan(asHooks(other, 1), wanted, OWNER, KEY).update, 2)
  local none = Wake.wanted(HT_STATUS, OWNER, BASE, KEY)
  T.eq("as is one that names none", #Wake.plan(asHooks(none, 1), wanted, OWNER, KEY).update, 2)
end

T.section("a plan leaves a webhook with the driver's name but not its key")
do
  local hooks = asHooks(wanted, 1)
  hooks[1].urls = { "http://192.0.2.7:40321/shelly?c=humidity:0&e=change&rh=${ev.rh}&k=other" }
  hooks[2].urls = { BASE .. "/shelly?c=temperature:0&e=change&tC=${ev.tC}&tF=${ev.tF}&k=" .. KEY .. "0" }
  local plan = Wake.plan(hooks, wanted, OWNER, KEY)
  T.eq("updates neither", #plan.update, 0)
  T.eq("deletes neither", #plan.delete, 0)
  T.eq("creates its own", #plan.create, 2)
  T.truthy("a key is read as a whole parameter", Wake.carries("http://x/shelly?c=a&k=" .. KEY, KEY))
  T.falsy("not as part of one", Wake.carries("http://x/shelly?kk=" .. KEY, KEY))
end

T.section("a URL a removed driver left")
do
  local own = wanted[1].url
  local function left(url)
    return Wake.leftover(url, own)
  end
  local other = ("f"):rep(32)
  T.truthy(
    "calls the same controller and path with another driver's key",
    left("http://192.0.2.1:40999/shelly?k=" .. other)
  )
  T.truthy("whatever else it carries", left("http://192.0.2.1:40999/shelly?c=a:0&k=" .. other .. "&u=C&a=x"))
  T.falsy("not one with the driver's own key", left("http://192.0.2.1:40999/shelly?k=" .. KEY))
  T.falsy("nor one to another controller", left("http://192.0.2.9:40999/shelly?k=" .. other))
  T.falsy("nor to another path", left("http://192.0.2.1:40999/gen1?k=" .. other))
  T.falsy("nor one whose key isn't a driver's", left("http://192.0.2.1:40999/shelly?k=" .. other .. "0"))
  T.falsy("nor one with none", left("http://192.0.2.1:40999/shelly?c=a:0"))
  T.falsy("nor anything else", left(nil))
end

T.section("a plan stays within the limit")
do
  local hooks = {}
  for i = 1, 9 do
    hooks[i] = { id = i, name = "theirs " .. i, event = "temperature.change", urls = { "http://x" } }
  end
  local plan = Wake.plan(hooks, wanted, OWNER, KEY)
  T.eq("creates what fits", #plan.create, 1)
  T.eq("skips the rest", #plan.skipped, 1)
  T.eq("the first wanted gets the room", plan.create[1].name, wanted[1].name)
  hooks[10] = { id = 10, name = "theirs 10", event = "temperature.change", urls = { "http://x" } }
  T.eq("a full device gets none", #Wake.plan(hooks, wanted, OWNER, KEY).create, 0)
  local mine = asHooks({ wanted[2] }, 20)
  table.remove(hooks)
  for _, hook in ipairs(mine) do
    hooks[#hooks + 1] = hook
  end
  local kept = Wake.plan(hooks, wanted, OWNER, KEY)
  T.eq("a kept webhook counts toward the limit", #kept.create, 0)
  T.eq("so the other is skipped", kept.skipped[1].name, wanted[1].name)
end

T.section("a plan skips a URL that is too long")
do
  local long = Wake.wanted(HT_STATUS, OWNER, "http://" .. string.rep("a", 300), KEY)
  local plan = Wake.plan({}, long, OWNER, KEY)
  T.eq("creates none", #plan.create, 0)
  T.eq("skips both", #plan.skipped, 2)
end

T.section("reading a webhook")
do
  local q = Wake.decodeQuery("c=temperature%3A0&e=change&tC=21.5&tF=70.7&x=a+b")
  T.eq("decodes escapes", q.c, "temperature:0")
  T.eq("decodes a plus", q.x, "a b")
  local report = Wake.parse(q)
  T.eq("the component", report.key, "temperature:0")
  T.eq("its reading", report.patch.tC, 21.5)
  T.eq("its other reading", report.patch.tF, 70.7)
  T.eq("the event", report.event.event, "change")
  T.eq("the event's component", report.event.component, "temperature:0")
  T.eq("the event's id", report.event.id, 0)

  local flood = Wake.parse(Wake.decodeQuery("c=flood:0&e=alarm"))
  T.eq("an alarm sets the state", flood.patch.alarm, true)
  T.eq("alarm off clears it", Wake.parse(Wake.decodeQuery("c=flood:0&e=alarm_off")).patch.alarm, false)
  T.eq(
    "an unplugged cable is the sensor's error",
    Wake.parse(Wake.decodeQuery("c=flood:0&e=cable_unplugged")).patch,
    { errors = { "cable_unplugged" } }
  )
  T.eq("a smoke alarm sets its state", Wake.parse(Wake.decodeQuery("c=smoke:0&e=alarm")).patch.alarm, true)
  T.eq("and alarm off clears it", Wake.parse(Wake.decodeQuery("c=smoke:0&e=alarm_off")).patch.alarm, false)

  local unfilled = Wake.parse(Wake.decodeQuery("c=humidity:0&e=change&rh=${ev.rh}"))
  T.eq("an unfilled token is dropped", unfilled.patch, nil)
  T.eq("but the event stands", unfilled.event.event, "change")
  T.eq("not a number is dropped", Wake.parse(Wake.decodeQuery("c=humidity:0&e=change&rh=nan")).patch, nil)
  T.eq("unknown component", Wake.parse(Wake.decodeQuery("c=switch:0&e=on")), nil)
  T.eq("unknown event", Wake.parse(Wake.decodeQuery("c=temperature:0&e=boom")), nil)
  T.eq("a bad key", Wake.parse(Wake.decodeQuery("c=temperature&e=change")), nil)
  T.eq("nothing", Wake.parse({}), nil)
end

T.section("the listener answers only a request with the key")
do
  local sent, closed, created, destroyed = {}, {}, {}, 0
  function C4:CreateServer(port)
    if port == 40999 then
      return false, "Address already in use"
    end
    created[#created + 1] = port
    return true
  end
  local destroyedPorts = {}
  function C4:DestroyServer(port)
    destroyed = destroyed + 1
    destroyedPorts[#destroyedPorts + 1] = port
  end
  function C4:ServerSend(handle, data)
    sent[handle] = (sent[handle] or "") .. data
  end
  function C4:ServerCloseClient(handle)
    closed[handle] = true
  end
  local requests = {}
  local listener = Listener:new({
    decodeQuery = Wake.decodeQuery,
    allowed = function(params)
      return params.k == "secret"
    end,
    onRequest = function(path, params, address)
      requests[#requests + 1] = { path = path, params = params, address = address }
      return path == "/shelly"
    end,
  })
  T.eq("a taken port fails", listener:start(40999), false)
  T.eq("and listens on none", listener.port, 0)
  T.eq("a free one opens", listener:start(40321), true)
  T.eq("listens on the port", created[1], 40321)
  listener:start(40322)
  T.eq("a second port opens beside the first", destroyed, 0)
  T.eq("and is the one the webhooks call", listener.port, 40322)
  T.truthy("the first stays open", listener.ports[40321])
  listener:close(40321)
  T.eq("closing one closes only it", table.concat(destroyedPorts, ","), "40321")
  T.eq("the other is kept", listener.port, 40322)

  listener:data(1, "GET /shelly?c=temperature:0&e=change&tC=20&k=wrong HTTP/1.1\r\nHost: x\r\n\r\n", "192.0.2.16")
  T.eq("refuses a request without the key", sent[1]:match("^HTTP/1.1 (%d+)"), "403")
  T.truthy("and closes", closed[1])
  T.eq("and passes nothing on", #requests, 0)

  listener:data(2, "GET /shelly?c=temperature:0&e=change&tC=20&k=secret HTTP/1.1\r\n", "192.0.2.99")
  T.eq("waits for the whole head", sent[2], nil)
  listener:data(2, "Host: x\r\n\r\n", "192.0.2.99")
  T.eq("answers one with the key from any address", sent[2]:match("^HTTP/1.1 (%d+)"), "200")
  T.eq("and passes the address on", requests[1].address, "192.0.2.99")
  T.eq("with its path", requests[1].path, "/shelly")
  T.eq("and query", requests[1].params.tC, "20")

  local body = '{"c":"humidity:0","e":"change","rh":50,"k":"secret"}'
  listener:data(3, "POST /shelly HTTP/1.1\r\nContent-Length: " .. #body .. "\r\n\r\n" .. body:sub(1, 10), "192.0.2.16")
  T.eq("waits for the whole body", sent[3], nil)
  listener:data(3, body:sub(11), "192.0.2.16")
  T.eq("a POST with JSON", requests[2].params.rh, "50")
  T.eq("its component", requests[2].params.c, "humidity:0")

  listener:data(4, "POST /shelly HTTP/1.1\r\nContent-Length: 24\r\n\r\nk=secret&c=flood:0&e=al", "192.0.2.16")
  listener:data(4, "a", "192.0.2.16")
  T.eq("a POST with a form", requests[3].params.e, "ala")

  listener:data(5, "GET /other?k=secret HTTP/1.1\r\n\r\n", "192.0.2.16")
  T.eq("another path is not found", sent[5]:match("^HTTP/1.1 (%d+)"), "404")
  listener:data(6, "PUT /shelly HTTP/1.1\r\n\r\n", "192.0.2.16")
  T.eq("another method is refused", sent[6]:match("^HTTP/1.1 (%d+)"), "405")
  listener:data(7, string.rep("x", 5000), "192.0.2.16")
  T.eq("too much is refused", sent[7]:match("^HTTP/1.1 (%d+)"), "413")

  listener:data(8, "GET /shelly", "192.0.2.16")
  listener:connection(8, "OFFLINE")
  T.eq("a client that leaves is forgotten", listener.buffers[8], nil)
  listener:stop()
  T.eq("stops", listener.port, 0)
  T.eq("closing every port", table.concat(destroyedPorts, ","), "40321,40322")
end

T.finish()
