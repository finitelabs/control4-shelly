-- Tests for drivers/shelly/driver.lua's shades wiring: a shade connection per cover and per cover's slats on sync, the
-- device's reports and a lost connection told to them, a Shelly Shade's commands sent to the device and a refusal told
-- back, a Shelly Shade's Calibrate, and the shade setup that runs when the device's covers are first known or change,
-- after a running light setup, and on Set Up Connected Devices.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_shades.lua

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

--- Records the needs a setup was asked for as set up when `result` has none failed, as lib.companions does.
--- @param needs CompanionNeed[]
local function record(needs)
  if result.failed == 0 and #result.missing == 0 then
    local keys = {}
    for _, need in ipairs(needs) do
      keys[#keys + 1] = need.key
    end
    require("lib.companions"):markDone(keys)
  end
end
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
    record(needs)
    return require("deferred").new():resolve(result)
  end
end)
local bindings = require("lib.bindings")
local deferred = require("deferred")
local companions = require("lib.companions")

local ok, err = T.capture(driver.start)
T.truthy("loads and starts", ok, err)

local function coverStatus(id, over)
  local status = { id = id, source = "init", state = "stopped", current_pos = 40, pos_control = true }
  for k, v in pairs(over or {}) do
    status[k] = v
  end
  return status
end

local config = {
  ["cover:0"] = { id = 0, name = "Patio", slat = { enable = true } },
  ["input:0"] = { id = 0, type = "switch" },
  ["input:1"] = { id = 1, type = "switch" },
  sys = {},
}
local s = socket()
s.established(s)
s:reply({ id = "shelly2pmg4-02000000a00f", mac = "02000000A00F", gen = 4, app = "S2PMG4", ver = "1.6.0" })
s:reply(config)
s:reply({ ["cover:0"] = coverStatus(0, { slat_pos = 30 }), ["input:0"] = { id = 0 }, ["input:1"] = { id = 1 } })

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
local lift = bindings:getDynamicBinding("shade", "cover:0")
local tilt = bindings:getDynamicBinding("shade", "cover:0:tilt")
T.truthy("a shade connection for the cover", lift)
T.truthy("and one for its slats", tilt)
T.eq("named as the device names the cover", lift and lift.displayName, "Patio")
T.eq("and its tilt", tilt and tilt.displayName, "Patio Tilt")
local command, state = told(lift)
T.eq("its state told on sync", command, "UPDATE_STATE")
T.eq("at the cover's position", state.level, 40)

