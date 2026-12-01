--- A Gen1 Shelly speaks HTTP, not RPC. This turns what a Gen1 device reports into the Gen2 shapes the rest of the driver
--- reads (switch:N, cover:0, light:N, rgbw:0, cct:0, input:N, wifi, sys), and the Gen2 calls the driver makes into Gen1 requests.
---
--- A Gen1 device has no button events: each input counts its presses and keeps the last one's kind (S, L, SS, SSS).
--- A change in the count is turned into the events a Gen2 input sends.

require("lib.utils")
require("drivers-common-public.global.lib")

local Gen1 = {}

--- The Gen1 models this driver connects to, by the type /shelly gives, with the app name a Gen2 device would give.
Gen1.MODELS = {
  ["SHSW-1"] = "Shelly1",
  ["SHSW-PM"] = "Shelly1PM",
  ["SHSW-25"] = "Shelly25",
  ["SHDM-2"] = "ShellyDimmer2",
  ["SHPLG-S"] = "ShellyPlugS",
  ["SHRGBW2"] = "ShellyRGBW2",
  ["SHCB-1"] = "ShellyColorBulb",
  ["SHBDUO-1"] = "ShellyBulbDuo",
  ["SHVIN-1"] = "ShellyVintage",
}

--- The host name prefixes of the same models, as mDNS shows them before the device is asked.
Gen1.PREFIXES = {
  shelly1 = true,
  shelly1pm = true,
  shellyswitch25 = true,
  shellydimmer2 = true,
  ["shellyplug-s"] = true,
  shellyrgbw2 = true,
  shellycolorbulb = true,
  shellybulbduo = true,
  shellyvintage = true,
}

--- How each model's lights read and are set, by mode where it has modes: the Gen2 kind they read as, the path that
--- sets them, and the whites a tunable white takes in Kelvin. A model not here has dimmed lights at /light/N.
local LIGHTS = {
  SHRGBW2 = {
    color = { kind = "rgbw", path = "/color/", single = true },
    white = { kind = "light", path = "/white/" },
  },
  ["SHCB-1"] = {
    color = { kind = "rgbw", path = "/light/", single = true, mode = "color" },
    white = { kind = "cct", path = "/light/", range = { 3000, 6500 }, single = true, mode = "white" },
  },
  ["SHBDUO-1"] = { kind = "cct", path = "/light/", range = { 2700, 6500 } },
}
local DIMMED = { kind = "light", path = "/light/" }

--- The modes of models whose /settings may not list them.
local MODES = {
  SHRGBW2 = { "color", "white" },
  ["SHCB-1"] = { "color", "white" },
}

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
}

--- The Gen2 events each Gen1 press kind stands for.
local PRESS_EVENTS = {
  S = { "btn_down", "btn_up" },
  L = { "btn_down", "long_push", "btn_up" },
  SS = { "double_push" },
  SSS = { "triple_push" },
}

--- Whether a Gen1 device's type is one this driver connects to.
--- @param model any The type /shelly gives, as SHSW-25.
--- @return boolean
function Gen1.supported(model)
  return Gen1.MODELS[model] ~= nil
end

--- Whether a device found by mDNS is a Gen1 model this driver connects to, by its host name.
--- @param id any The name mDNS gave, as shellyswitch25-02000000B001.
--- @return boolean
function Gen1.supportedId(id)
  local prefix = tostring(id or ""):lower():match("^(.-)%-%x+$")
  return prefix ~= nil and Gen1.PREFIXES[prefix] == true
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

