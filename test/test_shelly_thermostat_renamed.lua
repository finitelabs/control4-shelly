-- Tests for drivers/shelly_thermostat/driver.lua's Battery variable, which the builds before the first release named
-- Battery Level: a new thermostat has Battery and no Battery Level, and one those builds made comes up from a driver
-- update or a Director restart with Battery holding the reading Battery Level had, Battery Level gone, and every other
-- variable at the id it had.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_thermostat_renamed.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local SHELLY = 5002
local VALVE = { minC = 4, maxC = 30, boostKnown = false }

--- A new controller with a Shelly Thermostat on it, its driver not loaded yet.
--- @return DriverRun
local function controller()
  require("fresh_controller")()
  local F = require("c4_fixtures")
  local xml = assert(io.open(F.repoRoot() .. "/drivers/shelly_thermostat/driver.xml")):read("*a")
  F.seedProperties(xml)
  F.answerConfig(xml)
  F.virtualClock()
  return S.driver("shelly_thermostat")
end

--- The Shelly driver tells the thermostat its valve's state.
--- @param battery number
local function tell(battery)
  local state = { currentC = 19.5, targetC = 21, valve = 40, battery = battery, errors = {} }
  ReceivedFromProxy(SHELLY, "UPDATE_STATE", {
    entity = SerializeSafe(VALVE),
    state = SerializeSafe(state),
    change = "report",
  })
end

--- The names of the variables Director has for the driver, sorted.
--- @return string names
local function names()
  local out = {}
  for _, name in pairs(S.declared().variables) do
    out[#out + 1] = name
  end
  table.sort(out)
  return table.concat(out, ",")
end

--- The id Director has a variable at.
--- @param name string
--- @return integer|nil id
local function idOf(name)
  for id, each in pairs(S.declared().variables) do
    if each == name then
      return id
    end
  end
end

T.section("a new thermostat")
local driver = controller()
T.truthy("loads and starts", T.capture(driver.start))
T.eq("has Battery, unknown until the valve reports", Variables["Battery"], "-1")
T.eq("and no Battery Level", Variables["Battery Level"], nil)
tell(90)
T.eq("Battery takes the valve's battery", Variables["Battery"], "90")
local fresh = names()
T.falsy("no variable has the old name", fresh:find("Battery Level", 1, true))

for _, how in ipairs(S.STOPS) do
  T.section("a thermostat from a build before the first release, through a driver " .. how)
  driver = controller()
  -- What such a build left: Valve Position and Battery Level, at the ids lib.values gave them.
  local values = require("lib.values")
  values:restoreValues()
  values:update("Valve Position", 40, "NUMBER")
  values:update("Battery Level", 85, "NUMBER")
  local valveId = idOf("Valve Position")
  T.truthy("which has Battery Level", idOf("Battery Level"))
  driver.stop(how)
  T.truthy("loads and starts", T.capture(driver.start))
  T.eq("Battery holds the reading Battery Level had", Variables["Battery"], "85")
  T.eq("Battery Level is gone", Variables["Battery Level"], nil)
  T.eq("Valve Position keeps its id", idOf("Valve Position"), valveId)
  T.eq("its variables are a new thermostat's", names(), fresh)
  tell(70)
  T.eq("the valve's battery shows in Battery", Variables["Battery"], "70")
  driver.stop(how)
  T.truthy("loads again", T.capture(driver.start))
  T.eq("Battery Level stays gone", Variables["Battery Level"], nil)
  T.eq("and Battery keeps the reading", Variables["Battery"], "70")
end

T.finish()
