--- The Shelly's inputs (input:0 is Input 1), each by the type the device gives it:
---
--- - switch: a CONTACT_SENSOR connection, Closed while the input is on.
--- - button: a BUTTON_LINK connection that taps and holds as a keypad button does (DO_PUSH then DO_CLICK, or
---   DO_RELEASE after a long press), plus Pressed, Released, Double Pressed, Triple Pressed and Long Pressed events,
---   and Short Then Long Pressed and Long Then Short Pressed on a button the device tells those of.
--- - count: a Counter N variable with the device's total count and Counter N Frequency with its pulse rate in Hz, plus
---   Counter N Value with the device's own scaling of the total where one is set on it, and a Count Changed event
---   when the total rises (a reset fires nothing).
--- - analog: an Input N Percent variable with the device's reading in percent, plus Input N Value with the device's
---   own scaling of it where one is set on it, and a Changed event.
---
--- A scaled value stays while its scaling is set on the device, and goes once it is cleared.
---
--- A count or analog input's event fires when the device reports a new total or reading, which it does once the change
--- passes the report threshold set on it. The first reading after the driver loads is no change, so it fires nothing.
---
--- Connections and events are keyed by component, so they stay put when the device's name for an input changes. An
--- input whose type changes loses the old type's connection and gets the new one's.

local log = require("lib.logging")
local bindings = require("lib.bindings")
local events = require("lib.events")
local Programming = require("shelly.programming")
local Scaling = require("shelly.scaling")
local values = require("lib.values")

require("drivers-common-public.global.lib")
require("lib.utils")

--- @class ShellyContact
--- @field key string Its component key, input:N.
--- @field name string Its name: the device's, or Input N+1.
--- @field bindingId integer|nil Its CONTACT_SENSOR connection.
--- @field state boolean|nil Whether the input is on, as last shown; nil until the device says.

--- @class ShellyButton
--- @field key string Its component key, input:N.
--- @field name string Its events' name: the device's, or Input N+1.
--- @field bindingId integer|nil Its BUTTON_LINK connection.
--- @field down boolean Whether a press began that has not ended.
--- @field held boolean Whether the press under way became a long press.
--- @field downAt number|nil When the press under way began, in milliseconds.
--- @field lateLong boolean Whether the last press was released as a hold before the device's long_push came.

--- @class ShellyReading
--- @field key string Its component key, input:N.
--- @field type string count or analog.
--- @field number integer Its number, from 1.
--- @field name string Its event's name: the device's, or Input N+1.
--- @field variable string Its variable: Counter N for a count input, Input N Percent for an analog one.
--- @field field fun(status: table): number|nil Its value in the component's status.
--- @field value number|nil Its last value shown; nil until the device says.
--- @field scaled table<string, boolean> Which of its scalings, by config setting, are set on the device.

--- @class ShellyInputs
--- @field contacts table<string, ShellyContact> The switch inputs, by component key.
--- @field buttons table<string, ShellyButton> The button inputs, by component key.
--- @field readings table<string, ShellyReading> The count and analog inputs, by component key.
local Inputs = {}
Inputs.__index = Inputs

Inputs.CONTACT_NAMESPACE = "contact"
Inputs.BUTTON_NAMESPACE = "button"
Inputs.EVENTS_NAMESPACE = "button"

--- A press held at least this long is a hold, should the device's long_push come after its btn_up.
Inputs.LONG_PRESS_MS = 1000

--- Each button event: its key suffix, name suffix and what its description says.
local BUTTON_EVENTS = {
  { key = "pressed", name = "Pressed", says = "is pressed" },
  { key = "released", name = "Released", says = "is released" },
  { key = "double", name = "Double Pressed", says = "is pressed twice" },
  { key = "triple", name = "Triple Pressed", says = "is pressed three times" },
  { key = "long", name = "Long Pressed", says = "is held" },
}

