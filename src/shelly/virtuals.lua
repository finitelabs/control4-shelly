--- The device's virtual components, which its app or a script makes (ids from 200):
---
--- - boolean:N, number:N, text:N and enum:N: a variable each, set from programming as well as by the device, and a
---   Changed event. Setting the variable sets the component on the device, and the variable keeps the value set until the
---   device reports it; one the device refuses, or doesn't report in time, goes back to the component's value. An enum
---   takes only one of its options, or empty, which clears it.
--- - button:N: Pressed, Double Pressed, Triple Pressed and Long Pressed events, fired when the device reports the
---   press, and pressed from programming with the driver's Press Virtual Button command.
--- - group:N only gathers other components in the device's app, so it gets nothing.
---
--- A variable is named Virtual and the component's name as the user wrote it, with each run of other characters as one
--- space, or Virtual and its type and id where it has no name. A second component whose name comes out the same takes its id
--- on the end, and a name already held stays with its holder, through a restart too. A component renamed on the device
--- gets a variable of the new name in place of the old one. Events are kept by component, so they keep their programming
--- through a rename.

local log = require("lib.logging")
local events = require("lib.events")
local persist = require("lib.persist")
local Programming = require("shelly.programming")
local values = require("lib.values")
local NULL = require("shelly.rpc").NULL

require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
require("lib.utils")

--- @class ShellyVirtual
--- @field key string Its component key, such as boolean:200.
--- @field type string boolean, number, text or enum.
--- @field id integer Its component id.
--- @field name string Its events' name: the device's, or its type and id.
--- @field variable string Its variable.
--- @field options string[]|nil An enum's options.
--- @field value any Its value as the device last told it; nil until it says.
--- @field known boolean Whether the device has told its value.
--- @field pending { value: any }|nil The latest set not yet reported, refused or given up; its value is nil for an enum
---   being cleared.

--- @class ShellyVirtualButton
--- @field key string Its component key, button:N.
--- @field id integer Its component id.
--- @field name string Its events' and the command's name for it.

--- @class ShellyVirtuals
--- @field call fun(method: string, params: table): Deferred Calls a method on the device.
--- @field items table<string, ShellyVirtual> The valued components, by component key.
--- @field buttons table<string, ShellyVirtualButton> The buttons, by component key.
--- @field held table<string, string> The variable each valued component had at the last sync, by component key; saved.
local Virtuals = {}
Virtuals.__index = Virtuals

Virtuals.NAMESPACE = "virtual"

--- How long a variable keeps a value set with no report of it from the device, as when the device has it already.
Virtuals.PENDING_S = 5

local PENDING_TIMER = "ShellyVirtualPending"

local HELD_PERSIST_KEY = "ShellyVirtualVariables"

--- Each valued type: its RPC namespace, variable type and how a value from programming reads.
local TYPES = {
  boolean = {
    method = "Boolean.Set",
    varType = "BOOL",
    label = "Boolean",
    read = function(text)
      local lower = string.lower(tostring(text))
      if lower == "1" or lower == "true" then
        return true
      elseif lower == "0" or lower == "false" then
        return false
      end
      return nil
    end,
  },
  number = {
    method = "Number.Set",
    varType = "NUMBER",
    label = "Number",
    read = function(text)
      return tofinite(tonumber(text))
    end,
  },
  text = {
    method = "Text.Set",
    varType = "STRING",
    label = "Text",
    read = function(text)
      return text ~= nil and tostring(text) or nil
    end,
  },
  enum = {
    method = "Enum.Set",
    varType = "STRING",
    label = "Enum",
    read = function(text)
      return text ~= nil and tostring(text) or nil
    end,
  },
}

--- Each button event: the device's event, its key suffix, name suffix and what its description says.
local BUTTON_EVENTS = {
  { event = "single_push", key = "single", name = "Pressed", says = "is pressed" },
  { event = "double_push", key = "double", name = "Double Pressed", says = "is pressed twice" },
  { event = "triple_push", key = "triple", name = "Triple Pressed", says = "is pressed three times" },
  { event = "long_push", key = "long", name = "Long Pressed", says = "is held" },
}

