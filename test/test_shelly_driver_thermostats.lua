-- Tests for drivers/shelly/driver.lua's thermostats wiring: a thermostat connection per BLU TRV on a BLU Gateway on
-- sync, its BTHome device left out of the BLU devices, the device's reports and a lost connection told to it, a
-- Shelly Thermostat's commands sent through BluTrv.Call and a refusal told back, the thermostat setup that runs when
-- the valves are first known and on Set Up Connected Devices, and both kept through a driver update and a restart.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_thermostats.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local S = require("shelly_fixtures")
local JSON = require("JSON")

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
local function socket()
  return sockets[#sockets]
end

local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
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

-- Companion setups asked for, answered with `result`.
local setups = {}
local result = { kept = 0, rebound = 0, spares = 0, added = 1, unwanted = 0, failed = 0, missing = {} }
function C4:GetDeviceDisplayName()
  return "Kitchen Shelly"
end

local driver = S.driver("shelly", function()
  package.loaded["drivers-common-public.module.websocket"] = {
    new = function(_, url)
      local s = setmetatable({ url = url, sent = {}, buf = "" }, FakeSocket)
      sockets[#sockets + 1] = s
      return s
    end,
  }
  -- No UDP, so a search for Shellys never reaches the network.
  require("shelly.discovery").openUdp = function()
    return nil
  end
  require("lib.companions").setup = function(_, needs, options)
    setups[#setups + 1] = { needs = needs, options = options }
    return require("deferred").new():resolve(result)
  end
end)
local bindings = require("lib.bindings")
local deferred = require("deferred")
local companions = require("lib.companions")

local ok, err = T.capture(driver.start)
T.truthy("loads and starts", ok, err)

local function trvStatus(over)
  local status = {
    id = 200,
    target_C = 21,
    current_C = 24.7,
    pos = 0,
    errors = {},
    rssi = -41,
    battery = 100,
    packet_id = 64,
    rsv = 19,
  }
  for k, v in pairs(over or {}) do
    status[k] = v
  end
  return status
end

local ADDR = "28:68:47:f0:2a:b9"
local config = {
  ble = {},
  bthome = {},
  ["bthomedevice:200"] = { id = 200, addr = ADDR },
  ["bthomesensor:201"] = { id = 201, addr = ADDR, obj_id = 69, idx = 0 },
  ["bthomesensor:202"] = { id = 202, addr = ADDR, obj_id = 69, idx = 1 },
  ["blutrv:200"] = { id = 200, addr = ADDR, name = "Den Radiator", trv = "bthomedevice:200" },
  sys = {},
}
local s = socket()
s.established(s)
s:reply({ id = "shellyblugwg3-02000000a00d", mac = "02000000A00D", gen = 3, app = "BluGwG3", ver = "1.6.0" })
s:reply(config)
s:reply({
  ["bthomedevice:200"] = { id = 200, rssi = -41, battery = 100, packet_id = 64 },
  ["bthomesensor:201"] = { id = 201, value = 21 },
  ["bthomesensor:202"] = { id = 202, value = 24.7 },
  ["blutrv:200"] = trvStatus(),
})

local function told(binding)
  for i = #proxied, 1, -1 do
    if proxied[i].id == binding.bindingId then
      local p = proxied[i]
      return p.command, p.params.state and DeserializeSafe(p.params.state), p.params
    end
  end
end

local function configChanged(rev)
  s.message(
    s,
    '{"src":"dev","method":"NotifyEvent","params":{"ts":2,"events":[{"component":"sys","event":"config_changed","restart_required":false,"ts":2,"cfg_rev":'
      .. rev
      .. "}]}}"
  )
end

T.section("connections")
local den = bindings:getDynamicBinding("thermostat", "blutrv:200")
T.truthy("a thermostat connection for the valve", den)
T.eq("named as the gateway names it", den and den.displayName, "Den Radiator")
local command, state = told(den)
T.eq("its state told on sync", command, "UPDATE_STATE")
T.eq("with the valve's target", state.targetC, 21)
T.eq("the valve's BTHome device is no BLU device", next(bindings:getDynamicBindings("blu")), nil)

T.section("thermostat setup")
T.eq("runs once the valves are known", #setups, 1)
T.eq("a Shelly Thermostat for the valve", #setups[1].needs, 1)
T.eq("from the Shelly Thermostat driver", setups[1].needs[1].file, "shelly_thermostat.c4z")
T.eq("named as this driver, its one valve", setups[1].needs[1].name, "Kitchen Shelly")
T.eq("taking a Shelly Thermostat left in this room", setups[1].options.spares, "room")
ExecuteCommand("Refresh_Device", {})
s:reply(config)
s:reply({ ["blutrv:200"] = trvStatus(), ["bthomesensor:202"] = { id = 202, value = 24.7 } })
T.eq("not again while the valves stay the same", #setups, 1)
ExecuteCommand("Set Up Connected Devices", {})
T.eq("Set Up Connected Devices runs it on asking", #setups, 2)

T.section("reports and commands")
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"blutrv:200":{"target_C":22.5,"pos":35}}}')
local params
command, state, params = told(den)
T.eq("a report reaches the thermostat", command .. " " .. params.change, "UPDATE_STATE report")
T.eq("with the merged status", state.targetC .. " " .. state.valve .. " " .. state.currentC, "22.5 35 24.7")
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 20, id = 4 }) })
T.eq("a target goes to the valve through the gateway", s.sent[#s.sent].method, "BluTrv.Call")
T.eq("as TRV.SetTarget", s.sent[#s.sent].params, {
  id = 200,
  method = "TRV.SetTarget",
  params = { id = 0, target_C = 20 },
})
s.message(
  s,
  JSON:encode({ id = s.sent[#s.sent].id, src = "dev", error = { code = -1, message = "Deadline exceeded" } })
)
command, state, params = told(den)
T.eq("a refusal is told to the thermostat", command .. " " .. params.change, "UPDATE_STATE answer")
T.eq("naming the refused command", params.refused, 4)
ReceivedFromProxy(den.bindingId, "REFRESH_STATE", {})
T.eq("a read reads the valve", s.sent[#s.sent].method, "BluTrv.GetStatus")
s:reply(trvStatus({ target_C = 19 }))
command, state, params = told(den)
T.eq("and is answered with what it finds", params.change .. " " .. state.targetC, "answer 19")

T.section("a new room temperature")
-- As a BLU Gateway Gen3 tells it: on the valve's own sensor, and not in the valve's next reports.
local function notified(json)
  s.message(s, '{"src":"dev","method":"NotifyStatus","params":' .. json .. "}")
end
local sent = #s.sent
notified('{"bthomesensor:202":{"last_updated_ts":1797373927,"value":24.0}}')
command, state, params = told(den)
T.eq("is told as a report", params.change .. " " .. state.currentC, "report 24")
T.eq("with nothing read", #s.sent, sent)
ReceivedFromProxy(den.bindingId, "REFRESH_STATE", {})
s:reply(trvStatus({ target_C = 19, current_C = 22.5 }))
command, state = told(den)
T.eq("which the gateway's own status of the valve, hours old, leaves as it is", state.currentC, 24)
notified('{"bthomedevice:200":{"last_updated_ts":1797373927,"packet_id":218,"rssi":-43}}')
notified('{"blutrv:200":{"last_updated_ts":1797373927,"packet_id":218,"rssi":-43}}')
command, state = told(den)
T.eq("which the valve's next report leaves as it is", state.currentC, 24)
notified('{"blutrv:200":{"target_C":19.5}}')
command, state = told(den)
T.eq("a new target as well", state.currentC .. " " .. state.targetC, "24 19.5")

T.section("a valve the gateway no longer has")
configChanged(7)
config["blutrv:200"] = nil
s:reply(config)
T.eq("its connection goes", bindings:getDynamicBinding("thermostat", "blutrv:200"), nil)
T.truthy("and its BTHome device is a BLU device again", next(bindings:getDynamicBindings("blu")))

config["blutrv:200"] = { id = 200, addr = ADDR, trv = "bthomedevice:200" }
configChanged(8)
s:reply(config)
T.truthy("a valve paired again is back", bindings:getDynamicBinding("thermostat", "blutrv:200"))

T.section("a valve that goes and comes back while another setup runs")
local pending
function companions:setup(needs, options)
  setups[#setups + 1] = { needs = needs, options = options }
  self.running = true
  pending = deferred.new()
  return pending
end
local before = #setups
configChanged(9)
config["blutrv:200"] = nil
s:reply(config)
T.eq("its BTHome device, a BLU device again, is set up", #setups, before + 1)
T.eq("with the Shelly BLU driver", setups[before + 1].needs[1].file, "shelly_blu.c4z")
config["blutrv:200"] = { id = 200, addr = ADDR, trv = "bthomedevice:200" }
configChanged(10)
s:reply(config)
T.eq("nothing else starts meanwhile", #setups, before + 1)
local files = {}
repeat
  local count = #setups
  companions.running = false
  pending:resolve(result)
  if #setups > count then
    files[#files + 1] = setups[#setups].needs[1] and setups[#setups].needs[1].file
  end
until #setups == count
T.contains(
  "once it ends, the thermostats are set up again, the valve's binding having gone",
  table.concat(files, " "),
  "shelly_thermostat.c4z"
)

T.section("a valve that goes and comes back while its own setup runs")
ExecuteCommand("Set Up Connected Devices", {})
before = #setups
T.eq("a thermostat setup starts", setups[before].needs[1].file, "shelly_thermostat.c4z")
configChanged(11)
config["blutrv:200"] = nil
s:reply(config)
config["blutrv:200"] = { id = 200, addr = ADDR, trv = "bthomedevice:200" }
configChanged(12)
s:reply(config)
T.eq("nothing else starts meanwhile", #setups, before)
files = {}
repeat
  local count = #setups
  companions.running = false
  pending:resolve(result)
  if #setups > count then
    files[#files + 1] = setups[#setups].needs[1] and setups[#setups].needs[1].file
  end
until #setups == count
T.contains(
  "once it ends, the thermostats are set up again for the valve's new connection",
  table.concat(files, " "),
  "shelly_thermostat.c4z"
)

T.section("a lost connection")
den = bindings:getDynamicBinding("thermostat", "blutrv:200")
proxied = {}
s.closedByRemote(s)
T.eq("the thermostat is told", told(den), "UPDATE_DISCONNECT")

for _, how in ipairs(S.STOPS) do
  T.section("a driver " .. how)
  driver.stop(how)
  T.truthy("loads again", T.capture(driver.start))
  T.eq("takes its Shelly Thermostat's commands before the gateway is reached", type(RFP[den.bindingId]), "function")
  before = #setups
  s = socket()
  s.established(s)
  s:reply({ id = "shellyblugwg3-02000000a00d", mac = "02000000A00D", gen = 3, app = "BluGwG3", ver = "1.6.0" })
  s:reply(config)
  s:reply({ ["blutrv:200"] = trvStatus({ target_C = 18 }) })
  command, state = told(den)
  T.eq("which is told the valve's state once it is", command .. " " .. state.targetC, "UPDATE_STATE 18")
  T.eq("and no setup runs again", #setups, before)
end

T.finish()
