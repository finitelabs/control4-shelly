--- The Shelly's sensors, each kept by its component key:
---
--- - temperature:N: a TEMPERATURE_VALUE connection and Temperature C and Temperature F variables.
--- - humidity:N: a HUMIDITY_VALUE connection and a Humidity variable.
--- - flood:N: a CONTACT_SENSOR connection, Opened while it detects water, Flood Detected and Flood Cleared events, and
---   a Flood Detected variable, true while it does. One that can say its sensing cable is unplugged, and so can't
---   detect water, has a Flood Cable Unplugged variable, true while it is.
--- - smoke:N: a CONTACT_SENSOR connection, Opened while it detects smoke, Smoke Detected and Smoke Cleared events, a
---   Smoke Test event on one that says when it is tested, a
---   Smoke Detected variable, true while it does, and a Smoke Muted variable, true while its alarm is muted.
--- - presencezone:N: a CONTACT_SENSOR connection, Opened while the zone is occupied, Zone Occupied and Zone Vacant
---   events, and a Zone N Objects variable with the number of people in it.
--- - window:N: a CONTACT_SENSOR connection, Opened while the door or window is open, Opened and Closed events, and a
---   Door/Window Open variable, true while it is.
--- - motion:N: a CONTACT_SENSOR connection, Opened while it detects motion, Detected and Cleared events, and a Motion
---   Detected variable, true while it does.
--- - illuminance:N: an Illuminance variable in lux, where the device reports lux, and an Illumination variable (Dark,
---   Twilight or Bright) with Illumination Dark, Twilight and Bright events, where it reports its light level.
--- - devicepower:0: a Battery variable in percent, and a Battery Low event.
--- - wifi: a Signal variable in dBm.
---
--- Each is numbered by its component id's range: the device's own count from 1 (id 0 is 1), add-ons from id 100 and zones
--- from id 200 count from 1 again, and a number already taken goes to the next free one. Number 1 takes the plain names
--- (Temperature, Temperature C, Flood) and the others are numbered, so an add-on never renames the device's own; an
--- add-on alone in its second slot is number 2, and removing an add-on can renumber another's variables. Connections are
--- kept by component key, so a renumbering keeps their bindings. Zones are always numbered. A connection or event takes
--- the device's own name for its component when it has one; variables keep their numbered names.
---
--- Events fire on a change of state the driver sees, from a report or from a reconnect's sync, the same as the contact
--- proxies' own Opened and Closed. Each sensor's number and last state are kept across a restart, so a report that
--- arrives before the device is reached, such as a sleeping device's webhook, shows and fires as it would have before.
--- Only a sensor's first state, with none kept, is no change, so it fires nothing.
---
--- A battery flood or smoke sensor calls once as its alarm starts and once as it ends, and a call can be lost. So an
--- alarm that starts while the last one still shows is a new one: its connection closes and opens again, and its
--- Detected event fires.

local log = require("lib.logging")
local persist = require("lib.persist")
local bindings = require("lib.bindings")
local events = require("lib.events")
local Programming = require("shelly.programming")
local values = require("lib.values")

require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
require("lib.utils")

--- @class ShellyMeasurement
--- @field key string Its component key.
--- @field name string Its connection's name.
--- @field number integer|nil Its number among its kind, from 1; nil until a sync numbers it.
--- @field bindingId integer|nil Its value connection.
--- @field value number|nil Its last reading, as sent to the connection.
--- @field boundAt number|nil When its connection was last bound, in milliseconds.

--- @class ShellySensorContact
--- @field key string Its component key.
--- @field kind string flood, smoke, presencezone, window or motion.
--- @field name string Its connection's and events' name.
--- @field number integer|nil Its number among its kind, from 1; nil until a sync numbers it.
--- @field bindingId integer|nil Its CONTACT_SENSOR connection.
--- @field detected boolean|nil Whether it detects what it senses, or is open, as last shown; nil until the device says.
--- @field testedAt integer|nil When a smoke sensor last told of a test, as os.time().
--- @field unplugged boolean|nil Whether a flood sensor says its cable is unplugged; nil for one not known to say so.
--- @field alarmedAt number|nil When it last said its alarm started, in milliseconds; nil since the driver started.

