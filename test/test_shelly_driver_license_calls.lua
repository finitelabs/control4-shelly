-- Tests for drivers/shelly/driver.lua's DriverCentral build: every call to the device passes one license check, so a
-- command is not sent once the license lapses, whichever part of the driver makes it.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_license_calls.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local cloud = require("dc_cloud")
cloud.answer = { AC = 1, AS = "License Activated" }
local JSON = require("JSON")

require("shelly.discovery").openUdp = function()
  return nil
end

-- A fake WebSocket in place of the module, so the test can answer as the device.
local sockets = {}
local FakeSocket = {}
FakeSocket.__index = FakeSocket
function FakeSocket:SetEstablishedFunction(f)
  self.established = f
end
function FakeSocket:SetProcessMessageFunction(f)
  self.message = f
end
function FakeSocket:SetOfflineFunction() end
function FakeSocket:SetClosedByRemoteFunction() end
function FakeSocket:Start() end
function FakeSocket:Send(text)
  self.sent[#self.sent + 1] = JSON:decode(text)
end
function FakeSocket:delete(onComplete)
  if onComplete then
    onComplete()
  end
end
function FakeSocket:reply(result)
  self.message(self, JSON:encode({ id = self.sent[#self.sent].id, src = "dev", result = result }))
end
package.loaded["drivers-common-public.module.websocket"] = {
  new = function(_, url)
    local s = setmetatable({ url = url, sent = {} }, FakeSocket)
    sockets[#sockets + 1] = s
    return s
  end,
}

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.10"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "drivercentral")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)

local s = sockets[#sockets]
s.established(s)
s:reply({ id = "shellyplus1-020000000001", mac = "020000000001", gen = 2, app = "Plus1", ver = "1.4.4" })
s:reply({ ["switch:0"] = { id = 0, in_mode = "follow" }, sys = {} })
s:reply({ ["switch:0"] = { id = 0, output = false } })
local relay = require("lib.bindings"):getDynamicBinding("relay", "switch:0")
T.truthy("a relay for the output", relay)

T.section("licensed")
RFP[relay.bindingId](relay.bindingId, "ON", {})
T.eq("a relay command goes to the device", s.sent[#s.sent].method, "Switch.Set")
s:reply({ was_on = false })

T.section("a call made after the license lapses")
-- As when some path leaves the device connected: the license is gone, and the gate has not closed the connection.
local drivercentral = require("lib.drivercentral")
drivercentral._licensed = false
local before = #s.sent
RFP[relay.bindingId](relay.bindingId, "OFF", {})
T.eq("is not sent to the device", #s.sent, before)
drivercentral._licensed = true
RFP[relay.bindingId](relay.bindingId, "OFF", {})
T.eq("and is again once the license is back", #s.sent, before + 1)

T.finish()
