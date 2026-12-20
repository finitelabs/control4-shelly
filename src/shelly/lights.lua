--- The Shelly's lights: a SHELLY_LIGHT connection for each, which a Shelly Light driver binds to and shows as a
--- Control4 light (shelly.light_protocol).
---
--- Each light is one Shelly component (light:N, rgb:N, rgbw:N, cct:N or rgbcct:N), except on a device in its RGB plus
--- tunable white mode, where rgb:N and cct:N are one light: color from the first, whites from the second, only one
--- lit at a time. Connections are keyed by component, so they stay put when the device's name for a light changes,
--- and go when the device no longer has it; the Shelly Light bound to one is left in the project.

local log = require("lib.logging")
local bindings = require("lib.bindings")
local persist = require("lib.persist")
local Metering = require("shelly.metering")
local Protocol = require("shelly.light_protocol")

require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
require("lib.utils")

--- @alias ShellyLightKind
--- | "light" # One dimmed channel: light:N.
--- | "rgb" # A color light: rgb:N.
--- | "rgbw" # A color light with a white channel: rgbw:N.
--- | "cct" # A tunable white light: cct:N.
--- | "rgbcct" # A light with color and tunable white: rgbcct:N.
--- | "joined" # A color light and a tunable white light on one strip: rgb:N and cct:N, as one light.

--- @class ShellyLightItem
--- @field key string Its connection's key: its component; rgbcct:N for a joined light, and native:N for a light that is
---   one rgbcct component.
--- @field kind ShellyLightKind
--- @field id integer Its Shelly id, N.
--- @field name string Its name: the device's, or Light N.
--- @field bindingId integer|nil Its SHELLY_LIGHT connection.
--- @field config table<string, table> Its components' config, by component key.
--- @field status table<string, table> Its components' last status, by component key.
--- @field white boolean|nil A joined light's part last lit or set: true for its whites, false for its color.
--- @field watching boolean|nil Whether its calibration is being read again.
--- @field fading table<string, table<string, { value: any, ends: number, seen: boolean }>>|nil The color (rgb), white
--- (ct) and level (brightness) last sent to each of its components, and on a joined light whether the part was left
--- on (output), by component key, when each fade ends on the controller's clock, and whether the device has shown it
--- is going there.

--- @class ShellyLights
--- @field call fun(method: string, params: table): Deferred Sends a call to the device.
--- @field connected fun(): boolean Whether the device is connected.
--- @field items table<string, ShellyLightItem> The lights, by connection key.
--- @field parts table<string, ShellyLightItem> The lights, by each of their component keys.
--- @field methods table<string, boolean>|nil The device's RPC methods, once asked while connected.
--- @field reading boolean|nil Whether the method list is being asked for.
--- @field replace fun(key: string, status: table) Replaces a component's whole status.
--- @field fades boolean Whether the device's lights take a fade time.
--- @field minFadeMs integer The shortest fade the device takes; 0 when it changes at once.
--- @field maxFadeMs integer|nil The longest fade the device runs, when it has a limit.
--- @field generation integer Counts lost connections, so an answer from an older one is dropped.
local Lights = {}
Lights.__index = Lights

Lights.BINDINGS_NAMESPACE = "light"

-- The order lights are numbered in, by kind.
local KIND_ORDER = { light = 1, rgb = 2, rgbw = 3, cct = 4, rgbcct = 5, joined = 6 }

-- What each kind of connection key names.
local KEY_KINDS = { light = "light", rgb = "rgb", rgbw = "rgbw", cct = "cct", rgbcct = "joined", native = "rgbcct" }

-- The kinds that show a color, and the ones that show tunable white.
local SHOWS_COLOR = { rgb = true, rgbw = true, rgbcct = true, joined = true }
local SHOWS_WHITES = { cct = true, rgbcct = true, joined = true }

-- The JSON-RPC error code for a method the device doesn't have.
local NO_SUCH_METHOD = -32601

-- How often a calibrating dimmer's status is read again, and the timer that does it, by light id.
local CALIBRATION_READ_MS = 5 * ONE_SECOND
local CALIBRATION_TIMER = "ShellyLightCalibration"

-- The RPC method that sets each kind of component.
local SET_METHOD = { light = "Light.Set", rgb = "RGB.Set", rgbw = "RGBW.Set", cct = "CCT.Set", rgbcct = "RGBCCT.Set" }

-- The RPC method that sets each kind of component's config.
local SET_CONFIG_METHOD = {
  light = "Light.SetConfig",
  rgb = "RGB.SetConfig",
  rgbw = "RGBW.SetConfig",
  cct = "CCT.SetConfig",
  rgbcct = "RGBCCT.SetConfig",
}