--- @class ShellySensors
--- @field measurements table<string, ShellyMeasurement> The temperature and humidity sensors, by component key.
--- @field contacts table<string, ShellySensorContact> The flood, smoke, presence, contact and motion sensors, by
---   component key.
--- @field readings table<string, integer> The illuminance sensors' numbers, by component key.
--- @field illumination table<string, string> The illuminance sensors' last light level (dark, twilight or bright), by
---   component key.
--- @field battery number|nil The battery's last percent.
--- @field batteryLow boolean|nil Whether the battery counts as low; nil until its first reading.
--- @field synced boolean Whether a sync has read the device since the driver started. Before it, a status holds only
---   what a webhook brought, so an error it doesn't have may still stand.
local Sensors = {}
Sensors.__index = Sensors

Sensors.MEASUREMENT_NAMESPACE = "measurement"
Sensors.CONTACT_NAMESPACE = "sensor"
Sensors.EVENTS_NAMESPACE = "sensor"

--- A battery at or below this percent is low.
Sensors.BATTERY_LOW_PERCENT = 20
--- A low battery stops being low only above this percent, so one that wavers around the low level fires once.
Sensors.BATTERY_RECOVERED_PERCENT = 25

local BATTERY_KEY = "devicepower:0"

--- Persist key for each sensor's number and last state.
local STATE_PERSIST_KEY = "ShellySensors"
local BATTERY_LOW_EVENT = "battery:low"

--- The error a flood sensor reports while its sensing cable is out.
local CABLE_UNPLUGGED = "cable_unplugged"

--- What follows a smoke sensor's key in the key of its Test event.
local TEST_EVENT = ":test"

--- How long a test told again is the same one: a sensor that is awake tells it by its webhook and its connection both.
local TEST_REPEAT_S = 5

-- A device tells one alarm both by its status and by its call, and might repeat the call while the alarm lasts, so one
-- this soon after the last is the same alarm. Longer would risk taking a new alarm for the old one.
local SAME_ALARM_MS = 30 * ONE_SECOND

-- Within a second of a bind, a consumer's ask is answered by the bind's own tell.
local ASKED_WITH_BIND_MS = ONE_SECOND

--- Each measured kind: its connection's class and name, its scale, and how its reading is shown.
local MEASURED = {
  temperature = {
    class = "TEMPERATURE_VALUE",
    name = "Temperature",
    scale = "CELSIUS",
    field = function(status)
      return tonumber(status.tC)
    end,
    show = function(number, status, celsius)
      local suffix = number == 1 and "" or (" " .. number)
      values:update("Temperature" .. suffix .. " C", round(celsius, 1), "NUMBER")
      local fahrenheit = tonumber(status.tF) or c2f(celsius)
      values:update("Temperature" .. suffix .. " F", round(fahrenheit, 1), "NUMBER")
    end,
    variables = function(number)
      local suffix = number == 1 and "" or (" " .. number)
      return { "Temperature" .. suffix .. " C", "Temperature" .. suffix .. " F" }
    end,
  },
  humidity = {
    class = "HUMIDITY_VALUE",
    name = "Humidity",
    scale = "PERCENT",
    field = function(status)
      return tonumber(status.rh)
    end,
    show = function(number, _, percent)
      values:update("Humidity" .. (number == 1 and "" or (" " .. number)), round(percent, 1), "NUMBER")
    end,
    variables = function(number)
      return { "Humidity" .. (number == 1 and "" or (" " .. number)) }
    end,
  },
}

