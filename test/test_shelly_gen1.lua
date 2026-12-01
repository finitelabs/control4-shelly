-- Tests for src/shelly/gen1.lua: what a Gen1 device reports turned into the Gen2 shapes the
-- driver reads, the Gen2 calls turned into Gen1 requests, and presses into button events.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_gen1.lua

local T = require("testlib")
require("c4_shim")
local Gen1 = require("shelly.gen1")

local SHELLY_25 =
  { type = "SHSW-25", mac = "02000000B001", auth = false, fw = "20230913-112003/v1.14.0-gcb84623", num_meters = 2 }

local function relaySettings(mode)
  return {
    device = { hostname = "shellyswitch25-02000000B001" },
    name = "Hall",
    mode = mode or "relay",
    alt_modes = { mode == "roller" and "relay" or "roller" },
    relays = { { name = "Ceiling", btn_type = "toggle" }, { name = "", btn_type = "momentary" } },
    rollers = { { button_type = "momentary" } },
    coiot = { enabled = true, peer = "" },
  }
end

local function relayStatus()
  return {
    relays = { { ison = true, source = "input" }, { ison = false, source = "http" } },
    meters = { { power = 12.5, total = 600, is_valid = true }, { power = 0, total = 0, is_valid = true } },
    inputs = { { input = 1, event = "", event_cnt = 0 }, { input = 0, event = "S", event_cnt = 3 } },
    wifi_sta = { connected = true, ip = "192.0.2.21", rssi = -55 },
    uptime = 100,
    update = { has_update = true, new_version = "20240101-000000/v1.14.1-gabc", old_version = SHELLY_25.fw },
  }
end

T.section("version and support")
do
  T.eq("version from a firmware id", Gen1.version(SHELLY_25.fw), "1.14.0")
  T.eq("a beta keeps its tag", Gen1.version("20240101-000000/v1.14.1-rc1-gab12cd"), "1.14.1-rc1")
  T.eq("a bare version", Gen1.version("v1.9.3"), "1.9.3")
  T.eq("nothing from nothing", Gen1.version(nil), nil)
  T.truthy("1.14.0 has actions", Gen1.atLeast("1.14.0", Gen1.ACTIONS_FIRMWARE))
  T.falsy("1.7.1 has none", Gen1.atLeast("1.7.1", Gen1.ACTIONS_FIRMWARE))
  T.truthy("1.10.0 is at least 1.8.0", Gen1.atLeast("1.10.0", "1.8.0"))
  T.truthy("the 2.5 is supported", Gen1.supported("SHSW-25"))
  for _, model in ipairs({ "SHRGBW2", "SHCB-1", "SHBDUO-1", "SHVIN-1" }) do
    T.truthy(model .. " is supported", Gen1.supported(model))
  end
  T.falsy("the first Bulb waits until it is tested", Gen1.supported("SHBLB-1"))
  T.falsy("the RGBW", Gen1.supported("SHRGBW"))
  for _, id in ipairs({ "shellyrgbw2-AABBCC", "shellycolorbulb-AABBCC", "ShellyBulbDuo-AABBCC", "ShellyVintage-AABBCC" }) do
    T.truthy("a found " .. id .. " is", Gen1.supportedId(id))
  end
  T.falsy("a found first Bulb is not yet", Gen1.supportedId("shellybulb-AABBCC"))
  T.truthy("a found 2.5 is supported", Gen1.supportedId("shellyswitch25-02000000B001"))
  T.truthy("a found Plug S is supported", Gen1.supportedId("shellyplug-s-AABBCC"))
  T.truthy("a found Door/Window 2 is", Gen1.supportedId("shellydw2-AABBCC"))
  T.falsy("a found i3 is not yet", Gen1.supportedId("shellyix3-AABBCC"))
  for _, model in ipairs({ "SHSW-1", "SHSW-PM", "SHSW-25", "SHDM-2", "SHPLG-S" }) do
    T.truthy(model .. " is supported", Gen1.supported(model))
  end
  for _, model in ipairs({ "SHSW-L", "SHSW-21", "SHDM-1", "SHPLG-1", "SHPLG2-1", "SHPLG-U1", "SHIX3-1", "SHUNI-1" }) do
    T.falsy(model .. " is not yet, as it is untested", Gen1.supported(model))
  end
  for _, id in ipairs({
    "shelly1l-AABBCC",
    "shellyswitch-AABBCC",
    "shellydimmer-AABBCC",
    "shellyplug-AABBCC",
    "shellyix3-AABBCC",
    "shellyuni-AABBCC",
  }) do
    T.falsy(id .. " is not yet", Gen1.supportedId(id))
  end
  T.truthy("a found Dimmer 2 is", Gen1.supportedId("shellydimmer2-AABBCC"))