--- A light's input mode in which its buttons leave it alone and only report presses.
Lights.DETACHED = "detached"

-- Persist key for the input modes the driver replaced with detached, by component key, to put back on request.
local INPUT_MODES_PERSIST_KEY = "ShellyLightInputModes"

-- Persist key for which part of each joined light was last lit (true for its whites), by its connection's key.
local LAST_LIT_PERSIST_KEY = "ShellyLightsLastLit"

-- How long past its own time a fade is taken to still run: the call's way there and its first status.
local FADE_SLACK_MS = ONE_SECOND

-- A tunable white's range where its config gives none.
local DEFAULT_MIN_K, DEFAULT_MAX_K = 2700, 6500

--- A component key's kind and id, when its kind is one of `kinds`.
--- @param key any
--- @param kinds table<string, any>
--- @return string|nil kind
--- @return integer|nil id
local function parseKey(key, kinds)
  if type(key) ~= "string" then
    return nil, nil
  end
  local kind, id = key:match("^(%a+):(%d+)$")
  if kind and kinds[kind] then
    return kind, tointeger(id)
  end
  return nil, nil
end

--- @param key string
--- @return string|nil kind
--- @return integer|nil id
local function split(key)
  return parseKey(key, SET_METHOD)
end

--- The parts of a light: its one component, or a joined light's color and white.
--- @param item ShellyLightItem
--- @return string|nil colorKey
--- @return string|nil whiteKey
--- @return string|nil mainKey
local function partsOf(item)
  if item.kind == "joined" then
    return "rgb:" .. item.id, "cct:" .. item.id, nil
  end
  return nil, nil, item.kind .. ":" .. item.id
end

--- @param item ShellyLightItem
--- @return string[]
local function componentKeys(item)
  local colorKey, whiteKey, mainKey = partsOf(item)
  if mainKey then
    return { mainKey }
  end
  return { colorKey, whiteKey }
end

--- @param value any
--- @return string|nil
local function ownName(value)
  return type(value) == "string" and value:match("%S") and value or nil
end

--- The shortest fade a Gen2 or later light takes; it refuses a shorter one, 0 included.
Lights.MIN_FADE_MS = 500

--- Create it with no lights: restore() brings back the saved connections, and a sync matches them to the device's.
--- @param call fun(method: string, params: table): Deferred Sends a call to the device.
--- @param connected? fun(): boolean Whether the device is connected; always, when not given.
--- @param replace? fun(key: string, status: table) Replaces a component's whole status, as a full status report
--- would; when not given, the lights take it alone.
--- @return ShellyLights lights
function Lights:new(call, connected, replace)
  local instance = setmetatable({}, self)
  instance.call = call
  instance.connected = connected or function()
    return true
  end
  instance.replace = replace or function(key, status)
    instance:changed(key, status)
  end
  instance.generation = 0
  instance.fades = true
  instance.minFadeMs = Lights.MIN_FADE_MS
  instance.items = {}
  instance.parts = {}
  return instance
end

--- The Kelvin range of a light's whites, or nil for one without.
--- @param item ShellyLightItem
--- @return integer|nil minK
--- @return integer|nil maxK Set exactly when minK is.
local function whiteRange(item)
  if not SHOWS_WHITES[item.kind] then
    return nil, nil
  end
  local _, whiteKey, mainKey = partsOf(item)
  local range = Select(item.config, whiteKey or mainKey, "ct_range")
  local lo, hi = tointeger(Select(range, 1)), tointeger(Select(range, 2))
  if lo and hi and lo > 0 and hi > lo then
    return lo, hi
  end
  return DEFAULT_MIN_K, DEFAULT_MAX_K
end

--- Whether a dimmer can learn its load, whether it has, and whether it is learning it now. A device says so in its
--- method list, and an uncalibrated or calibrating one in its status too, which covers a list not yet read.
--- @param item ShellyLightItem
--- @param methods table<string, boolean>|nil
--- @return boolean calibrates
--- @return boolean|nil calibrated
--- @return boolean|nil calibrating
function Lights.calibration(item, methods)
  if item.kind ~= "light" then
    return false, nil, nil
  end
  local status = item.status["light:" .. item.id]
  local uncalibrated = false
  local flags = Select(status, "flags")
  if type(flags) == "table" then
    for _, flag in ipairs(flags) do
      uncalibrated = uncalibrated or flag == "uncalibrated"
    end
  end
  local calibrating = type(Select(status, "calibration")) == "table"
  if not (Select(methods, "Light.Calibrate") or uncalibrated or calibrating) then
    return false, nil, nil
  end
  return true, not (uncalibrated or calibrating), calibrating
end