--- The presses the Press Virtual Button command offers, by the name it shows.
Virtuals.PRESSES = {
  { name = "Single", event = "single_push" },
  { name = "Double", event = "double_push" },
  { name = "Triple", event = "triple_push" },
  { name = "Long", event = "long_push" },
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

--- A variable name from a component's name as the user wrote it, with each run of other characters as one space.
--- @param name string
--- @return string|nil
local function variableName(name)
  local words = {}
  for word in name:gmatch("%w+") do
    words[#words + 1] = word
  end
  return #words > 0 and ("Virtual " .. table.concat(words, " ")) or nil
end

--- The value a variable shows for a component's value: an enum with none shows as empty.
--- @param value any
--- @return any
local function shown(value)
  if value == nil then
    return ""
  end
  return value
end

--- Whether two values are the same; numbers within a rounding error of each other are.
--- @param a any
--- @param b any
--- @return boolean
local function same(a, b)
  if type(a) == "number" and type(b) == "number" then
    return math.abs(a - b) <= 1e-9 * math.max(1, math.abs(a), math.abs(b))
  end
  return a == b
end

--- Create it with no components: restore() holds the saved variables, and a sync matches them to the device's.
--- @param call fun(method: string, params: table): Deferred Calls a method on the device.
--- @return ShellyVirtuals virtuals
function Virtuals:new(call)
  local instance = setmetatable({}, self)
  instance.call = call
  instance.items = {}
  instance.buttons = {}
  instance.held = {}
  return instance
end

--- Take up which component has which variable, and answer a write to a saved variable before the device is read after a
--- restart: it can't be sent, so it is logged and the variable goes back to its saved value. The first sync replaces
--- these with the components' own.
function Virtuals:restore()
  self.held = persist:get(HELD_PERSIST_KEY, {})
  for name, saved in pairs(values:getValues()) do
    if name:match("^Virtual ") and saved.varType and not saved.deleted then
      values:setCallback(name, function(text)
        log:warn("Not setting %s to %s: the device has not been reached", name, tostring(text))
        values:update(name, saved.value, saved.varType, nil, nil, { property = false })
      end)
    end
  end
end

--- Show a component's value; a change the driver sees fires its Changed event.
--- @param item ShellyVirtual
--- @param status any
function Virtuals:_report(item, status)
  if type(status) ~= "table" then
    return
  end
  local value = status.value
  if item.type == "boolean" and type(value) ~= "boolean" then
    return
  elseif item.type == "number" then
    value = tofinite(tonumber(value))
    if value == nil then
      return
    end
  elseif item.type == "text" and type(value) ~= "string" then
    return
  elseif item.type == "enum" and value ~= nil and type(value) ~= "string" then
    return
  end
  local first = not item.known
  local changed = first or not same(item.value, value)
  item.value, item.known = value, true
  if item.pending and same(item.pending.value, value) then
    self:_settle(item)
  end
  self:_show(item)
  if changed and not first then
    log:info("%s: %s", item.name, tostring(value))
    events:fire(Virtuals.NAMESPACE, item.key .. ":changed")
  end
end

--- Show on a component's variable the value being set, or else the device's. The variable's own change comes back as a
--- set, so what it shows must already be the pending or the device's value, or it would be sent.
--- @param item ShellyVirtual
function Virtuals:_show(item)
  local value = item.value
  if item.pending then
    value = item.pending.value
  elseif not item.known then
    return
  end
  values:update(item.variable, shown(value), TYPES[item.type].varType, nil, nil, { property = false })
end

--- End the wait for a component's pending set.
--- @param item ShellyVirtual
function Virtuals:_settle(item)
  CancelTimer(PENDING_TIMER .. item.key)
  item.pending = nil
end

--- Set a component from its variable, set from programming. One for the value it has, or is being set to, isn't sent.
--- @param item ShellyVirtual
--- @param text any The variable's new value.
function Virtuals:_set(item, text)
  local kind = TYPES[item.type]
  local value = kind.read(text)
  local clears = item.type == "enum" and value == ""
  if clears then
    value = nil
  elseif value == nil then
    log:warn("%s: %s isn't a %s value", item.name, tostring(text), item.type)
    self:_show(item)
    return
  end
  local coming = item.pending or (item.known and { value = item.value })
  if coming and same(value, coming.value) then
    return
  end
  if item.type == "enum" and not clears then
    local allowed = false
    for _, option in ipairs(item.options or {}) do
      if option == value then
        allowed = true
      end
    end
    if not allowed then
      log:warn("%s: %s isn't one of its options", item.name, tostring(value))
      self:_show(item)
      return
    end
  end
  local pending = { value = value }
  item.pending = pending
  SetTimer(PENDING_TIMER .. item.key, Virtuals.PENDING_S * ONE_SECOND, function()
    if item.pending == pending then
      item.pending = nil
      self:_show(item)
    end
  end)
  -- An empty enum is sent as JSON null, which clears its value.
  local sent = clears and NULL or value
  self.call(kind.method, { id = item.id, value = sent }):next(nil, function(err)
    log:warn("Could not set %s to %s: %s", item.name, tostring(sent), tostring(Select(err, "message")))
    if item.pending == pending then
      self:_settle(item)
      self:_show(item)
    end
  end)
end

--- Match the virtual components to the device's, then show each one's value. A change since the driver last heard the
--- device fires its event; the first value after the driver loads does not.
--- @param components ShellyComponent[]
function Virtuals:sync(components)
  local valued, buttons = {}, {}
  for _, component in ipairs(type(components) == "table" and components or {}) do
    local kind, id = split(Select(component, "key"))
    if id and (TYPES[kind] or kind == "button") then
      local list = kind == "button" and buttons or valued
      list[#list + 1] =
        { key = component.key, kind = kind, id = id, config = component.config, status = component.status }
    end
  end
  table.sort(valued, function(a, b)
    return a.id < b.id or (a.id == b.id and a.kind < b.kind)
  end)
  table.sort(buttons, function(a, b)
    return a.id < b.id
  end)

  -- Every name is settled before any variable changes, so a name is never handed on while its holder still has it.
  local claimed, wanted = {}, {}
  for _, c in ipairs(valued) do
    local own = ownName(c.config)
    c.name = own or (TYPES[c.kind].label .. " " .. c.id)
    c.base = own and variableName(own) or ("Virtual " .. TYPES[c.kind].label .. " " .. c.id)
    wanted[c.key] = c
  end
  -- A component that holds its name keeps it.
  for _, c in ipairs(valued) do
    if self.held[c.key] == c.base and not claimed[c.base] then
      claimed[c.base], c.variable = c.key, c.base
    end
  end
  -- One that holds a name with its id on the end keeps that while another holds the plain name.
  for _, c in ipairs(valued) do
    local held = self.held[c.key]
    if not c.variable and held and claimed[c.base] and held ~= c.base then
      local suffixed = held:sub(1, #c.base + 1) == c.base .. " "
      if suffixed and not claimed[held] then
        claimed[held], c.variable = c.key, held
      end
    end
  end
  for _, c in ipairs(valued) do
    if not c.variable then
      local candidates = { c.base, c.base .. " " .. c.id, c.base .. " " .. TYPES[c.kind].label .. " " .. c.id }
      for _, name in ipairs(candidates) do
        if not claimed[name] then
          c.variable = name
          break
        end
      end
      local n = 2
      while not c.variable do
        local name = candidates[3] .. " " .. n
        if not claimed[name] then
          c.variable = name
        end
        n = n + 1
      end
      claimed[c.variable] = c.key
    end
  end

  -- Then every variable that changes hands goes, before any is made, so none keeps another component's type.
  for key, item in pairs(self.items) do
    local c = wanted[key]
    if not c or c.variable ~= item.variable then
      local saved = values:getValue(item.variable)
      if saved and not saved.deleted then
        values:delete(item.variable)
      end
      if c then
        item.known = false
      end
    end
  end
  for _, c in ipairs(valued) do
    local saved = values:getValue(c.variable)
    if saved and not saved.deleted and saved.varType ~= TYPES[c.kind].varType then
      values:delete(c.variable)
    end
  end

  local live, liveVariables, liveEvents = {}, claimed, {}
  self.held = {}
  for _, c in ipairs(valued) do
    self.held[c.key] = c.variable
    local name, variable = c.name, c.variable
    local item = self.items[c.key] or { key = c.key, type = c.kind, id = c.id, known = false }
    item.name = name
    item.variable = variable
    item.options = nil
    if c.kind == "enum" and type(Select(c.config, "options")) == "table" then
      item.options = {}
      for _, option in ipairs(c.config.options) do
        item.options[#item.options + 1] = tostring(option)
      end
    end
    self.items[c.key] = item
    live[c.key] = true
    liveEvents[c.key .. ":changed"] = true
    events:getOrAddEvent(Virtuals.NAMESPACE, c.key .. ":changed", name .. " Changed", "When " .. name .. " changes")
    -- Set before the variable is made, so it comes up writable.
    values:setCallback(variable, function(text)
      self:_set(item, text)
    end)
    self:_show(item)
    self:_report(item, c.status)
  end
  persist:set(HELD_PERSIST_KEY, self.held)
  for key, item in pairs(self.items) do
    if not live[key] then
      self:_settle(item)
      self.items[key] = nil
    end
  end

  local labels = {}
  self.buttons = {}
  for _, c in ipairs(buttons) do
    local name = ownName(c.config) or ("Button " .. c.id)
    if labels[name] then
      name = name .. " " .. c.id
    end
    labels[name] = true
    self.buttons[c.key] = { key = c.key, id = c.id, name = name }
    for _, e in ipairs(BUTTON_EVENTS) do
      liveEvents[c.key .. ":" .. e.key] = true
      events:getOrAddEvent(
        Virtuals.NAMESPACE,
        c.key .. ":" .. e.key,
        name .. " " .. e.name,
        "When " .. name .. " " .. e.says
      )
    end
  end

  -- Saved variables and events outlive a restart, while this module's tables start empty, so drop any no component
  -- gives.
  for name, value in pairs(values:getValues()) do
    if name:match("^Virtual ") and not liveVariables[name] and not Select(value, "deleted") then
      values:delete(name)
    end
  end
  for key, _ in pairs(Select(events:getEvents(), Virtuals.NAMESPACE) or {}) do
    if not liveEvents[key] then
      Programming.dropEvent(Virtuals.NAMESPACE, key)
    end
  end
end

--- Show a component's new status, when it is a valued virtual component's.
--- @param key string
--- @param status table|nil
function Virtuals:changed(key, status)
  local item = self.items[key]
  if item then
    self:_report(item, status)
  end
end

--- Act on an event the device sent, when it is a virtual button's press.
--- @param event ShellyNotifyEvent
--- @return boolean handled
function Virtuals:event(event)
  local button = self.buttons[Select(event, "component") or ""]
  if not button then
    return false
  end
  for _, e in ipairs(BUTTON_EVENTS) do
    if e.event == event.event then
      log:info("%s %s", button.name, string.lower(e.name))
      events:fire(Virtuals.NAMESPACE, button.key .. ":" .. e.key)
    end
  end
  return true
end

--- The buttons' names, in id order, for the Press Virtual Button command.
--- @return string[] names
function Virtuals:buttonNames()
  local list = {}
  for _, button in pairs(self.buttons) do
    list[#list + 1] = button
  end
  table.sort(list, function(a, b)
    return a.id < b.id
  end)
  local names = {}
  for _, button in ipairs(list) do
    names[#names + 1] = button.name
  end
  return names
end

--- Press a virtual button on the device.
--- @param name string The button's name, as the command lists it.
--- @param press string|nil Single, Double, Triple or Long; Single when not given.
--- @return Deferred|nil done The call, or nil when there is no such button or press.
function Virtuals:press(name, press)
  local button
  for _, b in pairs(self.buttons) do
    if b.name == name then
      button = b
    end
  end
  if not button then
    log:warn("This Shelly has no virtual button %s", tostring(name))
    return nil
  end
  local event
  for _, p in ipairs(Virtuals.PRESSES) do
    if p.name == (press or "Single") then
      event = p.event
    end
  end
  if not event then
    log:warn("%s isn't a press", tostring(press))
    return nil
  end
  return self.call("Button.Trigger", { id = button.id, event = event })
end

return Virtuals
