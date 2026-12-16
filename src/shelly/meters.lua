--- The Shelly's energy meters, as variables kept by component key:
---
--- - em:N, a three-phase meter: for each phase P (A, B and C), Meter Phase P Power (W), Meter Phase P Apparent Power
---   (VA), Meter Phase P Voltage (V), Meter Phase P Current (A), Meter Phase P Power Factor and
---   Meter Phase P Frequency (Hz); then Meter Neutral Current, Meter Total Current, Meter Total Power and
---   Meter Total Apparent Power.
--- - emdata:N, that meter's energy in kWh: Meter Phase P Energy and Meter Phase P Returned Energy for each phase, then
---   Meter Total Energy and Meter Total Returned Energy.
--- - em1:N, a single-circuit meter: Channel N Power, Channel N Apparent Power, Channel N Voltage, Channel N Current,
---   Channel N Power Factor and Channel N Frequency, where N is its id plus 1, and Channel N Reactive Power (var) on a
---   meter that reports it.
--- - em1data:N, that channel's energy in kWh: Channel N Energy and Channel N Returned Energy.
--- - pm1:N, the meter of a device that only measures one circuit: Channel N Power, Channel N Voltage, Channel N Current,
---   Channel N Power Factor where it reports it, Channel N Frequency, Channel N Energy and Channel N Returned Energy.
--- - voltmeter:N, an analog input's voltage: Analog N Voltage (V), where N counts add-on inputs from 100 as 1, plus
---   Analog N Value with the device's own scaling of it where one is set on it.
---
--- A second three-phase meter's variables start Meter 2, and so on. Each variable is set only when its rounded value
--- changes. One whose reading the device stops giving, as it does for a reading it can't take, keeps its last value.
--- A scaled value stays while its scaling is set on the device, and goes once it is cleared.
--- Every variable of a meter that goes away is removed, including those saved before a restart.

local log = require("lib.logging")
local values = require("lib.values")
local Scaling = require("shelly.scaling")

require("drivers-common-public.global.lib")
require("lib.utils")

--- @class ShellyMeters
--- @field keys table<string, boolean> The metering components last synced, by component key.
--- @field scaled table<string, boolean> Those with a scaling set on the device, by component key.
local Meters = {}
Meters.__index = Meters

local PHASES = { "a", "b", "c" }

--- Each instantaneous reading: its field's name after any phase prefix, its variable's suffix, and how it is rounded.
local INSTANT = {
  { field = "act_power", suffix = "Power", format = "%.1f" },
  { field = "aprt_power", suffix = "Apparent Power", format = "%.1f" },
  { field = "voltage", suffix = "Voltage", format = "%.1f" },
  { field = "current", suffix = "Current", format = "%.3f" },
  { field = "pf", suffix = "Power Factor", format = "%.2f" },
  { field = "freq", suffix = "Frequency", format = "%.1f" },
  { field = "reactive_power", suffix = "Reactive Power", format = "%.1f" },
}

--- A pm1 meter's readings. Its energy is in the same component, as an output's is.
local PM1 = {
  { field = "apower", suffix = "Power", format = "%.1f" },
  { field = "voltage", suffix = "Voltage", format = "%.1f" },
  { field = "current", suffix = "Current", format = "%.3f" },
  { field = "pf", suffix = "Power Factor", format = "%.2f" },
  { field = "freq", suffix = "Frequency", format = "%.1f" },
  { field = "aenergy", part = "total", suffix = "Energy", scale = 1000 },
  { field = "ret_aenergy", part = "total", suffix = "Returned Energy", scale = 1000 },
}

--- A three-phase meter's totals and neutral.
local EM_TOTALS = {
  { field = "n_current", suffix = "Neutral Current", format = "%.3f" },
  { field = "total_current", suffix = "Total Current", format = "%.3f" },
  { field = "total_act_power", suffix = "Total Power", format = "%.1f" },
  { field = "total_aprt_power", suffix = "Total Apparent Power", format = "%.1f" },
}

-- The device counts energy in Wh; the variables show kWh, as the outputs' do.
local ENERGY_FORMAT = "%.3f"

--- @param id integer
--- @return string
local function meterPrefix(id)
  return id == 0 and "Meter " or string.format("Meter %d ", id + 1)
end

--- @param id integer
--- @return string
local function channelPrefix(id)
  return string.format("Channel %d ", id + 1)
end

