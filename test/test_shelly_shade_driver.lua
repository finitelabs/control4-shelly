-- Tests for drivers/shelly_shade/driver.lua's side of the Shelly connection that lib.blind's own tests leave out:
-- Calibrated, Calibrate and its Device Specific Actions entry, a tilt shown as a louver, the shade online and offline
-- with the Shelly, and its variables kept through a driver update and a restart.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_shade_driver.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local S = require("shelly_fixtures")

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly_shade/driver.xml")):read("*a")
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

local updates = {}
function C4:UpdateProperty(name, value)
  updates[name] = value
  Properties[name] = value
end

local PROXY, SHELLY = 5001, 5002

local driver = S.driver("shelly_shade")
local ok, err = T.capture(driver.start)
T.truthy("loads and starts", ok, err)
T.eq("disconnected until the Shelly driver speaks", updates["Driver Status"], "Disconnected")
T.eq("offline on its proxy", last(PROXY, "ONLINE_CHANGED").STATE, false)
T.eq("and asks the Shelly driver for the state", sentTo(SHELLY), { "REFRESH_STATE" })

local LIFT = { aspect = "lift", position = true, go = true, stop = true, ends = true, calibrated = true }

local function tell(entity, state, change)
  ReceivedFromProxy(SHELLY, "UPDATE_STATE", {
    entity = SerializeSafe(entity),
    state = SerializeSafe(state),
    change = change or "snapshot",
  })
end

