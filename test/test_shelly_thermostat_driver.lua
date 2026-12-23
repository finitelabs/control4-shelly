-- Tests for drivers/shelly_thermostat/driver.lua as a Shelly adapter: the Shelly connection's state shown as the
-- valve's readings, variables and Device Status, a target on the wire, a refused target, a target a Gen1 TRV waits
-- on, the boost commands, and the Shelly lost, unbound and bound again. The conformance run covers what the
-- thermostat library does with the proxy.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_thermostat_driver.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local S = require("shelly_fixtures")

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly_thermostat/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)

local clock = F.virtualClock()

local driver = S.driver("shelly_thermostat")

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
--- The last command sent to the Shelly driver.
local function sent()
  local params = last(5002, "ENTITY_COMMAND")
  return params and DeserializeSafe(params.body)
end
--- The heat setpoint the proxy shows, in Celsius.
local function shownTarget()
  local params = last(5001, "HEAT_SETPOINT_CHANGED")
  return params and tonumber(params.SETPOINT)
end

local updates = {}
function C4:UpdateProperty(name, value)
  updates[name] = value
  Properties[name] = value
end

local PROXY, SHELLY = 5001, 5002
local BLU = { minC = 4, maxC = 30, boostKnown = false }
local GEN1 = { minC = 4, maxC = 31, boostKnown = true }

local ok, err = T.capture(driver.start)
T.truthy("loads and starts", ok, err)
T.eq("waits for the Shelly driver", updates["Driver Status"], "Waiting for thermostat")
T.eq("and asks it for the state", sentTo(SHELLY), { "REFRESH_STATE" })
T.eq("Valve Position there to program, unknown", Variables["Valve Position"], "-1")
T.eq("as Battery is", Variables["Battery"], "-1")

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
T.eq("the target", shownTarget(), 21)
T.eq("heating while the valve is open", last(PROXY, "HVAC_STATE_CHANGED").STATE, "Heat")
T.eq("the temperature output", last(5010, "VALUE_CHANGED").CELSIUS, 19.5)
T.eq("Valve Position", Variables["Valve Position"], "40")
T.eq("Battery", Variables["Battery"], "90")
T.eq("no Boost Active where the valve doesn't say", Variables["Boost Active"], nil)
T.eq("Device Status OK", updates["Device Status"], "OK")
tell(BLU, reading({ valve = 0, errors = { "not_mounted", "battery_low" } }))
T.eq("idle with the valve shut", last(PROXY, "HVAC_STATE_CHANGED").STATE, "Off")
T.eq("the device's errors shown", updates["Device Status"], "not mounted, battery low")
tell(GEN1, reading({ valve = 0, boosting = true }))
T.eq("heating while boosting", last(PROXY, "HVAC_STATE_CHANGED").STATE, "Heat")
T.eq("Boost Active where the valve says", Variables["Boost Active"], "1")
tell(GEN1, reading({ boosting = false }))
T.eq("and when it ends", Variables["Boost Active"], "0")
tell(GEN1, reading({ boosting = true }))
tell({ minC = 4, maxC = 30 }, reading())
T.eq("kept while the valve hasn't said yet", Variables["Boost Active"], "1")
tell(BLU, reading())
T.eq("and cleared where it can't say", Variables["Boost Active"], "0")
local noValve = reading()
noValve.valve = nil
tell(GEN1, noValve)
T.eq("Valve Position reads -1 with no position", Variables["Valve Position"], "-1")
proxied = {}
ReceivedFromProxy(SHELLY, "UPDATE_STATE", { entity = "{", state = "{" })
ReceivedFromProxy(SHELLY, "UPDATE_STATE", { entity = SerializeSafe({ minC = 4 }), state = SerializeSafe(reading()) })
T.eq("a state it can't read changes nothing", #proxied, 0)

T.section("a new target")
tell(GEN1, reading())
proxied = {}
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "40" })
local command = sent() or {}
T.truthy("goes to the Shelly driver with an id", type(command.id) == "number" and command.id > 0)
T.eq("as a target, kept to the valve's limits", command, { op = "target", targetC = 31, id = command.id })
proxied = {}
ReceivedFromProxy(PROXY, "SET_MODE_HVAC", { MODE = "Heat" })
T.eq("Heat sends nothing: it is the valve's one mode", sent(), nil)
tell(GEN1, reading({ targetC = 31 }))

