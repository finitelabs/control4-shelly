-- Tests for drivers/shelly/driver.lua's outputs and inputs wiring: connections built on
-- sync, notifications and events routed to them, the output commands, and a settings
-- change read again.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_relays.lua

local T = require("testlib")
require("c4_local")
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
end)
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

local bindings = require("lib.bindings")

local ok, err = T.capture(driver.start)
T.truthy("loads and starts", ok, err)
T.eq("power levels hidden from the start", attribs["Output 1 In Use Level"], 1)

local config = {
  ["switch:0"] = { id = 0, in_mode = "follow" },
  ["switch:1"] = { id = 1, in_mode = "follow" },
  ["input:0"] = { id = 0, type = "button" },
  ["input:1"] = { id = 1, type = "switch" },
  sys = {},
}
local INFO = { id = "shellypro2pm-020000000001", mac = "020000000001", gen = 2, app = "Pro2PM", ver = "1.4.4" }
-- Output 1 meters power as the mock's switch does; output 2 doesn't, as one whose profile says "pm": false.
local STATUS = {
  ["switch:0"] = { id = 0, output = false, apower = 0.0, voltage = 120.0, current = 0.0, aenergy = { total = 0.0 } },
  ["switch:1"] = { id = 1, output = true },
  ["input:0"] = { id = 0 },
  ["input:1"] = { id = 1, state = false },
}
local s = socket()
s.established(s)
s:reply(INFO)
s:reply(config)
s:reply(STATUS)

T.section("connections")
local relay0 = bindings:getDynamicBinding("relay", "switch:0")
local relay1 = bindings:getDynamicBinding("relay", "switch:1")
local link = bindings:getDynamicBinding("button", "input:0")
local contact = bindings:getDynamicBinding("contact", "input:1")
T.truthy("a relay per output", relay0 and relay1)
T.truthy("a button link and a contact", link and contact)
T.eq("states shown on sync", lastTo(relay1.bindingId), "STATE_CLOSED")
T.eq("variable set on sync", Variables["Output 2 State"], "1")

local light0 = bindings:getDynamicBinding("output_light", "switch:0")
T.eq("and each output's light is told its state", light0 and lastTo(light0.bindingId), "UPDATE_STATE")
T.eq("while no Shelly Light is added for one", bindings:getDynamicBinding("light", "switch:0"), nil)

T.section("notifications")
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"id":0,"output":true}}}')
T.eq("an output's status reaches its relay", lastTo(relay0.bindingId), "CLOSED")
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"input:1":{"id":1,"state":true}}}')
T.eq("an input's status reaches its contact", lastTo(contact.bindingId), "CLOSED")
s.message(
  s,
  '{"src":"dev","method":"NotifyEvent","params":{"ts":1,"events":[{"component":"input:0","id":0,"event":"btn_down","ts":1}]}}'
)
T.eq("a button event reaches its link", lastTo(link.bindingId), "DO_PUSH")

T.section("a press while the Shelly is read again after a drop")
s.offline(s)
T.eq("the drop reaches an output's light", lastTo(light0.bindingId), "UPDATE_DISCONNECT")
ShimFireTimers("ShellyReconnect")
s = socket()
s.established(s)
s:reply(INFO)
proxied = {}
s.message(
  s,
  '{"src":"dev","method":"NotifyEvent","params":{"ts":1,"events":[{"component":"input:0","id":0,"event":"btn_down","ts":1}]}}'
)
T.eq("still reaches its link", lastTo(link.bindingId), "DO_PUSH")
s:reply(config)
s:reply(STATUS)

