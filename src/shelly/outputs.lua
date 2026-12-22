--- The Shelly's switch outputs: a RELAY connection, an Output N State variable and On and Off events for each
--- switch component (switch:0 is Output 1).
---
--- A command shows its new state on the connection at once and sends it; the variable and the events follow only the
--- device's own status reports, and a refused command, or one the device reports nothing of in time, puts the
--- connection back. A command while the device is not connected is not sent. The connection, variable and events are
--- keyed by component, so they stay put when the device's name for an output changes, and go when the device no longer
--- has the output.
---
--- Each output also has a SHELLY_LIGHT connection, for a load that is a light: a Shelly Light bound to it by hand
--- shows the output as an on and off light (shelly.light_protocol).

local deferred = require("deferred")
local log = require("lib.logging")
local bindings = require("lib.bindings")
local events = require("lib.events")
local LightProtocol = require("shelly.light_protocol")
local Metering = require("shelly.metering")
local Programming = require("shelly.programming")
local values = require("lib.values")

require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
require("lib.utils")

--- One switch output.
--- @class ShellyOutput
--- @field key string Its component key, switch:N.
--- @field id integer Its Shelly id, N.
--- @field name string Its name: the device's, or Output N+1.
--- @field bindingId integer|nil Its RELAY connection.
--- @field lightId integer|nil Its SHELLY_LIGHT connection.
--- @field status table|nil Its component's status, as last read or reported.
--- @field state boolean|nil Its state as the device last reported it, nil until it does.
--- @field shown boolean|nil The state its connection shows, which leads `state` while a command is pending.
--- @field pending { expected: boolean|nil, at: number }|nil The latest command not yet confirmed, refused or given up.

--- @class ShellyOutputs
--- @field call fun(method: string, params: table): Deferred Sends a call to the device.
--- @field connected fun(): boolean Whether the device is connected.
--- @field items table<string, ShellyOutput> The outputs, by component key.
local Outputs = {}
Outputs.__index = Outputs

Outputs.BINDINGS_NAMESPACE = "relay"
Outputs.LIGHTS_NAMESPACE = "output_light"
Outputs.EVENTS_NAMESPACE = "relay"

--- How long a command's expected state outlasts reports that still show the state from before it, and how long the
--- connection shows it with no report from the device.
Outputs.PENDING_S = 5

local PENDING_TIMER = "ShellyOutputPending"

--- @param key string
--- @return integer|nil id
local function idOf(key)
  return tointeger(type(key) == "string" and key:match("^switch:(%d+)$"))
end

--- @param id integer
--- @return string
local function variableOf(id)
  return string.format("Output %d State", id + 1)
end

--- Create it with no outputs: restore() brings back the saved connections, and a sync matches them to the device's.
--- @param call fun(method: string, params: table): Deferred Sends a call to the device.
--- @param connected? fun(): boolean Whether the device is connected; always, when not given.
--- @return ShellyOutputs outputs
function Outputs:new(call, connected)
  local instance = setmetatable({}, self)
  instance.call = call
  instance.connected = connected or function()
    return true
  end
  instance.items = {}
  return instance
end

--- Show a state on the output's connection. The first one since the driver loaded goes as STATE_*.
--- @param item ShellyOutput
--- @param on boolean
function Outputs:_show(item, on)
  if on == item.shown then
    return
  end
  local first = item.shown == nil
  item.shown = on
  if item.bindingId then
    SendToProxy(item.bindingId, (first and "STATE_" or "") .. (on and "CLOSED" or "OPENED"), {}, "NOTIFY")
  end
end

