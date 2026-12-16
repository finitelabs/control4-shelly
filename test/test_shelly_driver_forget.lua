-- Tests for drivers/shelly/driver.lua pointed at another Shelly: nothing the last one showed or left under way is
-- taken for the new one's.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_forget.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local IP_A, IP_B = "192.0.2.30", "192.0.2.31"
local MAC_A, MAC_B = "02000000C0DE", "02000000BEEF"
local UPDATE_AVAILABLE = 3

--- A Plus 1 that offers newer firmware, and takes an update of it.
local function offers(device, version)
  device.status.sys.available_updates = { stable = { version = version } }
  device.answers = {
    ["Shelly.CheckForUpdate"] = function()
      return { stable = { version = version } }
    end,
    ["Shelly.Update"] = function()
      return {}
    end,
  }
  return device
end

--- How often a Shelly was asked a method.
local function asked(device, method)
  local count = 0
  for _, call in ipairs(device.calls) do
    count = count + (call == method and 1 or 0)
  end
  return count
end

T.section("an update under way on the last Shelly")
do
  local a, b = offers(S.plus1(IP_A, MAC_A), "1.7.0"), offers(S.plus1(IP_B, MAC_B), "1.7.0")
  b.status.sys.uptime = 5000
  local net = S.start({ a, b }, { ip = IP_A })
  ExecuteCommand("Update_Firmware", {})
  net.run(1)
  T.eq("shows there", Properties["Firmware Update"], "Updating to 1.7.0")
  b.awake = false
  net.pick("IP Address", IP_B)
  T.eq("and goes at once, before the new one answers", Properties["Firmware Update"], "")
  b.awake = true
  net.run(10)
  T.eq("the new one shows its own offer", Properties["Firmware Update"], "1.7.0 available")
  ExecuteCommand("Update_Firmware", {})
  net.run(1)
  T.eq("and takes an update of its own", asked(b, "Shelly.Update"), 1)
  T.eq("which shows", Properties["Firmware Update"], "Updating to 1.7.0")
  net.stop()
end

T.section("the same, for a Shelly that started later than the last one")
do
  local a, b = offers(S.plus1(IP_A, MAC_A), "1.7.0"), offers(S.plus1(IP_B, MAC_B), "1.7.0")
  b.status.sys.uptime = 10
  local net = S.start({ a, b }, { ip = IP_A })
  ExecuteCommand("Update_Firmware", {})
  net.run(1)
  net.pickDevice(b)
  net.run(5)
  T.eq("isn't taken for an update that didn't finish", Properties["Firmware Update"], "1.7.0 available")
  net.stop()
end

T.section("an update the last Shelly refused")
do
  local a, b = offers(S.plus1(IP_A, MAC_A), "1.7.0"), offers(S.plus1(IP_B, MAC_B), "1.7.0")
  a.answers["Shelly.Update"] = function()
    return nil, { code = -1, message = "Not enough space" }
  end
  local net = S.start({ a, b }, { ip = IP_A })
  ExecuteCommand("Update_Firmware", {})
  net.run(1)
  T.eq("shows there", Properties["Firmware Update"], "Update failed: Not enough space")
  net.pick("IP Address", IP_B)
  net.run(5)
  T.eq("and not on the new one", Properties["Firmware Update"], "1.7.0 available")
  net.stop()
end

