-- Tests for src/shelly/gas.lua: the Gas contact, the gas variables and events, the valve's variable, and their
-- removal from a device without a gas sensor.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_gas.lua

local T = require("testlib")
require("c4_local")
local S = require("shelly_fixtures")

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
local persist = require("lib.persist")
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
T.eq("the test alarm in a leak leaves the contact open", told(), "")
T.eq("and a running self-test fires nothing", firedNames(), "")
T.eq("the self-test shows running", shown("Gas Self Test"), "running")
gas:changed("gas:0", reading("none"))
T.eq("no leak after it fires Gas Cleared, and its completion Gas Self-Test Passed", firedNames(), "cleared,test")
T.eq("and closes the contact", told(), "CLOSED")
gas:changed("gas:0", reading("none"))
T.eq("once", firedNames(), "")
gas:changed("gas:0", reading("test", { self_test_state = "completed" }))
T.eq("the test alarm alone fires nothing", firedNames(), "")
T.eq("and with no leak leaves the contact closed", told(), "")
gas:changed("gas:0", reading("none"))

gas:changed("gas:0", reading("none", { sensor_state = "fault" }))
T.eq("a fault fires Gas Sensor Fault", firedNames(), "fault")
gas:changed("gas:0", reading("none", { sensor_state = "fault" }))
T.eq("once", firedNames(), "")
gas:changed("gas:0", { id = 0, alarm_state = "none", sensor_state = "normal" })
T.truthy("a concentration the device can't give for now keeps its variable", shown("Gas Concentration"))

T.section("an alarm the sensor can't tell for a while")
--- What a run of alarm states tells the contact and fires, after a first one.
local function run(sensor, ...)
  for _, alarm in ipairs({ ... }) do
    sensor:changed("gas:0", reading(alarm))
  end
  return told() .. " " .. firedNames()
end
run(gas, "mild", "unknown")
T.eq("a leak gone once it can closes the contact and fires Gas Cleared", run(gas, "none"), "CLOSED cleared")
run(gas, "mild", "unknown")
T.eq("the same leak is no new one", run(gas, "mild"), " ")
run(gas, "heavy", "unknown")
T.eq("nor is the same heavy one", run(gas, "heavy"), " ")
run(gas, "mild", "unknown")
T.eq("one that grew meanwhile fires Gas Heavy Leak", run(gas, "heavy"), " heavy")
T.eq("nor one the self-test runs in", run(gas, "test", "heavy"), " ")
run(gas, "none")
do
  -- A sensor just added, still warming up.
  persist:delete("ShellyGas")
  local warming = Gas:new()
  warming:sync(CONFIG, { ["gas:0"] = reading("unknown") })
  T.eq("a first state it can't tell tells nothing", run(warming), " ")
  T.eq("and a leak after it fires", run(warming, "mild"), "STATE_OPENED detected")
  run(warming, "none")
end

T.section("the valve")
gas:changed("valve:0", { id = 0, state = "closing" })
T.eq("follows", shown("Gas Valve"), "closing")

T.section("a bind tells the state")
sent = {}
OBC[link.bindingId](link.bindingId, "CONTACT_SENSOR", true)
T.eq("as a state", told(), "STATE_CLOSED")

T.section("restore")
S.freshPersist()
local again = Gas:new()
again:restore()
T.eq("the connection comes back before the device is reached", again.bindingId, link.bindingId)
T.truthy("and the driver knows it has a gas sensor", again.present)

T.section("a change while the driver was down")
--- The driver stops after one reading and starts again to another.
local function restarted(before, after)
  local old = Gas:new()
  old:restore()
  old:sync(CONFIG, { ["gas:0"] = before })
  told()
  firedNames()
  S.freshPersist()
  local new = Gas:new()
  new:restore()
  new:sync(CONFIG, { ["gas:0"] = after })
  return told() .. " " .. firedNames()
end
T.eq(
  "a heavy leak opens the contact and fires both events",
  restarted(reading("none"), reading("heavy")),
  "OPENED detected,heavy"
)
T.eq("the end of one closes it and fires Gas Cleared", restarted(reading("heavy"), reading("none")), "CLOSED cleared")
do
  local leaking = Gas:new()
  leaking:restore()
  leaking:sync(CONFIG, { ["gas:0"] = reading("mild") })
  T.eq(
    "so does one that ends after a self-test before the restart",
    restarted(reading("test"), reading("none")),
    "CLOSED cleared"
  )
end
T.eq("no change tells and fires nothing", restarted(reading("none"), reading("none")), " ")
T.eq("nor does a leak still there", restarted(reading("mild"), reading("mild")), " ")
T.eq("nor one the sensor can't tell yet", restarted(reading("mild"), reading("unknown")), " ")
T.eq(
  "a self-test that finished fires Gas Self-Test Passed",
  restarted(reading("none", { self_test_state = "running" }), reading("none")),
  " test"
)
T.eq(
  "and a new fault Gas Sensor Fault",
  restarted(reading("none"), reading("none", { sensor_state = "fault" })),
  " fault"
)
do
  local old = Gas:new()
  old:restore()
  old:sync(CONFIG, { ["gas:0"] = reading("mild") })
  S.freshPersist()
  local new = Gas:new()
  new:restore()
  told()
  OBC[new.bindingId](new.bindingId, "CONTACT_SENSOR", true)
  T.eq("a bind before the device is reached tells the state kept", told(), "STATE_OPENED")
  firedNames()
end
do
  local sets, set = 0, persist.set
  persist.set = function(...)
    sets = sets + 1
    return set(...)
  end
  local same = Gas:new()
  same:restore()
  same:sync(CONFIG, { ["gas:0"] = reading("mild") })
  local before = sets
  same:changed("gas:0", reading("mild"))
  T.eq("a reading that changes no state is not stored again", sets, before)
  persist.set = set
end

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

do
  -- Its old leak isn't the next sensor's, even when the driver restarts before that one's first reading.
  Gas:new():sync(CONFIG, {})
  S.freshPersist()
  local new = Gas:new()
  new:restore()
  new:sync(CONFIG, { ["gas:0"] = reading("none") })
  T.eq("a gas sensor added later starts afresh", told() .. " " .. firedNames(), "STATE_CLOSED ")
end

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