--- What a light is and can do, as its Shelly Light is told.
--- @param item ShellyLightItem
--- @param maxFadeMs integer|nil The longest fade the device runs, when it has a limit.
--- @param minFadeMs integer The shortest fade the device takes; 0 when it changes at once.
--- @param methods table<string, boolean>|nil The device's RPC methods, once read.
--- @param fades boolean Whether the device takes a fade time.
--- @return ShellyLightInfo info
function Lights.info(item, maxFadeMs, minFadeMs, methods, fades)
  local minK, maxK = whiteRange(item)
  local calibrates, calibrated, calibrating = Lights.calibration(item, methods)
  return {
    color = SHOWS_COLOR[item.kind] == true,
    minK = minK,
    maxK = maxK,
    fades = fades,
    maxFadeMs = maxFadeMs,
    minFadeMs = minFadeMs > 0 and minFadeMs or nil,
    calibrates = calibrates,
    calibrated = calibrated,
    calibrating = calibrating,
  }
end

--- A component's status as it will be once its running change ends: Shelly reports a change's end in `transition`.
--- @param status table|nil
--- @return table|nil
local function settled(status)
  local target = Select(status, "transition", "target")
  if type(target) ~= "table" then
    return status
  end
  return TableMerge(status, target)
end

--- @param status table
--- @return integer[]|nil
local function rgbOf(status)
  local rgb = status.rgb
  if type(rgb) ~= "table" then
    return nil
  end
  local out = {}
  for i = 1, 3 do
    local c = tonumber(rgb[i])
    if not c then
      return nil
    end
    out[i] = InRange(round(c), 0, 255)
  end
  return out
end

--- Whether a part of a joined light was told on or off and the device hasn't shown it took that yet.
--- @param item ShellyLightItem
--- @param key string The part's component.
--- @return boolean
local function unanswered(item, key)
  local asked = Select(item.fading, key, "output")
  return asked ~= nil and not asked.seen and C4:GetTime() < asked.ends
end

--- Note which part of a joined light is the lit one. It is kept over a restart, since a dark light's status doesn't
--- say which it was.
--- @param item ShellyLightItem
--- @param white boolean|nil nil to forget it.
local function setWhite(item, white)
  if item.white == white then
    return
  end
  item.white = white
  local kept = persist:get(LAST_LIT_PERSIST_KEY) or {}
  kept[item.key] = white
  persist:set(LAST_LIT_PERSIST_KEY, next(kept) and kept or nil)
end

--- Where a light is now, or nil before its components have reported.
--- @param item ShellyLightItem
--- @return ShellyLightState|nil state
function Lights.state(item)
  local colorKey, whiteKey, mainKey = partsOf(item)
  if mainKey then
    local status = settled(item.status[mainKey])
    if type(status) ~= "table" or type(status.output) ~= "boolean" then
      return nil
    end
    local state = {
      on = status.output,
      brightness = tonumber(status.brightness) or 100,
    }
    local shows = item.kind
    if shows == "rgbcct" then
      -- Its status keeps both its color and its white, and says in mode which one it shows.
      shows = status.mode == "cct" and "cct" or "rgb"
    end
    if shows == "rgb" or shows == "rgbw" then
      state.rgb = rgbOf(status)
      -- Control4 drives only the color channels, so a light lit by its white channel alone shows as white
      local rgb = state.rgb
      if shows == "rgbw" and rgb and rgb[1] + rgb[2] + rgb[3] == 0 and (tonumber(status.white) or 0) > 0 then
        state.rgb = { 255, 255, 255 }
      end
    elseif shows == "cct" then
      state.ct = tointeger(status.ct)
    end
    state.power, state.energy = Metering.read(item.status[mainKey])
    return state
  end
  local color, white = settled(item.status[colorKey]), settled(item.status[whiteKey])
  if type(color) ~= "table" or type(white) ~= "table" then
    return nil
  end
  local colorOn, whiteOn = color.output == true, white.output == true
  local showsWhite = item.white ~= false
  if colorOn ~= whiteOn then
    showsWhite = whiteOn
    -- A status from before the last command is told as it is, but doesn't undo which part that command chose.
    if not unanswered(item, colorKey) and not unanswered(item, whiteKey) then
      setWhite(item, whiteOn)
    end
  end
  local part = showsWhite and white or color
  local state = {
    on = colorOn or whiteOn,
    brightness = tonumber(part.brightness) or 100,
  }
  if showsWhite then
    state.ct = tointeger(white.ct)
  else
    state.rgb = rgbOf(color)
  end
  state.power, state.energy = Metering.read(item.status[colorKey], item.status[whiteKey])
  return state
end

