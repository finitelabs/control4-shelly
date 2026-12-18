-- Tests for drivers/shelly/driver.lua's lights wiring: a light connection per light on sync, the device's
-- reports and a lost connection told to it, a Shelly Light's SET sent to the device, and the light setup that runs
-- when the device's lights are first known or change, and on Set Up Connected Devices.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_lights.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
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
local attribs = {}
function C4:SetPropertyAttribs(name, attrib)
  attribs[name] = attrib
end
local lists = {}
function C4:UpdatePropertyList(name, value)
  lists[name] = value
end
function C4:UpdateProperty(name, value)
  Properties[name] = value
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
local deferred = require("deferred")
local companions = require("lib.companions")

-- Light setups asked for, answered with `result`.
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
    companions:markDone(keys)
  end
end

function companions:setup(needs, options)
  setups[#setups + 1] = { needs = needs, options = options }
  record(needs)
  return deferred.new():resolve(result)
end
function C4:GetDeviceDisplayName()
  return "Kitchen Shelly"
end

-- Found at start: another Shelly, to pick from Device.
require("shelly.discovery").search = function()
  return deferred.new():resolve({
    {
      key = "02000000a020",
      id = "shellydimmerg4us-02000000a020",
      mac = "02000000a020",
      ip = "192.0.2.20",
      port = 80,
      gen = 4,
      app = "DimmerG4US",
    },
  })
end

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)

local config = {
  ["light:0"] = { id = 0 },
  ["input:0"] = { id = 0, type = "button" },
  sys = {},
}
local s = socket()
s.established(s)
s:reply({ id = "shellydimmerg4us-02000000a002", mac = "02000000A002", gen = 4, app = "DimmerG4US", ver = "1.6.0" })
s:reply(config)
s:reply({
  ["light:0"] = { id = 0, output = true, brightness = 40 },
  ["input:0"] = { id = 0 },
})

T.section("connections")
local light0 = bindings:getDynamicBinding("light", "light:0")
T.truthy("a light connection for the dimmer", light0)
T.eq("named Light 1", light0 and light0.displayName, "Light 1")
T.eq("its state told on sync", lastTo(light0.bindingId), "UPDATE_STATE")

