-- Tests for Gen1 color and white lights through src/shelly/lights.lua: what an RGBW2 or a bulb reports reaches its
-- Shelly Light in the shapes a Gen2 light gives, and a Shelly Light's SET becomes the Gen1 request that does it.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_gen1_lights.lua

local T = require("testlib")
require("c4_shim")

local bindings = require("lib.bindings")
local deferred = require("deferred")
local Gen1 = require("shelly.gen1")
local Lights = require("shelly.lights")

local proxied = {}
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params }
end
local function stateTo(id)
  for i = #proxied, 1, -1 do
    if proxied[i].id == id and proxied[i].command == "STATE" then
      return DeserializeSafe(proxied[i].params.light), DeserializeSafe(proxied[i].params.state)
    end
  end
end

-- The device the lights belong to, and the Gen1 request each call becomes.
local device = {}
local paths = {}
local lights = Lights:new(function(method, params)
  paths[#paths + 1] = Gen1.request(method, params, device.shelly, device.settings) or ("none for " .. method)
  return deferred.new():resolve(nil)
end, function()
  return true
end)

local function load(shelly, settings, raw)
  device.shelly, device.settings = shelly, settings
  lights:sync(Gen1.config(settings, raw, shelly), Gen1.status(raw, settings, shelly))
end

local function set(binding, body)
  paths = {}
  RFP[binding.bindingId](binding.bindingId, "SET", { body = SerializeSafe(body) })
  return paths
end

T.section("an RGBW2 in color")
local RGBW2 = { type = "SHRGBW2", num_meters = 1 }
local color = { mode = "color", lights = { { name = "Strip" } } }
load(RGBW2, color, {
  lights = { { ison = true, mode = "color", red = 255, green = 128, blue = 0, white = 0, gain = 60 } },
  meters = { { power = 9, is_valid = true } },
})
local strip = bindings:getDynamicBinding("light", "rgbw:0")
T.truthy("one Shelly Light for the color light", strip)
local info, state = stateTo(strip.bindingId)
T.eq("it shows color", info.color, true)
T.eq("on at the gain, in its color", { state.on, state.brightness, state.rgb }, { true, 60, { 255, 128, 0 } })
T.eq("its power", state.power, 9)
T.eq(
  "a color goes to /color with the white channel off",
  set(strip, { on = true, rgb = { 0, 0, 255 }, brightness = 40, seconds = 1 })[1],
  "/color/0?turn=on&red=0&green=0&blue=255&white=0&gain=40&transition=1000"
)
T.eq("off", set(strip, { on = false })[1], "/color/0?turn=off")

T.section("the same RGBW2 in white")
local white = { mode = "white", lights = { { name = "Cove" }, {}, {}, {} } }
local channel = { ison = false, mode = "white", brightness = 100 }
load({ type = "SHRGBW2", num_meters = 4 }, white, {
  lights = { { ison = true, mode = "white", brightness = 35 }, channel, channel, channel },
  meters = { { power = 3, is_valid = true }, {}, {}, {} },
})
local cove = bindings:getDynamicBinding("light", "light:0")
T.truthy("a Shelly Light per channel", cove and bindings:getDynamicBinding("light", "light:3"))
_, state = stateTo(cove.bindingId)
T.eq("each dimmed", { state.on, state.brightness }, { true, 35 })
T.eq("set at /white", set(cove, { on = true, brightness = 80 })[1], "/white/0?turn=on&brightness=80")

T.section("a Duo")
load({ type = "SHBDUO-1", num_meters = 1 }, { lights = { { name = "Lamp" } } }, {
  lights = { { ison = true, brightness = 50, white = 40, temp = 3000 } },
  meters = { { power = 4, total = 60, is_valid = true } },
})
local lamp = bindings:getDynamicBinding("light", "cct:0")
T.truthy("a Shelly Light for the tunable white", lamp)
info, state = stateTo(lamp.bindingId)
T.eq("its range", { info.minK, info.maxK }, { 2700, 6500 })
T.eq("its white", { state.on, state.brightness, state.ct }, { true, 50, 3000 })
T.eq(
  "a white goes to /light, kept to its range",
  set(lamp, { on = true, ct = 10000, brightness = 20 })[1],
  "/light/0?turn=on&brightness=20&temp=6500"
)

T.finish()