end

T.section("info")
do
  local info = Gen1.info(SHELLY_25, relaySettings())
  T.eq("gen", info.gen, 1)
  T.eq("app", info.app, "Shelly25")
  T.eq("ver", info.ver, "1.14.0")
  T.eq("mac", info.mac, "02000000B001")
  T.eq("a device with modes has a profile", info.profile, "relay")
  local one = Gen1.info({ type = "SHSW-1", mac = "02000000B003", fw = "x/v1.14.0" }, { device = {} })
  T.eq("one with a single mode has none", one.profile, nil)
end

T.section("relay mode")
do
  local settings, raw = relaySettings(), relayStatus()
  local config = Gen1.config(settings, raw)
  T.eq("a switch per relay, with its name", config["switch:0"], { id = 0, name = "Ceiling" })
  T.eq("an empty name is none", config["switch:1"].name, nil)
  T.eq("no cover in relay mode", config["cover:0"], nil)
  T.eq("a toggle input is a switch", config["input:0"].type, "switch")
  T.eq("a momentary input is a button", config["input:1"].type, "button")
  local status = Gen1.status(raw, settings, SHELLY_25)
  T.eq("on", status["switch:0"].output, true)
  T.eq("power", status["switch:0"].apower, 12.5)
  T.eq("watt-minutes to watt-hours", status["switch:0"].aenergy.total, 10)
  T.eq("input state", status["input:0"].state, true)
  T.eq("signal", status.wifi.rssi, -55)
  T.eq("uptime", status.sys.uptime, 100)
  T.eq("an offered update", status.sys.available_updates, { stable = { version = "1.14.1" } })
end

T.section("a device that doesn't measure power has none")
do
  local raw = relayStatus()
  raw.meters = { { power = 0, is_valid = true } }
  local status = Gen1.status(raw, relaySettings(), { type = "SHSW-1", num_meters = 0 })
  T.eq("no power", status["switch:0"].apower, nil)
  T.eq("no energy", status["switch:0"].aenergy, nil)
end

T.section("roller mode")
do
  local settings = relaySettings("roller")
  local raw = relayStatus()
  raw.rollers = { { state = "stop", current_pos = 40, positioning = true, power = 0, last_direction = "open" } }
  local config = Gen1.config(settings, raw)
  T.eq("a cover", config["cover:0"], { id = 0 })
  T.eq("no switches in roller mode, though /status still lists relays", config["switch:0"], nil)
  T.eq("inputs follow the roller's button type", config["input:0"].type, "button")
  local status = Gen1.status(raw, settings, SHELLY_25)
  T.eq("no switch status either", status["switch:0"], nil)
  T.eq("stopped part way", status["cover:0"].state, "stopped")
  T.eq("its position", status["cover:0"].current_pos, 40)
  T.eq("it can be positioned", status["cover:0"].pos_control, true)
  T.eq("opening", Gen1.cover({ state = "open", positioning = true, current_pos = 40 }).state, "opening")
  T.eq("closing", Gen1.cover({ state = "close", positioning = true, current_pos = 40 }).state, "closing")
  T.eq("open at 100", Gen1.cover({ state = "stop", positioning = true, current_pos = 100 }).state, "open")
  T.eq("closed at 0", Gen1.cover({ state = "stop", positioning = true, current_pos = 0 }).state, "closed")
  T.eq("calibrating", Gen1.cover({ state = "stop", calibrating = true }).state, "calibrating")
  local raw0 = Gen1.cover({ state = "stop", positioning = false, current_pos = 0 })
  T.eq("an uncalibrated roller has no position", raw0.current_pos, nil)
  T.eq("and says only stopped", raw0.state, "stopped")
