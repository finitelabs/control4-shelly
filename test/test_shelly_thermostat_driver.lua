-- Tests for drivers/shelly_thermostat/driver.lua: the thermostat proxy told a valve's readings, its capabilities and
-- scale, a new target held until the valve reports it, the boost commands, and the thermostat online and offline
-- with the Shelly.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_thermostat_driver.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly_thermostat/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)

local proxied = {}
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params or {} }
end
local function sentTo(id)
  local out = {}
  for _, p in ipairs(proxied) do
    if p.id == id then
      out[#out + 1] = p.command
    end
  end
  return out
end
local function last(id, command)
  for i = #proxied, 1, -1 do
    if proxied[i].id == id and proxied[i].command == command then
      return proxied[i].params
    end
  end
end
local function count(id, command)
  local n = 0
  for _, p in ipairs(proxied) do
    if p.id == id and p.command == command then
      n = n + 1
    end
  end
  return n
end
--- The last command sent to the Shelly driver.
local function sent()
  local params = last(5002, "ENTITY_COMMAND")
  return params and DeserializeSafe(params.body)
end

local updates = {}
function C4:UpdateProperty(name, value)
  updates[name] = value
  Properties[name] = value
end

local PROXY, SHELLY, TEMPERATURE = 5001, 5002, 5010
local BLU = { minC = 4, maxC = 30, boostKnown = false }
local GEN1 = { minC = 4, maxC = 31, boostKnown = true }

local function start()
  proxied = {}
  OnDriverInit()
  ShimLateInit()
end

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly_thermostat/driver.lua", "oss")
  start()
end)
T.truthy("loads and starts", ok, err)
T.eq("waits for the Shelly driver", updates["Driver Status"], "Waiting for thermostat")
T.eq("offline on its proxy", last(PROXY, "ONLINE_CHANGED").STATE, false)
T.eq("shows the project's scale", last(PROXY, "SCALE_CHANGED").SCALE, "C")
T.eq("and asks the Shelly driver for the state", sentTo(SHELLY), { "REFRESH_STATE" })

local function tell(entity, state, extra)
  local params = { entity = SerializeSafe(entity), state = SerializeSafe(state), change = "report" }
  for k, v in pairs(extra or {}) do
    params[k] = v
  end
  ReceivedFromProxy(SHELLY, "UPDATE_STATE", params)
end

local function reading(over)
  local state = { currentC = 19.5, targetC = 21, valve = 40, battery = 90, errors = {} }
  for k, v in pairs(over or {}) do
    state[k] = v
  end
  return state
end

