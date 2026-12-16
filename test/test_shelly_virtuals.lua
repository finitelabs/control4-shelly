-- Tests for src/shelly/virtuals.lua: a variable and Changed event per valued virtual component, set from programming
-- through the device; press events and the press command for a virtual button; all kept by component key.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_virtuals.lua

local T = require("testlib")
require("c4_local")
local S = require("shelly_fixtures")
local deferred = require("deferred")

local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end

-- Director tells a driver of a change it made to its own variable as it does of programming's, which the shim doesn't.
local setVariable = C4.SetVariable
function C4:SetVariable(name, value)
  setVariable(self, name, value)
  local changed = OVC[(tostring(name):gsub(" ", "_"))]
  if changed then
    changed(value)
  end
end

local events = require("lib.events")
local values = require("lib.values")
local Virtuals = require("shelly.virtuals")

-- Every call the module makes, answered by the test as the device.
local calls = {}
local function call(method, params)
  local d = deferred.new()
  calls[#calls + 1] = { method = method, params = params, d = d }
  return d
end

--- The type the controller has for a variable: 1 text, 2 number, 4 boolean.
local function typeOf(name)
  for _, v in pairs(C4:GetDeviceVariables(C4:GetDeviceID())) do
    if v.name == name then
      return v.type
    end
  end
end

local function eventOf(key)
  return Select(events:getEvents(), "virtual", key)
end
local function firedOnly(key)
  return #fired == 1 and fired[1] == Select(eventOf(key), "eventId")
end
--- Set a variable as programming does, which calls its handler with the new text.
local function program(name, text)
  Variables[name] = text
  OVC[(name:gsub(" ", "_"))](text)
end

-- Shapes as Shelly.GetComponents gives them, with config and status.
local function components(over)
  local list = {
    {
      key = "boolean:200",
      config = { id = 200, name = "Gate status", persisted = false, default_value = false, meta = nil },
      status = { value = false, source = "init", last_update_ts = 0 },
    },
    {
      key = "number:200",
      config = { id = 200, name = "Savings", min = 0, max = 100, persisted = false, default_value = 0 },
      status = { value = 12.5, source = "init", last_update_ts = 0 },
    },
    {
      key = "text:201",
      config = { id = 201, name = nil, max_len = 255, persisted = false, default_value = "" },
      status = { value = "hello", source = "init", last_update_ts = 0 },
    },
    {
      key = "enum:202",
      config = { id = 202, name = "Mode", options = { "away", "home", "night" }, persisted = false },
      status = { value = "home", source = "init", last_update_ts = 0 },
    },
    { key = "button:203", config = { id = 203, name = "Doorbell", meta = nil }, status = {} },
    { key = "group:204", config = { id = 204, name = "Panel", meta = nil }, status = { value = {} } },
  }
  for _, c in ipairs(over or {}) do
    list[#list + 1] = c
  end
  return list
end

T.section("on sync")
local virtuals = Virtuals:new(call)
virtuals:sync(components())
T.eq("a boolean's variable takes its name", Variables["Virtual Gate status"], "0")
T.eq("a number's", Variables["Virtual Savings"], "12.5")
T.eq("a text with no name takes its type and id", Variables["Virtual Text 201"], "hello")
T.eq("an enum's shows its option", Variables["Virtual Mode"], "home")
T.eq("a group gets no variable", Variables["Virtual Panel"], nil)
T.eq("a Changed event per valued component", Select(eventOf("boolean:200:changed"), "name"), "Gate status Changed")
T.eq("one with no name takes its type and id", Select(eventOf("text:201:changed"), "name"), "Text 201 Changed")
T.eq("a button's press events", Select(eventOf("button:203:single"), "name"), "Doorbell Pressed")
T.eq("and long", Select(eventOf("button:203:long"), "name"), "Doorbell Long Pressed")
T.eq("a group gets no events", eventOf("group:204:changed"), nil)
T.eq("the first values fire nothing", #fired, 0)
T.eq("the command lists the buttons", table.concat(virtuals:buttonNames(), ","), "Doorbell")

T.section("the device changes a value")
fired = {}
virtuals:changed("boolean:200", { value = true, source = "WS_in", last_update_ts = 1 })
T.eq("the variable follows", Variables["Virtual Gate status"], "1")
T.truthy("and fires Changed", firedOnly("boolean:200:changed"))
fired = {}
virtuals:changed("boolean:200", { value = true, source = "WS_in", last_update_ts = 2 })
T.eq("the same value fires nothing", #fired, 0)
virtuals:changed("number:200", { value = "nonsense" })
T.eq("a value of the wrong kind is ignored", Variables["Virtual Savings"], "12.5")

T.section("programming sets a value")
calls = {}
program("Virtual Savings", "40")
T.eq("the device is asked", Select(calls, 1, "method"), "Number.Set")
T.eq("for the component", Select(calls, 1, "params", "id"), 200)
T.eq("with the number", Select(calls, 1, "params", "value"), 40)
calls[1].d:resolve(nil)
fired = {}
virtuals:changed("number:200", { value = 40 })
T.truthy("the device's report fires Changed", firedOnly("number:200:changed"))

calls = {}
program("Virtual Gate status", "0")
T.eq("a boolean sets with Boolean.Set", Select(calls, 1, "method"), "Boolean.Set")
T.eq("as a boolean", Select(calls, 1, "params", "value"), false)
calls[1].d:reject({ code = -103, message = "Invalid argument" })
T.eq("one the device refuses goes back", Variables["Virtual Gate status"], "1")

calls = {}
program("Virtual Text 201", "world")
T.eq("a text sets with Text.Set", Select(calls, 1, "method"), "Text.Set")
T.eq("as text", Select(calls, 1, "params", "value"), "world")

calls = {}
program("Virtual Mode", "night")
T.eq("an enum sets with Enum.Set", Select(calls, 1, "method"), "Enum.Set")
T.eq("to the option", Select(calls, 1, "params", "value"), "night")
virtuals:changed("enum:202", { value = "night" })
calls = {}
program("Virtual Mode", "party")
T.eq("a value that isn't an option isn't sent", #calls, 0)
T.eq("and goes back", Variables["Virtual Mode"], "night")
program("Virtual Mode", "")
T.eq("an empty enum clears it, sent as null", Select(calls, 1, "params", "value"), require("shelly.rpc").NULL)
calls = {}
program("Virtual Savings", "lots")
T.eq("a number that isn't one isn't sent", #calls, 0)
T.eq("and goes back", Variables["Virtual Savings"], "40")

calls = {}
program("Virtual Savings", "40")
T.eq("the value the device has isn't sent again", #calls, 0)
virtuals:changed("number:200", { value = 0.3 })
fired = {}
program("Virtual Savings", "0.30000000000000004")
T.eq("nor one a rounding error from it", #calls, 0)
virtuals:changed("number:200", { value = 0.1 + 0.2 })
T.eq("whose report fires nothing", #fired, 0)
virtuals:changed("number:200", { value = 40 })

T.section("a virtual button")
fired = {}
T.truthy("a press is the button's", virtuals:event({ component = "button:203", id = 203, event = "single_push" }))
T.truthy("and fires Pressed", firedOnly("button:203:single"))
fired = {}
virtuals:event({ component = "button:203", id = 203, event = "double_push" })
T.truthy("a double press fires Double Pressed", firedOnly("button:203:double"))
T.falsy("another component's event isn't", virtuals:event({ component = "input:0", id = 0, event = "single_push" }))
calls = {}
T.truthy("the command presses it", virtuals:press("Doorbell", "Long"))
T.eq("with Button.Trigger", Select(calls, 1, "method"), "Button.Trigger")
T.eq("for its id", Select(calls, 1, "params", "id"), 203)
T.eq("and the press", Select(calls, 1, "params", "event"), "long_push")
calls = {}
T.eq("no press for a button it doesn't have", virtuals:press("Porch", "Single"), nil)
T.eq("or a press there isn't", virtuals:press("Doorbell", "Quadruple"), nil)
T.eq("nothing is sent", #calls, 0)

T.section("rename, a name taken twice, and removal")
local renamed = components()
renamed[1].config.name = "Front gate"
renamed[1].status.value = true
virtuals:sync(renamed)
T.eq("a renamed component's variable follows its name", Variables["Virtual Front gate"], "1")
T.eq("and the old one goes", Variables["Virtual Gate status"], nil)
T.eq("its event keeps its key and takes the name", Select(eventOf("boolean:200:changed"), "name"), "Front gate Changed")
local twice = components({
  { key = "boolean:205", config = { id = 205, name = "Front-gate!" }, status = { value = false } },
})
twice[1].config.name = "Front gate"
twice[1].status.value = true
virtuals:sync(twice)
T.eq("of two names that come out the same, the lower id keeps it", Variables["Virtual Front gate"], "1")
T.eq("and the other ends in its id", Variables["Virtual Front gate 205"], "0")

local textEvent = Select(eventOf("text:201:changed"), "eventId")
ShimProgramEvent(textEvent, { "Turn on Kitchen Light" })
local kept = components()[1]
kept.config.name = "Front gate"
kept.status.value = true
virtuals:sync({ kept })
T.eq("a component gone loses its variable", Variables["Virtual Savings"], nil)
T.eq("and its event", eventOf("number:200:changed"), nil)
T.truthy("unless programming uses it", eventOf("text:201:changed"))
T.eq("a button gone loses its events", eventOf("button:203:single"), nil)
T.eq("and leaves the command's list", #virtuals:buttonNames(), 0)

T.section("after a restart")
S.freshPersist()
local again = Virtuals:new(call)
again:sync({})
T.eq("a saved variable no component gives goes", Variables["Virtual Front gate"], nil)
T.eq("and a saved event", eventOf("boolean:200:changed"), nil)

T.section("a saved variable written before the device answers")
do
  values:update("Virtual Heater", true, "BOOL", true)
  S.freshPersist()
  local v = Virtuals:new(call)
  v:restore()
  calls = {}
  program("Virtual Heater", "0")
  T.eq("isn't sent", #calls, 0)
  T.eq("and goes back", Variables["Virtual Heater"], "1")
  v:sync({})
end

T.section("names settled before any variable changes")
do
  local v = Virtuals:new(call)
  v:sync({
    { key = "boolean:300", config = { id = 300, name = "Gate" }, status = { value = false } },
    { key = "number:301", config = { id = 301, name = "Pump" }, status = { value = 5 } },
  })
  v:sync({
    { key = "boolean:300", config = { id = 300, name = "Pump" }, status = { value = true } },
    { key = "number:301", config = { id = 301, name = "Pump" }, status = { value = 5 } },
  })
  T.eq("a name taken by a rename stays with the one that held it", Variables["Virtual Pump"], "5")
  T.eq("as its type", typeOf("Virtual Pump"), "2")
  T.eq("the renamed one ends in its id", Variables["Virtual Pump 300"], "1")
  T.eq("and its old name goes", Variables["Virtual Gate"], nil)
  calls = {}
  program("Virtual Pump", "7")
  T.eq("the name still sets its holder", Select(calls, 1, "params", "id"), 301)
  calls[1].d:reject({ code = -103, message = "Invalid argument" })

  v:sync({
    { key = "boolean:300", config = { id = 300, name = "Pump" }, status = { value = true } },
    { key = "number:301", config = { id = 301, name = "Pump" }, status = { value = 5 } },
    { key = "boolean:299", config = { id = 299, name = "Pump" }, status = { value = false } },
  })
  T.eq("a lower id added with a held name doesn't take it", Variables["Virtual Pump"], "5")
  T.eq("nor the suffixed one held", Variables["Virtual Pump 300"], "1")
  T.eq("it ends in its own id", Variables["Virtual Pump 299"], "0")

  v:sync({
    { key = "boolean:320", config = { id = 320, name = "A" }, status = { value = true } },
    { key = "number:320", config = { id = 320, name = "A" }, status = { value = 2 } },
    { key = "text:320", config = { id = 320, name = "A" }, status = { value = "x" } },
  })
  T.eq("of one id across types, one takes the name", typeOf("Virtual A"), "4")
  T.eq("the next its id on the end", typeOf("Virtual A 320"), "2")
  T.eq("and the next its type and id", Variables["Virtual A Text 320"], "x")
end

T.section("a name two components share, through a restart")
do
  local both = {
    { key = "boolean:360", config = { id = 360, name = "Fan" }, status = { value = false } },
    { key = "boolean:361", config = { id = 361, name = "Fan" }, status = { value = true } },
  }
  local v = Virtuals:new(call)
  v:sync({ both[2] })
  v:sync(both)
  local plain, suffixed = values:getValue("Virtual Fan").id, values:getValue("Virtual Fan 360").id
  fired = {}
  S.freshPersist()
  v = Virtuals:new(call)
  v:restore()
  v:sync(both)
  T.eq("the one that held the plain name keeps it", Variables["Virtual Fan"], "1")
  T.eq("and the other the name with its id", Variables["Virtual Fan 360"], "0")
  T.eq("each as the variable programming has", {
    values:getValue("Virtual Fan").id,
    values:getValue("Virtual Fan 360").id,
  }, { plain, suffixed })
  T.eq("the first values after it fire nothing", #fired, 0)
  calls = {}
  program("Virtual Fan", "0")
  program("Virtual Fan 360", "1")
  T.eq("a set still reaches the same component", Select(calls, 1, "params", "id"), 361)
  T.eq("and the other's its own", Select(calls, 2, "params", "id"), 360)
  calls[1].d:reject({ code = -103, message = "Invalid argument" })
  calls[2].d:reject({ code = -103, message = "Invalid argument" })

  v:sync({ both[1] })
  T.eq("a name whose holder is gone is free", Variables["Virtual Fan"], "0")
  S.freshPersist()
  v = Virtuals:new(call)
  v:restore()
  v:sync(both)
  T.eq("and is the new holder's after a restart", Variables["Virtual Fan 361"], "1")
  v:sync({})
end

T.section("a saved variable of another type")
do
  values:update("Virtual Door", 4, "NUMBER")
  local v = Virtuals:new(call)
  v:sync({ { key = "boolean:340", config = { id = 340, name = "Door" }, status = { value = true } } })
  T.eq("is made again as the component's type", typeOf("Virtual Door"), "4")
  T.eq("with its value", Variables["Virtual Door"], "1")
end

T.section("a set before the one before it is reported")
do
  local v = Virtuals:new(call)
  local function read(gate, level, scene)
    return {
      { key = "boolean:400", config = { id = 400, name = "Pulse" }, status = { value = gate } },
      { key = "number:401", config = { id = 401, name = "Level" }, status = { value = level } },
      {
        key = "enum:402",
        config = { id = 402, name = "Scene", options = { "day", "night" } },
        status = { value = scene },
      },
    }
  end
  local function waiting(key)
    return Timer["ShellyVirtualPending" .. key] ~= nil
  end
  local function sentValues()
    local list = {}
    for i, c in ipairs(calls) do
      list[i] = tostring(c.params.value)
    end
    return table.concat(list, ",")
  end
  v:sync(read(false, 3, nil))

  calls, fired = {}, {}
  program("Virtual Pulse", "1")
  program("Virtual Pulse", "0")
  T.eq("on then off sends both", sentValues(), "true,false")
  v:changed("boolean:400", { value = true })
  T.eq("the report of the first leaves the variable at the last", Variables["Virtual Pulse"], "0")
  v:changed("boolean:400", { value = false })
  T.eq("as the device ends", Variables["Virtual Pulse"], "0")
  T.eq("each report fires Changed", #fired, 2)
  T.eq("and none is sent back", #calls, 2)
  T.falsy("nothing is waited on after it", waiting("boolean:400"))

  calls = {}
  program("Virtual Pulse", "1")
  program("Virtual Pulse", "0")
  v:changed("boolean:400", { value = true })
  program("Virtual Pulse", "1")
  T.eq("a third set after the first report is sent too", sentValues(), "true,false,true")
  v:changed("boolean:400", { value = false })
  v:changed("boolean:400", { value = true })
  T.eq("and stands", Variables["Virtual Pulse"], "1")
  T.eq("with nothing more sent", #calls, 3)

  calls = {}
  program("Virtual Level", "5")
  program("Virtual Level", "3")
  T.eq("a number there and back sends both", sentValues(), "5,3")
  program("Virtual Level", "3")
  T.eq("the same again isn't sent", #calls, 2)
  v:changed("number:401", { value = 5 })
  v:changed("number:401", { value = 3 })
  T.eq("and ends where it was set", Variables["Virtual Level"], "3")

  calls = {}
  program("Virtual Level", "8")
  v:changed("number:401", { value = 3, last_update_ts = 9 })
  T.eq("a report of the old value while a set is out leaves the variable", Variables["Virtual Level"], "8")
  v:sync(read(true, 3, nil))
  T.eq("as does reading the components", Variables["Virtual Level"], "8")
  T.eq("and neither sends the old value", sentValues(), "8")
  program("Virtual Level", "lots")
  T.eq("a value that can't be sent goes back to the one that was", Variables["Virtual Level"], "8")
  T.eq("without sending it again", #calls, 1)
  v:changed("number:401", { value = 8 })
  T.falsy("the device's report ends the wait", waiting("number:401"))

  calls = {}
  program("Virtual Level", "20")
  program("Virtual Level", "30")
  calls[1].d:reject({ code = -103, message = "Invalid argument" })
  T.eq("a refusal of an older set leaves a newer one", Variables["Virtual Level"], "30")
  calls[2].d:reject({ code = -103, message = "Invalid argument" })
  T.eq("and the newer's goes back to the device's value", Variables["Virtual Level"], "8")
  T.eq("without sending it", #calls, 2)
  T.falsy("and ends the wait", waiting("number:401"))

  calls = {}
  program("Virtual Level", "9")
  calls[1].d:resolve(nil)
  T.eq("an answer isn't the report", Variables["Virtual Level"], "9")
  ShimFireTimers("ShellyVirtualPendingnumber:401")
  T.eq("with no report the variable goes back to the device's value", Variables["Virtual Level"], "8")
  T.eq("without sending it", #calls, 1)

  calls = {}
  program("Virtual Scene", "night")
  program("Virtual Scene", "")
  T.eq("an enum set then cleared sends both", #calls, 2)
  T.eq("the last as null", Select(calls, 2, "params", "value"), require("shelly.rpc").NULL)
  program("Virtual Scene", "")
  T.eq("clearing it again isn't sent", #calls, 2)
  v:changed("enum:402", { value = "night" })
  T.eq("the first's report leaves it empty", Variables["Virtual Scene"], "")
  v:changed("enum:402", {})
  T.falsy("and the clearing's ends the wait", waiting("enum:402"))
  program("Virtual Scene", "day")
  program("Virtual Scene", "party")
  T.eq("a value not among its options goes back to the one being set", Variables["Virtual Scene"], "day")

  local renamed = read(true, 8, nil)
  renamed[3].config.name = "Scenes"
  v:sync(renamed)
  T.eq("a rename while a set is out shows the value set", Variables["Virtual Scenes"], "day")

  calls = {}
  program("Virtual Level", "50")
  v:sync({})
  T.falsy("a component gone ends its wait", waiting("number:401"))
  calls[1].d:reject({ code = -105, message = "not found" })
  T.eq("and its refusal brings no variable back", Variables["Virtual Level"], nil)
end

T.finish()
