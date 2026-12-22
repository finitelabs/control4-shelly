-- shelly_light's rigs for the conformance run (test/test_light_conformance.lua). Each loads the Shelly Light as it
-- ships, bound to the Shelly driver's lights (src/shelly/lights.lua) or to one of its relay outputs
-- (src/shelly/outputs.lua), and fakes only the device: a relay that takes Switch.Set, or a Shelly light component that
-- takes Light.Set, RGB.Set, RGBW.Set, CCT.Set and RGBCCT.Set, runs each change over its transition_duration, stops a
-- level fade where it is when a call leaves the level out, and pushes its status as it starts and as it ends. The
-- connection between the two drivers is carried on the case's clock, as Director carries it.

local C = require("light_conformance")
local D = require("light_drivers")
local F = require("c4_fixtures")
local Light = require("lib.light")
local Color = require("lib.light.color")
local Lights = require("shelly.lights")
local Outputs = require("shelly.outputs")
local bindings = require("lib.bindings")
local deferred = require("deferred")

local DRIVER = D.path(D.root(), "shelly_light")
local SHELLY_BINDING, LIGHT_BINDING, RELAY_BINDING = 5002, 5013, 10

--- One fake Shelly light component: its status now, and the change it is running.
--- @param kind string
--- @param id integer
--- @param clock table
local function component(kind, id, clock)
  local c = { kind = kind, id = id, output = false, brightness = 100, run = nil }
  if kind == "rgb" or kind == "rgbw" or kind == "rgbcct" then
    c.rgb = { 255, 255, 255 }
  end
  if kind == "rgbw" then
    c.white = 0
  end
  if kind == "cct" or kind == "rgbcct" then
    c.ct = 4000
  end
  if kind == "rgbcct" then
    c.mode = "cct"
  end

  --- The brightness the light shows now: a running change's place between its ends.
  function c.shown()
    local r = c.run
    if not r then
      return c.output and c.brightness or 0
    end
    local t = math.min(1, (clock.now() - r.start) / r.ms)
    return r.from + (r.to - r.from) * t
  end

  function c.status()
    if kind == "switch" then
      return { id = id, source = "WS_in", output = c.output, apower = 0.0 }
    end
    local status = { id = id, source = "WS_in", output = c.output, brightness = c.brightness, apower = 0.0 }
    status.rgb = c.rgb and { c.rgb[1], c.rgb[2], c.rgb[3] } or nil
    status.white, status.ct, status.mode = c.white, c.ct, c.mode
    return status
  end
  return c
end

--- The fake device: its components by key, the config the driver reads, and the parent's lights over it.
--- @param keys string[]
--- @param clock table
--- @param push fun(key: string, status: table)
--- @param fades boolean Whether it runs a change over the time a call gives.
local function device(keys, clock, push, fades)
  local d = { components = {}, config = {} }
  for _, key in ipairs(keys) do
    local kind, id = key:match("^(%a+):(%d+)$")
    d.components[key] = component(kind, tonumber(id), clock)
    d.config[key] = { id = tonumber(id), name = nil }
    if kind == "cct" or kind == "rgbcct" then
      d.config[key].ct_range = { 2700, 6500 }
    end
  end

  function d.statusAll()
    local out = {}
    for key, c in pairs(d.components) do
      out[key] = c.status()
    end
    return out
  end

  --- Take one Set call, as a Shelly does.
  function d.call(method, params)
    local kind = ({
      ["Switch.Set"] = "switch",
      ["Light.Set"] = "light",
      ["RGB.Set"] = "rgb",
      ["RGBW.Set"] = "rgbw",
      ["CCT.Set"] = "cct",
      ["RGBCCT.Set"] = "rgbcct",
    })[method]
    local key = kind and (kind .. ":" .. tostring(params.id))
    local c = key and d.components[key]
    if not c then
      return deferred.new():reject({ code = -105, message = "No such component" })
    end
    if params.rgb and params.ct then
      return deferred.new():reject({ code = -103, message = "A color or a white, not both" })
    end
    local from = c.shown()
    -- A call that leaves the level out stops a level fade where it is (measured on a Pro RGBWW PM: 5 to 60 ended at
    -- 8), so the level it then keeps is the one it shows.
    if c.run and c.output and params.on ~= false and not params.brightness then
      c.brightness = math.max(1, math.floor(from + 0.5))
    end
    if params.rgb then
      c.rgb = { params.rgb[1], params.rgb[2], params.rgb[3] }
    end
    if params.white then
      c.white = params.white
    end
    if params.ct then
      c.ct = params.ct
    end
    if c.mode and (params.rgb or params.ct) then
      c.mode = params.ct and "cct" or "rgb"
    end
    if params.brightness then
      c.brightness = params.brightness
    end
    if params.on ~= nil then
      c.output = params.on
    end
    local to = c.output and c.brightness or 0
    local ms = fades and math.floor((params.transition_duration or 0) * 1000 + 0.5) or 0
    local run = ms > 0 and from ~= to and { from = from, to = to, start = clock.now(), ms = ms } or nil
    c.run = run
    local status = c.status()
    if run then
      status.transition = { target = { output = c.output, brightness = c.brightness } }
      clock.at(ms, function()
        if c.run == run then
          c.run = nil
          push(key, c.status())
        end
      end)
    end
    clock.at(1, function()
      push(key, status)
    end)
    return deferred.new():resolve(nil)
  end
  return d
