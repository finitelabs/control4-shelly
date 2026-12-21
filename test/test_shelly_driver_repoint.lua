-- Tests for drivers/shelly/driver.lua pointed at another Shelly while the last one is still in use.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_repoint.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local MAC_A, MAC_B = "02000000A006", "02000000A007"

--- The MAC of the Shelly the driver read: a pick alone shows its MAC too, but no model.
--- @return string mac
local function readMac()
  return Properties["Model"] ~= "" and Properties["MAC Address"] or ""
end

T.section("a battery Shelly picked by mistake reports before the right one wakes")
do
  local a, b = S.ht("192.0.2.16", MAC_A, 21), S.ht("192.0.2.17", MAC_B, 5)
  local net = S.start({ a, b }, { ip = "192.0.2.16" })
  net.wake(a, 5)
  T.eq("the driver read the first", Variables["Temperature C"], "21")
  T.eq("which keeps its webhook", #a.hooks, 1)

  net.pick("IP Address", "192.0.2.17")
  net.run(60)
  a.status["temperature:0"].tC = 33.3
  a.awake = true
  T.eq("its report is answered", net.report(a, "temperature.change", { tC = 33.3, tF = 91.9 }), "200")
  net.run(3)
  net.sleep(a)
  T.eq("IP Address stays at the address typed", Properties["IP Address"], "192.0.2.17")
  T.eq("its reading isn't taken", Variables["Temperature C"], "21")
  T.eq("nor its MAC", require("lib.persist"):get("ShellyMac"), nil)

  net.wake(b, 5)
  T.eq("the right one connects once awake", readMac(), MAC_B)
  T.eq("with its reading", Variables["Temperature C"], "5")
  T.eq("asleep", Properties["Driver Status"], "Sleeping")
  net.stop()
end

T.section("the last battery Shelly reports once the new one is set up")
do
  local a, b = S.flood("192.0.2.16", MAC_A), S.flood("192.0.2.17", MAC_B)
  local net = S.start({ a, b }, { ip = "192.0.2.16" })
  net.wake(a, 5)
  net.pickDevice(b)
  T.eq("Device points the driver at the new one", Properties["IP Address"], "192.0.2.17")
  net.wake(b, 5)
  T.eq("asleep", Properties["Driver Status"], "Sleeping")
  local detected = net.event("sensor", "flood:0:detected")
  local heard = Properties["Last Heard"]
  net.run(3600)
  a.status["flood:0"].alarm = true
  a.awake = true
  T.eq("the old one's alarm is answered", net.report(a, "flood.alarm"), "200")
  net.run(5)
  T.eq("and fires nothing", net.count(detected), 0)
  T.neq("nor opens the contact", net.told("sensor", "flood:0"), "OPENED")
  T.eq("Last Heard stays", Properties["Last Heard"], heard)
  T.eq("IP Address stays", Properties["IP Address"], "192.0.2.17")
  T.eq("and Driver Status", Properties["Driver Status"], "Sleeping")

  b.status["flood:0"].alarm = true
  b.awake = true
  net.report(b, "flood.alarm")
  T.eq("the new one's own alarm fires its event", net.count(detected), 1)
  net.run(3)
  net.sleep(b)

  T.section("the same Shelly at another address is still followed")
  b.ip = "192.0.2.55"
  b.status["flood:0"].alarm = false
  b.awake = true
  net.report(b, "flood.alarm_off")
  net.run(3)
  T.eq("IP Address follows it", Properties["IP Address"], "192.0.2.55")
  T.eq("connected there", Properties["Driver Status"], "Connected")
  T.eq("and its clear fires", net.count(net.event("sensor", "flood:0:cleared")), 1)
  net.sleep(b)

  T.section("a blanked IP Address lets go of the Shelly")
  net.pick("IP Address", "")
  b.awake = true
  T.eq("its call is answered", net.report(b, "flood.alarm"), "200")
  net.run(3)
  T.eq("and doesn't bring it back", Properties["IP Address"], "")
  T.eq("nor fire its event", net.count(detected), 1)
  net.stop()
end

T.section("the same battery Shelly, its new address typed while it sleeps")
do
  local a = S.flood("192.0.2.16", MAC_A)
  local net = S.start({ a }, { ip = "192.0.2.16" })
  net.wake(a, 5)
  a.ip = "192.0.2.40"
  net.pick("IP Address", "192.0.2.40")
  net.run(3600)
  a.status["flood:0"].alarm = true
  a.awake = true
  net.report(a, "flood.alarm")
  net.run(3)
  T.eq("its call has the driver connect and learn it again", Properties["Driver Status"], "Connected")
  T.eq("so its alarm, read then, fires", net.count(net.event("sensor", "flood:0:detected")), 1)
  T.eq("and opens the contact", net.told("sensor", "flood:0"), "OPENED")
  T.eq("its webhooks are its own still", #a.hooks, 2)
  net.stop()
end

T.section("a load that stops while the Shelly is away, and another Shelly's")
do
  local a, b = S.plus1("192.0.2.30", MAC_A), S.plus1("192.0.2.31", MAC_B)
  a.status["switch:0"].output, a.status["switch:0"].apower = true, 500
  b.status["switch:0"].output, b.status["switch:0"].apower = true, 500
  a.awake, b.awake = true, true
  local net = S.start({ a, b }, { ip = a.ip })
  net.run(5)
  net.pick("Output 1 In Use Level", "100")
  net.pick("Output 1 Idle Level", "10")
  local idle, inUse = net.event("power", "switch:0:idle"), net.event("power", "switch:0:in_use")
  local before = net.count(inUse)

  net.sleep(a)
  a.status["switch:0"].apower = 2
  a.awake = true
  net.run(60)
  T.eq("Idle fires once it connects again", net.count(idle), 1)
  T.eq("and the variable says so", Variables["Output 1 In Use"], "0")

  net.pickDevice(b)
  net.run(5)
  T.eq("another Shelly's running load sets the variable", Variables["Output 1 In Use"], "1")
  T.eq("and fires nothing", { net.count(idle), net.count(inUse) }, { 1, before })

  net.pick("IP Address", a.ip)
  net.run(60)
  T.eq("nor does one whose address is typed", net.count(idle), 1)
  T.eq("its own load shown", Variables["Output 1 In Use"], "0")
  net.stop()
end

for _, how in ipairs({ "typed", "picked", "picked after a driver restart" }) do
  T.section("a running load, and another Shelly's between its levels, " .. how)
  local a, b = S.plus1("192.0.2.30", MAC_A), S.plus1("192.0.2.31", MAC_B)
  a.status["switch:0"].output, a.status["switch:0"].apower = true, 500
  b.status["switch:0"].output, b.status["switch:0"].apower = true, 50
  local net = S.start({ a, b }, { ip = a.ip })
  net.run(5)
  net.pick("Output 1 In Use Level", "100")
  net.pick("Output 1 Idle Level", "10")
  T.eq("the first is in use", Variables["Output 1 In Use"], "1")
  local idle, inUse = net.event("power", "switch:0:idle"), net.event("power", "switch:0:in_use")
  local before = { net.count(idle), net.count(inUse) }
  if how == "picked after a driver restart" then
    net.restart("restart", function()
      a.awake = false
    end)
  end
  if how == "typed" then
    net.pick("IP Address", b.ip)
  else
    net.pickDevice(b)
  end
  net.run(5)
  T.eq("the other isn't", Variables["Output 1 In Use"], "0")
  T.eq("and nothing fires", { net.count(idle), net.count(inUse) }, before)
  net.stop()
end

for _, how in ipairs({ "typed", "picked" }) do
  T.section("a Shelly on a Zigbee network, and another one " .. how .. " that isn't read yet")
  local a, b = S.plus1("192.0.2.30", MAC_A), S.plus1("192.0.2.31", MAC_B)
  a.config.zigbee, a.status.zigbee = { enable = true }, { network_state = "joined" }
  b.awake = false
  local net = S.start({ a, b }, { ip = a.ip })
  net.run(5)
  T.eq("Zigbee shows the first one's", { Properties["Zigbee"], net.hidden["Zigbee"] }, { "On (joined)", false })
  if how == "typed" then
    net.pick("IP Address", b.ip)
  else
    net.pickDevice(b)
  end
  net.run(60)
  T.eq("Zigbee is hidden and blank", { Properties["Zigbee"], net.hidden["Zigbee"] }, { "", true })
  net.pick("IP Address", a.ip)
  net.run(60)
  T.eq("until the first one is read again", { Properties["Zigbee"], net.hidden["Zigbee"] }, { "On (joined)", false })
  net.stop()
end

T.section("the same battery Shelly, given by host name")
do
  local a = S.flood("192.0.2.16", MAC_A)
  local net = S.start({ a }, { ip = "192.0.2.16" })
  net.wake(a, 5)
  a.ip = "flood.local"
  net.pick("IP Address", "flood.local")
  net.run(3600)
  a.status["flood:0"].alarm = true
  a.awake = true
  net.report(a, "flood.alarm")
  net.run(3)
  T.eq("its call has the driver connect by that name", Properties["Driver Status"], "Connected")
  T.eq("and read its alarm", net.count(net.event("sensor", "flood:0:detected")), 1)
  T.eq("the name stays", Properties["IP Address"], "flood.local")
  net.stop()
end

--- A sleeping Gen1 Shelly whose address is typed again while it sleeps: its next call still reaches the driver.
local function retypeGen1(address)
  local a = S.gen1Flood("192.0.2.40", "02000000B011")
  local net = S.start({ a }, { ip = "192.0.2.40" })
  net.wake(a, 5)
  net.run(60)
  T.eq("set up, and asleep", Properties["Driver Status"], "Sleeping")
  a.ip = address
  net.pick("IP Address", address)
  net.run(3600)
  a.status.flood = true
  a.awake = true
  T.eq("its alarm's call is answered", net.report(a, "flood_detected_url"), "200")
  net.run(2)
  net.sleep(a)
  T.eq("the driver reads the alarm while it is awake", net.count(net.event("sensor", "flood:0:detected")), 1)
  T.eq("and opens the contact", net.told("sensor", "flood:0"), "OPENED")
  net.run(6 * 3600)
  a.status.flood = false
  a.awake = true
  net.report(a, "flood_gone_url")
  T.eq("its next call is taken at once", net.told("sensor", "flood:0"), "CLOSED")
  net.run(2)
  net.sleep(a)
  net.stop()
end

T.section("a sleeping Gen1 Shelly, the same address typed again")
retypeGen1("192.0.2.40")
T.section("a sleeping Gen1 Shelly, its new address typed")
retypeGen1("192.0.2.41")
T.section("a sleeping Gen1 Shelly, its host name typed")
retypeGen1("flood.local")

--- A Gen1 Flood that sends this controller CoIoT at each wake, asleep, and the driver on it.
--- @param b FakeShelly Another Shelly, also asleep.
--- @return FakeShelly a
--- @return table net
local function sendsCoiot(b)
  local a = S.gen1Flood("192.0.2.21", "02000000B001")
  local net = S.start({ a, b }, { ip = a.ip })
  net.wake(a, 5)
  net.pick("Device Specific Actions", "Gen1: Use This Controller for Updates")
  net.wake(a, 5)
  net.run(60)
  T.eq("set up, and asleep", Properties["Driver Status"], "Sleeping")
  return a, net
end

--- The last Shelly wakes with an alarm and says so over CoIoT, for nothing.
local function lastSends(net, a)
  local detected = net.event("sensor", "flood:0:detected")
  local ip, status, heard = Properties["IP Address"], Properties["Driver Status"], Properties["Last Heard"]
  net.run(3600)
  a.status.flood, a.status.tmp.tC, a.status.tmp.value = true, 33, 33
  a.awake = true
  for n = 1, 2 do
    net.coiot(a)
    net.run(3)
    T.eq("datagram " .. n .. " doesn't connect the driver to it", readMac(), "")
  end
  net.sleep(a)
  net.run(60)
  T.eq("nor change Driver Status", Properties["Driver Status"], status)
  T.eq("its alarm fires nothing", net.count(detected), 0)
  T.neq("nor opens the contact", net.told("sensor", "flood:0"), "OPENED")
  T.eq("its reading isn't taken", Variables["Temperature C"], "22")
  T.eq("Last Heard stays", Properties["Last Heard"], heard)
  T.eq("and IP Address", Properties["IP Address"], ip)
end

for _, how in ipairs({ "typed", "picked in Device" }) do
  for _, case in ipairs({
    { "a Gen3 H&T", S.ht("192.0.2.22", "02000000A002", 5), "5", 1 },
    { "another Gen1 Flood", S.gen1Flood("192.0.2.22", "02000000B002"), "22", 3 },
    { "a Gen3 H&T given by host name", S.ht("ht.local", "02000000A003", 6), "6", 1, true },
    { "another Gen1 Flood given by host name", S.gen1Flood("flood.local", "02000000B003"), "22", 3, true },
  }) do
    local b = case[2]
    if how == "typed" or not case[5] then
      T.section("a sleeping Gen1 Shelly goes on sending CoIoT once " .. case[1] .. " is " .. how)
      b.awake = false
      local a, net = sendsCoiot(b)
      if how == "typed" then
        net.pick("IP Address", b.ip)
      else
        net.pickDevice(b)
      end
      net.run(60)
      lastSends(net, a)
      ExecuteCommand("Refresh_Device", {})
      net.run(20)
      net.wake(b, 5)
      T.eq("the right one connects once awake", readMac(), (b.info or b.shelly).mac)
      T.eq("with its reading", Variables["Temperature C"], case[3])
      local urls = #(b.hooks or {})
      for _, entries in pairs(b.actions or {}) do
        urls = urls + #entries[1].urls
      end
      T.eq("and is set to call the driver", urls, case[4])
      net.run(60)
      T.eq("then sleeps", Properties["Driver Status"], "Sleeping")
      a.awake = true
      net.coiot(a)
      net.run(3)
      T.eq("the last one's datagrams are ignored then too", Properties["Driver Status"], "Sleeping")
      net.stop()
    end
  end
end

T.section("a sleeping Gen1 Shelly goes on sending CoIoT once IP Address is blanked")
do
  local a, net = sendsCoiot(S.ht("192.0.2.22", "02000000A002", 5))
  net.pick("IP Address", "")
  lastSends(net, a)
  net.stop()
end

--- A sleeping Gen1 Shelly that only CoIoT tells of, as on firmware with no action URLs.
for _, address in ipairs({ "192.0.2.21", "flood.local" }) do
  T.section("the same sleeping Gen1 Shelly, typed as " .. address .. ", is heard over CoIoT")
  local a, net = sendsCoiot(S.ht("192.0.2.22", "02000000A002", 5))
  net.pick("IP Address", address)
  net.run(3600)
  a.status.flood = true
  a.awake = true
  if address == "flood.local" then
    -- It sends from its own address, and answers at its name too.
    net.devices[3] = setmetatable({ ip = address }, { __index = a })
  end
  T.eq("its datagram reaches the driver", net.coiot(a), true)
  net.run(3)
  T.eq("which connects to it", readMac(), "02000000B001")
  T.eq("and reads its alarm", net.told("sensor", "flood:0"), "OPENED")
  net.stop()
end

--- The last Gen1 Shelly's reports say nothing of the generation of the one at a host name, and one that takes only
--- encrypted connections doesn't tell it either until the driver is connected.
for _, case in ipairs({
  {
    "a powered Gen1 Shelly",
    S.shelly1,
    function(net, a)
      return net.coiot(a)
    end,
  },
  {
    "a sleeping Gen1 Shelly",
    S.gen1Flood,
    function(net, a)
      return net.coiot(a)
    end,
  },
  {
    "a sleeping Gen1 Shelly's action URL",
    S.gen1Flood,
    function(net, a)
      return net.report(a, "flood_detected_url") ~= nil
    end,
  },
}) do
  T.section("the host name of an encrypted-only Shelly is typed, and " .. case[1] .. " goes on reporting")
  local a, b = case[2]("192.0.2.21", "02000000B001"), S.plus1("plus1.local", "02000000A002")
  b.encrypted, b.awake = true, false
  local net = S.start({ a, b }, { ip = a.ip })
  a.awake = true
  net.run(5)
  net.pick("Device Specific Actions", "Gen1: Use This Controller for Updates")
  net.run(5)
  net.pick("IP Address", "plus1.local")
  net.run(5)
  T.eq("its report reaches the driver", case[3](net, a), true)
  T.eq("which doesn't take the new one for a Gen1 Shelly", net.hidden["Username"], true)
  b.awake = true
  net.run(60)
  T.eq("the new one connects", Properties["Driver Status"], "Connected")
  T.eq("as itself", readMac(), "02000000A002")
  T.eq("over an encrypted connection", Properties["Encrypted Connection"], "Yes")
  net.stop()
end

T.section("a battery Shelly replaced by another at the same address")
do
  local a, b = S.ht("192.0.2.16", MAC_A, 21), S.ht("192.0.2.16", MAC_B, 5)
  local net = S.start({ a, b }, { ip = "192.0.2.16" })
  net.wake(a, 5)
  net.run(3600)
  net.pick("IP Address", "192.0.2.16")
  net.run(60)
  net.wake(b, 3)
  T.eq("connects at its first wake", readMac(), MAC_B)
  T.eq("and gives its readings", Variables["Temperature C"], "5")
  T.eq("and gets the driver's webhook", #b.hooks, 1)

  T.section("another that wakes only after the fast asking, once Refresh Device is run")
  local c = S.ht("192.0.2.16", "02000000A009", 9)
  net.devices = { c }
  net.pick("IP Address", "192.0.2.16")
  net.run(3600)
  ExecuteCommand("Refresh_Device", {})
  net.run(60)
  net.wake(c, 3)
  T.eq("connects then", Variables["Temperature C"], "9")
  net.stop()
end

T.section("a powered Shelly in place of a battery one, first switched on later")
do
  local a, b = S.ht("192.0.2.16", MAC_A, 21), S.plus1("192.0.2.30", "02000000C0DE")
  local net = S.start({ a, b }, { ip = "192.0.2.16" })
  net.wake(a, 5)
  b.awake = false
  net.pick("IP Address", "192.0.2.30")
  net.run(15 * 60)
  b.awake = true
  net.run(5 * 60)
  T.eq("connects once it answers", Properties["Driver Status"], "Connected")
  T.eq("as itself", readMac(), "02000000C0DE")
  net.stop()
end

T.section("a webhook that names no Shelly")
do
  local a = S.flood("192.0.2.16", MAC_A)
  local net = S.start({ a }, { ip = "192.0.2.16" })
  net.wake(a, 5)
  local named = a.hooks[1].urls[1]
  T.contains("the driver's webhooks name theirs", named, "&m=02000000a006&k=")
  for _, hook in ipairs(a.hooks) do
    hook.urls = { (hook.urls[1]:gsub("&m=%x+", "")) }
  end
  a.ip = "192.0.2.40"
  a.awake = true
  net.report(a, "flood.alarm")
  T.eq("its report isn't taken", net.count(net.event("sensor", "flood:0:detected")), 0)
  T.eq("nor followed", Properties["IP Address"], "192.0.2.16")
  net.sleep(a)
  a.ip = "192.0.2.16"
  a.awake = true
  net.report(a, "flood.alarm")
  net.run(3)
  T.eq("but it wakes the connection", Properties["Driver Status"], "Connected")
  T.eq("which names the Shelly in its webhooks", a.hooks[1].urls[1], named)
  net.stop()
end

T.section("two powered Gen1 Shellys")
do
  local a, b = S.shelly1("192.0.2.21", "02000000B001"), S.shelly1("192.0.2.22", "02000000B002")
  local net = S.start({ a, b }, { ip = "192.0.2.21" })
  net.run(125)
  T.contains("the first has the driver's URLs", tostring(a.actions.out_on_url[1].urls[1]), "m=02000000b001&k=")
  net.pick("IP Address", "192.0.2.22")
  net.run(5)
  T.eq("the driver moved to the second", readMac(), "02000000B002")
  local connected, lost = net.count(1), net.count(2)
  a.status.relays[1].ison = true
  T.eq("the first one's call is answered", net.report(a, "out_on_url"), "200")
  net.run(5)
  T.eq("IP Address stays", Properties["IP Address"], "192.0.2.22")
  T.eq("and the connection", Properties["Driver Status"], "Connected")
  T.eq("with no Lost Connection", net.count(2), lost)
  T.eq("nor another Connected", net.count(1), connected)
  ExecuteCommand("Turn_Output_On", { Output = "Output 1" })
  net.run(1)
  T.eq("and the second takes its commands", b.status.relays[1].ison, true)
  net.stop()
end

--- The port the driver with the fixtures' device id starts at.
local OWN = 40345

for _, how in ipairs({ "typed", "picked in Device" }) do
  for _, case in ipairs({
    { "a Plus 1", S.plus1("192.0.2.22", "02000000A002"), {} },
    { "an H&T Gen3", S.ht("192.0.2.22", "02000000A003", 5), { OWN } },
    { "a Gen1 Flood", S.gen1Flood("192.0.2.22", "02000000B002"), { OWN } },
    { "another Gen1 Shelly that gets power a minute later", S.shelly1("192.0.2.22", "02000000B003"), { OWN }, 60 },
  }) do
    T.section("the ports a powered Gen1 Shelly called, once " .. case[1] .. " is " .. how)
    local a, b = S.shelly1("192.0.2.21", "02000000B001"), case[2]
    b.awake = false
    local net = S.start({ a, b }, { ip = a.ip })
    net.run(130)
    net.restart("update", function()
      net.held[OWN] = true
    end)
    net.run(5)
    net.sleep(a)
    net.held = {}
    net.run(60)
    T.eq("its driver's own is open, and the one it called after an update", net.ports(), { OWN, OWN + 1 })
    if how == "typed" then
      net.pick("IP Address", b.ip)
    else
      net.pickDevice(b)
    end
    net.run(case[4] or 0)
    b.awake = true
    net.run(30)
    T.eq("connected to the new one", readMac(), b.info and b.info.mac or b.shelly.mac)
    T.eq("only a port the new one calls stays open", net.ports(), case[3])
    net.stop()
  end
end

for _, how in ipairs({ "typed", "picked in Device" }) do
  T.section("the port a sleeping Gen1 Shelly had yet to leave, once a powered Gen1 one is " .. how)
  local a, b = S.gen1Flood("192.0.2.21", "02000000B001"), S.shelly1("192.0.2.22", "02000000B002")
  local net = S.start({ a, b }, { ip = a.ip })
  net.wake(a, 5)
  net.run(60)
  net.pick("Webhook Port", "41500")
  T.eq("is open beside the new one", net.ports(), { OWN, 41500 })
  if how == "typed" then
    net.pick("IP Address", b.ip)
  else
    net.pickDevice(b)
  end
  net.run(5)
  T.eq("connected to the new one", readMac(), "02000000B002")
  T.eq("it closes", net.ports(), { 41500 })
  net.run(130)
  T.contains("and the new Shelly calls the other", tostring(b.actions.out_on_url[1].urls[1]), ":41500/")
  net.stop()
end

T.section("the port a sleeping Gen1 Shelly sent CoIoT to, once a Plus 1 is picked")
do
  local b = S.plus1("192.0.2.22", "02000000A002")
  local _, net = sendsCoiot(b)
  T.neq("is open", next(net.udp), nil)
  net.pickDevice(b)
  net.run(5)
  T.eq("and closes", next(net.udp), nil)
  net.stop()
end

T.finish()
