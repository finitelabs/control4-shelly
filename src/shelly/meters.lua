--- The Shelly's energy meters, as variables kept by component key:
---
--- - em:N, a three-phase meter: for each phase P (A, B and C), METER_PHASE_P_POWER (W), METER_PHASE_P_APPARENT_POWER
---   (VA), METER_PHASE_P_VOLTAGE (V), METER_PHASE_P_CURRENT (A), METER_PHASE_P_POWER_FACTOR and
---   METER_PHASE_P_FREQUENCY (Hz); then METER_NEUTRAL_CURRENT, METER_TOTAL_CURRENT, METER_TOTAL_POWER and
---   METER_TOTAL_APPARENT_POWER.
--- - emdata:N, that meter's energy in kWh: METER_PHASE_P_ENERGY and METER_PHASE_P_RETURNED_ENERGY for each phase, then
---   METER_TOTAL_ENERGY and METER_TOTAL_RETURNED_ENERGY.
--- - em1:N, a single-circuit meter: CHANNEL_N_POWER, CHANNEL_N_APPARENT_POWER, CHANNEL_N_VOLTAGE, CHANNEL_N_CURRENT,
---   CHANNEL_N_POWER_FACTOR and CHANNEL_N_FREQUENCY, where N is its id plus 1, and CHANNEL_N_REACTIVE_POWER (var) on a
---   meter that reports it.
--- - em1data:N, that channel's energy in kWh: CHANNEL_N_ENERGY and CHANNEL_N_RETURNED_ENERGY.
--- - voltmeter:N, an analog input's voltage: ANALOG_N_VOLTAGE (V), where N counts add-on inputs from 100 as 1.
---
--- A second three-phase meter's variables start METER_2_, and so on. Each variable is set only when its rounded value
--- changes. One whose reading the device stops giving, as it does for a reading it can't take, is removed, and so is
--- every variable of a meter that goes away, including those saved before a restart.

local log = require("lib.logging")
local values = require("lib.values")

require("drivers-common-public.global.lib")
require("lib.utils")

--- @class ShellyMeters
--- @field keys table<string, boolean> The metering components last synced, by component key.
local Meters = {}
Meters.__index = Meters

local PHASES = { "a", "b", "c" }

--- Each instantaneous reading: its field's name after any phase prefix, its variable's suffix, and how it is rounded.
local INSTANT = {
  { field = "act_power", suffix = "POWER", format = "%.1f" },
  { field = "aprt_power", suffix = "APPARENT_POWER", format = "%.1f" },
  { field = "voltage", suffix = "VOLTAGE", format = "%.1f" },
  { field = "current", suffix = "CURRENT", format = "%.3f" },
  { field = "pf", suffix = "POWER_FACTOR", format = "%.2f" },
  { field = "freq", suffix = "FREQUENCY", format = "%.1f" },
  { field = "reactive_power", suffix = "REACTIVE_POWER", format = "%.1f" },
}

--- A three-phase meter's totals and neutral.
local EM_TOTALS = {
  { field = "n_current", suffix = "NEUTRAL_CURRENT", format = "%.3f" },
  { field = "total_current", suffix = "TOTAL_CURRENT", format = "%.3f" },
  { field = "total_act_power", suffix = "TOTAL_POWER", format = "%.1f" },
  { field = "total_aprt_power", suffix = "TOTAL_APPARENT_POWER", format = "%.1f" },
}

-- The device counts energy in Wh; the variables show kWh, as the outputs' do.
local ENERGY_FORMAT = "%.3f"

--- @param id integer
--- @return string
local function meterPrefix(id)
  return id == 0 and "METER_" or string.format("METER_%d_", id + 1)
end

--- @param id integer
--- @return string
local function channelPrefix(id)
  return string.format("CHANNEL_%d_", id + 1)
end

