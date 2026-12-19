-- Tests for src/shelly/power.lua: power, voltage, current and energy variables and In Use and Idle events for each
-- output that meters power, kept by component key, and none for an output that doesn't.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_power.lua

local T = require("testlib")
require("c4_local")
local S = require("shelly_fixtures")

local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end
local attribs = {}
function C4:SetPropertyAttribs(name, attrib)
  attribs[name] = attrib
end
local sets = {}
local setVariable = C4.SetVariable
function C4:SetVariable(identifier, value)
  sets[#sets + 1] = value
  return setVariable(self, identifier, value)
end

local constants = require("constants")
local events = require("lib.events")
local Power = require("shelly.power")
local values = require("lib.values")

local deletes = {}
local valuesDelete = values.delete
function values:delete(name)
  deletes[#deletes + 1] = name
  return valuesDelete(self, name)
end

-- Shapes as the mock gives them: a switch's metering fields, and none for one whose profile says "pm": false.
local function metered(id, over)
  local status = {
    id = id,
    source = "init",
    output = false,
    apower = 0.0,
    voltage = 120.0,
    current = 0.0,
    aenergy = { total = 0.0, by_minute = { 0, 0, 0 }, minute_ts = 0 },
    temperature = { tC = 35.0, tF = 95.0 },
  }
  for k, v in pairs(over or {}) do
    status[k] = v
  end
  return status
end
local function unmetered(id)
  return { id = id, source = "init", output = false }
end
local function config2pm(names)
  names = names or {}
  return {
    ["switch:0"] = { id = 0, name = names[1] },
    ["switch:1"] = { id = 1, name = names[2] },
    ["switch:4"] = { id = 4 },
    ["input:0"] = { id = 0, type = "switch" },
    sys = {},
  }
end

local function eventOf(key)
  return Select(events:getEvents(), "power", key)
end
local function firedOnly(key)
  local id = Select(eventOf(key), "eventId")
  return #fired == 1 and fired[1] == id
end
local function setLevels(n, inUse, idle)
  Properties["Output " .. n .. " In Use Level"] = tostring(inUse)
  Properties["Output " .. n .. " Idle Level"] = tostring(idle)
end

local power = Power:new()

T.section("hidden until an output meters")
power:hideLevels()
T.eq("In Use Level hidden", attribs["Output 1 In Use Level"], constants.HIDE_PROPERTY)
T.eq("Idle Level hidden", attribs["Output 4 Idle Level"], constants.HIDE_PROPERTY)
T.eq("and the Power heading", attribs["Power"], constants.HIDE_PROPERTY)

T.section("variables")
power:sync(config2pm({ nil, "Kettle" }), {
  ["switch:0"] = metered(0, { apower = 12.34, current = 0.1049, aenergy = { total = 1234.5678 } }),
  ["switch:1"] = metered(1),
  ["input:0"] = { id = 0, state = false },
})
T.eq("power in W to 0.1", Variables["Output 1 Power"], "12.3")
T.eq("voltage in V", tonumber(Variables["Output 1 Voltage"]), 120)
T.eq("current in A to 0.001", Variables["Output 1 Current"], "0.105")
T.eq("energy in kWh to 0.001", Variables["Output 1 Energy"], "1.235")
T.eq("numbered from 1", tonumber(Variables["Output 2 Power"]), 0)
T.eq("no returned energy where the device has none", Variables["Output 1 Returned Energy"], nil)
T.eq("no variables for an input", Variables["Input 1 Power"], nil)
T.eq("levels shown for a metering output", attribs["Output 2 In Use Level"], constants.SHOW_PROPERTY)
T.eq("not for one the device lacks", attribs["Output 3 In Use Level"], constants.HIDE_PROPERTY)
T.eq("the Power heading shown with them", attribs["Power"], constants.SHOW_PROPERTY)

sets = {}
power:changed("switch:0", metered(0, { apower = 12.31, current = 0.1049, aenergy = { total = 1234.5678 } }))
T.eq("a change below the rounding sets nothing", #sets, 0)
power:changed("switch:0", metered(0, { apower = 15.0, current = 0.1049, aenergy = { total = 1234.5678 } }))
T.eq("a change in power sets only power", #sets, 1)
T.eq("to the new power", tonumber(Variables["Output 1 Power"]), 15)
power:changed("switch:0", metered(0, { ret_aenergy = { total = 2500 } }))
T.eq("returned energy in kWh once the device gives it", tonumber(Variables["Output 1 Returned Energy"]), 2.5)
power:changed("input:0", { id = 0, state = true, apower = 5 })
T.eq("a status for another component is not an output's", Variables["Input 1 Power"], nil)

T.section("events")
T.eq("In Use named by number", Select(eventOf("switch:0:in_use"), "name"), "Output 1 In Use")
T.eq("Idle named by number", Select(eventOf("switch:0:idle"), "name"), "Output 1 Idle")
T.eq("or by the device's name", Select(eventOf("switch:1:in_use"), "name"), "Kettle In Use")
Power:new():sync(config2pm({ "  " }), { ["switch:0"] = metered(0), ["switch:1"] = metered(1) })
T.eq("a blank name is no name", Select(eventOf("switch:0:in_use"), "name"), "Output 1 In Use")

setLevels(1, 100, 10)
power:levelsChanged(1)
fired = {}
power:changed("switch:0", metered(0, { apower = 500 }))
T.truthy("a level change decides from the last reading, so the next crossing fires", firedOnly("switch:0:in_use"))
fired = {}
power:changed("switch:0", metered(0, { apower = 50 }))
T.eq("between the levels stays in use", #fired, 0)
power:changed("switch:0", metered(0, { apower = 10 }))
T.eq("at Idle is not below it", #fired, 0)
power:changed("switch:0", metered(0, { apower = 5 }))
T.truthy("below Idle fires Idle", firedOnly("switch:0:idle"))
fired = {}
power:changed("switch:0", metered(0, { apower = 100 }))
T.eq("at In Use is not above it", #fired, 0)
power:changed("switch:0", metered(0, { apower = 101 }))
T.truthy("above In Use fires In Use", firedOnly("switch:0:in_use"))
fired = {}
power:changed("switch:0", metered(0, { apower = 200 }))
T.eq("staying in use fires nothing", #fired, 0)

T.section("in use variable")
T.eq("holds the state", Variables["Output 1 In Use"], "1")
power:changed("switch:0", metered(0, { apower = 5 }))
T.eq("and follows it", Variables["Output 1 In Use"], "0")
T.eq("absent with both levels at 0", Variables["Output 2 In Use"], nil)
setLevels(1, 0, 0)
power:levelsChanged(1)
T.eq("gone once both levels go to 0", Variables["Output 1 In Use"], nil)
setLevels(1, 100, 10)
power:levelsChanged(1)
T.eq("back from the last reading once a level is set", Variables["Output 1 In Use"], "0")
power:changed("switch:0", metered(0, { apower = 100 }))
setLevels(1, 0, 0)
power:levelsChanged(1)
setLevels(1, 100, 10)
power:levelsChanged(1)
T.eq("a reading at In Use is not in use", Variables["Output 1 In Use"], "0")
power:changed("switch:0", metered(0, { apower = 500 }))
fired = {}
power:levelsChanged(3)
T.eq("a level change for an output without power does nothing", #fired + (Variables["Output 3 In Use"] and 1 or 0), 0)

T.section("one level set")
setLevels(2, 0, 20)
power:levelsChanged(2)
fired = {}
power:changed("switch:1", metered(1, { apower = 0 }))
power:changed("switch:1", metered(1, { apower = 10 }))
T.eq("In Use left at 0 is not 0", #fired, 0)
power:changed("switch:1", metered(1, { apower = 25 }))
T.truthy("In Use left at 0 takes Idle's", firedOnly("switch:1:in_use"))
setLevels(2, 30, 50)
power:levelsChanged(2)
power:changed("switch:1", metered(1, { apower = 60 }))
fired = {}
power:changed("switch:1", metered(1, { apower = 40 }))
T.eq("below an Idle level above In Use is still in use", #fired, 0)
power:changed("switch:1", metered(1, { apower = 29 }))
T.truthy("Idle above In Use is In Use", firedOnly("switch:1:idle"))
setLevels(2, 0, 0)
power:levelsChanged(2)
fired = {}
power:changed("switch:1", metered(1, { apower = 0 }))
power:changed("switch:1", metered(1, { apower = 3000 }))
T.eq("both at 0 fires nothing", #fired, 0)

T.section("a level change with the power steady")
local steady = Power:new()
setLevels(1, 0, 0)
steady:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 0 }) })
setLevels(1, 100, 10)
fired = {}
steady:levelsChanged(1)
T.eq("sets the state without an event", #fired, 0)
steady:changed("switch:0", metered(0, { apower = 2000 }))
T.truthy("so the first push above In Use fires it", firedOnly("switch:0:in_use"))

T.section("before the driver is ready")
local starting = Power:new(function()
  return false
end)
starting:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 0 }) })
fired = {}
starting:changed("switch:0", metered(0, { apower = 500 }))
T.eq("a crossing fires nothing", #fired, 0)

T.section("a sync while in use")
setLevels(1, 100, 10)
power:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 500 }), ["switch:1"] = metered(1) })
fired = {}
power:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 5 }), ["switch:1"] = metered(1) })
T.truthy("fires the change the driver wasn't there for", firedOnly("switch:0:idle"))
T.eq("and sets it", Variables["Output 1 In Use"], "0")
fired = {}
power:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 5 }), ["switch:1"] = metered(1) })
T.eq("the same reading fires nothing", #fired, 0)
power:forget()
power:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 500 }), ["switch:1"] = metered(1) })
T.eq("nor does another Shelly's first one", #fired, 0)
T.eq("which sets its own state", Variables["Output 1 In Use"], "1")
power:forget()
setLevels(1, 120, 10)
power:levelsChanged(1)
power:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 0 }), ["switch:1"] = metered(1) })
T.eq("nor after a level is set before that reading", #fired, 0)
setLevels(1, 100, 10)

T.section("in use stored before its event")
do
  -- The driver holds readings back from storage, and a power cut mustn't bring an old state back after its event ran.
  local persist = require("lib.persist")
  values:setWriteBehind(60000)
  setLevels(1, 100, 10)
  local held = Power:new()
  persist:defer(held.sync, held, config2pm(), { ["switch:0"] = metered(0, { apower = 0 }) })
  ShimPersistLand()
  local atEvent
  local fireEvent = C4.FireEventByID
  function C4:FireEventByID(id)
    ShimPersistLand()
    atEvent = Select(Deserialize(PersistGetValue("Values")), "Output 1 In Use", "value")
    fireEvent(self, id)
  end
  persist:defer(held.changed, held, "switch:0", metered(0, { apower = 500 }))
  T.eq("in use is stored when In Use fires", atEvent, true)
  persist:defer(held.changed, held, "switch:0", metered(0, { apower = 5 }))
  T.eq("and idle when Idle does", atEvent, false)
  C4.FireEventByID = fireEvent
  persist:flush()
  values:setWriteBehind(nil)
end

T.section("between the levels")
setLevels(1, 100, 10)
local washer = Power:new()
washer:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 0 }) })
washer:changed("switch:0", metered(0, { apower = 500 }))
washer:changed("switch:0", metered(0, { apower = 50 }))
fired = {}
washer:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 50 }) })
T.eq("a sync keeps the output in use", Variables["Output 1 In Use"], "1")
washer:changed("switch:0", metered(0, { apower = 2 }))
T.truthy("so the drop below Idle still fires Idle", firedOnly("switch:0:idle"))
washer:changed("switch:0", metered(0, { apower = 500 }))
washer:changed("switch:0", metered(0, { apower = 50 }))
setLevels(1, 100, 20)
fired = {}
washer:levelsChanged(1)
T.eq("raising Idle keeps it in use", Variables["Output 1 In Use"], "1")
washer:changed("switch:0", metered(0, { apower = 2 }))
T.truthy("and the drop still fires Idle", firedOnly("switch:0:idle"))
washer:changed("switch:0", metered(0, { apower = 500 }))
washer:changed("switch:0", metered(0, { apower = 50 }))
setLevels(1, 100, 60)
fired = {}
washer:levelsChanged(1)
T.eq("raising Idle above the reading makes it idle", Variables["Output 1 In Use"], "0")
T.eq("without an event", #fired, 0)
setLevels(1, 100, 10)

T.section("a restart between the levels")
washer:changed("switch:0", metered(0, { apower = 500 }))
washer:changed("switch:0", metered(0, { apower = 50 }))
fired = {}
S.freshPersist()
local restarted = Power:new()
restarted:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 50 }) })
T.eq("keeps an output that was in use so", Variables["Output 1 In Use"], "1")
T.eq("without an event", #fired, 0)
restarted:changed("switch:0", metered(0, { apower = 2 }))
T.truthy("so the drop below Idle still fires Idle", firedOnly("switch:0:idle"))
S.freshPersist()
restarted = Power:new()
restarted:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 50 }) })
T.eq("and one that was idle stays idle", Variables["Output 1 In Use"], "0")
restarted:changed("switch:0", metered(0, { apower = 500 }))
fired = {}
S.freshPersist()
restarted = Power:new()
restarted:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 5 }) })
T.eq("one that finished meanwhile is idle", Variables["Output 1 In Use"], "0")
T.eq("also without an event", #fired, 0)

T.section("an output past the levels")
setLevels(1, 100, 10)
setLevels(5, 100, 10)
local five = Power:new()
five:sync(config2pm(), { ["switch:0"] = metered(0), ["switch:4"] = metered(4, { apower = 500 }) })
T.eq("has its power", tonumber(Variables["Output 5 Power"]), 500)
T.eq("but no events", eventOf("switch:4:in_use"), nil)
T.eq("no levels", attribs["Output 5 In Use Level"], nil)
T.eq("and no In Use state", Variables["Output 5 In Use"], nil)
five:sync(config2pm(), { ["switch:0"] = metered(0) })
setLevels(5, 0, 0)

T.section("an output that stops metering")
power:sync(config2pm(), { ["switch:0"] = metered(0), ["switch:1"] = unmetered(1) })
T.eq("loses its power", Variables["Output 2 Power"], nil)
T.eq("and its energy", Variables["Output 2 Energy"], nil)
T.eq("and its events", eventOf("switch:1:in_use"), nil)
T.eq("and its levels", attribs["Output 2 In Use Level"], constants.HIDE_PROPERTY)
deletes = {}
power:sync(config2pm(), { ["switch:0"] = metered(0), ["switch:1"] = unmetered(1) })
T.eq("and a sync after deletes nothing again", #deletes, 0)
T.truthy("the other keeps its", Variables["Output 1 Power"] and eventOf("switch:0:in_use"))
power:changed("switch:1", metered(1, { apower = 9 }))
T.eq("a later status with power is not taken until a sync", Variables["Output 2 Power"], nil)

T.section("a meter that can't read for now")
do
  -- As a Gen1 output's status reads while its meter says its reading isn't valid.
  local noReading = { id = 0, output = true, metered = true }
  setLevels(1, 100, 10)
  local relay = Power:new()
  relay:sync(config2pm(), { ["switch:0"] = metered(0, { apower = 500, aenergy = { total = 2000 } }) })
  relay:sync(config2pm(), { ["switch:0"] = noReading })
  T.eq("keeps its power", tonumber(Variables["Output 1 Power"]), 500)
  T.eq("and its energy", tonumber(Variables["Output 1 Energy"]), 2)
  T.eq("and its In Use state", Variables["Output 1 In Use"], "1")
  T.truthy("and its events", eventOf("switch:0:in_use") and eventOf("switch:0:idle"))
  T.eq("and its levels", attribs["Output 1 In Use Level"], constants.SHOW_PROPERTY)
  fired = {}
  relay:changed("switch:0", metered(0, { apower = 2 }))
  T.eq("takes its next reading", tonumber(Variables["Output 1 Power"]), 2)
  T.truthy("and fires Idle from it", firedOnly("switch:0:idle"))
  S.freshPersist()
  Power:new():sync(config2pm(), { ["switch:0"] = noReading })
  T.eq("and keeps them through a restart", tonumber(Variables["Output 1 Power"]), 2)
  Power:new():sync(config2pm(), { ["switch:0"] = { id = 0, output = true } })
  T.eq("until the meter itself is gone", Variables["Output 1 Power"], nil)
end

T.section("across a restart")
require("lib.values"):update("Output 2 State", true, "BOOL")
Power:new():sync(config2pm(), { ["switch:0"] = metered(0), ["switch:1"] = metered(1) })
T.truthy("output 2 meters again", Variables["Output 2 Power"] and eventOf("switch:1:idle"))
S.freshPersist()
Power:new():sync(config2pm(), { ["switch:0"] = metered(0), ["switch:1"] = unmetered(1) })
T.eq("a fresh instance still drops a saved variable", Variables["Output 2 Power"], nil)
T.eq("and a saved event", eventOf("switch:1:idle"), nil)
T.truthy("but not the output's state", Variables["Output 2 State"] ~= nil)
setLevels(2, 100, 10)
Power:new():sync(config2pm(), { ["switch:0"] = metered(0), ["switch:1"] = metered(1, { apower = 500 }) })
T.eq("output 2's In Use state set", Variables["Output 2 In Use"], "1")
S.freshPersist()
Power:new():sync(config2pm(), { ["switch:0"] = metered(0), ["switch:1"] = unmetered(1) })
T.eq("and dropped with its other variables", Variables["Output 2 In Use"], nil)

T.section("a reading the device stops giving")
Power:new():sync(config2pm(), { ["switch:0"] = metered(0, { ret_aenergy = { total = 1000 } }) })
T.eq("is set while given", tonumber(Variables["Output 1 Returned Energy"]), 1)
S.freshPersist()
Power:new():sync(config2pm(), { ["switch:0"] = metered(0) })
T.eq("goes on a sync without it, even after a restart", Variables["Output 1 Returned Energy"], nil)
T.truthy("while the output's others stay", Variables["Output 1 Power"] and Variables["Output 1 Energy"])

T.finish()