T.section("the Shelly driver's state")
proxied = {}
tell(BLU, reading())
T.eq("connects the thermostat", updates["Driver Status"], "Connected")
T.eq("online on its proxy", last(PROXY, "ONLINE_CHANGED").STATE, true)
T.eq("heat is its one mode", last(PROXY, "ALLOWED_HVAC_MODES_CHANGED").MODES, "Heat")
T.eq("with no holds", last(PROXY, "ALLOWED_HOLD_MODES_CHANGED").MODES, "Off")
T.eq("its target's limits in both scales, as text", last(PROXY, "DYNAMIC_CAPABILITIES_CHANGED"), {
  SETPOINT_HEAT_MIN_C = "4",
  SETPOINT_HEAT_MAX_C = "30",
  SETPOINT_HEAT_MIN_F = "40",
  SETPOINT_HEAT_MAX_F = "86",
})
T.eq("the temperature, in Celsius", last(PROXY, "TEMPERATURE_CHANGED"), { TEMPERATURE = "19.5", SCALE = "C" })
T.eq("the target", last(PROXY, "HEAT_SETPOINT_CHANGED"), { SETPOINT = "21", SCALE = "C" })
T.eq("heating while the valve is open", last(PROXY, "HVAC_STATE_CHANGED").STATE, "Heat")
T.eq("in Heat", last(PROXY, "HVAC_MODE_CHANGED").MODE, "Heat")
T.eq("the temperature output", last(TEMPERATURE, "VALUE_CHANGED").CELSIUS, 19.5)
T.eq("VALVE_POSITION", Variables["VALVE_POSITION"], "40")
T.eq("BATTERY_LEVEL", Variables["BATTERY_LEVEL"], "90")
T.eq("no BOOST_ACTIVE where the valve doesn't say", Variables["BOOST_ACTIVE"], nil)
T.eq("Device Status OK", updates["Device Status"], "OK")
proxied = {}
tell(BLU, reading({ valve = 0, errors = { "not_mounted", "battery_low" } }))
T.eq("the same limits aren't told again", count(PROXY, "DYNAMIC_CAPABILITIES_CHANGED"), 0)
T.eq("idle with the valve shut", last(PROXY, "HVAC_STATE_CHANGED").STATE, "Off")
T.eq("the device's errors shown", updates["Device Status"], "not mounted, battery low")
proxied = {}
ReceivedFromProxy(SHELLY, "UPDATE_STATE", { entity = "{", state = "{" })
T.eq("a state it can't read changes nothing", #proxied, 0)

T.section("a new target")
tell(BLU, reading())
proxied = {}
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "22.3", FAHRENHEIT = "72", KELVIN = "295" })
local command = sent()
T.eq("goes to the Shelly driver on the half degree", command and command.op .. " " .. command.targetC, "target 22.5")
T.eq("and shows at once", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "22.5")
proxied = {}
tell(BLU, reading({ currentC = 19.6 }))
T.eq("a report before the valve takes it keeps it shown", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "22.5")
tell(BLU, reading({ targetC = 22.5 }))
tell(BLU, reading({ targetC = 21 }))
T.eq("once the valve reports it, a later change shows", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "21")
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "40" })
T.eq("kept to what the valve takes", sent().targetC, 30)

T.section("a target the valve doesn't report")
tell(BLU, reading({ targetC = 30 }))
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "18" })
ShimFireTimers()
T.eq("shows the valve's own once the wait is over", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "30")

T.section("a refused target")
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "18" })
local id = sent().id
proxied = {}
tell(BLU, reading({ targetC = 30 }), { refused = id, change = "answer" })
T.eq("shows the valve's own at once", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "30")
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "18" })
proxied = {}
tell(BLU, reading({ targetC = 30 }), { refused = id - 1, change = "answer" })
T.eq("another command's refusal leaves it shown", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "18")
tell(BLU, reading({ targetC = 18 }))

T.section("steps")
ReceivedFromProxy(PROXY, "INC_SETPOINT_HEAT", {})
T.eq("up half a degree Celsius", sent().targetC, 18.5)
ReceivedFromProxy(PROXY, "DEC_SETPOINT_HEAT", {})
T.eq("from the target shown", sent().targetC, 18)

T.section("Fahrenheit")
ReceivedFromProxy(PROXY, "SET_SCALE", { SCALE = "FAHRENHEIT" })
T.eq("the proxy is told the scale picked", last(PROXY, "SCALE_CHANGED").SCALE, "F")
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "22", FAHRENHEIT = "73" })
T.eq("a target is read from the Fahrenheit the proxy shows", sent().targetC, 23)
ReceivedFromProxy(PROXY, "INC_SETPOINT_HEAT", {})
T.eq("a step is a degree Fahrenheit", sent().targetC, 23.5)
ReceivedFromProxy(PROXY, "SET_SCALE", { SCALE = "CELSIUS" })
tell(BLU, reading({ targetC = 23.5 }))

T.section("modes")
proxied = {}
ReceivedFromProxy(PROXY, "SET_MODE_HVAC", { MODE = "Off" })
T.eq("Off sends nothing: the valve only heats", sent(), nil)
T.eq("and the proxy is shown Heat again", last(PROXY, "HVAC_MODE_CHANGED").MODE, "Heat")
ReceivedFromProxy(PROXY, "SET_MODE_HOLD", { MODE = "Permanent" })
T.eq("there are no holds", last(PROXY, "HOLD_MODE_CHANGED").MODE, "Off")

