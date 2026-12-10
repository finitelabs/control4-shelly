-- Tests for Gen1 color and white lights through src/shelly/lights.lua: what an RGBW2 or a bulb reports reaches its
-- Shelly Light in the shapes a Gen2 light gives, and a Shelly Light's SET becomes the Gen1 request that does it.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_gen1_lights.lua

local T = require("testlib")
require("c4_shim")
require("drivers-common-public.global.timer")

local bindings = require("lib.bindings")
local deferred = require("deferred")
local Gen1 = require("shelly.gen1")
local Lights = require("shelly.lights")
local Gen1Connection = require("shelly.gen1_connection")

local proxied = {}
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params }
end
local function stateTo(id)
  for i = #proxied, 1, -1 do
    if proxied[i].id == id and proxied[i].command == "UPDATE_STATE" then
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
  RFP[binding.bindingId](binding.bindingId, "ENTITY_COMMAND", { body = SerializeSafe(body) })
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
T.eq("off", set(strip, { on = false })[1], "/color/0?turn=off&transition=0")
set(strip, { on = true, brightness = 55, seconds = 2 })
T.eq(
  "a color sent while a level fades names the level again",
  set(strip, { on = true, rgb = { 0, 255, 0 }, seconds = 1 })[1],
  "/color/0?turn=on&red=0&green=255&blue=0&white=0&gain=55&transition=1000"
)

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
T.eq("set at /white", set(cove, { on = true, brightness = 80 })[1], "/white/0?turn=on&brightness=80&transition=0")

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
  "/light/0?turn=on&brightness=20&temp=6500&transition=0"
)

-- The same lights fed by a Gen1 connection, as the driver wires them: a sync on each change of settings, a change
-- for each part that differs between readings, and each call made through the connection.
local requests = {}
local refuse = false
local conn
local wired = Lights:new(function(method, params)
  return conn:call(method, params)
end, function()
  return conn:isConnected()
end)
conn = Gen1Connection:new({
  timerPrefix = "G1L",
  onStatus = function() end,
  onSync = function(c)
    wired:sync(c.config, c.status)
  end,
  onChange = function(key, value)
    wired:changed(key, value)
  end,
  get = function(url)
    local d = deferred.new()
    requests[#requests + 1] = { url = url, d = d }
    return d
  end,
})

--- Answer the oldest waiting request whose URL has `pattern`.
local function answer(pattern, body)
  for _, r in ipairs(requests) do
    if not r.done and r.url:find(pattern) then
      r.done = true
      if refuse then
        r.d:reject({ code = 400, error = "HTTP 400" })
      else
        r.d:resolve({ code = 200, body = body })
      end
      return r
    end
  end
  error("no request for " .. pattern)
end
local function waiting(pattern)
  for _, r in ipairs(requests) do
    if not r.done and r.url:find(pattern) then
      return r
    end
  end
end

local function rgbw2Settings(mode)
  local lights = mode == "color" and { { name = "Strip" } } or { {}, {}, {}, {} }
  return { mode = mode, lights = lights, coiot = { enabled = true, peer = "" } }
end
local function rgbw2Status(mode, uptime)
  local lights
  if mode == "color" then
    lights = { { ison = true, mode = "color", red = 0, green = 0, blue = 255, white = 0, gain = 50 } }
  else
    local channel = { ison = false, mode = "white", brightness = 20 }
    lights = { { ison = true, mode = "white", brightness = 70 }, channel, channel, channel }
  end
  return { lights = lights, meters = {}, inputs = {}, uptime = uptime or 100, wifi_sta = { ip = "192.0.2.23" } }
end
local function lightBinding(key)
  return bindings:getDynamicBinding("light", key)
end

T.section("an RGBW2 put in white with Device Mode, and back")
-- The bindings above belong to the lights tested so far: start this device's from none.
wired:sync({}, {})
lights:sync({}, {})
conn:configure("192.0.2.23", "")
answer("/shelly$", { type = "SHRGBW2", mac = "02000000B003", fw = "x/v1.14.0", num_meters = 1 })
answer("/settings$", rgbw2Settings("color"))
answer("/status$", rgbw2Status("color"))
T.truthy("connected", conn:isConnected())
T.truthy("a Shelly Light for the color light", lightBinding("rgbw:0"))
proxied = {}
conn:call("Shelly.SetProfile", { name = "white" })
answer("mode=white", rgbw2Settings("white"))
T.eq("the color light goes with the mode", lightBinding("rgbw:0"), nil)
T.truthy("four dimmed lights come", lightBinding("light:0") and lightBinding("light:3"))
local _, shown = stateTo(lightBinding("light:0").bindingId)
T.eq("which wait for a reading in the new mode", shown, nil)
answer("/status$", rgbw2Status("color"))
T.eq("a reading still in the old mode isn't taken for them", select(2, stateTo(lightBinding("light:0").bindingId)), nil)
T.truthy("and doesn't bring the color light back", lightBinding("rgbw:0") == nil)
conn:read()
answer("/status$", rgbw2Status("white", 5))
-- The mode change restarted it: it is read in full again.
answer("/shelly$", { type = "SHRGBW2", mac = "02000000B003", fw = "x/v1.14.0", num_meters = 1 })
answer("/settings$", rgbw2Settings("white"))
_, shown = stateTo(lightBinding("light:0").bindingId)
T.eq("one in the new mode is", { shown and shown.on, shown and shown.brightness }, { true, 70 })
conn:call("Shelly.SetProfile", { name = "color" })
answer("mode=color", rgbw2Settings("color"))
T.truthy("back in color the color light returns", lightBinding("rgbw:0"))
T.eq("and the dimmed ones go", lightBinding("light:0"), nil)
answer("/status$", rgbw2Status("color"))

T.section("a refused set leaves the light where it is")
local strip2 = lightBinding("rgbw:0")
_, shown = stateTo(strip2.bindingId)
T.eq("shown in its color", shown and shown.rgb, { 0, 0, 255 })
refuse = true
proxied = {}
RFP[strip2.bindingId](strip2.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ on = true, rgb = { 255, 0, 0 } }) })
answer("/color/0", nil)
refuse = false
_, shown = stateTo(strip2.bindingId)
T.eq("the light is told where it still is", shown and shown.rgb, { 0, 0, 255 })

