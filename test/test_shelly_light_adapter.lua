-- Tests for src/shelly/light_adapter.lua: a Shelly light's facts in the light library's terms, its STATE as a
-- report, and the library's commands as SETs.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_light_adapter.lua

local T = require("testlib")
require("c4_shim")

local Adapter = require("shelly.light_adapter")
local Color = require("lib.light.color")

local proxied = {}
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params }
end

local function cmd(over)
  local c = {
    kind = "change",
    on = true,
    fromOff = false,
    level = 0.5,
    setsLevel = true,
    setsColor = false,
    transitionMs = 0,
    from = { level = 0 },
    colorUnchosen = false,
  }
  for k, v in pairs(over or {}) do
    c[k] = v
  end
  return c
end

T.section("facts")
local dimmer = Adapter:new(5002)
local device = dimmer:declare({ kind = "light", color = false })
T.eq("a dimmer dims, in whole percent", { device.dims, device.levelSteps }, { true, 100 })
T.eq("with no color or whites", { device.color, device.cct }, { false, nil })
T.eq("and fades itself", device.fade.kind, "device")
T.eq("where a command for one aspect re-times the other's fade", device.fade.retimes, true)
T.eq("as long as the proxy asks, with no limit given", device.fade.maxMs, nil)
T.eq("and as short, with no shortest given", device.fade.minMs, nil)
T.eq(
  "never shorter than the device's shortest",
  Adapter:new(5002):declare({ kind = "light", minFadeMs = 500 }).fade.minMs,
  500
)
T.eq(
  "a Gen1 light's fades are capped at its limit",
  Adapter:new(5002):declare({ kind = "light", maxFadeMs = 5000 }).fade.maxMs,
  5000
)
local instant = Adapter:new(5002)
device = instant:declare({ kind = "light", fades = false, maxFadeMs = 5000 })
T.eq(
  "a light that doesn't fade changes at once, however long a fade the proxy asks",
  device.fade,
  { kind = "own", own = { onMs = 0, offMs = 0, changeMs = 0 }, maxMs = 5000 }
)
T.eq("while one that says it fades does", instant:declare({ kind = "light", fades = true }).fade.kind, "device")
local strip = Adapter:new(5002)
device = strip:declare({ kind = "rgbcct", color = true, minK = 2700, maxK = 6500 })
T.eq("a strip has color and its Kelvin range", { device.color, device.cct }, { true, { minK = 2700, maxK = 6500 } })

T.section("reports")
local report = dimmer:report({ on = true, brightness = 40, rgb = { 255, 0, 0 } })
T.eq("on and level from brightness", { report.kind, report.on, report.level }, { "push", true, 0.4 })
T.eq("no color on a dimmer, whatever the state holds", report.color, nil)
report = strip:report({ on = true, brightness = 100, ct = 3000 })
T.eq("a white by its Kelvin", { report.color.mode, report.color.kelvin }, { "cct", 3000 })
local x, y = Color.kelvinToXY(3000)
T.truthy("at its point", math.abs(report.color.x - x) < 1e-6 and math.abs(report.color.y - y) < 1e-6)
report = strip:report({ on = false, brightness = 20, rgb = { 0, 0, 255 } })
T.eq("a color as xy", report.color.mode, "xy")
T.eq("off keeps its level", { report.on, report.level }, { false, 0.2 })
report = strip:report({ on = true, brightness = 20, rgb = { 0, 0, 0 } })
T.eq("black is no color", report.color, nil)

T.section("commands")
local function sent()
  local last = proxied[#proxied]
  return last and last.command, last and DeserializeSafe(last.params.body)
end
proxied = {}
dimmer:send(cmd({ level = 0.25, transitionMs = 1500 }))
local command, body = sent()
T.eq("a level goes as SET", command, "ENTITY_COMMAND")
T.eq("in percent, over its time in seconds", body, { on = true, brightness = 25, seconds = 1.5 })
dimmer:send(cmd({ on = false, level = 0.25 }))
_, body = sent()
T.eq("an off sends no brightness", body, { on = false })
proxied = {}
dimmer:send(cmd({ setsLevel = false, setsColor = true, color = { x = 0.3, y = 0.3, mode = "xy" } }))
T.eq("a color on a dimmer sends nothing", #proxied, 0)
strip:send(cmd({ setsLevel = false, setsColor = true, color = { x = 0.4, y = 0.4, mode = "cct", kelvin = 3500 } }))
_, body = sent()
T.eq("a white goes by its Kelvin, with no level", body, { on = true, ct = 3500 })
strip:send(cmd({ setsLevel = false, setsColor = true, on = false, color = { x = 0.7, y = 0.3, mode = "xy" } }))
_, body = sent()
T.eq("a color sent while off stays off", body.on, false)
T.truthy("as red, green and blue in 0 to 255", body.rgb and body.rgb[1] == 255 and body.rgb[3] < 128)
proxied = {}
strip:send(cmd({ setsLevel = false, setsColor = false }))
T.eq("a command that sets nothing sends nothing", #proxied, 0)
strip:refresh()
T.eq("refresh asks for the state", proxied[#proxied].command, "REFRESH_STATE")

T.finish()
