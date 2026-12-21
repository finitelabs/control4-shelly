--- Power metering for the Shelly's outputs (switch:0 is Output 1), for each one whose status reports apower, or says it
--- has a meter that can't read now:
---
--- - Output N Power (W), Output N Voltage (V), Output N Current (A) and Output N Energy (kWh) variables, plus
---   Output N Returned Energy (kWh) on a device that reports returned energy. Each is set only when its rounded value
---   changes.
--- - In Use and Idle events, fired when the power crosses the output's Output N In Use Level or Output N Idle Level,
---   and an Output N In Use variable that holds the state, unknown until the output's first reading and absent while
---   both levels are 0.
---
--- An output that doesn't meter power gets none of these, and an output that stops metering, or goes away, loses them.
--- One whose meter can't read keeps them as they were.

local log = require("lib.logging")
local constants = require("constants")
local events = require("lib.events")
local Programming = require("shelly.programming")
local values = require("lib.values")

require("drivers-common-public.global.lib")
require("lib.utils")

--- @class ShellyMeter
--- @field key string Its component key, switch:N.
--- @field number integer Its output number, N+1.
--- @field name string Its events' name: the device's, or Output N+1.
--- @field inUse boolean|nil Whether the output is in use, as last decided; nil until its first reading with a level set,
---   which starts from the saved In Use variable.
--- @field watts number|nil Its last power reading, to decide again from when a level changes.

--- @class ShellyPower
--- @field meters table<string, ShellyMeter> The metering outputs, by component key.
--- @field ready fun(): boolean Whether the driver has finished starting, so an event can fire.
local Power = {}
Power.__index = Power

Power.EVENTS_NAMESPACE = "power"

--- The outputs that have In Use and Idle levels in driver.xml.
Power.LEVEL_OUTPUTS = 4

--- Each variable: its name's suffix, how it reads the component's status, and how it is rounded.
local READINGS = {
  {
    suffix = "Power",
    format = "%.1f",
    field = function(status)
      return tonumber(status.apower)
    end,
  },
  {
    suffix = "Voltage",
    format = "%.1f",
    field = function(status)
      return tonumber(status.voltage)
    end,
  },
  {
    suffix = "Current",
    format = "%.3f",
    field = function(status)
      return tonumber(status.current)
    end,
  },
  {
    suffix = "Energy",
    format = "%.3f",
    field = function(status)
      local wh = tonumber(Select(status, "aenergy", "total"))
      return wh and wh / 1000
    end,
  },
  {
    suffix = "Returned Energy",
    format = "%.3f",
    field = function(status)
      local wh = tonumber(Select(status, "ret_aenergy", "total"))
      return wh and wh / 1000
    end,
  },
}

local IN_USE = "In Use"

local SUFFIXES = { [IN_USE] = true }
for _, reading in ipairs(READINGS) do
  SUFFIXES[reading.suffix] = true
end

--- @param number integer
--- @param suffix string
--- @return string
local function variableName(number, suffix)
  return string.format("Output %d %s", number, suffix)
end

--- @param name string
local function deleteIfSet(name)
  local value = values:getValue(name)
  if value and not value.deleted then
    values:delete(name)
  end
end

--- Set an output's In Use variable, stored at once though the readings may wait, so a power cut can't bring back a state
--- its event has already left.
--- @param number integer
--- @param inUse boolean
local function showInUse(number, inUse)
  if values:update(variableName(number, IN_USE), inUse, "BOOL") then
    values:flush()
  end
end

--- @param key string
--- @return integer|nil id
local function idOf(key)
  return tointeger(type(key) == "string" and key:match("^switch:(%d+)$"))
end

--- Whether an output has a meter: its status has a power reading, or a Gen1 one says so while its meter can't read.
--- @param status any
--- @return boolean
local function meters(status)
  return type(status) == "table" and (tonumber(status.apower) ~= nil or status.metered == true)
end

--- The group the levels show under, hidden while none shows.
Power.LABEL = "Power"

--- The names of an output's two level properties in Composer.
--- @param n integer
--- @return string inUse
--- @return string idle
function Power.levelProperties(n)
  return "Output " .. n .. " In Use Level", "Output " .. n .. " Idle Level"
end

--- @param n integer
--- @param shown boolean
local function showLevels(n, shown)
  local inUse, idle = Power.levelProperties(n)
  local attrib = shown and constants.SHOW_PROPERTY or constants.HIDE_PROPERTY
  C4:SetPropertyAttribs(inUse, attrib)
  C4:SetPropertyAttribs(idle, attrib)
end

--- An output's In Use and Idle levels in watts, or nil when both are 0. A level left at 0 takes the other's, and Idle is
--- never above In Use.
--- @param n integer
--- @return number|nil inUse
--- @return number|nil idle
local function levels(n)
  local inUseProperty, idleProperty = Power.levelProperties(n)
  local inUse = math.max(0, tonumber(Properties[inUseProperty]) or 0)
  local idle = math.max(0, tonumber(Properties[idleProperty]) or 0)
  if inUse == 0 and idle == 0 then
    return nil, nil
  end
  if inUse == 0 then
    inUse = idle
  end
  if idle == 0 or idle > inUse then
    idle = inUse
  end
  return inUse, idle
end

--- Create it with no meters; a sync finds the outputs that meter.
--- @param ready (fun(): boolean)|nil Whether the driver has finished starting; events fire only once it has.
--- @return ShellyPower power
function Power:new(ready)
  local instance = setmetatable({}, self)
  instance.meters = {}
  instance.ready = ready or function()
    return true
  end
  return instance
end

--- Hide every output's levels, until a metering output shows its own.
function Power:hideLevels()
  for n = 1, Power.LEVEL_OUTPUTS do
    showLevels(n, false)
  end
  C4:SetPropertyAttribs(Power.LABEL, constants.HIDE_PROPERTY)