end

--- Where the light is now, as a rig reads it.
--- @param d table
--- @param keys string[]
--- @return LightValues
local function lightState(d, keys)
  local lit
  for _, key in ipairs(keys) do
    local c = d.components[key]
    if c.output or (c.run and c.shown() > 0) then
      lit = c
    end
  end
  local c = lit or d.components[keys[#keys]]
  local values = { on = lit ~= nil, level = (lit and c.shown() or c.brightness) / 100 }
  if c.ct and c.mode ~= "rgb" then
    values.color = { kelvin = c.ct }
  elseif c.rgb then
    local x, y = Color.rgbToXY(c.rgb[1] / 255, c.rgb[2] / 255, c.rgb[3] / 255)
    values.color = x and { x = x, y = y } or nil
  end
  return values
end

--- @param d table
--- @param keys string[]
--- @param state LightValues
local function place(d, keys, state)
  local color = state.color
  local white = color and color.kelvin and (color.x == nil or color.mode == "cct")
  for _, key in ipairs(keys) do
    local c = d.components[key]
    c.run = nil
    local lit = state.on
    if #keys > 1 then
      lit = lit and ((c.kind == "cct") == (white == true or color == nil))
    end
    if state.on ~= nil then
      c.output = lit == true
    end
    if state.level and c.kind ~= "switch" then
      c.brightness = math.max(1, math.floor(state.level * 100 + 0.5))
    end
    if color then
      if c.ct and white then
        c.ct, c.mode = color.kelvin, c.mode and "cct"
      elseif c.rgb and not white then
        local r, g, b = Color.xyToRGB(color.x, color.y)
        c.rgb = { math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5) }
        c.mode = c.mode and "rgb"
      end
    end
  end
end

--- A rig over a fake Shelly with the given components: its lights, or one relay output.
--- @param name string
--- @param keys string[]
--- @param fades boolean|nil false for a Gen1 light that takes no fade time.
--- @return LightRig
local function rig(name, keys, fades)
  --- @type LightRig
  local r = { name = name, folder = "shelly_light" }

  function r.load(h, state)
    local lights
    local connected = true
    local d = device(keys, h.clock, function(key, status)
      if connected then
        lights:changed(key, status)
      end
    end, fades ~= false)
    if state then
      place(d, keys, state)
    end

    bindings.getOrAddDynamicBinding = function(_, _, _, _, _, _, class)
      return { bindingId = class == "RELAY" and RELAY_BINDING or LIGHT_BINDING }
    end
    bindings.getDynamicBindings = function()
      return {}
    end
    local send = C4.SendToProxy
    C4.SendToProxy = function(self, id, cmd, params, ...)
      if id == LIGHT_BINDING then
        h.clock.at(1, function()
          ReceivedFromProxy(SHELLY_BINDING, cmd, params)
        end)
        return
      elseif id == SHELLY_BINDING then
        h.clock.at(1, function()
          ReceivedFromProxy(LIGHT_BINDING, cmd, params)
        end)
        return
      end
      return send(self, id, cmd, params, ...)
    end

    F.dofileBuild(DRIVER, "oss")
    h.light = Light.made[#Light.made]
    OnDriverInit()
    ShimLateInit()

    lights = (keys[1]:match("^switch:") and Outputs or Lights):new(function(method, params)
      return d.call(method, params)
    end, function()
      return connected
    end)
    if fades == false then
      lights.maxFadeMs, lights.minFadeMs, lights.fades = 5000, 0, false
    end
    lights:sync(d.config, d.statusAll())
    OBC[SHELLY_BINDING](SHELLY_BINDING, "SHELLY_LIGHT", true)

    local function back()
      connected = true
      lights:sync(d.config, d.statusAll())
    end
    return {
      state = function()
        return lightState(d, keys)
      end,
      set = function(change)
        place(d, keys, change)
        for _, key in ipairs(keys) do
          lights:changed(key, d.components[key].status())
        end
      end,
      drop = function()
        connected = false
        lights:lost()
      end,
      back = back,
    }
  end

  return r
end

return {
  version = C.RIG_VERSION,
  rigs = {
    shelly_light = {
      rig("shelly_light, a dimmer", { "light:0" }),
      rig("shelly_light, a light that takes no fade time", { "light:0" }, false),
      rig("shelly_light, a relay output", { "switch:0" }),
      rig("shelly_light, a tunable white", { "cct:0" }),
      rig("shelly_light, a color light", { "rgb:0" }),
      rig("shelly_light, color and tunable white as one light", { "rgb:0", "cct:0" }),
      rig("shelly_light, color and tunable white in one component", { "rgbcct:0" }),
    },
  },
}