--- The events of a button that also tells a short press then a long one, and a long then a short.
local COMBO_EVENTS = {
  { key = "short_long", name = "Short Then Long Pressed", says = "is pressed, then held" },
  { key = "long_short", name = "Long Then Short Pressed", says = "is held, then pressed" },
}

--- @param key string
--- @return integer|nil id
local function idOf(key)
  return tointeger(type(key) == "string" and key:match("^input:(%d+)$"))
end

--- Create it with no inputs: restore() brings back the saved ones, and a sync matches them to the device's.
--- @return ShellyInputs inputs
function Inputs:new()
  local instance = setmetatable({}, self)
  instance.contacts = {}
  instance.buttons = {}
  instance.readings = {}
  return instance
end

--- Show a switch input's state. The first since the driver loaded is no change, so it goes as STATE_*.
--- @param item ShellyContact
--- @param on any
function Inputs:_reportContact(item, on)
  if type(on) ~= "boolean" or on == item.state then
    return
  end
  local first = item.state == nil
  item.state = on
  if item.bindingId then
    SendToProxy(item.bindingId, (first and "STATE_" or "") .. (on and "CLOSED" or "OPENED"), {}, "NOTIFY")
  end
  if not first then
    log:info("%s: %s", item.name, on and "closed" or "open")
  end
end

--- @param key string
--- @param name string
--- @return ShellyContact|nil
function Inputs:_addContact(key, name)
  local binding = bindings:getOrAddDynamicBinding(Inputs.CONTACT_NAMESPACE, key, "PROXY", true, name, "CONTACT_SENSOR")
  if not binding then
    log:warn("%s: could not add its contact connection", name)
    return nil
  end
  local item = self.contacts[key] or { key = key }
  item.name = name
  item.bindingId = binding.bindingId
  self.contacts[key] = item
  OBC[binding.bindingId] = function(idBinding, _, bound)
    if toboolean(bound) and item.state ~= nil then
      SendToProxy(idBinding, item.state and "STATE_CLOSED" or "STATE_OPENED", {}, "NOTIFY")
    end
  end
  return item
end

--- @param key string
--- @param name string The events' name.
--- @param linkName string The connection's name.
--- @param combos boolean Whether the button tells a short press then a long one, and a long then a short.
--- @return ShellyButton|nil
function Inputs:_addButton(key, name, linkName, combos)
  local binding =
    bindings:getOrAddDynamicBinding(Inputs.BUTTON_NAMESPACE, key, "CONTROL", false, linkName, "BUTTON_LINK")
  if not binding then
    log:warn("%s: could not add its button link", linkName)
    return nil
  end
  local item = self.buttons[key] or { key = key, down = false, held = false, lateLong = false }
  item.name = name
  item.bindingId = binding.bindingId
  self.buttons[key] = item
  for _, e in ipairs(BUTTON_EVENTS) do
    events:getOrAddEvent(
      Inputs.EVENTS_NAMESPACE,
      key .. ":" .. e.key,
      name .. " " .. e.name,
      "When " .. name .. " " .. e.says
    )
  end
  for _, e in ipairs(COMBO_EVENTS) do
    if combos then
      events:getOrAddEvent(
        Inputs.EVENTS_NAMESPACE,
        key .. ":" .. e.key,
        name .. " " .. e.name,
        "When " .. name .. " " .. e.says
      )
    elseif Select(events:getEvents(), Inputs.EVENTS_NAMESPACE, key .. ":" .. e.key) then
      Programming.dropEvent(Inputs.EVENTS_NAMESPACE, key .. ":" .. e.key)
    end
  end
  return item
end