--- Tell the Shelly Light on an output what its connection shows, or that it can't be reached.
--- @param item ShellyOutput
function Outputs:_tellLight(item)
  if not item.lightId then
    return
  end
  if item.shown == nil or not self.connected() then
    SendToProxy(item.lightId, LightProtocol.OFFLINE, {}, "NOTIFY")
    return
  end
  local power, energy = Metering.read(item.status)
  SendToProxy(item.lightId, LightProtocol.STATE, {
    light = SerializeSafe({ dims = false, color = false, fades = false, calibrates = false }),
    state = SerializeSafe({ on = item.shown, brightness = item.shown and 100 or 0, power = power, energy = energy }),
  }, "NOTIFY")
end

--- End the wait for an output's pending command.
--- @param item ShellyOutput
function Outputs:_settle(item)
  CancelTimer(PENDING_TIMER .. item.key)
  item.pending = nil
end

--- Take a state the device reported: the variable and events follow it, and the connection too, unless a pending
--- command expects otherwise and has not yet outlasted the reports from before it. The first state since the driver
--- loaded is no change, so it fires no event.
--- @param item ShellyOutput
--- @param on boolean|nil
function Outputs:report(item, on)
  if type(on) ~= "boolean" then
    return
  end
  if on ~= item.state then
    local first = item.state == nil
    item.state = on
    values:update(variableOf(item.id), on, "BOOL")
    if not first then
      log:info("%s: %s", item.name, on and "on" or "off")
      events:fire(Outputs.EVENTS_NAMESPACE, item.key .. (on and ":on" or ":off"))
    end
  end
  local pending = item.pending
  if pending and pending.expected ~= nil and on ~= pending.expected and os.time() - pending.at < Outputs.PENDING_S then
    return
  end
  self:_settle(item)
  self:_show(item, on)
end

--- Send a command for an output, showing `expected` on its connection until the device answers; a refusal, or no
--- report within the window, puts the connection back to the device's last reported state. Nothing is sent while the
--- device is not connected.
--- @param item ShellyOutput
--- @param method string Switch.Set or Switch.Toggle.
--- @param params table
--- @param expected boolean|nil The state the command gives, when known.
--- @return Deferred
function Outputs:_send(item, method, params, expected)
  if not self.connected() then
    log:warn("%s: not switching, the Shelly is not connected", item.name)
    return deferred.new():reject({ code = -1, message = "not connected" })
  end
  local pending = { at = os.time() }
  -- A command for the state the output has changes nothing, unless one before it is still changing the output: no
  -- report from before it shows another state, so one that does is a real change.
  local changing = item.pending ~= nil and item.pending.expected ~= nil
  if changing or expected ~= item.state then
    pending.expected = expected
  end
  item.pending = pending
  if expected ~= nil and item.state ~= nil then
    self:_show(item, expected)
  end
  -- A Gen2 or later Shelly reports only a change, so a command that changes nothing is never confirmed.
  SetTimer(PENDING_TIMER .. item.key, Outputs.PENDING_S * ONE_SECOND, function()
    if item.pending == pending and self.items[item.key] == item then
      item.pending = nil
      if item.state ~= nil then
        self:_show(item, item.state)
      end
      self:_tellLight(item)
    end
  end)
  return self.call(method, params):next(nil, function(err)
    log:warn("%s: the Shelly refused %s: %s", item.name, method, tostring(err and err.message))
    if item.pending == pending then
      self:_settle(item)
      if item.state ~= nil then
        self:_show(item, item.state)
      end
      self:_tellLight(item)
    end
    return reject(err)
  end)
end