T.section("the Shelly driver's state")
proxied = {}
tell(LIFT, { level = 40, moving = "stopped" })
T.eq("connects the shade", updates["Driver Status"], "Connected")
T.eq("online on its proxy", last(PROXY, "ONLINE_CHANGED").STATE, true)
T.eq("shows it calibrated", updates["Calibrated"], "Yes")
T.eq("and tells the proxy its level", last(PROXY, "STOPPED").LEVEL, 40)
T.eq("with no power or energy on a cover that isn't metered", { Variables["Power"], Variables["Energy"] }, {})
tell(LIFT, { level = 60, moving = "opening", power = 142.46, energy = 1.2346 }, "report")
T.eq("its power in W to 0.1", Variables["Power"], "142.5")
T.eq("its energy in kWh to 0.001", Variables["Energy"], "1.235")
tell(LIFT, { level = 40, moving = "stopped" }, "report")
T.eq("a state with no reading keeps both", { Variables["Power"], Variables["Energy"] }, { "142.5", "1.235" })
local uncalibrated = { aspect = "lift", position = false, go = false, stop = true, ends = true, calibrated = false }
tell(uncalibrated, { moving = "stopped" })
T.eq("a cover that lost its position is not calibrated", updates["Calibrated"], "No")
T.eq("and the proxy is told it has no level", last(PROXY, "SET_HAS_LEVEL").HAS_LEVEL, false)
local log = require("lib.logging")
local warned = {}
local warn = log.warn
function log:warn(text, ...)
  warned[#warned + 1] = string.format(text, ...)
end
local stopped = {}
for k, v in pairs(uncalibrated) do
  stopped[k] = v
end
stopped.calibrationStopped = "implausible_power_consumption_in_close_dir"
tell(stopped, { moving = "stopped" })
T.eq(
  "a calibration that stopped says why",
  updates["Calibrated"],
  "No: calibration stopped (the motor's power draw looked wrong while closing; check the motor and its wiring)"
)
T.eq("and logs it", #warned, 1)
T.contains("with the device's reason", warned[1], "implausible_power_consumption_in_close_dir")
tell(stopped, { moving = "stopped" })
T.eq("once", #warned, 1)
stopped.calibrationStopped = "something_new"
tell(stopped, { moving = "stopped" })
T.eq(
  "a reason it doesn't know shows as the device gives it",
  updates["Calibrated"],
  "No: calibration stopped (something_new)"
)
tell(uncalibrated, { moving = "stopped" })
T.eq("until the next calibration starts", updates["Calibrated"], "No")
tell(LIFT, { level = 40, moving = "stopped" })
T.eq("or succeeds", updates["Calibrated"], "Yes")
log.warn = warn
tell(uncalibrated, { moving = "stopped" })
proxied = {}
ReceivedFromProxy(SHELLY, "UPDATE_STATE", { entity = "{", state = "{" })
T.eq("a state it can't read changes nothing", #proxied, 0)

T.section("Calibrate")
proxied = {}
ExecuteCommand("Calibrate", {})
T.eq("asks the Shelly driver to calibrate the cover", sentTo(SHELLY), { "CALIBRATE" })
proxied = {}
updates["Device Specific Actions"] = nil
Properties["Device Specific Actions"] = "Calibrate"
OnPropertyChanged("Device Specific Actions")
T.eq("so does picking it in Device Specific Actions", sentTo(SHELLY), { "CALIBRATE" })
T.eq("which goes back to (Select)", updates["Device Specific Actions"], "(Select)")

T.section("commands")
tell(LIFT, { level = 40, moving = "stopped" })
proxied = {}
ReceivedFromProxy(PROXY, "SET_LEVEL_TARGET", { LEVEL_TARGET = "70" })
local body = DeserializeSafe(last(SHELLY, "ENTITY_COMMAND").body)
T.eq("a level goes to the Shelly driver as a command", body.op .. " " .. body.level, "go 70")

T.section("losing the Shelly")
proxied = {}
ReceivedFromProxy(SHELLY, "UPDATE_DISCONNECT", {})
T.eq("disconnected", updates["Driver Status"], "Disconnected")
T.eq("offline on its proxy", last(PROXY, "ONLINE_CHANGED").STATE, false)
proxied = {}
ExecuteCommand("Calibrate", {})
T.eq("Calibrate asks nothing while the cover can't be reached", sentTo(SHELLY), {})
tell(LIFT, { level = 40, moving = "stopped" })
OBC[SHELLY](SHELLY, "SHELLY_SHADE", false)
T.eq("an unbind disconnects it too", updates["Driver Status"], "Disconnected")
proxied = {}
OBC[SHELLY](SHELLY, "SHELLY_SHADE", true)
T.eq("a bind asks for the state", sentTo(SHELLY), { "REFRESH_STATE" })

T.section("bound to another cover")
tell(LIFT, { level = 40, moving = "stopped", power = 92, energy = 3.5 })
T.eq("its own power and energy", { Variables["Power"], Variables["Energy"] }, { "92", "3.5" })
OBC[SHELLY](SHELLY, "SHELLY_SHADE", false)
OBC[SHELLY](SHELLY, "SHELLY_SHADE", true)
tell(LIFT, { level = 40, moving = "stopped" })
T.eq("not the last one's, when it isn't metered", { Variables["Power"], Variables["Energy"] }, { "0", "0" })

T.section("a Gen1 roller, which gives a new position only once it stops")
do
  local Gen1, Shades = require("shelly.gen1"), require("shelly.shades")
  --- The shade told a Gen1 roller's status, as the Shelly driver tells it.
  local function roller(status, change)
    local item = { key = "cover:0", cover = "cover:0", aspect = "lift", id = 0, status = Gen1.cover(status, 0) }
    tell(Shades.info(item), Shades.state(item), change)
  end
  --- What the proxy was told of moves since last asked, as "MOVING 0>100".
  local function moves()
    local out = {}
    for _, p in ipairs(proxied) do
      if p.id == PROXY and (p.command == "MOVING" or p.command == "STOPPED") then
        local to = p.params.LEVEL_TARGET
        out[#out + 1] = string.format("%s %s%s", p.command, tostring(p.params.LEVEL), to and (">" .. to) or "")
      end
    end
    proxied = {}
    return out
  end
  --- It moves for a while: its power changes from one status to the next, and each read finds it still on its way.
  local function travels(state, from)
    for i = 1, 4 do
      roller({ state = state, positioning = true, current_pos = from, power = 90 + i }, "report")
      ShimFireTimers("Blind5001Quiet")
      roller({ state = state, positioning = true, current_pos = from, power = 95 + i }, "answer")
    end
  end

  roller({ state = "stop", positioning = true, current_pos = 0, power = 0 }, "snapshot")
  moves()
  travels("open", 0)
  roller({ state = "stop", positioning = true, current_pos = 100, power = 0 }, "report")
  T.eq("opened at the wall, it moves once and stops once", moves(), { "MOVING 0>100", "STOPPED 100" })

  ReceivedFromProxy(PROXY, "SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  travels("close", 100)
  roller({ state = "stop", positioning = true, current_pos = 0, power = 0 }, "report")
  T.eq("and so when Control4 closes it", moves(), { "MOVING 100>0", "STOPPED 0" })

  roller({ state = "stop", positioning = false, power = 0 }, "snapshot")
  moves()
  ReceivedFromProxy(PROXY, "UP", {})
  roller({ state = "open", positioning = false, power = 92 }, "report")
  roller({ state = "stop", positioning = false, power = 0 }, "report")
  ShimFireTimers("Blind5001Quiet")
  roller({ state = "stop", positioning = false, power = 0 }, "answer")
  T.eq("not calibrated, it is shown at the end it was sent to", moves()[2], "STOPPED 2")
end

T.section("a tilt")
OnDriverInit()
ShimLateInit()
proxied = {}
tell({ aspect = "tilt", position = true, go = true, stop = true, ends = false, calibrated = true }, { level = 20 })
T.eq("is shown as a louver", last(PROXY, "SET_TYPE").TYPE, 3)

for _, how in ipairs(S.STOPS) do
  T.section("a driver " .. how)
  tell(LIFT, { level = 40, moving = "stopped", power = 92, energy = 3.5 })
  local had = S.declared().variables
  driver.stop(how)
  T.truthy("loads again", T.capture(driver.init))
  T.eq("its variables are back under their ids", S.declared().variables, had)
  T.eq("with its last power and energy", { Variables["Power"], Variables["Energy"] }, { "92", "3.5" })
  ShimLateInit()
end

T.finish()
