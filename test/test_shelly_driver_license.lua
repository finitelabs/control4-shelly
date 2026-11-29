-- Tests for drivers/shelly/driver.lua's DriverCentral build: without a license
-- the driver opens no connection, whatever changes or is pressed.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_license.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")

-- Counts searches, which never reach the network.
local Discovery = require("shelly.discovery")
local searches = 0
Discovery.search = function()
  searches = searches + 1
  return require("deferred").new():resolve({})
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.10"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

function C4:UpdateProperty(name, value)
  Properties[name] = value
end

-- A product id of 0 is a build with no license to check, which the gate holds stopped.
local drivercentral = require("lib.drivercentral")
drivercentral.PRODUCT_ID = 0

local function opened()
  local count = 0
  for _, host in pairs((ShimNetworkBindings())) do
    if host == "192.0.2.10" or host == "192.0.2.11" then
      count = count + 1
    end
  end
  return count
end

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "drivercentral")
  OnDriverInit()
  ShimLateInit()
end)

T.section("unlicensed")
T.truthy("loads and starts", ok, err)
T.eq("no connection at start", opened(), 0)
T.eq("status says why", Properties["Connection Status"], drivercentral.UNLICENSED_STATUS)

T.capture(function()
  Properties["IP Address"] = "192.0.2.11"
  OnPropertyChanged("IP Address")
end)
T.eq("a new IP Address does not connect", opened(), 0)
T.eq("status unchanged after an IP Address change", Properties["Connection Status"], drivercentral.UNLICENSED_STATUS)

T.capture(function()
  Properties["Password"] = "pw"
  OnPropertyChanged("Password")
end)
T.eq("a new password does not connect", opened(), 0)

T.capture(function()
  ExecuteCommand("Refresh_Device", {})
end)
T.eq("Refresh Device does not connect", opened(), 0)
T.eq("status unchanged after Refresh Device", Properties["Connection Status"], drivercentral.UNLICENSED_STATUS)

T.capture(function()
  ExecuteCommand("Find_and_Add_Shellys", {})
end)
T.eq("no search, at start or from Find and Add Shellys", searches, 0)
T.eq("nothing added", ShimPendingAdds(), 0)

T.finish()