--- Tell a light's Shelly Light where it is, or that it can't be reached.
--- @param item ShellyLightItem
function Lights:tell(item)
  if not item.bindingId then
    return
  end
  local state = self.connected() and Lights.state(item) or nil
  if not state then
    SendToProxy(item.bindingId, Protocol.OFFLINE, {}, "NOTIFY")
    return
  end
  SendToProxy(item.bindingId, Protocol.STATE, {
    light = SerializeSafe(Lights.info(item, self.maxFadeMs, self.minFadeMs, self.methods, self.fades)),
    state = SerializeSafe(state),
  }, "NOTIFY")
end

--- The level a Shelly takes for a SET's: a whole percent, never 0 on a light left on.
--- @param brightness number|nil
--- @return integer|nil
local function levelOf(brightness)
  return brightness and InRange(round(brightness), 1, 100) or nil
end

--- The level the other part of a joined light shows, for the part about to be lit: where its status says it will
--- rest. Nil when the part to be lit is already on, which keeps its own, and when the other is fading to off.
--- @param item ShellyLightItem
--- @param lit string The component about to be lit.
--- @param other string
--- @return integer|nil
local function levelShown(item, lit, other)
  if Select(settled(item.status[lit]), "output") == true then
    return nil
  end
  local shown = tonumber(Select(settled(item.status[other]), "brightness"))
  return shown and shown > 0 and levelOf(shown) or nil
end

--- One component's call for a SET.
--- @param kind string Its component's kind.
--- @param id integer
--- @param set { brightness: number|nil, seconds: number|nil } The SET's level and time; on is its own argument.
--- @param on boolean
--- @return string method
--- @return table params
local function setCall(kind, id, set, on)
  local params = { id = id, on = on }
  if on then
    params.brightness = levelOf(set.brightness)
  end
  -- Always sent: with none the Shelly fades over its own Transition Duration (3 s by default). The light library
  -- never asks less than the device's shortest, which it is told in the light's info.
  params.transition_duration = set.seconds or 0
  return SET_METHOD[kind], params
end

--- @param rgb any
--- @return integer[]|nil
local function validRgb(rgb)
  return type(rgb) == "table" and rgbOf({ rgb = rgb }) or nil
end

--- The color, white or level of a fade still running on a component. A Shelly stops a running fade where it is when
--- a call leaves that value out. So a level sent just after a color, as Control4 sends a scene, names the color
--- again, and a color sent while a level fades names the level again.
--- @param item ShellyLightItem
--- @param key string The component.
--- @param field "rgb"|"ct"|"brightness"
--- @param on boolean Whether the call leaves it on: an off needs none of them.
--- @return integer[]|integer|nil value
local function running(item, key, field, on)
  local fade = on and Select(item.fading, key, field)
  if fade and C4:GetTime() < fade.ends then
    return fade.value
  end
  return nil
end

--- Whether two values of a field are the same: a level or a white as numbers, a color channel by channel, on or off
--- as it is.
--- @param a any
--- @param b any
--- @return boolean
local function sameValue(a, b)
  if type(a) == "boolean" or type(b) == "boolean" then
    return a == b
  end
  if type(a) == "table" and type(b) == "table" then
    return tonumber(a[1]) == tonumber(b[1]) and tonumber(a[2]) == tonumber(b[2]) and tonumber(a[3]) == tonumber(b[3])
  end
  return tonumber(a) ~= nil and tonumber(a) == tonumber(b)
end

--- Keep a value sent to a component until its fade ends.
--- @param item ShellyLightItem
--- @param key string The component.
--- @param field "rgb"|"ct"|"brightness"
--- @param value integer[]|integer|nil What was sent; nothing is kept without one.
--- @param seconds number|nil The fade's time.
local function sent(item, key, field, value, seconds)
  if value ~= nil then
    item.fading = item.fading or {}
    item.fading[key] = item.fading[key] or {}
    local had = item.fading[key][field]
    item.fading[key][field] = {
      value = value,
      ends = C4:GetTime() + (seconds or 0) * 1000 + FADE_SLACK_MS,
      seen = had ~= nil and had.seen and sameValue(had.value, value),
    }
  end
end

--- The value a call to a component carries: the one the SET names, or else the one still fading there. Either way the
--- Shelly now runs it over this call's time, so it is kept until that ends.
--- @param item ShellyLightItem
--- @param key string The component.
--- @param field "rgb"|"ct"|"brightness"
--- @param named integer[]|integer|nil What the SET names.
--- @param set ShellyLightSet
--- @param on boolean Whether the call leaves it on.
--- @return integer[]|integer|nil value
local function carried(item, key, field, named, set, on)
  local value = named
  if value == nil then
    value = running(item, key, field, on)
  end
  sent(item, key, field, value, set.seconds)
  return value