end

T.section("dimmer")
do
  local settings = { lights = { { name = "Den", btn_type = "one_button" } } }
  local raw = {
    lights = { { ison = true, brightness = 42, source = "http" } },
    meters = { { power = 30, total = 120, is_valid = true } },
    inputs = { { input = 0, event = "", event_cnt = 0 }, { input = 0, event = "", event_cnt = 0 } },
  }
  local config = Gen1.config(settings, raw)
  T.eq("a light", config["light:0"], { id = 0, name = "Den" })
  T.eq("one_button inputs are buttons", config["input:1"].type, "button")
  local status = Gen1.status(raw, settings, { type = "SHDM-2", num_meters = 1 })
  T.eq("on", status["light:0"].output, true)
  T.eq("brightness", status["light:0"].brightness, 42)
  T.eq("power", status["light:0"].apower, 30)
end

local RGBW2 = { type = "SHRGBW2", mac = "02000000B003", fw = "x/v1.14.0", num_meters = 1 }

local function rgbw2Light(extra)
  local light = {
    ison = true,
    source = "http",
    mode = "color",
    red = 255,
    green = 64,
    blue = 0,
    white = 0,
    gain = 70,
    effect = 0,
    transition = 0,
  }
  for k, v in pairs(extra or {}) do
    light[k] = v
  end
  return light
end

T.section("RGBW2 in color")
do
  local settings = { mode = "color", lights = { { name = "Strip" } } }
  local raw = { lights = { rgbw2Light() }, meters = { { power = 8.5, is_valid = true } }, inputs = {} }
  local config = Gen1.config(settings, raw, RGBW2)
  T.eq("one color light with a white channel", config["rgbw:0"], { id = 0, name = "Strip" })
  T.eq("no dimmed light", config["light:0"], nil)
  local status = Gen1.status(raw, settings, RGBW2)
  local light = status["rgbw:0"]
  T.eq("on", light.output, true)
  T.eq("its level is the gain", light.brightness, 70)
  T.eq("its color", light.rgb, { 255, 64, 0 })
  T.eq("its white", light.white, 0)
  T.eq("power", light.apower, 8.5)
  T.eq("no dimmed light", status["light:0"], nil)
  local info = Gen1.info(RGBW2, settings)
  T.eq("it has modes even when /settings lists no others", info.profile, "color")
  local profiles = Gen1.profiles(settings, RGBW2).profiles
  T.truthy("color", profiles.color)
  T.truthy("white", profiles.white)
  T.eq(
    "a color, with its level as the gain",
    Gen1.request(
      "RGBW.Set",
      { id = 0, on = true, rgb = { 10, 20, 30 }, white = 0, brightness = 55, transition_duration = 2 },
      RGBW2,
      settings
    ),
    "/color/0?turn=on&red=10&green=20&blue=30&white=0&gain=55&transition=2000"
  )
  T.eq(
    "values past the device's range are cut to it",
    Gen1.request(
      "RGBW.Set",
      { id = 0, on = true, rgb = { 300, -5, 30 }, white = 999, brightness = 120, transition_duration = 30 },
      RGBW2,
      settings
    ),
    "/color/0?turn=on&red=255&green=0&blue=30&white=255&gain=100&transition=5000"
  )
  T.eq("off", Gen1.request("RGBW.Set", { id = 0, on = false }, RGBW2, settings), "/color/0?turn=off")
  T.eq("no dimmed light to set in color", Gen1.request("Light.Set", { id = 0, on = true }, RGBW2, settings), nil)
