--- The Shelly's covers: a SHELLY_SHADE connection for each cover's lift, and one more for its slats' tilt where the
--- cover has slat control on, which a Shelly Shade binds to and shows as a Control4 blind (shelly.shade_protocol).
---
--- Connections are keyed by component (cover:N, and cover:N:tilt), so they stay put when the device's name for a
--- cover changes, and go when the device no longer has it; the Shelly Shade bound to one is left in the project.
--- Levels are Control4's and Shelly's both: 0 closed, 100 open.

local log = require("lib.logging")
local bindings = require("lib.bindings")
local Metering = require("shelly.metering")
local Protocol = require("shelly.shade_protocol")

require("drivers-common-public.global.lib")
require("lib.utils")

--- @class ShellyShadeItem
--- @field key string Its connection's key: cover:N, or cover:N:tilt.
--- @field cover string Its component's key, cover:N.
--- @field aspect "lift"|"tilt"
--- @field id integer Its Shelly id, N.
--- @field name string Its name: the device's, or Shade N; a tilt's ends in Tilt.
--- @field bindingId integer|nil Its SHELLY_SHADE connection.
--- @field status table|nil Its cover's last status.
--- @field calibrated boolean|nil Whether its cover was calibrated when last seen, to tell when that changes.

--- @class ShellyShades
--- @field call fun(method: string, params: table): Deferred Sends a call to the device.
--- @field connected fun(): boolean Whether the device is connected.
--- @field items table<string, ShellyShadeItem> The shades, by connection key.
--- @field covers table<string, ShellyShadeItem[]> The shades, by their cover's component key.
--- @field taken table<string, integer> By cover, how many statuses were taken, so an older read's answer is dropped.
local Shades = {}
Shades.__index = Shades

Shades.BINDINGS_NAMESPACE = "shade"

local TILT = ":tilt"

--- A connection key's cover id and aspect.
--- @param key any
--- @return integer|nil id
--- @return "lift"|"tilt"|nil aspect
local function parseKey(key)
  if type(key) ~= "string" then
    return nil, nil
  end
  local id, tilt = key:match("^cover:(%d+)(.*)$")
  if not id or (tilt ~= "" and tilt ~= TILT) then
    return nil, nil
  end
  return tointeger(id), tilt == TILT and "tilt" or "lift"
end

--- @param value any
--- @return string|nil
local function ownName(value)
  return type(value) == "string" and value:match("%S") and value or nil
end

--- Create it with no shades: restore() brings back the saved connections, and a sync matches them to the device's.
--- @param call fun(method: string, params: table): Deferred Sends a call to the device.
--- @param connected? fun(): boolean Whether the device is connected; always, when not given.
--- @return ShellyShades shades
function Shades:new(call, connected)
  local instance = setmetatable({}, self)
  instance.call = call
  instance.connected = connected or function()
    return true
  end
  instance.items = {}
  instance.covers = {}
  instance.taken = {}
  return instance
end

--- Whether the cover knows its travel, so reports and takes a position.
--- @param status table|nil
--- @return boolean
local function calibrated(status)
  return Select(status, "pos_control") == true
end

--- Why the cover's last calibration stopped, while it isn't calibrated and isn't calibrating again.
--- @param status table|nil
--- @return string|nil reason The device's reason, as it gives it after "cal_abort:".
local function calibrationStopped(status)
  if calibrated(status) or Select(status, "state") == "calibrating" then
    return nil
  end
  local errors = Select(status, "errors")
  if type(errors) ~= "table" then
    return nil
  end
  for _, e in ipairs(errors) do
    local reason = type(e) == "string" and e:match("^cal_abort:(.+)$")
    if reason then
      return reason
    end
  end
  return nil
end

--- @param status table|nil
--- @return boolean
local function traveling(status)
  local state = Select(status, "state")
  return state == "opening" or state == "closing" or state == "calibrating"
end