--- Keep the inputs' connections from before, until the device is reached. The buttons too: a sleeping one's first report
--- after a restart is a press, which comes before any sync.
function Inputs:restore()
  for key, binding in pairs(bindings:getDynamicBindings(Inputs.CONTACT_NAMESPACE)) do
    if not self.contacts[key] and binding.displayName then
      self:_addContact(key, binding.displayName)
    end
  end
  for key, binding in pairs(bindings:getDynamicBindings(Inputs.BUTTON_NAMESPACE)) do
    if not self.buttons[key] then
      -- Not by _addButton: the link's name isn't its events', and which events the button has waits for a sync.
      self.buttons[key] = {
        key = key,
        name = binding.displayName or key,
        bindingId = binding.bindingId,
        down = false,
        held = false,
        lateLong = false,
      }
    end
  end
end

--- Each reading input type: its variable's name and where its value is in the status, its other variables (a scaled
--- one names the config setting it follows) and its event.
local READINGS = {
  count = {
    variable = "Counter %d",
    field = function(status)
      return tonumber(Select(status, "counts", "total"))
    end,
    extras = {
      {
        variable = "Counter %d Value",
        scaling = "xcounts",
        field = function(status)
          return tonumber(Select(status, "counts", "xtotal"))
        end,
      },
      {
        variable = "Counter %d Frequency",
        field = function(status)
          return tonumber(status.freq)
        end,
      },
    },
    event = {
      key = "count",
      name = "Count Changed",
      says = "counts more pulses, not when its count resets",
      rises = true,
    },
  },
  analog = {
    variable = "Input %d Percent",
    field = function(status)
      return tonumber(status.percent)
    end,
    extras = {
      {
        variable = "Input %d Value",
        scaling = "xpercent",
        field = function(status)
          return tonumber(status.xpercent)
        end,
      },
    },
    event = { key = "changed", name = "Changed", says = "reads a new level" },
  },
}

--- Each reading event's key suffix, so a type change drops the old type's.
local READING_EVENTS = { "count", "changed" }

--- Show a reading input's values; a new value fires its event.
--- @param item ShellyReading
--- @param status table|nil
function Inputs:_reportReading(item, status)
  if type(status) ~= "table" then
    return
  end
  local kind = READINGS[item.type]
  for _, extra in ipairs(kind.extras) do
    local value = tofinite(extra.field(status))
    if value and (not extra.scaling or item.scaled[extra.scaling]) then
      values:update(string.format(extra.variable, item.number), value, "NUMBER")
    end
  end
  local value = tofinite(item.field(status))
  if not value then
    return
  end
  values:update(item.variable, value, "NUMBER")
  local before = item.value
  item.value = value
  if before ~= nil and (kind.event.rises and value > before or not kind.event.rises and value ~= before) then
    events:fire(Inputs.EVENTS_NAMESPACE, item.key .. ":" .. kind.event.key)
  end
end

--- @param name string
local function deleteIfSet(name)
  local saved = values:getValue(name)
  if saved and not saved.deleted then
    values:delete(name)
  end
end

--- @param key string
function Inputs:_removeReading(key)
  local item = self.readings[key]
  if item then
    deleteIfSet(item.variable)
    for _, extra in ipairs(READINGS[item.type].extras) do
      deleteIfSet(string.format(extra.variable, item.number))
    end
    self.readings[key] = nil
  end
  for _, suffix in ipairs(READING_EVENTS) do
    if Select(events:getEvents(), Inputs.EVENTS_NAMESPACE, key .. ":" .. suffix) then
      Programming.dropEvent(Inputs.EVENTS_NAMESPACE, key .. ":" .. suffix)
    end
  end
end

--- @param key string
function Inputs:_removeContact(key)
  log:info("%s is no longer a switch input; removing its contact connection", key)
  bindings:retireBinding(Inputs.CONTACT_NAMESPACE, key)
  self.contacts[key] = nil
end