--- @class ShellyMeterVariable
--- @field name string The variable's name.
--- @field field string Its reading's field in the component's status.
--- @field part string|nil The reading's key within a field that is a table.
--- @field format string|nil How the reading is rounded; ENERGY_FORMAT when nil.
--- @field scale number|nil What the reading is divided by.
--- @field scaled boolean|nil Whether the device gives it only while a scaling is set, and scales it itself.

--- Each metering kind: every variable it can give, by the component's id.
--- @type table<string, fun(id: integer): ShellyMeterVariable[]>
local KINDS = {
  em = function(id)
    local prefix, list = meterPrefix(id), {}
    for _, phase in ipairs(PHASES) do
      for _, reading in ipairs(INSTANT) do
        list[#list + 1] = {
          name = prefix .. "Phase " .. phase:upper() .. " " .. reading.suffix,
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
      local named = prefix .. "Phase " .. phase:upper()
      list[#list + 1] = { name = named .. " Energy", field = phase .. "_total_act_energy", scale = 1000 }
      list[#list + 1] = { name = named .. " Returned Energy", field = phase .. "_total_act_ret_energy", scale = 1000 }
    end
    list[#list + 1] = { name = prefix .. "Total Energy", field = "total_act", scale = 1000 }
    list[#list + 1] = { name = prefix .. "Total Returned Energy", field = "total_act_ret", scale = 1000 }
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
      { name = prefix .. "Energy", field = "total_act_energy", scale = 1000 },
      { name = prefix .. "Returned Energy", field = "total_act_ret_energy", scale = 1000 },
    }
  end,
  pm1 = function(id)
    local prefix, list = channelPrefix(id), {}
    for _, reading in ipairs(PM1) do
      list[#list + 1] = {
        name = prefix .. reading.suffix,
        field = reading.field,
        part = reading.part,
        format = reading.format,
        scale = reading.scale,
      }
    end
    return list
  end,
  voltmeter = function(id)
    local n = id >= 100 and id - 99 or id + 1
    return {
      { name = string.format("Analog %d Voltage", n), field = "voltage", format = "%.2f" },
      { name = string.format("Analog %d Value", n), field = "xvoltage", scaled = true },
    }
  end,
}

--- The variables a metering component can give, or nil for a component that isn't one.
--- @param key string
--- @return ShellyMeterVariable[]|nil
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
  return name:match("^Meter ") ~= nil
    or name:match("^Channel %d+ ") ~= nil
    or name:match("^Analog %d+ Voltage$") ~= nil
    or name:match("^Analog %d+ Value$") ~= nil
end

--- @param variable ShellyMeterVariable
--- @param status table
--- @return number|nil
local function read(variable, status)
  local value = status[variable.field]
  if variable.part then
    value = Select(value, variable.part)
  end
  value = tofinite(value)
  if not value or variable.scaled then
    return value
  end
  if variable.scale then
    value = value / variable.scale
  end
  -- Adding 0 turns a small negative reading rounded to -0 into 0.
  return tonumber(string.format(variable.format or ENERGY_FORMAT, value)) + 0
end

--- Create it with no meters; a sync finds the device's.
--- @return ShellyMeters meters
function Meters:new()
  local instance = setmetatable({}, self)
  instance.keys = {}
  instance.scaled = {}
  return instance
end

--- Show a metering component's readings. One it doesn't give stays as it was, and a scaled one shows only while its
--- scaling is set.
--- @param key string
--- @param status table
function Meters:_report(key, status)
  for _, variable in ipairs(variablesOf(key) or {}) do
    local value = read(variable, status)
    if value and (not variable.scaled or self.scaled[key]) then
      values:update(variable.name, value, "NUMBER")
    end
  end
end

--- Match the meters to the device's components and show each one's readings. A saved variable of a meter the device
--- no longer has goes.
--- @param config table<string, table> Shelly.GetConfig's result.
--- @param status table<string, table> The device's status by component key.
function Meters:sync(config, status)
  local live, scaled, owned = {}, {}, {}
  for key, componentStatus in pairs(status or {}) do
    local variables = variablesOf(key)
    if variables and type(componentStatus) == "table" then
      live[key] = true
      for _, variable in ipairs(variables) do
        if variable.scaled then
          scaled[key] = Scaling.isSet(Select(config, key, variable.field))
        end
        if not variable.scaled or scaled[key] then
          owned[variable.name] = true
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
  self.scaled = scaled
  for name, value in pairs(values:getValues()) do
    if ours(name) and not owned[name] and not Select(value, "deleted") then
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