--- Each contact kind: its plain name, its events, what reads as detected, and what its state variable's name ends
--- with, for a kind that has one.
local CONTACTS = {
  flood = {
    name = "Flood",
    state = "Detected",
    numberedAlways = false,
    detected = function(status)
      return status.alarm
    end,
    on = { key = "detected", name = "Detected", says = "detects water" },
    off = { key = "cleared", name = "Cleared", says = "is dry again" },
  },
  smoke = {
    name = "Smoke",
    state = "Detected",
    numberedAlways = false,
    detected = function(status)
      return status.alarm
    end,
    on = { key = "detected", name = "Detected", says = "detects smoke" },
    off = { key = "cleared", name = "Cleared", says = "no longer detects smoke" },
  },
  presencezone = {
    name = "Zone",
    numberedAlways = true,
    detected = function(status)
      return status.value
    end,
    on = { key = "occupied", name = "Occupied", says = "is occupied" },
    off = { key = "vacant", name = "Vacant", says = "is vacant" },
  },
  window = {
    name = "Door/Window",
    state = "Open",
    numberedAlways = false,
    detected = function(status)
      return status.open
    end,
    on = { key = "opened", name = "Opened", says = "opens" },
    off = { key = "closed", name = "Closed", says = "closes" },
  },
  motion = {
    name = "Motion",
    state = "Detected",
    numberedAlways = false,
    detected = function(status)
      return status.motion
    end,
    on = { key = "detected", name = "Detected", says = "detects motion" },
    off = { key = "cleared", name = "Cleared", says = "no longer detects motion" },
  },
}

--- Each light level an illuminance sensor reports, as its variable shows it.
local ILLUMINATION = { dark = "Dark", twilight = "Twilight", bright = "Bright" }

-- The variables this module owns, so those a device no longer gives go, even after a restart.
local OWNED = {
  "^Temperature [CF]$",
  "^Temperature %d+ [CF]$",
  "^Humidity$",
  "^Humidity %d+$",
  "^Illuminance$",
  "^Illuminance %d+$",
  "^Illumination$",
  "^Illumination %d+$",
  "^Zone %d+ Objects$",
  "^Smoke Muted$",
  "^Smoke %d+ Muted$",
  "^Flood Detected$",
  "^Flood %d+ Detected$",
  "^Flood Cable Unplugged$",
  "^Flood %d+ Cable Unplugged$",
  "^Smoke Detected$",
  "^Smoke %d+ Detected$",
  "^Motion Detected$",
  "^Motion %d+ Detected$",
  "^Door/Window Open$",
  "^Door/Window %d+ Open$",
  "^Battery$",
  "^Signal$",
}

--- @param key any
--- @return string|nil kind
--- @return integer|nil id
local function split(key)
  if type(key) ~= "string" then
    return nil, nil
  end
  local kind, id = key:match("^(%a+):(%d+)$")
  return kind, tointeger(id)
end

--- @param cfg any
--- @return string|nil
local function ownName(cfg)
  local name = type(cfg) == "table" and cfg.name or nil
  return type(name) == "string" and name:match("%S") and name or nil
end

--- Number the components of one kind as the module header says, and put their keys in order; a clash takes the next
--- free number.
--- @param keys string[]
--- @return table<string, integer>
local function numberOf(keys)
  table.sort(keys, function(a, b)
    return select(2, split(a)) < select(2, split(b))
  end)
  local numbers, taken = {}, {}
  for _, key in ipairs(keys) do
    local _, id = split(key)
    local n = id >= 200 and id - 199 or id >= 100 and id - 99 or id + 1
    while taken[n] do
      n = n + 1
    end
    taken[n] = true
    numbers[key] = n
  end
  return numbers
end

--- @param plain string
--- @param number integer
--- @param always boolean
--- @return string
local function numbered(plain, number, always)
  return (always or number > 1) and (plain .. " " .. number) or plain
end

--- @param number integer
--- @return string
local function smokeMuted(number)
  return number == 1 and "Smoke Muted" or ("Smoke " .. number .. " Muted")
end

--- The variable that says whether a contact sensor detects now, such as Flood Detected or Door/Window 2 Open.
--- @param kind string
--- @param number integer
--- @return string|nil name nil for a kind with no such variable.
local function stateVariable(kind, number)
  local spec = CONTACTS[kind]
  return spec.state and (numbered(spec.name, number, false) .. " " .. spec.state) or nil
end

--- @param number integer
--- @return string
local function cableUnplugged(number)
  return numbered("Flood", number, false) .. " Cable Unplugged"
end