--- Whether a version is at least another, comparing their numbers.
--- @param version string|nil
--- @param least string
--- @return boolean
function Gen1.atLeast(version, least)
  if type(version) ~= "string" then
    return false
  end
  local a, b = {}, {}
  for n in version:gmatch("%d+") do
    a[#a + 1] = tonumber(n)
  end
  for n in least:gmatch("%d+") do
    b[#b + 1] = tonumber(n)
  end
  for i = 1, math.max(#a, #b) do
    local x, y = a[i] or 0, b[i] or 0
    if x ~= y then
      return x > y
    end
  end
  return true
end

--- @param value any
--- @return table
local function list(value)
  return type(value) == "table" and value or {}
end

--- @param settings table
--- @return boolean
local function rollerMode(settings)
  return settings.mode == "roller"
end

--- What a Gen1 device's firmware offers, as Gen2's available_updates.
--- @param update table|nil The update part of /status or /ota.
--- @return table available { stable = { version }, beta = { version } }, each only when offered.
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
--- @return string
local function inputType(settings, n)
  local kind = Select(settings, "inputs", n, "btn_type")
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
  for i, input in ipairs(list(status.inputs)) do
    if type(input) == "table" then
      config["input:" .. (i - 1)] =
        { id = i - 1, name = ownName(Select(settings, "inputs", i, "name")), type = inputType(settings, i) }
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
local function metered(status, shelly, i)
  local count = tonumber(shelly.num_meters) or #list(status.meters)
  local meter = Select(status, "meters", i)
  if i > count or type(meter) ~= "table" or meter.is_valid == false then
    return nil, nil
  end
  local total = tonumber(meter.total)
  -- Gen1 counts watt-minutes.
  return tonumber(meter.power), total and total / 60 or nil
end

--- A roller's state, as a Gen2 cover's: moving says which way, and stopped says where when it knows.
--- @param roller table
--- @return table cover
function Gen1.cover(roller, id)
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
    apower = tonumber(roller.power),
    last_direction = roller.last_direction,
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
      out["cover:" .. (i - 1)] = Gen1.cover(roller, i - 1)
    end
  else
    for i, relay in ipairs(list(status.relays)) do
      if type(relay) == "table" then
        local watts, wh = metered(status, shelly, i)
        out["switch:" .. (i - 1)] = {
          id = i - 1,
          output = relay.ison == true,
          source = relay.source,
          apower = watts,
          aenergy = wh and { total = wh } or nil,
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
      end
      out[lights.kind .. ":" .. (i - 1)] = entry
    end
  end
  for i, input in ipairs(list(status.inputs)) do
    if type(input) == "table" then
      out["input:" .. (i - 1)] = { id = i - 1, state = tonumber(input.input) == 1 }
    end
  end
  local wifi = list(status.wifi_sta)
  out.wifi = { rssi = tonumber(wifi.rssi), sta_ip = wifi.ip, ssid = wifi.ssid }
  out.sys = { uptime = tonumber(status.uptime), available_updates = Gen1.updates(status.update) }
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
    local kinds = PRESS_EVENTS[Select(input, "event")]
    if was ~= nil and count ~= nil and count ~= tonumber(was) and kinds then
      for _, event in ipairs(kinds) do
        out[#out + 1] = { component = "input:" .. (i - 1), id = i - 1, event = event }
      end
    end
  end
  return out
end

--- @param value any
--- @return string
local function encode(value)
  return (tostring(value):gsub("[^%w%-%._~]", function(c)
    return string.format("%%%02X", c:byte())
  end))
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
      parts[#parts + 1] = p[1] .. "=" .. encode(p[2])
    end
  end
  return #parts > 0 and (path .. "?" .. table.concat(parts, "&")) or path
end

--- The longest fade a Gen1 light takes; it refuses a longer one.
Gen1.MAX_TRANSITION_MS = 5000

--- @param seconds any
--- @return integer|nil ms Clamped to what a Gen1 light takes.
local function ms(seconds)
  local s = tonumber(seconds)
  return s and s > 0 and math.min(Gen1.MAX_TRANSITION_MS, math.floor(s * 1000 + 0.5)) or nil
end

--- @param value any
--- @param lo integer
--- @param hi integer
--- @return integer|nil
local function clamp(value, lo, hi)
  local n = tonumber(value)
  return n and math.max(lo, math.min(hi, math.floor(n + 0.5))) or nil
end

--- The Gen1 request for a Gen2 call, or nil when Gen1 has none.
--- @param method string
--- @param params table|nil
--- @param shelly table|nil /shelly, which tells how the device's lights are set
--- @param settings table|nil /settings, which tells the mode they are in
--- @return string|nil path The path with its query.
function Gen1.request(method, params, shelly, settings)
  params = list(params)
  local lights = lightsOf(shelly, settings)
  local id = tointeger(params.id) or 0
  if method == "Switch.Set" then
    return Gen1.url(
      "/relay/" .. id,
      { { "turn", params.on and "on" or "off" }, { "timer", tonumber(params.toggle_after) } }
    )
  elseif method == "Switch.Toggle" then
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
      { "transition", ms(params.transition_duration) },
    })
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
      { "transition", ms(params.transition_duration) },
    })
  elseif method == "CCT.Set" and lights.kind == "cct" then
    local range = lights.range or {}
    return Gen1.url(lights.path .. id, {
      { "turn", params.on and "on" or "off" },
      { "mode", lights.mode },
      { "brightness", clamp(params.brightness, 0, 100) },
      { "temp", range[1] and clamp(params.ct, range[1], range[2]) or nil },
      { "transition", ms(params.transition_duration) },
    })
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
