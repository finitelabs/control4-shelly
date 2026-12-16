--- The Shelly's gas sensor (gas:0) and its valve (valve:0):
---
--- - a Gas CONTACT_SENSOR connection, Opened from a mild or heavy leak until the sensor says there is none;
--- - Gas Alarm (none, mild, heavy, test or unknown), Gas Concentration (ppm, kept as it was while the device gives none),
---   Gas Sensor (warmup, normal, fault or unknown) and Gas Self Test (not_completed, completed, running or pending)
---   variables, and Gas Valve (closed, opened, closing, opening, checking, failure, not_connected or unknown) where the
---   device reports a valve;
--- - Gas Detected, Gas Heavy Leak, Gas Cleared, Gas Self-Test Passed and Gas Sensor Fault events, fired on a change the
---   driver sees. What the sensor last said is kept across a restart, so a leak that began or ended meanwhile fires.
---   Only a sensor's first state, with none kept, is no change, so it fires nothing.
---
--- The valve is opened and closed, the self-test started and the alarm muted with the driver's Execute Action command.

local log = require("lib.logging")
local bindings = require("lib.bindings")
local events = require("lib.events")
local persist = require("lib.persist")
local Programming = require("shelly.programming")
local values = require("lib.values")

require("drivers-common-public.global.lib")
require("lib.utils")

--- @class ShellyGas
--- @field bindingId integer|nil The Gas connection.
--- @field detected boolean|nil Whether a leak shows, as last told; nil until the device says.
--- @field alarm string|nil The last alarm state that says whether there is a leak, or the first one until one does.
--- @field sensor string|nil The sensor state last seen.
--- @field selfTest string|nil The self-test state last seen.
--- @field present boolean Whether the device has a gas sensor, as last synced.
--- @field valve boolean Whether the device reports a connected valve, as last synced or since.
local Gas = {}
Gas.__index = Gas

Gas.NAMESPACE = "gas"
Gas.KEY = "gas:0"
Gas.VALVE_KEY = "valve:0"

--- Persist key for what the sensor last said: detected, alarm, sensor and selfTest.
local STATE_PERSIST_KEY = "ShellyGas"

local LEAKS = { mild = true, heavy = true }

--- Alarm states that say nothing of a leak, so the contact and the events keep to the state before them.
local SILENT = { unknown = true, test = true }

--- Each event: its key, name and what its description says.
local EVENTS = {
  { key = "detected", name = "Gas Detected", says = "detects gas" },
  { key = "heavy", name = "Gas Heavy Leak", says = "detects a heavy gas leak" },
  { key = "cleared", name = "Gas Cleared", says = "no longer detects gas" },
  { key = "test", name = "Gas Self-Test Passed", says = "passes its self-test" },
  { key = "fault", name = "Gas Sensor Fault", says = "reports a sensor fault" },
}

local VARIABLES = { "Gas Alarm", "Gas Concentration", "Gas Sensor", "Gas Self Test" }

--- Create it as for a device with no gas sensor; restore() and a sync say whether it has one.
--- @return ShellyGas gas
function Gas:new()
  local instance = setmetatable({}, self)
  instance.present = false
  instance.valve = false
  return instance
end

--- @param detected boolean
--- @param first boolean
function Gas:_tell(detected, first)
  if self.bindingId then
    SendToProxy(self.bindingId, (first and "STATE_" or "") .. (detected and "OPENED" or "CLOSED"), {}, "NOTIFY")
  end
end

function Gas:_add()
  local binding = bindings:getOrAddDynamicBinding(Gas.NAMESPACE, Gas.KEY, "PROXY", true, "Gas", "CONTACT_SENSOR")
  if not binding then
    log:warn("Gas: could not add its contact connection")
    return
  end
  self.bindingId = binding.bindingId
  OBC[binding.bindingId] = function(_, _, bound)
    if toboolean(bound) and self.detected ~= nil then
      self:_tell(self.detected, true)
    end
  end
end

--- Keep the Gas connection from before, with what the sensor last said, until the device is reached.
function Gas:restore()
  if bindings:getDynamicBinding(Gas.NAMESPACE, Gas.KEY) then
    self.present = true
    local kept = persist:get(STATE_PERSIST_KEY, {})
    self.detected, self.alarm, self.sensor, self.selfTest = kept.detected, kept.alarm, kept.sensor, kept.selfTest
    self:_add()
  end
end

--- @param event string
function Gas:_fire(event)
  events:fire(Gas.NAMESPACE, Gas.KEY .. ":" .. event)
end

