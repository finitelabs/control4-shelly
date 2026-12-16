-- Tests for src/shelly/meters.lua: a three-phase meter's, single-circuit meters' and analog inputs' variables, kept by
-- component key, rounded, kept while the meter is there and removed with it, and none for a component that isn't a
-- meter; an analog input's scaled value kept while its scaling is set.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_meters.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local Meters = require("shelly.meters")
local values = require("lib.values")

local sets = {}
local setVariable = C4.SetVariable
function C4:SetVariable(identifier, value)
  sets[#sets + 1] = value
  return setVariable(self, identifier, value)
end

local function shown(name)
  local value = values:getValue(name)
  return value and not value.deleted and Variables[name] or nil
end

-- Shapes as the Shelly docs give them: per-phase fields with a_, b_ and c_, energy in Wh.
local function em(over)
  local status = { id = 0 }
  for _, p in ipairs({ "a", "b", "c" }) do
    status[p .. "_current"] = 1.234
    status[p .. "_voltage"] = 230.04
    status[p .. "_act_power"] = 250.04
    status[p .. "_aprt_power"] = 260.0
    status[p .. "_pf"] = 0.961
    status[p .. "_freq"] = 50.0
  end
  status.n_current = 0.1
  status.total_current = 3.702
  status.total_act_power = 750.1
  status.total_aprt_power = 780.0
  for k, v in pairs(over or {}) do
    status[k] = v
  end
  return status
end
local function emdata()
  return {
    id = 0,
    a_total_act_energy = 1500.0,
    a_total_act_ret_energy = 0.0,
    b_total_act_energy = 2500.0,
    b_total_act_ret_energy = 10.0,
    c_total_act_energy = 3500.0,
    c_total_act_ret_energy = 0.0,
    total_act = 7500.0,
    total_act_ret = 10.0,
  }
end
local function em1(id, watts)
  return { id = id, current = 0.5, voltage = 120.0, act_power = watts, aprt_power = watts, pf = 1.0, freq = 60.0 }
end
local function em1data(id, wh)
  return { id = id, total_act_energy = wh, total_act_ret_energy = 0.0 }
end

local meters = Meters:new()

T.section("a three-phase meter")
meters:sync({}, { ["em:0"] = em(), ["emdata:0"] = emdata(), ["switch:0"] = { id = 0, output = false }, sys = {} })
T.eq("phase power", shown("Meter Phase A Power"), "250")
T.eq("phase apparent power", shown("Meter Phase B Apparent Power"), "260")
T.eq("phase voltage, to 0.1 V", shown("Meter Phase C Voltage"), "230")
T.eq("phase current, to the mA", shown("Meter Phase A Current"), "1.234")
T.eq("power factor, to 0.01", shown("Meter Phase A Power Factor"), "0.96")
T.eq("frequency", shown("Meter Phase A Frequency"), "50")
T.eq("neutral current", shown("Meter Neutral Current"), "0.1")
T.eq("total current", shown("Meter Total Current"), "3.702")
T.eq("total power", shown("Meter Total Power"), "750.1")
T.eq("total apparent power", shown("Meter Total Apparent Power"), "780")
T.eq("phase energy in kWh", shown("Meter Phase B Energy"), "2.5")
T.eq("phase returned energy in kWh", shown("Meter Phase B Returned Energy"), "0.01")
T.eq("total energy in kWh", shown("Meter Total Energy"), "7.5")
T.eq("total returned energy in kWh", shown("Meter Total Returned Energy"), "0.01")
T.eq("nothing for the switch", shown("Channel 1 Power"), nil)

T.section("pushed readings")
local before = #sets
meters:changed("em:0", em({ a_act_power = 250.01 }))
T.eq("a change below the rounding sets nothing", #sets, before)
meters:changed("em:0", em({ a_act_power = 300.0, total_act_power = 800.0 }))
T.eq("a new phase power", shown("Meter Phase A Power"), "300")
T.eq("and total", shown("Meter Total Power"), "800")
local status = emdata()
status.total_act = 7600.0
meters:changed("emdata:0", status)
T.eq("new total energy", shown("Meter Total Energy"), "7.6")
meters:changed("em:1", em())
T.eq("a meter not synced sets nothing", shown("Meter 2 Total Power"), nil)

T.section("a reading the device stops giving")
local noNeutral = em()
noNeutral.n_current = nil
local neutral = shown("Meter Neutral Current")
meters:changed("em:0", noNeutral)
T.truthy("had a variable", neutral)
T.eq("keeps it, which programming may use", shown("Meter Neutral Current"), neutral)
meters:sync({}, { ["em:0"] = noNeutral, ["emdata:0"] = emdata() })
T.eq("at a sync too", shown("Meter Neutral Current"), neutral)
T.eq("as the others stay", shown("Meter Total Power"), "750.1")

T.section("a profile change to single circuits")
meters:sync({}, {
  ["em1:0"] = em1(0, 100.0),
  ["em1:1"] = em1(1, 200.0),
  ["em1data:0"] = em1data(0, 1234.0),
  ["em1data:1"] = em1data(1, 0.0),
})
T.eq("channel 1 power", shown("Channel 1 Power"), "100")
T.eq("channel 2 power", shown("Channel 2 Power"), "200")
T.eq("channel voltage", shown("Channel 1 Voltage"), "120")
T.eq("channel energy in kWh", shown("Channel 1 Energy"), "1.234")
T.eq("channel returned energy", shown("Channel 2 Returned Energy"), "0")
T.eq("the three-phase meter's variables go", shown("Meter Total Power"), nil)
T.eq("its energy too", shown("Meter Total Energy"), nil)
local left = {}
for name, value in pairs(values:getValues()) do
  if name:match("^Meter ") and not value.deleted then
    left[#left + 1] = name
  end
end
T.eq("none of them left", table.concat(left, ","), "")

T.section("a second three-phase meter")
meters:sync({}, { ["em:0"] = em(), ["em:1"] = em({ total_act_power = 10.0 }) })
T.eq("is numbered", shown("Meter 2 Total Power"), "10")
T.eq("the first keeps the plain names", shown("Meter Total Power"), "750.1")
T.eq("and the channels go", shown("Channel 1 Power"), nil)

T.section("after a restart")
do
  S.freshPersist()
  local restarted = Meters:new()
  restarted:sync({}, { ["em1:0"] = em1(0, 5.0) })
  T.eq("a saved meter the device no longer has goes", shown("Meter 2 Total Power"), nil)
  T.eq("and the plain one", shown("Meter Phase A Power"), nil)
  T.eq("the one it has shows", shown("Channel 1 Power"), "5")
  T.eq("without its energy, which it doesn't give", shown("Channel 1 Energy"), nil)
end

T.section("a channel that reports reactive power")
do
  local gen1 = Meters:new()
  local channel = { id = 0, act_power = 1520.44, reactive_power = -85.24, voltage = 231.6 }
  gen1:sync({}, { ["em1:0"] = channel })
  T.eq("reactive power", shown("Channel 1 Reactive Power"), "-85.2")
  T.eq("power", shown("Channel 1 Power"), "1520.4")
  Meters:new():sync({}, { ["em1:1"] = em1(1, 5.0) })
  T.eq("which goes with its channel", shown("Channel 1 Reactive Power"), nil)
  T.eq("and one that doesn't report it has none", shown("Channel 2 Reactive Power"), nil)
end

T.section("a power meter with no output")
do
  -- As Shelly's API gives a PM1 component: the energy totals nested, as an output's are.
  local function pm1(over)
    local status = {
      id = 0,
      voltage = 230.14,
      current = 4.3478,
      apower = 1000.24,
      freq = 50.02,
      aenergy = { total = 12000.4, by_minute = { 0, 0, 0 }, minute_ts = 0 },
      ret_aenergy = { total = 250.0, by_minute = { 0, 0, 0 }, minute_ts = 0 },
    }
    for k, v in pairs(over or {}) do
      status[k] = v
    end
    return status
  end
  local pm = Meters:new()
  pm:sync({}, { ["pm1:0"] = pm1() })
  T.eq("power", shown("Channel 1 Power"), "1000.2")
  T.eq("voltage", shown("Channel 1 Voltage"), "230.1")
  T.eq("current", shown("Channel 1 Current"), "4.348")
  T.eq("frequency", shown("Channel 1 Frequency"), "50")
  T.eq("energy in kWh", shown("Channel 1 Energy"), "12")
  T.eq("returned energy in kWh", shown("Channel 1 Returned Energy"), "0.25")
  T.eq("no power factor where it gives none", shown("Channel 1 Power Factor"), nil)
  pm:changed("pm1:0", pm1({ apower = 1500, pf = 0.957, aenergy = { total = 12500 } }))
  T.eq("a new power", shown("Channel 1 Power"), "1500")
  T.eq("a power factor once it gives one", shown("Channel 1 Power Factor"), "0.96")
  T.eq("and new energy", shown("Channel 1 Energy"), "12.5")
  local noEnergy = pm1()
  noEnergy.aenergy = nil
  pm:changed("pm1:0", noEnergy)
  T.eq("a status with no energy keeps its variable", shown("Channel 1 Energy"), "12.5")
  S.freshPersist()
  Meters:new():sync({}, {})
  T.eq("after a restart without it, its power goes", shown("Channel 1 Power"), nil)
  T.eq("and its energy", shown("Channel 1 Energy"), nil)
end

T.section("an analog input's voltage")
do
  local analog = Meters:new()
  analog:sync({}, { ["voltmeter:100"] = { id = 100, voltage = 11.314 } })
  T.eq("the first add-on input is 1", shown("Analog 1 Voltage"), "11.31")
  analog:changed("voltmeter:100", { id = 100, voltage = 3.3 })
  T.eq("a new reading", shown("Analog 1 Voltage"), "3.3")
  analog:changed("voltmeter:100", { id = 100 })
  T.eq("one with no reading keeps its variable", shown("Analog 1 Voltage"), "3.3")
  analog:sync({}, { ["voltmeter:100"] = { id = 100, voltage = 1 }, ["voltmeter:101"] = { id = 101, voltage = 2 } })
  T.eq("the second is 2", shown("Analog 2 Voltage"), "2")
  S.freshPersist()
  Meters:new():sync({}, {})
  T.eq("after a restart without it, it goes", shown("Analog 2 Voltage"), nil)
end

T.section("an analog input's scaled value")
do
  local scaled = { ["voltmeter:100"] = { id = 100, xvoltage = { expr = "x*10", unit = "dV" } } }
  local unscaled = { ["voltmeter:100"] = { id = 100, xvoltage = { expr = nil, unit = nil } } }
  local analog = Meters:new()
  analog:sync(unscaled, { ["voltmeter:100"] = { id = 100, voltage = 3.36 } })
  T.eq("none without scaling", shown("Analog 1 Value"), nil)
  analog:changed("voltmeter:100", { id = 100, voltage = 3.36, xvoltage = 33.61 })
  T.eq("nor from a reading while it isn't set", shown("Analog 1 Value"), nil)
  analog:sync(scaled, { ["voltmeter:100"] = { id = 100, voltage = 3.36 } })
  analog:changed("voltmeter:100", { id = 100, voltage = 3.36, xvoltage = 33.61 })
  T.eq("the device's scaled value, as it gives it", shown("Analog 1 Value"), "33.61")
  T.eq("beside the voltage", shown("Analog 1 Voltage"), "3.36")
  analog:changed("voltmeter:100", { id = 100, voltage = 3.4 })
  T.eq("a reading without it keeps it", shown("Analog 1 Value"), "33.61")
  analog:sync(scaled, { ["voltmeter:100"] = { id = 100, voltage = 3.4, xvoltage = 0.0034 } })
  T.eq("a small value isn't rounded away", shown("Analog 1 Value"), "0.0034")
  local deleted, delete = {}, values.delete
  values.delete = function(self, name)
    deleted[#deleted + 1] = name
    return delete(self, name)
  end
  S.freshPersist()
  Meters:new():sync(scaled, { ["voltmeter:100"] = { id = 100, voltage = 3.4, xvoltage = 34 } })
  T.eq("a restart with scaling set deletes nothing", #deleted, 0)
  T.eq("and shows the new value", shown("Analog 1 Value"), "34")
  analog:sync(scaled, { ["voltmeter:100"] = { id = 100, voltage = 3.4 } })
  T.eq("a value the device can't work out deletes nothing", #deleted, 0)
  T.eq("and keeps the last one", shown("Analog 1 Value"), "34")
  values.delete = delete
  analog:sync(unscaled, { ["voltmeter:100"] = { id = 100, voltage = 3.4 } })
  T.eq("scaling cleared on the device, it goes", shown("Analog 1 Value"), nil)
  T.eq("and the voltage stays", shown("Analog 1 Voltage"), "3.4")
  analog:sync(scaled, { ["voltmeter:100"] = { id = 100, voltage = 3.4, xvoltage = 34 } })
  S.freshPersist()
  Meters:new():sync({}, {})
  T.eq("after a restart without the input, it goes", shown("Analog 1 Value"), nil)
end

T.finish()
