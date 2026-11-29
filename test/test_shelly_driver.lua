-- Tests for drivers/shelly/driver.lua's wiring: it connects to the IP Address
-- at start, reports Connection Status, and keeps the password out of the log.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.10"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local updates = {}
function C4:UpdateProperty(name, value)
  Properties[name] = value
  updates[#updates + 1] = { name = name, value = value }
end

local function lastValue(name)
  for i = #updates, 1, -1 do
    if updates[i].name == name then
      return updates[i].value
    end
  end
end

local ok, err, output = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)

T.section("start")
T.truthy("loads and starts", ok, err)
T.eq("connecting at start", lastValue("Connection Status"), "Connecting")
local addresses = ShimNetworkBindings()
local found = false
for _, host in pairs(addresses) do
  found = found or host == "192.0.2.10"
end
T.truthy("opened a connection to the IP Address", found)

T.section("password")
local secret = "s3cret-pw"
local _, _, passwordOutput = T.capture(function()
  Properties["Password"] = secret
  OnPropertyChanged("Password")
end)
output = output .. passwordOutput
T.excludes("password never logged", output, secret)
T.contains("the change is traced masked", output, "OPC.Password('****')")
T.eq("a new password reconnects", lastValue("Connection Status"), "Connecting")

T.section("no address")
T.capture(function()
  Properties["IP Address"] = ""
  OnPropertyChanged("IP Address")
end)
T.eq("asks for the IP Address", lastValue("Connection Status"), "Set the IP Address")

T.finish()
