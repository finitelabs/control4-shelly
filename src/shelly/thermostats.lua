--- The Shelly's radiator valves: a SHELLY_THERMOSTAT connection for each, which a Shelly Thermostat binds to and shows
--- as a Control4 thermostat (shelly.thermostat_protocol).
---
--- A BLU TRV paired with a BLU Gateway is the gateway's blutrv:N, whose calls go to the valve through BluTrv.Call; a
--- Gen1 Shelly TRV is its own trv:0, which the Gen1 adapter gives in the same shape. Connections are keyed by
--- component, so they stay put when the device's name for a valve changes, and go when the device no longer has it.
---
--- A Gen1 TRV gets one target at a time: a newer one waits for the call on its way and replaces any older one still
--- waiting. One that didn't reach the valve is kept, across a restart too, and sent again once the valve answers.

local log = require("lib.logging")
local bindings = require("lib.bindings")
local persist = require("lib.persist")
local Protocol = require("shelly.thermostat_protocol")

require("drivers-common-public.global.lib")
require("lib.utils")

--- @class ShellyThermostatItem
--- @field key string Its component key: blutrv:N or trv:N.
--- @field kind "blutrv"|"trv"
--- @field id integer Its Shelly id, N.
--- @field name string Its name: the device's, or Thermostat N.
--- @field bindingId integer|nil Its SHELLY_THERMOSTAT connection.
--- @field status table|nil Its last status.
--- @field room { read: boolean, value: number|nil, ts: number|nil }|nil A BLU TRV's own sensor: whether it was read yet,
---   the room temperature in Celsius, and when the gateway heard it. Nil on a valve with no such sensor.
--- @field wanted { target: number, id: integer|nil }|nil A Gen1 TRV's newest target, in Celsius, that it hasn't taken
---   yet, and the id of the command that asked for it.
--- @field sending number|nil The target on its way to a Gen1 TRV.
--- @field unsent number|nil A Gen1 TRV's target, in Celsius, that didn't reach it; sent again once it answers.
--- @field boostRsv integer|nil The BLU TRV's state revision its boost was last read at; the gateway raises it with each
---   change of the valve's state, and it starts over.
--- @field boostUntil number|nil When its boost ends, as os.time(), 0 while none runs; nil while that isn't known.
--- @field boostUntold boolean|nil Whether its gateway has no call that tells its boost.
--- @field readingBoost boolean|nil Whether a read of its boost is on its way.
--- @field reading boolean|nil Whether a read of it is on its way.
--- @field again ShellyThermostatChange|nil How to tell the read to make once that one is answered, when one is due.

--- @class ShellyThermostats
--- @field call fun(method: string, params: table): Deferred Sends a call to the device.
--- @field connected fun(): boolean Whether the device is connected.
--- @field put fun(key: string, status: table) Puts a valve's status, as read, in the device's.
--- @field items table<string, ShellyThermostatItem> The valves, by component key.
--- @field sensors table<string, { valve: string, room: boolean }> By BTHome sensor of a BLU TRV, the valve's key and
---   whether it is the room temperature.
--- @field taken table<string, integer> By valve, how many statuses were taken, so an older read's answer is dropped.
local Thermostats = {}
Thermostats.__index = Thermostats

Thermostats.BINDINGS_NAMESPACE = "thermostat"

--- Where the targets that didn't reach a valve are kept, by valve.
local UNSENT_PERSIST_KEY = "ShellyThermostatUnsent"

--- How long a BLU TRV may go unheard before its gateway is asked again, and the valve shown as not heard if the
--- gateway still has nothing newer. Generous, as a valve's report interval isn't known.
Thermostats.STALE_S = 30 * 60

--- The code a Shelly refuses a call it doesn't have with.
local NO_HANDLER = 404

--- How far from a Gen1 TRV's target one it reports may be and still be that target: a valve set to Fahrenheit may
--- round it to a whole degree.
local TARGET_TOLERANCE_C = 0.3

