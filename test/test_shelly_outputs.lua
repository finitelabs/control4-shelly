-- Tests for src/shelly/outputs.lua: a RELAY connection, variable and events per switch
-- component, kept by component key; commands shown at once and put back when refused.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_outputs.lua

local T = require("testlib")
require("c4_local")
local S = require("shelly_fixtures")
local deferred = require("deferred")

local sent = {}
-- What the outputs' lights are told, apart from the relays' messages.
local told = {}
function C4:SendToProxy(idBinding, command, params, message)
  if command == "UPDATE_STATE" or command == "UPDATE_DISCONNECT" then
    told[#told + 1] = { id = idBinding, command = command, params = params }
    return
  end
  sent[#sent + 1] = { id = idBinding, command = command, params = params, message = message }
end
local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end

local bindings = require("lib.bindings")
local events = require("lib.events")
local Outputs = require("shelly.outputs")

-- The device: each call is kept with the deferred the test settles.
local calls = {}
local function call(method, params)
  local d = deferred.new()
  calls[#calls + 1] = { method = method, params = params, d = d }
  return d
end

-- Shapes as the mock's 2pm-gen4 profile gives them.
local function config2pm(names)
  names = names or {}
  return {
    ["switch:0"] = { id = 0, name = names[1], in_mode = "follow" },
    ["switch:1"] = { id = 1, name = names[2], in_mode = "detached" },
    ["input:0"] = { id = 0, type = "switch" },
    sys = {},
  }
end
local function status2pm(a, b)
  return { ["switch:0"] = { id = 0, output = a }, ["switch:1"] = { id = 1, output = b } }
end

local function binding(key)
  return bindings:getDynamicBinding("relay", key)
end
local function eventOf(key)
  return Select(events:getEvents(), "relay", key)
end
local function lastSent()
  return sent[#sent]
end

local outputs = Outputs:new(call)

T.section("sync")
outputs:sync(config2pm(), status2pm(false, true))
local b0, b1 = binding("switch:0"), binding("switch:1")
T.truthy("a connection for switch:0", b0)
T.truthy("a connection for switch:1, though detached", b1)
local shim = ShimDynamicBindings()
T.eq("Output 1 is a RELAY", shim[b0.bindingId] and shim[b0.bindingId].class, "RELAY")
T.eq("as a CONTROL provider", shim[b0.bindingId].type .. "/" .. tostring(shim[b0.bindingId].provider), "CONTROL/true")
T.eq("named by number from 1", shim[b0.bindingId].name, "Output 1")
T.eq("the second", shim[b1.bindingId].name, "Output 2")
T.eq("no connection for an input", binding("input:0"), nil)
T.eq("On event named", eventOf("switch:0:on").name, "Output 1 On")
T.eq("Off event described", eventOf("switch:1:off").description, "When Output 2 turns off")
T.eq("variable for Output 1", Variables["Output 1 State"], "0")
T.eq("variable for Output 2", Variables["Output 2 State"], "1")
T.eq("first state fires no event", #fired, 0)
T.truthy(
  "first state sent as STATE_*",
  (function()
    for _, s in ipairs(sent) do
      if s.id == b0.bindingId and s.command == "STATE_OPENED" and s.message == "NOTIFY" then
        return true
      end
    end
  end)()
)

T.section("status")
sent = {}
outputs:changed("switch:0", { id = 0, output = true })
T.eq("a change is sent as CLOSED", lastSent() and lastSent().command, "CLOSED")
T.eq("to Output 1's connection", lastSent().id, b0.bindingId)
T.eq("fires Output 1 On", fired[#fired], eventOf("switch:0:on").eventId)
T.eq("and sets the variable", Variables["Output 1 State"], "1")
local n = #sent
outputs:changed("switch:0", { id = 0, output = true, apower = 12 })
T.eq("the same state again sends nothing", #sent, n)
outputs:changed("switch:0", { id = 0, apower = 3 })
T.eq("a delta without output sends nothing", #sent, n)

T.section("rename")
outputs:sync(config2pm({ "Porch Light" }), status2pm(true, true))
T.eq("same connection id", binding("switch:0").bindingId, b0.bindingId)
T.eq("renamed to the device's name", ShimDynamicBindings()[b0.bindingId].name, "Porch Light")
T.eq("event renamed under the same id", eventOf("switch:0:on").name, "Porch Light On")
T.eq("the commands list it after its number", table.concat(outputs:choices(), ","), "Output 1 (Porch Light),Output 2")
outputs:sync(config2pm({ "  " }), status2pm(true, true))
T.eq("a blank name falls back to the number", ShimDynamicBindings()[b0.bindingId].name, "Output 1")
T.eq("and lists as the number alone", table.concat(outputs:choices(), ","), "Output 1,Output 2")

T.section("commands")
local item = outputs:byChoice("Output 1")
T.eq("a listed choice names its output, numbered from 1", item and item.key, "switch:0")
T.eq("by the number it starts with", Select(outputs:byChoice("Output 2 (Pump)"), "key"), "switch:1")
T.eq("no output 3", outputs:byChoice("Output 3"), nil)
T.eq("nor one from anything the list doesn't give", outputs:byChoice("Pump") or outputs:byChoice("1"), nil)
sent, calls = {}, {}
local firedBefore = #fired
RFP[b0.bindingId](b0.bindingId, "OFF", {})
T.eq("OFF sends Switch.Set", calls[1] and calls[1].method, "Switch.Set")
T.truthy("for id 0, off", calls[1].params.id == 0 and calls[1].params.on == false)
T.eq("shown at once", lastSent() and lastSent().command, "OPENED")
T.eq("the variable waits for the device", Variables["Output 1 State"], "1")
T.eq("and so do the events", #fired, firedBefore)
calls[1].d:resolve({ was_on = true })
outputs:changed("switch:0", { id = 0, output = false })
T.eq("the device's report sets the variable", Variables["Output 1 State"], "0")
T.eq("and fires Off once", fired[#fired], eventOf("switch:0:off").eventId)
T.eq("one event", #fired, firedBefore + 1)
T.eq("the connection already showed it", lastSent().command, "OPENED")

calls, sent = {}, {}
firedBefore = #fired
RFP[b0.bindingId](b0.bindingId, "CLOSE", {})
T.eq("CLOSE turns it on", calls[1].params.on, true)
T.eq("shown at once", lastSent().command, "CLOSED")
local refused = nil
calls[1].d:reject({ code = -103, message = "busy" })
T.eq("a refusal puts the connection back", lastSent().command, "OPENED")
T.eq("the variable never moved", Variables["Output 1 State"], "0")
T.eq("no event for a refused command", #fired, firedBefore)
outputs:set(item, true):next(nil, function(err)
  refused = err
end)
calls[#calls].d:reject({ code = -103, message = "busy" })
T.eq("the refusal reaches the caller", refused and refused.code, -103)

calls = {}
RFP[b0.bindingId](b0.bindingId, "OPEN", {})
T.truthy("OPEN turns it off", calls[1] and calls[1].method == "Switch.Set" and calls[1].params.on == false)
calls[1].d:resolve({ was_on = false })

calls = {}
RFP[b0.bindingId](b0.bindingId, "TOGGLE", {})
T.eq("TOGGLE sends Switch.Toggle", calls[1].method, "Switch.Toggle")
T.eq("showing the flip", lastSent().command, "CLOSED")
calls[1].d:resolve({ was_on = false })
outputs:changed("switch:0", { id = 0, output = true })

T.section("a toggle before the one before it is reported")
do
  outputs:changed("switch:0", { id = 0, output = false })
  sent, calls = {}, {}
  RFP[b0.bindingId](b0.bindingId, "TOGGLE", {})
  RFP[b0.bindingId](b0.bindingId, "TOGGLE", {})
  T.eq("shows the first", Select(sent, 1, "command"), "CLOSED")
  T.eq("then the second", Select(sent, 2, "command"), "OPENED")
  -- A Gen1 energy meter's relay takes only on or off, so each call is made from the state last read.
  local urls, off = {}, { ["switch:0"] = { output = false } }
  for i, c in ipairs(calls) do
    urls[i] = (require("shelly.gen1").request(c.method, c.params, { type = "SHEM" }, {}, off))
  end
  T.eq(
    "and leaves off a relay that takes only on or off",
    table.concat(urls, " "),
    "/relay/0?turn=on /relay/0?turn=off"
  )
  outputs:changed("switch:0", { id = 0, output = false, apower = 0 })
  T.eq("one report for both is the last one's", #sent, 2)
  T.eq("and ends the wait", outputs.items["switch:0"].pending, nil)
  calls = {}
  RFP[b0.bindingId](b0.bindingId, "TOGGLE", {})
  T.eq("a toggle with nothing before it is the device's own", calls[1].method, "Switch.Toggle")
  outputs:changed("switch:0", { id = 0, output = true })
end

T.section("stale echoes")
sent, calls = {}, {}
firedBefore = #fired
RFP[b0.bindingId](b0.bindingId, "OFF", {})
RFP[b0.bindingId](b0.bindingId, "ON", {})
T.eq(
  "OFF then ON shows OPENED then CLOSED",
  (sent[1] and sent[1].command) .. "," .. (sent[2] and sent[2].command),
  "OPENED,CLOSED"
)
outputs:changed("switch:0", { id = 0, output = false })
T.eq("the OFF's echo does not flip the connection back", #sent, 2)
outputs:changed("switch:0", { id = 0, output = true })
T.eq("nor does the ON's", #sent, 2)
T.eq("exactly two events, Off then On", #fired - firedBefore, 2)
T.eq("Off first", fired[firedBefore + 1], eventOf("switch:0:off").eventId)
T.eq("then On", fired[firedBefore + 2], eventOf("switch:0:on").eventId)
T.eq("the variable ends on", Variables["Output 1 State"], "1")

sent = {}
RFP[b0.bindingId](b0.bindingId, "OFF", {})
local realTime = os.time
local now = realTime()
os.time = function()
  return now + Outputs.PENDING_S
end
outputs:changed("switch:0", { id = 0, output = true, apower = 1 })
outputs:changed("switch:0", { id = 0, output = true })
os.time = realTime
T.eq("a pending command that outlasts the window gives way to the device", lastSent().command, "CLOSED")

T.section("a command the device never confirms")
local function pendingTimer(key)
  return Timer["ShellyOutputPending" .. key] ~= nil
end
outputs:changed("switch:0", { id = 0, output = true })
T.falsy("a confirmed command leaves no timer", pendingTimer("switch:0"))
-- ON to an output that is on: the device answers and reports nothing, as nothing changed.
sent, calls = {}, {}
firedBefore = #fired
RFP[b0.bindingId](b0.bindingId, "ON", {})
calls[1].d:resolve({ was_on = true })
T.eq("ON while on shows nothing new", #sent, 0)
outputs:changed("switch:0", { id = 0, output = false })
T.eq("a wall switch off right after it shows on the connection", lastSent() and lastSent().command, "OPENED")
T.eq("and fires Off", fired[#fired], eventOf("switch:0:off").eventId)
T.eq("once", #fired - firedBefore, 1)
sent = {}
RFP[b0.bindingId](b0.bindingId, "GET_STATE", {})
T.eq("GET_STATE agrees", lastSent().command, "STATE_OPENED")

-- ON sent again while the first ON, which changed nothing, is still waited on: neither changes the output.
outputs:changed("switch:0", { id = 0, output = true })
sent, calls = {}, {}
RFP[b0.bindingId](b0.bindingId, "ON", {})
RFP[b0.bindingId](b0.bindingId, "ON", {})
calls[1].d:resolve({ was_on = true })
calls[2].d:resolve({ was_on = true })
T.eq("ON twice while on shows nothing new", #sent, 0)
outputs:changed("switch:0", { id = 0, output = false })
T.eq("a wall switch off after the repeated ON shows at once", lastSent() and lastSent().command, "OPENED")
T.falsy("and ends the wait", pendingTimer("switch:0"))

-- A Gen1 relay may answer a command and stay as it was, and then reports nothing.
sent, calls = {}, {}
RFP[b0.bindingId](b0.bindingId, "ON", {})
calls[1].d:resolve({})
T.eq("ON shows CLOSED at once", lastSent().command, "CLOSED")
T.truthy("and waits for the device's report", pendingTimer("switch:0"))
ShimFireTimers("ShellyOutputPendingswitch:0")
T.eq("with no report the connection goes back to the device's state", lastSent().command, "OPENED")
T.eq("the variable never moved", Variables["Output 1 State"], "0")
T.eq("nothing is pending", outputs.items["switch:0"].pending, nil)
sent = {}
outputs:changed("switch:0", { id = 0, output = false, apower = 0 })
T.eq("and a later report of the same state shows nothing", #sent, 0)

sent, calls = {}, {}
RFP[b0.bindingId](b0.bindingId, "ON", {})
calls[1].d:reject({ code = -103, message = "busy" })
T.eq("a refusal puts it back", lastSent().command, "OPENED")
T.falsy("and ends the wait", pendingTimer("switch:0"))

sent, calls = {}, {}
RFP[b0.bindingId](b0.bindingId, "ON", {})
RFP[b0.bindingId](b0.bindingId, "OFF", {})
ShimFireTimers("ShellyOutputPendingswitch:0")
T.eq("the wait of an earlier command ends nothing of a later one", lastSent().command, "OPENED")
T.eq("with nothing pending after it", outputs.items["switch:0"].pending, nil)
outputs:changed("switch:0", { id = 0, output = true })
outputs:changed("switch:0", { id = 0, output = false })

sent, calls = {}, {}
RFP[b1.bindingId](b1.bindingId, "OFF", {})
T.truthy("a wait runs for switch:1", pendingTimer("switch:1"))

T.section("offline and unknown")
local offline = false
local guarded = Outputs:new(call, function()
  return not offline
end)
guarded:sync({ ["switch:0"] = { id = 0 }, ["switch:1"] = { id = 1 } }, { ["switch:0"] = { output = false } })
local g0 = guarded.items["switch:0"]
offline = true
sent, calls = {}, {}
firedBefore = #fired
local offlineErr = nil
guarded:set(g0, true):next(nil, function(err)
  offlineErr = err
end)
T.eq("nothing is sent while offline", #calls, 0)
T.eq("nothing is shown", #sent, 0)
T.eq("no event", #fired, firedBefore)
T.eq("the caller hears why", offlineErr and offlineErr.code, -1)
T.eq("the variable stays", Variables["Output 1 State"], "0")
offline = false
local g1 = guarded.items["switch:1"]
T.eq("an output the device has not reported is unknown", g1.state, nil)
guarded:set(g1, true)
T.eq("nothing is shown for an unknown output", #sent, 0)
calls[#calls].d:reject({ code = -103, message = "busy" })
T.eq("a refused command leaves it unknown", g1.state, nil)
T.eq("and its connection untouched", #sent, 0)
T.eq("and nothing shown", g1.shown, nil)
guarded:changed("switch:1", { id = 1, output = false })
T.eq("the first report after that fires no event", #fired, firedBefore)

T.section("get state")
sent = {}
RFP[g0.bindingId](g0.bindingId, "GET_STATE", {})
T.eq("GET_STATE answers with the shown state", lastSent() and lastSent().command, "STATE_OPENED")
T.eq("as a notify to the connection", lastSent().id, g0.bindingId)
guarded.items["switch:1"].shown = nil
sent = {}
RFP[guarded.items["switch:1"].bindingId](guarded.items["switch:1"].bindingId, "GET_STATE", {})
T.eq("no answer while the state is unknown", #sent, 0)
guarded.items["switch:1"].shown = false
sent = {}
RFP[guarded.items["switch:1"].bindingId](guarded.items["switch:1"].bindingId, "GET_STATE", {})
T.eq("answered once its state is known", lastSent() and lastSent().command, "STATE_OPENED")

calls = {}
RFP[b1.bindingId](b1.bindingId, "TRIGGER", { TIME = "1500" })
T.eq("TRIGGER turns on", calls[1].params.on, true)
T.eq("and back after TIME, in seconds", calls[1].params.toggle_after, 1.5)
T.eq("on the second output", calls[1].params.id, 1)
calls = {}
RFP[b1.bindingId](b1.bindingId, "TRIGGER", { TIME = "1500,0" })
T.eq("TIME in the controller's locale", calls[1] and calls[1].params.toggle_after, 1.5)
calls = {}
outputs:set(item, true, 0)
T.eq("no toggle_after for no seconds", calls[1].params.toggle_after, nil)

T.section("bind")
sent = {}
local shownOn1 = guarded.items["switch:1"].shown
OBC[b1.bindingId](b1.bindingId, "RELAY", 1)
T.eq("a new binding gets the state", lastSent() and lastSent().command, shownOn1 and "STATE_CLOSED" or "STATE_OPENED")
sent = {}
guarded.items["switch:1"].shown = nil
OBC[b1.bindingId](b1.bindingId, "RELAY", 1)
T.eq("nothing while the state is unknown", #sent, 0)
guarded.items["switch:1"].shown = shownOn1
sent = {}
OBC[b1.bindingId](b1.bindingId, "RELAY", 0)
T.eq("an unbind gets nothing", #sent, 0)

T.section("an output as a light")
do
  local reachable = true
  local lit = Outputs:new(call, function()
    return reachable
  end)
  local function light(id)
    return bindings:getDynamicBinding("output_light", "switch:" .. id)
  end
  local function last()
    local t = told[#told]
    if not t or t.command ~= "UPDATE_STATE" then
      return t and t.command
    end
    return DeserializeSafe(t.params.state), DeserializeSafe(t.params.light)
  end
  local function send(on)
    RFP[light(0).bindingId](
      light(0).bindingId,
      "ENTITY_COMMAND",
      { body = SerializeSafe({ on = on, brightness = 100 }) }
    )
  end
  told = {}
  lit:sync(config2pm({ "Porch" }), {
    ["switch:0"] = { id = 0, output = true, apower = 12.5, aenergy = { total = 1500 } },
  })
  local id = light(0).bindingId
  T.eq("a connection of its own", ShimDynamicBindings()[id].class, "SHELLY_LIGHT")
  T.eq("named after the output", ShimDynamicBindings()[id].name, "Porch Light")
  RFP[id](id, "REFRESH_STATE", {})
  local state, info = last()
  T.eq("on, with its power and energy", state, { on = true, brightness = 100, power = 12.5, energy = 1.5 })
  T.eq("which doesn't dim", info.dims, false)
  RFP[light(1).bindingId](light(1).bindingId, "REFRESH_STATE", {})
  T.eq("an output not reported yet can't be reached", last(), "UPDATE_DISCONNECT")

  calls, sent, told = {}, {}, {}
  send(false)
  T.eq("its OFF goes to the output", { calls[1].method, calls[1].params.on }, { "Switch.Set", false })
  T.eq("and shows on the relay connection", lastSent().command, "OPENED")
  send(true)
  lit:changed("switch:0", { id = 0, output = false })
  T.eq("the echo of an OFF before an ON doesn't turn the light off", last().on, true)
  lit:changed("switch:0", { id = 0, output = true })
  lit:changed("switch:0", { id = 0, output = false })
  T.eq("a wall switch does", last().on, false)

  calls = {}
  send(true)
  calls[1].d:reject({ code = -103, message = "busy" })
  T.eq("a refusal puts the light back", last().on, false)
  told = {}
  send(true)
  ShimFireTimers("ShellyOutputPendingswitch:0")
  T.eq("and so does no report", last().on, false)
  calls = {}
  RFP[id](id, "ENTITY_COMMAND", { body = "{" })
  T.eq("a command it can't read sends nothing", #calls, 0)

  told = {}
  OBC[id](id, "SHELLY_LIGHT", true)
  T.eq("a bind gets the state", last().on, false)
  reachable = false
  lit:lost()
  T.eq("a lost Shelly takes it offline", last(), "UPDATE_DISCONNECT")
  calls, told = {}, {}
  send(true)
  T.eq("where a command isn't sent", #calls, 0)
  T.eq("and the light hears it's offline", last(), "UPDATE_DISCONNECT")
  reachable = true

  local gone = light(1).bindingId
  told = {}
  lit:sync({ ["switch:0"] = { id = 0 } }, { ["switch:0"] = { output = false } })
  T.eq("an output that is gone takes its light's connection", { light(1), ShimDynamicBindings()[gone] }, {})
  T.eq("telling the light first", { told[1].id, told[1].command }, { gone, "UPDATE_DISCONNECT" })
  T.eq("the one still there keeps its own", light(0).bindingId, id)
  lit:sync(config2pm(), status2pm(false, false))
end

T.section("restore")
S.freshPersist()
local again = Outputs:new(call)
again:restore()
T.truthy("saved outputs take commands before the device is reached", again.items["switch:1"])
T.eq("under their saved name", again.items["switch:0"].name, "Output 1")

T.section("removed")
local onId = eventOf("switch:1:on").eventId
ShimProgramEvent(onId, { "Turn on Kitchen Light" })
outputs:sync({ ["switch:0"] = { id = 0 } }, { ["switch:0"] = { output = false } })
T.eq("switch:1's connection is gone", binding("switch:1"), nil)
T.eq("from the controller too", ShimDynamicBindings()[b1.bindingId], nil)
T.eq("its event with programming is kept", eventOf("switch:1:on") and eventOf("switch:1:on").eventId, onId)
T.eq("the one without is gone", eventOf("switch:1:off"), nil)
T.eq("its variable is gone", Variables["Output 2 State"], nil)
T.eq("no longer a command target", outputs:byChoice("Output 2"), nil)
T.eq("nor listed", table.concat(outputs:choices(), ","), "Output 1")
T.eq("switch:0 kept", binding("switch:0").bindingId, b0.bindingId)
T.falsy("and the removed output's wait is ended", pendingTimer("switch:1"))
ShimProgramEvent(onId, {})
outputs:sync({ ["switch:0"] = { id = 0 } }, { ["switch:0"] = { output = false } })
T.eq("a kept event goes at the next sync once its programming is gone", eventOf("switch:1:on"), nil)
T.truthy("while an output still there keeps its own", eventOf("switch:0:on"))

T.section("connections are made in the outputs' order")
do
  local config, want = {}, {}
  for id = 0, 11 do
    config["switch:" .. id] = { id = id }
    want[#want + 1] = "switch:" .. id
  end
  outputs:sync({}, {})
  S.backwards(function()
    outputs:sync(config, {})
  end)
  local made = TableKeys(bindings:getDynamicBindings(Outputs.BINDINGS_NAMESPACE))
  table.sort(made, function(a, b)
    return binding(a).bindingId < binding(b).bindingId
  end)
  T.eq("as numbers, not as text", made, want)
end

T.finish()
