--- A Gen1 Shelly speaks HTTP, not RPC. This turns what a Gen1 device reports into the Gen2 shapes the rest of the driver
--- reads (switch:N, cover:0, light:N, rgbw:0, cct:0, input:N, temperature:0, humidity:0, flood:0, illuminance:0,
--- devicepower:0, smoke:0, wifi, sys), and the Gen2 calls the driver makes into Gen1 requests. A door or window
--- contact reads as window:0 and a motion sensor as motion:0, which Gen2 has no component for. An energy meter's
--- channels read as em1:N and em1data:N, and a 3EM's as the three-phase em:0 and emdata:0; add-on sensors as
--- temperature:100, humidity:100 and voltmeter:100 on, as Gen2's Add-on gives them; and a gas sensor and its valve as
--- gas:0 and valve:0.
---
--- A Gen1 device has no button events: each input counts its presses and keeps the last one's kind (S, L, SS, SSS, and
--- on an i3 SL and LS). A change in the count is turned into the events a Gen2 input sends.
---
--- A battery device sleeps and answers nothing while it does. It wakes on a change and calls its action URLs, the
--- report URL with its readings added to the query, before it sleeps again.

require("lib.utils")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.url")

local version = require("version")

local Gen1 = {}

--- The Gen1 models this driver connects to, by the type /shelly gives, with the app name a Gen2 device would give.
Gen1.MODELS = {
  ["SHSW-1"] = "Shelly1",
  ["SHSW-PM"] = "Shelly1PM",
  ["SHSW-21"] = "Shelly2",
  ["SHSW-25"] = "Shelly25",
  ["SHSW-44"] = "Shelly4Pro",
  ["SHSW-L"] = "Shelly1L",
  ["SHDM-1"] = "ShellyDimmer",
  ["SHDM-2"] = "ShellyDimmer2",
  ["SHPLG-1"] = "ShellyPlug",
  ["SHPLG2-1"] = "ShellyPlugE",
  ["SHPLG-S"] = "ShellyPlugS",
  ["SHPLG-U1"] = "ShellyPlugUS",
  ["SHIX3-1"] = "ShellyI3",
  ["SHUNI-1"] = "ShellyUNI",
  ["SHEM"] = "ShellyEM",
  ["SHEM-3"] = "Shelly3EM",
  ["SHAIR-1"] = "ShellyAir",
  ["SHGS-1"] = "ShellyGas",
  ["SHRGBWW-01"] = "ShellyRGBW",
  ["SHRGBW2"] = "ShellyRGBW2",
  ["SHBLB-1"] = "ShellyBulb",
  ["SHCB-1"] = "ShellyColorBulb",
  ["SHBDUO-1"] = "ShellyBulbDuo",
  ["SHBVIN-1"] = "ShellyVintage",
  ["SHVIN-1"] = "ShellyVintage",
  ["SHHT-1"] = "ShellyHT",
  ["SHWT-1"] = "ShellyFlood",
  ["SHSM-01"] = "ShellySmoke",
  ["SHSEN-1"] = "ShellySense",
  ["SHDW-1"] = "ShellyDoorWindow",
  ["SHDW-2"] = "ShellyDoorWindow2",
  ["SHBTN-1"] = "ShellyButton1",
  ["SHBTN-2"] = "ShellyButton1",
  ["SHMOS-01"] = "ShellyMotion",
  ["SHMOS-02"] = "ShellyMotion2",
  ["SHTRV-01"] = "ShellyTRV",
}

--- The host name prefixes of the same models, as mDNS shows them before the device is asked, each with the type of the
--- model that carries it. One prefix serves both Vintage types and both Button1 types.
Gen1.PREFIXES = {
  shelly1 = "SHSW-1",
  shelly1pm = "SHSW-PM",
  shellyswitch = "SHSW-21",
  shellyswitch25 = "SHSW-25",
  shelly4pro = "SHSW-44",
  shelly1l = "SHSW-L",
  shellydimmer = "SHDM-1",
  shellydimmer2 = "SHDM-2",
  shellyplug = "SHPLG-1",
  ["shellyplug-e"] = "SHPLG2-1",
  ["shellyplug-s"] = "SHPLG-S",
  ["shellyplug-u1"] = "SHPLG-U1",
  shellyix3 = "SHIX3-1",
  shellyuni = "SHUNI-1",
  shellyem = "SHEM",
  shellyem3 = "SHEM-3",
  shellyair = "SHAIR-1",
  shellygas = "SHGS-1",
  shellyrgbw = "SHRGBWW-01",
  shellyrgbw2 = "SHRGBW2",
  shellybulb = "SHBLB-1",
  shellycolorbulb = "SHCB-1",
  shellybulbduo = "SHBDUO-1",
  shellyvintage = "SHVIN-1",
  shellyht = "SHHT-1",
  shellyflood = "SHWT-1",
  shellysmoke = "SHSM-01",
  shellysense = "SHSEN-1",
  shellydw = "SHDW-1",
  shellydw2 = "SHDW-2",
  shellybutton1 = "SHBTN-1",
  shellymotionsensor = "SHMOS-01",
  shellymotion2 = "SHMOS-02",
  shellytrv = "SHTRV-01",
}

--- Models whose one input is a push button with no setting for it.
local BUTTON_MODELS = { ["SHBTN-1"] = true, ["SHBTN-2"] = true }

--- Models whose buttons also tell a short press then a long one, and a long then a short.
local COMBO_MODELS = { ["SHIX3-1"] = true }