--- Create it with no sensors: restore() brings back the saved ones, and a sync matches them to the device's.
--- @return ShellySensors sensors
function Sensors:new()
  local instance = setmetatable({}, self)
  instance.measurements = {}
  instance.contacts = {}
  instance.readings = {}
  instance.illumination = {}
  instance.battery = nil
  instance.batteryLow = nil
  instance.synced = false
  return instance
end

--- @param item ShellyMeasurement
--- @param idBinding integer
local function tellValue(item, idBinding)
  local scale = MEASURED[(split(item.key))].scale
  if item.value ~= nil then
    SendToProxy(idBinding, "VALUE_CHANGED", SensorValueParams(item.value, scale), "NOTIFY")
  end
end

--- @param key string
--- @param name string
--- @param number integer|nil
--- @return ShellyMeasurement|nil
function Sensors:_addMeasurement(key, name, number)
  local kind = MEASURED[(split(key))]
  local binding = bindings:getOrAddDynamicBinding(Sensors.MEASUREMENT_NAMESPACE, key, "CONTROL", true, name, kind.class)
  if not binding then
    log:warn("%s: could not add its %s connection", name, kind.class)
    return nil
  end
  local item = self.measurements[key] or { key = key }
  item.name = name
  item.number = number
  item.bindingId = binding.bindingId
  self.measurements[key] = item
  RFP[binding.bindingId] = function(idBinding, strCommand)
    if strCommand ~= "GET_SENSOR_VALUE" and strCommand ~= "GET_VALUE" then
      return
    end
    if item.boundAt ~= nil and C4:GetTime() - item.boundAt < ASKED_WITH_BIND_MS then
      return
    end
    tellValue(item, idBinding)
  end
  OBC[binding.bindingId] = function(idBinding, _, bound)
    if toboolean(bound) then
      item.boundAt = C4:GetTime()
      tellValue(item, idBinding)
    end
  end
  return item
end

--- @param item ShellySensorContact
--- @param state boolean
--- @param first boolean
local function tellContact(item, state, first)
  if item.bindingId then
    SendToProxy(item.bindingId, (first and "STATE_" or "") .. (state and "OPENED" or "CLOSED"), {}, "NOTIFY")
  end
end

--- @param key string
--- @param name string
--- @param number integer|nil
--- @return ShellySensorContact|nil
function Sensors:_addContact(key, name, number)
  local kind = split(key)
  local binding = bindings:getOrAddDynamicBinding(Sensors.CONTACT_NAMESPACE, key, "PROXY", true, name, "CONTACT_SENSOR")
  if not binding then
    log:warn("%s: could not add its contact connection", name)
    return nil
  end
  local item = self.contacts[key] or { key = key, kind = kind }
  item.name = name
  item.number = number
  item.bindingId = binding.bindingId
  self.contacts[key] = item
  OBC[binding.bindingId] = function(_, _, bound)
    if toboolean(bound) and item.detected ~= nil then
      tellContact(item, item.detected, true)
    end
  end
  return item
end

--- Keep each sensor's number and last state, so a restart picks them up.
function Sensors:_save()
  local state = {
    measurements = {},
    contacts = {},
    readings = {},
    illumination = {},
    battery = self.battery,
    batteryLow = self.batteryLow,
  }
  for key, item in pairs(self.measurements) do
    if item.number then
      state.measurements[key] = { number = item.number, value = item.value }
    end
  end
  for key, item in pairs(self.contacts) do
    if item.number then
      state.contacts[key] = { number = item.number, detected = item.detected, unplugged = item.unplugged }
    end
  end
  for key, number in pairs(self.readings) do
    state.readings[key] = number
  end
  for key, level in pairs(self.illumination) do
    state.illumination[key] = level
  end
  persist:set(STATE_PERSIST_KEY, state)
end