--- What a shade's cover has, for its aspect.
--- @param item ShellyShadeItem
--- @return ShellyShadeInfo info
function Shades.info(item)
  local known = calibrated(item.status)
  local stopped = calibrationStopped(item.status)
  if item.aspect == "tilt" then
    return {
      aspect = "tilt",
      position = known and tonumber(Select(item.status, "slat_pos")) ~= nil,
      go = known,
      stop = true,
      ends = false,
      calibrated = known,
      calibrationStopped = stopped,
    }
  end
  return {
    aspect = "lift",
    position = known,
    go = known,
    stop = true,
    ends = true,
    motion = true,
    calibrated = known,
    calibrationStopped = stopped,
  }
end

--- @param value any
--- @return number|nil
local function level(value)
  return InRange(tonumber(value), 0, 100)
end

--- Where a shade's cover is now, or nil before it has reported.
--- @param item ShellyShadeItem
--- @return ShellyShadeState|nil state
function Shades.state(item)
  local status = item.status
  if type(status) ~= "table" or type(status.state) ~= "string" then
    return nil
  end
  local state = status.state
  if item.aspect == "tilt" then
    return {
      level = calibrated(status) and level(status.slat_pos) or nil,
      moving = not traveling(status) and "stopped" or nil,
    }
  end
  local moving
  if state == "opening" or state == "closing" then
    moving = state
  elseif state ~= "calibrating" then
    moving = "stopped"
  end
  local out = { moving = moving }
  -- Told of the lift only: its slats are turned by the same motor.
  out.power, out.energy = Metering.read(status)
  if state ~= "calibrating" and calibrated(status) then
    out.level, out.target = level(status.current_pos), level(status.target_pos)
  elseif state == "open" or state == "closed" then
    -- A cover with no position still knows when it stops at an end.
    out.level = state == "open" and 100 or 0
  elseif state == "stopped" and not status.ends_unknown then
    out.partWay = true
  end
  return out
end

--- Tell a shade's Shelly Shade where its cover is, or that it can't be reached. A connected cover that hasn't
--- reported yet is told with an empty state, so its level shows unknown rather than offline.
--- @param item ShellyShadeItem
--- @param change ShellyShadeChange
--- @param refused integer|nil The id of a command the device refused.
function Shades:tell(item, change, refused)
  if not item.bindingId then
    return
  end
  if not self.connected() then
    SendToProxy(item.bindingId, Protocol.OFFLINE, {}, "NOTIFY")
    return
  end
  local state = Shades.state(item) or {}
  local params = { entity = SerializeSafe(Shades.info(item)), state = SerializeSafe(state), change = change }
  if refused then
    params.refused, params.unsupported = refused, false
  end
  SendToProxy(item.bindingId, Protocol.STATE, params, "NOTIFY")
end

--- The call that carries out a shade's command.
--- @param item ShellyShadeItem
--- @param command ShellyShadeCommand
--- @return string|nil method
--- @return table|nil params
function Shades.callFor(item, command)
  local op, id = command.op, item.id
  if op == "stop" then
    return "Cover.Stop", { id = id }
  end
  local target = op == "open" and 100 or op == "close" and 0 or op == "go" and tonumber(command.level) or nil
  if not target then
    return nil, nil
  end
  target = round(InRange(target, 0, 100))
  if item.aspect == "tilt" then
    return "Cover.GoToPosition", { id = id, slat_pos = target }
  elseif op == "open" then
    return "Cover.Open", { id = id }
  elseif op == "close" then
    return "Cover.Close", { id = id }
  end
  return "Cover.GoToPosition", { id = id, pos = target }
end

--- Move a shade's cover as its Shelly Shade asks. Nothing is sent while the device is not connected, which the
--- Shelly Shade is told; a refused call is told to it as refused.
--- @param item ShellyShadeItem
--- @param command ShellyShadeCommand|nil
function Shades:command(item, command)
  local method, params = nil, nil
  if type(command) == "table" then
    method, params = Shades.callFor(item, command)
  end
  if not method then
    log:warn("%s: a shade command it can't carry out is dropped", item.name)
    return
  end
  if not self.connected() then
    log:warn("%s: not moving the shade, the Shelly is not connected", item.name)
    self:tell(item, "answer")
    return
  end
  local id = tointeger(command.id)
  self.call(method, params):next(nil, function(err)
    log:warn("%s: the Shelly refused %s: %s", item.name, method, tostring(err and err.message))
    self:tell(item, "answer", id)
    return nil
  end)