--- How each model's lights read and are set, by mode where it has modes: the Gen2 kind they read as, the path that
--- sets them, and the whites a tunable white takes in Kelvin. A model not here has dimmed lights at /light/N.
local BULB = {
  color = { kind = "rgbw", path = "/light/", single = true, mode = "color" },
  white = { kind = "cct", path = "/light/", range = { 3000, 6500 }, single = true, mode = "white" },
}
local LIGHTS = {
  SHRGBW2 = {
    color = { kind = "rgbw", path = "/color/", single = true },
    white = { kind = "light", path = "/white/" },
  },
  ["SHRGBWW-01"] = {
    color = { kind = "rgbw", path = "/light/", single = true },
    white = { kind = "light", path = "/light/" },
  },
  ["SHCB-1"] = BULB,
  ["SHBLB-1"] = BULB,
  ["SHBDUO-1"] = { kind = "cct", path = "/light/", range = { 2700, 6500 } },
}
local DIMMED = { kind = "light", path = "/light/" }

--- The dimmers that learn their load by a calibration the device runs itself, and say in /status whether they have
--- and whether one runs.
local CALIBRATES = { ["SHDM-2"] = true }

--- The modes of models whose /settings may not list them.
local MODES = {
  ["SHSW-21"] = { "relay", "roller" },
  ["SHSW-25"] = { "relay", "roller" },
  SHRGBW2 = { "color", "white" },
  ["SHRGBWW-01"] = { "color", "white" },
  ["SHCB-1"] = { "color", "white" },
  ["SHBLB-1"] = { "color", "white" },
}

--- Models whose lights take no fade time, so are sent none.
local NO_TRANSITION = { ["SHBLB-1"] = true, ["SHRGBWW-01"] = true, ["SHBVIN-1"] = true }

--- Whether a Gen1 model's lights take a fade time; those of any other model do.
--- @param model any The type /shelly gives, as SHBVIN-1.
--- @return boolean
function Gen1.fades(model)
  return not NO_TRANSITION[model]
end

--- Models whose relay takes only on and off, not toggle.
local ON_OFF_RELAYS = { SHEM = true, ["SHEM-3"] = true }

--- How a device's lights read and are set in its current mode.
--- @param shelly table|nil /shelly
--- @param settings table|nil /settings
--- @return { kind: string, path: string, range: integer[]|nil, single: boolean|nil, mode: string|nil }
local function lightsOf(shelly, settings)
  local entry = LIGHTS[Select(shelly, "type")]
  if not entry then
    return DIMMED
  end
  if entry.kind then
    return entry
  end
  return entry[Select(settings, "mode")] or DIMMED
end

--- The firmware that has /settings/actions, where action URLs are set.
Gen1.ACTIONS_FIRMWARE = "1.8.0"

--- Input kinds that are push buttons; any other is a switch.
local BUTTON_TYPES = {
  momentary = true,
  momentary_on_release = true,
  one_button = true,
  dual_button = true,
  action = true,
  dual_momentary = true,
  dual_momentary_on_release = true,
  dual_action = true,
}

--- The press kind each push action reports.
local PUSH_ACTIONS = {
  shortpush_url = "S",
  double_shortpush_url = "SS",
  triple_shortpush_url = "SSS",
  longpush_url = "L",
  shortpush_longpush_url = "SL",
  longpush_shortpush_url = "LS",
}

--- The state each sensor action reports, by component and field.
local STATE_ACTIONS = {
  flood_detected_url = { "flood:0", "alarm", true },
  flood_gone_url = { "flood:0", "alarm", false },
  open_url = { "window:0", "open", true },
  close_url = { "window:0", "open", false },
  motion_on = { "motion:0", "motion", true },
  motion_off = { "motion:0", "motion", false },
  alarm_off_url = { "gas:0", "alarm_state", "none" },
  alarm_mild_url = { "gas:0", "alarm_state", "mild" },
  alarm_heavy_url = { "gas:0", "alarm_state", "heavy" },
  fire_detected_url = { "smoke:0", "alarm", true },
  fire_gone_url = { "smoke:0", "alarm", false },
}

--- The actions a sleeping device reports on, which the driver sets.
Gen1.REPORT_ACTIONS = { report_url = true }
for name in pairs(PUSH_ACTIONS) do
  Gen1.REPORT_ACTIONS[name] = true
end
for name in pairs(STATE_ACTIONS) do
  Gen1.REPORT_ACTIONS[name] = true
end

--- The Gen2 events each Gen1 press kind stands for.
local PRESS_EVENTS = {
  S = { "btn_down", "btn_up" },
  L = { "btn_down", "long_push", "btn_up" },
  SS = { "double_push" },
  SSS = { "triple_push" },
  SL = { "short_long_push" },
  LS = { "long_short_push" },
}

--- Whether a Gen1 device's type is one this driver connects to.
--- @param model any The type /shelly gives, as SHSW-25.
--- @return boolean
function Gen1.supported(model)
  return Gen1.MODELS[model] ~= nil
end

--- The app name of a Gen1 device found by mDNS, by its host name.
--- @param id any The name mDNS gave, as shellyswitch25-02000000B001.
--- @return string|nil app As Shelly25; nil for a model this driver doesn't connect to.
function Gen1.appOfId(id)
  local prefix = tostring(id or ""):lower():match("^(.-)%-%x+$")
  return prefix ~= nil and Gen1.MODELS[Gen1.PREFIXES[prefix]] or nil
end

--- Whether a device found by mDNS is a Gen1 model this driver connects to, by its host name.
--- @param id any The name mDNS gave, as shellyswitch25-02000000B001.
--- @return boolean
function Gen1.supportedId(id)
  return Gen1.appOfId(id) ~= nil
end

--- The version in a Gen1 firmware id, as 1.14.0 from 20230913-112003/v1.14.0-gcb84623.
--- @param fw any
--- @return string|nil
function Gen1.version(fw)
  if type(fw) ~= "string" then
    return nil
  end
  local v = fw:match("/v?(%d[%w%.%-]*)") or fw:match("^v?(%d+%.%d[%w%.%-]*)$")
  return v and (v:gsub("%-g%x+$", "")) or nil
end

--- Whether a version is at least another.
--- @param have string|nil
--- @param least string
--- @return boolean
function Gen1.atLeast(have, least)
  if type(have) ~= "string" then
    return false
  end
  local a, b = version(have), version(least)
  return a ~= nil and b ~= nil and a >= b
