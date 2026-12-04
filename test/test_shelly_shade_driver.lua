-- Tests for drivers/shelly_shade/driver.lua's side of the Shelly connection that lib.blind's own tests leave out:
-- Calibrated, Calibrate and its Device Specific Actions entry, a tilt shown as a louver, and the shade online and
-- offline with the Shelly.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_shade_driver.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")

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

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly_shade/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)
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

T.section("a tilt")
OnDriverInit()
ShimLateInit()
proxied = {}
tell({ aspect = "tilt", position = true, go = true, stop = true, ends = false, calibrated = true }, { level = 20 })
T.eq("is shown as a louver", last(PROXY, "SET_TYPE").TYPE, 3)

T.finish()