T.section("shade setup")
T.eq("runs once the shades are known", #setups, 1)
T.eq("a Shelly Shade for the lift and one for the tilt", #setups[1].needs, 2)
T.eq("named after this driver and each shade", setups[1].needs[2].name, "Kitchen Shelly Patio Tilt")
T.eq("from the Shelly Shade driver", setups[1].needs[1].file, "shelly_shade.c4z")
T.eq("taking a Shelly Shade left in this room", setups[1].options.spares, "room")
ExecuteCommand("Refresh_Device", {})
s:reply(config)
s:reply({ ["cover:0"] = coverStatus(0, { slat_pos = 30 }) })
T.eq("not again while the shades stay the same", #setups, 1)
ExecuteCommand("Set_Up_Connected_Devices", {})
T.eq("Set Up Connected Devices runs it on asking", #setups, 2)
T.eq("for the shades alone, with no lights here", setups[2].needs[1].file, "shelly_shade.c4z")

T.section("reports and commands")
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"cover:0":{"state":"opening","target_pos":90}}}')
local params
command, state, params = told(lift)
T.eq("a report reaches the shade", command .. " " .. params.change, "UPDATE_STATE report")
T.eq("with the merged status", state, { level = 40, target = 90, moving = "opening" })
ReceivedFromProxy(lift.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "go", level = 20, id = 4 }) })
T.eq("a level goes to the device as Cover.GoToPosition", s.sent[#s.sent].method, "Cover.GoToPosition")
T.eq("for its cover", s.sent[#s.sent].params, { id = 0, pos = 20 })
s.message(
  s,
  JSON:encode({ id = s.sent[#s.sent].id, src = "dev", error = { code = -109, message = "calibrate first" } })
)
command, state, params = told(lift)
T.eq("a refusal is told to the shade", command .. " " .. params.change, "UPDATE_STATE answer")
T.eq("naming the refused command", params.refused, 4)
ReceivedFromProxy(tilt.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "go", level = 60, id = 5 }) })
T.eq("a tilt goes to the slats", s.sent[#s.sent].params, { id = 0, slat_pos = 60 })
ReceivedFromProxy(lift.bindingId, "REFRESH_STATE", {})
T.eq("a read reads the cover", s.sent[#s.sent].method, "Cover.GetStatus")
s:reply(coverStatus(0, { current_pos = 55, slat_pos = 60 }))
command, state, params = told(lift)
T.eq("and is answered with what it finds", params.change .. " " .. state.level, "answer 55")
s.message(
  s,
  '{"src":"dev","method":"NotifyStatus","params":{"cover:0":{"apower":142.5,"aenergy":{"total":1500,"by_minute":[0,0,0]}}}}'
)
command, state = told(lift)
T.eq("a power report alone reaches the shade", { command, state.power, state.energy }, { "UPDATE_STATE", 142.5, 1.5 })

T.section("Calibrate")
ReceivedFromProxy(tilt.bindingId, "CALIBRATE", {})
T.eq("a Shelly Shade's Calibrate calibrates its cover", s.sent[#s.sent].method, "Cover.Calibrate")
T.eq("by its id", s.sent[#s.sent].params, { id = 0 })
s:reply(nil)

T.section("a setup that fails")
result = { kept = 1, rebound = 0, spares = 0, added = 0, unwanted = 0, failed = 1, missing = {} }
configChanged(7)
config["cover:1"] = { id = 1 }
s:reply(config)
T.eq("new covers run the setup again", #setups, 3)
T.eq("for the new shade alone", #setups[3].needs, 1)
T.eq("numbered after the first", setups[3].needs[1].name, "Kitchen Shelly Shade 2")
T.eq("and a failed one is not run again straight away", #setups, 3)
ExecuteCommand("Refresh_Device", {})
s:reply(config)
s:reply({ ["cover:0"] = coverStatus(0), ["cover:1"] = coverStatus(1) })
T.eq("but at the next sync", #setups, 4)
result = { kept = 3, rebound = 0, spares = 0, added = 0, unwanted = 0, failed = 0, missing = {} }
ExecuteCommand("Refresh_Device", {})
s:reply(config)
s:reply({ ["cover:0"] = coverStatus(0), ["cover:1"] = coverStatus(1) })
T.eq("until it succeeds", #setups, 5)
ExecuteCommand("Refresh_Device", {})
s:reply(config)
s:reply({ ["cover:0"] = coverStatus(0), ["cover:1"] = coverStatus(1) })
T.eq("after which it is done", #setups, 5)

T.section("lights and shades that change while a setup runs")
local pending
function companions:setup(needs, options)
  setups[#setups + 1] = { needs = needs, options = options }
  record(needs)
  self.running = true
  pending = deferred.new()
  return pending
end
ExecuteCommand("Set_Up_Connected_Devices", {})
T.eq("a setup starts", #setups, 6)
configChanged(8)
config["cover:2"] = { id = 2 }
config["light:0"] = { id = 0 }
s:reply(config)
T.eq("the new light and shade wait for it", #setups, 6)
companions.running = false
pending:resolve(result)
T.eq("then the lights are set up", #setups, 7)
T.eq("for the new light", setups[7].needs[1].file, "shelly_light.c4z")
companions.running = false
pending:resolve(result)
T.eq("then the shades, for the new shade", #setups, 8)
T.eq("alone", setups[8].needs[1].file .. " " .. #setups[8].needs, "shelly_shade.c4z 1")
companions.running = false
pending:resolve(result)
T.eq("and nothing is left to set up", #setups, 8)

T.section("a setup asked for while another runs")
local printed = {}
local realPrint = print
print = function(...)
  printed[#printed + 1] = table.concat({ ... }, " ")
  realPrint(...)
end
ExecuteCommand("Set_Up_Connected_Devices", {})
T.eq("the lights are set up first", #setups, 9)
T.eq("with the Shelly Light driver", setups[9].needs[1].file, "shelly_light.c4z")
ExecuteCommand("Set_Up_Connected_Devices", {})
print = realPrint
T.eq("asking again while it runs starts nothing", #setups, 9)
local said = table.concat(printed, "\n")
T.truthy(
  "saying the rest will follow",
  said:find("A setup is already running; the connected devices will follow", 1, true)
)
companions.running = false
pending:resolve(result)
T.eq("then the lights again, as asked", setups[10].needs[1].file, "shelly_light.c4z")
companions.running = false
pending:resolve(result)
T.eq("then the shades, though they haven't changed", #setups, 11)
T.eq("with the Shelly Shade driver", setups[11].needs[1].file, "shelly_shade.c4z")
companions.running = false
pending:resolve(result)
T.eq("and once only", #setups, 11)

T.section("slats on a cover that loses its calibration")
local tiltBefore = bindings:getDynamicBinding("shade", "cover:0:tilt")
T.truthy("the calibrated cover has its tilt", tiltBefore)
proxied = {}
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"cover:0":{"pos_control":false,"current_pos":null}}}')
T.eq("its tilt connection goes", bindings:getDynamicBinding("shade", "cover:0:tilt"), nil)
T.eq("after its Shelly Shade is told", tiltBefore and lastTo(tiltBefore.bindingId), "UPDATE_DISCONNECT")
T.truthy("the lift stays", bindings:getDynamicBinding("shade", "cover:0"))
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"cover:0":{"pos_control":true,"current_pos":0}}}')
tilt = bindings:getDynamicBinding("shade", "cover:0:tilt")
T.truthy("and comes back once it is calibrated", tilt)

T.section("a tilt that goes and comes back while a setup runs")
-- Let the setups the calibration change started run out first.
repeat
  local count = #setups
  companions.running = false
  pending:resolve(result)
until #setups == count
local before = #setups
ExecuteCommand("Set_Up_Connected_Devices", {})
T.eq("a light setup starts", #setups, before + 1)
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"cover:0":{"pos_control":false,"current_pos":null}}}')
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"cover:0":{"pos_control":true,"current_pos":0}}}')
T.truthy("the tilt is back", bindings:getDynamicBinding("shade", "cover:0:tilt"))
T.eq("nothing else starts meanwhile", #setups, before + 1)
companions.running = false
pending:resolve(result)
T.eq("once the light setup ends, the shades are set up again", #setups, before + 2)
T.eq("with the Shelly Shade driver", setups[before + 2].needs[1].file, "shelly_shade.c4z")
companions.running = false
pending:resolve(result)
T.eq("and once only", #setups, before + 2)
tilt = bindings:getDynamicBinding("shade", "cover:0:tilt")

T.section("a tilt that goes and comes back while the shade setup runs")
ExecuteCommand("Set_Up_Connected_Devices", {})
companions.running = false
pending:resolve(result)
before = #setups
T.eq("a shade setup starts after the lights'", setups[before].needs[1].file, "shelly_shade.c4z")
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"cover:0":{"pos_control":false,"current_pos":null}}}')
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"cover:0":{"pos_control":true,"current_pos":0}}}')
T.truthy("the tilt is back", bindings:getDynamicBinding("shade", "cover:0:tilt"))
T.eq("nothing else starts meanwhile", #setups, before)
companions.running = false
pending:resolve(result)
T.eq("once it ends, the shades are set up again for the tilt's new connection", #setups, before + 1)
local needs = Select(setups, before + 1, "needs") or {}
T.eq("with the Shelly Shade driver", Select(needs, 1, "file"), "shelly_shade.c4z")
T.eq("for the tilt alone", #needs .. " " .. tostring(Select(needs, 1, "key")), "1 cover:0:tilt")
companions.running = false
pending:resolve(result)
T.eq("and once only", #setups, before + 1)
tilt = bindings:getDynamicBinding("shade", "cover:0:tilt")

T.section("Set Up Connected Devices sets up every kind of part the Shelly has")
-- This Shelly has lights and shades; give it a BLU device and a valve as well, each marked set up already, so only
-- the action sets them up.
local persist = require("lib.persist")
persist:set("ShellyBluSetUp", "shelly_blu.c4z")
persist:set("ShellyThermostatsSetUp", "shelly_thermostat.c4z")
local standIns =
  { [require("shelly.blu")] = "shelly_blu.c4z", [require("shelly.thermostats")] = "shelly_thermostat.c4z" }
local kept = {}
for class, file in pairs(standIns) do
  kept[class] = { signature = class.signature, needs = class.needs }
  class.signature = function()
    return file
  end
  class.needs = function()
    return { { file = file, name = file } }
  end
end
before = #setups
ExecuteCommand("Set_Up_Connected_Devices", {})
repeat
  local count = #setups
  companions.running = false
  pending:resolve(result)
until #setups == count
local files = {}
for i = before + 1, #setups do
  files[#files + 1] = setups[i].needs[1].file
end
T.eq(
  "lights, shades, BLU devices and thermostats, in turn and once each",
  files,
  { "shelly_light.c4z", "shelly_shade.c4z", "shelly_blu.c4z", "shelly_thermostat.c4z" }
)
for class, methods in pairs(kept) do
  class.signature = methods.signature
  class.needs = methods.needs
end
persist:delete("ShellyBluSetUp")
persist:delete("ShellyThermostatsSetUp")

T.section("a lost connection")
proxied = {}
s.closedByRemote(s)
T.eq("each shade is told", told(lift) .. " " .. told(tilt), "UPDATE_DISCONNECT UPDATE_DISCONNECT")

for _, how in ipairs(S.STOPS) do
  T.section("a change told before the first full status, after a driver " .. how)
  local early = '{"src":"dev","method":"NotifyStatus","params":{"cover:0":{"aenergy":{"total":12.5}}}}'
  driver.stop(how)
  T.truthy("loads again", T.capture(driver.start))
  bindings = require("lib.bindings")
  T.eq(
    "takes its Shelly Shades' commands before the device is reached",
    { type(RFP[lift.bindingId]), type(RFP[tilt.bindingId]) },
    { "function", "function" }
  )
  proxied, before = {}, #setups
  s = socket()
  s.established(s)
  s:reply({ id = "shelly2pmg4-02000000a00f", mac = "02000000A00F", gen = 4, app = "S2PMG4", ver = "1.6.0" })
  s.message(s, early)
  T.truthy("the lift stays", bindings:getDynamicBinding("shade", "cover:0"))
  T.truthy("and the tilt", bindings:getDynamicBinding("shade", "cover:0:tilt"))
  s:reply(config)
  s.message(s, early)
  T.truthy("the tilt stays once the settings are read too", bindings:getDynamicBinding("shade", "cover:0:tilt"))
  T.eq("no shade is told it is offline", { lastTo(lift.bindingId), lastTo(tilt.bindingId) }, {})
  s:reply({
    ["cover:0"] = coverStatus(0, { slat_pos = 30 }),
    ["cover:1"] = coverStatus(1),
    ["cover:2"] = coverStatus(2),
    ["light:0"] = { id = 0, output = false, brightness = 50 },
  })
  T.eq("the full status is then told", select(2, told(lift)).level, 40)
  T.eq("and no setup runs again", #setups, before)
end

T.finish()