T.section("firmware a Gen1 Shelly was still looking for")
do
  local a, b = S.shelly1(IP_A, "02000000B001"), S.shelly1(IP_B, "02000000B002")
  b.ota = { status = "pending", has_update = true, new_version = "20991231-000000/v1.99.0-gabcdef0" }
  local net = S.start({ a, b }, { ip = IP_A })
  net.run(5)
  ExecuteCommand("Update_Firmware", {})
  net.run(1)
  net.pick("IP Address", IP_B)
  net.run(30)
  for _, call in ipairs(b.calls) do
    T.excludes("never updates the new one", call, "update=")
  end
  ExecuteCommand("Update_Firmware", {})
  net.run(1)
  T.truthy("whose own look isn't held up", b.calls[#b.calls]:find("^/ota/check"))
  net.stop()
end

T.section("a standing offer on the new Shelly")
do
  local a, b = S.plus1(IP_A, MAC_A), offers(S.plus1(IP_B, MAC_B), "1.7.0")
  local net = S.start({ a, b }, { ip = IP_A })
  T.eq("the last one is up to date", Properties["Firmware Update"], "Up to date")
  net.pick("IP Address", IP_B)
  net.run(5)
  T.eq("is shown", Properties["Firmware Update"], "1.7.0 available")
  T.eq("and is no news", net.count(UPDATE_AVAILABLE), 0)
  offers(b, "1.7.1")
  net.notify(b, "NotifyStatus", { sys = b.status.sys })
  T.eq("a newer one is", net.count(UPDATE_AVAILABLE), 1)
  net.stop()
end

--- Whether Find and Add Shellys would add a driver for a Shelly, as if it weren't in the project.
local function wantsDriver(device)
  local Finder = require("shelly.finder")
  ShimSetDevices({ [345] = { deviceName = "Shelly", driverFileName = "shelly.c4z", roomId = 7 } })
  GetDeviceProperties = function()
    return Properties
  end
  return #Finder.missing({ S.found(device) }, Finder.known("shelly.c4z")) == 1
end

T.section("a new Shelly that doesn't answer yet")
for _, how in ipairs({ "typed", "picked" }) do
  local a, b = offers(S.plus1(IP_A, MAC_A), "1.7.0"), S.plus1(IP_B, MAC_B)
  local net = S.start({ a, b }, { ip = IP_A })
  T.eq("the last one shows", Properties["MAC Address"], MAC_A)
  T.falsy("and has its driver", wantsDriver(a))
  b.awake = false
  if how == "typed" then
    net.pick("IP Address", IP_B)
  else
    net.pickDevice(b)
  end
  net.run(60)
  T.contains(how .. ": it doesn't answer", Properties["Driver Status"], "Offline")
  for _, name in ipairs({ "Model", "Firmware", "Firmware Update", "Signal Strength" }) do
    T.eq("so there is no " .. name, Properties[name], "")
  end
  T.eq("only the MAC of one that was picked", Properties["MAC Address"], how == "picked" and MAC_B or "")
  T.excludes("nor an update to pick", net.lists["Device Specific Actions"], "Update Firmware")
  T.truthy("and the last one can get a driver of its own", wantsDriver(a))
  b.awake = true
  net.run(60)
  T.neq("until it does", Properties["Model"], "")
  T.eq("which is the new one", Properties["MAC Address"], MAC_B)
  net.stop()
end

T.section("a restart the last Shelly waits for")
do
  local a, b = S.plus1(IP_A, MAC_A), S.shelly1(IP_B, "02000000B001")
  a.status.sys.restart_required = true
  local net = S.start({ a, b }, { ip = IP_A })
  T.contains("shows there", Properties["Driver Status"], "restart needed")
  net.pick("IP Address", IP_B)
  net.run(5)
  T.eq("and not on the new one, which tells nothing of it", Properties["Driver Status"], "Connected")
  net.pick("IP Address", IP_A)
  net.run(5)
  T.contains("nor is it lost on the one that does", Properties["Driver Status"], "restart needed")
  net.stop()
end

T.section("a BLU scan on the last Shelly")
do
  local function gateway(ip, mac)
    local device = S.plus1(ip, mac)
    device.config.bthome = {}
    device.status.bthome = {}
    device.answers = {
      ["BTHome.StartDeviceDiscovery"] = function()
        return {}
      end,
    }
    return device
  end
  local a, b = gateway(IP_A, MAC_A), gateway(IP_B, MAC_B)
  local net = S.start({ a, b }, { ip = IP_A })
  net.pick("BLU Device", " --  Scan")
  T.eq("runs there", Properties["BLU Device"], " --  Scanning...")
  local heard = { addr = "7c:c6:b6:00:00:01", local_name = "SBBT-002C" }
  net.notify(a, "NotifyEvent", {
    events = { { component = "bthome", event = "device_discovered", device = heard } },
  })
  net.run(6)
  net.pick("IP Address", IP_B)
  net.run(1)
  T.eq("and not on the new one", Properties["BLU Device"], "(Select)")
  T.eq("which lists nothing the last one heard", net.lists["BLU Device"], "(Select), --  Scan")
  net.pick("BLU Device", " --  Scan")
  T.eq("and can scan at once", asked(b, "BTHome.StartDeviceDiscovery"), 1)
  net.run(40)
  T.contains("for itself", table.concat(net.printed, "\n"), "Found no BLU devices")

  T.section("what its last scan found")
  net.pick("BLU Device", " --  Scan")
  net.notify(b, "NotifyEvent", {
    events = { { component = "bthome", event = "device_discovered", device = heard } },
  })
  net.run(40)
  T.contains("is listed there", net.lists["BLU Device"], heard.addr)
  a.awake = false
  net.pickDevice(a)
  T.excludes("and goes with it, though the new one doesn't answer", net.lists["BLU Device"], heard.addr)
  net.stop()
end

T.section("another Shelly's pulse count and states")
do
  local function counter(ip, mac, total, on)
    local device = S.plus1(ip, mac)
    device.config["input:0"] = { id = 0, type = "switch" }
    device.config["input:2"] = { id = 2, type = "count" }
    device.status["input:0"] = { id = 0, state = on }
    device.status["input:2"] = { id = 2, counts = { total = total } }
    return device
  end
  local a, b = counter(IP_A, MAC_A, 5, true), counter(IP_B, MAC_B, 900, false)
  local net = S.start({ a, b }, { ip = IP_A })
  local counted = net.event("button", "input:2:count")
  net.pick("IP Address", IP_B)
  net.run(5)
  T.eq("its count shows", Variables["Counter 3"], "900")
  T.eq("and fires no Count Changed", net.count(counted), 0)
  T.eq("but its contact, open where the last one's was closed, opens", net.told("contact", "input:0"), "OPENED")
  b.status["input:2"].counts.total = 901
  net.notify(b, "NotifyStatus", { ["input:2"] = b.status["input:2"] })
  T.eq("a pulse it counts fires it", net.count(counted), 1)
  b.status["input:2"].counts.total = 950
  b.ip = "192.0.2.32"
  net.sleep(b)
  b.awake = true
  net.pick("IP Address", b.ip)
  net.run(5)
  T.eq("as do those it counted before its new address was typed", net.count(counted), 2)
  net.stop()
end

T.section("another gas sensor's self-test")
do
  local function gas(ip, mac, selfTest)
    return S.gen1({
      ip = ip,
      awake = true,
      shelly = { type = "SHGS-1", mac = mac, auth = false, fw = "20230913-112003/v1.14.0-gcb84623" },
      settings = { device = { hostname = "shellygas-" .. mac }, coiot = { enabled = true, peer = "" } },
      status = {
        gas_sensor = { sensor_state = "normal", self_test_state = selfTest, alarm_state = "none" },
        concentration = { ppm = 0, is_valid = true },
        wifi_sta = { ip = ip, rssi = -50 },
        uptime = 1000,
        mac = mac,
      },
    })
  end
  local a, b = gas(IP_A, "02000000B001", "not_completed"), gas(IP_B, "02000000B002", "completed")
  local net = S.start({ a, b }, { ip = IP_A })
  net.run(5)
  local passed = net.event("gas", "gas:0:test")
  T.truthy("has its event", passed)
  net.pickDevice(b)
  net.run(5)
  T.eq("shows", Variables["Gas Self Test"], "completed")
  T.eq("and isn't one that just passed", net.count(passed), 0)
  b.status.gas_sensor.self_test_state = "running"
  net.run(31)
  b.status.gas_sensor.self_test_state = "completed"
  net.run(31)
  T.eq("one it runs is", net.count(passed), 1)
  net.stop()

  for _, how in ipairs(S.STOPS) do
    a, b = gas(IP_A, "02000000B001", "running"), gas(IP_B, "02000000B002", "completed")
    net = S.start({ a, b }, { ip = IP_A })
    net.run(5)
    b.awake = false
    net.pickDevice(b)
    net.restart(how)
    b.awake = true
    net.run(60)
    T.eq("shows after a driver " .. how .. " before it answered", Variables["Gas Self Test"], "completed")
    T.eq("and isn't one that just passed either", net.count(net.event("gas", "gas:0:test")), 0)
    net.stop()
  end
end

T.section("the last Shelly's virtual components")
local plain = S.plus1(IP_B, MAC_B)
plain.answers = {
  ["Shelly.GetComponents"] = function()
    return nil, { code = 404, message = "No handler for Shelly.GetComponents" }
  end,
}
for _, next in ipairs({
  { "a Gen1 Shelly", S.shelly1(IP_B, "02000000B001"), kept = false },
  { "a battery Shelly", S.ht(IP_B, "02000000A006", 21), kept = false },
  { "a Shelly that knows no such components", plain, kept = false },
  { "the same Shelly, at another address", nil, kept = true },
}) do
  local a = S.plus1(IP_A, MAC_A)
  a.answers = {
    ["Shelly.GetComponents"] = function()
      local away = { key = "boolean:200", config = { id = 200, name = "Away" }, status = { value = true } }
      return { components = { away }, offset = 0, total = 1 }
    end,
  }
  local net = S.start({ a, next[2] }, { ip = IP_A })
  T.eq("have a variable", Variables["Virtual Away"], "1")
  if next[2] then
    next[2].awake = true
  else
    a.ip = IP_B
  end
  net.pick("IP Address", IP_B)
  net.run(5)
  T.eq("connected to " .. next[1], Properties["Driver Status"], "Connected")
  T.eq("its variable is " .. (next.kept and "kept" or "gone"), Variables["Virtual Away"], next.kept and "1" or nil)
  T.eq("as its event", net.event("virtual", "boolean:200:changed") ~= nil, next.kept)
  net.stop()
end

--- A sleeping flood sensor with an alarm mode picked for its next wake.
local function waiting(net, flood)
  net.wake(flood, 5)
  net.pick("Flood Alarm Mode", "Flood: Intense")
  T.contains("a mode waits for the next wake", Properties["Driver Status"], "flood settings wait")
end

T.section("a change that waits for a sleeping Shelly, whose own address is typed")
for _, address in ipairs({ "192.0.2.16", "192.0.2.46" }) do
  local a = S.flood("192.0.2.16", "02000000A006")
  local net = S.start({ a }, { ip = "192.0.2.16" })
  waiting(net, a)
  local heard = Properties["Last Heard"]
  net.run(3600)
  a.ip = address
  net.pick("IP Address", address)
  net.run(60)
  T.falsy("still shows", net.hidden["Flood Alarm Mode"])
  T.eq("as does when it was last heard from", Properties["Last Heard"], heard)
  net.wake(a, 3)
  T.eq("and the Shelly takes it as it wakes", a.config["flood:0"].alarm_mode, "intense")
  T.eq("with nothing left to wait", Properties["Driver Status"], "Sleeping")
  net.stop()
end

for _, how in ipairs(S.STOPS) do
  T.section("such a change, with a driver " .. how .. " before the Shelly wakes at its new address")
  local a = S.flood("192.0.2.16", "02000000A006")
  local net = S.start({ a }, { ip = "192.0.2.16" })
  waiting(net, a)
  a.ip = "192.0.2.46"
  net.pick("IP Address", a.ip)
  net.restart(how)
  net.run(60)
  net.wake(a, 3)
  T.eq("the Shelly takes it as it wakes", a.config["flood:0"].alarm_mode, "intense")
  net.stop()
end

T.section("a change that waits for the last Shelly, with another at the address typed")
do
  local a, b = S.flood("192.0.2.16", "02000000A006"), S.flood("192.0.2.17", "02000000A007")
  local net = S.start({ a, b }, { ip = "192.0.2.16" })
  waiting(net, a)
  net.pick("IP Address", "192.0.2.99")
  net.pick("IP Address", "192.0.2.17")
  net.run(60)
  net.wake(b, 3)
  T.eq("isn't sent to it", b.config["flood:0"].alarm_mode, "normal")
  T.eq("nor waits on", Properties["Driver Status"], "Sleeping")
  T.eq("and the new one's mode shows", Properties["Flood Alarm Mode"], "Flood: Normal")
  net.pickDevice(a)
  net.wake(a, 3)
  T.eq("nor does it come back with the first", a.config["flood:0"].alarm_mode, "normal")
  net.stop()
end

T.section("a change asked for before the driver knows which Shelly it has")
do
  local a, b = S.flood("192.0.2.16", "02000000A006"), S.flood("192.0.2.17", "02000000A007")
  local net = S.start({ a, b }, { ip = "192.0.2.16" })
  net.wake(a, 5)
  net.pick("IP Address", "192.0.2.17")
  net.run(60)
  for _, case in ipairs({
    {
      "an alarm mode picked",
      function()
        net.pick("Flood Alarm Mode", "Flood: Intense")
      end,
    },
    {
      "a hold time typed",
      function()
        net.pick("Flood Hold Time", "30")
      end,
    },
    {
      "an alarm mode set by programming",
      function()
        ExecuteCommand("Execute_Action", { Action = "Set Flood Alarm Mode to Rain" })
      end,
    },
  }) do
    case[2]()
    T.contains(case[1] .. " says to wake it first", net.printed[#net.printed], "wake the Shelly first")
    T.eq(
      case[1] .. " isn't shown",
      Properties["Flood Alarm Mode"] .. ", " .. Properties["Flood Hold Time"],
      "Flood: Normal, 0"
    )
    T.eq(case[1] .. " doesn't wait", Properties["Driver Status"], "Sleeping")
  end
  net.wake(b, 3)
  net.run(60)
  T.eq("once it has woken", Properties["MAC Address"], "02000000A007")
  net.pick("Flood Alarm Mode", "Flood: Intense")
  T.contains("a mode waits for its next wake", Properties["Driver Status"], "flood settings wait")
  b.awake = true
  net.report(b, "flood.alarm_off")
  net.run(3)
  T.eq("which gives it the mode", b.config["flood:0"].alarm_mode, "intense")
  net.stop()
end

T.section("a CoIoT peer asked for before the Shelly picked has woken")
do
  local USE = "Gen1: Use This Controller for Updates"
  local a, b = S.gen1Flood("192.0.2.40", "02000000B011"), S.gen1Flood("192.0.2.41", "02000000B012")
  local net = S.start({ a, b }, { ip = "192.0.2.40" })
  net.wake(a, 5)
  net.run(60)
  net.pickDevice(b)
  net.run(60)
  net.pick("Device Specific Actions", USE)
  T.contains("waits for its next wake", Properties["CoIoT Peer"], "at its next wake")
  for _, how in ipairs(S.STOPS) do
    net.restart(how)
    net.run(60)
  end
  T.eq("through a driver update and a restart", b.settings.coiot.peer, "")
  net.wake(b, 3)
  T.contains("which gives it the peer", b.settings.coiot.peer, "192.0.2.1:")
  T.eq("and restarts it to take it", asked(b, "/reboot"), 1)
  T.eq("and leaves the last one's alone", a.settings.coiot.peer, "")

  T.section("one asked for before the driver knows which Shelly it has")
  local c = S.gen1Flood("192.0.2.42", "02000000B013")
  net.devices[3] = c
  net.pick("IP Address", c.ip)
  net.run(60)
  require("lib.persist"):set("ShellyGen", 1)
  net.pick("Device Specific Actions", USE)
  T.contains("says to wake it first", net.printed[#net.printed], "wake the Shelly first")
  T.eq("and claims nothing", Properties["CoIoT Peer"], "")
  net.stop()
end

T.section("a wrong address typed, then the same Shelly picked in Device")
do
  local a = S.flood("192.0.2.16", "02000000A006")
  local net = S.start({ a }, { ip = "192.0.2.16" })
  waiting(net, a)
  net.pick("IP Address", "192.0.2.99")
  net.run(60)
  net.pickDevice(a)
  net.run(20)
  T.contains("what waits for it still does", Properties["Driver Status"], "flood settings wait")
  net.wake(a, 3)
  T.eq("and is taken", a.config["flood:0"].alarm_mode, "intense")
  net.stop()
end

T.finish()