end

--- Read a shade's cover and tell its Shelly Shade, when the device is connected; else tell it so.
--- @param item ShellyShadeItem
function Shades:refresh(item)
  if not self.connected() then
    self:tell(item, "answer")
    return
  end
  -- A Gen1 read is its own request beside the status reads, so one taken since it was sent is newer than its answer.
  local taken = self.taken[item.cover]
  self.call("Cover.GetStatus", { id = item.id }):next(function(status)
    if type(status) == "table" and taken == self.taken[item.cover] then
      for _, each in ipairs(self.covers[item.cover] or {}) do
        each.status = status
      end
    end
    self:tell(item, "answer")
  end, function(err)
    log:warn("%s: could not read the shade: %s", item.name, tostring(err and err.message))
    self:tell(item, "answer")
    return nil
  end)
end

--- Have a cover learn its travel: it runs from end to end, and has a position once done.
--- @param id integer The cover's id.
--- @param name string Its name, for the log.
function Shades:calibrateCover(id, name)
  if not self.connected() then
    log:warn("%s: not calibrating, the Shelly is not connected", name)
    return
  end
  log:print("%s: calibrating; the cover runs from end to end", name)
  self.call("Cover.Calibrate", { id = id }):next(nil, function(err)
    log:warn("%s: the Shelly refused to calibrate: %s", name, tostring(err and err.message))
    return nil
  end)
end

--- Add or rename a shade's connection, and take its Shelly Shade's messages.
--- @param key string
--- @param id integer
--- @param aspect "lift"|"tilt"
--- @param name string
--- @return ShellyShadeItem|nil
function Shades:_add(key, id, aspect, name)
  local binding = bindings:getOrAddDynamicBinding(Shades.BINDINGS_NAMESPACE, key, "PROXY", true, name, Protocol.CLASS)
  if not binding then
    log:warn("%s: could not add its shade connection", name)
    return nil
  end
  local item = self.items[key] or { key = key }
  item.cover, item.id, item.aspect, item.name, item.bindingId = "cover:" .. id, id, aspect, name, binding.bindingId
  self.items[key] = item

  RFP[binding.bindingId] = function(_, command, params)
    log:trace("%s: %s", item.name, command)
    if command == Protocol.COMMAND then
      self:command(item, DeserializeSafe(Select(params, "body")))
    elseif command == Protocol.REFRESH then
      self:refresh(item)
    elseif command == Protocol.CALIBRATE then
      self:calibrateCover(item.id, item.name)
    end
  end
  OBC[binding.bindingId] = function(_, _, bound)
    if toboolean(bound) then
      self:tell(item, "snapshot")
    end
  end
  return item
end