end

T.section("RGBW2 in white")
do
  local settings = { mode = "white", lights = { {}, { name = "Cove" }, {}, {} } }
  local channel = { ison = false, mode = "white", brightness = 30 }
  local raw = {
    lights = { channel, { ison = true, mode = "white", brightness = 80 }, channel, channel },
    meters = { { power = 0, is_valid = true }, { power = 4, is_valid = true }, {}, {} },
  }
  local shelly = { type = "SHRGBW2", num_meters = 4 }
  local config = Gen1.config(settings, raw, shelly)
  for i = 0, 3 do
    T.truthy("dimmed channel " .. i, config["light:" .. i])
  end
  T.eq("no color light", config["rgbw:0"], nil)
  T.eq("its name", config["light:1"].name, "Cove")
  local status = Gen1.status(raw, settings, shelly)
  T.eq("on", status["light:1"].output, true)
  T.eq("its level", status["light:1"].brightness, 80)
  T.eq("its power", status["light:1"].apower, 4)
  T.eq(
    "a channel is set at /white",
    Gen1.request("Light.Set", { id = 2, on = true, brightness = 40 }, shelly, settings),
    "/white/2?turn=on&brightness=40"
  )
  T.eq("no color to set in white", Gen1.request("RGBW.Set", { id = 0, on = true }, shelly, settings), nil)
  T.eq("back to color", Gen1.request("Shelly.SetProfile", { name = "color" }, shelly, settings), "/settings?mode=color")
end

T.section("Duo: tunable white")
do
  local duo = { type = "SHBDUO-1", num_meters = 1 }
  local settings = { lights = { { name = "Lamp" } } }
  local raw = {
    lights = { { ison = true, brightness = 60, white = 50, temp = 4000, transition = 0 } },
    meters = { { power = 5, total = 600, is_valid = true } },
  }
  local config = Gen1.config(settings, raw, duo)
  T.eq("a tunable white with its range", config["cct:0"], { id = 0, name = "Lamp", ct_range = { 2700, 6500 } })
  local status = Gen1.status(raw, settings, duo)
  T.eq("its level", status["cct:0"].brightness, 60)
  T.eq("its white", status["cct:0"].ct, 4000)
  T.eq("its energy in Wh", status["cct:0"].aenergy.total, 10)
  T.eq(
    "a white, kept to its range",
    Gen1.request("CCT.Set", { id = 0, on = true, brightness = 30, ct = 9000, transition_duration = 1 }, duo, settings),
    "/light/0?turn=on&brightness=30&temp=6500&transition=1000"
  )
  T.eq(
    "and at its warm end",
    Gen1.request("CCT.Set", { id = 0, on = true, ct = 2000 }, duo, settings),
    "/light/0?turn=on&temp=2700"
  )
  T.eq("no modes", Gen1.profiles(settings, duo), { profiles = {} })
end

