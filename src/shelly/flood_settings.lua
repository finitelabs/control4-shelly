--- A flood sensor's two settings (flood:N config):
---
--- - alarm_mode, in Flood Alarm Mode. The Shelly app shows it as Flood mode with an Intense, Normal or Economic alarm,
---   or as Rain mode.
--- - report_holdoff, in Flood Hold Time: the seconds water must stay, or stay away, before the device reports it. The
---   device takes 0 to 60 in steps of 5.
---
--- Each property shows the device's value and is hidden on a device whose config carries none. A change goes to a
--- connected device at once, each setting in a call of its own. A battery Shelly is asleep most of the time, so its
--- change is kept, through a driver restart too, and sent when the Shelly next wakes, as is one it couldn't take just
--- then; until then the property shows the change and the driver is told that one waits. The device says when its
--- config changed, and the driver reads it again then.

local log = require("lib.logging")
local persist = require("lib.persist")
local PropertyList = require("shelly.property_list")
local RpcClient = require("shelly.rpc")

require("drivers-common-public.global.lib")
require("lib.utils")

--- @class ShellyFloodValues
--- @field alarm_mode string|nil
--- @field report_holdoff number|nil

--- @class ShellyFloodSettings
--- @field call fun(method: string, params: table|nil): Deferred Calls a method on the device.
--- @field isConnected fun(): boolean Whether the device can be called now.
--- @field sleeps fun(): boolean Whether the device sleeps between wakes, as a battery Shelly does.
--- @field ids integer[] The flood components with an alarm mode, as last synced, in order.
--- @field configs table<integer, ShellyFloodValues> Each one's settings on the device.
--- @field device ShellyFloodValues The device's settings, as last read; empty when it has none.
--- @field wanted ShellyFloodValues The changes the device hasn't taken yet.
--- @field busy boolean Whether a change is on its way to the device.
--- @field onWaiting fun()|nil Called when a change starts to wait for the device, and when none waits any more.
--- @field toldWaiting boolean|nil Whether a change waited when onWaiting was last called.
local FloodSettings = {}
FloodSettings.__index = FloodSettings

FloodSettings.MODE_PROPERTY = "Flood Alarm Mode"
FloodSettings.HOLD_PROPERTY = "Flood Hold Time"

--- Each mode the device takes and what Composer shows for it, as the Shelly app names them.
FloodSettings.MODES = {
  { mode = "intense", label = "Flood: Intense" },
  { mode = "normal", label = "Flood: Normal" },
  { mode = "disabled", label = "Flood: Economic" },
  { mode = "rain", label = "Rain" },
}

--- What Composer shows for each mode, in order.
--- @return string[] labels
function FloodSettings.labels()
  local labels = {}
  for i, known in ipairs(FloodSettings.MODES) do
    labels[i] = known.label
  end
  return labels
end

--- The hold times the device takes, in seconds.
FloodSettings.HOLD_MAX_S = 60
FloodSettings.HOLD_STEP_S = 5

local FIELDS = { "alarm_mode", "report_holdoff" }

--- What the log calls each setting.
local NAMES = { alarm_mode = "flood alarm mode", report_holdoff = "flood hold time" }

--- Persist key for the device's settings and the changes that wait for it, so both show after a driver restart while
--- the device sleeps.
local SETTINGS_PERSIST_KEY = "ShellyFloodSettings"

--- What Composer shows for a mode; a mode the driver doesn't know shows under the device's own name.
--- @param mode string
--- @return string label
function FloodSettings.labelOf(mode)
  for _, known in ipairs(FloodSettings.MODES) do
    if known.mode == mode then
      return known.label
    end
  end
  return mode
end

--- The device's mode a Flood Alarm Mode item names.
--- @param label any
--- @return string|nil mode nil for anything but one of the list's own items.
function FloodSettings.modeOf(label)
  for _, known in ipairs(FloodSettings.MODES) do
    if known.label == label then
      return known.mode
    end
  end
  return nil
end

--- The hold time the device takes for a typed one: within its range, at the nearest step.
--- @param value any
--- @return integer|nil seconds nil for anything but a number.
function FloodSettings.holdOf(value)
  local seconds = tonumber(value)
  if not seconds or seconds ~= seconds then
    return nil
  end
  seconds = InRange(seconds, 0, FloodSettings.HOLD_MAX_S)
  return round(seconds / FloodSettings.HOLD_STEP_S) * FloodSettings.HOLD_STEP_S
end

--- @param field string
--- @param value string|number
--- @return string
local function say(field, value)
  if field == "alarm_mode" then
    return FloodSettings.labelOf(tostring(value))
  end
  return string.format("%d s", round(tonumber(value)))