end

--- @param value any
--- @return table
local function list(value)
  return type(value) == "table" and value or {}
end

--- Whether a device sleeps between reports, so answers only while awake.
--- @param settings table|nil /settings
--- @return boolean
function Gen1.sleeps(settings)
  return Select(settings, "device", "sleep_mode") == true
end

--- How long a sleeping device sleeps at most, in seconds.
--- @param settings table|nil
--- @return integer|nil
local function wakeupPeriod(settings)
  local period = tonumber(Select(settings, "sleep_mode", "period"))
  if not period then
    return nil
  end
  return math.floor(period * (Select(settings, "sleep_mode", "unit") == "m" and 60 or 3600))
end

--- @param settings table
--- @return boolean
local function rollerMode(settings)
  return settings.mode == "roller"
end

--- @class ShellyFirmwareOffer
--- @field version string

--- @class ShellyFirmwareOffers The firmware a device offers, each only when offered.
--- @field stable ShellyFirmwareOffer|nil
--- @field beta ShellyFirmwareOffer|nil

--- What a Gen1 device's firmware offers, as Gen2's available_updates.
--- @param update table|nil The update part of /status or /ota.
--- @return ShellyFirmwareOffers available
function Gen1.updates(update)
  local out = {}
  if type(update) ~= "table" then
    return out
  end
  local current = Gen1.version(update.old_version)
  local stable = Gen1.version(update.new_version)
  if update.has_update == true and stable and stable ~= current then
    out.stable = { version = stable }
  end
  local beta = Gen1.version(update.beta_version)
  if beta and beta ~= current and beta ~= stable then
    out.beta = { version = beta }
  end
  return out
end

--- The mode a light-mode device's reading shows its lights in, when that isn't the mode its settings say: the device
--- changed mode without the driver, or hasn't restarted into the one it was given. Nil when they agree.
--- @param shelly table|nil /shelly
--- @param settings table|nil /settings
--- @param status table|nil /status
--- @return string|nil mode
function Gen1.otherMode(shelly, settings, status)
  if not MODES[Select(shelly, "type")] then
    return nil
  end
  local said, shown = Select(settings, "mode"), Select(status, "lights", 1, "mode")
  if type(said) == "string" and type(shown) == "string" and said ~= shown then
    return shown
  end
  return nil
end

--- A reading without its lights, for one taken in another mode than the settings', whose lights can't be read.
--- @param status table /status
--- @return table
function Gen1.withoutLights(status)
  local out = {}
  for k, v in pairs(list(status)) do
    if k ~= "lights" and k ~= "meters" then
      out[k] = v
    end
  end
  return out
end