T.section("Duo RGBW: color or tunable white")
do
  local bulb = { type = "SHCB-1", num_meters = 1 }
  local color = { mode = "color", lights = { { name = "Globe" } } }
  local white = { mode = "white", lights = { { name = "Globe" } } }
  local raw = {
    lights = {
      {
        ison = true,
        mode = "white",
        red = 0,
        green = 0,
        blue = 255,
        white = 0,
        gain = 40,
        brightness = 90,
        temp = 3500,
      },
    },
    meters = { { power = 6, is_valid = true } },
  }
  T.eq("in color it is a color light", Gen1.config(color, raw, bulb)["rgbw:0"], { id = 0, name = "Globe" })
  T.eq(
    "in white a tunable white",
    Gen1.config(white, raw, bulb)["cct:0"],
    { id = 0, name = "Globe", ct_range = { 3000, 6500 } }
  )
  local inColor = Gen1.status(raw, color, bulb)["rgbw:0"]
  T.eq("its color level is the gain", inColor.brightness, 40)
  T.eq("its color", inColor.rgb, { 0, 0, 255 })
  local inWhite = Gen1.status(raw, white, bulb)["cct:0"]
  T.eq("its white level", inWhite.brightness, 90)
  T.eq("its white", inWhite.ct, 3500)
  T.eq(
    "a color is set at /light",
    Gen1.request("RGBW.Set", { id = 0, on = true, rgb = { 1, 2, 3 }, white = 0 }, bulb, color),
    "/light/0?turn=on&mode=color&red=1&green=2&blue=3&white=0"
  )
  T.eq(
    "a white, kept to its range",
    Gen1.request("CCT.Set", { id = 0, on = true, ct = 2700 }, bulb, white),
    "/light/0?turn=on&mode=white&temp=3000"
  )
  T.truthy("it has modes", Gen1.profiles(white, bulb).profiles.color)
  T.eq("a reading in the settings' mode agrees", Gen1.otherMode(bulb, white, raw), nil)
  T.eq("one in another mode says which", Gen1.otherMode(bulb, color, raw), "white")
  T.eq("a model without modes never differs", Gen1.otherMode({ type = "SHDM-2" }, { mode = "x" }, raw), nil)
  T.eq("without lights", Gen1.withoutLights(raw).lights, nil)
end

T.section("Vintage: one dimmed light")
do
  local vintage = { type = "SHVIN-1", num_meters = 1 }
  local settings = { lights = { { name = "Pendant" } } }
  local raw = { lights = { { ison = true, brightness = 25 } }, meters = { { power = 2, is_valid = true } } }
  T.eq("a dimmed light", Gen1.config(settings, raw, vintage)["light:0"], { id = 0, name = "Pendant" })
  T.eq("its level", Gen1.status(raw, settings, vintage)["light:0"].brightness, 25)
  T.eq(
    "set at /light",
    Gen1.request("Light.Set", { id = 0, on = true, brightness = 25 }, vintage, settings),
    "/light/0?turn=on&brightness=25"
  )
end

T.section("requests")
do
  T.eq("on", Gen1.request("Switch.Set", { id = 1, on = true }), "/relay/1?turn=on")
  T.eq(
    "on for a time",
    Gen1.request("Switch.Set", { id = 0, on = true, toggle_after = 30 }),
    "/relay/0?turn=on&timer=30"
  )
  T.eq("off", Gen1.request("Switch.Set", { id = 0, on = false }), "/relay/0?turn=off")
  T.eq("toggle", Gen1.request("Switch.Toggle", { id = 0 }), "/relay/0?turn=toggle")
  T.eq("open", Gen1.request("Cover.Open", { id = 0 }), "/roller/0?go=open")
  T.eq("close", Gen1.request("Cover.Close", { id = 0 }), "/roller/0?go=close")
  T.eq("stop", Gen1.request("Cover.Stop", { id = 0 }), "/roller/0?go=stop")
  T.eq("go to", Gen1.request("Cover.GoToPosition", { id = 0, pos = 42.6 }), "/roller/0?go=to_pos&roller_pos=43")
  T.eq("no tilt on Gen1", Gen1.request("Cover.GoToPosition", { id = 0, slat_pos = 10 }), nil)
  T.eq("calibrate", Gen1.request("Cover.Calibrate", { id = 0 }), "/roller/0/calibrate")
  T.eq(
    "dim with a fade in milliseconds",
    Gen1.request("Light.Set", { id = 0, on = true, brightness = 40, transition_duration = 1.5 }),
    "/light/0?turn=on&brightness=40&transition=1500"
  )
  T.eq("light off", Gen1.request("Light.Set", { id = 0, on = false }), "/light/0?turn=off")
  T.eq(
    "a fade longer than a Gen1 dimmer takes is cut to its longest",
    Gen1.request("Light.Set", { id = 0, on = true, transition_duration = 60 }),
    "/light/0?turn=on&transition=5000"
  )
  T.eq("restart", Gen1.request("Shelly.Reboot"), "/reboot")
  T.eq("mode", Gen1.request("Shelly.SetProfile", { name = "roller" }), "/settings?mode=roller")
  T.eq("update", Gen1.request("Shelly.Update", { stage = "stable" }), "/ota?update=true")
  T.eq("beta", Gen1.request("Shelly.Update", { stage = "beta" }), "/ota?beta=true")
  T.eq("no Gen1 request for RGB", Gen1.request("RGB.Set", { id = 0 }), nil)
  T.eq(
    "values are encoded",
    Gen1.url("/x", { { "u", "http://a/b?k=1&c=2" } }),
    "/x?u=http%3A%2F%2Fa%2Fb%3Fk%3D1%26c%3D2"
  )
  T.eq("names are not", Gen1.url("/x", { { "urls[]", "a b" } }), "/x?urls[]=a%20b")