--- Keep the sensors' connections from before, with the numbers and states they had, until the device is reached. One
--- with no number kept isn't numbered until a sync, since its number depends on the device's other components, so
--- nothing is shown for it before then.
function Sensors:restore()
  local state = persist:get(STATE_PERSIST_KEY, {})
  state = type(state) == "table" and state or {}
  local function saved(group, key)
    local entry = Select(state, group, key)
    return type(entry) == "table" and entry or {}
  end
  for key, binding in pairs(bindings:getDynamicBindings(Sensors.MEASUREMENT_NAMESPACE)) do
    local kind = split(key)
    if MEASURED[kind] and not self.measurements[key] and binding.displayName then
      local entry = saved("measurements", key)
      local item = self:_addMeasurement(key, binding.displayName, tointeger(entry.number))
      if item then
        item.value = tonumber(entry.value)
      end
    end
  end
  for key, binding in pairs(bindings:getDynamicBindings(Sensors.CONTACT_NAMESPACE)) do
    local kind = split(key)
    if CONTACTS[kind] and not self.contacts[key] and binding.displayName then
      local entry = saved("contacts", key)
      local item = self:_addContact(key, binding.displayName, tointeger(entry.number))
      if item and type(entry.detected) == "boolean" then
        item.detected = entry.detected
      end
      if item and type(entry.unplugged) == "boolean" then
        item.unplugged = entry.unplugged
      end
    end
  end
  for key, number in pairs(type(state.readings) == "table" and state.readings or {}) do
    if split(key) == "illuminance" and tointeger(number) then
      self.readings[key] = tointeger(number)
    end
  end
  for key, level in pairs(type(state.illumination) == "table" and state.illumination or {}) do
    if split(key) == "illuminance" and ILLUMINATION[level] then
      self.illumination[key] = level
    end
  end
  self.battery = tonumber(state.battery)
  if type(state.batteryLow) == "boolean" then
    self.batteryLow = state.batteryLow
  end
end

--- @param item ShellyMeasurement
--- @param status table|nil
function Sensors:_reportMeasurement(item, status)
  local kind = MEASURED[(split(item.key))]
  local value = type(status) == "table" and kind.field(status) or nil
  local failing = type(status) == "table" and type(status.errors) == "table" and next(status.errors) ~= nil
  if value ~= nil and not failing and tofinite(value) == nil then
    return
  end
  if failing or value == nil then
    -- A sensor that can't read, such as an unplugged add-on, has no reading: a bound consumer would take an old one
    -- for current. Its variables stay as they were and go only with the sensor.
    if item.value ~= nil then
      log:info("%s has no reading", item.name)
    end
    item.value = nil
    return
  end
  kind.show(item.number, status, value)
  local rounded = round(value, 1)
  if rounded == item.value then
    return
  end
  item.value = rounded
  if item.bindingId then
    tellValue(item, item.bindingId)
  end
end

--- @param item ShellySensorContact
--- @param status table|nil
function Sensors:_reportContact(item, status)
  if type(status) ~= "table" then
    return
  end
  local spec = CONTACTS[item.kind]
  local detected = spec.detected(status)
  if type(detected) == "boolean" and spec.state then
    values:update(stateVariable(item.kind, item.number), detected, "BOOL")
  end
  if type(detected) == "boolean" and detected ~= item.detected then
    local first = item.detected == nil
    item.detected = detected
    item.alarmedAt = detected and C4:GetTime() or nil
    tellContact(item, detected, first)
    if not first then
      log:info("%s: %s", item.name, detected and spec.on.says or spec.off.says)
      events:fire(Sensors.EVENTS_NAMESPACE, item.key .. ":" .. (detected and spec.on.key or spec.off.key))
    end
  end
  if item.kind == "smoke" and type(status.mute) == "boolean" then
    values:update(smokeMuted(item.number), status.mute, "BOOL")
  end
  if item.kind == "presencezone" then
    local count = tointeger(status.num_objects)
    if count then
      values:update("Zone " .. item.number .. " Objects", count, "NUMBER")
    end
  end
end