T.section("an RGBW2 put in white in the Shelly app")
conn:read()
answer("/status$", rgbw2Status("white"))
T.truthy("its settings are read again", waiting("/settings$"))
T.truthy("the reading isn't taken under the old mode", lightBinding("rgbw:0") and not lightBinding("light:0"))
answer("/settings$", rgbw2Settings("white"))
T.eq("then the color light goes", lightBinding("rgbw:0"), nil)
_, shown = stateTo(lightBinding("light:0").bindingId)
T.eq("and the dimmed ones show the reading", { shown and shown.on, shown and shown.brightness }, { true, 70 })
conn:stop()

T.section("a settings read that fails is asked again")
conn:configure("192.0.2.23", "")
answer("/shelly$", { type = "SHRGBW2", mac = "02000000B003", fw = "x/v1.14.0", num_meters = 1 })
answer("/settings$", rgbw2Settings("color"))
answer("/status$", rgbw2Status("color"))
conn:read()
answer("/status$", rgbw2Status("white"))
refuse = true
answer("/settings$", nil)
refuse = false
conn:read()
answer("/status$", rgbw2Status("white"))
T.truthy("the next reading in the new mode asks for the settings again", waiting("/settings$"))
answer("/settings$", rgbw2Settings("white"))
T.truthy("and the lights follow", lightBinding("light:0") and not lightBinding("rgbw:0"))
conn:stop()

T.section("an RGBW2 found in another mode than its settings say")
wired:sync({}, {})
proxied = {}
conn:configure("192.0.2.23", "")
answer("/shelly$", { type = "SHRGBW2", mac = "02000000B003", fw = "x/v1.14.0", num_meters = 1 })
answer("/settings$", rgbw2Settings("color"))
answer("/status$", rgbw2Status("white"))
T.eq("its lights aren't read under the settings' mode", select(2, stateTo(lightBinding("rgbw:0").bindingId)), nil)
answer("/settings$", rgbw2Settings("white"))
T.truthy("its settings are read again, and its lights follow", lightBinding("light:0") and not lightBinding("rgbw:0"))
conn:stop()

T.section("a Duo RGBW put in white in the Shelly app")
local function cbSettings(mode)
  return { mode = mode, lights = { { name = "Globe" } }, coiot = { enabled = true, peer = "" } }
end
local function cbStatus(mode)
  return {
    lights = {
      { ison = true, mode = mode, red = 255, green = 0, blue = 0, white = 0, gain = 30, brightness = 80, temp = 2900 },
    },
    meters = {},
    inputs = {},
    uptime = 100,
  }
end
wired:sync({}, {})
conn:configure("192.0.2.27", "")
answer("/shelly$", { type = "SHCB-1", mac = "02000000B00A", fw = "x/v1.14.0", num_meters = 1 })
answer("/settings$", cbSettings("color"))
answer("/status$", cbStatus("color"))
T.truthy("a color light", lightBinding("rgbw:0"))
conn:read()
answer("/status$", cbStatus("white"))
answer("/settings$", cbSettings("white"))
local globe = lightBinding("cct:0")
T.truthy("now a tunable white", globe and not lightBinding("rgbw:0"))
local globeInfo, globeState = stateTo(globe.bindingId)
T.eq("with the white mode's range", { globeInfo.minK, globeInfo.maxK }, { 3000, 6500 })
T.eq("and its white, as the device gives it", globeState.ct, 2900)
RFP[globe.bindingId](globe.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ on = true, ct = 2700 }) })
T.eq(
  "a white is kept to that range, in white mode",
  answer("/light/0", {}).url,
  "http://192.0.2.27/light/0?turn=on&mode=white&temp=3000&transition=0"
)
conn:stop()

T.finish()
