-- Tests for drivers/shelly/driver.lua's virtual components, smoke sensor and analog input wiring: the dynamic
-- components read after a sync, a variable set from programming sent to the device, a virtual button's presses and
-- its command, a component added on the device, the smoke alarm's mute command and an analog input's event.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_virtuals.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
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
--- Answer the newest request for a method.
function FakeSocket:answer(method, result)
  for i = #self.sent, 1, -1 do
    if self.sent[i].method == method then
      self.message(self, JSON:encode({ id = self.sent[i].id, src = "dev", result = result }))
      return self.sent[i]
    end
  end
  error("no request for " .. method)
end
function FakeSocket:notify(method, params)
  self.message(self, JSON:encode({ src = "dev", method = method, params = params }))
end
--- The requests for a method since the index given.
function FakeSocket:since(index, method)
  local out = {}
  for i = index + 1, #self.sent do
    if self.sent[i].method == method then
      out[#out + 1] = self.sent[i]
    end
  end
  return out
end
package.loaded["drivers-common-public.module.websocket"] = {
  new = function(_, url)
    local s = setmetatable({ url = url, sent = {}, buf = "" }, FakeSocket)
    sockets[#sockets + 1] = s
    return s
  end,
}

local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end
function C4:CreateServer()
  return true
end
function C4:DestroyServer() end
function C4:GetControllerNetworkAddress()
  return "192.0.2.1"
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.20"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local events = require("lib.events")
local function eventId(namespace, key)
  return Select(events:getEvents(), namespace, key, "eventId")
end

-- A virtual component's variable saved by an earlier run.
require("lib.values"):update("Virtual Heater", true, "BOOL", true)

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)

T.section("a saved virtual variable before the device is read")
Variables["Virtual Heater"] = "0"
OnVariableChanged("Virtual Heater")
T.eq("a write from programming goes back", Variables["Virtual Heater"], "1")

-- A powered Gen3 with an analog input, a smoke sensor and virtual components.
local s = sockets[#sockets]
s.established(s)
s:answer("Shelly.GetDeviceInfo", {
  id = "shelly1pmminig3-02000000a020",
  mac = "02000000A020",
  gen = 3,
  app = "Mini1PMG3",
  ver = "1.6.0",
})
s:answer("Shelly.GetConfig", {
  ["input:0"] = { id = 0, type = "analog", name = "Tank level" },
  ["smoke:0"] = { id = 0, name = nil },
  sys = {},
})
s:answer("Shelly.GetStatus", {
  ["input:0"] = { id = 0, percent = 40 },
  ["smoke:0"] = { id = 0, alarm = false, mute = false },
  wifi = { rssi = -50 },
})

T.section("the dynamic components after a sync")
local asked = s:since(0, "Shelly.GetComponents")
T.eq("are asked", #asked, 1)
s:answer("Shelly.GetComponents", {
  components = {
    { key = "boolean:200", config = { id = 200, name = "Away" }, status = { value = false } },
    { key = "button:201", config = { id = 201, name = "Doorbell" }, status = {} },
  },
  offset = 0,
  total = 2,
})
T.eq("a boolean's variable", Variables["Virtual Away"], "0")
T.truthy("a button's events", eventId("virtual", "button:201:single"))

T.section("the device changes a value")
fired = {}
s:notify("NotifyStatus", { ["boolean:200"] = { value = true, source = "WS_in" } })
T.eq("the variable follows", Variables["Virtual Away"], "1")
T.eq("and fires Changed", fired[1], eventId("virtual", "boolean:200:changed"))

T.section("programming sets a value")
local before = #s.sent
Variables["Virtual Away"] = "0"
OnVariableChanged("Virtual Away")
local set = s:since(before, "Boolean.Set")
T.eq("the device is asked", #set, 1)
T.eq("for the component", Select(set, 1, "params", "id"), 200)
T.eq("with the value", Select(set, 1, "params", "value"), false)

T.section("a virtual button")
fired = {}
s:notify("NotifyEvent", { events = { { component = "button:201", id = 201, event = "long_push", ts = 1 } } })
T.eq("a press fires its event", fired[1], eventId("virtual", "button:201:long"))
T.eq(
  "the command lists the buttons",
  table.concat(GetCommandParamList("Press Virtual Button", "Button"), ","),
  "Doorbell"
)
T.eq(
  "and the presses",
  table.concat(GetCommandParamList("Press Virtual Button", "Press"), ","),
  "Single,Double,Triple,Long"
)
before = #s.sent
ExecuteCommand("Press Virtual Button", { Button = "Doorbell", Press = "Double" })
local trigger = s:since(before, "Button.Trigger")
T.eq("the command presses it", #trigger, 1)
T.eq("with its id", Select(trigger, 1, "params", "id"), 201)
T.eq("and the press", Select(trigger, 1, "params", "event"), "double_push")

T.section("a component added on the device")
before = #s.sent
s:notify("NotifyEvent", {
  events = { { component = "sys", event = "component_added", target = "number:202", cfg_rev = 12, ts = 2 } },
})
T.eq("reads the components again", #s:since(before, "Shelly.GetComponents"), 1)
s:answer("Shelly.GetComponents", {
  components = {
    { key = "boolean:200", config = { id = 200, name = "Away" }, status = { value = false } },
    { key = "button:201", config = { id = 201, name = "Doorbell" }, status = {} },
    { key = "number:202", config = { id = 202, name = "Setpoint" }, status = { value = 21 } },
  },
  offset = 0,
  total = 3,
})
T.eq("and gives the new one its variable", Variables["Virtual Setpoint"], "21")

T.section("the smoke sensor")
T.eq("its mute state", Variables["Smoke Muted"], "0")
fired = {}
s:notify("NotifyStatus", { ["smoke:0"] = { alarm = true } })
T.eq("smoke fires Smoke Detected", fired[1], eventId("sensor", "smoke:0:detected"))
before = #s.sent
T.eq(
  "Execute Action lists muting it",
  table.concat(GetCommandParamList("Execute Action", "Action"), ","),
  "Restart Device,Mute Smoke Alarm"
)
ExecuteCommand("Execute Action", { Action = "Mute Smoke Alarm" })
local mute = s:since(before, "Smoke.Mute")
T.eq("the command mutes it", #mute, 1)
T.eq("by its id", Select(mute, 1, "params", "id"), 0)

T.section("the analog input")
T.eq("its reading", Variables["Input 1 Percent"], "40")
fired = {}
s:notify("NotifyStatus", { ["input:0"] = { percent = 55 } })
T.eq("a new reading shows", Variables["Input 1 Percent"], "55")
T.eq("and fires Tank level Changed", fired[1], eventId("button", "input:0:changed"))

T.section("every command in driver.xml")
for block in xml:match("<commands>(.-)</commands>"):gmatch("<command>(.-)</command>") do
  local name = block:match("<name>(.-)</name>")
  T.eq(name .. " has a handler", type(EC[(name:gsub("%s+", "_"))]), "function")
end

T.section("a driver restart while the Shelly can't be reached")
do
  local socketsBefore = #sockets
  local ok, err = T.capture(function()
    OnDriverDestroyed()
    ShimRestartDirector()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
    OnDriverInit()
    ShimLateInit()
  end)
  T.truthy("loads again", ok, err)
  T.eq("with no status read yet", #sockets > socketsBefore and #sockets[#sockets].sent, 0)
  T.eq(
    "Execute Action still lists muting the smoke alarm",
    table.concat(GetCommandParamList("Execute Action", "Action"), ","),
    "Restart Device,Mute Smoke Alarm"
  )
end

T.finish()
