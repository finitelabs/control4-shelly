--- The Shelly Light's adapter to the light library (lib.light): it turns the library's commands into SET messages to
--- the Shelly driver, and the Shelly driver's STATE messages into reports (shelly.light_protocol). It keeps the facts
--- of the light it was last told, and no level, color or on of the light's.

require("lib.utils")
local Color = require("lib.light.color")
local Protocol = require("shelly.light_protocol")

-- Shelly sets brightness in whole percent.
local LEVEL_STEPS = 100

--- @class ShellyLightAdapter : LightAdapter
--- @field binding integer The connection to the Shelly driver.
--- @field info ShellyLightInfo|nil The light's facts, as last told.
local Adapter = {}
Adapter.__index = Adapter

--- Create an adapter that has no facts of the light until declare() takes them.
--- @param binding integer The connection to the Shelly driver.
--- @return ShellyLightAdapter adapter
function Adapter:new(binding)
  return setmetatable({ binding = binding, info = nil }, self)
end

--- Take the light's facts, and give them in the library's terms.
--- @param info ShellyLightInfo
--- @return LightDevice device
function Adapter:declare(info)
  self.info = info
  local minK, maxK = tointeger(info.minK), tointeger(info.maxK)
  local maxMs = tointeger(info.maxFadeMs)
  -- A Shelly stops a running fade when a call leaves its value out, so the Shelly driver names that value in each
  -- call, and the fade then runs on over that call's time: a command for one aspect re-times the other.
  local fade = {
    kind = "device",
    curve = "linear",
    retimes = true,
    maxMs = maxMs,
    minMs = tointeger(info.minFadeMs),
  }
  if info.fades == false then
    fade = { kind = "own", own = { onMs = 0, offMs = 0, changeMs = 0 }, maxMs = maxMs }
  end
  return {
    dims = info.dims ~= false,
    color = info.color == true,
    cct = minK and maxK and { minK = minK, maxK = maxK } or nil,
    colorWhileOff = "send",
    levelSteps = LEVEL_STEPS,
    fade = fade,
  }
end

--- @param state ShellyLightState
--- @return LightColor|nil
local function colorOf(state)
  local kelvin = tonumber(state.ct)
  if kelvin and kelvin > 0 then
    local x, y = Color.kelvinToXY(kelvin)
    return x and y and { x = x, y = y, mode = "cct", kelvin = round(kelvin) } or nil
  end
  local rgb = state.rgb
  if type(rgb) == "table" then
    local x, y =
      Color.rgbToXY((tonumber(rgb[1]) or 0) / 255, (tonumber(rgb[2]) or 0) / 255, (tonumber(rgb[3]) or 0) / 255)
    return x and y and { x = x, y = y, mode = "xy" } or nil
  end
  return nil
end

--- The report a STATE makes.
--- @param state ShellyLightState
--- @return LightReport report
function Adapter:report(state)
  local brightness = tonumber(state.brightness)
  local report = { kind = "push", on = state.on == true }
  if brightness then
    report.level = InRange(brightness, 0, 100) / 100
  end
  if self.info and (self.info.color or self.info.minK) then
    report.color = colorOf(state)
  end
  return report
end

--- The fields a color goes out in, or nil where the light can't show it.
--- @param color LightColor
--- @return table|nil fields
function Adapter:colorFields(color)
  local info = self.info or {}
  if color.mode == "cct" and info.minK then
    local kelvin = color.kelvin or Color.kelvin(color.x, color.y)
    return kelvin and { ct = round(kelvin) } or nil
  end
  if info.color then
    local r, g, b = Color.xyToRGB(color.x, color.y)
    return {
      rgb = { round(r * 255), round(g * 255), round(b * 255) },
    }
  end
  return nil
end

--- The SET a command goes out as, or nil where it has nothing for the light.
--- @param cmd LightCommand
--- @return ShellyLightSet|nil body
function Adapter:body(cmd)
  local body = { on = cmd.on }
  local sends = false
  if cmd.setsLevel then
    if cmd.on then
      body.brightness = cmd.level * 100
    end
    sends = true
  end
  local fields = cmd.setsColor and cmd.color and self:colorFields(cmd.color)
  if fields then
    for k, v in pairs(fields) do
      body[k] = v
    end
    sends = true
  end
  if not sends then
    return nil
  end
  if (cmd.transitionMs or 0) > 0 then
    body.seconds = cmd.transitionMs / 1000
  end
  return body
end

--- Send a command to the Shelly driver; one that changes neither level nor color isn't sent.
--- @param cmd LightCommand
function Adapter:send(cmd)
  local body = self:body(cmd)
  if body then
    SendToProxy(self.binding, Protocol.SET, { body = SerializeSafe(body) })
  end
end

--- Ask the Shelly driver for the light's state.
function Adapter:refresh()
  SendToProxy(self.binding, Protocol.REFRESH, {}, "NOTIFY")
end

--- The Shelly Light has no page of its own to show the level on.
function Adapter:show() end

return Adapter
