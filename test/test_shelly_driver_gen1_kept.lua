-- Tests for drivers/shelly/driver.lua keeping a Gen1 Shelly heard: a powered one's action URLs set although a request
-- was lost or they were switched off, and a Shelly looked for once a device that isn't one answers at its address.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_gen1_kept.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local IP, MAC = "192.0.2.21", "02000000B001"

--- How often the driver read the Shelly's actions since last asked.
local function reads(device)
  local count = 0
  for _, target in ipairs(device.calls) do
    count = count + (target == "/settings/actions" and 1 or 0)
  end
  device.calls = {}
  return count
end

for _, case in ipairs({
  { "the request for them", "^/settings/actions$" },
  { "the first one set", "^/settings/actions%?" },
  { "the second one set", "^/settings/actions%?", 1 },
}) do
  T.section("action URLs set 2 minutes after connecting, with one request lost: " .. case[1])
  local a = S.shelly1(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.run(60)
  a.sleepsAt, a.sleepsAfter = case[2], case[3]
  net.run(62)
  a.awake = true
  net.run(60)
  T.eq("it stays connected", Properties["Driver Status"], "Connected")
  net.run(240)
  for _, name in ipairs({ "out_on_url", "out_off_url" }) do
    T.contains("the next try sets " .. name, tostring(a.actions[name][1].urls[1]), "http://192.0.2.1:40345/gen1?")
  end
  reads(a)
  net.run(4 * 3600)
  T.eq("and is the last", reads(a), 0)
  net.stop()
end

T.section("an action URL the Shelly never takes")
do
  local a = S.shelly1(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.run(125)
  local action = a.actions.out_on_url[1]
  action.urls[1] = action.urls[1]:gsub(":40345/", ":40344/")
  a.refuses = "name=out_on_url"
  net.restart("update")
  net.run(60)
  reads(a)
  local tries = {}
  for hour = 1, 4 do
    net.run(3600)
    tries[hour] = reads(a)
  end
  T.eq("is tried less and less often, down to once an hour", tries, { 4, 1, 1, 1 })
  net.stop()
end

T.section("a powered Gen1 Shelly as the driver goes back to its own port after an update")
do
  local a = S.shelly1(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.run(125)
  net.held[40345] = true
  net.restart("update")
  net.run(20)
  net.held = {}
  net.run(30)
  T.contains("its action moves within 30 s", tostring(a.actions.out_on_url[1].urls[1]), "http://192.0.2.1:40345/gen1?")
  T.eq("and the port used meanwhile closes", net.ports(), { 40345 })
  net.stop()
end

T.section("a powered Gen1 Shelly that refuses its action URL as the driver goes back to its own port")
do
  local a = S.shelly1(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.run(125)
  net.held[40345] = true
  a.refuses = "name=out_on_url.*40345"
  net.restart("update")
  net.run(20)
  net.held = {}
  net.run(100)
  reads(a)
  net.run(3600)
  T.truthy("is asked less and less often", reads(a) <= 10)
  net.run(3600)
  T.truthy("down to once an hour", reads(a) <= 2)
  T.eq("with the port its action calls still open", net.ports(), { 40345, 40346 })
  a.refuses = nil
  net.run(3700)
  T.contains("until it takes it", tostring(a.actions.out_on_url[1].urls[1]), "http://192.0.2.1:40345/gen1?")
  T.eq("and that port closes", net.ports(), { 40345 })
  net.stop()
end

T.section("another powered Gen1 Shelly picked while the last one's refusals have the driver waiting an hour")
do
  local a, b = S.shelly1(IP, MAC), S.shelly1("192.0.2.22", "02000000B002")
  local net = S.start({ a, b }, { ip = IP })
  net.run(125)
  net.held[40345] = true
  a.refuses = "name=out_on_url.*40345"
  net.restart("update")
  net.run(20)
  net.held = {}
  net.run(7300)
  T.eq("the port the last one's action calls is still open", net.ports(), { 40345, 40346 })
  net.pick("IP Address", b.ip)
  net.run(60)
  T.eq("the other port closes within a minute", net.ports(), { 40345 })
  net.run(90)
  T.contains(
    "and the new one's action calls the driver's own port",
    tostring(b.actions.out_on_url[1].urls[1]),
    "http://192.0.2.1:40345/gen1?"
  )
  net.stop()
end

T.section("a powered Gen1 Shelly whose refusals have the driver waiting an hour, back after it dropped")
do
  local a = S.shelly1(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.run(125)
  net.held[40345] = true
  a.refuses = "name=out_on_url.*40345"
  net.restart("update")
  net.run(20)
  net.held = {}
  net.run(7300)
  -- It drops just after a refused try, so the next one would be an hour away.
  reads(a)
  local waited = 0
  repeat
    net.run(10)
    waited = waited + 10
  until reads(a) > 0 or waited > 3700
  a.sleepsAt = "^/status"
  net.run(180)
  T.eq("it drops with the port its action calls still open", net.ports(), { 40345, 40346 })
  a.refuses, a.awake = nil, true
  net.run(60)
  T.eq("once back, the other port closes within a minute", net.ports(), { 40345 })
  T.contains(
    "as its action calls the driver's own port",
    tostring(a.actions.out_on_url[1].urls[1]),
    "http://192.0.2.1:40345/gen1?"
  )
  net.stop()
end

T.section("a powered Shelly's actions switched off")
do
  local a = S.shelly1(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.run(125)
  local on, off = a.actions.out_on_url[1], a.actions.out_off_url[1]
  T.eq("the driver's URL is in both", { on.enabled, #on.urls, off.enabled, #off.urls }, { true, 1, true, 1 })
  on.enabled, off.enabled = false, false
  off.urls = { (off.urls[1]:gsub(":40345/", ":40344/")), "http://192.0.2.200:8123/light" }
  local kept = TableDeepCopy(off.urls)
  net.restart("update")
  net.run(125)
  T.eq("one with only the driver's URL in it is switched on again", on.enabled, true)
  T.eq("with its one URL", #on.urls, 1)
  T.eq("one with another system's too isn't touched", off, { index = 0, enabled = false, urls = kept })
  net.stop()
end

--- A web server that answers any path the same.
--- @param body? table The JSON it answers with; a page when not given.
--- @return FakeShelly
local function webServer(ip, body)
  return S.gen1({ ip = ip, awake = true, shelly = body or {}, settings = { coiot = {} }, status = body or {} })
end

for _, case in ipairs({
  { "a web server" },
  { "a web server", "restart" },
  { "a web server that answers with JSON", nil, { error = "not found" } },
  { "a web server that answers with JSON", "restart", { error = "not found" } },
}) do
  local what, how, body = case[1], case[2], case[3]
  T.section("the Shelly moved, and " .. what .. " took its address" .. (how and ", before a Director restart" or ""))
  local a, other = S.shelly1(IP, MAC), webServer(IP, body)
  local net = S.start({ a }, { ip = IP })
  net.run(5)
  local function move()
    a.ip = "192.0.2.60"
    a.status.wifi_sta.ip = a.ip
    net.devices[2], net.found = other, { S.found(a) }
  end
  if how then
    net.restart(how, move)
  else
    move()
  end
  net.run(180)
  T.eq("the driver finds it", Properties["IP Address"], a.ip)
  T.eq("and connects", Properties["Driver Status"], "Connected")
  net.stop()
end

T.section("a web server at the address, and the Shelly not found")
do
  local a, other = S.shelly1(IP, MAC), webServer(IP)
  local net = S.start({ a }, { ip = IP })
  net.run(5)
  a.awake, net.devices[2] = false, other
  net.run(3600)
  T.contains("shows the Shelly offline", Properties["Driver Status"], "Offline, retrying in ")
  other.calls = {}
  net.run(3600)
  T.truthy("and asks at the address now and then", #other.calls <= 12)
  other.awake, a.awake = false, true
  net.run(301)
  T.eq("so it connects once the Shelly is back there", Properties["Driver Status"], "Connected")
  net.stop()
end

T.section("a web server at a sleeping Shelly's address over a Director restart, then gone")
do
  local a, other = S.gen1Flood(IP, MAC), webServer(IP)
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.run(60)
  net.restart("restart", function()
    net.devices[2] = other
  end)
  net.run(700)
  T.contains("the Shelly shows offline", Properties["Driver Status"], "Offline, retrying in ")
  other.awake, a.awake = false, true
  T.eq("its next report is answered", net.report(a, "report_url", "temp=20.00&flood=0"), "200")
  net.run(3)
  T.eq("and has the driver connect", Properties["Driver Status"], "Connected")
  net.sleep(a)
  for _, minutes in ipairs({ 1, 10, 24 * 60 }) do
    net.run(minutes * 60)
    T.eq("it sleeps " .. minutes .. " min later", Properties["Driver Status"], "Sleeping")
  end
  net.stop()
end

T.finish()
