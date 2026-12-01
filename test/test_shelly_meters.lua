-- Tests for src/shelly/meters.lua: a three-phase meter's and single-circuit meters' variables, kept by component key,
-- rounded, removed when the device stops giving a reading or a meter, and none for a component that isn't a meter.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_meters.lua

local T = require("testlib")
require("c4_shim")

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
T.eq("phase power", shown("METER_PHASE_A_POWER"), "250")
T.eq("phase apparent power", shown("METER_PHASE_B_APPARENT_POWER"), "260")
T.eq("phase voltage, to 0.1 V", shown("METER_PHASE_C_VOLTAGE"), "230")
T.eq("phase current, to the mA", shown("METER_PHASE_A_CURRENT"), "1.234")
T.eq("power factor, to 0.01", shown("METER_PHASE_A_POWER_FACTOR"), "0.96")
T.eq("frequency", shown("METER_PHASE_A_FREQUENCY"), "50")
T.eq("neutral current", shown("METER_NEUTRAL_CURRENT"), "0.1")
T.eq("total current", shown("METER_TOTAL_CURRENT"), "3.702")
T.eq("total power", shown("METER_TOTAL_POWER"), "750.1")
T.eq("total apparent power", shown("METER_TOTAL_APPARENT_POWER"), "780")
T.eq("phase energy in kWh", shown("METER_PHASE_B_ENERGY"), "2.5")
T.eq("phase returned energy in kWh", shown("METER_PHASE_B_RETURNED_ENERGY"), "0.01")
T.eq("total energy in kWh", shown("METER_TOTAL_ENERGY"), "7.5")
T.eq("total returned energy in kWh", shown("METER_TOTAL_RETURNED_ENERGY"), "0.01")
T.eq("nothing for the switch", shown("CHANNEL_1_POWER"), nil)

T.section("pushed readings")
local before = #sets
meters:changed("em:0", em({ a_act_power = 250.01 }))
T.eq("a change below the rounding sets nothing", #sets, before)
meters:changed("em:0", em({ a_act_power = 300.0, total_act_power = 800.0 }))
T.eq("a new phase power", shown("METER_PHASE_A_POWER"), "300")
T.eq("and total", shown("METER_TOTAL_POWER"), "800")
local status = emdata()
status.total_act = 7600.0
meters:changed("emdata:0", status)
T.eq("new total energy", shown("METER_TOTAL_ENERGY"), "7.6")
meters:changed("em:1", em())
T.eq("a meter not synced sets nothing", shown("METER_2_TOTAL_POWER"), nil)

T.section("a reading the device stops giving")
local noNeutral = em()
noNeutral.n_current = nil
meters:changed("em:0", noNeutral)
T.eq("is removed", shown("METER_NEUTRAL_CURRENT"), nil)
T.eq("while the others stay", shown("METER_TOTAL_POWER"), "750.1")

T.section("a profile change to single circuits")
meters:sync({}, {
  ["em1:0"] = em1(0, 100.0),
  ["em1:1"] = em1(1, 200.0),
  ["em1data:0"] = em1data(0, 1234.0),
  ["em1data:1"] = em1data(1, 0.0),
})
T.eq("channel 1 power", shown("CHANNEL_1_POWER"), "100")
T.eq("channel 2 power", shown("CHANNEL_2_POWER"), "200")
T.eq("channel voltage", shown("CHANNEL_1_VOLTAGE"), "120")
T.eq("channel energy in kWh", shown("CHANNEL_1_ENERGY"), "1.234")
T.eq("channel returned energy", shown("CHANNEL_2_RETURNED_ENERGY"), "0")
T.eq("the three-phase meter's variables go", shown("METER_TOTAL_POWER"), nil)
T.eq("its energy too", shown("METER_TOTAL_ENERGY"), nil)
local left = {}
for name, value in pairs(values:getValues()) do
  if name:match("^METER_") and not value.deleted then
    left[#left + 1] = name
  end
end
T.eq("none of them left", table.concat(left, ","), "")

T.section("a second three-phase meter")
meters:sync({}, { ["em:0"] = em(), ["em:1"] = em({ total_act_power = 10.0 }) })
T.eq("is numbered", shown("METER_2_TOTAL_POWER"), "10")
T.eq("the first keeps the plain names", shown("METER_TOTAL_POWER"), "750.1")
T.eq("and the channels go", shown("CHANNEL_1_POWER"), nil)

T.section("after a restart")
do
  local restarted = Meters:new()
  restarted:sync({}, { ["em1:0"] = em1(0, 5.0) })
  T.eq("a saved meter the device no longer has goes", shown("METER_2_TOTAL_POWER"), nil)
  T.eq("and the plain one", shown("METER_PHASE_A_POWER"), nil)
  T.eq("the one it has shows", shown("CHANNEL_1_POWER"), "5")
  T.eq("without its energy, which it doesn't give", shown("CHANNEL_1_ENERGY"), nil)
end

T.section("a channel that reports reactive power")
do
  local gen1 = Meters:new()
  local channel = { id = 0, act_power = 1520.44, reactive_power = -85.24, voltage = 231.6 }
  gen1:sync({}, { ["em1:0"] = channel })
  T.eq("reactive power", shown("CHANNEL_1_REACTIVE_POWER"), "-85.2")
  T.eq("power", shown("CHANNEL_1_POWER"), "1520.4")
  gen1:sync({}, { ["em1:0"] = em1(0, 5.0) })
  T.eq("one that doesn't has none", shown("CHANNEL_1_REACTIVE_POWER"), nil)
end

T.section("an analog input's voltage")
do
  local analog = Meters:new()
  analog:sync({}, { ["voltmeter:100"] = { id = 100, voltage = 11.314 } })
  T.eq("the first add-on input is 1", shown("ANALOG_1_VOLTAGE"), "11.31")
  analog:changed("voltmeter:100", { id = 100, voltage = 3.3 })
  T.eq("a new reading", shown("ANALOG_1_VOLTAGE"), "3.3")
  analog:changed("voltmeter:100", { id = 100 })
  T.eq("one with no reading goes", shown("ANALOG_1_VOLTAGE"), nil)
  analog:sync({}, { ["voltmeter:100"] = { id = 100, voltage = 1 }, ["voltmeter:101"] = { id = 101, voltage = 2 } })
  T.eq("the second is 2", shown("ANALOG_2_VOLTAGE"), "2")
  Meters:new():sync({}, {})
  T.eq("after a restart without it, it goes", shown("ANALOG_2_VOLTAGE"), nil)
end

T.finish()