end

T.section("profiles and updates")
do
  local profiles = Gen1.profiles(relaySettings())
  T.truthy("relay", profiles.profiles.relay)
  T.truthy("roller", profiles.profiles.roller)
  T.eq("none on a device with one mode", Gen1.profiles({}), { profiles = {} })
  T.eq(
    "nothing offered",
    Gen1.updates({ has_update = false, new_version = SHELLY_25.fw, old_version = SHELLY_25.fw }),
    {}
  )
  T.eq(
    "a beta",
    Gen1.updates({ has_update = false, old_version = SHELLY_25.fw, beta_version = "x/v1.15.0-beta1-gaa" }),
    { beta = { version = "1.15.0-beta1" } }
  )
end

T.section("the payload of a CoIoT datagram")
do
  T.eq("past header, token and options", Gen1.coapPayload("\82\30\255\0\170\187\34\255\255\255{}"), "{}")
  T.eq("an extended option", Gen1.coapPayload("\80\30\0\0\208\1" .. "\255{}"), "{}")
  T.eq("a long option", Gen1.coapPayload("\80\30\0\0\13\5" .. string.rep("\255", 18) .. "\255{}"), "{}")
  T.eq("no payload", Gen1.coapPayload("\80\30\0\0"), nil)
  T.eq("not CoAP version 1", Gen1.coapPayload("\144\30\0\0\255{}"), nil)
  T.eq("a reserved nibble", Gen1.coapPayload("\80\30\0\0\240\255{}"), nil)
  T.eq("an option past the end", Gen1.coapPayload("\80\30\0\0\13"), nil)
end

T.section("presses become button events")
do
  local before = { inputs = { { event = "S", event_cnt = 3 }, { event = "", event_cnt = 0 } } }
  local function after(event, count)
    return { inputs = { { event = event, event_cnt = count }, { event = "", event_cnt = 0 } } }
  end
  local function names(events)
    local out = {}
    for _, e in ipairs(events) do
      out[#out + 1] = e.component .. " " .. e.event
    end
    return out
  end
  T.eq("no change, no event", Gen1.events(before, after("S", 3)), {})
  T.eq("a short press", names(Gen1.events(before, after("S", 4))), { "input:0 btn_down", "input:0 btn_up" })
  T.eq(
    "a long press",
    names(Gen1.events(before, after("L", 4))),
    { "input:0 btn_down", "input:0 long_push", "input:0 btn_up" }
  )
  T.eq("a double", names(Gen1.events(before, after("SS", 4))), { "input:0 double_push" })
  T.eq("a triple", names(Gen1.events(before, after("SSS", 4))), { "input:0 triple_push" })
  T.eq("the first reading is taken in silence", Gen1.events(nil, after("S", 9)), {})
  T.eq("a count reset by a restart with no press says nothing", Gen1.events(before, after("", 0)), {})
end

T.finish()