--- The modes a device can be put in, its current one first; empty for a device without modes.
--- @param shelly table
--- @param settings table
--- @return string[]
local function modesOf(shelly, settings)
  local mode = Select(settings, "mode")
  if type(mode) ~= "string" then
    return {}
  end
  local out = { mode }
  local others = list(Select(settings, "alt_modes"))
  if #others == 0 then
    others = MODES[Select(shelly, "type")] or {}
  end
  for _, other in ipairs(others) do
    if tostring(other) ~= mode then
      out[#out + 1] = tostring(other)
    end
  end
  return out
end

--- The device's identity, as Shelly.GetDeviceInfo gives it.
--- @param shelly table /shelly
--- @param settings table /settings
--- @return table info
function Gen1.info(shelly, settings)
  shelly, settings = list(shelly), list(settings)
  local info = {
    id = Select(settings, "device", "hostname"),
    mac = shelly.mac,
    model = shelly.type,
    gen = 1,
    app = Gen1.MODELS[shelly.type] or shelly.type,
    ver = Gen1.version(shelly.fw or settings.fw),
    fw_id = shelly.fw,
    auth_en = shelly.auth == true,
    name = type(settings.name) == "string" and settings.name or nil,
  }
  -- Only a device with more than one mode has a profile, as on Gen2.
  if #modesOf(shelly, settings) > 1 then
    info.profile = settings.mode
  end
  return info
end

--- @param name any
--- @return string|nil
local function ownName(name)
  return type(name) == "string" and name:match("%S") and name or nil
end

--- The kind of input n (from 1): a button or a switch, from the setting of whatever it drives.
--- @param settings table
--- @param n integer
--- @param shelly table|nil
--- @return string
local function inputType(settings, n, shelly)
  if BUTTON_MODELS[Select(shelly, "type")] then
    return "button"
  end
  local kind = Select(settings, "inputs", n, "btn_type")
  if kind == nil then
    -- A 1L keeps both its inputs' kinds on its one relay.
    kind = Select(settings, "relays", 1, "btn" .. n .. "_type")
  end
  if kind == nil and rollerMode(settings) then
    kind = Select(settings, "rollers", 1, "button_type")
  end
  if kind == nil then
    kind = Select(settings, "lights", 1, "btn_type")
  end
  if kind == nil then
    kind = Select(settings, "relays", n, "btn_type")
  end
  return BUTTON_TYPES[kind] and "button" or "switch"
end

--- The device's components and their settings, as Shelly.GetConfig gives them.
--- @param settings table /settings
--- @param status table /status, which tells how many inputs there are
--- @param shelly table|nil /shelly, which tells what kind of lights there are
--- @return table<string, table> config
function Gen1.config(settings, status, shelly)
  settings, status = list(settings), list(status)
  local lights = lightsOf(shelly, settings)
  local config = { sys = { device = { name = ownName(settings.name) } } }
  if Gen1.sleeps(settings) then
    -- As a Gen2 battery device gives it, which tells the driver the device sleeps.
    config.sys.wakeup_period = wakeupPeriod(settings) or 0
  end
  for key, value in pairs(Gen1.sensors(status, settings, shelly)) do
    config[key] = { id = value.id or 0 }
  end
  for key, value in pairs(Gen1.meters(status, shelly)) do
    config[key] = { id = value.id }
  end
  if rollerMode(settings) then
    for i, _ in ipairs(list(settings.rollers)) do
      config["cover:" .. (i - 1)] = { id = i - 1 }
    end
  else
    for i, relay in ipairs(list(settings.relays)) do
      config["switch:" .. (i - 1)] = { id = i - 1, name = ownName(Select(relay, "name")) }
    end
  end
  for i, light in ipairs(list(settings.lights)) do
    if lights.single and i > 1 then
      break
    end
    config[lights.kind .. ":" .. (i - 1)] =
      { id = i - 1, name = ownName(Select(light, "name")), ct_range = lights.range }
  end
  if Gen1.trv(status) then
    config["trv:0"] = { id = 0 }
  end
  for i, input in ipairs(list(status.inputs)) do
    if type(input) == "table" then
      local kind = inputType(settings, i, shelly)
      config["input:" .. (i - 1)] = {
        id = i - 1,
        name = ownName(Select(settings, "inputs", i, "name")),
        type = kind,
        combos = kind == "button" and COMBO_MODELS[Select(shelly, "type")] or nil,
      }
    end
  end
  return config
end

--- The power a channel's meter reads, when the device measures it.
--- @param status table
--- @param shelly table
--- @param i integer From 1.
--- @return number|nil watts
--- @return number|nil wh
--- @return boolean has Whether the channel has a meter, though it may say its reading isn't valid.
local function metered(status, shelly, i)
  local count = tonumber(shelly.num_meters) or #list(status.meters)
  local meter = Select(status, "meters", i)
  if i > count or type(meter) ~= "table" then
    return nil, nil, false
  end
  if meter.is_valid == false then
    return nil, nil, true
  end
  local total = tonumber(meter.total)
  -- Gen1 counts watt-minutes.
  return tonumber(meter.power), total and total / 60 or nil, true
end

--- The energy a roller's motor has used. One output runs it up and the other down, so a device with a meter on each
--- counts a part of it on both.
--- @param status table
--- @return number|nil wh Nil while any of the meters can't be read, as the rest alone would be a drop.
local function rollerEnergy(status)
  local sum = nil
  for _, meter in ipairs(list(status.meters)) do
    local total = Select(meter, "is_valid") ~= false and tonumber(Select(meter, "total")) or nil
    if not total then
      return nil
    end
    -- Gen1 counts watt-minutes.
    sum = (sum or 0) + total / 60
  end
  return sum
end

--- The driver's last command to a roller.
--- @class ShellyRollerSent
--- @field pos integer|nil The level it was sent to; nil for any other command.
--- @field reads integer|nil The readings of /status sent by the time the device answered; nil until it has.

--- A roller's reading with where it is told from where it goes. One sent to a level gives that level as current_pos
--- from the start of the move until it stops, and one opened or closed goes on giving its last position. One that turns
--- gives where it turned, unless it was sent to a level. An app that sends it the other way to a level can't be told
--- from a wall switch that turned it there.
--- @param roller table The roller's part of /status, or /roller/<id>.
--- @param before table|nil The reading before, as this gave it; nil for the first of a connection.
--- @param sent ShellyRollerSent|nil The driver's last command to it, while a reading may still show it.
--- @return table roller The same, with target_pos while it goes to a level, current_pos where it was last known to be,
---   and given_pos, the current_pos the roller gave.
function Gen1.roller(roller, before, sent)
  local pos, was = tonumber(Select(roller, "current_pos")), tonumber(Select(before, "current_pos"))
  local state = Select(roller, "state")
  if state ~= "open" and state ~= "close" or roller.positioning ~= true or roller.calibrating == true then
    return roller
  elseif not pos or not was then
    return roller
  end
  local turned = before.state ~= state and (before.state == "open" or before.state == "close")
  local target
  if sent and sent.pos == pos then
    target = pos
  elseif turned then
    return roller
  elseif pos ~= (tonumber(before.given_pos) or was) then
    target = pos
  elseif not sent or sent.pos then
    target = before.target_pos
  end
  return TableMerge(roller, { current_pos = was, target_pos = target, given_pos = pos })
end

--- A roller's state, as a Gen2 cover's: moving says which way, and stopped says where when it knows.
--- @param roller table
--- @param id integer|nil
--- @param wh number|nil The energy its motor has used, which the roller's own part doesn't give.
--- @return table cover
function Gen1.cover(roller, id, wh)
  roller = list(roller)
  local positioning = roller.positioning == true
  local pos = tonumber(roller.current_pos)
  local state
  if roller.calibrating == true then
    state = "calibrating"
  elseif roller.state == "open" then
    state = "opening"
  elseif roller.state == "close" then
    state = "closing"
  elseif positioning and pos == 100 then
    state = "open"
  elseif positioning and pos == 0 then
    state = "closed"
  else
    state = "stopped"
  end
  return {
    id = id or 0,
    state = state,
    pos_control = positioning,
    current_pos = positioning and pos or nil,
    target_pos = positioning and tonumber(roller.target_pos) or nil,
    -- One that isn't calibrated says it stopped the same way at an end and part way.
    ends_unknown = not positioning or nil,
    apower = tonumber(roller.power),
    aenergy = wh and { total = wh } or nil,
    last_direction = roller.last_direction,
  }
end

--- A temperature in both scales, from one in the scale given.
--- @param value any
--- @param unit any C or F; C when not given.
--- @return table|nil { tC, tF }
local function temperature(value, unit)
  local n = tofinite(tonumber(value))
  if not n then
    return nil
  end
  if unit == "F" then
    return { tC = (n - 32) * 5 / 9, tF = n }
  end
  return { tC = n, tF = n * 9 / 5 + 32 }
end

--- A sensor part's status, or one that says it can't read when the device says the sensor failed or gives no value.
--- A failed sensor still gives its part, with null values, so it keeps its component and its connection.
--- @param part table
--- @param entry table|nil nil when the part has no value.
--- @return table
local function checked(part, entry)
  if part.is_valid == false or not entry then
    return { id = 0, errors = { "not valid" } }
  end
  entry.id = 0
  return entry
end

--- An add-on sensor reports 999 when it can't read.
--- @param value any
--- @return number|nil
local function addOnReading(value)
  local n = tofinite(tonumber(value))
  return n ~= 999 and n or nil
end

--- The add-on readings in /status (each a table keyed "0", "1", ...), by the Gen2 kind they read as and the field
--- that holds their value. Gen2 numbers add-on components from 100.
--- @param readings any
--- @param kind string
--- @param read fun(entry: table): table|nil
--- @param out table<string, table>
local function addOns(readings, kind, read, out)
  for index, entry in pairs(list(readings)) do
    local n = tointeger(index)
    if n and n >= 0 and type(entry) == "table" then
      local value = read(entry)
      local id = 100 + n
      out[kind .. ":" .. id] = value or { errors = { "not valid" } }
      out[kind .. ":" .. id].id = id
    end
  end
end

--- A gas sensor's reading, with its concentration only while the device says it is valid.
--- @param sensor table gas_sensor
--- @param concentration any
--- @return table
local function gas(sensor, concentration)
  local ppm = Select(concentration, "is_valid") ~= false and tonumber(Select(concentration, "ppm")) or nil
  return {
    id = 0,
    alarm_state = type(sensor.alarm_state) == "string" and sensor.alarm_state or nil,
    sensor_state = type(sensor.sensor_state) == "string" and sensor.sensor_state or nil,
    self_test_state = type(sensor.self_test_state) == "string" and sensor.self_test_state or nil,
    ppm = ppm and ppm >= 0 and ppm or nil,
  }
end

local WINDOW_MODELS = { ["SHDW-1"] = true, ["SHDW-2"] = true }
local MOTION_MODELS = { ["SHMOS-01"] = true, ["SHMOS-02"] = true }

--- A sensor device's readings by component: temperature, humidity, flood, illuminance, its contact or motion, gas and
--- its valve, add-on sensors and its battery. A device without a part gives no component for it. A device with outputs
--- reports its own temperature as tmp, which is no room's, so gives none.
--- @param status table /status
--- @param settings table|nil /settings
--- @param shelly table|nil /shelly, whose type tells a contact sensor from a motion one when its reading is null.
--- @return table<string, table>
function Gen1.sensors(status, settings, shelly)
  status = list(status)
  local model = type(shelly) == "table" and shelly.type or nil
  local out = {}
  local tmp = status.tmp
  local outputs = type(status.relays) == "table" or type(status.lights) == "table" or type(status.rollers) == "table"
  if type(tmp) == "table" and not outputs then
    local both
    if tonumber(tmp.tC) then
      both = { tC = tonumber(tmp.tC), tF = tonumber(tmp.tF) }
    elseif tonumber(tmp.tF) then
      both = temperature(tmp.tF, "F")
    else
      -- A Sense gives only its reading in the unit it is set to.
      both = temperature(tmp.value, tmp.units)
    end
    out["temperature:0"] = checked(tmp, both)
  end
  if type(status.hum) == "table" then
    local rh = tonumber(status.hum.value)
    out["humidity:0"] = checked(status.hum, rh and { rh = rh })
  end
  if type(status.flood) == "boolean" then
    out["flood:0"] = { id = 0, alarm = status.flood }
  end
  if type(status.smoke) == "boolean" then
    out["smoke:0"] = checked(status, { alarm = status.smoke })
  end
  if type(status.motion) == "boolean" then
    -- A Sense reports motion at the top of its status, not in a sensor part.
    out["motion:0"] = { id = 0, motion = status.motion }
  end
  if type(status.lux) == "table" then
    local lux = tonumber(status.lux.value)
    out["illuminance:0"] = checked(status.lux, lux and { lux = lux, illumination = status.lux.illumination })
  end
  local sensor = status.sensor
  if type(sensor) == "table" then
    local open = sensor.state == "open" or sensor.state == "close"
    if open or WINDOW_MODELS[model] then
      out["window:0"] = checked(sensor, open and { open = sensor.state == "open" } or nil)
    end
    if type(sensor.motion) == "boolean" or MOTION_MODELS[model] then
      out["motion:0"] = checked(sensor, type(sensor.motion) == "boolean" and { motion = sensor.motion } or nil)
    end
  end
  addOns(status.ext_temperature, "temperature", function(entry)
    local tC, tF = addOnReading(entry.tC), addOnReading(entry.tF)
    return tC and { tC = tC, tF = tF } or temperature(tF, "F")
  end, out)
  addOns(status.ext_humidity, "humidity", function(entry)
    local rh = addOnReading(entry.hum or entry.value)
    return rh and { rh = rh } or nil
  end, out)
  for i, adc in ipairs(list(status.adcs)) do
    local volts = tofinite(tonumber(Select(adc, "voltage")))
    out["voltmeter:" .. (99 + i)] = { id = 99 + i, voltage = volts }
  end
  if type(status.gas_sensor) == "table" then
    out["gas:0"] = gas(status.gas_sensor, status.concentration)
  end
  local valve = Select(status, "valves", 1)
  if type(valve) == "table" then
    out["valve:0"] = { id = 0, state = type(valve.state) == "string" and valve.state or nil }
  end
  if type(status.bat) == "table" and tonumber(status.bat.value) then
    -- A device that doesn't sleep stays reachable, as one on external power does.
    local reachable = not Gen1.sleeps(settings) or status.charger == true
    out["devicepower:0"] = {
      id = 0,
      battery = { percent = tonumber(status.bat.value), V = tonumber(status.bat.voltage) },
      external = { present = reachable },
    }
  end
  return out
end

--- A 3EM's three channels, as a Gen2 three-phase meter: em:0 with each phase's power, voltage, current and power
--- factor and the total power, and emdata:0 with each phase's energy and returned energy in Wh and their sums. A
--- phase whose clamp the device says doesn't read gives no readings, and keeps its totals.
--- @param status table /status
--- @return table<string, table>
local function threePhase(status)
  local em = { id = 0, total_act_power = tofinite(tonumber(status.total_power)) }
  local data = { id = 0 }
  local energy, returned = 0, 0
  for i, phase in ipairs({ "a", "b", "c" }) do
    local meter = list(Select(status, "emeters", i))
    if meter.is_valid ~= false then
      em[phase .. "_act_power"] = tofinite(tonumber(meter.power))
      em[phase .. "_voltage"] = tofinite(tonumber(meter.voltage))
      em[phase .. "_current"] = tofinite(tonumber(meter.current))
      em[phase .. "_pf"] = tofinite(tonumber(meter.pf))
    end
    local total, back = tofinite(tonumber(meter.total)), tofinite(tonumber(meter.total_returned))
    data[phase .. "_total_act_energy"] = total
    data[phase .. "_total_act_ret_energy"] = back
    energy = energy and total and energy + total or nil
    returned = returned and back and returned + back or nil
  end
  data.total_act = energy
  data.total_act_ret = returned
  return { ["em:0"] = em, ["emdata:0"] = data }
end

--- An energy meter's channels, as Gen2's single-circuit meters: em1:N with its power, reactive power and voltage, and
--- em1data:N with its energy and returned energy in Wh. A channel whose clamp the device says doesn't read
--- gives no readings, and keeps its totals. A 3EM's read as one three-phase meter.
--- @param status table /status
--- @param shelly table|nil /shelly, whose type tells a 3EM.
--- @return table<string, table>
function Gen1.meters(status, shelly)
  if Select(shelly, "type") == "SHEM-3" then
    return threePhase(list(status))
  end
  local out = {}
  for i, meter in ipairs(list(Select(status, "emeters"))) do
    if type(meter) == "table" then
      local id = i - 1
      local valid = meter.is_valid ~= false
      out["em1:" .. id] = {
        id = id,
        act_power = valid and tofinite(tonumber(meter.power)) or nil,
        reactive_power = valid and tofinite(tonumber(meter.reactive)) or nil,
        voltage = valid and tofinite(tonumber(meter.voltage)) or nil,
      }
      out["em1data:" .. id] = {
        id = id,
        total_act_energy = tofinite(tonumber(meter.total)),
        total_act_ret_energy = tofinite(tonumber(meter.total_returned)),
      }
    end
  end
  return out
end

--- What an action URL call reports: the device's readings in its query, the state its action stands for, and a push.
--- The device adds its readings to the URL it was given, after a ? of its own, so they may arrive inside the a value.
--- @param params table<string, string> The call's query: a, the action's name; u, the temperature scale; then readings.
--- @return table<string, table> patches Each component's changed fields.
--- @return string|nil press The press kind a push action reports.
function Gen1.report(params)
  params = list(params)
  local name, extra = tostring(params.a or ""):match("^([^?]*)%??(.*)$")
  local values = {}
  for k, v in pairs(params) do
    values[k] = v
  end
  for pair in (extra or ""):gmatch("[^&]+") do
    local k, v = pair:match("^([^=]+)=?(.*)$")
    if k then
      values[k] = v
    end
  end
  local patches = {}
  local function patch(key, field, value)
    patches[key] = patches[key] or {}
    patches[key][field] = value
  end
  local t = temperature(values.temp, values.u)
  if t then
    patch("temperature:0", "tC", t.tC)
    patch("temperature:0", "tF", t.tF)
  end
  local rh = tofinite(tonumber(values.hum))
  if rh then
    patch("humidity:0", "rh", rh)
  end
  if values.flood == "0" or values.flood == "1" then
    patch("flood:0", "alarm", values.flood == "1")
  end
  local lux = tofinite(tonumber(values.lux))
  if lux then
    patch("illuminance:0", "lux", lux)
  end
  if values.state == "open" or values.state == "close" then
    patch("window:0", "open", values.state == "open")
  end
  local state = STATE_ACTIONS[name]
  if state then
    patch(state[1], state[2], state[3])
  end
  return patches, PUSH_ACTIONS[name]
end

--- The Gen2 events a press of one kind stands for, on input n (from 0).
--- @param n integer
--- @param kind string S, L, SS, SSS, or on an i3 SL (short then long) or LS (long then short).
--- @return table[] events
function Gen1.pressEvents(n, kind)
  local out = {}
  for _, event in ipairs(PRESS_EVENTS[kind] or {}) do
    out[#out + 1] = { component = "input:" .. n, id = n, event = event }
  end
  return out
end

--- A Shelly TRV's valve, in the shape a BLU TRV's blutrv component has: its temperature and target in Celsius, valve
--- position (absent when negative), battery, boost minutes left, and not_calibrated among its errors while it isn't.
--- target_unit is the scale the valve is set to, which it takes a target in.
--- @param status table|nil /status
--- @return table|nil trv Nil for a device with no thermostat.
function Gen1.trv(status)
  local thermostat = Select(status, "thermostats", 1)
  if type(thermostat) ~= "table" then
    return nil
  end
  local pos = tofinite(tonumber(thermostat.pos))
  local tmp, target = list(thermostat.tmp), list(thermostat.target_t)
  return {
    id = 0,
    current_C = tmp.is_valid ~= false and Select(temperature(tmp.value, tmp.units), "tC") or nil,
    target_C = Select(temperature(target.value, target.units), "tC"),
    target_unit = target.units,
    pos = pos and pos >= 0 and pos or nil,
    battery = tofinite(tonumber(Select(status, "bat", "value"))),
    boost_minutes = tofinite(tonumber(thermostat.boost_minutes)),
    errors = Select(status, "calibrated") == false and { "not_calibrated" } or {},
  }
end

--- The device's status by component, as Shelly.GetStatus gives it.
--- @param status table /status
--- @param settings table /settings
--- @param shelly table /shelly
--- @return table<string, table> status
function Gen1.status(status, settings, shelly)
  status, settings, shelly = list(status), list(settings), list(shelly)
  local out = {}
  if rollerMode(settings) then
    for i, roller in ipairs(list(status.rollers)) do
      out["cover:" .. (i - 1)] = Gen1.cover(roller, i - 1, rollerEnergy(status))
    end
  else
    for i, relay in ipairs(list(status.relays)) do
      if type(relay) == "table" then
        local watts, wh, has = metered(status, shelly, i)
        out["switch:" .. (i - 1)] = {
          id = i - 1,
          output = relay.ison == true,
          source = relay.source,
          apower = watts,
          aenergy = wh and { total = wh } or nil,
          metered = has or nil,
        }
      end
    end
  end
  local lights = lightsOf(shelly, settings)
  for i, light in ipairs(list(status.lights)) do
    if lights.single and i > 1 then
      break
    end
    if type(light) == "table" then
      local watts, wh = metered(status, shelly, i)
      local entry = {
        id = i - 1,
        output = light.ison == true,
        brightness = tonumber(light.brightness),
        source = light.source,
        apower = watts,
        aenergy = wh and { total = wh } or nil,
      }
      if lights.kind == "rgbw" then
        -- In color the level is the gain; brightness is the white mode's.
        local r, g, b = tonumber(light.red), tonumber(light.green), tonumber(light.blue)
        entry.brightness = tonumber(light.gain)
        entry.rgb = r and g and b and { r, g, b } or nil
        entry.white = tonumber(light.white)
      elseif lights.kind == "cct" then
        entry.ct = tointeger(light.temp)
      elseif CALIBRATES[shelly.type] then
        -- A dimmer that hasn't learned its load says so as a Gen2 one does, and one learning it says how far it is.
        entry.flags = status.calibrated == false and { "uncalibrated" } or nil
        if tonumber(status.calib_running) == 1 then
          entry.calibration = { progress = tonumber(status.calib_progress) }
        end
      end
      out[lights.kind .. ":" .. (i - 1)] = entry
    end
  end
  for i, input in ipairs(list(status.inputs)) do
    if type(input) == "table" then
      out["input:" .. (i - 1)] = { id = i - 1, state = tonumber(input.input) == 1 }
    end
  end
  for key, value in pairs(Gen1.sensors(status, settings, shelly)) do
    out[key] = value
  end
  for key, value in pairs(Gen1.meters(status, shelly)) do
    out[key] = value
  end
  out["trv:0"] = Gen1.trv(status)

  local wifi = list(status.wifi_sta)
  out.wifi = { rssi = tonumber(wifi.rssi), sta_ip = wifi.ip, ssid = wifi.ssid }
  local state = Select(status, "update", "status")
  out.sys = {
    uptime = tonumber(status.uptime),
    available_updates = Gen1.updates(status.update),
    update_state = type(state) == "string" and state or nil,
  }
  return out
end

--- The button events between two readings of /status: a press count that changed gives its last press.
--- @param before table|nil The /status read before.
--- @param after table The /status read now.
--- @return table[] events Each as a Gen2 NotifyEvent entry.
function Gen1.events(before, after)
  local out = {}
  for i, input in ipairs(list(Select(after, "inputs"))) do
    local was = Select(before, "inputs", i, "event_cnt")
    local count = tonumber(Select(input, "event_cnt"))
    if was ~= nil and count ~= nil and count ~= tonumber(was) then
      for _, event in ipairs(Gen1.pressEvents(i - 1, Select(input, "event"))) do
        out[#out + 1] = event
      end
    end
  end
  return out
end

--- A path with its query, the pairs in the order given. Only values are encoded: a Gen1 device matches names on the
--- raw query, so urls[] must go as it is.
--- @param path string
--- @param pairs_ table[] Each { name, value }; one with a nil value is left out.
--- @return string
function Gen1.url(path, pairs_)
  local parts = {}
  for _, p in ipairs(pairs_ or {}) do
    if p[2] ~= nil then
      parts[#parts + 1] = p[1] .. "=" .. URLEncode(p[2], true)
    end
  end
  return #parts > 0 and (path .. "?" .. table.concat(parts, "&")) or path
end

--- The longest fade a Gen1 light takes; it refuses a longer one.
Gen1.MAX_TRANSITION_MS = 5000

--- @param seconds any
--- @return integer|nil ms Clamped to what a Gen1 light takes; 0 is an instant change.
local function ms(seconds)
  local s = tonumber(seconds)
  return s and s >= 0 and math.min(Gen1.MAX_TRANSITION_MS, math.floor(s * 1000 + 0.5)) or nil
end

--- @param value any
--- @param lo integer
--- @param hi integer
--- @return integer|nil
local function clamp(value, lo, hi)
  local n = tonumber(value)
  return n and math.max(lo, math.min(hi, math.floor(n + 0.5))) or nil
end

--- The Gen2 methods a device has that only some Gen1 devices do, as Shelly.ListMethods gives them.
--- @param shelly table|nil /shelly
--- @return { methods: string[] }
function Gen1.methods(shelly)
  return { methods = CALIBRATES[Select(shelly, "type")] and { "Light.Calibrate" } or {} }
end

--- The Gen1 request for a Gen2 call, or nil when Gen1 has none.
--- @param method string
--- @param params table|nil
--- @param shelly table|nil /shelly, which tells how the device's lights are set
--- @param settings table|nil /settings, which tells the mode they are in
--- @param status table|nil The device's status by component key, which tells an EM's relay's state and a TRV's scale.
--- @return string|nil path The path with its query.
function Gen1.request(method, params, shelly, settings, status)
  params = list(params)
  local lights = lightsOf(shelly, settings)
  local id = tointeger(params.id) or 0
  local model = Select(shelly, "type")
  local fade = Gen1.fades(model) and ms(params.transition_duration) or nil
  if method == "Switch.Set" then
    return Gen1.url(
      "/relay/" .. id,
      { { "turn", params.on and "on" or "off" }, { "timer", tonumber(params.toggle_after) } }
    )
  elseif method == "Switch.Toggle" then
    if ON_OFF_RELAYS[model] then
      -- An EM's relay takes only on or off, so the toggle is made from its known state.
      local on = Select(status, "switch:" .. id, "output") == true
      return Gen1.url("/relay/" .. id, { { "turn", on and "off" or "on" } })
    end
    return Gen1.url("/relay/" .. id, { { "turn", "toggle" } })
  elseif method == "Cover.Open" then
    return Gen1.url("/roller/" .. id, { { "go", "open" } })
  elseif method == "Cover.Close" then
    return Gen1.url("/roller/" .. id, { { "go", "close" } })
  elseif method == "Cover.Stop" then
    return Gen1.url("/roller/" .. id, { { "go", "stop" } })
  elseif method == "Cover.GoToPosition" and tonumber(params.pos) then
    return Gen1.url("/roller/" .. id, { { "go", "to_pos" }, { "roller_pos", math.floor(tonumber(params.pos) + 0.5) } })
  elseif method == "Cover.Calibrate" then
    return "/roller/" .. id .. "/calibrate"
  elseif method == "Cover.GetStatus" then
    return "/roller/" .. id
  elseif method == "Light.Set" and lights.kind == "light" then
    return Gen1.url(lights.path .. id, {
      { "turn", params.on and "on" or "off" },
      { "brightness", clamp(params.brightness, 0, 100) },
      { "transition", fade },
    })
  elseif method == "Light.Calibrate" and CALIBRATES[model] then
    return Gen1.url("/settings", { { "calibrate", 1 } })
  elseif method == "RGBW.Set" and lights.kind == "rgbw" then
    local rgb = list(params.rgb)
    return Gen1.url(lights.path .. id, {
      { "turn", params.on and "on" or "off" },
      { "mode", lights.mode },
      { "red", clamp(rgb[1], 0, 255) },
      { "green", clamp(rgb[2], 0, 255) },
      { "blue", clamp(rgb[3], 0, 255) },
      { "white", clamp(params.white, 0, 255) },
      { "gain", clamp(params.brightness, 0, 100) },
      { "transition", fade },
    })
  elseif method == "CCT.Set" and lights.kind == "cct" then
    local range = lights.range or {}
    return Gen1.url(lights.path .. id, {
      { "turn", params.on and "on" or "off" },
      { "mode", lights.mode },
      { "brightness", clamp(params.brightness, 0, 100) },
      { "temp", range[1] and clamp(params.ct, range[1], range[2]) or nil },
      { "transition", fade },
    })
  elseif method == "Gas.SelfTest" then
    return "/self_test"
  elseif method == "Gas.Mute" then
    return "/mute"
  elseif method == "Gas.Unmute" then
    return "/unmute"
  elseif method == "Valve.Open" then
    return Gen1.url("/settings/valve/" .. id, { { "go", "open" } })
  elseif method == "Valve.Close" then
    return Gen1.url("/settings/valve/" .. id, { { "go", "close" } })
  elseif method == "TRV.SetTarget" and tonumber(params.target_C) then
    local target = math.max(4, math.min(31, tonumber(params.target_C)))
    if Select(status, "trv:" .. id, "target_unit") == "F" then
      target = math.floor(temperature(target).tF * 10 + 0.5) / 10
    end
    return Gen1.url("/settings/thermostats/" .. id, { { "target_t", target } })
  elseif method == "TRV.SetBoost" then
    local seconds = tonumber(params.duration)
    local minutes = seconds and math.max(1, math.ceil(seconds / 60))
      or tointeger(Select(settings, "thermostats", 1, "boost_minutes"))
    return minutes and Gen1.url("/thermostats/" .. id, { { "boost_minutes", minutes } }) or nil
  elseif method == "TRV.ClearBoost" then
    return Gen1.url("/thermostats/" .. id, { { "boost_minutes", 0 } })
  elseif method == "TRV.Calibrate" then
    return "/calibrate"
  elseif method == "Shelly.Reboot" then
    return "/reboot"
  elseif method == "Shelly.SetProfile" and type(params.name) == "string" then
    return Gen1.url("/settings", { { "mode", params.name } })
  elseif method == "Shelly.Update" then
    return Gen1.url("/ota", { { params.stage == "beta" and "beta" or "update", "true" } })
  end
  return nil
end

--- The payload of a CoIoT datagram: past the CoAP header, its token and its options, after the 0xFF marker.
--- @param data any
--- @return string|nil payload Nil for a datagram that isn't CoAP or carries none.
function Gen1.coapPayload(data)
  if type(data) ~= "string" or #data < 4 then
    return nil
  end
  local first = data:byte(1)
  if math.floor(first / 64) ~= 1 then
    return nil
  end
  local pos = 5 + first % 16
  -- Each option's delta and length: under 13 as is, 13 and 14 with one or two more bytes, 15 not allowed.
  local function extended(nibble)
    if nibble == 13 then
      local b = data:byte(pos)
      pos = pos + 1
      return b and b + 13
    elseif nibble == 14 then
      local hi, lo = data:byte(pos, pos + 1)
      pos = pos + 2
      return lo and hi * 256 + lo + 269
    elseif nibble == 15 then
      return nil
    end
    return nibble
  end
  while pos <= #data do
    local byte = data:byte(pos)
    if byte == 255 then
      local payload = data:sub(pos + 1)
      return payload ~= "" and payload or nil
    end
    pos = pos + 1
    local delta = extended(math.floor(byte / 16))
    local length = delta and extended(byte % 16)
    if not length then
      return nil
    end
    pos = pos + length
  end
  return nil
end

--- The modes a device can be put in, as Shelly.ListProfiles gives them.
--- @param settings table
--- @param shelly table|nil
--- @return table result
function Gen1.profiles(settings, shelly)
  local profiles = {}
  for _, mode in ipairs(modesOf(shelly, settings)) do
    profiles[mode] = {}
  end
  return { profiles = profiles }
end

return Gen1