T.section("boost")
ExecuteCommand("Start Boost", { Minutes = "15" })
T.eq("for the minutes given", sent().op .. " " .. sent().minutes, "boost 15")
ExecuteCommand("Start Boost", { Minutes = "0" })
T.eq("or the valve's own time", sent().minutes, nil)
ExecuteCommand("Stop Boost", {})
T.eq("and stopped", sent().op, "stop_boost")
tell(GEN1, reading({ boosting = true }))
T.eq("BOOST_ACTIVE where the valve says", Variables["BOOST_ACTIVE"], "1")
tell(GEN1, reading({ boosting = false }))
T.eq("and when it ends", Variables["BOOST_ACTIVE"], "0")
T.eq("a valve that takes more tells its limits", last(PROXY, "DYNAMIC_CAPABILITIES_CHANGED").SETPOINT_HEAT_MAX_C, "31")

T.section("losing the Shelly")
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "20" })
proxied = {}
ReceivedFromProxy(SHELLY, "UPDATE_DISCONNECT", {})
T.eq("disconnected", updates["Driver Status"], "Disconnected")
T.eq("offline on its proxy", last(PROXY, "ONLINE_CHANGED").STATE, false)
proxied = {}
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "21" })
ExecuteCommand("Start Boost", { Minutes = "5" })
T.eq("commands send nothing while the valve can't be reached", sent(), nil)
proxied = {}
tell(GEN1, reading({ targetC = 23.5 }))
T.eq("a target sent before the loss is not held after it", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "23.5")
T.eq("and the valve's limits are told again", count(PROXY, "DYNAMIC_CAPABILITIES_CHANGED"), 1)
OBC[SHELLY](SHELLY, "SHELLY_THERMOSTAT", false)
T.eq("an unbind disconnects it too", updates["Driver Status"], "Disconnected")
proxied = {}
OBC[SHELLY](SHELLY, "SHELLY_THERMOSTAT", true)
T.eq("a bind asks for the state", sentTo(SHELLY), { "REFRESH_STATE" })
tell(GEN1, reading())
T.eq("and the next valve's limits are told", count(PROXY, "DYNAMIC_CAPABILITIES_CHANGED"), 1)

T.section("bound to another valve")
tell(GEN1, reading({ targetC = 21 }))
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "18" })
proxied = {}
OBC[SHELLY](SHELLY, "SHELLY_THERMOSTAT", true)
ReceivedFromProxy(PROXY, "INC_SETPOINT_HEAT", {})
T.eq("a step before the new valve speaks sends nothing", sent(), nil)
tell(GEN1, reading({ targetC = 23.5 }))
T.eq("the last valve's pending target isn't shown", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "23.5")

T.section("a valve with no position")
tell(GEN1, reading({ valve = 40 }))
local noValve = reading()
noValve.valve = nil
tell(GEN1, noValve)
T.eq("VALVE_POSITION reads -1", Variables["VALVE_POSITION"], "-1")

T.section("a target waiting for a Gen1 TRV")
tell(GEN1, reading({ targetC = 21 }))
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "22" })
proxied = {}
tell(GEN1, reading({ targetC = 21 }), { waiting = 22, change = "answer" })
T.eq("is shown", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "22")
T.eq("Device Status says so", updates["Device Status"], "Target waiting for the valve")
ShimFireTimers()
T.eq("with no time limit", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "22")
tell(GEN1, reading({ targetC = 21 }), { waiting = 22 })
tell(GEN1, reading({ targetC = 21 }))
T.eq("once sent, it is still shown while the valve takes it", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "22")
T.eq("and Device Status is clear again", updates["Device Status"], "OK")
ShimFireTimers()
T.eq("for the usual time only", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "21")
tell(GEN1, reading({ targetC = 21 }), { waiting = 22 })
tell(GEN1, reading({ targetC = 22 }))
T.eq("and the valve's report ends the wait", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "22")
tell(GEN1, reading({ targetC = 20 }))
T.eq("so a later change shows", last(PROXY, "HEAT_SETPOINT_CHANGED").SETPOINT, "20")

T.section("a Fahrenheit project")
ShimSetTemperatureScale("FAHRENHEIT")
start()
T.eq("shows Fahrenheit", last(PROXY, "SCALE_CHANGED").SCALE, "F")
ShimResetTemperatureScale()

T.finish()
