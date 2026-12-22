-- Tests for drivers/shelly_light/driver.lua's connection to the Shelly driver: STATE brings the light online with
-- its power and energy, OFFLINE and an unbind take it offline, a bind asks for the state, and a driver update and a
-- restart keep its variables.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_light_driver.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local S = require("shelly_fixtures")

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly_light/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)

local proxied = {}
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params }
end
local function lastTo(id)
  for i = #proxied, 1, -1 do
    if proxied[i].id == id then
      return proxied[i].command
    end
  end
end

local updates = {}
function C4:UpdateProperty(name, value)
  updates[name] = value
end

local SHELLY = 5002

local attribs = {}
function C4:SetPropertyAttribs(name, attrib)
  attribs[name] = attrib
end
local lists = {}
function C4:UpdatePropertyList(name, value)
  lists[name] = value
end

local driver = S.driver("shelly_light")
local ok, err = T.capture(driver.start)
T.truthy("loads and starts", ok, err)
local Light = require("lib.light")
local light = Light.made[#Light.made]
T.eq("disconnected until the Shelly driver speaks", updates["Driver Status"], "Disconnected")
T.eq("and asks it for the state", lastTo(SHELLY), "REFRESH_STATE")

local function state(over, info)
  local s = { on = true, brightness = 50, power = 7.06, energy = 1.2346 }
  for k, v in pairs(over or {}) do
    s[k] = v
  end
  local i = { color = false }
  for k, v in pairs(info or {}) do
    i[k] = v
  end
  ReceivedFromProxy(SHELLY, "UPDATE_STATE", {
    light = SerializeSafe(i),
    state = SerializeSafe(s),
  })
end
local function sentTo(id, command)
  for i = #proxied, 1, -1 do
    if proxied[i].id == id and proxied[i].command == command then
      return true
    end
  end
  return false
end

T.section("UPDATE_STATE")
state()
T.eq("brings the light online", light.online, true)
T.eq("connected", updates["Driver Status"], "Connected")
T.eq("its power in W to 0.1", Variables["Power"], "7.1")
T.eq("its energy in kWh to 0.001", Variables["Energy"], "1.235")
state({ power = false, energy = false })
T.eq("a state with no power reading keeps the variable, which programming may use", Variables["Power"], "7.1")
T.eq("and its energy", Variables["Energy"], "1.235")
ReceivedFromProxy(SHELLY, "UPDATE_STATE", { light = "{", state = "{" })
T.eq("a STATE it can't read changes nothing", light.online, true)

T.section("losing the Shelly")
ReceivedFromProxy(SHELLY, "UPDATE_DISCONNECT", {})
T.eq("OFFLINE takes the light offline", light.online, false)
T.eq("disconnected", updates["Driver Status"], "Disconnected")
state()
OBC[SHELLY](SHELLY, "SHELLY_LIGHT", false)
T.eq("an unbind does too", light.online, false)
proxied = {}
OBC[SHELLY](SHELLY, "SHELLY_LIGHT", true)
T.eq("a bind asks for the state", lastTo(SHELLY), "REFRESH_STATE")

T.section("bound to another light")
local function metered()
  return { Variables["Power"], Variables["Energy"] }
end
state({ power = 40.5, energy = 12.345 })
ReceivedFromProxy(SHELLY, "UPDATE_DISCONNECT", {})
T.eq("a light that can't be reached keeps its readings", metered(), { "40.5", "12.345" })
state({ power = 40.5, energy = 12.345 })
T.eq("and has them once back", metered(), { "40.5", "12.345" })
OBC[SHELLY](SHELLY, "SHELLY_LIGHT", false)
OBC[SHELLY](SHELLY, "SHELLY_LIGHT", true)
state({ power = false, energy = false })
T.eq("one that isn't metered doesn't show the last one's", metered(), { "0", "0" })
state({ power = 7.06, energy = 1.2346 })
state({ power = false, energy = false })
T.eq("while one that stops reading still keeps its own", metered(), { "7.1", "1.235" })

T.section("calibration")
T.eq("Device Specific Actions holds Calibrate", lists["Device Specific Actions"], "(Select),Calibrate")
state()
T.eq("the Device group hidden on a light that can't calibrate", attribs["Device"], 1)
T.eq("with Calibrated", attribs["Calibrated"], 1)
T.eq("and Device Specific Actions", attribs["Device Specific Actions"], 1)
proxied = {}
ExecuteCommand("Calibrate", {})
T.eq("Calibrate sends nothing there", sentTo(SHELLY, "CALIBRATE"), false)
state({}, { calibrates = true, calibrated = false })
T.eq("shown on one that can", { attribs["Device"], attribs["Calibrated"], attribs["Device Specific Actions"] }, {
  0,
  0,
  0,
})
T.eq("Calibrated says No", updates["Calibrated"], "No")
T.eq("the status asks for it", updates["Driver Status"], "Not calibrated: pick Calibrate in Device Specific Actions")
updates["Device Specific Actions"] = nil
proxied = {}
Properties["Device Specific Actions"] = "Calibrate"
OnPropertyChanged("Device Specific Actions")
T.eq("picking Calibrate sends CALIBRATE", sentTo(SHELLY, "CALIBRATE"), true)
T.eq("and goes back to (Select)", updates["Device Specific Actions"], "(Select)")
proxied = {}
ExecuteCommand("Calibrate", {})
T.eq("the Calibrate command sends it too", sentTo(SHELLY, "CALIBRATE"), true)
state({}, { calibrates = true, calibrated = false, calibrating = true })
T.eq("Calibrated says Calibrating while it runs", updates["Calibrated"], "Calibrating")
T.eq("and so does the status", updates["Driver Status"], "Calibrating")
state({}, { calibrates = true, calibrated = true })
T.eq("Yes once done", updates["Calibrated"], "Yes")
T.eq("and the status is Connected", updates["Driver Status"], "Connected")
state({}, { calibrates = true, calibrated = false })
ReceivedFromProxy(SHELLY, "UPDATE_DISCONNECT", {})
T.eq("an uncalibrated light that goes offline shows it", updates["Driver Status"], "Disconnected")

T.section("a relay output")
do
  local function sets(run)
    proxied = {}
    run()
    local out = {}
    for _, p in ipairs(proxied) do
      if p.id == SHELLY and p.command == "ENTITY_COMMAND" then
        out[#out + 1] = DeserializeSafe(p.params.body).on
      end
    end
    return out
  end
  local function relay(on)
    state({ on = on, brightness = on and 100 or 0 }, { dims = false, fades = false, calibrates = false })
  end
  relay(false)
  T.eq(
    "ON",
    sets(function()
      ReceivedFromProxy(5001, "ON", {})
    end),
    { true }
  )
  relay(true)
  T.eq(
    "OFF",
    sets(function()
      ReceivedFromProxy(5001, "OFF", {})
    end),
    { false }
  )
  relay(false)
  ReceivedFromProxy(5001, "JOIN_GROUP", { GROUP_ID = "900", KEEP_SYNC = "0" })
  T.eq(
    "a load group's on",
    sets(function()
      ReceivedFromProxy(5001, "GROUP_SET_LEVEL", { GROUP_ID = "900", LEVEL = "100" })
    end),
    { true }
  )
  relay(true)
  T.eq(
    "a load group's off",
    sets(function()
      ReceivedFromProxy(5001, "GROUP_SET_LEVEL", { GROUP_ID = "900", LEVEL = "0" })
    end),
    { false }
  )
  relay(false)
  ReceivedFromProxy(5001, "LEAVE_GROUP", { GROUP_ID = "900" })
end

for _, how in ipairs(S.STOPS) do
  T.section("a driver " .. how)
  state({ power = 40.5, energy = 12.345 })
  local had = S.declared().variables
  driver.stop(how)
  T.truthy("loads again", T.capture(driver.init))
  T.eq("its variables are back under their ids", S.declared().variables, had)
  T.eq("with its last power and energy", metered(), { "40.5", "12.345" })
  ShimLateInit()
end

T.finish()