--- Show whether a flood sensor says its cable is unplugged. Its contact and Flood Detected stay as they were.
--- @param item ShellySensorContact
--- @param status table|nil
function Sensors:_reportCable(item, status)
  if item.kind ~= "flood" or type(status) ~= "table" then
    return
  end
  local errors = type(status.errors) == "table" and status.errors or nil
  if not errors and not self.synced then
    return
  end
  local unplugged = false
  for _, err in pairs(errors or {}) do
    unplugged = unplugged or err == CABLE_UNPLUGGED
  end
  if not unplugged and item.unplugged == nil then
    return
  end
  if unplugged and not item.unplugged then
    log:warn("%s: its cable is unplugged, so it can't detect water", item.name)
  elseif item.unplugged and not unplugged then
    log:info("%s: its cable is plugged in again", item.name)
  end
  item.unplugged = unplugged
  values:update(cableUnplugged(item.number), unplugged, "BOOL")
end

--- Add or rename a smoke sensor's Test event.
--- @param item ShellySensorContact
local function addTestEvent(item)
  events:getOrAddEvent(
    Sensors.EVENTS_NAMESPACE,
    item.key .. TEST_EVENT,
    item.name .. " Test",
    "When " .. item.name .. " is tested"
  )
end

--- The device says when its smoke alarm is tested, so give each smoke sensor its event before it ever is.
function Sensors:tellsTest()
  for _, item in pairs(self.contacts) do
    if item.kind == "smoke" then
      addTestEvent(item)
    end
  end
end

--- A smoke alarm was tested. Its contact and Smoke Detected stay as they were.
--- @param key string
function Sensors:tested(key)
  local item = self.contacts[key]
  if not item or item.kind ~= "smoke" then
    return
  end
  local now = os.time()
  local last = item.testedAt
  item.testedAt = now
  if last and now >= last and now - last < TEST_REPEAT_S then
    return
  end
  log:info("%s: tested", item.name)
  addTestEvent(item)
  events:fire(Sensors.EVENTS_NAMESPACE, key .. TEST_EVENT)
end

--- The device says when a flood sensor's cable is unplugged, so show that before it ever is.
function Sensors:tellsCable()
  for _, item in pairs(self.contacts) do
    if item.kind == "flood" and item.number and item.unplugged == nil then
      item.unplugged = false
      values:update(cableUnplugged(item.number), false, "BOOL")
      self:_save()
    end
  end
end

--- @param number integer
--- @param status table|nil
local function reportIlluminance(number, status)
  local lux = type(status) == "table" and tonumber(status.lux) or nil
  if lux and tofinite(lux) then
    values:update("Illuminance" .. (number == 1 and "" or (" " .. number)), round(lux, 0), "NUMBER")
  end
end

--- Show an illuminance sensor's light level; a change from the last one kept fires its event.
--- @param key string
--- @param number integer
--- @param status table|nil
--- @return boolean changed Whether its light level changed.
function Sensors:_reportIllumination(key, number, status)
  local level = type(status) == "table" and status.illumination or nil
  if not ILLUMINATION[level] then
    return false
  end
  values:update(numbered("Illumination", number, false), ILLUMINATION[level], "STRING")
  local before = self.illumination[key]
  if level == before then
    return false
  end
  self.illumination[key] = level
  if before ~= nil then
    log:info("%s: %s", numbered("Illumination", number, false), ILLUMINATION[level])
    events:fire(Sensors.EVENTS_NAMESPACE, key .. ":" .. level)
  end
  return true
end

--- @param status table|nil
function Sensors:_reportBattery(status)
  local percent = tonumber(Select(status, "battery", "percent"))
  if not percent or not tofinite(percent) then
    return
  end
  percent = round(percent, 0)
  values:update("Battery", percent, "NUMBER")
  self.battery = percent
  if self.batteryLow == nil then
    self.batteryLow = percent <= Sensors.BATTERY_LOW_PERCENT
  elseif not self.batteryLow and percent <= Sensors.BATTERY_LOW_PERCENT then
    self.batteryLow = true
    log:info("Battery low: %d%%", percent)
    events:fire(Sensors.EVENTS_NAMESPACE, BATTERY_LOW_EVENT)
  elseif self.batteryLow and percent > Sensors.BATTERY_RECOVERED_PERCENT then
    self.batteryLow = false
  end
end

--- @param wifi table|nil The wifi component's status.
local function reportSignal(wifi)
  local rssi = type(wifi) == "table" and tonumber(wifi.rssi) or nil
  if rssi and tofinite(rssi) then
    values:update("Signal", round(rssi, 0), "NUMBER")
  end