--- Show the sensor's reading; a change of state fires its events.
--- @param status table
function Gas:_report(status)
  local alarm, sensor = status.alarm_state, status.sensor_state
  if type(alarm) == "string" then
    values:update("Gas Alarm", alarm, "STRING")
  end
  if type(sensor) == "string" then
    values:update("Gas Sensor", sensor, "STRING")
  end
  if type(status.self_test_state) == "string" then
    values:update("Gas Self Test", status.self_test_state, "STRING")
  end
  -- A concentration the sensor can't give, as while it warms up, leaves the variable as it was.
  local ppm = tofinite(tonumber(status.ppm))
  if ppm then
    values:update("Gas Concentration", ppm, "NUMBER")
  end

  local before, beforeSensor, beforeTest, beforeDetected = self.alarm, self.sensor, self.selfTest, self.detected
  local first = before == nil
  local says = type(alarm) == "string" and not SILENT[alarm]
  if says or first and type(alarm) == "string" then
    self.alarm = alarm
  end
  if type(sensor) == "string" then
    self.sensor = sensor
  end
  if type(status.self_test_state) == "string" then
    self.selfTest = status.self_test_state
  end
  local detected = LEAKS[alarm] == true
  if says and detected ~= self.detected then
    local firstTell = self.detected == nil
    self.detected = detected
    self:_tell(detected, firstTell)
  end
  if
    self.alarm ~= before
    or self.sensor ~= beforeSensor
    or self.selfTest ~= beforeTest
    or self.detected ~= beforeDetected
  then
    persist:set(
      STATE_PERSIST_KEY,
      { detected = self.detected, alarm = self.alarm, sensor = self.sensor, selfTest = self.selfTest }
    )
  end
  if not first and alarm ~= before then
    if LEAKS[alarm] and not LEAKS[before] then
      log:info("Gas: %s leak detected", alarm)
      self:_fire("detected")
    end
    if alarm == "heavy" then
      self:_fire("heavy")
    elseif alarm == "none" and LEAKS[before] then
      log:info("Gas: cleared")
      self:_fire("cleared")
    end
  end
  -- The test alarm only sounds during a self-test; the test has passed once it says completed.
  if beforeTest ~= nil and self.selfTest == "completed" and beforeTest ~= "completed" then
    log:info("Gas: self-test completed")
    self:_fire("test")
  end
  if beforeSensor ~= nil and sensor == "fault" and beforeSensor ~= "fault" then
    log:warn("Gas: the sensor reports a fault")
    self:_fire("fault")
  end
end

--- @param status table|nil
local function reportValve(status)
  local state = Select(status, "state")
  if type(state) == "string" then
    values:update("Gas Valve", state, "STRING")
  end
end

--- @param name string
local function deleteIfSet(name)
  local saved = values:getValue(name)
  if saved and not saved.deleted then
    values:delete(name)
  end
end

--- Whether a valve:0 status is a valve the device can open and close: a Shelly Gas with none still reports one, as
--- not_connected.
--- @param status any
--- @return boolean
local function hasValve(status)
  return status ~= nil and Select(status, "state") ~= "not_connected"
end

--- Match the gas sensor and valve to the device's components, then show their readings.
--- @param config table<string, table> Shelly.GetConfig's result.
--- @param status table<string, table> The device's status by component key.
function Gas:sync(config, status)
  status = type(status) == "table" and status or {}
  self.present = Select(config, Gas.KEY) ~= nil or status[Gas.KEY] ~= nil
  if self.present then
    self:_add()
    for _, e in ipairs(EVENTS) do
      events:getOrAddEvent(Gas.NAMESPACE, Gas.KEY .. ":" .. e.key, e.name, "When the gas sensor " .. e.says)
    end
    if type(status[Gas.KEY]) == "table" then
      self:_report(status[Gas.KEY])
    end
  else
    if bindings:getDynamicBinding(Gas.NAMESPACE, Gas.KEY) then
      log:info("The Shelly has no gas sensor; removing its connection")
      bindings:retireBinding(Gas.NAMESPACE, Gas.KEY)
    end
    self.bindingId, self.detected, self.alarm, self.sensor, self.selfTest = nil, nil, nil, nil, nil
    if persist:get(STATE_PERSIST_KEY) ~= nil then
      persist:delete(STATE_PERSIST_KEY)
    end

    for key, _ in pairs(Select(events:getEvents(), Gas.NAMESPACE) or {}) do
      Programming.dropEvent(Gas.NAMESPACE, key)
    end
    for _, name in ipairs(VARIABLES) do
      deleteIfSet(name)
    end
  end
  self.valve = hasValve(status[Gas.VALVE_KEY])
  if status[Gas.VALVE_KEY] ~= nil then
    reportValve(status[Gas.VALVE_KEY])
  else
    deleteIfSet("Gas Valve")
  end
end

--- Forget the self-test, as when the driver has another Shelly: one that other did before isn't one it just passed.
--- The alarm and the sensor's state stay, as programming may still wait for an alarm to clear.
function Gas:forget()
  self.selfTest = nil
  local kept = persist:get(STATE_PERSIST_KEY)
  if kept and kept.selfTest ~= nil then
    kept.selfTest = nil
    persist:set(STATE_PERSIST_KEY, kept)
  end
end

--- Show a component's new status, when it is the gas sensor's or its valve's.
--- @param key string
--- @param status table|nil
function Gas:changed(key, status)
  if type(status) ~= "table" then
    return
  end
  if key == Gas.KEY and self.present then
    self:_report(status)
  elseif key == Gas.VALVE_KEY then
    self.valve = hasValve(status)
    reportValve(status)
  end
end

return Gas