end

--- @param item ShellyMeter
--- @param status table
function Power:_report(item, status)
  for _, reading in ipairs(READINGS) do
    local value = reading.field(status)
    if value then
      values:update(variableName(item.number, reading.suffix), tonumber(string.format(reading.format, value)), "NUMBER")
    end
  end
  local watts = tonumber(status.apower)
  if watts then
    item.watts = watts
  end
  self:_applyLevels(item, watts)
end

--- Decide whether the output is in use from a power reading, firing In Use or Idle when that changes. The first decision
--- since the driver loaded, and a quiet one, only set the state; either way a reading between the levels keeps the state
--- it had, from before the load too.
--- @param item ShellyMeter
--- @param watts number|nil
--- @param quiet boolean|nil
function Power:_applyLevels(item, watts, quiet)
  if not watts or item.number > Power.LEVEL_OUTPUTS then
    return
  end
  local inUse, idle = levels(item.number)
  if not inUse then
    item.inUse = nil
    deleteIfSet(variableName(item.number, IN_USE))
    return
  end
  local was = item.inUse
  if was == nil then
    local saved = values:getValue(variableName(item.number, IN_USE))
    was = saved ~= nil and not saved.deleted and saved.value == true
    quiet = true
  end
  local now
  if was then
    now = not (watts < idle)
  else
    now = watts > inUse
  end
  if now == item.inUse then
    return
  end
  item.inUse = now
  showInUse(item.number, now)
  if now == was then
    return
  end
  log:info("%s: %s at %.1f W", item.name, now and "in use" or "idle", watts)
  if not quiet and self.ready() then
    events:fire(Power.EVENTS_NAMESPACE, item.key .. (now and ":in_use" or ":idle"))
  end
end

--- @param key string
--- @param number integer
--- @param name string
function Power:_add(key, number, name)
  local item = self.meters[key] or { key = key }
  item.number = number
  item.name = name
  self.meters[key] = item
  if number <= Power.LEVEL_OUTPUTS then
    events:getOrAddEvent(Power.EVENTS_NAMESPACE, key .. ":in_use", name .. " In Use", "When " .. name .. " is in use")
    events:getOrAddEvent(Power.EVENTS_NAMESPACE, key .. ":idle", name .. " Idle", "When " .. name .. " is idle")
    showLevels(number, true)
  end
  return item
end

--- Match the metering outputs to the device's components, then show each one's readings. An output that went in use or
--- idle while the driver wasn't listening fires its event now.
--- @param config table<string, table> Shelly.GetConfig's result.
--- @param status table<string, table> The device's status by component key.
function Power:sync(config, status)
  local live = {}
  for key, componentStatus in pairs(status or {}) do
    local id = idOf(key)
    if id and meters(componentStatus) then
      local cfg = Select(config, key) or {}
      local own = type(cfg.name) == "string" and cfg.name:match("%S") and cfg.name or nil
      live[key] = self:_add(key, id + 1, own or ("Output " .. (id + 1)))
    end
  end
  for key, item in pairs(self.meters) do
    if not live[key] then
      log:info("%s no longer meters power; removing its power variables and events", item.name)
      self.meters[key] = nil
    end
  end
  -- Saved variables and events outlive a restart, while self.meters starts empty, so drop any no output now gives
  local numbers = {}
  for _, item in pairs(live) do
    numbers[item.number] = true
  end
  for name, value in pairs(values:getValues()) do
    local n, suffix = name:match("^Output (%d+) (.+)$")
    if SUFFIXES[suffix] and not numbers[tointeger(n)] and not Select(value, "deleted") then
      values:delete(name)
    end
  end
  for key, _ in pairs(Select(events:getEvents(), Power.EVENTS_NAMESPACE) or {}) do
    local component = key:match("^(.+):[a-z_]+$")
    if not live[component] then
      Programming.dropEvent(Power.EVENTS_NAMESPACE, key)
    end
  end
  local any = false
  for n = 1, Power.LEVEL_OUTPUTS do
    showLevels(n, numbers[n] == true)
    any = any or numbers[n] == true
  end
  C4:SetPropertyAttribs(Power.LABEL, any and constants.SHOW_PROPERTY or constants.HIDE_PROPERTY)
  for key, item in pairs(live) do
    -- A saved reading the output no longer gives, such as returned energy after a firmware change, goes too
    if tonumber(status[key].apower) then
      for _, reading in ipairs(READINGS) do
        if not reading.field(status[key]) then
          deleteIfSet(variableName(item.number, reading.suffix))
        end
      end
    end
    self:_report(item, status[key])
  end
end

--- Forget whether each output is in use, and its last reading, as the driver is pointed at another Shelly: its first
--- readings are no change. A saved In Use goes to idle, or a first reading between the levels would keep the last one's.
function Power:forget()
  for _, item in pairs(self.meters) do
    item.inUse, item.watts = nil, nil
  end
  for n = 1, Power.LEVEL_OUTPUTS do
    local saved = values:getValue(variableName(n, IN_USE))
    if saved and not saved.deleted and saved.value == true then
      showInUse(n, false)
    end
  end
end

--- Show a component's new status, when it is a metering output's.
--- @param key string
--- @param status table|nil The component's whole status.
function Power:changed(key, status)
  local item = self.meters[key]
  if item and type(status) == "table" then
    self:_report(item, status)
  end
end

--- Decide an output's In Use state again from its last reading, after one of its levels changed, without firing an
--- event. The device pushes power only when it changes, so the next reading may be a long way off.
--- @param n integer
function Power:levelsChanged(n)
  for _, item in pairs(self.meters) do
    if item.number == n then
      self:_applyLevels(item, item.watts, true)
    end
  end
end

return Power