--- The targets each kind takes, in Celsius, as Shelly's API gives them.
Thermostats.LIMITS = {
  blutrv = { minC = 4, maxC = 30 },
  trv = { minC = 4, maxC = 31 },
}

--- A component key's kind and id.
--- @param key any
--- @return "blutrv"|"trv"|nil kind
--- @return integer|nil id
local function parseKey(key)
  if type(key) ~= "string" then
    return nil, nil
  end
  local kind, id = key:match("^(%a+):(%d+)$")
  if kind ~= "blutrv" and kind ~= "trv" then
    return nil, nil
  end
  return kind, tointeger(id)
end

--- @param value any
--- @return string|nil
local function ownName(value)
  return type(value) == "string" and value:match("%S") and value or nil
end

--- Create it with no valves: restore() brings back the saved connections, and a sync matches them to the device's.
--- @param call fun(method: string, params: table): Deferred Sends a call to the device.
--- @param connected? fun(): boolean Whether the device is connected; always, when not given.
--- @param put? fun(key: string, status: table) Puts a valve's status, as read, in the device's, so the next report,
---   which lists only what changed, is merged into it.
--- @return ShellyThermostats thermostats
function Thermostats:new(call, connected, put)
  local instance = setmetatable({}, self)
  instance.call = call
  instance.connected = connected or function()
    return true
  end
  instance.put = put or function() end
  instance.items = {}
  instance.sensors = {}
  instance.taken = {}
  return instance
end

--- What a valve takes.
--- @param item ShellyThermostatItem
--- @return ShellyThermostatInfo info
function Thermostats.info(item)
  local limits = Thermostats.LIMITS[item.kind]
  local boostKnown = nil
  if item.kind == "trv" or item.boostUntil then
    boostKnown = true
  elseif item.boostUntold then
    boostKnown = false
  end
  return { minC = limits.minC, maxC = limits.maxC, boostKnown = boostKnown }
end

--- @param value any
--- @return number|nil
local function finite(value)
  return tofinite(tonumber(value))
end

--- Seconds since a BLU TRV was last heard by its gateway, or nil where that isn't known.
--- @param item ShellyThermostatItem
--- @return number|nil
local function unheardFor(item)
  if item.kind ~= "blutrv" then
    return nil
  end
  local ts = math.max(finite(Select(item.status, "last_updated_ts")) or 0, finite(Select(item.room, "ts")) or 0)
  return ts > 0 and os.time() - ts or nil
end