end

--- @param values any
--- @return ShellyFloodValues
local function read(values)
  local out = {}
  if type(values) == "table" then
    out.alarm_mode = type(values.alarm_mode) == "string" and values.alarm_mode or nil
    out.report_holdoff = type(values.report_holdoff) == "number" and values.report_holdoff or nil
  end
  return out
end

--- Create it with no settings known: restore() brings back the ones kept, and a sync gives the device's.
--- @param call fun(method: string, params: table|nil): Deferred
--- @param isConnected fun(): boolean
--- @param sleeps fun(): boolean
--- @return ShellyFloodSettings settings
function FloodSettings:new(call, isConnected, sleeps)
  return setmetatable({
    call = call,
    isConnected = isConnected,
    sleeps = sleeps,
    ids = {},
    configs = {},
    device = {},
    wanted = {},
    busy = false,
  }, self)
end

--- Whether a change waits for the device.
--- @return boolean waiting
function FloodSettings:waiting()
  return next(self.wanted) ~= nil
end

--- @private
function FloodSettings:_keep()
  if next(self.device) then
    persist:set(SETTINGS_PERSIST_KEY, { device = self.device, wanted = self.wanted })
  else
    persist:delete(SETTINGS_PERSIST_KEY)
  end
  local waiting = self:waiting()
  if waiting ~= self.toldWaiting then
    self.toldWaiting = waiting
    if self.onWaiting then
      self.onWaiting()
    end
  end
end

--- What a property shows: the change that waits, or else the device's value.
--- @private
--- @param field string
--- @return string|number|nil
function FloodSettings:_shown(field)
  local value = self.wanted[field]
  if value == nil then
    value = self.device[field]
  end
  return value
end

--- What Flood Alarm Mode shows.
--- @return string|nil label nil when the device has no alarm mode.
function FloodSettings:modeLabel()
  local mode = self:_shown("alarm_mode")
  return mode and FloodSettings.labelOf(mode) or nil
end

--- What Flood Hold Time shows.
--- @return number|nil seconds nil when the device has no hold time.
function FloodSettings:hold()
  return self:_shown("report_holdoff")
end