end

--- Keep whether a part of a joined light was told on or off. A part already there counts as shown at once, since the
--- device may report nothing for a call that changes nothing.
--- @param item ShellyLightItem
--- @param key string The part's component.
--- @param on boolean
--- @param seconds number|nil The fade's time.
local function sentOutput(item, key, on, seconds)
  local there = not unanswered(item, key) and Select(settled(item.status[key]), "output") == on
  sent(item, key, "output", on, seconds)
  item.fading[key].output.seen = there
end

--- Forget the value kept for a component. An off ends its level's fade, so a later on doesn't bring the level back.
--- @param item ShellyLightItem
--- @param key string The component.
--- @param field "rgb"|"ct"|"brightness"
local function endFade(item, key, field)
  if Select(item.fading, key) then
    item.fading[key][field] = nil
  end
end

--- Whether a part of a joined light is lit, as far as the driver knows: what it last sent the part, until the Shelly's
--- status has had the time to show it, and else that status. Control4 sends an on and its color a few milliseconds
--- apart, before the Shelly has said the first took.
--- @param item ShellyLightItem
--- @param key string The part's component.
--- @return boolean
local function partLit(item, key)
  local asked = Select(item.fading, key, "output")
  if asked and C4:GetTime() < asked.ends then
    return asked.value
  end
  return Select(item.status, key, "output") == true
end

--- Drop each value kept for a component once the device, having shown it was going there, heads somewhere else:
--- another hand, at the Shelly app or a wall button, moved it, and naming ours again would undo that. A status says
--- where a value is heading in its `transition`, and where it rests without one; a reading part way through a fade
--- says neither.
--- @param item ShellyLightItem
--- @param key string The component.
--- @param status table Its status.
local function heads(item, key, status)
  local kept = Select(item.fading, key)
  if not kept then
    return
  end
  local transition = status.transition
  local target = type(transition) == "table" and transition.target
  -- A light of one component with color and whites keeps both in its status, so its mode says when it left one.
  local hidden = item.kind == "rgbcct" and (settled(status).mode == "cct" and "rgb" or "ct") or nil
  for field, fade in pairs(kept) do
    local value
    if type(target) == "table" then
      value = target[field]
    elseif transition == nil then
      value = status[field]
    end
    if field ~= hidden and sameValue(fade.value, value) then
      fade.seen = true
    elseif fade.seen and (field == hidden or value ~= nil) then
      kept[field] = nil
    end
  end
end

