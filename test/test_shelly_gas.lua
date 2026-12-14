-- Tests for src/shelly/gas.lua: the Gas contact, the gas variables and events, the valve's variable, and their
-- removal from a device without a gas sensor.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_gas.lua

local T = require("testlib")
require("c4_shim")

function C4:GetCodeItems()
  return { codeitems = {} }
end

local sent = {}
function C4:SendToProxy(idBinding, command)
  sent[#sent + 1] = { id = idBinding, command = command }
end
local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end

local bindings = require("lib.bindings")
local events = require("lib.events")
local values = require("lib.values")
local Gas = require("shelly.gas")

local function shown(name)
  local value = values:getValue(name)
  return value and not value.deleted and Variables[name] or nil
end
local function eventOf(key)
  return Select(events:getEvents(), "gas", "gas:0:" .. key)
end
local function firedNames()
  local byId = {}
  for key, e in pairs(Select(events:getEvents(), "gas") or {}) do
    byId[e.eventId] = key:match("([%a]+)$")
  end
  local out = {}
  for _, id in ipairs(fired) do
    out[#out + 1] = byId[id] or tostring(id)
  end
  fired = {}
  return table.concat(out, ",")
end
local function told()
  local out = {}
  for _, s in ipairs(sent) do
    out[#out + 1] = s.command
  end
  sent = {}
  return table.concat(out, ",")
end

local function reading(alarm, over)
  local status = { id = 0, alarm_state = alarm, sensor_state = "normal", self_test_state = "completed", ppm = 0 }
  for k, v in pairs(over or {}) do
    status[k] = v
  end
  return status
end
local CONFIG = { ["gas:0"] = { id = 0 }, ["valve:0"] = { id = 0 } }

local gas = Gas:new()

T.section("a gas sensor")
gas:sync(CONFIG, { ["gas:0"] = reading("none", { ppm = 100 }), ["valve:0"] = { id = 0, state = "opened" } })
local link = bindings:getDynamicBinding("gas", "gas:0")
T.truthy("a Gas connection", link)
T.eq("a contact sensor", link.class, "CONTACT_SENSOR")
T.eq("named Gas", link.displayName, "Gas")
T.eq("its first state is told as a state", told(), "STATE_CLOSED")
T.eq("the alarm", shown("Gas Alarm"), "none")
T.eq("the concentration", shown("Gas Concentration"), "100")
T.eq("the sensor", shown("Gas Sensor"), "normal")
T.eq("the self-test", shown("Gas Self Test"), "completed")
T.eq("the valve", shown("Gas Valve"), "opened")
T.truthy("and knows it has one", gas.valve)
for _, key in ipairs({ "detected", "heavy", "cleared", "test", "fault" }) do
  T.truthy("a " .. key .. " event", eventOf(key))
end
T.eq("Gas Detected", eventOf("detected").name, "Gas Detected")
T.eq("the first reading fires nothing", firedNames(), "")

T.section("a leak and its end")
gas:changed("gas:0", reading("mild", { ppm = 3000 }))
T.eq("a mild leak opens the contact", told(), "OPENED")
T.eq("and fires Gas Detected", firedNames(), "detected")
T.eq("the concentration follows", shown("Gas Concentration"), "3000")
gas:changed("gas:0", reading("heavy", { ppm = 9000 }))
T.eq("a heavy one keeps it open", told(), "")
T.eq("and fires Gas Heavy Leak only", firedNames(), "heavy")
gas:changed("gas:0", reading("heavy", { ppm = 9100 }))
T.eq("no change, no event", firedNames(), "")
gas:changed("gas:0", reading("none"))
T.eq("the end closes it", told(), "CLOSED")
T.eq("and fires Gas Cleared", firedNames(), "cleared")
gas:changed("gas:0", reading("heavy"))
T.eq("a heavy leak at once is detected and heavy", firedNames(), "detected,heavy")
T.eq("and opens the contact", told(), "OPENED")
gas:changed("gas:0", reading("unknown"))
T.eq("unknown leaves the contact as it was", told(), "")
T.eq("and fires nothing", firedNames(), "")
T.eq("but shows", shown("Gas Alarm"), "unknown")

T.section("a self-test and a fault")
gas:changed("gas:0", reading("test", { self_test_state = "running" }))
T.eq("the test alarm closes the contact", told(), "CLOSED")
T.eq("but a running self-test fires nothing", firedNames(), "")
T.eq("the self-test shows running", shown("Gas Self Test"), "running")
gas:changed("gas:0", reading("none"))
T.eq("its completion fires Gas Self-Test Passed", firedNames(), "test")
T.eq("and the contact stays closed", told(), "")
gas:changed("gas:0", reading("none"))
T.eq("once", firedNames(), "")
gas:changed("gas:0", reading("test", { self_test_state = "completed" }))
T.eq("the test alarm alone fires nothing", firedNames(), "")
gas:changed("gas:0", reading("none"))

gas:changed("gas:0", reading("none", { sensor_state = "fault" }))
T.eq("a fault fires Gas Sensor Fault", firedNames(), "fault")
gas:changed("gas:0", reading("none", { sensor_state = "fault" }))
T.eq("once", firedNames(), "")
gas:changed("gas:0", { id = 0, alarm_state = "none", sensor_state = "normal" })
T.truthy("a concentration the device can't give for now keeps its variable", shown("Gas Concentration"))

T.section("the valve")
gas:changed("valve:0", { id = 0, state = "closing" })
T.eq("follows", shown("Gas Valve"), "closing")

T.section("a bind tells the state")
sent = {}
OBC[link.bindingId](link.bindingId, "CONTACT_SENSOR", true)
T.eq("as a state", told(), "STATE_CLOSED")

T.section("restore")
local again = Gas:new()
again:restore()
T.eq("the connection comes back before the device is reached", again.bindingId, link.bindingId)
T.truthy("and the driver knows it has a gas sensor", again.present)

T.section("a device without one")
gas:sync({ ["switch:0"] = { id = 0 } }, { ["switch:0"] = { id = 0, output = false } })
T.eq("loses the connection", bindings:getDynamicBinding("gas", "gas:0"), nil)
T.eq("its events", eventOf("detected"), nil)
T.eq("its variables", shown("Gas Alarm"), nil)
T.eq("and the valve's", shown("Gas Valve"), nil)
T.falsy("and has none", gas.present)
T.falsy("nor a valve", gas.valve)
gas:changed("gas:0", reading("heavy"))
T.eq("a stray gas status shows nothing", shown("Gas Alarm"), nil)
T.eq("tells nothing", told(), "")
T.eq("and fires nothing", firedNames(), "")

T.section("a gas sensor without a valve")
gas:sync(CONFIG, { ["gas:0"] = reading("none") })
T.truthy("has a gas sensor", gas.present)
T.falsy("and no valve", gas.valve)
gas:changed("valve:0", { id = 0, state = "opened" })
T.truthy("until the device reports one", gas.valve)

T.section("a Shelly Gas with no valve connected")
gas:sync(CONFIG, { ["gas:0"] = reading("none"), ["valve:0"] = { id = 0, state = "not_connected" } })
T.falsy("has no valve to open or close", gas.valve)
T.eq("and shows it as not connected", shown("Gas Valve"), "not_connected")
gas:changed("valve:0", { id = 0, state = "closed" })
T.truthy("a valve connected later is one", gas.valve)
T.eq("and shows its state", shown("Gas Valve"), "closed")
gas:changed("valve:0", { id = 0, state = "not_connected" })
T.falsy("until it is disconnected again", gas.valve)
T.eq("which shows", shown("Gas Valve"), "not_connected")

T.finish()