T.section("light setup")
T.eq("runs once the lights are known", #setups, 1)
T.eq("for the one light, named as this driver", setups[1].needs[1].name, "Kitchen Shelly")
T.eq("taking a Shelly Light left in this room", setups[1].options.spares, "room")
ExecuteCommand("Refresh_Device", {})
s:reply(config)
s:reply({ ["light:0"] = { id = 0, output = true, brightness = 40 }, ["input:0"] = { id = 0 } })
T.eq("not again while the lights stay the same", #setups, 1)

T.section("reports and commands")
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"light:0":{"id":0,"brightness":75}}}')
local last = proxied[#proxied]
T.eq("a report reaches the light", last.id == light0.bindingId and last.command, "UPDATE_STATE")
T.eq("with the merged status", DeserializeSafe(last.params.state).brightness, 75)
ReceivedFromProxy(light0.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ on = true, brightness = 20 }) })
T.eq("a SET goes to the device as Light.Set", s.sent[#s.sent].method, "Light.Set")
T.eq("for its component", s.sent[#s.sent].params, { id = 0, on = true, brightness = 20, transition_duration = 0 })

T.section("a profile change")
result = { kept = 1, rebound = 0, spares = 0, added = 0, unwanted = 0, failed = 1, missing = {} }
s.message(
  s,
  '{"src":"dev","method":"NotifyEvent","params":{"ts":2,"events":[{"component":"sys","event":"config_changed","restart_required":false,"ts":2,"cfg_rev":7}]}}'
)
config["light:1"] = { id = 1 }
s:reply(config)
T.eq("new lights run the setup again", #setups, 2)
T.eq("for the new one alone", #setups[2].needs, 1)
T.eq("named after this driver and the light", setups[2].needs[1].name, "Kitchen Shelly Light 2")
ExecuteCommand("Refresh_Device", {})
s:reply(config)
s:reply({ ["light:0"] = { id = 0, output = true }, ["light:1"] = { id = 1, output = false } })
T.eq("a setup that failed for one runs at the next sync", #setups, 3)
result = { kept = 2, rebound = 0, spares = 0, added = 0, unwanted = 0, failed = 0, missing = {} }
ExecuteCommand("Set_Up_Connected_Devices", {})
T.eq("Set Up Connected Devices runs it on asking", #setups, 4)
T.eq("for both", #setups[4].needs, 2)

T.section("lights that change while a setup runs")
local pending
function companions:setup(needs, options)
  setups[#setups + 1] = { needs = needs, options = options }
  record(needs)
  self.running = true
  pending = deferred.new()
  return pending
end
ExecuteCommand("Set_Up_Connected_Devices", {})
T.eq("a setup starts", #setups, 5)
s.message(
  s,
  '{"src":"dev","method":"NotifyEvent","params":{"ts":3,"events":[{"component":"sys","event":"config_changed","restart_required":false,"ts":3,"cfg_rev":8}]}}'
)
config["light:2"] = { id = 2 }
s:reply(config)
T.eq("the new light waits for the running setup", #setups, 5)
companions.running = false
pending:resolve(result)
T.eq("which then runs again for it", #setups, 6)
T.eq("alone", #setups[6].needs, 1)
companions.running = false
pending:resolve(result)

T.section("a light that goes and comes back while the light setup runs")
ExecuteCommand("Set_Up_Connected_Devices", {})
local before = #setups
for rev, light in ipairs({ false, { id = 2 } }) do
  s.message(
    s,
    '{"src":"dev","method":"NotifyEvent","params":{"ts":4,"events":[{"component":"sys","event":"config_changed","restart_required":false,"ts":4,"cfg_rev":'
      .. 8 + rev
      .. "}]}}"
  )
  config["light:2"] = light or nil
  s:reply(config)
  T.eq(
    "its connection " .. (light and "is back" or "goes"),
    bindings:getDynamicBinding("light", "light:2") ~= nil,
    light ~= false
  )
end
T.eq("nothing else starts meanwhile", #setups, before)
companions.running = false
pending:resolve(result)
T.eq("once it ends, the lights are set up again for its new connection", #setups, before + 1)
local needs = Select(setups, before + 1, "needs") or {}
T.eq("for it alone", #needs .. " " .. tostring(Select(needs, 1, "key")), "1 light:2")
companions.running = false
pending:resolve(result)
T.eq("and once only", #setups, before + 1)

T.section("a companion's file that can't be put on the controller")
do
  local log = require("lib.logging")
  log:setLogMode("Off")
  local _, _, said = T.capture(function()
    ExecuteCommand("Set_Up_Connected_Devices", {})
    companions.running = false
    pending:resolve({
      kept = 0,
      rebound = 0,
      spares = 0,
      added = 0,
      unwanted = 0,
      failed = 0,
      missing = { "shelly_light.c4z" },
    })
  end)
  log:setLogMode("Print")
  T.contains("is named with Log Mode off", said, "Could not put shelly_light.c4z on the controller, so no light was")
  T.contains("with what to do", said, "install it from the download, then run Set Up Connected Devices")
end

T.section("buttons detached from the lights")
local function configChanged(rev)
  s.message(
    s,
    '{"src":"dev","method":"NotifyEvent","params":{"ts":'
      .. rev
      .. ',"events":[{"component":"light:0","event":"config_changed","restart_required":false,"ts":'
      .. rev
      .. ',"cfg_rev":'
      .. rev
      .. "}]}}"
  )
end
config["light:0"] = { id = 0, in_mode = "dim" }
config["light:1"] = { id = 1, in_mode = "detached" }
config["light:2"] = nil
configChanged(10)
s:reply(config)
T.truthy(
  "Device Specific Actions offers to detach a light its buttons dim",
  (lists["Device Specific Actions"] or ""):find("Detach Buttons from Lights", 1, true)
)
T.eq("with nothing to reattach yet", (lists["Device Specific Actions"] or ""):find("Reattach", 1, true), nil)
T.eq(
  "Device Specific Actions offers only the one that applies now",
  lists["Device Specific Actions"],
  "(Select),Restart Device,Detach Buttons from Lights"
)
T.eq(
  "while Execute Action lists both, so a reattach can be scheduled now",
  table.concat(GetCommandParamList("Execute Action", "Action"), ","),
  "Restart Device,Detach Buttons from Lights,Reattach Buttons to Lights"
)
local sentBefore = #s.sent
local _, _, idleOut = T.capture(function()
  ExecuteCommand("Execute Action", { Action = "Reattach Buttons to Lights" })
end)
T.eq("reattaching with nothing detached sends nothing", #s.sent, sentBefore)
T.contains("and says why", idleOut, "Not reattaching the buttons: the driver detached none")
Properties["Device Specific Actions"] = "Detach Buttons from Lights"
OnPropertyChanged("Device Specific Actions")
T.eq("picking it sets that light's input mode", s.sent[#s.sent].method, "Light.SetConfig")
T.eq("to detached", s.sent[#s.sent].params, { id = 0, config = { in_mode = "detached" } })
s:reply({ restart_required = false })
configChanged(11)
config["light:0"] = { id = 0, in_mode = "detached" }
s:reply(config)
T.eq("once detached, it isn't offered again", (lists["Device Specific Actions"] or ""):find("Detach", 1, true), nil)
T.eq(
  "while Execute Action still lists both",
  table.concat(GetCommandParamList("Execute Action", "Action"), ","),
  "Restart Device,Detach Buttons from Lights,Reattach Buttons to Lights"
)
sentBefore = #s.sent
_, _, idleOut = T.capture(function()
  ExecuteCommand("Execute Action", { Action = "Detach Buttons from Lights" })
end)
T.eq("detaching with nothing attached sends nothing", #s.sent, sentBefore)
T.contains("and says why", idleOut, "Not detaching the buttons: none are attached to a light")
T.truthy(
  "and it can be reattached",
  (lists["Device Specific Actions"] or ""):find("Reattach Buttons to Lights", 1, true)
)
ExecuteCommand("Execute Action", { Action = "Reattach Buttons to Lights" })
T.eq(
  "reattaching from programming puts back the mode it had",
  s.sent[#s.sent].params,
  { id = 0, config = { in_mode = "dim" } }
)
s:reply({ restart_required = false })
configChanged(12)
config["light:0"] = { id = 0, in_mode = "dim" }
s:reply(config)

T.section("a lost connection")
proxied = {}
s.closedByRemote(s)
T.eq("each light is told", lastTo(light0.bindingId), "UPDATE_DISCONNECT")

T.section("kept input modes and another Shelly")
--- Answer the newest socket's sync as a dimmer with this MAC, whose light has this input mode.
local function connect(mac, inMode)
  local n = socket()
  n.established(n)
  n:reply({ id = "shellydimmerg4us-" .. mac:lower(), mac = mac, gen = 4, app = "DimmerG4US", ver = "1.6.0" })
  n:reply({ ["light:0"] = { id = 0, in_mode = inMode }, ["input:0"] = { id = 0, type = "button" }, sys = {} })
  n:reply({ ["light:0"] = { id = 0, output = true, brightness = 40 }, ["input:0"] = { id = 0 } })
  return n
end
--- The device says its config changed, and answers the read that follows with this input mode.
local function changed(n, rev, inMode)
  n.message(
    n,
    '{"src":"dev","method":"NotifyEvent","params":{"ts":'
      .. rev
      .. ',"events":[{"component":"light:0","event":"config_changed","restart_required":false,"ts":'
      .. rev
      .. ',"cfg_rev":'
      .. rev
      .. "}]}}"
  )
  n:reply({ ["light:0"] = { id = 0, in_mode = inMode }, ["input:0"] = { id = 0, type = "button" }, sys = {} })
end
local function detach(n, rev)
  Properties["Device Specific Actions"] = "Detach Buttons from Lights"
  OnPropertyChanged("Device Specific Actions")
  n:reply({ restart_required = false })
  changed(n, rev, "detached")
end
local function offersReattach()
  return (lists["Device Specific Actions"] or ""):find("Reattach", 1, true) ~= nil
end

UpdateProperty("IP Address", "192.0.2.10")
OnPropertyChanged("IP Address")
local first = connect("02000000A002", "dim")
detach(first, 30)
T.eq("a light the driver detached can be reattached", offersReattach(), true)
UpdateProperty("IP Address", "192.0.2.11")
OnPropertyChanged("IP Address")
connect("02000000A002", "detached")
T.eq("a new address typed for the same Shelly keeps its mode", offersReattach(), true)
UpdateProperty("IP Address", "192.0.2.12")
OnPropertyChanged("IP Address")
local typed = connect("02000000A003", "detached")
T.eq("another Shelly at a typed address has none to reattach", offersReattach(), false)

changed(typed, 40, "dim")
detach(typed, 41)
T.eq("a mode kept again", offersReattach(), true)
local other
for item in (lists["Device"] or ""):gmatch("[^,]+") do
  if item:find("192.0.2.20", 1, true) then
    other = item
  end
end
T.truthy("another Shelly is listed in Device", other)
UpdateProperty("Device", other)
OnPropertyChanged("Device")
T.eq("picking it connects there", socket().url, "ws://192.0.2.20/rpc")
connect("02000000A020", "detached")
T.eq("and forgets the modes kept for the Shelly before", offersReattach(), false)

T.finish()