end

--- Match the sensors to the device's components, then show each one's reading. A change since the driver last heard
--- the device fires its event; the first state after the driver loads does not.
--- @param config table<string, table> Shelly.GetConfig's result.
--- @param status table<string, table> The device's status by component key.
function Sensors:sync(config, status)
  config = type(config) == "table" and config or {}
  status = type(status) == "table" and status or {}
  self.synced = true
  local byKind = {}
  local seen = {}
  for key, _ in pairs(config) do
    seen[key] = true
  end
  for key, _ in pairs(status) do
    seen[key] = true
  end
  for key, _ in pairs(seen) do
    local kind, id = split(key)
    if id and (MEASURED[kind] or CONTACTS[kind] or kind == "illuminance") then
      byKind[kind] = byKind[kind] or {}
      table.insert(byKind[kind], key)
    end
  end

  local liveVariables = {}
  local liveMeasurements, liveContacts, liveIllumination = {}, {}, {}
  local kinds = TableKeys(byKind)
  table.sort(kinds)
  for _, kind in ipairs(kinds) do
    local numbers = numberOf(byKind[kind])
    for _, key in ipairs(byKind[kind]) do
      local number = numbers[key]
      local own = ownName(config[key])
      if MEASURED[kind] then
        local item = self:_addMeasurement(key, own or numbered(MEASURED[kind].name, number, false), number)
        liveMeasurements[key] = true
        for _, variable in ipairs(MEASURED[kind].variables(number)) do
          liveVariables[variable] = true
        end
        if item then
          self:_reportMeasurement(item, status[key])
        end
      elseif CONTACTS[kind] then
        local spec = CONTACTS[kind]
        local name = own or numbered(spec.name, number, spec.numberedAlways)
        local item = self:_addContact(key, name, number)
        liveContacts[key] = true
        for _, e in ipairs({ spec.on, spec.off }) do
          events:getOrAddEvent(
            Sensors.EVENTS_NAMESPACE,
            key .. ":" .. e.key,
            name .. " " .. e.name,
            "When " .. name .. " " .. e.says
          )
        end
        if spec.state then
          liveVariables[stateVariable(kind, number)] = true
        end
        if kind == "presencezone" then
          liveVariables["Zone " .. number .. " Objects"] = true
        elseif kind == "smoke" then
          -- Kept while the sensor is, though a wake may report the alarm alone.
          liveVariables[smokeMuted(number)] = true
          if item and Select(events:getEvents(), Sensors.EVENTS_NAMESPACE, key .. TEST_EVENT) then
            addTestEvent(item)
          end
        end
        if item then
          self:_reportContact(item, status[key])
          self:_reportCable(item, status[key])
          if item.unplugged ~= nil then
            liveVariables[cableUnplugged(number)] = true
          end
        end
      elseif kind == "illuminance" then
        -- Kept while the sensor is, though a status may come without a reading.
        liveVariables["Illuminance" .. (number == 1 and "" or (" " .. number))] = true
        liveVariables[numbered("Illumination", number, false)] = true
        liveIllumination[key] = true
        self.readings[key] = number
        reportIlluminance(number, status[key])
        if ILLUMINATION[Select(status, key, "illumination")] then
          local name = own or numbered("Illumination", number, false)
          for _, level in ipairs({ "dark", "twilight", "bright" }) do
            events:getOrAddEvent(
              Sensors.EVENTS_NAMESPACE,
              key .. ":" .. level,
              name .. " " .. ILLUMINATION[level],
              "When " .. name .. " becomes " .. level
            )
          end
          self:_reportIllumination(key, number, status[key])
        end
      end
    end
  end

  if seen[BATTERY_KEY] then
    liveVariables["Battery"] = true
    if tonumber(Select(status, BATTERY_KEY, "battery", "percent")) then
      events:getOrAddEvent(Sensors.EVENTS_NAMESPACE, BATTERY_LOW_EVENT, "Battery Low", "When the battery falls to low")
      self:_reportBattery(status[BATTERY_KEY])
    end
  else
    self.battery = nil
    self.batteryLow = nil
  end
  if seen.wifi then
    liveVariables["Signal"] = true
    reportSignal(status.wifi)
  end

  for key, _ in pairs(bindings:getDynamicBindings(Sensors.MEASUREMENT_NAMESPACE)) do
    if not liveMeasurements[key] then
      log:info("%s is gone; removing its connection", key)
      bindings:retireBinding(Sensors.MEASUREMENT_NAMESPACE, key)
      self.measurements[key] = nil
    end
  end
  for key, _ in pairs(self.measurements) do
    if not liveMeasurements[key] then
      self.measurements[key] = nil
    end
  end
  for key, _ in pairs(bindings:getDynamicBindings(Sensors.CONTACT_NAMESPACE)) do
    if not liveContacts[key] then
      log:info("%s is gone; removing its connection", key)
      bindings:retireBinding(Sensors.CONTACT_NAMESPACE, key)
    end
  end
  for key, _ in pairs(self.contacts) do
    if not liveContacts[key] then
      self.contacts[key] = nil
    end
  end
  for key, _ in pairs(self.readings) do
    if not seen[key] then
      self.readings[key] = nil
    end
  end
  for key, _ in pairs(self.illumination) do
    if not seen[key] then
      self.illumination[key] = nil
    end
  end
  -- Saved events and variables outlive a restart, while this module's tables start empty, so drop any no sensor gives
  for key, _ in pairs(Select(events:getEvents(), Sensors.EVENTS_NAMESPACE) or {}) do
    local component = key:match("^(.+):[a-z]+$")
    local keep = (key == BATTERY_LOW_EVENT and liveVariables["Battery"])
      or liveContacts[component]
      or liveIllumination[component]
    if not keep then
      Programming.dropEvent(Sensors.EVENTS_NAMESPACE, key)
    end
  end
  for name, value in pairs(values:getValues()) do
    if not liveVariables[name] and not Select(value, "deleted") then
      for _, pattern in ipairs(OWNED) do
        if name:match(pattern) then
          values:delete(name)
          break
        end
      end
    end
  end
  self:_save()
