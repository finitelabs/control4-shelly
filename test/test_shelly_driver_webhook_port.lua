-- Tests for drivers/shelly/driver.lua keeping a sleeping Shelly heard while the port it calls changes: the port it was
-- last given stays open until the new one is on the Shelly, however often a wake is cut short.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_webhook_port.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local IP, MAC = "192.0.2.40", "02000000B011"
--- The port the driver with the fixtures' device id starts at, and the one the installer sets.
local OWN, SET = 40345, 41500
--- Driver Status while the driver can listen on none of the ports it would take.
local NO_PORT = string.format("No free port for the webhooks (tried %d-%d)", OWN, OWN + 4)

--- @param device FakeShelly
--- @return string
local function port(device, action)
  return tostring(device.actions[action][1].urls[1]):match(":(%d+)/")
end

--- A Gen1 Flood set up and asleep, its driver then given another port.
--- @return FakeShelly device
--- @return table net
local function moved()
  local a = S.gen1Flood(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.run(60)
  T.eq("set up, and asleep", Properties["Driver Status"], "Sleeping")
  T.eq("calling the driver's port", port(a, "report_url"), tostring(OWN))
  net.pick("Webhook Port", tostring(SET))
  T.eq("the driver listens on the new port and the one the Shelly calls", net.ports(), { OWN, SET })
  return a, net
end

--- The Shelly wakes on a report, and what the driver hears of it.
local function wakes(net, a, seconds)
  a.awake = true
  local code = net.report(a, "report_url", "temp=20.00")
  net.run(seconds or 3)
  net.sleep(a)
  return code
end

for _, case in ipairs({
  { "as its actions are read", "^/settings/actions$" },
  { "as the first is set", "^/settings/actions%?" },
  { "with one of three set", "name=flood_gone_url" },
}) do
  for _, how in ipairs(S.STOPS) do
    T.section("a new port on a sleeping Gen1 Shelly, whose wake ends " .. case[1] .. ", and a driver " .. how)
    local a, net = moved()
    a.sleepsAt = case[2]
    T.eq("its report is answered", wakes(net, a), "200")
    net.run(60)
    T.eq("asleep again", Properties["Driver Status"], "Sleeping")
    T.eq("both ports stay open", net.ports(), { OWN, SET })
    net.restart(how)
    T.eq("as they do for the next driver", net.ports(), { OWN, SET })
    a.status.flood = true
    T.eq("so its next report is answered", wakes(net, a), "200")
    T.eq("which moves its actions", port(a, "report_url"), tostring(SET))
    T.eq("every one", port(a, "flood_gone_url"), tostring(SET))
    T.eq("and then the old port closes", net.ports(), { SET })
    T.eq("its flood read", net.told("sensor", "flood:0"), "OPENED")
    net.stop()
  end
end

T.section("a port that isn't a number")
do
  local a, net = moved()
  for _, text in ipairs({ "nan", "-nan", "inf", "" }) do
    net.pick("Webhook Port", text)
    T.eq("the ports stay for '" .. text .. "'", net.ports(), { OWN, SET })
    T.eq("and the port set shows again", Properties["Webhook Port"], tostring(SET))
  end
  net.restart("restart")
  T.eq("after a restart too", net.ports(), { OWN, SET })
  T.eq("its report is answered", wakes(net, a), "200")
  net.stop()
end

T.section("a sleeping Gen1 Shelly that wakes again before the request it slept through has failed")
do
  local a, net = moved()
  a.sleepsAt = "^/settings/actions$"
  wakes(net, a, 1)
  net.run(4)
  wakes(net, a, 8)
  T.eq("the second wake moves its actions", port(a, "report_url"), tostring(SET))
  T.eq("and the old port closes", net.ports(), { SET })
  net.stop()
end

T.section("a sleeping Gen1 Shelly that wakes again soon after falling asleep at a write")
do
  local a, net = moved()
  a.sleepsAt = "^/settings/actions%?"
  wakes(net, a, 1)
  net.run(8)
  wakes(net, a, 4)
  T.eq("the second wake moves its actions", port(a, "report_url"), tostring(SET))
  T.eq("and the old port closes", net.ports(), { SET })
  net.stop()
end

T.section("a new port while the driver still shows a sleeping Gen1 Shelly as connected")
do
  local a = S.gen1Flood(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  T.eq("connected", Properties["Driver Status"], "Connected")
  net.pick("Webhook Port", tostring(SET))
  net.run(12)
  T.eq("both ports stay open", net.ports(), { OWN, SET })
  T.eq("still connected", Properties["Driver Status"], "Connected")
  T.eq("its next report is answered", wakes(net, a), "200")
  T.eq("and moves its actions", port(a, "report_url"), tostring(SET))
  T.eq("then the old port closes", net.ports(), { SET })
  net.stop()
end

T.section("an empty action the Shelly refuses holds no port open")
do
  local a, net = moved()
  a.actions.temp_over_url = nil
  a.actions.flood_gone_url[1].urls = {}
  a.refuses = "name=flood_gone_url"
  T.eq("its report is answered", wakes(net, a), "200")
  T.eq("the others moved", port(a, "flood_detected_url"), tostring(SET))
  T.eq("and the old port closes", net.ports(), { SET })
  net.stop()
end

T.section("firmware without action URLs holds no port open either")
do
  local a = S.gen1Flood(IP, MAC)
  a.shelly.fw = "20190101-000000/v1.0.0-g0000000"
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.run(60)
  net.pick("Webhook Port", tostring(SET))
  net.wake(a, 5)
  net.run(60)
  ExecuteCommand("Refresh_Device", {})
  net.wake(a, 5)
  T.eq("read again", Properties["Driver Status"], "Connected")
  T.eq("with the new port alone", net.ports(), { SET })
  net.stop()
end

--- Every port a driver would take is held as it updates, with its Shelly awake and staying so a while.
for _, case in ipairs({
  { "Gen1", S.gen1Flood(IP, MAC), "report_url" },
  { "Gen3", S.ht(IP, MAC, 20), "temperature.change" },
}) do
  T.section("no port free at an update while a " .. case[1] .. " Shelly is awake")
  local a = case[2]
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.run(60)
  a.awake = true
  net.restart("update", function()
    for p = OWN, OWN + 4 do
      net.held[p] = true
    end
  end)
  net.run(3)
  T.eq("connected", Properties["Driver Status"], "Connected")
  T.eq("nothing listens", net.ports(), {})
  net.sleep(a)
  net.held = {}
  net.run(60)
  T.eq("once the port the Shelly calls is free, the driver listens there", net.ports(), { OWN })
  a.awake = true
  T.eq("and answers its report", net.report(a, case[3], case[1] == "Gen3" and { tC = 1, tF = 2 } or "temp=1"), "200")
  net.stop()
end

--- A sleeping Shelly whose driver is given the port just below the one the Shelly calls, and then can't listen there a
--- while: the driver falls back on the port the Shelly calls.
for _, case in ipairs({
  {
    "taken from the driver",
    function(net)
      net.held[OWN - 1] = true
      net.offline(OWN - 1)
    end,
  },
  {
    "still held at an update, as the controller says at once",
    function(net)
      net.restart("update", function()
        net.held[OWN - 1] = true
      end)
    end,
  },
  {
    "still held at an update, as the controller says only later",
    function(net)
      net.restart("update", function()
        net.heldLate[OWN - 1] = true
      end)
    end,
  },
}) do
  T.section("a new port just below the one a sleeping Shelly calls, " .. case[1])
  local a = S.ht(IP, MAC, 20)
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.pick("Webhook Port", tostring(OWN - 1))
  case[2](net)
  net.run(5)
  T.eq("meanwhile the driver listens on the port the Shelly calls", net.ports(), { OWN })
  net.held, net.heldLate = {}, {}
  net.run(60)
  T.eq("and goes on once the new one is free", net.ports(), { OWN - 1, OWN })
  T.eq("which is the driver's", Properties["Webhook Port"], tostring(OWN - 1))
  a.awake = true
  T.eq("so the Shelly's report is answered", net.report(a, "temperature.change", { tC = 18, tF = 64.4 }), "200")
  T.eq("and read", Variables["Temperature C"], "18")
  net.run(3)
  net.sleep(a)
  T.contains("its webhook moves", a.hooks[1].urls[1], ":" .. (OWN - 1) .. "/shelly")
  T.eq("and then the old port closes", net.ports(), { OWN - 1 })
  net.stop()
end

--- The port each of a Shelly's webhooks or actions calls, by its event or action.
local function called(device)
  local ports = {}
  for _, hook in ipairs(device.hooks or {}) do
    ports[hook.event] = tonumber(hook.urls[1]:match(":(%d+)/"))
  end
  for action in pairs(device.actions or {}) do
    ports[action] = tonumber(port(device, action))
  end
  return ports
end

for _, case in ipairs({
  { "a Flood Gen4", S.flood, "^Webhook%.Update$", "flood.alarm", "flood.alarm_off" },
  { "a Gen1 Flood", S.gen1Flood, "^/settings/actions%?", "flood_detected_url", "report_url" },
}) do
  T.section("a port " .. case[1] .. " was only partly moved to, taken from the driver")
  local a = case[2](IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.run(60)
  net.restart("update", function()
    net.held[OWN] = true
  end)
  T.eq("the driver listens on the next port meanwhile", net.ports(), { OWN + 1 })
  a.sleepsAt, a.sleepsAfter = case[3], 1
  ExecuteCommand("Refresh_Device", {})
  net.wake(a, 4)
  net.run(20)
  T.eq("one of the Shelly's calls moves there before it sleeps", called(a)[case[4]], OWN + 1)
  T.eq("and another doesn't", called(a)[case[5]], OWN)
  net.held[OWN + 1] = true
  net.offline(OWN + 1)
  net.run(5)
  net.held = {}
  net.run(60)
  T.truthy("once both ports are free, the driver listens on its own", net.listening[OWN])
  T.truthy("and on the other", net.listening[OWN + 1])
  a.status.flood = true
  if a.info then
    a.status["flood:0"].alarm = true
  end
  a.awake = true
  T.eq("so the Shelly's alarm is answered", net.report(a, case[4]), "200")
  T.eq("and opens the contact", net.told("sensor", "flood:0"), "OPENED")
  net.run(5)
  net.sleep(a)
  T.eq("its calls move to the driver's own port", called(a)[case[4]], OWN)
  T.eq("which is then the only one open", net.ports(), { OWN })
  net.stop()
end

--- A sleeping Shelly whose driver finds no port free at an update.
--- @return table net
local function shutOut()
  local a = S.ht(IP, MAC, 20)
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.restart("update", function()
    for p = OWN, OWN + 4 do
      net.held[p] = true
    end
  end)
  net.run(20)
  T.eq("Driver Status says no port is free", Properties["Driver Status"], NO_PORT)
  return net
end

T.section("no free port at an update, until one is")
do
  local net = shutOut()
  net.run(60)
  T.eq("still so while none is", Properties["Driver Status"], NO_PORT)
  net.held = {}
  net.run(20)
  T.eq("once the driver listens again, Driver Status shows the Shelly", Properties["Driver Status"], "Sleeping")
  T.eq("on its own port", net.ports(), { OWN })
  net.stop()
end

T.section("no free port at an update, and another set by hand")
do
  local net = shutOut()
  net.pick("Webhook Port", tostring(SET))
  T.eq("listens there", net.ports(), { SET })
  T.eq("and Driver Status shows the Shelly", Properties["Driver Status"], "Sleeping")
  net.stop()
end

T.section("no free port at an update, with the port it calls to take back")
do
  local a = S.ht(IP, MAC, 20)
  local net = S.start({ a }, { ip = IP })
  net.wake(a, 5)
  net.restart("update", function()
    net.held[OWN] = true
  end)
  T.eq("on the next meanwhile", net.ports(), { OWN + 1 })
  net.restart("update", function()
    for p = OWN, OWN + 5 do
      net.held[p] = true
    end
  end)
  net.run(20)
  T.eq("then nowhere", net.ports(), {})
  T.contains("which Driver Status shows", Properties["Driver Status"], "No free port")
  net.held = {}
  net.run(20)
  T.eq("until that port is free, and on no other", net.ports(), { OWN })
  T.eq("and then it shows the Shelly", Properties["Driver Status"], "Sleeping")
  net.stop()
end

--- A powered Gen1 Shelly whose actions call the driver.
--- @return FakeShelly device
--- @return table net
local function powered()
  local a = S.shelly1(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.run(130)
  T.eq("its actions call the driver", port(a, "out_on_url"), tostring(OWN))
  return a, net
end

--- Whether a powered Gen1 Shelly's switch reaches the driver at once.
local function switched(net, a)
  a.status.relays[1].ison = not a.status.relays[1].ison
  return net.report(a, a.status.relays[1].ison and "out_on_url" or "out_off_url") == "200"
end

--- What happens to the driver's port as it updates, and where it listens until then.
for _, case in ipairs({
  { "its port still held", { OWN }, OWN + 1 },
  { "its port still held, as the controller says only later", {}, OWN + 1, { OWN } },
  { "its port and the next still held", { OWN, OWN + 1 }, OWN + 2 },
}) do
  T.section("a driver update with a powered Gen1 Shelly, " .. case[1])
  local a, net = powered()
  net.restart("update", function()
    for _, p in ipairs(case[2]) do
      net.held[p] = true
    end
    for _, p in ipairs(case[4] or {}) do
      net.heldLate[p] = true
    end
  end)
  net.run(5)
  T.eq("it listens on the next free port", net.ports(), { case[3] })
  T.truthy("which the Shelly calls meanwhile", switched(net, a))
  net.run(5)
  net.held, net.heldLate = {}, {}
  net.run(60)
  T.eq("then on its own again, alone", net.ports(), { OWN })
  T.eq("which the Shelly calls", port(a, "out_on_url"), tostring(OWN))
  T.truthy("so its switch is heard", switched(net, a))
  net.run(24 * 3600)
  T.eq("and it stays there", net.ports(), { OWN })
  net.stop()
end

T.section("a driver update with a powered Gen1 Shelly, twice before its port is free")
do
  local a, net = powered()
  net.restart("update", function()
    net.held[OWN] = true
  end)
  net.run(5)
  net.restart("update")
  net.run(5)
  T.eq("on the next port", net.ports(), { OWN + 1 })
  net.held = {}
  net.run(60)
  T.eq("then on its own again", net.ports(), { OWN })
  T.truthy("where the Shelly's switch is heard", switched(net, a))
  net.stop()
end

T.section("a driver update with a powered Gen1 Shelly and no port free")
do
  local a, net = powered()
  net.restart("update", function()
    for p = OWN, OWN + 4 do
      net.held[p] = true
    end
  end)
  net.run(5)
  T.eq("it listens nowhere", net.ports(), {})
  net.held = {}
  net.run(20)
  T.eq("until a port is free", net.ports(), { OWN })
  T.truthy("and hears the Shelly's switch there", switched(net, a))
  net.stop()
end

T.section("a powered Gen1 Shelly's port taken from the driver, and kept")
do
  local a, net = powered()
  net.heldLate[OWN] = true
  net.offline(OWN)
  net.run(5)
  T.eq("it listens on the next", net.ports(), { OWN + 1 })
  T.truthy("which the Shelly calls", switched(net, a))
  local before = #a.calls
  net.run(3600)
  T.eq("and stays there while its own is taken", net.ports(), { OWN + 1 })
  local set = 0
  for i = before + 1, #a.calls do
    set = set + (a.calls[i]:find("^/settings/actions%?") and 1 or 0)
  end
  T.eq("without setting the Shelly's actions over and over", set, 0)
  net.heldLate = {}
  net.run(60)
  T.eq("until it is free", net.ports(), { OWN })
  T.truthy("and hears the Shelly's switch there", switched(net, a))
  net.stop()
end

T.section("a powered Gen1 Shelly that is off as the driver goes back to its own port")
do
  local a, net = powered()
  net.restart("update", function()
    net.held[OWN] = true
  end)
  net.run(5)
  net.sleep(a)
  net.held = {}
  net.run(60)
  T.eq("the port its actions call stays open", net.ports(), { OWN, OWN + 1 })
  a.awake = true
  net.run(600)
  T.eq("until they are moved", port(a, "out_on_url"), tostring(OWN))
  T.eq("and then closes", net.ports(), { OWN })
  net.stop()
end

T.section("a powered Gen1 Shelly whose empty actions are filled as the driver goes back to its own port")
for free = 80, 125, 5 do
  local a = S.shelly1(IP, MAC)
  local net = S.start({}, { ip = IP })
  net.held[OWN] = true
  net.devices[1] = a
  net.run(free)
  net.held = {}
  net.run(300)
  local at = "its port free after " .. free .. " s: "
  T.eq(at .. "its actions call it", port(a, "out_on_url") .. " " .. port(a, "out_off_url"), OWN .. " " .. OWN)
  T.eq(at .. "where the driver listens", net.ports(), { OWN })
  T.truthy(at .. "so its switch is heard", switched(net, a))
  net.stop()
end

T.section("a driver stopped while it waits to go back to its own port")
do
  local a, net = powered()
  net.restart("update", function()
    net.held[OWN] = true
  end)
  net.run(5)
  a.sleepsAt = "^/settings/actions"
  net.held = {}
  net.run(30)
  T.eq("its own open, as the Shelly is asked to move to it", net.ports(), { OWN, OWN + 1 })
  OnDriverDestroyed()
  net.run(60)
  T.eq("opens no port again", net.ports(), {})
  net.stop()
end

T.section("a driver that can't have its own port, beside other Shelly drivers")
for _, case in ipairs({
  { "a powered Gen1 Shelly's", S.shelly1(IP, MAC) },
  { "a sleeping Shelly's", S.ht(IP, MAC, 20) },
}) do
  local net = S.start({ case[2] }, { ip = IP })
  net.wake(case[2], 130)
  case[2].awake = true
  net.restart("update", function()
    local devices = { [345] = { driverFileName = "example.c4z", deviceName = "This one" } }
    for id = 346, 352 do
      devices[id] = { driverFileName = "example.c4z", deviceName = "Shelly " .. id }
    end
    ShimSetDevices(devices)
    net.held[OWN] = true
  end)
  net.run(5)
  T.eq(case[1] .. " takes none of the ports they start at", net.ports(), { OWN + 8 })
  net.stop()
end

T.finish()
