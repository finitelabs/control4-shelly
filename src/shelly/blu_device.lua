--- One BLU (Bluetooth) device as a Shelly BLU shows it, from what each Shelly that hosts it reports
--- (shelly.blu_protocol):
---
--- - Battery in percent and a Battery Low event; Signal, the dBm the last Shelly to hear it heard it at.
--- - A BUTTON_LINK connection for each button, with Pressed, Double Pressed, Triple Pressed, Long Pressed, Long
---   Double Pressed and Long Triple Pressed events, and Rotated Left and Rotated Right once it reports a turn.
--- - Each reading, by its BTHome object id:
---   - motion (33): a CONTACT_SENSOR connection, Opened while it sees motion, Motion Detected and Motion Cleared
---     events, and a Motion Detected variable, true while it does.
---   - window (45): a CONTACT_SENSOR connection, Opened while open, Door/Window Opened and Door/Window Closed events,
---     and a Door/Window Open variable, true while it is.
---   - temperature (2, 69): a TEMPERATURE_VALUE connection and Temperature C and Temperature F.
---   - humidity (3, 46): a HUMIDITY_VALUE connection and Humidity.
---   - illuminance (5): Illuminance in lux.
---   - rotation (63): Rotation in degrees.
---   A second reading of a kind is numbered from 2. Other readings aren't shown.
---
--- A press sends DO_PUSH then DO_CLICK on its connection, and a long press DO_PUSH then DO_RELEASE, as a keypad
--- button's tap and hold. Several Shellys can hear one press, so each press is acted on once: a report naming a packet
--- already acted on is dropped, and so is the same press from another Shelly within PRESS_WINDOW_MS when either report
--- names no packet; two that name different packets are two presses.
---
--- A Shelly's driver tells all it holds of the device each time, however long ago the Shelly heard it, so the battery
--- and each reading go by when each Shelly says it heard them, and one older than what is shown is no news. The Shellys'
--- clocks can be wrong, and the controller's too, so how far each is from the controller's is taken from the changes its
--- driver tells (_clockTime).
---
--- A device that encrypts its reports is read only by a Shelly that has its key. The key is kept here, for the one
--- device, and given to every Shelly that has the device when it is typed, and to one that says it has none: once
--- for each key, and up to KEY_RESENDS times more to one that still says so after hearing the device again. Whether
--- the key a Shelly has fits is that Shelly's driver's to say (BLU_STATE's keyCheck), since it sees each thing its
--- Shelly says in turn; a Shelly with a key that doesn't fit isn't given the key again, as it says nothing more of
--- the device until it is given another. What a Shelly that can't read the device says of its battery and readings
--- is from before, and isn't shown as new.

local log = require("lib.logging")
local persist = require("lib.persist")
local bindings = require("lib.bindings")
local events = require("lib.events")
local values = require("lib.values")
local Protocol = require("shelly.blu_protocol")

require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
require("lib.utils")

--- @class BluDeviceSensor
--- @field key string obj:idx.
--- @field kind string
--- @field suffix string Its variables' and connection's number, "" for the first of its kind.
--- @field name string Its connection's and events' name.
--- @field bindingId integer|nil
--- @field value number|nil A measurement's last reading, as sent to its connection.
--- @field detected boolean|nil A contact's state, as last shown; nil until a Shelly says.
--- @field boundAt number|nil

--- @class BluDeviceButton
--- @field idx integer
--- @field name string
--- @field bindingId integer|nil

--- @class BluPress A press or turn that was acted on.
--- @field host integer The Shelly driver that told it.
--- @field event string
--- @field idx integer The button's idx.
--- @field packet integer|nil
--- @field at number When, by C4:GetTime().

--- @class BluNewest The latest the battery or a reading was heard, by any Shelly.
--- @field at integer When, by the controller's clock.
--- @field value any
--- @field from integer The Shelly driver last taken.

--- @class BluTold
--- @field value any
--- @field at integer|nil When its Shelly heard it, as that Shelly counts time.

--- @class BluHost
--- @field name string
--- @field since number When its driver began to tell of the device, by C4:GetTime().
--- @field rssi number|nil
--- @field keyed boolean|nil Whether its Shelly has a key for the device; nil when it doesn't say.
--- @field unreadable boolean|nil Whether its Shelly can't read the device's reports.
--- @field misfit boolean|nil Whether that is for a key that didn't fit, the one held now or the one before it.
--- @field heard integer|nil When its Shelly last heard the device, as that Shelly counts time.
--- @field check string|nil Whether the key its Shelly has fits, as its driver judges: "waiting", "fits" or "wrong".
--- @field sent boolean|nil Whether it was given the key held now and hasn't said it has a key since.
--- @field givenHeard integer|nil What `heard` was when it was last given the key.
--- @field resends integer|nil How often it was given the key again after saying it had none.
--- @field replaced boolean|nil Whether it was given the key held now in place of another that didn't fit.
--- @field told table<string, BluTold>|nil What it last said of each reading, by obj:idx, and of the battery, by BATTERY.
--- @field readAt integer|nil What `heard` was when its driver was last asked to read it again.

--- @class ShellyBluDevice
--- @field addr string|nil Its Bluetooth address, lowercase.
--- @field hosts table<integer, BluHost> The Shellys that have the device, by driver id.
--- @field lastHost integer|nil The Shelly driver that last heard it.
--- @field buttons table<integer, BluDeviceButton> By idx.
--- @field sensors table<string, BluDeviceSensor> By obj:idx.
--- @field battery number|nil
--- @field batteryLow boolean|nil
--- @field newest table<string, BluNewest> By a reading's obj:idx, and BATTERY; kept.
--- @field ahead table<string, integer> How many seconds each Shelly's clock is ahead of the controller's, where they
--- aren't close, by driver id as a string, since a table with a few large integer keys isn't kept; kept.
--- @field recent BluPress[] The presses acted on lately, newest last.
--- @field key string|nil The device's key, as 32 hex digits, for one that encrypts its reports.
--- @field keyCount integer How many keys have been typed, so each has an id of its own (keyId); kept.
--- @field keyFits boolean|nil Whether a Shelly has read the device with the key held now.
--- @field onStatus (fun(online: boolean))|nil Told when the first Shelly has the device, and when the last lets it go.
--- @field onHost (fun(name: string|nil, rssi: number|nil))|nil Told the Shelly that last heard it, and when a Shelly lets
--- it go; both may be nil.
--- @field onKey fun(host: integer, key: string)|nil Gives one Shelly driver the key.
--- @field onStale fun(host: integer)|nil Has one Shelly driver read its Shelly again.
local BluDevice = {}
BluDevice.__index = BluDevice

BluDevice.BUTTON_NAMESPACE = "button"
BluDevice.CONTACT_NAMESPACE = "contact"
BluDevice.MEASUREMENT_NAMESPACE = "measurement"
BluDevice.EVENTS_NAMESPACE = "blu"

BluDevice.BATTERY_LOW_PERCENT = 20
BluDevice.BATTERY_RECOVERED_PERCENT = 25

--- How long after a press the same press from another Shelly counts as the same one, and how long a packet id is
--- remembered.
BluDevice.PRESS_WINDOW_MS = 1500

--- How often a Shelly that still says it has no key is given the one held again.
BluDevice.KEY_RESENDS = 3
local PACKET_MEMORY_MS = 30 * ONE_SECOND

--- How far apart the clocks of two Shellys may be, in seconds, and both count as right.
local CLOCKS_APART_S = 3
--- How late a change a Shelly hears is told at most, in seconds. A clock that seems less wrong than that may be right.
local CHANGE_TOLD_S = 10
--- How late one can come while the connection to its Shelly holds, in seconds: a ping finds a broken one within 40.
local CHANGE_LATE_S = 60
--- How long after a Shelly's driver begins to tell of the device a change may be one it read, heard at any time before.
local READ_MS = 10 * ONE_SECOND

--- The battery's key among the readings'.
local BATTERY = "battery"

local STATE_PERSIST_KEY = "ShellyBluDevice"

-- Within a second of a bind, a consumer's ask is answered by the bind's own tell.
local ASKED_WITH_BIND_MS = ONE_SECOND

local PRESSES = {
  single_push = { key = "pressed", name = "Pressed", says = "is pressed", link = "DO_CLICK" },
  double_push = { key = "double", name = "Double Pressed", says = "is pressed twice" },
  triple_push = { key = "triple", name = "Triple Pressed", says = "is pressed three times" },
  long_push = { key = "long", name = "Long Pressed", says = "is held", link = "DO_RELEASE" },
  long_double_push = { key = "longdouble", name = "Long Double Pressed", says = "is pressed, then held" },
  long_triple_push = { key = "longtriple", name = "Long Triple Pressed", says = "is pressed twice, then held" },
}
local PRESS_ORDER = { "single_push", "double_push", "triple_push", "long_push", "long_double_push", "long_triple_push" }
local TURNS = {
  rotate_left = { key = "left", name = "Rotated Left", says = "is turned left" },
  rotate_right = { key = "right", name = "Rotated Right", says = "is turned right" },
}

local OBJECTS = Protocol.READINGS

local KINDS = {
  motion = {
    label = "Motion",
    contact = true,
    state = "Detected",
    on = { key = "detected", name = "Detected", says = "sees motion" },
    off = { key = "cleared", name = "Cleared", says = "sees no more motion" },
  },
  window = {
    label = "Door/Window",
    contact = true,
    state = "Open",
    on = { key = "opened", name = "Opened", says = "is opened" },
    off = { key = "closed", name = "Closed", says = "is closed" },
  },
  temperature = {
    label = "Temperature",
    class = "TEMPERATURE_VALUE",
    scale = "CELSIUS",
    variables = function(prefix)
      return { prefix .. " C", prefix .. " F" }
    end,
    show = function(prefix, celsius)
      values:update(prefix .. " C", round(celsius, 1), "NUMBER")
      values:update(prefix .. " F", round(c2f(celsius), 1), "NUMBER")
    end,
  },
  humidity = {
    label = "Humidity",
    class = "HUMIDITY_VALUE",
    scale = "PERCENT",
    variables = function(prefix)
      return { prefix }
    end,
    show = function(prefix, percent)
      values:update(prefix, round(percent, 1), "NUMBER")
    end,
  },
  illuminance = {
    label = "Illuminance",
    variables = function(prefix)
      return { prefix }
    end,
    show = function(prefix, lux)
      values:update(prefix, round(lux, 0), "NUMBER")
    end,
  },
  rotation = {
    label = "Rotation",
    variables = function(prefix)
      return { prefix }
    end,
    show = function(prefix, degrees)
      values:update(prefix, round(degrees, 1), "NUMBER")
    end,
  },
}

--- Create a device with no address yet: restore() brings back the one it had, and assign() gives it its first.
--- @param onStatus? fun(online: boolean) Told when the first Shelly has the device, and when the last lets it go.
--- @param onHost? fun(name: string|nil, rssi: number|nil) Told the Shelly that last heard it, and when a Shelly lets
--- it go; both may be nil.
--- @return ShellyBluDevice device
function BluDevice:new(onStatus, onHost)
  local instance = setmetatable({}, self)
  instance.onStatus = onStatus
  instance.onHost = onHost
  instance.hosts = {}
  instance.buttons = {}
  instance.sensors = {}
  instance.newest = {}
  instance.ahead = {}
  instance.recent = {}
  instance.keyCount = 0
  return instance
end

--- Whether any Shelly has the device now and can be reached.
--- @return boolean online
function BluDevice:online()
  return next(self.hosts) ~= nil
end

--- The Shellys that have the device, strongest signal first, each with the signal it last heard it at.
--- @return string text
function BluDevice:heardBy()
  local list = {}
  for _, host in pairs(self.hosts) do
    list[#list + 1] = host
  end
  table.sort(list, function(a, b)
    if (a.rssi ~= nil) ~= (b.rssi ~= nil) then
      return a.rssi ~= nil
    end
    if a.rssi and a.rssi ~= b.rssi then
      return a.rssi > b.rssi
    end
    return a.name < b.name
  end)
  local shown = {}
  for _, host in ipairs(list) do
    shown[#shown + 1] = host.rssi and string.format("%s (%d dBm)", host.name, round(host.rssi, 0)) or host.name
  end
  return table.concat(shown, ", ")
end

-- Buttons ------------------------------------------------------------------------------------------------------------

--- @param button BluDeviceButton
local function addButtonLink(button)
  local binding = bindings:getOrAddDynamicBinding(
    BluDevice.BUTTON_NAMESPACE,
    tostring(button.idx),
    "CONTROL",
    false,
    button.name,
    "BUTTON_LINK"
  )
  if not binding then
    log:warn("%s: could not add its button link", button.name)
    return
  end
  button.bindingId = binding.bindingId
  for _, what in ipairs(PRESS_ORDER) do
    local e = PRESSES[what]
    events:getOrAddEvent(
      BluDevice.EVENTS_NAMESPACE,
      "button:" .. button.idx .. ":" .. e.key,
      button.name .. " " .. e.name,
      "When " .. button.name .. " " .. e.says
    )
  end
  for _, e in pairs(TURNS) do
    local key = "button:" .. button.idx .. ":" .. e.key
    if Select(events:getEvents(), BluDevice.EVENTS_NAMESPACE, key) then
      events:getOrAddEvent(
        BluDevice.EVENTS_NAMESPACE,
        key,
        button.name .. " " .. e.name,
        "When " .. button.name .. " " .. e.says
      )
    end
  end
end

--- Name the buttons: one alone is Button, more are numbered by idx.
function BluDevice:_nameButtons()
  local all = {}
  for _, button in pairs(self.buttons) do
    all[#all + 1] = button
  end
  table.sort(all, function(a, b)
    return a.idx < b.idx
  end)
  for n, button in ipairs(all) do
    local name = "Button" .. (#all > 1 and (" " .. n) or "")
    if name ~= button.name or not button.bindingId then
      button.name = name
      addButtonLink(button)
    end
  end
end

--- @param idx integer
--- @return BluDeviceButton
function BluDevice:_button(idx)
  local button = self.buttons[idx]
  if not button then
    button = { idx = idx, name = "" }
    self.buttons[idx] = button
    log:info("The device has a button (%d); adding its button link", idx)
    self:_nameButtons()
  end
  return button
end

-- Readings ------------------------------------------------------------------------------------------------------------

--- When a Shelly heard something, by the controller's clock.
--- @param host integer
--- @param at any When, as the Shelly gave it.
--- @param justNow boolean|nil Whether it heard it just now, which shows how far its clock is from the controller's.
--- @return integer|nil at nil when its clock isn't set, or is ahead and not yet known by how much.
function BluDevice:_clockTime(host, at, justNow)
  at = tointeger(at)
  if not at or at < Protocol.CLOCK_SET_S then
    return nil
  end
  local id = tostring(host)
  if justNow then
    local ahead = at - os.time()
    if ahead > CHANGE_TOLD_S or ahead < -CHANGE_LATE_S then
      self.ahead[id] = ahead
    elseif ahead >= -CHANGE_TOLD_S then
      self.ahead[id] = nil
    end
  end
  at = at - (self.ahead[id] or 0)
  return at <= os.time() + CHANGE_TOLD_S and at or nil
end

--- Whether what a Shelly says of the battery or a reading is to be shown: it is the Shelly that said what is shown; or
--- it heard it later than that; or it tells a change as it comes, heard at most CLOCKS_APART_S earlier, as its clock may
--- be behind. Of one whose clock says nothing, only a change is: what it heard again, or held from before it was last
--- reached, can be older than what another said.
--- @param host integer
--- @param key string
--- @param value any
--- @param at any When the Shelly heard it.
--- @return boolean
function BluDevice:_isNews(host, key, value, at)
  if value == nil then
    return false
  end
  local entry, newest = self.hosts[host], self.newest[key]
  entry.told = entry.told or {}
  local was = entry.told[key]
  entry.told[key] = { value = value, at = at }
  if was and was.value == value and was.at == at then
    -- Told again with other news.
    return false
  end
  local changed = was ~= nil and was.value ~= value
  local settled = C4:GetTime() - entry.since >= READ_MS
  local justNow = changed and settled
  -- With no time, the same value told before with one is heard since the Shelly restarted, and a first one told once its
  -- driver has read the Shelly is heard now.
  local heardSince = (tointeger(at) or 0) < Protocol.CLOCK_SET_S and (was ~= nil or settled)
  -- A Shelly tells the battery with the rest of the device's status, up to a minute after it heard it.
  at = self:_clockTime(host, at, justNow and key ~= BATTERY)
  -- Nothing was heard later than now: the controller's own clock was ahead when that was kept.
  local last = newest and math.min(newest.at, os.time())
  if newest and host ~= newest.from then
    if not at then
      if not changed and not heardSince then
        return false
      end
    elseif at <= last and not (justNow and os.time() - at <= CHANGE_TOLD_S and last - at <= CLOCKS_APART_S) then
      return false
    end
  end
  -- Never set back: what another Shelly said before this, by a clock ahead of this one's, stays old.
  self.newest[key] = { at = math.max(at or os.time(), last or 0), value = value, from = host }
  return true
end

--- @param item BluDeviceSensor
--- @param idBinding integer
local function tellValue(item, idBinding)
  if item.value ~= nil then
    SendToProxy(idBinding, "VALUE_CHANGED", SensorValueParams(item.value, KINDS[item.kind].scale), "NOTIFY")
  end
end

--- @param item BluDeviceSensor
--- @param state boolean
--- @param first boolean
local function tellContact(item, state, first)
  if item.bindingId then
    SendToProxy(item.bindingId, (first and "STATE_" or "") .. (state and "OPENED" or "CLOSED"), {}, "NOTIFY")
  end
end

--- @param item BluDeviceSensor
local function connect(item)
  local spec = KINDS[item.kind]
  if spec.contact then
    local binding =
      bindings:getOrAddDynamicBinding(BluDevice.CONTACT_NAMESPACE, item.key, "PROXY", true, item.name, "CONTACT_SENSOR")
    if not binding then
      log:warn("%s: could not add its contact connection", item.name)
      return
    end
    item.bindingId = binding.bindingId
    OBC[binding.bindingId] = function(_, _, bound)
      if toboolean(bound) and item.detected ~= nil then
        tellContact(item, item.detected, true)
      end
    end
  elseif spec.class then
    local binding =
      bindings:getOrAddDynamicBinding(BluDevice.MEASUREMENT_NAMESPACE, item.key, "CONTROL", true, item.name, spec.class)
    if not binding then
      log:warn("%s: could not add its %s connection", item.name, spec.class)
      return
    end
    item.bindingId = binding.bindingId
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
  end
end

--- A contact's events, named as the Shelly names a sensor's: Motion Detected, Door/Window 2 Opened. Not from restore():
--- C4:AddEvent, which a changed name needs, is unavailable before OnDriverLateInit.
--- @param item BluDeviceSensor
local function declareEvents(item)
  local spec = KINDS[item.kind]
  if not spec.contact then
    return
  end
  for _, e in ipairs({ spec.on, spec.off }) do
    events:getOrAddEvent(
      BluDevice.EVENTS_NAMESPACE,
      "sensor:" .. item.key .. ":" .. e.key,
      item.name .. " " .. e.name,
      "When the device " .. (item.suffix == "" and "" or ("(" .. item.name .. ") ")) .. e.says
    )
  end
end

--- What a kind was named before the first release, where it was another name.
local FORMER_LABELS = { window = "Window" }

--- A contact's state variable under its name from before the first release goes, and the one under its name now takes
--- its state. Its connection is renamed as it is added (lib.bindings), which keeps its id and what is bound to it.
--- @param item BluDeviceSensor
local function renameState(item)
  local spec, former = KINDS[item.kind], FORMER_LABELS[item.kind]
  if not former then
    return
  end
  local old = former .. (item.suffix == "" and "" or (" " .. item.suffix)) .. " " .. spec.state
  local record = values:getValue(old)
  if record == nil or record.deleted then
    return
  end
  if record.value ~= nil then
    values:update(item.name .. " " .. spec.state, record.value, "BOOL")
  end
  values:delete(old)
end

--- @param item BluDeviceSensor
--- @return string prefix
local function prefixOf(item)
  return KINDS[item.kind].label .. (item.suffix == "" and "" or (" " .. item.suffix))
end

--- @param item BluDeviceSensor
--- @param value any
function BluDevice:_reading(item, value)
  local spec = KINDS[item.kind]
  if spec.contact then
    if type(value) == "number" then
      value = value ~= 0
    end
    if type(value) ~= "boolean" then
      return
    end
    values:update(item.name .. " " .. spec.state, value, "BOOL")
    if value == item.detected then
      return
    end
    local first = item.detected == nil
    item.detected = value
    tellContact(item, value, first)
    if not first then
      log:info("%s: %s", item.name, value and spec.on.says or spec.off.says)
      events:fire(BluDevice.EVENTS_NAMESPACE, "sensor:" .. item.key .. ":" .. (value and spec.on.key or spec.off.key))
    end
    return
  end
  value = tofinite(tonumber(value))
  if value == nil then
    return
  end
  spec.show(prefixOf(item), value)
  if spec.class then
    local rounded = round(value, 1)
    if rounded ~= item.value then
      item.value = rounded
      if item.bindingId then
        tellValue(item, item.bindingId)
      end
    end
  end
end

--- Match the readings a Shelly reports to this device's, adding a connection for each new one. Ordered by object id
--- then idx, so a second of a kind is always the same one. A Shelly that says otherwise than what is shown, and heard
--- the device after that, may have heard the reading again too, which it doesn't tell: it is read again, once for each
--- time it heard the device.
--- @param host integer
--- @param body BluState
function BluDevice:_readings(host, body)
  local list = {}
  for _, reading in ipairs(type(body.readings) == "table" and body.readings or {}) do
    local obj, idx = tointeger(Select(reading, "obj")), tointeger(Select(reading, "idx"))
    if obj and idx and OBJECTS[obj] then
      list[#list + 1] =
        { key = obj .. ":" .. idx, obj = obj, idx = idx, kind = OBJECTS[obj], value = reading.value, at = reading.at }
    end
  end
  table.sort(list, function(a, b)
    return a.obj < b.obj or (a.obj == b.obj and a.idx < b.idx)
  end)
  local counts = {}
  local heard, stale = self:_clockTime(host, body.heard), false
  for _, reading in ipairs(list) do
    counts[reading.kind] = (counts[reading.kind] or 0) + 1
    local item = self.sensors[reading.key]
    if not item then
      local n = counts[reading.kind]
      local label = KINDS[reading.kind].label
      item = {
        key = reading.key,
        kind = reading.kind,
        suffix = n > 1 and tostring(n) or "",
        name = label .. (n > 1 and (" " .. n) or ""),
      }
      self.sensors[reading.key] = item
      log:info("The device reports %s; adding it", item.name)
      connect(item)
      declareEvents(item)
    end
    local newest = self.newest[item.key]
    if self:_isNews(host, item.key, reading.value, reading.at) then
      self:_reading(item, reading.value)
    elseif heard and newest and reading.value ~= nil and reading.value ~= newest.value and heard > newest.at then
      stale = true
    end
  end
  local entry = self.hosts[host]
  if stale and entry.readAt ~= body.heard then
    entry.readAt = body.heard
    if self.onStale then
      self.onStale(host)
    end
  end
end

--- @param percent any
function BluDevice:_battery(percent)
  percent = tofinite(tonumber(percent))
  if not percent then
    return
  end
  percent = round(percent, 0)
  values:update("Battery", percent, "NUMBER")
  events:getOrAddEvent(
    BluDevice.EVENTS_NAMESPACE,
    "batterylow",
    "Battery Low",
    "When the device's battery falls to low"
  )
  self.battery = percent
  if self.batteryLow == nil then
    self.batteryLow = percent <= BluDevice.BATTERY_LOW_PERCENT
  elseif not self.batteryLow and percent <= BluDevice.BATTERY_LOW_PERCENT then
    self.batteryLow = true
    log:info("Battery low (%d%%)", percent)
    events:fire(BluDevice.EVENTS_NAMESPACE, "batterylow")
  elseif self.batteryLow and percent > BluDevice.BATTERY_RECOVERED_PERCENT then
    self.batteryLow = false
  end
end

-- Hosts ---------------------------------------------------------------------------------------------------------------

--- Note that a Shelly has the device and heard it, and show it as the last to hear it.
--- @param body table
--- @return integer|nil host
function BluDevice:_heard(body)
  local host = tointeger(body.host)
  if not host then
    return nil
  end
  local was = self:online()
  local rssi = tofinite(tonumber(body.rssi))
  local entry = self.hosts[host] or { since = C4:GetTime() }
  entry.name = type(body.hostName) == "string" and body.hostName or entry.name or tostring(host)
  entry.rssi = rssi or entry.rssi
  self.hosts[host] = entry
  if not was then
    self.onStatus(true)
  end
  if rssi then
    values:update("Signal", round(rssi, 0), "NUMBER", nil, nil, { property = false })
  end
  self.lastHost = host
  self.onHost(entry.name, entry.rssi)
  return host
end

--- What a Shelly's driver may say of whether its key fits.
local KEY_CHECKS = { waiting = true, fits = true, wrong = true }

--- Mark a Shelly as given the key held now, or as given none.
--- @param entry BluHost
--- @param given boolean
local function markGiven(entry, given)
  entry.sent = given or nil
  entry.givenHeard = given and entry.heard or nil
end

--- Hold the device's key, or none. Every Shelly that has the device is taken as given it, and as waited on for
--- whether it fits until its driver says: the driver sends it to them all.
--- @param key string|nil 32 hex digits.
--- @param typed boolean|nil Whether it was typed now, not taken up at a start.
function BluDevice:setKey(key, typed)
  self.key = key
  self.keyFits = nil
  if typed then
    self.keyCount = self.keyCount + 1
    self:_save()
  end
  for _, entry in pairs(self.hosts) do
    markGiven(entry, key ~= nil)
    entry.resends, entry.replaced = nil, nil
    entry.check = key and "waiting" or nil
  end
end

--- Which typed key is held, for a Shelly driver to say which its Shelly took. It says nothing of the key.
--- @return string keyId
function BluDevice:keyId()
  return string.format("%d:%d", tointeger(C4:GetDeviceID()) or 0, self.keyCount)
end

--- What the device's key still wants.
--- @return string|nil need "needed" when a Shelly can't read the device and no key is held. With one held: "bad" when
--- a Shelly's key doesn't fit; "unsure" while no Shelly has read the device with it and one was given it in a wrong
--- one's place, as that Shelly says nothing more if this one is wrong too; "waiting" while a Shelly is yet to say
--- whether its key fits, or can't read the device with none. nil otherwise.
function BluDevice:keyNeed()
  local unreadable, wrong, waiting, unsure = false, false, false, false
  for _, entry in pairs(self.hosts) do
    unreadable = unreadable or entry.unreadable == true
    wrong = wrong or entry.check == "wrong"
    waiting = waiting or entry.check == "waiting" or (entry.unreadable == true and entry.check == nil)
    unsure = unsure or (entry.check == "waiting" and entry.misfit == true)
  end
  if not self.key then
    return unreadable and "needed" or nil
  end
  return wrong and "bad" or unsure and not self.keyFits and "unsure" or waiting and "waiting" or nil
end

--- Take what a Shelly says of the device's key, and give that Shelly the key when it has none and needs one: it
--- can't read the device, or hasn't heard it yet. A Shelly paired with the device reads it and says it has no key. One
--- whose key doesn't fit, or is still waited on, is given the one held once, when that isn't the one it took: it
--- couldn't be reached when the key was typed, say.
--- @param host integer
--- @param body BluState
function BluDevice:_keyed(host, body)
  local entry = self.hosts[host]
  entry.keyed = nil
  if type(body.keyed) == "boolean" then
    entry.keyed = body.keyed
  end
  entry.unreadable = body.unreadable == true
  entry.misfit = body.misfit == true
  entry.heard = tointeger(body.heard)
  entry.check = KEY_CHECKS[body.keyCheck] and body.keyCheck or nil
  local reads = not entry.unreadable and (entry.keyed == nil or entry.heard ~= nil)
  local ours = body.keyId == self:keyId()
  -- A key held since before keys had ids counts as the one a Shelly took when it fits. When it doesn't, the Shelly is
  -- given the one held once, as it may have missed it.
  local unnamed = body.keyId == nil or (body.keyId == "" and self.keyCount == 0)
  -- A Shelly says nothing of a second wrong key, so a wait on one never ends. One just given the key is left: its
  -- driver waits before it says the Shelly took it.
  local missed = entry.check == "wrong" or (entry.check == "waiting" and not entry.sent)
  if entry.check == "fits" and (ours or unnamed) or entry.check == nil and ours and entry.heard and reads then
    self.keyFits = true
  elseif missed and self.key and not ours and body.keyId ~= nil then
    if not entry.replaced then
      entry.replaced = true
      markGiven(entry, true)
      if self.onKey then
        self.onKey(host, self.key)
      end
    end
    return
  end
  if entry.keyed == true or reads or entry.check == "wrong" then
    -- It has a key, right or wrong, or reads the device without one: there is none to give it. A Shelly paired with
    -- the device says it has none even when it has a wrong one, which its driver tells.
    markGiven(entry, false)
    entry.resends = nil
    return
  end
  if not self.key then
    return
  end
  local give = not entry.sent
  if entry.sent then
    -- It was given the key and still has none: its Shelly didn't take it, or has the device anew.
    local heardSince = entry.heard ~= nil and (entry.givenHeard == nil or entry.heard > entry.givenHeard)
    give = heardSince and (entry.resends or 0) < BluDevice.KEY_RESENDS
    if give then
      entry.resends = (entry.resends or 0) + 1
    end
  end
  if give then
    markGiven(entry, true)
    if self.onKey then
      self.onKey(host, self.key)
    end
  end
end

--- What a Shelly last heard of the device.
--- @param body BluState
function BluDevice:state(body)
  local host = self:_heard(body)
  if not host then
    return
  end
  self:_keyed(host, body)
  for _, idx in ipairs(type(body.buttons) == "table" and body.buttons or {}) do
    if tointeger(idx) then
      self:_button(tointeger(idx))
    end
  end
  if body.unreadable ~= true then
    if self:_isNews(host, BATTERY, body.battery, body.heard) then
      self:_battery(body.battery)
    end
    self:_readings(host, body)
  end
  self:_save()
end

--- Whether a press or turn was acted on already, as another Shelly reported it.
--- @param host integer
--- @param event string
--- @param idx integer
--- @param packet integer|nil
--- @return boolean
function BluDevice:_seen(host, event, idx, packet)
  local now = C4:GetTime()
  local keep = {}
  local seen = false
  for _, press in ipairs(self.recent) do
    local age = now - press.at
    if age < PACKET_MEMORY_MS then
      keep[#keep + 1] = press
      if press.event == event and press.idx == idx then
        if packet ~= nil and press.packet == packet then
          seen = true
        elseif press.host ~= host and age < BluDevice.PRESS_WINDOW_MS and (packet == nil or press.packet == nil) then
          seen = true
        end
      end
    end
  end
  self.recent = keep
  if not seen then
    keep[#keep + 1] = { host = host, event = event, idx = idx, packet = packet, at = now }
  end
  return seen
end

--- @param button BluDeviceButton
--- @param command string
local function send(button, command)
  if button.bindingId then
    -- As COMMAND: Advanced Lighting scenes and the blind proxy drop one sent as NOTIFY.
    SendToProxy(button.bindingId, command, {}, "COMMAND")
  end
end

--- A press or turn a Shelly reported: acted on once, however many Shellys heard it.
--- @param body BluEvent
function BluDevice:event(body)
  local press, turn = PRESSES[body.event], TURNS[body.event]
  local host = self:_heard(body)
  if not host or (not press and not turn) then
    return
  end
  local idx = tointeger(body.idx) or 0
  if self:_seen(host, body.event, idx, tointeger(body.packet)) then
    log:debug("%s on button %d, heard by another Shelly too; already acted on", body.event, idx)
    return
  end
  local new = self.buttons[idx] == nil
  local button = self:_button(idx)
  if press then
    if press.link then
      send(button, "DO_PUSH")
      send(button, press.link)
    end
    events:fire(BluDevice.EVENTS_NAMESPACE, "button:" .. idx .. ":" .. press.key)
  else
    local key = "button:" .. idx .. ":" .. turn.key
    events:getOrAddEvent(
      BluDevice.EVENTS_NAMESPACE,
      key,
      button.name .. " " .. turn.name,
      "When " .. button.name .. " " .. turn.says
    )
    events:fire(BluDevice.EVENTS_NAMESPACE, key)
  end
  if new then
    self:_save()
  end
end

--- A Shelly no longer has the device, or can't be reached. With none left, the device shows offline.
--- @param body table
function BluDevice:gone(body)
  local host = tointeger(body.host)
  if not host or not self.hosts[host] then
    return
  end
  self.hosts[host] = nil
  if self.lastHost == host then
    -- The strongest of the rest stands in until one reports again.
    self.lastHost = nil
    for id, entry in pairs(self.hosts) do
      local best = self.lastHost and self.hosts[self.lastHost]
      if best == nil or (entry.rssi or -math.huge) > (best.rssi or -math.huge) then
        self.lastHost = id
      end
    end
  end
  local last = self.lastHost and self.hosts[self.lastHost]
  if last and last.rssi then
    values:update("Signal", round(last.rssi, 0), "NUMBER", nil, nil, { property = false })
  end
  self.onHost(last and last.name, last and last.rssi)
  if not self:online() then
    log:info("No Shelly has the device now")
    self.onStatus(false)
  end
end

-- State ---------------------------------------------------------------------------------------------------------------

--- Keep the device's address, buttons, readings and battery, so a restart picks them up.
function BluDevice:_save()
  local state = { addr = self.addr, buttons = {}, sensors = {}, battery = self.battery, low = self.batteryLow }
  state.keyCount, state.newest, state.ahead = self.keyCount, self.newest, self.ahead
  for idx in pairs(self.buttons) do
    state.buttons[#state.buttons + 1] = idx
  end
  table.sort(state.buttons)
  for key, item in pairs(self.sensors) do
    state.sensors[key] = { kind = item.kind, suffix = item.suffix, value = item.value, detected = item.detected }
  end
  persist:set(STATE_PERSIST_KEY, state)
end

--- Take the address this device is, from the Shelly driver bound to it. One that is already another device keeps it,
--- with its connections and programming: a Shelly driver can reuse a connection another BLU device had.
--- @param addr string
--- @return boolean changed
--- @return boolean refused Whether this is another device already.
function BluDevice:assign(addr)
  addr = type(addr) == "string" and addr ~= "" and addr:lower() or nil
  if not addr or addr == self.addr then
    return false, false
  end
  if self.addr then
    return false, true
  end
  self.addr = addr
  self:_save()
  return true, false
end

--- Bring back the address, connections and states from before a restart.
function BluDevice:restore()
  local state = persist:get(STATE_PERSIST_KEY, {})
  state = type(state) == "table" and state or {}
  self.addr = type(state.addr) == "string" and state.addr or nil
  self.keyCount = tointeger(state.keyCount) or 0
  self.newest = type(state.newest) == "table" and state.newest or {}
  self.ahead = type(state.ahead) == "table" and state.ahead or {}
  self.battery = tonumber(state.battery)
  if type(state.low) == "boolean" then
    self.batteryLow = state.low
  end
  for _, idx in ipairs(type(state.buttons) == "table" and state.buttons or {}) do
    idx = tointeger(idx)
    local binding = idx and bindings:getDynamicBinding(BluDevice.BUTTON_NAMESPACE, tostring(idx))
    if binding then
      self.buttons[idx] = { idx = idx, name = binding.displayName, bindingId = binding.bindingId }
    end
  end
  for key, entry in pairs(type(state.sensors) == "table" and state.sensors or {}) do
    if type(entry) == "table" and KINDS[entry.kind] then
      local item = {
        key = key,
        kind = entry.kind,
        suffix = tostring(entry.suffix or ""),
        value = tonumber(entry.value),
      }
      item.name = KINDS[entry.kind].label .. (item.suffix == "" and "" or (" " .. item.suffix))
      if type(entry.detected) == "boolean" then
        item.detected = entry.detected
      end
      self.sensors[key] = item
      connect(item)
      renameState(item)
    end
  end
end

--- Name each reading's events as this version does. Call it from OnDriverLateInit, after events:restoreEvents().
function BluDevice:declareEvents()
  for _, item in pairs(self.sensors) do
    declareEvents(item)
  end
end

return BluDevice
