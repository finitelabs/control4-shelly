-- Tests for drivers/shelly/driver.lua's energy meter wiring: a three-phase meter's variables built on sync, its pushed
-- status routed to them, and how often its readings are written to storage.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_meters.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local JSON = require("JSON")

-- No UDP, so a search for Shellys never reaches the network.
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

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.10"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)

local config = { ["em:0"] = { id = 0 }, ["emdata:0"] = { id = 0 }, sys = {} }
local phases = {}
for _, p in ipairs({ "a", "b", "c" }) do
  phases[p .. "_act_power"] = 100.0
  phases[p .. "_voltage"] = 230.0
  phases[p .. "_pf"] = 0.95
end
phases.id = 0
phases.total_act_power = 300.0
local s = socket()
s.established(s)
s:reply({ id = "shelly3emg3-02000000a004", mac = "02000000A004", gen = 3, app = "S3EMG3", ver = "1.6.0" })
s:reply(config)
s:reply({
  ["em:0"] = phases,
  ["emdata:0"] = { id = 0, total_act = 12000.0, total_act_ret = 0.0 },
  wifi = { rssi = -58 },
})

T.section("on sync")
T.eq("a phase's power", Variables["Meter Phase A Power"], "100")
T.eq("the total power", Variables["Meter Total Power"], "300")
T.eq("the total energy in kWh", Variables["Meter Total Energy"], "12")

T.section("notifications")
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"em:0":{"id":0,"total_act_power":450.5}}}')
T.eq("a pushed power reaches its variable", Variables["Meter Total Power"], "450.5")
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"emdata:0":{"id":0,"total_act":12500}}}')
T.eq("and pushed energy", Variables["Meter Total Energy"], "12.5")
T.eq("the fields a push leaves out keep their values", Variables["Meter Phase A Power"], "100")
local factor = Variables["Meter Phase A Power Factor"]
T.truthy("a phase's power factor is shown", factor)
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"em:0":{"a_pf":null}}}')
T.eq("a reading pushed as null keeps its variable as it was", Variables["Meter Phase A Power Factor"], factor)
T.eq("as the others are", Variables["Meter Phase A Power"], "100")
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"em:0":{"a_act_power":-0.04}}}')
T.eq("a small negative power shows as 0, not -0", Variables["Meter Phase A Power"], "0")

T.section("a power meter with no output")
do
  Properties["IP Address"] = "192.0.2.11"
  OnPropertyChanged("IP Address")
  local pm = socket()
  T.truthy("the driver connects to the new address", pm ~= s)
  pm.established(pm)
  pm:reply({ id = "shellypmminig3-02000000a00e", mac = "02000000A00E", gen = 3, app = "MiniPMG3", ver = "1.6.0" })
  pm:reply({ ["pm1:0"] = { id = 0, name = JSON.null }, sys = {} })
  pm:reply({
    ["pm1:0"] = {
      id = 0,
      voltage = 230.1,
      current = 4.35,
      apower = 1000.2,
      freq = 50.0,
      aenergy = { total = 12000.0, by_minute = { 0, 0, 0 }, minute_ts = 0 },
      ret_aenergy = { total = 0.0, by_minute = { 0, 0, 0 }, minute_ts = 0 },
    },
    sys = {},
  })
  T.eq("its power on sync", Variables["Channel 1 Power"], "1000.2")
  T.eq("its voltage", Variables["Channel 1 Voltage"], "230.1")
  T.eq("its energy in kWh", Variables["Channel 1 Energy"], "12")
  T.eq("the last device's meter goes", Variables["Meter Total Power"], nil)
  pm.message(pm, '{"src":"dev","method":"NotifyStatus","params":{"pm1:0":{"id":0,"apower":1500}}}')
  T.eq("a pushed power reaches its variable", Variables["Channel 1 Power"], "1500")
  pm.message(
    pm,
    '{"src":"dev","method":"NotifyStatus","params":{"pm1:0":{"id":0,"aenergy":{"total":12500.0,"by_minute":[0,0,0],"minute_ts":1}}}}'
  )
  T.eq("and pushed energy", Variables["Channel 1 Energy"], "12.5")
end

T.section("storage")
do
  local writes = {}
  local persistSetValue = C4.PersistSetValue
  function C4:PersistSetValue(key, value, encrypted)
    if key == "Values" then
      writes[#writes + 1] = value
    end
    return persistSetValue(self, key, value, encrypted)
  end
  local function stored(name)
    return Select(Deserialize(writes[#writes]), name, "value")
  end
  local function push(params)
    local s = socket()
    s.message(s, '{"src":"dev","method":"NotifyStatus","params":' .. params .. "}")
  end
  push('{"pm1:0":{"apower":530,"current":2.3,"voltage":231}}')
  T.eq("pushed readings show at once", Variables["Channel 1 Power"], "530")
  T.eq("but aren't written at each push", #writes, 0)
  push('{"wifi":{"rssi":-61}}')
  T.eq("anything but a meter's is written at once", #writes, 1)
  T.eq("with the readings waiting", stored("Channel 1 Power"), 530)
  push('{"pm1:0":{"apower":550}}')
  OnDriverDestroyed()
  T.eq("a driver stopping writes the one it has", stored("Channel 1 Power"), 550)
  C4.PersistSetValue = persistSetValue
end

T.finish()