--- @param key string
function Inputs:_removeButton(key)
  log:info("%s is no longer a button input; removing its button link and events", key)
  bindings:retireBinding(Inputs.BUTTON_NAMESPACE, key)
  for _, e in ipairs(BUTTON_EVENTS) do
    Programming.dropEvent(Inputs.EVENTS_NAMESPACE, key .. ":" .. e.key)
  end
  for _, e in ipairs(COMBO_EVENTS) do
    if Select(events:getEvents(), Inputs.EVENTS_NAMESPACE, key .. ":" .. e.key) then
      Programming.dropEvent(Inputs.EVENTS_NAMESPACE, key .. ":" .. e.key)
    end
  end
  self.buttons[key] = nil
end

--- Match the inputs to the device's components and their types, then show each switch input's state.
--- @param config table<string, table> Shelly.GetConfig's result.
--- @param status table<string, table> The device's status by component key.
function Inputs:sync(config, status)
  local contacts, buttons, keys = {}, {}, {}
  for key in pairs(config or {}) do
    if idOf(key) then
      keys[#keys + 1] = key
    end
  end
  -- In order, as Composer lists connections in the order they were made.
  table.sort(keys, function(a, b)
    return idOf(a) < idOf(b)
  end)
  for _, key in ipairs(keys) do
    local id, cfg = idOf(key), config[key]
    if type(cfg) == "table" then
      local own = type(cfg.name) == "string" and cfg.name:match("%S") and cfg.name or nil
      local name = own or ("Input " .. (id + 1))
      if cfg.type == "switch" then
        contacts[key] = true
        self:_addContact(key, name)
      elseif cfg.type == "button" then
        buttons[key] = true
        self:_addButton(key, name, own or (name .. " Button"), cfg.combos == true)
      end
      local kind = READINGS[cfg.type]
      local was = self.readings[key]
      if was and was.type ~= cfg.type then
        self:_removeReading(key)
        was = nil
      end
      if kind then
        local item = was or { key = key, type = cfg.type }
        item.number = id + 1
        item.name = name
        item.variable = string.format(kind.variable, id + 1)
        item.field = kind.field
        self.readings[key] = item
        events:getOrAddEvent(
          Inputs.EVENTS_NAMESPACE,
          key .. ":" .. kind.event.key,
          name .. " " .. kind.event.name,
          "When " .. name .. " " .. kind.event.says
        )
        local current = Select(status, key)
        item.scaled = {}
        for _, extra in ipairs(kind.extras) do
          local gone
          if extra.scaling then
            item.scaled[extra.scaling] = Scaling.isSet(cfg[extra.scaling])
            gone = not item.scaled[extra.scaling]
          else
            -- A rate the device no longer gives leaves no variable behind.
            gone = type(current) == "table" and not tofinite(extra.field(current))
          end
          if gone then
            deleteIfSet(string.format(extra.variable, id + 1))
          end
        end
        self:_reportReading(item, current)
      end
    end
  end
  for key, _ in pairs(self.readings) do
    if not Select(config, key) or not READINGS[Select(config, key, "type")] then
      self:_removeReading(key)
    end
  end
  -- Saved variables and events outlive a restart, while self.readings starts empty, so drop any no input now gives
  local live = {}
  for _, item in pairs(self.readings) do
    live[item.variable] = true
    for _, extra in ipairs(READINGS[item.type].extras) do
      live[string.format(extra.variable, item.number)] = true
    end
  end
  for name, value in pairs(values:getValues()) do
    local reading = name:match("^Counter %d+$")
      or name:match("^Counter %d+ Value$")
      or name:match("^Counter %d+ Frequency$")
      or name:match("^Input %d+ Percent$")
      or name:match("^Input %d+ Value$")
    if reading and not live[name] and not Select(value, "deleted") then
      values:delete(name)
    end
  end
  for eventKey, _ in pairs(Select(events:getEvents(), Inputs.EVENTS_NAMESPACE) or {}) do
    local component, suffix = eventKey:match("^(input:%d+):([%a_]+)$")
    local item = component and self.readings[component]
    if suffix == "count" or suffix == "changed" then
      if not (item and READINGS[item.type].event.key == suffix) then
        Programming.dropEvent(Inputs.EVENTS_NAMESPACE, eventKey)
      end
    elseif component and not buttons[component] then
      -- A press event kept for its programming outlives its button link, so look again once it isn't a button.
      Programming.dropEvent(Inputs.EVENTS_NAMESPACE, eventKey)
    end
  end
  for key, _ in pairs(bindings:getDynamicBindings(Inputs.CONTACT_NAMESPACE)) do
    if not contacts[key] then
      self:_removeContact(key)
    end
  end
  for key, _ in pairs(bindings:getDynamicBindings(Inputs.BUTTON_NAMESPACE)) do
    if not buttons[key] then
      self:_removeButton(key)
    end
  end
  for key, item in pairs(self.contacts) do
    if not contacts[key] then
      self.contacts[key] = nil
    else
      self:_reportContact(item, Select(status, key, "state"))
    end
  end
  for key, _ in pairs(self.buttons) do
    if not buttons[key] then
      self.buttons[key] = nil
    end
  end
end

--- Forget the pulse totals, as when the driver has another Shelly: its higher total isn't pulses counted. The states
--- stay, as programming may still wait for one that was on to go off.
function Inputs:forget()
  for _, item in pairs(self.readings) do
    if item.type == "count" then
      item.value = nil
    end
  end
end

--- Show a component's new status, when it is one of the switch, count or analog inputs.
--- @param key string
--- @param status table|nil
function Inputs:changed(key, status)
  local item = self.contacts[key]
  if item and type(status) == "table" then
    self:_reportContact(item, status.state)
  end
  local reading = self.readings[key]
  if reading then
    self:_reportReading(reading, status)
  end
end

--- @param item ShellyButton
--- @param command string DO_PUSH, DO_CLICK or DO_RELEASE.
local function send(item, command)
  if item.bindingId then
    -- As COMMAND: Advanced Lighting scenes and the blind proxy drop one sent as NOTIFY.
    SendToProxy(item.bindingId, command, {}, "COMMAND")
  end
end

--- Act on an event the device sent, when it is a button input's.
--- @param event ShellyNotifyEvent
function Inputs:event(event)
  local item = self.buttons[type(event) == "table" and event.component or ""]
  if not item then
    return
  end
  local what = event.event
  local fire = function(suffix)
    events:fire(Inputs.EVENTS_NAMESPACE, item.key .. ":" .. suffix)
  end
  if what == "btn_down" then
    item.down = true
    item.held = false
    item.lateLong = false
    item.downAt = C4:GetTime()
    send(item, "DO_PUSH")
    fire("pressed")
  elseif what == "btn_up" then
    if item.down then
      -- A hold by its length too, whichever of btn_up and long_push the device sends first.
      local long = item.held or (item.downAt ~= nil and C4:GetTime() - item.downAt >= Inputs.LONG_PRESS_MS)
      send(item, long and "DO_RELEASE" or "DO_CLICK")
      if long and not item.held then
        item.lateLong = true
        fire("long")
      end
      item.down = false
      item.held = false
      item.downAt = nil
      fire("released")
    end
  elseif what == "long_push" then
    if item.lateLong then
      item.lateLong = false
    else
      item.held = item.down
      fire("long")
    end
  elseif what == "double_push" then
    fire("double")
  elseif what == "triple_push" then
    fire("triple")
  elseif what == "short_long_push" then
    fire("short_long")
  elseif what == "long_short_push" then
    fire("long_short")
  end
end

--- The connection is gone, and with it the end of a press under way: let go of it now, so what the press started on
--- its link or in programming doesn't run on. A release, since a click would act as a tap.
function Inputs:lost()
  for _, item in pairs(self.buttons) do
    if item.down then
      item.down = false
      item.held = false
      item.downAt = nil
      send(item, "DO_RELEASE")
      events:fire(Inputs.EVENTS_NAMESPACE, item.key .. ":released")
    end
  end
end

return Inputs