--- A valve's readings now, or nil before it has reported. A BLU TRV's room temperature is its sensor's: the gateway's
--- status of the valve keeps the one from the valve's last change of state, which can be hours old. So until the sensor
--- is read there is none, and the thermostat keeps what it shows.
--- @param item ShellyThermostatItem
--- @return ShellyThermostatState|nil state
function Thermostats.state(item)
  local status = item.status
  if type(status) ~= "table" then
    return nil
  end
  local errors, calibrated = {}, true
  for _, err in ipairs(type(status.errors) == "table" and status.errors or {}) do
    if type(err) == "string" then
      errors[#errors + 1] = err
      calibrated = calibrated and err ~= "not_calibrated"
    end
  end
  local room = item.room
  local currentC = room and room.value or nil
  if not room or (room.read and not currentC) then
    currentC = finite(status.current_C)
  end
  local unheard = unheardFor(item)
  if unheard and unheard > Thermostats.STALE_S then
    errors[#errors + 1] = "not_heard"
  end
  -- A gateway on older firmware (1.4.99) leaves the valve's readings, and connected, out of its full status. Only that
  -- status has paired, so a change that comes before it is never taken for older firmware.
  local readings = status.current_C ~= nil or status.target_C ~= nil
  if item.kind == "blutrv" and status.paired ~= nil and status.connected == nil and not readings then
    errors[#errors + 1] = "gateway_firmware_too_old"
  end
  -- A valve that isn't calibrated may still say a position, 0 on a BLU TRV.
  local valve = calibrated and finite(status.pos) or nil
  local battery = finite(status.battery)
  local boost = finite(status.boost_minutes)
  local boosting = nil
  if boost then
    boosting = boost > 0
  elseif item.boostUntil then
    boosting = os.time() < item.boostUntil
  end
  return {
    currentC = currentC,
    targetC = finite(status.target_C),
    valve = valve and valve >= 0 and math.min(100, valve) or nil,
    battery = InRange(battery, 0, 100),
    boosting = boosting,
    errors = errors,
  }
end

--- Tell a valve's Shelly Thermostat its readings, or that it can't be reached. A connected valve that hasn't
--- reported yet is told with an empty state, so its readings show unknown rather than offline.
--- @param item ShellyThermostatItem
--- @param change ShellyThermostatChange
--- @param refused integer|nil The id of a command the device refused.
function Thermostats:tell(item, change, refused)
  if not item.bindingId then
    return
  end
  if not self.connected() then
    SendToProxy(item.bindingId, Protocol.OFFLINE, {}, "NOTIFY")
    return
  end
  local state = Thermostats.state(item) or { errors = {} }
  local params = { entity = SerializeSafe(Thermostats.info(item)), state = SerializeSafe(state), change = change }
  params.refused, params.waiting = refused, item.unsent
  SendToProxy(item.bindingId, Protocol.STATE, params, "NOTIFY")
  self:_watch(item)
  self:_readBoost(item)
end

--- Read whether a BLU TRV's boost runs, once for each state revision its gateway reports: the gateway's own status of
--- the valve doesn't say, and its copy of the valve's has each revision by the time it reports it.
--- @param item ShellyThermostatItem
function Thermostats:_readBoost(item)
  local rsv = item.kind == "blutrv" and tointeger(Select(item.status, "rsv")) or nil
  if not rsv or rsv == item.boostRsv or item.readingBoost then
    return
  end
  item.readingBoost = true
  item.boostRsv = rsv
  self.call("BluTrv.GetRemoteStatus", { id = item.id }):next(function(result)
    item.readingBoost = nil
    if self.items[item.key] ~= item then
      return
    end
    local trv = Select(result, "status", "trv:0")
    if type(trv) == "table" then
      local started, seconds = finite(Select(trv, "boost", "started_at")), finite(Select(trv, "boost", "duration"))
      local known, boosting = item.boostUntil ~= nil, Select(Thermostats.state(item), "boosting")
      item.boostUntil = started and seconds and started + seconds or 0
      self:_watchBoost(item)
      if not known or Select(Thermostats.state(item), "boosting") ~= boosting then
        return self:tell(item, "report")
      end
    end
    -- One reported meanwhile is read now.
    self:_readBoost(item)
  end, function(err)
    item.readingBoost, item.boostRsv = nil, nil
    log:debug("%s: could not read its boost: %s", item.name, tostring(err and err.message))
    -- Told once, as telling reads again.
    if Select(err, "code") == NO_HANDLER and not item.boostUntold and self.items[item.key] == item then
      item.boostUntold = true
      self:tell(item, "report")
    end
    return nil
  end)
end

--- Tell a BLU TRV's boost as over at its end: the gateway's copy of the valve's status keeps one that ran out until the
--- valve's next change.
--- @param item ShellyThermostatItem
function Thermostats:_watchBoost(item)
  local timer = "ThermostatBoost" .. item.key
  CancelTimer(timer)
  local left = (item.boostUntil or 0) - os.time()
  if left <= 0 then
    return
  end
  SetTimer(timer, (left + 1) * ONE_SECOND, function()
    if self.items[item.key] == item then
      self:tell(item, "report")
    end
  end)
end

--- Look at a BLU TRV again once it would count as not heard: the gateway's status changes only with the valve's
--- readings, so it is read for the time the gateway last heard the valve.
--- @param item ShellyThermostatItem
function Thermostats:_watch(item)
  local timer = "ThermostatHeard" .. item.key
  CancelTimer(timer)
  local unheard = unheardFor(item)
  if not unheard or unheard > Thermostats.STALE_S then
    return
  end
  SetTimer(timer, (Thermostats.STALE_S - unheard + 1) * ONE_SECOND, function()
    if self.items[item.key] == item then
      self:refresh(item, "report")
    end
  end)
end

--- The TRV call that carries out a command, as the valve itself takes it.
--- @param item ShellyThermostatItem
--- @param command ShellyThermostatCommand
--- @return string|nil method
--- @return table|nil params
function Thermostats.trvCall(item, command)
  local op = command.op
  if op == "target" then
    local target = tonumber(command.targetC)
    if not target then
      return nil, nil
    end
    local limits = Thermostats.LIMITS[item.kind]
    target = InRange(round(target, 1), limits.minC, limits.maxC)
    return "TRV.SetTarget", { id = 0, target_C = target }
  elseif op == "boost" then
    local minutes = tonumber(command.minutes)
    local seconds = minutes and minutes > 0 and round(minutes * 60) or nil
    return "TRV.SetBoost", { id = 0, duration = seconds }
  elseif op == "stop_boost" then
    return "TRV.ClearBoost", { id = 0 }
  elseif op == "calibrate" then
    return "TRV.Calibrate", { id = 0 }
  end
  return nil, nil
end

--- The call to the device that carries out a command: a BLU TRV's goes through its gateway.
--- @param item ShellyThermostatItem
--- @param command ShellyThermostatCommand
--- @return string|nil method
--- @return table|nil params
function Thermostats.callFor(item, command)
  local method, params = Thermostats.trvCall(item, command)
  if not method or item.kind == "trv" then
    return method, params
  end
  return "BluTrv.Call", { id = item.id, method = method, params = params }
end

--- Carry out a command from a valve's Shelly Thermostat. Nothing is sent while the device is not connected, which the
--- Shelly Thermostat is told; a refused call is told to it as refused.
--- @param item ShellyThermostatItem
--- @param command ShellyThermostatCommand|nil
function Thermostats:command(item, command)
  local method, params = nil, nil
  if type(command) == "table" then
    method, params = Thermostats.callFor(item, command)
  end
  local id = type(command) == "table" and tointeger(command.id) or nil
  if not method then
    log:warn("%s: a thermostat command it can't carry out is refused", item.name)
    self:tell(item, "answer", id)
    return
  end
  if not self.connected() then
    log:warn("%s: not sending %s, the Shelly is not connected", item.name, method)
    self:tell(item, "answer", id)
    return
  end
  if item.kind == "trv" and command.op == "target" then
    item.wanted = { target = params.target_C, id = id }
    self:_setUnsent(item, nil)
    self:_sendTarget(item)
    return
  end
  self.call(method, params):next(function(result)
    -- The gateway answers a valve's own refusal as a result carrying its error code.
    local code = item.kind == "blutrv" and tonumber(Select(result, "code")) or nil
    if code and code < 0 then
      log:warn("%s: the valve refused %s: %s", item.name, Select(params, "method"), tostring(Select(result, "message")))
      self:tell(item, "answer", id)
    end
  end, function(err)
    log:warn("%s: the Shelly refused %s: %s", item.name, method, tostring(err and err.message))
    self:tell(item, "answer", id)
    return nil
  end)
end

--- Send a Gen1 TRV the newest target it hasn't taken, unless a target is on its way: that call's end sends it.
--- @private
--- @param item ShellyThermostatItem
function Thermostats:_sendTarget(item)
  if not item.wanted or item.sending ~= nil or not self.connected() then
    return
  end
  local target = item.wanted.target
  item.sending = target
  self.call("TRV.SetTarget", { id = 0, target_C = target }):next(function()
    item.sending = nil
    if not item.wanted or item.wanted.target ~= target then
      self:_sendTarget(item)
      return
    end
    item.wanted = nil
    if item.unsent ~= nil then
      self:_setUnsent(item, nil)
      self:tell(item, "answer")
    end
  end, function(err)
    item.sending = nil
    local wanted = item.wanted
    if not wanted or wanted.target ~= target then
      self:_sendTarget(item)
      return nil
    end
    local code = tonumber(Select(err, "code")) or 0
    if code >= 400 and code < 500 then
      log:warn("%s: the Shelly refused TRV.SetTarget: %s", item.name, tostring(err and err.message))
      item.wanted = nil
      self:_setUnsent(item, nil)
      self:tell(item, "answer", wanted.id)
      return nil
    end
    if item.unsent == target then
      log:debug("%s: the TRV still didn't take %s °C: %s", item.name, tostring(target), tostring(err and err.message))
      return nil
    end
    -- A TRV saving power can miss a request; it gets the target once it answers again.
    log:info("%s: the TRV didn't take %s °C; sending it again once it answers", item.name, tostring(target))
    self:_setUnsent(item, target)
    self:tell(item, "answer")
    return nil
  end)
end

--- Set or clear the target that didn't reach a valve, and keep it for a restart.
--- @private
--- @param item ShellyThermostatItem
--- @param target number|nil
function Thermostats:_setUnsent(item, target)
  if item.unsent == target then
    return
  end
  item.unsent = target
  self:_keep()
end

--- @private
function Thermostats:_keep()
  local kept = {}
  for key, item in pairs(self.items) do
    kept[key] = item.unsent
  end
  if next(kept) then
    persist:set(UNSENT_PERSIST_KEY, kept)
  else
    persist:delete(UNSENT_PERSIST_KEY)
  end
end

--- Forget the targets that wait for a valve and the boosts that run, as when the driver is pointed at another Shelly.
function Thermostats:forget()
  for _, item in pairs(self.items) do
    item.wanted, item.unsent = nil, nil
    item.boostUntil, item.boostUntold, item.boostRsv = nil, nil, nil
    CancelTimer("ThermostatBoost" .. item.key)
  end
  self:_keep()
end

--- The device answered: send each Gen1 TRV the target that didn't reach it.
function Thermostats:heard()
  for _, item in pairs(self.items) do
    self:_sendTarget(item)
  end
end

--- Read a valve and tell its Shelly Thermostat, when the device is connected; else tell it so. A valve is read once
--- at a time: one to read while a read is on its way is read again after it.
--- @param item ShellyThermostatItem
--- @param change? ShellyThermostatChange How the answer is told; an answer when not given.
function Thermostats:refresh(item, change)
  change = change or "answer"
  if not self.connected() then
    self:tell(item, change)
    return
  end
  if item.reading then
    item.again = change
    return
  end
  item.reading = true
  local taken = self.taken[item.key]
  local method = item.kind == "blutrv" and "BluTrv.GetStatus" or "TRV.GetStatus"
  self.call(method, { id = item.id }):next(function(status)
    local again = item.again
    item.reading, item.again = nil, nil
    if self.items[item.key] ~= item then
      return
    end
    -- A report that came first is newer.
    if taken == self.taken[item.key] and type(status) == "table" then
      item.status = status
      self.put(item.key, status)
    end
    self:tell(item, change)
    if again then
      self:refresh(item, again)
    end
  end, function(err)
    item.reading, item.again = nil, nil
    log:warn("%s: could not read the thermostat: %s", item.name, tostring(err and err.message))
    self:tell(item, change)
    return nil
  end)
end

--- Add or rename a valve's connection, and take its Shelly Thermostat's messages.
--- @param key string
--- @param name string
--- @return ShellyThermostatItem|nil
function Thermostats:_add(key, name)
  local kind, id = parseKey(key)
  local binding =
    bindings:getOrAddDynamicBinding(Thermostats.BINDINGS_NAMESPACE, key, "PROXY", true, name, Protocol.CLASS)
  if not binding then
    log:warn("%s: could not add its thermostat connection", name)
    return nil
  end
  local item = self.items[key] or { key = key }
  item.kind, item.id, item.name, item.bindingId = kind, id, name, binding.bindingId
  self.items[key] = item

  RFP[binding.bindingId] = function(_, command, params)
    log:trace("%s: %s", item.name, command)
    if command == Protocol.COMMAND then
      self:command(item, DeserializeSafe(Select(params, "body")))
    elseif command == Protocol.REFRESH then
      self:refresh(item)
    end
  end
  OBC[binding.bindingId] = function(_, _, bound)
    if toboolean(bound) then
      self:tell(item, "snapshot")
    end
  end
  return item
end

--- Take Shelly Thermostats' messages on the connections saved from before, until the device is reached, and pick up
--- the targets that waited for a valve before a restart.
function Thermostats:restore()
  for key, binding in pairs(bindings:getDynamicBindings(Thermostats.BINDINGS_NAMESPACE)) do
    if parseKey(key) and not self.items[key] and binding.displayName then
      self:_add(key, binding.displayName)
    end
  end
  local kept = persist:get(UNSENT_PERSIST_KEY)
  for key, target in pairs(type(kept) == "table" and kept or {}) do
    local item = self.items[key]
    if item and item.kind == "trv" and type(target) == "number" and not item.wanted then
      item.wanted, item.unsent = { target = target }, target
    end
  end
end

--- The valves a device has, numbered from 1 in key order.
--- @param config table<string, table>
--- @return { key: string, name: string }[] found
function Thermostats.found(config)
  local valves = {}
  for key, cfg in pairs(config or {}) do
    local kind, id = parseKey(key)
    if kind and type(cfg) == "table" then
      valves[#valves + 1] = { key = key, kind = kind, id = id, cfg = cfg }
    end
  end
  table.sort(valves, function(a, b)
    if a.kind ~= b.kind then
      return a.kind < b.kind
    end
    return a.id < b.id
  end)
  local list = {}
  for i, valve in ipairs(valves) do
    list[#list + 1] = { key = valve.key, name = ownName(valve.cfg.name) or ("Thermostat " .. i) }
  end
  return list
end

--- The BTHome devices that are a BLU TRV's own, which the gateway shows beside its blutrv component.
--- @param config table<string, table>|nil
--- @return table<string, boolean> devices
function Thermostats.trvDevices(config)
  local out = {}
  for key, cfg in pairs(type(config) == "table" and config or {}) do
    local trv = parseKey(key) == "blutrv" and Select(cfg, "trv") or nil
    if type(trv) == "string" then
      out[trv] = true
    end
  end
  return out
end

--- The BTHome object id of a temperature, and which of a BLU TRV's is the room's: its target is the first, and an
--- external sensor's the third.
local TEMPERATURE_OBJ_ID, ROOM_IDX = 69, 1

--- The BLU TRV each of its BTHome sensors is of, by the sensor's key. They have the address of its BTHome device.
--- @param config table<string, table>
--- @return table<string, { valve: string, room: boolean }>
local function trvSensors(config)
  local valves, out = {}, {}
  for key, cfg in pairs(config) do
    local addr = parseKey(key) == "blutrv" and Select(config, Select(cfg, "trv"), "addr") or nil
    if type(addr) == "string" then
      valves[addr:lower()] = key
    end
  end
  for key, cfg in pairs(config) do
    local addr = type(key) == "string" and key:match("^bthomesensor:%d+$") and Select(cfg, "addr") or nil
    local valve = type(addr) == "string" and valves[addr:lower()] or nil
    if valve then
      out[key] = { valve = valve, room = cfg.obj_id == TEMPERATURE_OBJ_ID and cfg.idx == ROOM_IDX }
    end
  end
  return out
end

--- @param status table|nil A room temperature sensor's status, when it was read.
--- @return { read: boolean, value: number|nil, ts: number|nil }
local function roomOf(status)
  return {
    read = type(status) == "table",
    value = finite(Select(status, "value")),
    ts = finite(Select(status, "last_updated_ts")),
  }
end

--- Match the thermostats to the device's valves, then tell each Shelly Thermostat its valve's readings.
--- @param config table<string, table> Shelly.GetConfig's result.
--- @param status table<string, table> The device's status by component key.
--- @return string[]|nil gone The keys of the thermostats whose connection went, taking its Composer binding with it;
--- nil when none did.
function Thermostats:sync(config, status)
  local present, gone = {}, nil
  self.sensors = trvSensors(config or {})
  for _, found in ipairs(Thermostats.found(config)) do
    local item = self:_add(found.key, found.name)
    if item then
      present[found.key] = true
      item.status = Select(status, found.key)
      item.room = nil
      item.boostRsv = nil
      self.taken[found.key] = (self.taken[found.key] or 0) + 1
    end
  end
  for key, sensor in pairs(self.sensors) do
    if sensor.room and present[sensor.valve] then
      self.items[sensor.valve].room = roomOf(Select(status, key))
    end
  end
  for key, _ in pairs(bindings:getDynamicBindings(Thermostats.BINDINGS_NAMESPACE)) do
    if not present[key] then
      local item = self.items[key]
      if item and item.bindingId then
        SendToProxy(item.bindingId, Protocol.OFFLINE, {}, "NOTIFY")
      end
      CancelTimer("ThermostatHeard" .. key)
      CancelTimer("ThermostatBoost" .. key)
      log:info("The Shelly no longer has %s; removing its thermostat connection", key)
      bindings:retireBinding(Thermostats.BINDINGS_NAMESPACE, key)
      self.items[key] = nil
      gone = gone or {}
      gone[#gone + 1] = key
    end
  end
  if gone then
    table.sort(gone)
    self:_keep()
  end
  for _, item in pairs(self.items) do
    self:tell(item, "snapshot")
  end
  return gone
end

--- Tell a valve's Shelly Thermostat about its new status. A gateway tells a BLU TRV's new room temperature only on the
--- valve's BTHome sensor for it; a change of another of its sensors has the valve read.
--- @param key string
--- @param status table|nil The component's whole status.
function Thermostats:changed(key, status)
  local sensor = self.sensors[key]
  local sensed = sensor and self.items[sensor.valve]
  if sensed then
    if sensor.room then
      sensed.room = roomOf(status)
      self:tell(sensed, "report")
    else
      self:refresh(sensed, "report")
    end
    return
  end
  local item = self.items[key]
  if not item or type(status) ~= "table" then
    return
  end
  self.taken[key] = (self.taken[key] or 0) + 1
  item.status = status
  local target = finite(status.target_C)
  if item.wanted and target and math.abs(target - item.wanted.target) < TARGET_TOLERANCE_C then
    -- The valve has the target as its own; a call on its way for it ends as taken.
    if item.sending == nil then
      item.wanted = nil
    end
    self:_setUnsent(item, nil)
  end
  self:tell(item, "report")
end

--- The device can't be reached: tell every Shelly Thermostat.
function Thermostats:lost()
  for _, item in pairs(self.items) do
    CancelTimer("ThermostatHeard" .. item.key)
    CancelTimer("ThermostatBoost" .. item.key)
    if item.bindingId then
      SendToProxy(item.bindingId, Protocol.OFFLINE, {}, "NOTIFY")
    end
  end
end

--- The thermostats' keys in one string, which changes when the device's set of valves does.
--- @return string signature
function Thermostats:signature()
  local keys = TableKeys(self.items)
  table.sort(keys)
  return table.concat(keys, ",")
end

--- A Shelly Thermostat for each valve, named after this driver and the valve.
--- @param itemName string This driver's name in the project.
--- @return CompanionNeed[] needs
function Thermostats:needs(itemName)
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

return Thermostats
