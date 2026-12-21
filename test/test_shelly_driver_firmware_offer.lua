-- Tests for drivers/shelly/driver.lua telling Firmware Update Available once per offer across driver restarts: not
-- again when the Shelly restarts with the driver, as after a power cut, while a newer version and another Shelly's
-- offer of the same one still are.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_firmware_offer.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local IP_A, IP_B = "192.0.2.30", "192.0.2.31"
local MAC_A, MAC_B = "02000000C0DE", "02000000BEEF"
local UPDATE_AVAILABLE = 3

--- A Shelly that just started, which offers nothing until it has looked for firmware itself.
local function started(device)
  device.status.sys.uptime, device.status.sys.available_updates = 26, {}
end

--- The Shelly has looked for firmware and offers a version, and says so.
local function offers(net, device, version)
  device.status.sys.uptime, device.status.sys.available_updates = 200, { stable = { version = version } }
  net.notify(device, "NotifyStatus", { sys = device.status.sys })
end

T.section("an offer told before a power cut")
do
  local a = S.plus1(IP_A, MAC_A)
  local net = S.start({ a }, { ip = IP_A })
  net.run(5)
  offers(net, a, "1.7.0")
  T.eq("is told once", net.count(UPDATE_AVAILABLE), 1)
  net.restart("restart", function()
    started(a)
  end)
  net.run(5)
  T.eq("the Shelly offers none as it starts", Properties["Firmware Update"], "Up to date")
  offers(net, a, "1.7.0")
  T.eq("and once it offers it again, it isn't told again", net.count(UPDATE_AVAILABLE), 1)
  T.eq("though it shows", Properties["Firmware Update"], "1.7.0 available")
  offers(net, a, "1.8.0")
  T.eq("a newer one is", net.count(UPDATE_AVAILABLE), 2)
  net.stop()
end

for _, how in ipairs({ "typed", "picked" }) do
  T.section("an offer told for the last Shelly, then made by one " .. how .. " after a driver restart")
  local a, b = S.plus1(IP_A, MAC_A), S.plus1(IP_B, MAC_B)
  started(b)
  local net = S.start({ a, b }, { ip = IP_A })
  net.run(5)
  offers(net, a, "1.7.0")
  T.eq("is told for the last one", net.count(UPDATE_AVAILABLE), 1)
  if how == "typed" then
    net.pick("IP Address", IP_B)
  else
    net.pickDevice(b)
  end
  net.run(5)
  net.restart("restart")
  net.run(5)
  offers(net, b, "1.7.0")
  T.eq("and for the new one", net.count(UPDATE_AVAILABLE), 2)
  net.stop()
end

for _, how in ipairs(S.STOPS) do
  T.section("a sleeping battery Shelly, after a driver " .. how)
  local a, b = S.flood(IP_A, MAC_A), S.flood(IP_B, MAC_B)
  a.status.sys.available_updates = { stable = { version = "2.0.3" }, beta = { version = "2.1.0-beta1" } }
  local net = S.start({ a, b }, { ip = IP_A })
  net.wake(a, 5)
  net.run(60)
  T.eq("its offer shows while it sleeps", Properties["Firmware Update"], "2.0.3 available")
  net.restart(how)
  net.run(60)
  T.eq("and still does after the driver " .. how, Properties["Firmware Update"], "2.0.3 available")
  net.pick("Firmware Channel", "Beta")
  T.eq("on either channel", Properties["Firmware Update"], "Beta 2.1.0-beta1 available")
  T.eq("with nothing told", net.count(UPDATE_AVAILABLE), 0)

  a.info.ver, a.status.sys.available_updates = "2.1.0-beta1", {}
  a.awake = true
  net.report(a, "flood.alarm_off")
  net.wake(a, 5)
  net.restart(how)
  net.run(60)
  T.eq("once it is updated, none shows", Properties["Firmware Update"], "Up to date")

  net.pick("IP Address", IP_B)
  net.restart(how)
  net.run(60)
  T.eq("and another Shelly not read yet shows none of its own", Properties["Firmware Update"], "")
  net.stop()
end

T.finish()