end

--- A flood or smoke sensor said its alarm started. One that already shows an alarm lost the call that ended it, so tell
--- this one as new.
--- @param key string
function Sensors:alarmed(key)
  local item = self.contacts[key]
  if not item or not item.detected or (item.kind ~= "flood" and item.kind ~= "smoke") then
    return
  end
  local now, last = C4:GetTime(), item.alarmedAt
  item.alarmedAt = now
  if last and now >= last and now - last < SAME_ALARM_MS then
    return
  end
  local spec = CONTACTS[item.kind]
  log:info("%s: %s again, with no word that the last time ended", item.name, spec.on.says)
  tellContact(item, false, false)
  tellContact(item, true, false)
  events:fire(Sensors.EVENTS_NAMESPACE, item.key .. ":" .. spec.on.key)
end

--- Show a component's new status, when it is a sensor's; a change of state fires its event.
--- @param key string
--- @param status table|nil The component's whole status.
function Sensors:changed(key, status)
  if type(status) ~= "table" then
    return
  end
  local measurement = self.measurements[key]
  if measurement and measurement.number then
    local before = measurement.value
    self:_reportMeasurement(measurement, status)
    if measurement.value ~= before then
      self:_save()
    end
  end
  local contact = self.contacts[key]
  if contact and contact.number then
    local before, unplugged = contact.detected, contact.unplugged
    self:_reportContact(contact, status)
    self:_reportCable(contact, status)
    if contact.detected ~= before or contact.unplugged ~= unplugged then
      self:_save()
    end
  end
  local number = self.readings[key]
  if number then
    reportIlluminance(number, status)
    if self:_reportIllumination(key, number, status) then
      self:_save()
    end
  end
  if key == BATTERY_KEY then
    local battery, low = self.battery, self.batteryLow
    self:_reportBattery(status)
    if self.battery ~= battery or self.batteryLow ~= low then
      self:_save()
    end
  elseif key == "wifi" then
    reportSignal(status)
  end
end

return Sensors
