-- Tests for src/shelly/virtuals.lua: a variable and Changed event per valued virtual component, set from programming
-- through the device; press events and the press command for a virtual button; all kept by component key.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_virtuals.lua

local T = require("testlib")
require("c4_shim")
local deferred = require("deferred")

local programmed = {}
function C4:GetCodeItems(_, eventId)
  if programmed[eventId] then
    return { codeitems = { { id = 1, display = "Turn on Kitchen Light" } } }
  end
  return { codeitems = {} }
end
local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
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
calls = {}
program("Virtual Mode", "party")
T.eq("a value that isn't an option isn't sent", #calls, 0)
T.eq("and goes back", Variables["Virtual Mode"], "home")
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
programmed[textEvent] = true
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
local again = Virtuals:new(call)
again:sync({})
T.eq("a saved variable no component gives goes", Variables["Virtual Front gate"], nil)
T.eq("and a saved event", eventOf("boolean:200:changed"), nil)

T.section("a saved variable written before the device answers")
do
  values:update("Virtual Heater", true, "BOOL", true)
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

T.section("a saved variable of another type")
do
  values:update("Virtual Door", 4, "NUMBER")
  local v = Virtuals:new(call)
  v:sync({ { key = "boolean:340", config = { id = 340, name = "Door" }, status = { value = true } } })
  T.eq("is made again as the component's type", typeOf("Virtual Door"), "4")
  T.eq("with its value", Variables["Virtual Door"], "1")
end

T.finish()