T.section("a BLU TRV's target")
tell(BLU, reading({ targetC = 21 }))
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "18" })
clock.run(60 * 1000)
tell(BLU, reading({ targetC = 21 }))
T.eq("is shown for a minute while the gateway reports the old one", shownTarget(), 18)
tell(BLU, reading({ targetC = 21, currentC = 19.2 }))
T.eq("a new room temperature shows meanwhile", last(5010, "VALUE_CHANGED").CELSIUS, 19.2)
T.eq("with the target still as set", shownTarget(), 18)
clock.run(31 * 1000)
T.eq("then the valve's own shows", shownTarget(), 21)

T.section("a refused target")
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "18" })
local id = sent().id
tell(BLU, reading({ targetC = 21 }), { refused = id - 1, change = "answer" })
T.eq("another command's refusal leaves it shown", shownTarget(), 18)
tell(BLU, reading({ targetC = 21 }), { refused = id, change = "answer" })
T.eq("its own shows the valve's at once", shownTarget(), 21)

T.section("a target waiting for a Gen1 TRV")
tell(GEN1, reading({ targetC = 21 }))
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "22" })
tell(GEN1, reading({ targetC = 21 }), { waiting = 22, change = "answer" })
T.eq("is shown", shownTarget(), 22)
T.eq("Device Status says so", updates["Device Status"], "Target waiting for the valve")
clock.run(10 * 60 * 1000)
tell(GEN1, reading({ targetC = 21 }), { waiting = 22 })
T.eq("with no time limit", shownTarget(), 22)
tell(GEN1, reading({ targetC = 21 }))
T.eq("once sent, it is still shown while the valve takes it", shownTarget(), 22)
T.eq("and Device Status is clear again", updates["Device Status"], "OK")
clock.run(91 * 1000)
T.eq("for the usual time only", shownTarget(), 21)

T.section("boost")
ExecuteCommand("Start Boost", { Minutes = "15" })
T.eq("for the minutes given", sent(), { op = "boost", minutes = 15, id = 0 })
ExecuteCommand("Start Boost", { Minutes = "0" })
T.eq("or the valve's own time", sent(), { op = "boost", id = 0 })
ExecuteCommand("Stop Boost", {})
T.eq("and stopped", sent(), { op = "stop_boost", id = 0 })
ExecuteCommand("Calibrate", {})
T.eq("a calibration", sent(), { op = "calibrate", id = 0 })
Properties["Device Specific Actions"] = "Calibrate"
OnPropertyChanged("Device Specific Actions")
T.eq("also from Device Specific Actions", sent(), { op = "calibrate", id = 0 })
T.eq("which goes back to (Select)", updates["Device Specific Actions"], "(Select)")
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "25" })
tell(GEN1, reading({ targetC = 21 }), { refused = 0, change = "answer" })
T.eq("a refused boost leaves a new target shown", shownTarget(), 25)
tell(GEN1, reading({ targetC = 25 }))

