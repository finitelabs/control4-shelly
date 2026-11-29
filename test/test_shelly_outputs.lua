-- Tests for src/shelly/outputs.lua: a RELAY connection, variable and events per switch
-- component, kept by component key; commands shown at once and put back when refused.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_outputs.lua

local T = require("testlib")
require("c4_shim")
local deferred = require("deferred")

local sent = {}
function C4:SendToProxy(idBinding, command, params, message)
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
T.eq("variable for Output 1", Variables["OUTPUT_1_STATE"], "0")
T.eq("variable for Output 2", Variables["OUTPUT_2_STATE"], "1")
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
T.eq("and sets the variable", Variables["OUTPUT_1_STATE"], "1")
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
outputs:sync(config2pm({ "  " }), status2pm(true, true))
T.eq("a blank name falls back to the number", ShimDynamicBindings()[b0.bindingId].name, "Output 1")

T.section("commands")
local item = outputs:byNumber(1)
T.eq("byNumber is 1-based", item and item.key, "switch:0")
T.eq("no output 3", outputs:byNumber(3), nil)
sent, calls = {}, {}
RFP[b0.bindingId](b0.bindingId, "OFF", {})
T.eq("OFF sends Switch.Set", calls[1] and calls[1].method, "Switch.Set")
T.truthy("for id 0, off", calls[1].params.id == 0 and calls[1].params.on == false)
T.eq("shown at once", lastSent() and lastSent().command, "OPENED")
calls[1].d:resolve({ was_on = true })
T.eq("kept once the device agrees", Variables["OUTPUT_1_STATE"], "0")

calls = {}
RFP[b0.bindingId](b0.bindingId, "CLOSE", {})
T.eq("CLOSE turns it on", calls[1].params.on, true)
calls[1].d:reject({ code = -103, message = "busy" })
T.eq("a refusal puts it back", lastSent().command, "OPENED")
T.eq("and the variable", Variables["OUTPUT_1_STATE"], "0")

calls = {}
RFP[b0.bindingId](b0.bindingId, "TOGGLE", {})
T.eq("TOGGLE sends Switch.Toggle", calls[1].method, "Switch.Toggle")
T.eq("showing the flip", lastSent().command, "CLOSED")

calls = {}
RFP[b1.bindingId](b1.bindingId, "TRIGGER", { TIME = "1500" })
T.eq("TRIGGER turns on", calls[1].params.on, true)
T.eq("and back after TIME, in seconds", calls[1].params.toggle_after, 1.5)
T.eq("on the second output", calls[1].params.id, 1)
calls = {}
outputs:set(item, true, 0)
T.eq("no toggle_after for no seconds", calls[1].params.toggle_after, nil)

T.section("bind")
sent = {}
OBC[b1.bindingId](b1.bindingId, "RELAY", 1)
T.eq("a new binding gets the state", lastSent() and lastSent().command, "STATE_CLOSED")

T.section("restore")
local again = Outputs:new(call)
again:restore()
T.truthy("saved outputs take commands before the device is reached", again.items["switch:1"])
T.eq("under their saved name", again.items["switch:0"].name, "Output 1")

T.section("removed")
outputs:sync({ ["switch:0"] = { id = 0 } }, { ["switch:0"] = { output = false } })
T.eq("switch:1's connection is gone", binding("switch:1"), nil)
T.eq("from the controller too", ShimDynamicBindings()[b1.bindingId], nil)
T.eq("its events are gone", eventOf("switch:1:on"), nil)
T.eq("its variable is gone", Variables["OUTPUT_2_STATE"], nil)
T.eq("no longer a command target", outputs:byNumber(2), nil)
T.eq("switch:0 kept", binding("switch:0").bindingId, b0.bindingId)

T.finish()