--- Turn an output on or off, optionally back again after some seconds (the device's own timer).
--- @param item ShellyOutput
--- @param on boolean
--- @param seconds? number
--- @return Deferred done
function Outputs:set(item, on, seconds)
  local params = { id = item.id, on = on }
  if seconds and seconds > 0 then
    params.toggle_after = seconds
  end
  return self:_send(item, "Switch.Set", params, on)
end

--- Switch an output to the other state. While a command is pending, that is the other of the state it gives, sent as
--- that state: a device that makes a toggle from the state it last told would repeat the pending command.
--- @param item ShellyOutput
--- @return Deferred done
function Outputs:toggle(item)
  local coming = item.pending and item.pending.expected
  if coming ~= nil then
    return self:set(item, not coming)
  end
  local expected = nil
  if item.state ~= nil then
    expected = not item.state
  end
  return self:_send(item, "Switch.Toggle", { id = item.id }, expected)
end

--- What a programming command lists for an output: Output N, with the device's name for it after when it has one.
--- @param item ShellyOutput
--- @return string choice
function Outputs.choiceOf(item)
  local plain = "Output " .. (item.id + 1)
  return item.name == plain and plain or string.format("%s (%s)", plain, item.name)
end

--- What a programming command lists for the outputs, in order.
--- @return string[] choices
function Outputs:choices()
  local items = {}
  for _, item in pairs(self.items) do
    items[#items + 1] = item
  end
  table.sort(items, function(a, b)
    return a.id < b.id
  end)
  local choices = {}
  for i, item in ipairs(items) do
    choices[i] = Outputs.choiceOf(item)
  end
  return choices
end

--- The output a programming command names: by the Output N its choice starts with, so programming outlives a rename.
--- @param choice any
--- @return ShellyOutput|nil output
function Outputs:byChoice(choice)
  local n = tointeger(type(choice) == "string" and choice:match("^Output (%d+)"))
  return n and self.items["switch:" .. (n - 1)] or nil
end

--- Add or rename an output's connection and events, and take commands on it.
--- @param key string
--- @param name string
--- @return ShellyOutput|nil
function Outputs:_add(key, name)
  local id = idOf(key)
  if not id then
    return nil
  end
  local binding = bindings:getOrAddDynamicBinding(Outputs.BINDINGS_NAMESPACE, key, "CONTROL", true, name, "RELAY")
  if not binding then
    log:warn("%s: could not add its relay connection", name)
    return nil
  end
  local item = self.items[key] or { key = key, id = id }
  item.name = name
  item.bindingId = binding.bindingId
  self.items[key] = item
  events:getOrAddEvent(Outputs.EVENTS_NAMESPACE, key .. ":on", name .. " On", "When " .. name .. " turns on")
  events:getOrAddEvent(Outputs.EVENTS_NAMESPACE, key .. ":off", name .. " Off", "When " .. name .. " turns off")

  RFP[binding.bindingId] = function(_, command, params)
    log:trace("%s: %s", item.name, command)
    if command == "ON" or command == "CLOSE" then
      self:set(item, true)
    elseif command == "OFF" or command == "OPEN" then
      self:set(item, false)
    elseif command == "TOGGLE" then
      self:toggle(item)
    elseif command == "TRIGGER" then
      local ms = tonumber_locale(params and params.TIME) or 0
      self:set(item, true, ms > 0 and ms / 1000 or nil)
    elseif command == "GET_STATE" then
      if item.shown ~= nil then
        SendToProxy(item.bindingId, item.shown and "STATE_CLOSED" or "STATE_OPENED", {}, "NOTIFY")
      end
    end
  end
  OBC[binding.bindingId] = function(idBinding, _, bound)
    if toboolean(bound) and item.shown ~= nil then
      SendToProxy(idBinding, item.shown and "STATE_CLOSED" or "STATE_OPENED", {}, "NOTIFY")
    end
  end
  self:_addLight(item)
  return item
end

--- Add or rename an output's light connection, and take a Shelly Light's messages on it.
--- @param item ShellyOutput
function Outputs:_addLight(item)
  local binding = bindings:getOrAddDynamicBinding(
    Outputs.LIGHTS_NAMESPACE,
    item.key,
    "PROXY",
    true,
    item.name .. " Light",
    LightProtocol.CLASS
  )
  if not binding then
    log:warn("%s: could not add its light connection", item.name)
    return
  end
  item.lightId = binding.bindingId
  RFP[binding.bindingId] = function(_, command, params)
    log:trace("%s light: %s", item.name, command)
    if command == LightProtocol.SET then
      local on = Select(DeserializeSafe(Select(params, "body")), "on")
      if type(on) ~= "boolean" then
        log:warn("%s: a light command without on or off is dropped", item.name)
        return
      end
      -- A refusal is logged and told to the light where it is found.
      self:set(item, on):next(nil, function() end)
      if not self.connected() then
        self:_tellLight(item)
      end
    elseif command == LightProtocol.REFRESH then
      self:_tellLight(item)
    end
  end
  OBC[binding.bindingId] = function(_, _, bound)
    if toboolean(bound) then
      self:_tellLight(item)
    end
  end
end

--- Take commands on the outputs saved from before, until the device is reached.
function Outputs:restore()
  for key, binding in pairs(bindings:getDynamicBindings(Outputs.BINDINGS_NAMESPACE)) do
    if not self.items[key] and binding.displayName then
      self:_add(key, binding.displayName)
    end
  end
end

--- @param key string
function Outputs:_remove(key)
  local id = idOf(key)
  log:info("The Shelly no longer has %s; removing its connection", key)
  bindings:retireBinding(Outputs.BINDINGS_NAMESPACE, key)
  local light = bindings:getDynamicBinding(Outputs.LIGHTS_NAMESPACE, key)
  if light then
    SendToProxy(light.bindingId, LightProtocol.OFFLINE, {}, "NOTIFY")
    bindings:retireBinding(Outputs.LIGHTS_NAMESPACE, key)
  end
  Programming.dropEvent(Outputs.EVENTS_NAMESPACE, key .. ":on")
  Programming.dropEvent(Outputs.EVENTS_NAMESPACE, key .. ":off")
  if id then
    values:delete(variableOf(id))
  end
  CancelTimer(PENDING_TIMER .. key)
  self.items[key] = nil
end

--- Match the outputs to the device's components, then show each one's state.
--- @param config table<string, table> Shelly.GetConfig's result.
--- @param status table<string, table> The device's status by component key.
function Outputs:sync(config, status)
  local present, keys = {}, {}
  for key, cfg in pairs(config or {}) do
    if idOf(key) and type(cfg) == "table" then
      present[key] = true
      keys[#keys + 1] = key
    end
  end
  -- In order, as Composer lists connections in the order they were made.
  table.sort(keys, function(a, b)
    return idOf(a) < idOf(b)
  end)
  for _, key in ipairs(keys) do
    local own = config[key].name
    self:_add(key, type(own) == "string" and own:match("%S") and own or ("Output " .. (idOf(key) + 1)))
  end
  for key, _ in pairs(bindings:getDynamicBindings(Outputs.BINDINGS_NAMESPACE)) do
    if not present[key] then
      self:_remove(key)
    end
  end
  -- An event kept for its programming outlives its output's connection, so look again at any no output has now.
  for eventKey, _ in pairs(Select(events:getEvents(), Outputs.EVENTS_NAMESPACE) or {}) do
    if not present[eventKey:match("^(.+):%a+$")] then
      Programming.dropEvent(Outputs.EVENTS_NAMESPACE, eventKey)
    end
  end
  for key, item in pairs(self.items) do
    if not present[key] then
      self.items[key] = nil
    else
      item.status = Select(status, key)
      self:report(item, Select(item.status, "output"))
      self:_tellLight(item)
    end
  end
end

--- Show a component's new status, when it is one of the outputs.
--- @param key string
--- @param status table|nil
function Outputs:changed(key, status)
  local item = self.items[key]
  if item and type(status) == "table" then
    item.status = status
    self:report(item, status.output)
    self:_tellLight(item)
  end
end

--- The device can't be reached: tell the Shelly Light on each output.
function Outputs:lost()
  for _, item in pairs(self.items) do
    if item.lightId then
      SendToProxy(item.lightId, LightProtocol.OFFLINE, {}, "NOTIFY")
    end
  end
end

return Outputs