T.section("power")
T.eq("a metering output's power on sync", tonumber(Variables["Output 1 Power"]), 0)
T.eq("none for one that doesn't meter", Variables["Output 2 Power"], nil)
T.eq("its levels shown", attribs["Output 1 In Use Level"], 0)
T.eq("the other's hidden", attribs["Output 2 In Use Level"], 1)
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"id":0,"apower":42.06}}}')
T.eq("a pushed power reaches its variable", Variables["Output 1 Power"], "42.1")
local idle = Select(require("lib.events"):getEvents(), "power", "switch:0:idle", "eventId")
Properties["Output 1 In Use Level"] = "100"
OnPropertyChanged("Output 1 In Use Level")
Properties["Output 1 Idle Level"] = "10"
OnPropertyChanged("Output 1 Idle Level")
local inUse = Select(require("lib.events"):getEvents(), "power", "switch:0:in_use", "eventId")
local firedBefore = #fired
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"id":0,"apower":500}}}')
T.truthy(
  "a level change decides from the last reading, so rising above it fires In Use",
  inUse and #fired == firedBefore + 1 and fired[#fired] == inUse
)
firedBefore = #fired
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"id":0,"apower":5}}}')
T.truthy("dropping below the Idle level fires Idle", idle and #fired == firedBefore + 1 and fired[#fired] == idle)

T.section("commands")
local before = #s.sent
ExecuteCommand("Turn_Output_On_For", { Output = "Output 2", Seconds = "30" })
local last = s.sent[#s.sent]
T.eq("Turn Output On For sends Switch.Set", #s.sent == before + 1 and last.method, "Switch.Set")
T.truthy(
  "for output 2, on, back in 30 s",
  last.params.id == 1 and last.params.on == true and last.params.toggle_after == 30
)
ExecuteCommand("Turn_Output_Off", { Output = "Output 1" })
last = s.sent[#s.sent]
T.truthy(
  "Turn Output Off sends off for output 1",
  last.method == "Switch.Set" and last.params.id == 0 and last.params.on == false
)
T.eq("shown at once", lastTo(relay0.bindingId), "OPENED")
s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"switch:0":{"id":0,"output":false}}}')
ExecuteCommand("Toggle_Output", { Output = "Output 1" })
T.eq("Toggle Output sends Switch.Toggle", s.sent[#s.sent].method, "Switch.Toggle")
before = #s.sent
ExecuteCommand("Turn_Output_On", { Output = "Output 4" })
T.eq("an output it lacks sends nothing", #s.sent, before)
RFP[relay0.bindingId](relay0.bindingId, "ON", {})
T.eq("a relay command goes to the device", s.sent[#s.sent].method, "Switch.Set")

T.section("the output commands' Output list")
local function outputList(command)
  return table.concat(GetCommandParamList(command, "Output"), ",")
end
local function configChanged(rev)
  s.message(
    s,
    '{"src":"dev","method":"NotifyEvent","params":{"ts":'
      .. rev
      .. ',"events":[{"component":"sys","event":"config_changed","restart_required":false,"ts":'
      .. rev
      .. ',"cfg_rev":'
      .. rev
      .. "}]}}"
  )
  s:reply(config)
end
T.eq("lists each output by its number", outputList("Turn Output On"), "Output 1,Output 2")
T.eq("for every output command", outputList("Turn Output On For"), "Output 1,Output 2")
config["switch:1"].name = "Pump"
configChanged(3)
T.eq("an output's name shows after its number", outputList("Toggle Output"), "Output 1,Output 2 (Pump)")
ExecuteCommand("Turn_Output_Off", { Output = "Output 2 (Pump)" })
last = s.sent[#s.sent]
T.truthy("a listed output is switched", last.method == "Switch.Set" and last.params.id == 1 and last.params.on == false)
config["switch:1"].name = "Well"
configChanged(4)
T.eq("a rename shows in the list", outputList("Turn Output Off"), "Output 1,Output 2 (Well)")
ExecuteCommand("Turn_Output_On", { Output = "Output 2 (Pump)" })
last = s.sent[#s.sent]
T.truthy(
  "and the output picked before it still switches by its number",
  last.method == "Switch.Set" and last.params.id == 1 and last.params.on == true
)
before = #s.sent
ExecuteCommand("Turn_Output_On", { Output = "Output 3 (Fan)" })
T.eq("an output it lacks sends nothing", #s.sent, before)
T.eq(
  "a switch lists only its own actions, no sensor's",
  table.concat(GetCommandParamList("Execute Action", "Action"), ","),
  "Restart Device,Reset Energy"
)
config["switch:1"].name = nil

T.section("resetting the energy")
before = #s.sent
ExecuteCommand("Execute Action", { Action = "Reset Energy" })
local resets = {}
for i = before + 1, #s.sent do
  resets[#resets + 1] = s.sent[i]
end
T.truthy("asks for something", #resets > 0)
for _, sent in ipairs(resets) do
  T.eq("only output energy counters", sent.method, "Switch.ResetCounters")
  T.truthy(
    "naming the energy, so the on time and switch count stay",
    sent.params.type and sent.params.type[1] == "aenergy"
  )
end
before = #s.sent
for i, sent in ipairs(resets) do
  T.eq("nothing is read until all are answered", #s.sent, before)
  s.message(s, JSON:encode({ id = sent.id, src = "dev", result = { aenergy = { total = 5 } } }))
  if i == #resets then
    T.truthy("then the Shelly is read again", #s.sent > before)
  end
end

T.section("config changed")
s.message(
  s,
  '{"src":"dev","method":"NotifyEvent","params":{"ts":2,"events":[{"component":"sys","event":"config_changed","restart_required":false,"ts":2,"cfg_rev":7}]}}'
)
T.eq("a settings change reads the settings again", s.sent[#s.sent].method, "Shelly.GetConfig")
config["switch:1"] = nil
config["input:0"].type = "switch"
config["input:2"] = { id = 2, type = "button" }
s:reply(config)
T.eq("an output the device dropped loses its relay", bindings:getDynamicBinding("relay", "switch:1"), nil)
T.eq("a button turned switch loses its link", bindings:getDynamicBinding("button", "input:0"), nil)
T.truthy("and gets a contact", bindings:getDynamicBinding("contact", "input:0"))
T.eq("the kept relay keeps its id", bindings:getDynamicBinding("relay", "switch:0").bindingId, relay0.bindingId)

T.section("offline")
local held = bindings:getDynamicBinding("button", "input:2")
s.message(
  s,
  '{"src":"dev","method":"NotifyEvent","params":{"ts":3,"events":[{"component":"input:2","id":2,"event":"btn_down","ts":3}]}}'
)
T.eq("a button held as the connection drops", lastTo(held.bindingId), "DO_PUSH")
s.offline(s)
T.eq("is let go", lastTo(held.bindingId), "DO_RELEASE")
before = #s.sent
local shown = lastTo(relay0.bindingId)
local firedBefore = #fired
local proxyBefore = #proxied
RFP[relay0.bindingId](relay0.bindingId, "TOGGLE", {})
T.eq("nothing is sent while offline", #s.sent, before)
T.eq("nothing is shown on the relay", #proxied, proxyBefore)
T.eq("the relay keeps its state", lastTo(relay0.bindingId), shown)
T.eq("and no event fires", #fired, firedBefore)

for _, how in ipairs(S.STOPS) do
  T.section("a driver " .. how)
  local onEventId = Select(require("lib.events"):getEvents(), "relay", "switch:0:on", "eventId")
  local had = S.declared()
  T.truthy("with a relay and its variables to keep", had.connections[relay0.bindingId] and next(had.variables))
  driver.stop(how)
  T.truthy("loads again", T.capture(driver.init))
  T.eq("gives Director its connections before the device is reached", S.declared().connections, had.connections)
  T.eq("and its variables, under the ids programming uses", S.declared().variables, had.variables)
  T.eq("a saved relay takes commands before the device is reached", type(RFP[relay0.bindingId]), "function")
  ShimLateInit()
  T.truthy("its saved events are declared again", onEventId and ShimEvents()[onEventId])
  T.eq("every one, under its id", S.declared().events, had.events)
end

T.finish()
