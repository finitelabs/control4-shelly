-- Tests for drivers/shelly/driver.lua setting a battery Shelly up to report while it sleeps: whenever it is found to
-- sleep, and again until it is done.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_battery_setup.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local IP, MAC = "192.0.2.40", "02000000B011"
--- The port the driver with the fixtures' device id starts at.
local OWN = 40345
local LOST_CONNECTION = 2

--- A Plus H&T on USB power, which sleeps once it runs on its batteries.
--- @return FakeShelly
local function plusHt()
  local device = S.ht(IP, MAC, 20)
  device.info.app, device.info.gen, device.awake = "PlusHT", 2, true
  device.status["devicepower:0"].external.present = true
  return device
end

--- Plug a Shelly in or out, which it tells on its open connection.
local function power(net, device, present)
  device.status["devicepower:0"].external.present = present
  net.notify(device, "NotifyStatus", { ["devicepower:0"] = { id = 0, external = { present = present } } })
  net.run(2)
end

T.section("a Shelly on USB power, unplugged while connected")
do
  local a = plusHt()
  local net = S.start({ a }, { ip = IP })
  net.run(10)
  T.eq("connected", Properties["Driver Status"], "Connected")
  T.eq("with no webhook, as it doesn't sleep", #a.hooks, 0)
  T.eq("so the driver doesn't listen", net.ports(), {})
  T.contains("and it can be restarted", tostring(net.lists["Device Specific Actions"]), "Restart Device")
  power(net, a, false)
  T.eq("it gets its webhook while it is still awake", #a.hooks, 1)
  T.eq("which the driver listens for", net.ports(), { OWN })
  T.eq("its port shows", net.hidden["Webhook Port"], false)
  T.excludes("and Restart Device goes", tostring(net.lists["Device Specific Actions"]), "Restart Device")
  net.sleep(a)
  net.run(60)
  T.eq("it sleeps", Properties["Driver Status"], "Sleeping")
  T.eq("which isn't a lost connection", net.count(LOST_CONNECTION), 0)
  a.awake = true
  T.eq("its report is answered", net.report(a, "temperature.change", { tC = 18, tF = 64.4 }), "200")
  net.run(2)
  T.eq("and has the driver connect", Properties["Driver Status"], "Connected")

  T.section("plugged in again, then unplugged again")
  power(net, a, true)
  T.eq("the driver stops listening", net.ports(), {})
  net.run(3600)
  power(net, a, false)
  T.eq("and listens again for the webhook the Shelly kept", net.ports(), { OWN })
  T.eq("its one webhook", #a.hooks, 1)
  net.sleep(a)
  T.eq("asleep", Properties["Driver Status"], "Sleeping")
  T.eq("its report is answered", net.report(a, "temperature.change", { tC = 17, tF = 62.6 }), "200")
  T.eq("and read", Variables["Temperature C"], "17")
  net.stop()
end

T.section("a Shelly on USB power, unplugged, which only Refresh Device finds")
do
  local a = plusHt()
  local net = S.start({ a }, { ip = IP })
  net.run(10)
  a.status["devicepower:0"].external.present = false
  ExecuteCommand("Refresh_Device", {})
  net.run(2)
  T.eq("it gets its webhook", #a.hooks, 1)
  net.sleep(a)
  T.eq("asleep", Properties["Driver Status"], "Sleeping")
  T.eq("its report is answered", net.report(a, "temperature.change", { tC = 18, tF = 64.4 }), "200")
  net.stop()
end

--- How many of a Shelly's webhooks or actions call the driver.
local function calls(device)
  local count = #(device.hooks or {})
  for _, entries in pairs(device.actions or {}) do
    count = count + #entries[1].urls
  end
  return count
end

--- Whether the driver asks a sleeping Shelly again and again, to find it awake.
local function asks(net)
  local before = net.sent
  net.run(60)
  return net.sent - before > 5
end

--- An H&T Gen3 that takes only encrypted connections.
local function encryptedHt(...)
  local device = S.ht(...)
  device.encrypted = true
  return device
end

for _, case in ipairs({
  { "an H&T Gen3", S.ht, 1, "^Webhook%.List$" },
  { "an H&T Gen3 that takes only encrypted connections", encryptedHt, 1, "^Webhook%.List$" },
  { "a Flood Gen4, with one of its two webhooks set", S.flood, 2, "^Webhook%.Create$", 1 },
  { "a Gen1 Flood", S.gen1Flood, 3, "^/settings/actions$" },
  { "a Gen1 Flood, with one of its three actions set", S.gen1Flood, 3, "^/settings/actions%?", 1 },
}) do
  T.section("a first wake that ends before the Shelly is set to call the driver: " .. case[1])
  local a = case[2](IP, MAC, 20)
  local net = S.start({ a }, { ip = IP })
  a.sleepsAt, a.sleepsAfter = case[4], case[5]
  net.wake(a, 5)
  net.run(60)
  T.eq("read once, it sleeps", Properties["Driver Status"], "Sleeping")
  T.eq("and is asked until it wakes", asks(net), true)
  net.wake(a, 4)
  T.eq("its next wake is caught, and it is set to call the driver", calls(a), case[3])
  net.run(60)
  T.eq("asleep again", Properties["Driver Status"], "Sleeping")
  T.eq("and no longer asked", asks(net), false)
  for _, how in ipairs(S.STOPS) do
    net.restart(how)
    net.run(20)
    T.eq("nor after a driver " .. how, asks(net), false)
  end

  T.section("a later wake that ends before a new port is set")
  net.pick("Webhook Port", "41500")
  a.awake, a.sleepsAt = true, a.info and "^Webhook%.List$" or "^/settings/actions$"
  net.report(a, a.info and a.hooks[1].event or "report_url", a.info and {} or "temp=20.00")
  net.run(60)
  T.eq("asleep", Properties["Driver Status"], "Sleeping")
  T.eq("it isn't asked either, as it still calls the driver", asks(net), false)
  net.stop()
end

T.section("another Gen1 Shelly picked as the last one, already set up, is asked its actions")
do
  local a, b = S.gen1Flood(IP, MAC), S.gen1Flood("192.0.2.41", "02000000B012")
  local net = S.start({ a, b }, { ip = IP })
  net.wake(a, 5)
  net.run(60)
  T.eq("the last one calls the driver", calls(a), 3)
  a.onAsked = function(target)
    if target == "/settings/actions" then
      a.onAsked = nil
      net.pickDevice(b)
    end
  end
  a.awake = true
  net.report(a, "report_url", "temp=20.00")
  net.run(3)
  net.sleep(a)
  T.eq("the new one was picked by then", Properties["IP Address"], b.ip)
  net.run(30)
  b.sleepsAt = "^/settings/actions$"
  net.wake(b, 3)
  net.run(60)
  T.eq("its first wake is cut short", calls(b), 0)
  T.eq("so it is asked until it wakes again", asks(net), true)
  net.wake(b, 4)
  T.eq("and is then set to call the driver", calls(b), 3)
  net.stop()
end

for _, how in ipairs(S.STOPS) do
  T.section("a first wake cut short, then a driver " .. how)
  local a = S.ht(IP, MAC, 20)
  local net = S.start({ a }, { ip = IP })
  a.sleepsAt = "^Webhook%.List$"
  net.wake(a, 5)
  net.restart(how)
  net.run(60)
  net.wake(a, 4)
  T.eq("the next wake is caught", calls(a), 1)
  net.stop()
end

T.section("a first wake cut short, then Refresh Device long after")
do
  local a = S.ht(IP, MAC, 20)
  local net = S.start({ a }, { ip = IP })
  a.sleepsAt = "^Webhook%.List$"
  net.wake(a, 5)
  net.run(6 * 3600)
  ExecuteCommand("Refresh_Device", {})
  net.run(60)
  net.wake(a, 4)
  T.eq("the next wake is caught", calls(a), 1)
  net.stop()
end

--- Take a Shelly's webhooks or action URLs from it, as a factory reset does.
local function clear(device)
  device.hooks = device.hooks and {}
  for _, entries in pairs(device.actions or {}) do
    entries[1].enabled, entries[1].urls = false, {}
  end
end

for _, case in ipairs({
  { "an H&T Gen3", S.ht, 1 },
  { "a Flood Gen4", S.flood, 2 },
  { "a Gen1 Flood", S.gen1Flood, 3 },
}) do
  T.section("a Shelly that lost what calls the driver, then Refresh Device well before it wakes: " .. case[1])
  local a = case[2](IP, MAC, 20)
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.run(60)
  T.eq("set up, and asleep", { calls(a), Properties["Driver Status"] }, { case[3], "Sleeping" })
  for _, wait in ipairs({ 30, 300, 590 }) do
    clear(a)
    ExecuteCommand("Refresh_Device", {})
    net.run(wait)
    net.wake(a, 3)
    T.eq("a wake " .. wait .. " s later sets it up again", calls(a), case[3])
    net.run(60)
    T.eq("and then it is asked no more", asks(net), false)
  end

  ExecuteCommand("Refresh_Device", {})
  net.wake(a, 3)
  clear(a)
  ExecuteCommand("Refresh_Device", {})
  net.run(120)
  net.wake(a, 3)
  T.eq("run just after it fell asleep too", calls(a), case[3])
  net.run(60)

  ExecuteCommand("Refresh_Device", {})
  net.run(500)
  T.eq("one that doesn't wake is still asked", asks(net), true)
  net.run(60)
  T.eq("until 10 minutes have passed", asks(net), false)
  local sent = net.sent
  net.run(3600)
  T.eq("and then not once in an hour", net.sent - sent, 0)

  for _, property in ipairs({ "Password", "Username" }) do
    clear(a)
    ExecuteCommand("Refresh_Device", {})
    net.run(60)
    net.pick(property, "new")
    net.run(60)
    net.wake(a, 3)
    T.eq("a " .. property .. " given after it doesn't keep the next wake from setting it up", calls(a), case[3])
    net.run(60)
  end

  ExecuteCommand("Refresh_Device", {})
  net.run(300)
  net.pick("Password", "newer")
  net.run(600)
  sent = net.sent
  net.run(3600)
  T.eq("one that slept through it all isn't asked in the next hour", net.sent - sent, 0)
  net.restart("restart")
  net.run(600)
  sent = net.sent
  net.run(3600)
  T.eq("nor after a Director restart", net.sent - sent, 0)
  net.stop()
end

for _, case in ipairs({
  { "a Flood Gen4, asked its webhooks", S.flood, 2, "^Webhook%.List$" },
  { "a Flood Gen4, with one of its two webhooks set", S.flood, 2, "^Webhook%.Create$", 1 },
  { "a Gen1 Flood, asked its actions", S.gen1Flood, 3, "^/settings/actions$" },
  { "a Gen1 Flood, with one of its three actions set", S.gen1Flood, 3, "^/settings/actions%?", 1 },
}) do
  T.section("after Refresh Device, a wake that ends before the Shelly is set up again: " .. case[1])
  local a = case[2](IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.run(60)
  for _, wait in ipairs({ 60, 450 }) do
    clear(a)
    ExecuteCommand("Refresh_Device", {})
    net.run(30)
    a.sleepsAt, a.sleepsAfter = case[4], case[5]
    net.wake(a, 3)
    T.truthy("cut short", calls(a) < case[3])
    net.run(wait)
    net.wake(a, 3)
    T.eq("a wake " .. wait .. " s later is caught", calls(a), case[3])
    net.run(60)
    T.eq("and then it is asked no more", asks(net), false)
  end

  clear(a)
  ExecuteCommand("Refresh_Device", {})
  net.run(30)
  a.sleepsAt, a.sleepsAfter = case[4], case[5]
  net.wake(a, 3)
  net.run(460)
  T.eq("one that doesn't wake again is still asked", asks(net), true)
  net.run(60)
  T.eq("until 10 minutes after Refresh Device", asks(net), false)
  net.stop()
end

for _, case in ipairs({ { "an H&T Gen3", S.ht }, { "a Gen1 Flood", S.gen1Flood } }) do
  T.section("the controller at a new address, then Refresh Device well before the Shelly wakes: " .. case[1])
  local a = case[2](IP, MAC, 20)
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.run(60)
  net.restart("restart", function()
    function C4:GetControllerNetworkAddress()
      return "192.0.2.9"
    end
  end)
  net.run(60)
  ExecuteCommand("Refresh_Device", {})
  net.run(300)
  net.wake(a, 3)
  local url = a.hooks and a.hooks[1].urls[1] or a.actions.flood_detected_url[1].urls[1]
  T.contains("it calls the new one", url, "http://192.0.2.9:")
  net.stop()
end

--- Another system's URL.
local SIREN = "http://192.0.2.200:8123/flood"

--- A sleeping Gen1 Flood's alarm, which it tells every URL of its action.
--- @return string|nil code The driver's answer.
local function alarm(net, device)
  device.awake, device.status.flood = true, true
  local code = net.report(device, "flood_detected_url", "temp=20.00&flood=1")
  net.run(3)
  net.sleep(device)
  return code
end

T.section("a Gen1 Flood whose actions another system has its URL in")
do
  local a = S.gen1Flood(IP, MAC)
  for _, entries in pairs(a.actions) do
    entries[1].enabled, entries[1].urls = true, { SIREN }
  end
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.run(60)
  T.eq("set up, and asleep", Properties["Driver Status"], "Sleeping")
  for name, entries in pairs(a.actions) do
    T.contains(name .. " calls the driver first", entries[1].urls[1], ":" .. OWN .. "/gen1?")
    T.eq("then the other", { unpack(entries[1].urls, 2) }, { SIREN })
  end
  T.eq("its alarm is answered", alarm(net, a), "200")
  T.eq("and told", net.told("sensor", "flood:0"), "OPENED")
  T.eq("its actions stay as they are", #a.actions.flood_detected_url[1].urls, 2)
  net.stop()
end

for _, case in ipairs({
  {
    "full",
    true,
    { SIREN .. 1, SIREN .. 2, SIREN .. 3, SIREN .. 4, SIREN .. 5 },
    "it holds as many URLs as it takes",
  },
  { "switched off", false, { SIREN }, "it is switched off" },
  { "one it won't change", true, { SIREN }, "Could not set the Shelly's flood_detected_url", "refuses" },
  { "one it leaves as it is", true, { SIREN }, "The Shelly didn't keep the driver's URL", "ignores" },
}) do
  local name, enabled, urls, why, how = unpack(case)
  T.section("a Gen1 Flood with an action the driver can't put its URL in: " .. name)
  local a = S.gen1Flood(IP, MAC)
  local action = a.actions.flood_detected_url[1]
  action.enabled, action.urls = enabled, TableDeepCopy(urls)
  a[how or "refuses"] = how and "name=flood_detected_url"
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  T.eq("says so", Properties["Driver Status"], "Connected: an action on the Shelly can't take the driver's URL")
  net.run(60)
  T.eq("asleep too", Properties["Driver Status"], "Sleeping: an action on the Shelly can't take the driver's URL")
  T.eq("the action is as it was", { action.enabled, action.urls }, { enabled, urls })
  T.contains("the log names it", table.concat(net.printed, "\n"), "flood_detected_url")
  T.contains("and says why", table.concat(net.printed, "\n"), why)
  T.eq("the others call the driver", calls(a), #urls + 2)
  T.eq("so it isn't asked again and again", asks(net), false)
  net.restart("restart")
  net.run(30)
  T.contains("still so after a restart", Properties["Driver Status"], "an action on the Shelly")

  if how then
    a.awake, a.sleepsAt = true, "name=flood_detected_url"
    net.report(a, "report_url", "temp=20.00")
    net.run(60)
    T.contains("and after a wake that ends as it is set", Properties["Driver Status"], "Sleeping: an action on")
  end

  action.enabled, action.urls, a.refuses, a.ignores = true, { SIREN }, nil, nil
  ExecuteCommand("Refresh_Device", {})
  net.run(60)
  net.wake(a, 3)
  T.eq("put right, then Refresh Device and a wake: the note goes", Properties["Driver Status"], "Connected")
  net.run(60)
  T.eq("and its alarm is answered", alarm(net, a), "200")
  net.stop()
end

T.section("a Gen1 Flood's action switched off")
do
  local a = S.gen1Flood(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.run(60)
  local detected, gone = a.actions.flood_detected_url[1], a.actions.flood_gone_url[1]
  detected.enabled, gone.enabled = false, false
  gone.urls[2] = SIREN
  local kept = TableDeepCopy(gone.urls)
  a.awake = true
  net.report(a, "report_url", "temp=20.00")
  net.run(3)
  net.sleep(a)
  T.eq("with only the driver's URL in it, it is switched on again", detected.enabled, true)
  T.eq("with its one URL", #detected.urls, 1)
  T.eq("with another system's too, it stays off", gone, { index = 0, enabled = false, urls = kept })
  net.run(60)
  T.eq("which shows", Properties["Driver Status"], "Sleeping: an action on the Shelly can't take the driver's URL")

  net.pick("Webhook Port", "41500")
  a.awake = true
  net.report(a, "report_url", "temp=20.00")
  net.run(3)
  net.sleep(a)
  T.contains("a new port goes in the first", detected.urls[1], ":41500/")
  T.eq("and the other isn't touched", gone, { index = 0, enabled = false, urls = kept })
  net.stop()
end

T.section("a Shelly with no room for the driver's webhooks, given room while it is still awake")
do
  local a = S.flood(IP, MAC)
  for id = 101, 110 do
    a.hooks[#a.hooks + 1] =
      { id = id, name = "installer " .. id, event = "flood.alarm", cid = 0, enable = true, urls = { "http://x" } }
  end
  local net = S.start({ a }, { ip = IP })
  a.awake = true
  net.run(10)
  T.eq("says so", Properties["Driver Status"], "Connected: no room on the Shelly for a webhook")
  a.hooks[10], a.hooks[9] = nil, nil
  ExecuteCommand("Refresh_Device", {})
  net.run(2)
  T.eq("Refresh Device sets them", #a.hooks, 10)
  T.eq("and it says so no longer", Properties["Driver Status"], "Connected")
  local listed = 0
  ExecuteCommand("Refresh_Device", {})
  net.run(2)
  for _, method in ipairs(a.calls) do
    listed = listed + (method == "Webhook.List" and 1 or 0)
  end
  T.eq("a refresh with nothing missing leaves them alone", listed, 2)
  net.stop()
end

T.finish()