T.section("losing the Shelly")
proxied = {}
ReceivedFromProxy(SHELLY, "UPDATE_DISCONNECT", {})
T.eq("disconnected", updates["Driver Status"], "Disconnected")
T.eq("offline on its proxy", last(PROXY, "CONNECTION").CONNECTED, "false")
proxied = {}
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "21" })
ExecuteCommand("Start Boost", { Minutes = "5" })
ExecuteCommand("Stop Boost", {})
ExecuteCommand("Calibrate", {})
T.eq("commands send nothing while the valve can't be reached", sent(), nil)
tell(GEN1, reading({ targetC = 23.5 }))
T.eq("connected again with its state", updates["Driver Status"], "Connected")
T.eq("online on its proxy", last(PROXY, "CONNECTION").CONNECTED, "true")
OBC[SHELLY](SHELLY, "SHELLY_THERMOSTAT", false)
T.eq("an unbind disconnects it too", updates["Driver Status"], "Disconnected")
proxied = {}
OBC[SHELLY](SHELLY, "SHELLY_THERMOSTAT", true)
T.eq("a bind waits for the valve", updates["Driver Status"], "Waiting for thermostat")
T.eq("and asks for the state", sentTo(SHELLY), { "REFRESH_STATE" })

T.section("bound to another valve")
tell(GEN1, reading({ targetC = 21, boosting = true }))
T.eq("a boost runs on the last one", Variables["Boost Active"], "1")
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "18" })
OBC[SHELLY](SHELLY, "SHELLY_THERMOSTAT", true)
proxied = {}
ExecuteCommand("Start Boost", { Minutes = "5" })
T.eq("a boost before the new valve speaks sends nothing", sent(), nil)
tell(BLU, reading({ targetC = 23.5 }))
T.eq("the last valve's target isn't shown", shownTarget(), 23.5)
T.eq("nor its boost, on a valve that doesn't say", Variables["Boost Active"], "0")
ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "31" })
T.eq("a target is kept to the new valve's limits", sent().targetC, 30)

T.section("Show Only in This Room")
do
  local keep, kept = KeepOnlyInThisRoom, 0
  function KeepOnlyInThisRoom()
    kept = kept + 1
  end
  ExecuteCommand("LUA_ACTION", {
    ACTION = xml:match("<name>Show Only in This Room</name>%s*<command>([%w_]+)</command>"),
  })
  KeepOnlyInThisRoom = keep
  T.eq("keeps the thermostat in the room it is in", kept, 1)
  for _, condition in ipairs({ "DRIVERCENTRAL", "OSS" }) do
    -- driver.xml as the build's tools/preprocess.py run writes it.
    local path = os.tmpname()
    local f = assert(io.open(path, "w"))
    f:write(xml)
    f:close()
    local status = os.execute(
      string.format(
        "python3 -B -c 'import sys, pathlib; sys.path.insert(0, sys.argv[1]); import preprocess; "
          .. "preprocess.process_file(pathlib.Path(sys.argv[2]), {sys.argv[3]})' %q %q %s",
        root .. "/tools",
        path,
        condition
      )
    )
    local built = assert(io.open(path)):read("*a")
    os.remove(path)
    T.truthy("preprocess.py runs for " .. condition, (status == 0 or status == true) and not built:find("#ifn?def"))
    T.truthy(
      "in the " .. condition .. " build",
      (built:match("<actions>(.-)</actions>") or ""):find("<name>Show Only in This Room</name>", 1, true)
    )
  end
  local selection = xml:match("<connection>%s*<id>7000</id>.-</connection>") or ""
  T.truthy("it has a connection for a room", selection:find("<type>7</type>%s*<consumer>False</consumer>"))
  T.truthy(
    "named Selection, facing as a room's thermostat",
    selection:find("<facing>6</facing>%s*<connectionname>Selection</connectionname>")
  )
  for _, class in ipairs({ "TEMPERATURE", "TEMPERATURE_CONTROL" }) do
    T.truthy(
      "which each room with none takes by itself as its " .. class,
      selection:find("<autobind>True</autobind>%s*<classname>" .. class .. "</classname>")
    )
  end
end

for _, how in ipairs(S.STOPS) do
  T.section("a driver " .. how)
  tell(BLU, reading())
  driver.stop(how)
  T.truthy("loads again", T.capture(driver.init))
  T.eq("keeps the last Valve Position", Variables["Valve Position"], "40")
  T.eq("and Battery", Variables["Battery"], "90")
  ShimLateInit()
end

clock.restore()
T.finish()