--- Each metering kind: every variable it can give, as { name, field, format, scale }.
local KINDS = {
  em = function(id)
    local prefix, list = meterPrefix(id), {}
    for _, phase in ipairs(PHASES) do
      for _, reading in ipairs(INSTANT) do
        list[#list + 1] = {
          name = prefix .. "PHASE_" .. phase:upper() .. "_" .. reading.suffix,
          field = phase .. "_" .. reading.field,
          format = reading.format,
        }
      end
    end
    for _, reading in ipairs(EM_TOTALS) do
      list[#list + 1] = { name = prefix .. reading.suffix, field = reading.field, format = reading.format }
    end
    return list
  end,
  emdata = function(id)
    local prefix, list = meterPrefix(id), {}
    for _, phase in ipairs(PHASES) do
      local named = prefix .. "PHASE_" .. phase:upper()
      list[#list + 1] = { name = named .. "_ENERGY", field = phase .. "_total_act_energy", scale = 1000 }
      list[#list + 1] = { name = named .. "_RETURNED_ENERGY", field = phase .. "_total_act_ret_energy", scale = 1000 }
    end
    list[#list + 1] = { name = prefix .. "TOTAL_ENERGY", field = "total_act", scale = 1000 }
    list[#list + 1] = { name = prefix .. "TOTAL_RETURNED_ENERGY", field = "total_act_ret", scale = 1000 }
    return list
  end,
  em1 = function(id)
    local prefix, list = channelPrefix(id), {}
    for _, reading in ipairs(INSTANT) do
      list[#list + 1] = { name = prefix .. reading.suffix, field = reading.field, format = reading.format }
    end
    return list
  end,
  em1data = function(id)
    local prefix = channelPrefix(id)
    return {
      { name = prefix .. "ENERGY", field = "total_act_energy", scale = 1000 },
      { name = prefix .. "RETURNED_ENERGY", field = "total_act_ret_energy", scale = 1000 },
    }
  end,
  voltmeter = function(id)
    local n = id >= 100 and id - 99 or id + 1
    return { { name = string.format("ANALOG_%d_VOLTAGE", n), field = "voltage", format = "%.2f" } }
  end,
}

--- The variables a metering component can give, or nil for a component that isn't one.
--- @param key string
--- @return table[]|nil
local function variablesOf(key)
  if type(key) ~= "string" then
    return nil
  end
  local kind, id = key:match("^(%a[%a%d]*):(%d+)$")
  local list = kind and KINDS[kind]
  return list and list(tointeger(id))
end

--- Whether a variable's name is one this module gives.
--- @param name string
--- @return boolean
local function ours(name)
  return name:match("^METER_") ~= nil or name:match("^CHANNEL_%d+_") ~= nil or name:match("^ANALOG_%d+_VOLTAGE$") ~= nil
end

--- @param variable table
--- @param status table
--- @return number|nil
local function read(variable, status)
  local value = tonumber(status[variable.field])
  if not value then
    return nil
  end
  if variable.scale then
    value = value / variable.scale
  end
  -- Adding 0 turns a small negative reading rounded to -0 into 0.
  return tonumber(string.format(variable.format or ENERGY_FORMAT, value)) + 0
end

--- @param name string
local function deleteIfSet(name)
  local value = values:getValue(name)
  if value and not value.deleted then
    values:delete(name)
  end
end

--- @return ShellyMeters meters
function Meters:new()
  local instance = setmetatable({}, self)
  instance.keys = {}
  return instance
end

--- Show a metering component's readings and remove those it doesn't give.
--- @param key string
--- @param status table
function Meters:_report(key, status)
  for _, variable in ipairs(variablesOf(key) or {}) do
    local value = read(variable, status)
    if value then
      values:update(variable.name, value, "NUMBER")
    else
      deleteIfSet(variable.name)
    end
  end
end

--- Match the meters to the device's components and show each one's readings. A saved variable no meter gives now goes.
--- @param _ table<string, table> Shelly.GetConfig's result.
--- @param status table<string, table> The device's status by component key.
function Meters:sync(_, status)
  local live, given = {}, {}
  for key, componentStatus in pairs(status or {}) do
    local variables = variablesOf(key)
    if variables and type(componentStatus) == "table" then
      live[key] = true
      for _, variable in ipairs(variables) do
        if read(variable, componentStatus) then
          given[variable.name] = true
        end
      end
    end
  end
  for key, _ in pairs(self.keys) do
    if not live[key] then
      log:info("The Shelly no longer has %s; removing its meter variables", key)
    end
  end
  self.keys = live
  for name, value in pairs(values:getValues()) do
    if ours(name) and not given[name] and not Select(value, "deleted") then
      values:delete(name)
    end
  end
  for key, _ in pairs(live) do
    self:_report(key, status[key])
  end
end

--- Show a component's new status, when it is a meter's.
--- @param key string
--- @param status table|nil The component's whole status.
function Meters:changed(key, status)
  if self.keys[key] and type(status) == "table" then
    self:_report(key, status)
  end
end

return Meters
