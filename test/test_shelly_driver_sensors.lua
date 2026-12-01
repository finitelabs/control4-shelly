-- Tests for drivers/shelly/driver.lua's sensors wiring: connections and variables built on sync, and a sensor's
-- pushed status and a battery report routed to them.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_sensors.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
require("shelly_quiet_http")
local JSON = require("JSON")

-- No UDP, so a search for Shellys never reaches the network; counted to see when one runs.
local udpOpened = 0
require("shelly.discovery").openUdp = function()
  udpOpened = udpOpened + 1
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
function FakeSocket:SetOfflineFunction(f)
  self.offline = f
end
function FakeSocket:SetClosedByRemoteFunction(f)
  self.closedByRemote = f
end
function FakeSocket:Start() end
function FakeSocket:Send(text)
  self.sent[#self.sent + 1] = JSON:decode(text)
end
function FakeSocket:delete(onComplete)
  self.deleted = true
  if onComplete then
    onComplete()
  end
end
function FakeSocket:reply(result)
  local last = self.sent[#self.sent]
  self.message(self, JSON:encode({ id = last.id, src = "dev", result = result }))
end
package.loaded["drivers-common-public.module.websocket"] = {
  new = function(_, url)
    local s = setmetatable({ url = url, sent = {}, buf = "" }, FakeSocket)
    sockets[#sockets + 1] = s
    return s
  end,
}
local function socket()
  return sockets[#sockets]
end

local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end
-- The H&T runs on batteries, so the driver listens for its webhooks.
function C4:CreateServer()
  return true
end
function C4:DestroyServer() end
function C4:GetControllerNetworkAddress()
  return "192.0.2.1"
end
local attribs = {}
function C4:SetPropertyAttribs(name, attrib)
  attribs[name] = attrib
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.10"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local proxied = {}
function C4:SendToProxy(idBinding, command, params, message)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params, message = message }
end
local function lastTo(id)
  for i = #proxied, 1, -1 do
    if proxied[i].id == id then
      return proxied[i].command
    end
  end
end

local bindings = require("lib.bindings")

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)
T.eq("power levels hidden from the start", attribs["Output 1 In Use Level"], 1)

local config = {
  ["temperature:0"] = { id = 0, report_thr_C = 0.5 },
  ["humidity:0"] = { id = 0, report_thr = 5.0 },
  ["flood:0"] = { id = 0, alarm_mode = "normal" },
  ["devicepower:0"] = { id = 0 },
  sys = {},
}
local s = socket()
s.established(s)
s:reply({ id = "shellyhtg3-02000000a006", mac = "02000000A006", gen = 3, app = "HTG3", ver = "1.6.0" })
s:reply(config)
s:reply({
  ["temperature:0"] = { id = 0, tC = 21.0, tF = 69.8 },
  ["humidity:0"] = { id = 0, rh = 45.0 },
  ["flood:0"] = { id = 0, alarm = false, mute = false },
  ["devicepower:0"] = { id = 0, battery = { V = 3.0, percent = 90 }, external = { present = false } },
  wifi = { rssi = -58 },
})

T.section("on sync")
local temperature = bindings:getDynamicBinding("measurement", "temperature:0")
local flood = bindings:getDynamicBinding("sensor", "flood:0")
T.truthy("a temperature connection", temperature)
T.truthy("a flood contact", flood)
T.eq("temperature variable", Variables["TEMPERATURE_C"], "21")
T.eq("humidity variable", Variables["HUMIDITY"], "45")
T.eq("battery variable", Variables["BATTERY"], "90")
T.eq("signal variable", Variables["SIGNAL"], "-58")
T.eq("the flood sensor's state", lastTo(flood.bindingId), "STATE_CLOSED")

T.section("notifications")
local detected = Select(require("lib.events"):getEvents(), "sensor", "flood:0:detected", "eventId")
local firedBefore = #fired
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"flood:0":{"id":0,"alarm":true}}}')
T.eq("water reaches the contact", lastTo(flood.bindingId), "OPENED")
T.truthy("and fires Flood Detected", detected and #fired == firedBefore + 1 and fired[#fired] == detected)
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"temperature:0":{"id":0,"tC":19.5,"tF":67.1}}}')
T.eq("a pushed temperature reaches its variable", Variables["TEMPERATURE_C"], "19.5")
T.eq("and its connection", lastTo(temperature.bindingId), "VALUE_CHANGED")
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"wifi":{"rssi":-71}}}')
T.eq("a pushed signal reaches its variable", Variables["SIGNAL"], "-71")

T.section("restart")
do
  RFP[temperature.bindingId] = nil
  ShimResetEvents()
  ShimRestartDirector()
  local restarted, restartErr = T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
    OnDriverInit()
  end)
  T.truthy("loads again", restarted, restartErr)
  T.eq(
    "a saved temperature connection answers before the device is reached",
    type(RFP[temperature.bindingId]),
    "function"
  )
end

T.finish()