--- Show each property with the device's value or the change that waits, or hide it on a device with none.
function FloodSettings:show()
  local label = self:modeLabel()
  SetPropertyVisible(FloodSettings.MODE_PROPERTY, label ~= nil)
  if label then
    local labels = FloodSettings.labels()
    if not FloodSettings.modeOf(label) then
      labels[#labels + 1] = label
    end
    PropertyList.show(FloodSettings.MODE_PROPERTY, labels, label)
  end
  local hold = self:hold()
  SetPropertyVisible(FloodSettings.HOLD_PROPERTY, hold ~= nil)
  if hold then
    UpdateProperty(FloodSettings.HOLD_PROPERTY, string.format("%d", round(hold)))
  end
end

--- Pick up the settings and the waiting changes the driver knew before a restart.
function FloodSettings:restore()
  local kept = persist:get(SETTINGS_PERSIST_KEY)
  self.device = read(Select(kept, "device"))
  self.wanted = next(self.device) and read(Select(kept, "wanted")) or {}
  self.toldWaiting = self:waiting()
  self:show()
end

--- Forget the settings and any waiting change, as when the driver is pointed at another Shelly.
function FloodSettings:forget()
  self.ids, self.configs = {}, {}
  self.device, self.wanted = {}, {}
  self:_keep()
  self:show()
end

--- Send the first waiting change to each flood sensor that doesn't have it yet, if the device can be called now, and
--- then the next. Each setting goes in a call of its own, the mode first, so a refusal is of that setting alone.
--- @private
function FloodSettings:_send()
  if self.busy or #self.ids == 0 or not self.isConnected() then
    return
  end
  local field
  for _, name in ipairs(FIELDS) do
    if self.wanted[name] ~= nil then
      field = name
      break
    end
  end
  if not field then
    return
  end
  local value = self.wanted[field]
  local ids = {}
  for _, id in ipairs(self.ids) do
    if self.configs[id][field] ~= value then
      ids[#ids + 1] = id
    end
  end
  --- The calls are over: the device has what they set, and a change it has no longer waits.
  local function settle()
    self.busy = false
    self.device = read(self.configs[self.ids[1]])
    for _, name in ipairs(FIELDS) do
      if self.wanted[name] == self.device[name] then
        self.wanted[name] = nil
      end
    end
  end
  local function step(i)
    local id = ids[i]
    if not id then
      return nil
    end
    return self.call("Flood.SetConfig", { id = id, config = { [field] = value } }):next(function()
      -- A sync while the call was on its way may have replaced what was read before it, or dropped the sensor.
      if self.configs[id] then
        self.configs[id][field] = value
      end
      return step(i + 1)
    end)
  end
  if #ids == 0 then
    settle()
    self.wanted[field] = nil
    self:_keep()
    self:show()
    self:_send()
    return
  end
  self.busy = true
  step(1):next(function()
    settle()
    log:print("The Shelly's %s is now %s", NAMES[field], say(field, value))
    self:_keep()
    self:show()
    self:_send()
  end, function(err)
    settle()
    local passing = RpcClient.notRefused(err)
    -- A Shelly that sleeps is read again at its next wake, and one that dropped the connection when it connects again.
    -- One that stays connected isn't, so a change it couldn't take is dropped rather than shown as its setting.
    if Select(err, "code") == -1 or (passing and self.sleeps()) then
      log:info(
        "The Shelly didn't take the %s change just then; it waits for the Shelly's next wake: %s",
        NAMES[field],
        tostring(Select(err, "message"))
      )
      self:_keep()
      self:show()
      return
    end
    log:warn(
      passing and "The Shelly couldn't take %s as its %s just then: %s" or "The Shelly refused %s as its %s: %s",
      say(field, value),
      NAMES[field],
      tostring(Select(err, "message"))
    )
    if self.wanted[field] == value then
      self.wanted[field] = nil
    end
    self:_keep()
    self:show()
    -- The other setting, or a pick made while this one was on its way, still goes while the device is awake.
    self:_send()
  end)
end

--- The device synced: show the settings it has, and send it the changes that waited for it.
--- @param config table|nil Shelly.GetConfig's result.
function FloodSettings:sync(config)
  local ids, configs = {}, {}
  for key, component in pairs(type(config) == "table" and config or {}) do
    local id = tointeger(tostring(key):match("^flood:(%d+)$"))
    local values = read(component)
    if id and values.alarm_mode then
      ids[#ids + 1] = id
      configs[id] = values
    end
  end
  table.sort(ids)
  self.ids, self.configs = ids, configs
  self.device = read(configs[ids[1]])
  for _, field in ipairs(FIELDS) do
    local wanted = self.wanted[field]
    if wanted ~= nil then
      if self.device[field] == nil then
        log:warn("Dropped the %s picked, %s: the Shelly has none now", NAMES[field], say(field, wanted))
        self.wanted[field] = nil
      else
        local taken = true
        for _, id in ipairs(ids) do
          taken = taken and configs[id][field] == wanted
        end
        if taken then
          self.wanted[field] = nil
        end
      end
    end
  end
  self:_keep()
  self:show()
  self:_send()
end

--- Change one setting. A device that isn't connected takes it when it next syncs, as a battery Shelly does when it
--- wakes.
--- @private
--- @param field string
--- @param value string|number
function FloodSettings:_set(field, value)
  -- While a change is on its way the device's value is about to move, so any pick is kept until that settles.
  if self.busy or value ~= self.device[field] then
    self.wanted[field] = value
  else
    self.wanted[field] = nil
  end
  self:_keep()
  self:show()
  if self.wanted[field] ~= nil and not self.busy then
    if self.isConnected() then
      self:_send()
    else
      log:print("The Shelly takes the %s %s at its next wake", NAMES[field], say(field, value))
    end
  end
end

--- Put the flood sensor in an alarm mode.
--- @param label any A Flood Alarm Mode item.
--- @return boolean taken Whether the mode was sent or is kept for the device.
function FloodSettings:setMode(label)
  if not self.device.alarm_mode then
    log:warn("Not changing the flood alarm mode: this Shelly has no flood alarm mode")
    return false
  end
  local mode = FloodSettings.modeOf(label)
  if not mode then
    log:warn("Not changing the flood alarm mode: '%s' isn't one of its modes", tostring(label))
    self:show()
    return false
  end
  self:_set("alarm_mode", mode)
  return true
end

--- Set how long water must stay, or stay away, before the flood sensor reports it.
--- @param value any Seconds; the device takes the nearest step in its range.
--- @return boolean taken Whether the time was sent or is kept for the device.
function FloodSettings:setHold(value)
  if not self.device.report_holdoff then
    log:warn("Not changing the flood hold time: this Shelly has no flood hold time")
    return false
  end
  local seconds = FloodSettings.holdOf(value)
  if not seconds then
    log:warn("Not changing the flood hold time: '%s' isn't a number of seconds", tostring(value))
    self:show()
    return false
  end
  self:_set("report_holdoff", seconds)
  return true
end

return FloodSettings
