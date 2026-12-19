-- Tests for src/shelly/inputs.lua: a CONTACT_SENSOR per switch input, a BUTTON_LINK and
-- press events per button input, a variable per count or analog input, all kept by component key.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_inputs.lua

local T = require("testlib")
require("c4_local")
local S = require("shelly_fixtures")

local sent = {}
function C4:SendToProxy(idBinding, command, params, message)
  sent[#sent + 1] = { id = idBinding, command = command, message = message }
end
local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end

local bindings = require("lib.bindings")
local events = require("lib.events")
local Inputs = require("shelly.inputs")
local values = require("lib.values")

-- Shapes as the mock's i4-gen3 profile gives them: two buttons, two switches.
local function configI4(over)
  local config = {
    ["input:0"] = { id = 0, type = "button" },
    ["input:1"] = { id = 1, type = "button", name = "Hall" },
    ["input:2"] = { id = 2, type = "switch" },
    ["input:3"] = { id = 3, type = "switch", name = "Gate" },
    sys = {},
  }
  for k, v in pairs(over or {}) do
    config[k] = v
  end
  return config
end
local statusI4 = {
  ["input:0"] = { id = 0 },
  ["input:1"] = { id = 1 },
  ["input:2"] = { id = 2, state = false },
  ["input:3"] = { id = 3, state = true },
}

local function contact(key)
  return bindings:getDynamicBinding("contact", key)
end
local function button(key)
  return bindings:getDynamicBinding("button", key)
end
local function eventOf(key)
  return Select(events:getEvents(), "button", key)
end
local function commandsTo(id)
  local out = {}
  for _, s in ipairs(sent) do
    if s.id == id then
      out[#out + 1] = s.command .. "/" .. s.message
    end
  end
  return table.concat(out, ",")
end

local inputs = Inputs:new()
inputs:sync(configI4(), statusI4)

T.section("contacts")
local c2, c3 = contact("input:2"), contact("input:3")
local shim = ShimDynamicBindings()
T.truthy("a contact for each switch input", c2 and c3)
T.eq("a CONTACT_SENSOR", shim[c2.bindingId].class, "CONTACT_SENSOR")
T.eq("as a PROXY provider", shim[c2.bindingId].type .. "/" .. tostring(shim[c2.bindingId].provider), "PROXY/true")
T.eq("named by number from 1", shim[c2.bindingId].name, "Input 3")
T.eq("or the device's name", shim[c3.bindingId].name, "Gate")
T.eq("first state as STATE_*", commandsTo(c3.bindingId), "STATE_CLOSED/NOTIFY")
sent = {}
inputs:changed("input:2", { id = 2, state = true })
T.eq("a change is CLOSED", commandsTo(c2.bindingId), "CLOSED/NOTIFY")
inputs:changed("input:2", { id = 2, state = false })
T.eq("then OPENED", commandsTo(c2.bindingId), "CLOSED/NOTIFY,OPENED/NOTIFY")
sent = {}
OBC[c3.bindingId](c3.bindingId, "CONTACT_SENSOR", 1)
T.eq("a new binding gets the state", commandsTo(c3.bindingId), "STATE_CLOSED/NOTIFY")
sent = {}
OBC[c3.bindingId](c3.bindingId, "CONTACT_SENSOR", 0)
T.eq("an unbind gets nothing", commandsTo(c3.bindingId), "")
T.eq("no contact for a button input", contact("input:0"), nil)

T.section("contacts at a reconnect")
local reconnecting = Inputs:new()
reconnecting:sync(configI4(), statusI4)
local r2 = contact("input:2")
sent = {}
reconnecting:sync(configI4(), {
  ["input:0"] = { id = 0 },
  ["input:1"] = { id = 1 },
  ["input:2"] = { id = 2, state = true },
  ["input:3"] = { id = 3, state = true },
})
T.eq(
  "a change found at a reconnect is a plain CLOSED, so the proxy fires Closed",
  commandsTo(r2.bindingId),
  "CLOSED/NOTIFY"
)
T.eq("and no change sends nothing", commandsTo(contact("input:3").bindingId), "")
sent = {}
S.freshPersist()
Inputs:new():sync(configI4(), statusI4)
T.eq("the first state after a restart is STATE_*, so nothing fires", commandsTo(r2.bindingId), "STATE_OPENED/NOTIFY")

T.section("buttons")
local b0, b1 = button("input:0"), button("input:1")
T.truthy("a link for each button input", b0 and b1)
T.eq("a BUTTON_LINK", shim[b0.bindingId].class, "BUTTON_LINK")
T.eq("as a CONTROL consumer", shim[b0.bindingId].type .. "/" .. tostring(shim[b0.bindingId].provider), "CONTROL/false")
T.eq("named Input N Button", shim[b0.bindingId].name, "Input 1 Button")
T.eq("or the device's name", shim[b1.bindingId].name, "Hall")
T.eq("Pressed event", eventOf("input:0:pressed").name, "Input 1 Pressed")
T.eq("Released event", eventOf("input:0:released").name, "Input 1 Released")
T.eq("Double Pressed event", eventOf("input:1:double").name, "Hall Double Pressed")
T.eq("Triple Pressed event", eventOf("input:1:triple").description, "When Hall is pressed three times")
T.eq("Long Pressed event", eventOf("input:0:long").description, "When Input 1 is held")
T.eq("no events for a contact", eventOf("input:2:pressed"), nil)

T.section("tap")
sent, fired = {}, {}
inputs:event({ component = "input:0", id = 0, event = "btn_down" })
inputs:event({ component = "input:0", id = 0, event = "single_push" })
inputs:event({ component = "input:0", id = 0, event = "btn_up" })
T.eq("a tap is DO_PUSH then DO_CLICK", commandsTo(b0.bindingId), "DO_PUSH/COMMAND,DO_CLICK/COMMAND")
T.eq(
  "firing Pressed then Released",
  table.concat(fired, ","),
  eventOf("input:0:pressed").eventId .. "," .. eventOf("input:0:released").eventId
)

T.section("hold")
sent, fired = {}, {}
inputs:event({ component = "input:0", id = 0, event = "btn_down" })
inputs:event({ component = "input:0", id = 0, event = "long_push" })
inputs:event({ component = "input:0", id = 0, event = "btn_up" })
T.eq("a hold is DO_PUSH then DO_RELEASE", commandsTo(b0.bindingId), "DO_PUSH/COMMAND,DO_RELEASE/COMMAND")
T.eq("firing Long Pressed", fired[2], eventOf("input:0:long").eventId)
sent = {}
inputs:event({ component = "input:0", id = 0, event = "btn_down" })
inputs:event({ component = "input:0", id = 0, event = "btn_up" })
T.eq("the next tap is a click again", commandsTo(b0.bindingId), "DO_PUSH/COMMAND,DO_CLICK/COMMAND")
sent = {}
inputs:event({ component = "input:0", id = 0, event = "btn_up" })
T.eq("a release with no press sends nothing", commandsTo(b0.bindingId), "")

T.section("hold, long_push after btn_up")
local now = 1000000
ShimSetClock(function()
  return now
end)
sent, fired = {}, {}
inputs:event({ component = "input:0", id = 0, event = "btn_down" })
now = now + Inputs.LONG_PRESS_MS
inputs:event({ component = "input:0", id = 0, event = "btn_up" })
inputs:event({ component = "input:0", id = 0, event = "long_push" })
T.eq("a press held long enough is a hold", commandsTo(b0.bindingId), "DO_PUSH/COMMAND,DO_RELEASE/COMMAND")
T.eq(
  "firing Pressed, Long Pressed and Released, once each",
  table.concat(fired, ","),
  table.concat({
    eventOf("input:0:pressed").eventId,
    eventOf("input:0:long").eventId,
    eventOf("input:0:released").eventId,
  }, ",")
)
sent, fired = {}, {}
inputs:event({ component = "input:0", id = 0, event = "btn_down" })
now = now + Inputs.LONG_PRESS_MS - 1
inputs:event({ component = "input:0", id = 0, event = "btn_up" })
T.eq("a shorter press is a tap", commandsTo(b0.bindingId), "DO_PUSH/COMMAND,DO_CLICK/COMMAND")
T.eq("with no Long Pressed", #fired, 2)
sent, fired = {}, {}
inputs:event({ component = "input:0", id = 0, event = "btn_down" })
now = now + 50
inputs:event({ component = "input:0", id = 0, event = "long_push" })
inputs:event({ component = "input:0", id = 0, event = "btn_up" })
T.eq(
  "long_push before btn_up still holds, however short",
  commandsTo(b0.bindingId),
  "DO_PUSH/COMMAND,DO_RELEASE/COMMAND"
)
T.eq("Long Pressed once", #fired, 3)
sent, fired = {}, {}
inputs:event({ component = "input:0", id = 0, event = "long_push" })
T.eq("a long_push with no press sends nothing", commandsTo(b0.bindingId), "")
T.eq("but fires Long Pressed", fired[1], eventOf("input:0:long").eventId)
inputs:event({ component = "input:0", id = 0, event = "btn_up" })
T.eq("and the release after it is no hold", commandsTo(b0.bindingId), "")
ShimSetClock(nil)

T.section("a press the connection drops in")
sent, fired = {}, {}
inputs:event({ component = "input:0", id = 0, event = "btn_down" })
inputs:event({ component = "input:1", id = 1, event = "btn_down" })
inputs:event({ component = "input:1", id = 1, event = "btn_up" })
sent, fired = {}, {}
inputs:lost()
T.eq("ends as a hold's release, not a tap", commandsTo(b0.bindingId), "DO_RELEASE/COMMAND")
T.eq("and fires Released", fired, { eventOf("input:0:released").eventId })
T.eq("one already over is left alone", commandsTo(b1.bindingId), "")
sent, fired = {}, {}
inputs:lost()
inputs:event({ component = "input:0", id = 0, event = "btn_up" })
T.eq("its own end, heard after a reconnect, sends nothing more", commandsTo(b0.bindingId), "")
T.eq("nor fires", #fired, 0)
inputs:event({ component = "input:0", id = 0, event = "btn_down" })
inputs:event({ component = "input:0", id = 0, event = "btn_up" })
T.eq("the next press is a tap again", commandsTo(b0.bindingId), "DO_PUSH/COMMAND,DO_CLICK/COMMAND")
T.eq("with both events", #fired, 2)

T.section("multi")
fired = {}
inputs:event({ component = "input:1", id = 1, event = "double_push" })
inputs:event({ component = "input:1", id = 1, event = "triple_push" })
T.eq(
  "double and triple fire their events",
  table.concat(fired, ","),
  eventOf("input:1:double").eventId .. "," .. eventOf("input:1:triple").eventId
)
fired = {}
inputs:event({ component = "input:2", id = 2, event = "btn_down" })
inputs:event({ component = "switch:0", id = 0, event = "btn_down" })
T.eq("events of other components fire nothing", #fired, 0)

T.section("rename")
local pressedId = eventOf("input:0:pressed").eventId
inputs:sync(configI4({ ["input:0"] = { id = 0, type = "button", name = "Door" } }), statusI4)
T.eq("same link id", button("input:0").bindingId, b0.bindingId)
T.eq("renamed", ShimDynamicBindings()[b0.bindingId].name, "Door")
T.eq("event renamed under the same id", eventOf("input:0:pressed").eventId, pressedId)
T.eq("to the new name", eventOf("input:0:pressed").name, "Door Pressed")

T.section("type change")
inputs:sync(
  configI4({ ["input:0"] = { id = 0, type = "switch" }, ["input:2"] = { id = 2, type = "button" } }),
  statusI4
)
T.eq("a button turned switch loses its link", button("input:0"), nil)
T.eq("from the controller too", ShimDynamicBindings()[b0.bindingId], nil)
T.eq("and its events", eventOf("input:0:pressed"), nil)
T.truthy("and gets a contact", contact("input:0"))
T.eq("a switch turned button loses its contact", contact("input:2"), nil)
T.truthy("and gets a link", button("input:2"))
T.eq(
  "the tap goes to the new link",
  (function()
    sent = {}
    inputs:event({ component = "input:2", id = 2, event = "btn_down" })
    return commandsTo(button("input:2").bindingId)
  end)(),
  "DO_PUSH/COMMAND"
)

T.section("other types")
inputs:sync({
  ["input:0"] = { id = 0, type = "switch" },
  ["input:2"] = { id = 2, type = "count" },
  ["input:3"] = { id = 3, type = "analog" },
}, {
  ["input:2"] = { id = 2, counts = { total = 42, xtotal = 4.2 } },
  ["input:3"] = { id = 3, percent = 37.5 },
})
T.eq("a count input gets no link", button("input:2"), nil)
T.eq("or contact", contact("input:2"), nil)
T.eq("an analog input gets no contact", contact("input:3"), nil)
T.eq("a missing input loses its link", button("input:1"), nil)
T.truthy("the switch input stays", contact("input:0"))
T.eq("a count input's total goes to Counter N, from 1", Variables["Counter 3"], "42")
T.eq("an analog input's percent goes to Input N Percent", Variables["Input 4 Percent"], "37.5")
T.eq("no variable for a switch input", Variables["Counter 1"], nil)
inputs:changed("input:2", { id = 2, counts = { total = 43 } })
T.eq("a new count updates it", Variables["Counter 3"], "43")
inputs:changed("input:3", { id = 3, percent = 50 })
T.eq("a new reading updates it", Variables["Input 4 Percent"], "50")
inputs:changed("input:3", { id = 3 })
T.eq("a delta without the reading leaves it", Variables["Input 4 Percent"], "50")
inputs:sync({
  ["input:0"] = { id = 0, type = "switch" },
  ["input:2"] = { id = 2, type = "switch" },
  ["input:3"] = { id = 3, type = "count" },
}, { ["input:3"] = { id = 3, counts = { total = 5 } } })
T.eq("a count input turned switch loses its variable", Variables["Counter 3"], nil)
T.eq("an analog input turned count loses its percent", Variables["Input 4 Percent"], nil)
T.eq("and gets a counter", Variables["Counter 4"], "5")
inputs:sync({ ["input:0"] = { id = 0, type = "switch" }, ["input:2"] = { id = 2, type = "switch" } }, {})
T.eq("a missing input loses its variable", Variables["Counter 4"], nil)

T.section("count and analog values, rates and events")
do
  local readings = Inputs:new()
  local scaled = {
    ["input:0"] = { id = 0, type = "count", name = "Meter", xcounts = { expr = "x/10", unit = "kWh" } },
    ["input:1"] = { id = 1, type = "analog", xpercent = { expr = "x*0.15", unit = "V" } },
  }
  readings:sync(scaled, {
    ["input:0"] = { id = 0, counts = { total = 100, xtotal = 10.0 }, freq = 2.5 },
    ["input:1"] = { id = 1, percent = 20, xpercent = 1.5 },
  })
  T.eq("a count input's scaled total goes to Counter N Value", Variables["Counter 1 Value"], "10")
  T.eq("its rate goes to Counter N Frequency", Variables["Counter 1 Frequency"], "2.5")
  T.eq("an analog input's scaled reading goes to Input N Value", Variables["Input 2 Value"], "1.5")
  T.eq("a count input's event takes its name", eventOf("input:0:count").name, "Meter Count Changed")
  T.eq("an analog input's event", eventOf("input:1:changed").name, "Input 2 Changed")
  fired = {}
  T.eq("the first reading fires nothing", #fired, 0)
  readings:changed("input:0", { id = 0, counts = { total = 101, xtotal = 10.1 }, freq = 2.5 })
  T.eq("a new total fires Count Changed", fired[1], eventOf("input:0:count").eventId)
  T.eq("and shows its scaling", Variables["Counter 1 Value"], "10.1")
  readings:changed("input:0", { id = 0, counts = { total = 101, xtotal = 10.1 }, freq = 3 })
  T.eq("a new rate alone fires nothing", #fired, 1)
  T.eq("but shows", Variables["Counter 1 Frequency"], "3")
  readings:changed("input:0", { id = 0, counts = { total = 0, xtotal = 0 }, freq = 3 })
  T.eq("a count reset fires nothing", #fired, 1)
  T.eq("but shows", Variables["Counter 1"], "0")
  readings:changed("input:1", { id = 1, percent = 25, xpercent = 1.9 })
  T.eq("a new reading fires Changed", fired[2], eventOf("input:1:changed").eventId)
  readings:changed("input:1", { id = 1, percent = 25, xpercent = 1.9 })
  T.eq("the same reading fires nothing", #fired, 2)
  local deleted, delete = {}, values.delete
  values.delete = function(self, name)
    deleted[#deleted + 1] = name
    return delete(self, name)
  end
  S.freshPersist()
  Inputs:new():sync(scaled, {
    ["input:0"] = { id = 0, counts = { total = 101, xtotal = 10.1 }, freq = 3 },
    ["input:1"] = { id = 1, percent = 25, xpercent = 1.9 },
  })
  T.eq("a restart with scaling set deletes nothing", #deleted, 0)
  readings:sync(scaled, {
    ["input:0"] = { id = 0, counts = { total = 101 }, freq = 3 },
    ["input:1"] = { id = 1, percent = 25 },
  })
  T.eq("a scaled value the device can't work out deletes nothing", #deleted, 0)
  T.eq("and keeps the last one", Variables["Counter 1 Value"], "10.1")
  T.eq("an analog one too", Variables["Input 2 Value"], "1.9")
  values.delete = delete
  readings:sync({
    ["input:0"] = { id = 0, type = "count", name = "Meter", xcounts = {} },
    ["input:1"] = { id = 1, type = "analog", xpercent = {} },
  }, {
    ["input:0"] = { id = 0, counts = { total = 101 }, freq = 3 },
    ["input:1"] = { id = 1, percent = 25 },
  })
  T.eq("a scaling taken off the device loses its variable", Variables["Counter 1 Value"], nil)
  T.eq("and an analog one", Variables["Input 2 Value"], nil)
  T.eq("the rest stay", Variables["Counter 1 Frequency"], "3")
  readings:changed("input:0", { id = 0, counts = { total = 102, xtotal = 10.2 }, freq = 3 })
  T.eq("a scaled value without scaling set shows nothing", Variables["Counter 1 Value"], nil)
  readings:sync(scaled, { ["input:0"] = { id = 0, counts = { total = 102, xtotal = 10.2 } } })
  T.eq("a rate the device no longer gives goes", Variables["Counter 1 Frequency"], nil)
  T.eq("while the scaled value stays", Variables["Counter 1 Value"], "10.2")
  readings:sync({
    ["input:0"] = { id = 0, type = "switch", name = "Meter" },
    ["input:1"] = { id = 1, type = "count" },
  }, {
    ["input:0"] = { id = 0, state = false },
    ["input:1"] = { id = 1, counts = { total = 0 }, freq = 0 },
  })
  T.eq("a count input turned switch loses its event", eventOf("input:0:count"), nil)
  T.eq("and its rate", Variables["Counter 1 Frequency"], nil)
  T.eq("an analog input turned count loses Changed", eventOf("input:1:changed"), nil)
  T.eq("and gets Count Changed", eventOf("input:1:count").name, "Input 2 Count Changed")
  S.freshPersist()
  Inputs:new():sync({ ["input:0"] = { id = 0, type = "switch" }, ["input:1"] = { id = 1, type = "switch" } }, {})
  T.eq("after a restart, a count input turned switch loses Count Changed", eventOf("input:1:count"), nil)
  T.eq("and its rate", Variables["Counter 2 Frequency"], nil)
end

T.section("restore")
S.freshPersist()
local again = Inputs:new()
again:restore()
T.truthy("saved contacts come back before the device is reached", again.contacts["input:0"])
do
  local config = { ["input:0"] = { id = 0, type = "switch" }, ["input:4"] = { id = 4, type = "button" } }
  Inputs:new():sync(config, {})
  local before = ShimEvents()[eventOf("input:4:pressed").eventId].name
  S.freshPersist()
  local restored = Inputs:new()
  restored:restore()
  sent, fired = {}, {}
  restored:event({ component = "input:4", id = 4, event = "btn_down" })
  restored:event({ component = "input:4", id = 4, event = "btn_up" })
  T.eq("so do buttons, with their links", commandsTo(button("input:4").bindingId), "DO_PUSH/COMMAND,DO_CLICK/COMMAND")
  T.eq("and their events", #fired, 2)
  T.eq("whose names stay", ShimEvents()[eventOf("input:4:pressed").eventId].name, before)
  restored:sync({ ["input:0"] = { id = 0, type = "switch" } }, {})
  T.eq("one no longer there goes at the first sync", button("input:4"), nil)
  T.eq("with its record", restored.buttons["input:4"], nil)
end

T.section("a reading variable across a restart")
Inputs:new():sync({ ["input:1"] = { id = 1, type = "count" } }, { ["input:1"] = { id = 1, counts = { total = 7 } } })
T.eq("a count input's counter is set", Variables["Counter 2"], "7")
S.freshPersist()
Inputs:new():sync({ ["input:1"] = { id = 1, type = "switch" } }, {})
T.eq("after a restart, a count input turned switch still loses its counter", Variables["Counter 2"], nil)

T.section("a button that tells a short then long press, and a long then short")
do
  local combos = Inputs:new()
  combos:sync({ ["input:5"] = { id = 5, type = "button", name = "Stairs", combos = true } }, {})
  T.eq("Short Then Long Pressed", eventOf("input:5:short_long").name, "Stairs Short Then Long Pressed")
  T.eq("Long Then Short Pressed", eventOf("input:5:long_short").name, "Stairs Long Then Short Pressed")
  fired = {}
  combos:event({ component = "input:5", id = 5, event = "short_long_push" })
  combos:event({ component = "input:5", id = 5, event = "long_short_push" })
  T.eq(
    "each fires its event",
    table.concat(fired, ","),
    eventOf("input:5:short_long").eventId .. "," .. eventOf("input:5:long_short").eventId
  )
  combos:sync({ ["input:5"] = { id = 5, type = "button", name = "Stairs" } }, {})
  T.eq("a button that no longer tells them loses them", eventOf("input:5:short_long"), nil)
  T.truthy("and keeps its others", eventOf("input:5:pressed"))
  combos:sync({ ["input:5"] = { id = 5, type = "button", combos = true } }, {})
  combos:sync({ ["input:5"] = { id = 5, type = "switch" } }, {})
  T.eq("a button turned switch loses them too", eventOf("input:5:long_short"), nil)
  T.eq("a button that never told them has none", eventOf("input:1:short_long"), nil)
end

T.section("a button event kept for its programming")
do
  local kept = Inputs:new()
  kept:sync({ ["input:6"] = { id = 6, type = "button", combos = true } }, {})
  local pressed, combo = eventOf("input:6:pressed").eventId, eventOf("input:6:short_long").eventId
  ShimProgramEvent(pressed, { "Turn on Kitchen Light" })
  ShimProgramEvent(combo, { "Turn off Kitchen Light" })
  kept:sync({ ["input:6"] = { id = 6, type = "switch" } }, {})
  T.eq("stays when the input is no longer a button", Select(eventOf("input:6:pressed"), "eventId"), pressed)
  T.eq("as its short then long press does", Select(eventOf("input:6:short_long"), "eventId"), combo)
  ShimProgramEvent(pressed, {})
  ShimProgramEvent(combo, {})
  kept:sync({ ["input:6"] = { id = 6, type = "switch" } }, {})
  T.eq("and goes at the next sync once its programming is gone", eventOf("input:6:pressed"), nil)
  T.eq("its short then long press too", eventOf("input:6:short_long"), nil)
  kept:sync({ ["input:7"] = { id = 7, type = "button" } }, {})
  kept:sync({ ["input:7"] = { id = 7, type = "button" } }, {})
  T.truthy("while a button still there keeps its own", eventOf("input:7:pressed"))
end

T.section("connections are made in the inputs' order")
for _, c in ipairs({
  { type = "switch", of = contact, space = "contact" },
  { type = "button", of = button, space = "button" },
}) do
  local config, want = {}, {}
  for id = 8, 13 do
    config["input:" .. id] = { id = id, type = c.type }
    want[#want + 1] = "input:" .. id
  end
  inputs:sync({}, {})
  S.backwards(function()
    inputs:sync(config, {})
  end)
  local made = TableKeys(bindings:getDynamicBindings(c.space))
  table.sort(made, function(a, b)
    return c.of(a).bindingId < c.of(b).bindingId
  end)
  T.eq("as numbers, not as text: " .. c.type, made, want)
end

T.finish()