--- Index the shades by cover.
--- @param self ShellyShades
local function index(self)
  self.covers = {}
  for _, item in pairs(self.items) do
    local list = self.covers[item.cover] or {}
    list[#list + 1] = item
    self.covers[item.cover] = list
  end
end

--- Take Shelly Shades' messages on the connections saved from before, until the device is reached.
function Shades:restore()
  for key, binding in pairs(bindings:getDynamicBindings(Shades.BINDINGS_NAMESPACE)) do
    local id, aspect = parseKey(key)
    if id and not self.items[key] and binding.displayName then
      self:_add(key, id, aspect, binding.displayName)
    end
  end
  index(self)
end

--- The shades a device's covers make, numbered from 1 in id order: a lift for each, and a tilt for each with slat
--- control on that is calibrated, since an uncalibrated cover refuses slat moves.
--- @param config table<string, table>
--- @param status table<string, table>|nil The device's status by component key.
--- @return { key: string, id: integer, aspect: "lift"|"tilt", name: string }[] found
function Shades.found(config, status)
  local covers = {}
  for key, cfg in pairs(config or {}) do
    local id, aspect = parseKey(key)
    if id and aspect == "lift" and type(cfg) == "table" then
      covers[#covers + 1] = { id = id, cfg = cfg }
    end
  end
  table.sort(covers, function(a, b)
    return a.id < b.id
  end)
  local list = {}
  for i, cover in ipairs(covers) do
    local name = ownName(cover.cfg.name) or ("Shade " .. i)
    local key = "cover:" .. cover.id
    list[#list + 1] = { key = key, id = cover.id, aspect = "lift", name = name }
    if Select(cover.cfg, "slat", "enable") == true and calibrated(Select(status, key)) then
      list[#list + 1] = { key = key .. TILT, id = cover.id, aspect = "tilt", name = name .. " Tilt" }
    end
  end
  return list
end

--- Match the shades to the device's covers, then tell each Shelly Shade where its cover is.
--- @param config table<string, table> Shelly.GetConfig's result.
--- @param status table<string, table> The device's status by component key.
--- @return string[]|nil gone The keys of the shades whose connection went, taking its Composer binding with it; nil
--- when none did.
function Shades:sync(config, status)
  local present, gone = {}, nil
  for _, found in ipairs(Shades.found(config, status)) do
    local item = self:_add(found.key, found.id, found.aspect, found.name)
    if item then
      present[found.key] = true
      item.status = Select(status, item.cover)
      self.taken[item.cover] = (self.taken[item.cover] or 0) + 1
      item.calibrated = calibrated(item.status)
    end
  end
  for key, _ in pairs(bindings:getDynamicBindings(Shades.BINDINGS_NAMESPACE)) do
    if not present[key] then
      local item = self.items[key]
      if item and item.bindingId then
        SendToProxy(item.bindingId, Protocol.OFFLINE, {}, "NOTIFY")
      end
      log:info("The Shelly no longer has %s; removing its shade connection", key)
      bindings:retireBinding(Shades.BINDINGS_NAMESPACE, key)
      self.items[key] = nil
      gone = gone or {}
      gone[#gone + 1] = key
    end
  end
  index(self)
  for _, item in pairs(self.items) do
    self:tell(item, "snapshot")
  end
  if gone then
    table.sort(gone)
  end
  return gone
end

--- Tell a cover's Shelly Shades about its new status.
--- @param key string
--- @param status table|nil The component's whole status.
--- @return boolean resync Whether the cover was calibrated or lost its calibration, so its tilt comes or goes.
function Shades:changed(key, status)
  if type(status) ~= "table" then
    return false
  end
  local resync = false
  self.taken[key] = (self.taken[key] or 0) + 1
  for _, item in ipairs(self.covers[key] or {}) do
    -- The status table may be the one the connection merges into, so compare with what was last seen.
    if item.calibrated ~= calibrated(status) then
      resync = true
    end
    item.status, item.calibrated = status, calibrated(status)
    self:tell(item, "report")
  end
  return resync
end

--- The device can't be reached: tell every Shelly Shade.
function Shades:lost()
  for _, item in pairs(self.items) do
    if item.bindingId then
      SendToProxy(item.bindingId, Protocol.OFFLINE, {}, "NOTIFY")
    end
  end
end

--- The shades' keys in one string, which changes when the device's set of shades does.
--- @return string signature
function Shades:signature()
  local keys = TableKeys(self.items)
  table.sort(keys)
  return table.concat(keys, ",")
end

--- A Shelly Shade for each shade, named after this driver and the shade.
--- @param itemName string This driver's name in the project.
--- @return CompanionNeed[] needs
function Shades:needs(itemName)
  local list = {}
  for _, item in pairs(self.items) do
    if item.bindingId then
      list[#list + 1] = item
    end
  end
  table.sort(list, function(a, b)
    return a.bindingId < b.bindingId
  end)
  local needs = {}
  for _, item in ipairs(list) do
    needs[#needs + 1] = {
      key = item.key,
      binding = item.bindingId,
      file = Protocol.FILE,
      consumer = Protocol.CONSUMER_BINDING,
      class = Protocol.CLASS,
      name = #list == 1 and itemName or (itemName .. " " .. item.name),
    }
  end
  return needs
end

return Shades