--- The calls that put a light where a SET asks.
--- @param item ShellyLightItem
--- @param set ShellyLightSet
--- @return { method: string, params: table }[] calls
function Lights:calls(item, set)
  local on = set.on == true
  local rgb = validRgb(set.rgb)
  local ct = tointeger(set.ct)
  local minK, maxK = whiteRange(item)
  if ct and minK and maxK then
    ct = InRange(ct, minK, maxK)
  end
  local colorKey, whiteKey, mainKey = partsOf(item)
  local out = {}
  local function add(kind, extra)
    local method, params = setCall(kind, item.id, set, on)
    for k, v in pairs(extra or {}) do
      params[k] = v
    end
    out[#out + 1] = { method = method, params = params }
  end
  if mainKey then
    local extra = {}
    if on then
      extra.brightness = carried(item, mainKey, "brightness", levelOf(set.brightness), set, on)
    else
      endFade(item, mainKey, "brightness")
    end
    if item.kind == "rgbcct" then
      -- It shows a color or a white, never both, so a call names one and the other's fade is over.
      if ct then
        rgb = nil
        endFade(item, mainKey, "rgb")
      elseif rgb then
        endFade(item, mainKey, "ct")
      end
    end
    if SHOWS_COLOR[item.kind] then
      extra.rgb = carried(item, mainKey, "rgb", rgb, set, on)
      if extra.rgb and item.kind == "rgbw" then
        extra.white = 0
      end
    end
    if SHOWS_WHITES[item.kind] then
      extra.ct = carried(item, mainKey, "ct", ct, set, on)
    end
    add(item.kind, extra)
    return out
  end
  if ct then
    setWhite(item, true)
  elseif rgb then
    setWhite(item, false)
  end
  local white = item.white ~= false
  local lit, other, otherKind = white and whiteKey or colorKey, white and colorKey or whiteKey, white and "rgb" or "cct"
  local level
  if on then
    -- A dark part is lit at the level the light shows on its other part, not at the one the dark part last had.
    level = levelOf(set.brightness)
      or running(item, lit, "brightness", on)
      or running(item, other, "brightness", on)
      or levelShown(item, lit, other)
    level = carried(item, lit, "brightness", level, set, on)
  else
    endFade(item, lit, "brightness")
  end
  -- The part going dark keeps no level for its next on.
  endFade(item, other, "brightness")
  if white then
    add("cct", { ct = carried(item, whiteKey, "ct", ct, set, on), brightness = level })
  else
    add("rgb", { rgb = carried(item, colorKey, "rgb", rgb, set, on), brightness = level })
  end
  -- Only one part is lit at a time.
  if partLit(item, other) then
    local _, params = setCall(otherKind, item.id, { seconds = set.seconds }, false)
    out[#out + 1] = { method = SET_METHOD[otherKind], params = params }
    sentOutput(item, other, false, set.seconds)
  end
  sentOutput(item, lit, on, set.seconds)
  return out
end

--- Put a light where its Shelly Light asks. Nothing is sent while the device is not connected; a refused call tells
--- the Shelly Light where the light still is.
--- @param item ShellyLightItem
--- @param set ShellyLightSet|nil
function Lights:set(item, set)
  if type(set) ~= "table" or type(set.on) ~= "boolean" then
    log:warn("%s: a light command without on or off is dropped", item.name)
    return
  end
  if not self.connected() then
    log:warn("%s: not changing the light, the Shelly is not connected", item.name)
    self:tell(item)
    return
  end
  for _, c in ipairs(self:calls(item, set)) do
    self.call(c.method, c.params):next(nil, function(err)
      log:warn("%s: the Shelly refused %s: %s", item.name, c.method, tostring(err and err.message))
      item.fading = nil
      self:tell(item)
      return nil
    end)
  end
end

--- Have a dimmer learn its load. The device dims through its range, and reports the result in its status.
--- @param item ShellyLightItem
function Lights:calibrate(item)
  if not Lights.calibration(item, self.methods) then
    log:warn("%s: not calibrating, the Shelly can't calibrate this light", item.name)
    return
  end
  if not self.connected() then
    log:warn("%s: not calibrating, the Shelly is not connected", item.name)
    return
  end
  log:print("%s: calibrating; the light dims through its range to learn its load", item.name)
  self.call("Light.Calibrate", { id = item.id }):next(nil, function(err)
    log:warn("%s: the Shelly refused to calibrate: %s", item.name, tostring(err and err.message))
    return nil
  end)
end

--- Read the device's method list once per connection, when it has a dimmer, then tell the lights what it shows.
function Lights:_readMethods()
  if self.methods or self.reading then
    return
  end
  local dims = false
  for _, item in pairs(self.items) do
    dims = dims or item.kind == "light"
  end
  if not dims then
    return
  end
  self.reading = true
  local generation = self.generation
  self.call("Shelly.ListMethods", {}):next(function(result)
    if generation ~= self.generation then
      return
    end
    local methods = {}
    local list = Select(result, "methods")
    for _, method in ipairs(type(list) == "table" and list or {}) do
      methods[method] = true
    end
    self.reading, self.methods = false, methods
    for _, item in pairs(self.items) do
      self:tell(item)
    end
  end, function(err)
    if generation ~= self.generation then
      return nil
    end
    log:info("The Shelly did not list its methods: %s", tostring(err and err.message))
    -- A device without the method has no list to read again; any other failure is read again at the next sync.
    self.reading = false
    if Select(err, "code") == NO_SUCH_METHOD then
      self.methods = {}
    end
    return nil
  end)
end

--- While a dimmer calibrates, read its status again now and then: the device may drop the progress from its status
--- without a report that says so, and a merged report would keep it.
--- @param item ShellyLightItem
function Lights:_watch(item)
  local key = "light:" .. item.id
  if item.watching or item.kind ~= "light" or type(Select(item.status, key, "calibration")) ~= "table" then
    return
  end
  item.watching = true
  SetTimer(CALIBRATION_TIMER .. item.id, CALIBRATION_READ_MS, function()
    item.watching = false
    if self.items[key] ~= item or not self.connected() then
      return
    end
    local generation = self.generation
    self.call("Light.GetStatus", { id = item.id }):next(function(status)
      if generation == self.generation and self.items[key] == item and type(status) == "table" then
        self.replace(key, status)
      end
    end, function(err)
      log:debug("%s: the Shelly did not report the calibration: %s", item.name, tostring(err and err.message))
      if generation == self.generation then
        self:_watch(item)
      end
      return nil
    end)
  end)
end

--- Add or rename a light's connection, and take its Shelly Light's messages.
--- @param key string
--- @param kind ShellyLightKind
--- @param id integer
--- @param name string
--- @return ShellyLightItem|nil
function Lights:_add(key, kind, id, name)
  local binding = bindings:getOrAddDynamicBinding(Lights.BINDINGS_NAMESPACE, key, "PROXY", true, name, Protocol.CLASS)
  if not binding then
    log:warn("%s: could not add its light connection", name)
    return nil
  end
  local item = self.items[key]
    or { key = key, config = {}, status = {}, white = Select(persist:get(LAST_LIT_PERSIST_KEY), key) }
  item.kind, item.id, item.name, item.bindingId = kind, id, name, binding.bindingId
  self.items[key] = item
  for _, part in ipairs(componentKeys(item)) do
    self.parts[part] = item
  end

  RFP[binding.bindingId] = function(_, command, params)
    log:trace("%s: %s", item.name, command)
    if command == Protocol.SET then
      self:set(item, DeserializeSafe(Select(params, "body")))
    elseif command == Protocol.REFRESH then
      self:tell(item)
    elseif command == Protocol.CALIBRATE then
      self:calibrate(item)
    end
  end
  OBC[binding.bindingId] = function(_, _, bound)
    if toboolean(bound) then
      self:tell(item)
    end
  end
  return item
end

--- @param key string
--- @return ShellyLightKind|nil kind
--- @return integer|nil id
local function keyKind(key)
  local kind, id = parseKey(key, KEY_KINDS)
  return kind and KEY_KINDS[kind], id
end

--- The lights' components whose own buttons drive them on the device: an input mode other than detached.
--- @return { key: string, mode: string }[] attached
function Lights:attached()
  local list = {}
  for part, item in pairs(self.parts) do
    local mode = Select(item.config, part, "in_mode")
    if type(mode) == "string" and mode ~= Lights.DETACHED then
      list[#list + 1] = { key = part, mode = mode }
    end
  end
  table.sort(list, function(a, b)
    return a.key < b.key
  end)
  return list
end

--- The components the driver detached that are still detached, with the input mode each had before.
--- @return { key: string, mode: string }[] detached
function Lights:detachedByDriver()
  local list = {}
  for part, mode in pairs(persist:get(INPUT_MODES_PERSIST_KEY) or {}) do
    local item = self.parts[part]
    if item and Select(item.config, part, "in_mode") == Lights.DETACHED then
      list[#list + 1] = { key = part, mode = mode }
    end
  end
  table.sort(list, function(a, b)
    return a.key < b.key
  end)
  return list
end

--- Forget what is kept of the Shelly, as when the driver is pointed at another one: the input modes to put back, and
--- which part of a joined light was last lit.
function Lights:forget()
  persist:delete(INPUT_MODES_PERSIST_KEY)
  persist:delete(LAST_LIT_PERSIST_KEY)
  for _, item in pairs(self.items) do
    item.white = nil
  end
end

--- Set a component's input mode.
--- @param part string
--- @param mode string
--- @return Deferred
function Lights:_setInputMode(part, mode)
  local kind, id = split(part)
  return self.call(SET_CONFIG_METHOD[kind], { id = id, config = { in_mode = mode } })
end

--- Detach each light's buttons, keeping the mode each had so it can be put back.
function Lights:detach()
  for _, found in ipairs(self:attached()) do
    self:_setInputMode(found.key, Lights.DETACHED):next(function()
      local kept = persist:get(INPUT_MODES_PERSIST_KEY) or {}
      kept[found.key] = found.mode
      persist:set(INPUT_MODES_PERSIST_KEY, kept)
      log:print("Detached the buttons of %s, which was in %s mode", found.key, found.mode)
    end, function(err)
      log:warn("Could not detach the buttons of %s: %s", found.key, tostring(Select(err, "message") or err))
    end)
  end
end

--- Put back the input mode of each light the driver detached.
function Lights:reattach()
  for _, found in ipairs(self:detachedByDriver()) do
    self:_setInputMode(found.key, found.mode):next(function()
      local kept = persist:get(INPUT_MODES_PERSIST_KEY) or {}
      kept[found.key] = nil
      persist:set(INPUT_MODES_PERSIST_KEY, next(kept) and kept or nil)
      log:print("Gave the buttons of %s back their %s mode", found.key, found.mode)
    end, function(err)
      log:warn("Could not give back the buttons of %s: %s", found.key, tostring(Select(err, "message") or err))
    end)
  end
end

--- Take Shelly Lights' messages on the connections saved from before, until the device is reached.
function Lights:restore()
  for key, binding in pairs(bindings:getDynamicBindings(Lights.BINDINGS_NAMESPACE)) do
    local kind, id = keyKind(key)
    if kind and id and not self.items[key] and binding.displayName then
      self:_add(key, kind, id, binding.displayName)
    end
  end
end

--- The lights a device's components make, numbered from 1 in kind order.
--- @param config table<string, table>
--- @return { key: string, kind: ShellyLightKind, id: integer, name: string|nil }[] found
function Lights.found(config)
  local list = {}
  local seen = {}
  for key, cfg in pairs(config or {}) do
    local kind = split(key)
    if kind and type(cfg) == "table" then
      seen[key] = cfg
    end
  end
  for key, cfg in pairs(seen) do
    local kind, id = split(key)
    if kind == "rgb" and seen["cct:" .. id] then
      local name = ownName(cfg.name) or ownName(Select(seen, "cct:" .. id, "name"))
      list[#list + 1] = { key = "rgbcct:" .. id, kind = "joined", id = id, name = name }
    elseif not (kind == "cct" and seen["rgb:" .. id]) then
      list[#list + 1] =
        { key = kind == "rgbcct" and "native:" .. id or key, kind = kind, id = id, name = ownName(cfg.name) }
    end
  end
  table.sort(list, function(a, b)
    if a.kind ~= b.kind then
      return KIND_ORDER[a.kind] < KIND_ORDER[b.kind]
    end
    return a.id < b.id
  end)
  for i, found in ipairs(list) do
    found.name = found.name or ("Light " .. i)
  end
  return list
end

--- Match the lights to the device's components, then tell each Shelly Light where its light is.
--- @param config table<string, table> Shelly.GetConfig's result.
--- @param status table<string, table> The device's status by component key.
--- @return string[]|nil gone The keys of the lights whose connection went, taking its Composer binding with it; nil
--- when none did.
function Lights:sync(config, status)
  local present, gone = {}, nil
  self.parts = {}
  for _, found in ipairs(Lights.found(config)) do
    local item = self:_add(found.key, found.kind, found.id, found.name)
    if item then
      present[found.key] = true
      item.config, item.status = {}, {}
      for _, part in ipairs(componentKeys(item)) do
        item.config[part] = Select(config, part)
        item.status[part] = Select(status, part)
      end
    end
  end
  for key, _ in pairs(bindings:getDynamicBindings(Lights.BINDINGS_NAMESPACE)) do
    if not present[key] then
      local item = self.items[key]
      if item and item.bindingId then
        SendToProxy(item.bindingId, Protocol.OFFLINE, {}, "NOTIFY")
      end
      log:info("The Shelly no longer has %s; removing its light connection", key)
      bindings:retireBinding(Lights.BINDINGS_NAMESPACE, key)
      if item then
        setWhite(item, nil)
      end
      self.items[key] = nil
      gone = gone or {}
      gone[#gone + 1] = key
    end
  end
  for _, item in pairs(self.items) do
    self:tell(item)
    self:_watch(item)
  end
  self:_forgetReattached()
  self:_readMethods()
  if gone then
    table.sort(gone)
  end
  return gone
end

--- Forget the kept mode of a light set to another mode since it was detached, as in the Shelly app.
function Lights:_forgetReattached()
  local kept = persist:get(INPUT_MODES_PERSIST_KEY)
  if not kept then
    return
  end
  local stale = false
  for part in pairs(kept) do
    local item = self.parts[part]
    local now = item and Select(item.config, part, "in_mode")
    if type(now) == "string" and now ~= Lights.DETACHED then
      kept[part] = nil
      stale = true
    end
  end
  if stale then
    persist:set(INPUT_MODES_PERSIST_KEY, next(kept) and kept or nil)
  end
end

--- Tell a light's Shelly Light about a component's new status, when it is one of its parts.
--- @param key string
--- @param status table|nil The component's whole status.
function Lights:changed(key, status)
  local item = self.parts[key]
  if item and type(status) == "table" then
    item.status[key] = status
    heads(item, key, status)
    self:tell(item)
    self:_watch(item)
  end
end

--- The device can't be reached: tell every Shelly Light.
function Lights:lost()
  -- Firmware may change while it is away.
  self.methods, self.reading = nil, false
  self.generation = self.generation + 1
  for _, item in pairs(self.items) do
    if item.watching then
      CancelTimer(CALIBRATION_TIMER .. item.id)
      item.watching = false
    end
    -- What the light does while it can't be reached isn't known, so nothing kept is named again.
    item.fading = nil
    if item.bindingId then
      SendToProxy(item.bindingId, Protocol.OFFLINE, {}, "NOTIFY")
    end
  end
end

--- The lights' keys in one string, which changes when the device's set of lights does.
--- @return string signature
function Lights:signature()
  local keys = TableKeys(self.items)
  table.sort(keys)
  return table.concat(keys, ",")
end

--- A Shelly Light for each light, named after this driver and the light.
--- @param itemName string This driver's name in the project.
--- @return CompanionNeed[] needs
function Lights:needs(itemName)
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

return Lights
