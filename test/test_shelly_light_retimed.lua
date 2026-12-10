-- Tests for the Shelly Light through the light library, over the Shelly driver's lights and the fake Shelly of
-- test/light_rigs.lua, which stops a level fade where it is when a call leaves the level out, as a real one does:
-- a white picked while a level fades, and a stop after it.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_light_retimed.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local P = require("light_proxy_fake")
local D = require("light_drivers")
local Light = require("lib.light")
local rigs = require("light_rigs").rigs.shelly_light

--- Load a rig's Shelly Light on a new clock behind a new fake proxy, and let it settle online.
--- @param rig table
--- @param state table Where the device starts.
local function fresh(rig, state)
  local clock = F.virtualClock()
  local proxy = P.install(clock, { setup = rig.setup })
  local xml = D.xml(D.root(), rig.folder) or ""
  D.seedProperties(xml)
  local restoreConfig = D.answerConfig(xml)
  local h = { clock = clock, proxy = proxy }
  local before = #Light.made
  h.device = rig.load(h, state)
  if not h.light and #Light.made > before then
    h.light = Light.made[#Light.made]
  end
  clock.run(17000)
  function h.done()
    restoreConfig()
    proxy:restore()
    clock.restore()
  end
  return h
end

--- The device's level in percent, to the nearest one.
local function percent(h)
  local state = h.device.state()
  return state.on and math.floor(state.level * 100 + 0.5) or 0
end

--- A white at `kelvin`, over `rate` ms, as Navigator sends it.
local function white(kelvin, rate)
  local x, y = C4:ColorCCTtoXY(kelvin)
  return {
    LIGHT_COLOR_TARGET_X = x,
    LIGHT_COLOR_TARGET_Y = y,
    LIGHT_COLOR_TARGET_MODE = 1,
    LIGHT_COLOR_TARGET_COLOR_RATE = rate,
  }
end

local tunable
for _, rig in ipairs(rigs) do
  if rig.name:find("tunable white", 1, true) and not rig.name:find("color", 1, true) then
    tunable = rig
  end
end
T.truthy("a tunable white rig", tunable)

T.section("a white picked while a level fades")
do
  local h = fresh(tunable, { on = true, level = 0.2, color = { kelvin = 4000 } })
  local p = h.proxy
  T.eq("starts at its level", percent(h), 20)
  p:send("SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 80, RATE = 10000 })
  h.clock.run(1000)
  local early = percent(h)
  T.check("a second in, the level is a little up", early > 22 and early < 30, early)
  p:send("SET_COLOR_TARGET", white(3000, 2000))
  h.clock.run(5000)
  T.eq("the level still ends where it was asked", percent(h), 80)
  T.eq("in the white picked", h.device.state().color.kelvin, 3000)
  T.eq("as the proxy shows", p.level, 80)
  h.done()
end

T.section("a stop after a white re-timed the level")
do
  local h = fresh(tunable, { on = true, level = 0.2, color = { kelvin = 4000 } })
  local p = h.proxy
  p:send("SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 80, RATE = 10000 })
  h.clock.run(1000)
  -- The white's 2 s is now the level's too: it runs from about 26 to 80 over them.
  p:send("SET_COLOR_TARGET", white(3000, 2000))
  h.clock.run(1000)
  local mid = percent(h)
  T.check("half way through the white's time the level is half way there", mid > 48 and mid < 58, mid)
  p:send("SET_BRIGHTNESS_STOP")
  h.clock.run(5000)
  local at = percent(h)
  T.check("a stop holds the light where it was", math.abs(at - mid) <= 3, T.show({ stopped = at, was = mid }))
  T.check(
    "which is what the proxy shows",
    math.abs((p.level or -9) - at) <= 1,
    T.show({ shown = p.level, device = at })
  )
  h.done()
end

T.finish()
