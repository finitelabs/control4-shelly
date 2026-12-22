-- Tests for drivers/shelly/driver.lua with a battery flood or smoke sensor whose call that its alarm ended is lost: the
-- next alarm fires Detected again and closes and opens the connection, one alarm told twice doesn't.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_second_alarm.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

--- A Plus Smoke, which sleeps.
local function plusSmoke(ip, mac)
  local a = S.flood(ip, mac)
  a.info.id, a.info.gen, a.info.app = "shellyplussmoke-" .. mac:lower(), 2, "PlusSmoke"
  a.config["flood:0"], a.config["smoke:0"] = nil, { id = 0 }
  a.status["flood:0"], a.status["smoke:0"] = nil, { id = 0, alarm = false, mute = false }
  return a
end

--- A Gen1 Smoke, which calls only for a fire.
local function gen1Smoke(ip, mac)
  local a = S.gen1Flood(ip, mac)
  a.shelly.type, a.settings.device.hostname, a.status.flood, a.status.smoke =
    "SHSM-01", "shellysmoke-" .. mac, nil, false
  a.actions = {
    fire_detected_url = { { index = 0, enabled = false, urls = {} } },
    fire_gone_url = { { index = 0, enabled = false, urls = {} } },
  }
  return a
end

local MODELS = {
  { "a Gen4 Flood", S.flood, "flood", "flood.alarm", "flood.alarm_off" },
  { "a Plus Smoke", plusSmoke, "smoke", "smoke.alarm", "smoke.alarm_off" },
  { "a Gen1 Flood", S.gen1Flood, "flood", "flood_detected_url", "flood_gone_url" },
  { "a Gen1 Smoke", gen1Smoke, "smoke", "fire_detected_url", "fire_gone_url" },
}

for _, model in ipairs(MODELS) do
  local name, make, kind, start, stop = unpack(model)
  local key = kind .. ":0"
  T.section(name)
  local a = make("192.0.2.60", "02000000B061")
  local net = S.start({ a }, { ip = a.ip })
  net.wake(a, 5)
  net.run(60)
  T.eq("set up and asleep", Properties["Driver Status"], "Sleeping")

  local detected, cleared = net.event("sensor", key .. ":detected"), net.event("sensor", key .. ":cleared")
  local binding = require("lib.bindings"):getDynamicBinding("sensor", key).bindingId

  --- What the device says of its alarm when it is read.
  local function shows(alarm)
    if a.info then
      a.status[key].alarm = alarm
    else
      a.status[kind] = alarm
    end
  end
  --- The device calls as its alarm starts, stays awake a moment and sleeps again.
  --- @return integer fired, string told How often Detected fired, and what the connection was sent.
  local function alarm()
    local before, sent = net.count(detected), #net.proxied
    shows(true)
    a.awake = true
    T.eq("its call is answered", net.report(a, start), "200")
    net.wake(a, 5)
    local told = {}
    for i = sent + 1, #net.proxied do
      if net.proxied[i].id == binding then
        told[#told + 1] = net.proxied[i].command
      end
    end
    return net.count(detected) - before, table.concat(told, ",")
  end

  T.eq("its first alarm fires once and opens the connection", { alarm() }, { 1, "OPENED" })

  -- It dries, or the smoke clears, and the call that says so is lost.
  shows(false)
  net.run(600)
  T.eq("still shown", Variables[(kind == "flood" and "Flood" or "Smoke") .. " Detected"], "1")
  T.eq("the next alarm fires again and closes and opens the connection", { alarm() }, { 1, "CLOSED,OPENED" })
  T.eq("without firing Cleared", net.count(cleared), 0)

  local before = net.count(detected)
  for _ = 1, 15 do
    net.run(20)
    net.report(a, start)
  end
  T.eq("a call repeated while the alarm lasts is the same alarm", net.count(detected), before)
  net.run(60)
  T.eq("and the next alarm after them is a new one", { alarm() }, { 1, "CLOSED,OPENED" })

  for _, how in ipairs(S.STOPS) do
    net.run(3600)
    net.restart(how)
    net.run(60)
    T.eq("one after a driver " .. how .. " as well", { alarm() }, { 1, "CLOSED,OPENED" })
  end

  net.run(600)
  if a.actions and a.actions.report_url then
    before = net.count(detected)
    net.report(a, "report_url", "temp=20.00&flood=1")
    T.eq("a report that it is still wet is no new alarm", net.count(detected), before)
  end
  shows(false)
  net.report(a, stop)
  T.eq("its end fires Cleared once", net.count(cleared), 1)
  net.run(5)
  T.eq("and an alarm right after opens the connection once", { alarm() }, { 1, "OPENED" })
  net.stop()
end

T.section("a smoke alarm's test")
do
  local a = plusSmoke("192.0.2.70", "02000000B071")
  a.answers = {
    ["Webhook.ListSupported"] = function()
      return { types = { ["smoke.alarm"] = {}, ["smoke.alarm_off"] = {}, ["smoke.alarm_test"] = {} } }
    end,
  }
  local net = S.start({ a }, { ip = a.ip })
  net.wake(a, 5)
  net.run(60)
  local tested, detected = net.event("sensor", "smoke:0:test"), net.event("sensor", "smoke:0:detected")
  T.truthy("has its event before any test", tested)
  local sent = #net.proxied
  a.awake = true
  T.eq("its call is answered", net.report(a, "smoke.alarm_test"), "200")
  T.eq("fires it once", net.count(tested), 1)
  net.report(a, "smoke.alarm_test")
  T.eq("not again when told twice", net.count(tested), 1)
  T.eq("fires no Smoke Detected", net.count(detected), 0)
  local moved = 0
  for i = sent + 1, #net.proxied do
    if net.proxied[i].command == "OPENED" then
      moved = moved + 1
    end
  end
  T.eq("and leaves the connection as it was", moved, 0)
  net.wake(a, 5)
  net.run(60)
  net.report(a, "smoke.alarm_test")
  T.eq("a later test fires again", net.count(tested), 2)
  net.restart(S.STOPS[1])
  net.run(60)
  T.eq("the event stays after a restart", net.event("sensor", "smoke:0:test"), tested)
  net.stop()

  local plain = plusSmoke("192.0.2.71", "02000000B072")
  net = S.start({ plain }, { ip = plain.ip })
  net.wake(plain, 5)
  net.run(60)
  T.eq("one that doesn't tell of tests has none", net.event("sensor", "smoke:0:test"), nil)
  net.stop()
end

T.finish()
