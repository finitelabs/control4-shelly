-- Tests for src/shelly/gen1.lua.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_gen1.lua

local T = require("testlib")

require("c4_shim")

-- Tests for src/shelly/gen1.lua: what a Gen1 device reports turned into the Gen2 shapes the
-- driver reads, the Gen2 calls turned into Gen1 requests, and presses into button events.
do
  local Gen1 = require("shelly.gen1")

  local SHELLY_25 =
    { type = "SHSW-25", mac = "02000000B001", auth = false, fw = "20230913-112003/v1.14.0-gcb84623", num_meters = 2 }

  local function relaySettings(mode)
    return {
      device = { hostname = "shellyswitch25-02000000B001" },
      name = "Hall",
      mode = mode or "relay",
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
      update = {
        status = "pending",
        has_update = true,
        new_version = "20240101-000000/v1.14.1-gabc",
        old_version = SHELLY_25.fw,
      },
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
    for _, id in ipairs({
      "shellyrgbw2-AABBCC",
      "shellycolorbulb-AABBCC",
      "ShellyBulbDuo-AABBCC",
      "ShellyVintage-AABBCC",
    }) do
      T.truthy("a found " .. id .. " is", Gen1.supportedId(id))
    end
    T.truthy("a found 2.5 is supported", Gen1.supportedId("shellyswitch25-02000000B001"))
    T.truthy("a found Plug S is supported", Gen1.supportedId("shellyplug-s-AABBCC"))
    T.truthy("a found Door/Window 2 is", Gen1.supportedId("shellydw2-AABBCC"))
    for _, model in ipairs({ "SHSW-1", "SHSW-PM", "SHSW-25", "SHDM-2", "SHPLG-S" }) do
      T.truthy(model .. " is supported", Gen1.supported(model))
    end
    for _, model in ipairs({ "SHSW-L", "SHPLG-U1", "SHIX3-1", "SHUNI-1", "SHEM", "SHGS-1" }) do
      T.truthy(model .. " is supported", Gen1.supported(model))
    end
    for _, id in ipairs({
      "shelly1l-AABBCC",
      "shellyplug-u1-AABBCC",
      "shellyix3-AABBCC",
      "shellyuni-AABBCC",
      "shellyem-AABBCC",
      "shellygas-AABBCC",
    }) do
      T.truthy("a found " .. id .. " is", Gen1.supportedId(id))
    end
    for model, app in pairs({
      ["SHSW-21"] = "Shelly2",
      ["SHSW-44"] = "Shelly4Pro",
      ["SHEM-3"] = "Shelly3EM",
      ["SHPLG-1"] = "ShellyPlug",
      ["SHPLG2-1"] = "ShellyPlugE",
      ["SHDM-1"] = "ShellyDimmer",
      ["SHDW-1"] = "ShellyDoorWindow",
      ["SHSM-01"] = "ShellySmoke",
      ["SHBLB-1"] = "ShellyBulb",
      ["SHRGBWW-01"] = "ShellyRGBW",
      ["SHSEN-1"] = "ShellySense",
      ["SHAIR-1"] = "ShellyAir",
      ["SHBVIN-1"] = "ShellyVintage",
    }) do
      T.truthy(model .. " is supported", Gen1.supported(model))
      T.eq(model .. "'s app name", Gen1.info({ type = model }, {}).app, app)
    end
    for _, id in ipairs({
      "shellyswitch-AABBCC",
      "shelly4pro-AABBCC",
      "shellyem3-AABBCC",
      "shellyplug-AABBCC",
      "shellyplug-e-AABBCC",
      "shellydimmer-AABBCC",
      "shellydw-AABBCC",
      "shellysmoke-AABBCC",
      "shellybulb-AABBCC",
      "shellyrgbw-AABBCC",
      "shellysense-AABBCC",
      "shellyair-AABBCC",
    }) do
      T.truthy("a found " .. id .. " is", Gen1.supportedId(id))
    end
    T.falsy("a model this driver doesn't know isn't", Gen1.supported("SHSPOT-1"))
    T.falsy("nor one found by a name it doesn't know", Gen1.supportedId("shellyspot-AABBCC"))

    T.truthy("a found Dimmer 2 is", Gen1.supportedId("shellydimmer2-AABBCC"))
    T.truthy("the TRV is", Gen1.supported("SHTRV-01"))
    T.truthy("a found TRV is", Gen1.supportedId("shellytrv-AABBCC"))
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
    T.eq("its own update state", status.sys.update_state, "pending")
  end

  T.section("a device that doesn't measure power has none")
  do
    local raw = relayStatus()
    raw.meters = { { power = 0, is_valid = true } }
    local status = Gen1.status(raw, relaySettings(), { type = "SHSW-1", num_meters = 0 })
    T.eq("no power", status["switch:0"].apower, nil)
    T.eq("no energy", status["switch:0"].aenergy, nil)
  end

  T.section("a meter that can't read")
  do
    local raw = relayStatus()
    raw.meters[1] = { power = 0, total = 0, is_valid = false }
    local shelly = { type = "SHSW-25", num_meters = 2 }
    local status = Gen1.status(raw, relaySettings(), shelly)
    T.eq("no power", status["switch:0"].apower, nil)
    T.eq("no energy", status["switch:0"].aenergy, nil)
    T.eq("but the output still has its meter", status["switch:0"].metered, true)
    T.eq("as one that reads does", status["switch:1"].metered, true)
    shelly.num_meters = 1
    T.eq("an output past the last meter has none", Gen1.status(raw, relaySettings(), shelly)["switch:1"].metered, nil)
    shelly.num_meters = 0
    T.eq("nor any on a device without", Gen1.status(raw, relaySettings(), shelly)["switch:0"].metered, nil)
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
    raw.rollers[1].power = 94
    raw.meters = { { power = 94, total = 6000, is_valid = true }, { power = 0, total = 3000, is_valid = true } }
    status = Gen1.status(raw, settings, SHELLY_25)
    T.eq("the motor's power", status["cover:0"].apower, 94)
    T.eq("and what both its meters counted, one for each direction, in Wh", status["cover:0"].aenergy, { total = 150 })
    raw.meters = { { power = 94, total = 6000, is_valid = true } }
    status = Gen1.status(raw, settings, { type = "SHSW-21", num_meters = 1 })
    T.eq("or its one meter", status["cover:0"].aenergy, { total = 100 })
    raw.meters = { { power = 94, total = 6000, is_valid = true }, { total = 3000, is_valid = false } }
    status = Gen1.status(raw, settings, SHELLY_25)
    T.eq("with none while one of them can't read", status["cover:0"].aenergy, nil)
    local moving = Gen1.cover({ state = "open", positioning = true, current_pos = 40, target_pos = 70 })
    T.eq("where it is and where it goes, as a Gen2 cover says", { moving.current_pos, moving.target_pos }, { 40, 70 })
    T.eq("opening", Gen1.cover({ state = "open", positioning = true, current_pos = 40 }).state, "opening")
    T.eq("closing", Gen1.cover({ state = "close", positioning = true, current_pos = 40 }).state, "closing")
    T.eq("open at 100", Gen1.cover({ state = "stop", positioning = true, current_pos = 100 }).state, "open")
    T.eq("closed at 0", Gen1.cover({ state = "stop", positioning = true, current_pos = 0 }).state, "closed")
    T.eq("calibrating", Gen1.cover({ state = "stop", calibrating = true }).state, "calibrating")
    local raw0 = Gen1.cover({ state = "stop", positioning = false, current_pos = 0 })
    T.eq("an uncalibrated roller has no position", raw0.current_pos, nil)
    T.eq("and says only stopped", raw0.state, "stopped")
  end

  T.section("a roller's position told from the level it goes to")
  do
    local function at(state, pos, target, more)
      local roller = { state = state, positioning = true, current_pos = pos, target_pos = target, given_pos = target }
      for k, v in pairs(more or {}) do
        roller[k] = v
      end
      return roller
    end
    local function read(now, before, sent)
      local roller = Gen1.roller(now, before, sent)
      return { roller.current_pos, roller.target_pos }
    end
    local FIFTY, OTHER = { pos = 50 }, {}
    T.eq("the first of a connection is where it says", read(at("open", 50)), { 50 })
    T.eq("and so is one at rest", read(at("stop", 50), at("open", 0, 50), FIFTY), { 50 })
    T.eq("sent by the driver, it goes there", read(at("open", 50), at("stop", 0), FIFTY), { 0, 50 })
    T.eq("sent by another, too", read(at("open", 50), at("stop", 0)), { 0, 50 })
    T.eq("and still does at the next", read(at("open", 50), at("open", 0, 50)), { 0, 50 })
    T.eq("sent on the same way to another level", read(at("open", 80), at("open", 0, 50)), { 0, 80 })
    T.eq("opened or closed, it is where it was last", read(at("close", 100), at("stop", 100)), { 100 })
    T.eq("turned, it is where it turned", read(at("close", 47), at("open", 0)), { 47 })
    T.eq("with no level left to go to", read(at("close", 47), at("open", 0, 80), { pos = 80 }), { 47 })
    T.eq("unless the driver sent it there", read(at("close", 50), at("open", 20, 80), FIFTY), { 20, 50 })
    T.eq("opened by the driver on its way to a level", read(at("open", 50), at("open", 0, 50), OTHER), { 0 })
    T.eq(
      "not calibrated, it is left as it is",
      read(at("open", 50, nil, { positioning = false }), at("stop", 0)),
      { 50 }
    )
    T.eq("nor while it calibrates", read(at("open", 50, nil, { calibrating = true }), at("stop", 0)), { 50 })
    T.eq("a reading with no roller in it is none", Gen1.roller(nil, at("stop", 0)), nil)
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
    T.eq("a reading that says nothing of its load says nothing", status["light:0"].flags, nil)
    T.eq("nor of learning it", status["light:0"].calibration, nil)
  end

  T.section("dimmer: learning its load")
  do
    local DIMMER2 = { type = "SHDM-2", num_meters = 1 }
    local DIMMER = { type = "SHDM-1", num_meters = 1 }
    local settings = { lights = { { name = "Den" } } }
    -- /status as a Dimmer 2 gives it: not calibrated, calibrating, and calibrated.
    local function raw(calibrated, running, progress)
      return {
        lights = { { ison = false, brightness = 70, source = "input" } },
        meters = { { power = 0, total = 0, is_valid = true } },
        calibrated = calibrated,
        calib_progress = progress,
        calib_status = 0,
        calib_running = running,
      }
    end
    local light = Gen1.status(raw(false, 0, 0), settings, DIMMER2)["light:0"]
    T.eq("one that hasn't learned its load says so", light.flags, { "uncalibrated" })
    T.eq("and isn't learning it", light.calibration, nil)
    light = Gen1.status(raw(false, 1, 0), settings, DIMMER2)["light:0"]
    T.eq("one learning it hasn't yet", light.flags, { "uncalibrated" })
    T.eq("and says it started", light.calibration, { progress = 0 })
    light = Gen1.status(raw(false, 1, 93), settings, DIMMER2)["light:0"]
    T.eq("and how far it is", light.calibration, { progress = 93 })
    light = Gen1.status(raw(true, 0, 100), settings, DIMMER2)["light:0"]
    T.eq("one that has says nothing", light.flags, nil)
    T.eq("and its progress of 100 isn't a run", light.calibration, nil)
    T.eq("its level still reads", light.brightness, 70)

    -- Whether it has is read from /status alone, which says so as it changes; /settings is read once.
    local unlearned = { lights = { { name = "Den" } }, calibrated = false }
    local learned = { lights = { { name = "Den" } }, calibrated = true }
    T.eq(
      "/settings read before it learned doesn't say it hasn't",
      Gen1.status(raw(true, 0, 100), unlearned, DIMMER2)["light:0"].flags,
      nil
    )
    T.eq("nor /settings that it has", Gen1.status(raw(false, 0, 0), learned, DIMMER2)["light:0"].flags, {
      "uncalibrated",
    })
    local silent = raw(nil, nil, nil)
    T.eq("a /status that doesn't say leaves it unsaid", Gen1.status(silent, unlearned, DIMMER2)["light:0"].flags, nil)

    -- A Dimmer is read as a light with no load to learn, whatever its /settings and /status hold.
    local plain = {
      lights = { { ison = true, brightness = 40 } },
      meters = { { power = 9, is_valid = true } },
      calib_progress = 0,
    }
    local dimmer = Gen1.status(plain, unlearned, DIMMER)["light:0"]
    T.eq("a Dimmer isn't said to be uncalibrated on its /settings' word", dimmer.flags, nil)
    T.eq("nor to learn its load", dimmer.calibration, nil)
    dimmer = Gen1.status(raw(false, 1, 50), unlearned, DIMMER)["light:0"]
    T.eq("whatever its reading holds", dimmer.flags, nil)
    T.eq("or says is running", dimmer.calibration, nil)
    T.eq("its level still reads", dimmer.brightness, 70)

    local vintage = { type = "SHVIN-1", num_meters = 1 }
    local other = Gen1.status(raw(false, 1, 50), unlearned, vintage)["light:0"]
    T.eq("a light that isn't a dimmer has no load to learn", other.flags, nil)
    T.eq("whatever its reading holds", other.calibration, nil)
    local white = { mode = "white", lights = { {}, {}, {}, {} }, calibrated = false }
    local channels = raw(false, 1, 50)
    channels.lights = { { ison = true, mode = "white", brightness = 80 } }
    local channel = Gen1.status(channels, white, { type = "SHRGBW2", num_meters = 4 })["light:0"]
    T.eq("nor a white channel", channel.flags, nil)
    T.eq("nor does it learn one", channel.calibration, nil)

    T.eq(
      "a Dimmer 2 is told to learn it",
      Gen1.request("Light.Calibrate", { id = 0 }, DIMMER2),
      "/settings?calibrate=1"
    )
    T.eq("a Dimmer has no such request", Gen1.request("Light.Calibrate", { id = 0 }, DIMMER), nil)
    T.eq("nor another light", Gen1.request("Light.Calibrate", { id = 0 }, vintage), nil)
    T.eq(
      "nor a white channel",
      Gen1.request("Light.Calibrate", { id = 0 }, { type = "SHRGBW2" }, { mode = "white" }),
      nil
    )
    T.eq("nor a device of no known model", Gen1.request("Light.Calibrate", { id = 0 }), nil)

    T.eq("a Dimmer 2's methods", Gen1.methods(DIMMER2), { methods = { "Light.Calibrate" } })
    T.eq("a Dimmer has none of them", Gen1.methods(DIMMER), { methods = {} })
    T.eq("nor another model", Gen1.methods(vintage), { methods = {} })
    T.eq("nor a device not read yet", Gen1.methods(nil), { methods = {} })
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
    T.eq(
      "back to color",
      Gen1.request("Shelly.SetProfile", { name = "color" }, shelly, settings),
      "/settings?mode=color"
    )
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
    T.eq(
      "a 0 fade goes as 0, which a Gen1 light takes as an instant change",
      Gen1.request("Light.Set", { id = 0, on = false, transition_duration = 0 }),
      "/light/0?turn=off&transition=0"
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
    local profiles = Gen1.profiles(relaySettings(), SHELLY_25)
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

  T.section("i3: three inputs, with a short then long press and a long then short")
  do
    local shelly = { type = "SHIX3-1", mac = "02000000B010", fw = "x/v1.14.0" }
    local settings = {
      device = { hostname = "shellyix3-02000000B010" },
      inputs = {
        { name = "Door", btn_type = "momentary" },
        { name = nil, btn_type = "toggle" },
        { name = nil, btn_type = "momentary" },
      },
    }
    local raw = {
      inputs = {
        { input = 0, event = "", event_cnt = 4, last_sequence = "S" },
        { input = 1, event = "", event_cnt = 0, last_sequence = "" },
        { input = 0, event = "", event_cnt = 0, last_sequence = "" },
      },
      temperature_status = "Normal",
    }
    local config = Gen1.config(settings, raw, shelly)
    T.eq(
      "a button tells its combinations",
      config["input:0"],
      { id = 0, name = "Door", type = "button", combos = true }
    )
    T.eq("a switch input doesn't", config["input:1"], { id = 1, type = "switch" })
    T.eq("the third is a button", config["input:2"].type, "button")
    T.eq("no outputs", config["switch:0"], nil)
    local status = Gen1.status(raw, settings, shelly)
    T.eq("its inputs read", status["input:1"], { id = 1, state = true })
    local function press(kind)
      local after = { inputs = { { event = kind, event_cnt = 5 }, raw.inputs[2], raw.inputs[3] } }
      local out = {}
      for _, e in ipairs(Gen1.events(raw, after)) do
        out[#out + 1] = e.component .. " " .. e.event
      end
      return out
    end
    T.eq("a short then long press", press("SL"), { "input:0 short_long_push" })
    T.eq("a long then short press", press("LS"), { "input:0 long_short_push" })
    local other = Gen1.config({ relays = { { btn_type = "momentary" } } }, { inputs = { { input = 0 } } }, SHELLY_25)
    T.eq("another model's button doesn't", other["input:0"].combos, nil)
  end

  T.section("1L: one relay, two inputs set on the relay")
  do
    local shelly = { type = "SHSW-L", mac = "02000000B011", fw = "x/v1.14.0", num_meters = 1 }
    local settings = {
      device = { hostname = "shelly1l-02000000B011" },
      mode = "relay",
      relays = { { name = "Porch", btn1_type = "momentary", btn2_type = "toggle" } },
    }
    local raw = {
      relays = { { ison = true, source = "input" } },
      meters = { { power = 7.5, total = 120, is_valid = true } },
      inputs = { { input = 0, event = "", event_cnt = 0 }, { input = 1, event = "", event_cnt = 0 } },
      temperature = 41.2,
      tmp = { tC = 41.2, tF = 106.2, is_valid = true },
    }
    local config = Gen1.config(settings, raw, shelly)
    T.eq("its relay", config["switch:0"], { id = 0, name = "Porch" })
    T.eq("input 1 takes btn1_type", config["input:0"].type, "button")
    T.eq("input 2 takes btn2_type", config["input:1"].type, "switch")
    T.eq("its own temperature is no sensor", config["temperature:0"], nil)
    local status = Gen1.status(raw, settings, shelly)
    T.eq("on", status["switch:0"].output, true)
    T.eq("power", status["switch:0"].apower, 7.5)
    T.eq("energy", status["switch:0"].aenergy.total, 2)
    T.eq("input 2 is on", status["input:1"].state, true)
    T.eq("no temperature", status["temperature:0"], nil)
    for _, kind in ipairs({ "dual_momentary", "dual_momentary_on_release", "dual_action" }) do
      settings.relays[1].btn1_type, settings.relays[1].btn2_type = kind, kind
      local dual = Gen1.config(settings, raw, shelly)
      T.eq(kind .. " is a button", dual["input:0"].type, "button")
      T.eq("on both inputs", dual["input:1"].type, "button")
    end
  end

  T.section("a device with outputs reports its own temperature, which is no sensor")
  do
    local raw = {
      relays = { { ison = false } },
      meters = { { power = 0, total = 0, is_valid = true } },
      tmp = { tC = 38.5, tF = 101.3, is_valid = true },
    }
    local plug = { type = "SHPLG-S", mac = "02000000B006", num_meters = 1 }
    T.eq("no Plug S temperature", Gen1.status(raw, { relays = { {} } }, plug)["temperature:0"], nil)
    T.eq("nor in its config", Gen1.config({ relays = { {} } }, raw, plug)["temperature:0"], nil)
    local ht = Gen1.status({ tmp = { tC = 21.5, tF = 70.7, is_valid = true } }, {}, { type = "SHHT-1" })
    T.eq("an H&T's is the room's", ht["temperature:0"], { id = 0, tC = 21.5, tF = 70.7 })
  end

  T.section("Plug US: one metered relay")
  do
    local shelly = { type = "SHPLG-U1", mac = "02000000B012", fw = "x/v1.14.0", num_meters = 1 }
    local raw = {
      relays = { { ison = true, source = "button" } },
      meters = { { power = 60.2, total = 6000, is_valid = true } },
      tmp = { tC = 30, tF = 86, is_valid = true },
    }
    local settings = { relays = { { name = "Lamp" } } }
    T.eq("the app name", Gen1.info(shelly, settings).app, "ShellyPlugUS")
    local status = Gen1.status(raw, settings, shelly)
    T.eq("power", status["switch:0"].apower, 60.2)
    T.eq("energy", status["switch:0"].aenergy.total, 100)
    T.eq("no temperature", status["temperature:0"], nil)
  end

  T.section("Uni: two relays, two inputs, its analog input and add-on sensors")
  do
    local shelly = { type = "SHUNI-1", mac = "02000000B013", fw = "x/v1.14.0" }
    local settings = {
      device = { hostname = "shellyuni-02000000B013" },
      relays = { { name = "Gate", btn_type = "momentary" }, { name = nil, btn_type = "detached" } },
      adcs = { { range = 30 } },
      ext_sensors = { temperature_unit = "C" },
    }
    local raw = {
      relays = {
        { ison = false, source = "http", is_valid = true },
        { ison = true, source = "cloud", is_valid = true },
      },
      inputs = { { input = 0, event = "S", event_cnt = 2 }, { input = 1, event = "", event_cnt = 0 } },
      adcs = { { voltage = 11.31 } },
      ext_temperature = {
        ["0"] = { hwID = "287169120c0000d7", tC = 24.5, tF = 76.1 },
        ["1"] = { hwID = "2871691200000001", tC = 18.25, tF = 64.85 },
      },
      ext_humidity = { ["0"] = { hwID = "000000000000000a", hum = 45.5 } },
    }
    local config = Gen1.config(settings, raw, shelly)
    T.eq("relay 1", config["switch:0"], { id = 0, name = "Gate" })
    T.eq("relay 2", config["switch:1"], { id = 1 })
    T.eq("input 1 takes its relay's button", config["input:0"].type, "button")
    T.eq("a detached input reads as a switch", config["input:1"].type, "switch")
    T.eq("add-on temperatures from 100", config["temperature:100"], { id = 100 })
    T.eq("the second", config["temperature:101"], { id = 101 })
    T.eq("add-on humidity", config["humidity:100"], { id = 100 })
    T.eq("the analog input", config["voltmeter:100"], { id = 100 })
    local status = Gen1.status(raw, settings, shelly)
    T.eq("relay 2 on", status["switch:1"].output, true)
    T.eq("no power on its relays", status["switch:0"].apower, nil)
    T.eq("a probe's reading", status["temperature:100"], { id = 100, tC = 24.5, tF = 76.1 })
    T.eq("the other probe's", status["temperature:101"].tC, 18.25)
    T.eq("humidity", status["humidity:100"], { id = 100, rh = 45.5 })
    T.eq("volts", status["voltmeter:100"], { id = 100, voltage = 11.31 })
    T.eq("no temperature:0", status["temperature:0"], nil)
    raw.ext_temperature["1"] = { hwID = "2871691200000001" }
    T.eq("a probe without a reading can't read", Gen1.status(raw, settings, shelly)["temperature:101"], {
      id = 101,
      errors = { "not valid" },
    })
    raw.ext_temperature["1"] = { hwID = "2871691200000001", tC = 999, tF = 999 }
    raw.ext_humidity["0"] = { hwID = "000000000000000a", hum = 999 }
    local unread = Gen1.status(raw, settings, shelly)
    T.eq("a probe that reads 999 can't read", unread["temperature:101"], { id = 101, errors = { "not valid" } })
    T.eq("nor a humidity sensor at 999", unread["humidity:100"], { id = 100, errors = { "not valid" } })
    raw.ext_temperature["1"] = { hwID = "2871691200000001", tC = 999, tF = 70 }
    T.eq("a 999 Celsius with a real Fahrenheit takes it", Gen1.status(raw, settings, shelly)["temperature:101"].tF, 70)
    T.eq("no add-on, no sensors", Gen1.status({ relays = {} }, settings, shelly)["temperature:100"], nil)
  end

  T.section("EM: its relay and two metered channels")
  do
    local shelly = { type = "SHEM", mac = "02000000B014", fw = "x/v1.14.0" }
    local settings = { relays = { { name = "Contactor" } }, emeters = { {}, {} } }
    local raw = {
      relays = { { ison = true, source = "http", is_valid = true } },
      emeters = {
        {
          power = 1520.4,
          reactive = -85.2,
          voltage = 231.6,
          is_valid = true,
          total = 125000,
          total_returned = 500,
        },
        { power = 0, reactive = 0, voltage = 0, is_valid = false, total = 3000, total_returned = 0 },
      },
    }
    local config = Gen1.config(settings, raw, shelly)
    T.eq("one relay", config["switch:0"], { id = 0, name = "Contactor" })
    T.eq("no second relay", config["switch:1"], nil)
    T.eq("channel 1", config["em1:0"], { id = 0 })
    T.eq("its energy", config["em1data:1"], { id = 1 })
    local status = Gen1.status(raw, settings, shelly)
    T.eq("the relay isn't metered", status["switch:0"].apower, nil)
    T.eq(
      "channel 1's readings",
      status["em1:0"],
      { id = 0, act_power = 1520.4, reactive_power = -85.2, voltage = 231.6 }
    )
    T.eq("its energy in Wh", status["em1data:0"], { id = 0, total_act_energy = 125000, total_act_ret_energy = 500 })
    T.eq("a clamp that doesn't read gives no readings", status["em1:1"], { id = 1 })
    T.eq("and keeps its totals", status["em1data:1"].total_act_energy, 3000)
    raw.emeters[1].pf = 0.98
    T.eq("no power factor, which its docs don't list", Gen1.status(raw, settings, shelly)["em1:0"].pf, nil)
    local relayOn = { ["switch:0"] = { id = 0, output = true } }
    T.eq(
      "its toggle turns a relay that's on off",
      Gen1.request("Switch.Toggle", { id = 0 }, shelly, settings, relayOn),
      "/relay/0?turn=off"
    )
    local relayOff = { ["switch:0"] = { id = 0, output = false } }
    T.eq(
      "and one that's off on",
      Gen1.request("Switch.Toggle", { id = 0 }, shelly, settings, relayOff),
      "/relay/0?turn=on"
    )
    T.eq(
      "another relay still toggles",
      Gen1.request("Switch.Toggle", { id = 0 }, { type = "SHSW-1" }, settings, relayOn),
      "/relay/0?turn=toggle"
    )
  end

  T.section("Gas: its alarm, concentration, sensor and valve")
  do
    local shelly = { type = "SHGS-1", mac = "02000000B015", fw = "x/v1.14.0" }
    local raw = {
      gas_sensor = { sensor_state = "normal", self_test_state = "completed", alarm_state = "none" },
      concentration = { ppm = 100, is_valid = true },
      valves = { { state = "closed" } },
    }
    local config = Gen1.config({}, raw, shelly)
    T.eq("a gas sensor", config["gas:0"], { id = 0 })
    T.eq("a valve", config["valve:0"], { id = 0 })
    local status = Gen1.status(raw, {}, shelly)
    T.eq("the sensor", status["gas:0"], {
      id = 0,
      alarm_state = "none",
      sensor_state = "normal",
      self_test_state = "completed",
      ppm = 100,
    })
    T.eq("the valve", status["valve:0"], { id = 0, state = "closed" })
    raw.concentration = { ppm = 0, is_valid = false }
    T.eq("an invalid concentration is none", Gen1.status(raw, {}, shelly)["gas:0"].ppm, nil)
    raw.concentration = { ppm = -1, is_valid = true }
    T.eq("nor is -1", Gen1.status(raw, {}, shelly)["gas:0"].ppm, nil)
    T.eq("no gas sensor elsewhere", Gen1.status(relayStatus(), relaySettings(), SHELLY_25)["gas:0"], nil)
    T.eq("open the valve", Gen1.request("Valve.Open", { id = 0 }), "/settings/valve/0?go=open")
    T.eq("close it", Gen1.request("Valve.Close", { id = 0 }), "/settings/valve/0?go=close")
    T.eq("self-test", Gen1.request("Gas.SelfTest", {}), "/self_test")
    T.eq("mute", Gen1.request("Gas.Mute", {}), "/mute")
    T.eq("unmute", Gen1.request("Gas.Unmute", {}), "/unmute")
    T.eq("a heavy alarm's call", Gen1.report({ a = "alarm_heavy_url" }), { ["gas:0"] = { alarm_state = "heavy" } })
    T.eq("the alarm's end", Gen1.report({ a = "alarm_off_url" }), { ["gas:0"] = { alarm_state = "none" } })
    T.truthy("its alarm actions are set", Gen1.REPORT_ACTIONS.alarm_mild_url)
  end

  T.section("TRV: its valve as a thermostat")
  do
    local shelly = { type = "SHTRV-01", mac = "02000000C001" }
    local settings = { name = "Den", device = { type = "SHTRV-01" }, thermostats = { { boost_minutes = 30 } } }
    local raw = {
      thermostats = {
        {
          pos = 23,
          target_t = { enabled = true, value = 21.5, units = "C" },
          tmp = { value = 19.4, units = "C", is_valid = true },
          schedule = false,
          boost_minutes = 0,
          window_open = false,
        },
      },
      calibrated = true,
      bat = { value = 87, voltage = 3.9 },
      charger = false,
    }
    local status = Gen1.status(raw, settings, shelly)
    T.eq("its valve", status["trv:0"], {
      id = 0,
      current_C = 19.4,
      target_C = 21.5,
      target_unit = "C",
      pos = 23,
      battery = 87,
      boost_minutes = 0,
      errors = {},
    })
    T.eq("is in its config", Gen1.config(settings, raw, shelly)["trv:0"], { id = 0 })
    T.eq("its battery as well", status["devicepower:0"].battery.percent, 87)
    T.eq("which stays reachable: the TRV doesn't sleep", status["devicepower:0"].external.present, true)
    T.eq("no room temperature of its own", status["temperature:0"], nil)

    raw.calibrated = false
    raw.thermostats[1].pos = -100
    raw.thermostats[1].tmp.is_valid = false
    local trv = Gen1.status(raw, settings, shelly)["trv:0"]
    T.eq("an uncalibrated valve has no position", trv.pos, nil)
    T.eq("and says so", trv.errors, { "not_calibrated" })
    T.eq("a reading the device calls invalid is none", trv.current_C, nil)
    T.eq("a device with no thermostat has none", Gen1.status({ relays = {} }, relaySettings(), SHELLY_25)["trv:0"], nil)

    local function request(method, params)
      return Gen1.request(method, params, shelly, settings, status)
    end
    T.eq("a target", request("TRV.SetTarget", { id = 0, target_C = 22.5 }), "/settings/thermostats/0?target_t=22.5")
    T.eq(
      "is kept to what it takes",
      request("TRV.SetTarget", { id = 0, target_C = 40 }),
      "/settings/thermostats/0?target_t=31"
    )
    T.eq("a boost in minutes", request("TRV.SetBoost", { id = 0, duration = 600 }), "/thermostats/0?boost_minutes=10")
    T.eq(
      "a part minute is a whole one",
      request("TRV.SetBoost", { id = 0, duration = 61 }),
      "/thermostats/0?boost_minutes=2"
    )
    T.eq("its own default without one", request("TRV.SetBoost", { id = 0 }), "/thermostats/0?boost_minutes=30")
    T.eq("stopping it", request("TRV.ClearBoost", { id = 0 }), "/thermostats/0?boost_minutes=0")
    T.eq("a calibration", request("TRV.Calibrate", { id = 0 }), "/calibrate")

    raw.calibrated = true
    raw.thermostats[1].tmp = { value = 67.1, units = "F", is_valid = true }
    raw.thermostats[1].target_t = { enabled = true, value = 70.7, units = "F" }
    status = Gen1.status(raw, settings, shelly)
    T.eq("a valve set to Fahrenheit: its temperature in Celsius", round(status["trv:0"].current_C, 3), 19.5)
    T.eq("and its target", round(status["trv:0"].target_C, 3), 21.5)
    T.eq(
      "a target goes to it in Fahrenheit",
      request("TRV.SetTarget", { id = 0, target_C = 21 }),
      "/settings/thermostats/0?target_t=69.8"
    )
    T.eq(
      "kept to what it takes",
      request("TRV.SetTarget", { id = 0, target_C = 40 }),
      "/settings/thermostats/0?target_t=87.8"
    )
    raw.thermostats[1].tmp = { value = 999, units = "F", is_valid = false }
    T.eq("a reading it calls invalid is none", Gen1.trv(raw).current_C, nil)
  end
end

-- Tests for src/shelly/gen1.lua on the older Gen1 models: Shelly 2, 4Pro, 3EM, Plug, Plug E, the first Dimmer,
-- Door/Window, Bulb and RGBW, Smoke, Sense, Air and the first Vintage, each in the shapes its /status gives.
do
  local Gen1 = require("shelly.gen1")

  T.section("Shelly 2: two relays and one meter they share, or a roller")
  do
    local shelly = { type = "SHSW-21", num_outputs = 2, num_meters = 1 }
    local relay = {
      mode = "relay",
      relays = { { name = "Hall", btn_type = "toggle" }, { name = nil, btn_type = "momentary" } },
      rollers = { { button_type = "toggle" } },
    }
    local raw = {
      relays = { { ison = true, source = "input" }, { ison = false, source = "http" } },
      meters = { { power = 40.5, total = 1200, is_valid = true } },
      inputs = { { input = 1, event = "", event_cnt = 0 }, { input = 0, event = "S", event_cnt = 2 } },
    }
    local config = Gen1.config(relay, raw, shelly)
    T.eq("relay 1", config["switch:0"], { id = 0, name = "Hall" })
    T.eq("relay 2", config["switch:1"], { id = 1 })
    T.eq("a momentary input is a button", config["input:1"].type, "button")
    local status = Gen1.status(raw, relay, shelly)
    T.eq("the meter reads on the first relay", status["switch:0"].apower, 40.5)
    T.eq("its energy in Wh", status["switch:0"].aenergy.total, 20)
    T.eq("the second relay has none of its own", status["switch:1"].apower, nil)
    T.eq("it toggles", Gen1.request("Switch.Toggle", { id = 1 }, shelly, relay), "/relay/1?turn=toggle")

    local roller = { mode = "roller", relays = relay.relays, rollers = { { button_type = "toggle" } } }
    local rolling = {
      rollers = { { state = "stop", power = 0, current_pos = 40, positioning = true, last_direction = "open" } },
      meters = raw.meters,
    }
    local covered = Gen1.status(rolling, roller, shelly)
    T.eq("in roller mode a cover", covered["cover:0"].current_pos, 40)
    T.eq("and no relays", covered["switch:0"], nil)
    T.eq(
      "it goes to a position",
      Gen1.request("Cover.GoToPosition", { id = 0, pos = 75 }, shelly, roller),
      "/roller/0?go=to_pos&roller_pos=75"
    )
  end

  T.section("4Pro: four relays, each metered")
  do
    local shelly = { type = "SHSW-44", num_outputs = 4, num_meters = 4 }
    local settings = { relays = { { name = "Pump" }, {}, {}, {} } }
    local raw = { relays = {}, meters = {} }
    for i = 1, 4 do
      raw.relays[i] = { ison = i == 3, is_valid = true }
      raw.meters[i] = { power = i * 10, total = i * 60, is_valid = true }
    end
    local config = Gen1.config(settings, raw, shelly)
    T.eq("its first relay", config["switch:0"], { id = 0, name = "Pump" })
    T.truthy("its fourth", config["switch:3"])
    T.eq("no inputs, as its status lists none", config["input:0"], nil)
    local status = Gen1.status(raw, settings, shelly)
    T.eq("relay 3 on", status["switch:2"].output, true)
    T.eq("relay 4's own power", status["switch:3"].apower, 40)
    T.eq("its energy in Wh", status["switch:3"].aenergy.total, 4)
  end

  T.section("3EM: its relay and a three-phase meter")
  do
    local shelly = { type = "SHEM-3", num_outputs = 1, num_emeters = 3 }
    local settings = { relays = { { name = "Contactor" } }, emeters = { {}, {}, {} } }
    local raw = {
      relays = { { ison = false, is_valid = true, source = "http" } },
      emeters = {
        {
          power = 100.5,
          pf = 0.95,
          current = 0.46,
          voltage = 231.1,
          is_valid = true,
          total = 1000,
          total_returned = 10,
        },
        { power = 200, pf = 0.9, current = 0.9, voltage = 229.4, is_valid = true, total = 2000, total_returned = 20 },
        { power = 0, pf = 0, current = 0, voltage = 0, is_valid = false, total = 3000, total_returned = 30 },
      },
      total_power = 300.5,
    }
    local config = Gen1.config(settings, raw, shelly)
    T.eq("one relay", config["switch:0"], { id = 0, name = "Contactor" })
    T.eq("one three-phase meter", config["em:0"], { id = 0 })
    T.eq("and its energy", config["emdata:0"], { id = 0 })
    T.eq("no single channels", config["em1:0"], nil)
    local status = Gen1.status(raw, settings, shelly)
    local em = status["em:0"]
    T.eq("phase A's power", em.a_act_power, 100.5)
    T.eq("its voltage", em.a_voltage, 231.1)
    T.eq("its current", em.a_current, 0.46)
    T.eq("its power factor", em.a_pf, 0.95)
    T.eq("phase B's power", em.b_act_power, 200)
    T.eq("a phase whose clamp doesn't read gives no power", em.c_act_power, nil)
    T.eq("nor voltage", em.c_voltage, nil)
    T.eq("the total power", em.total_act_power, 300.5)
    local data = status["emdata:0"]
    T.eq("phase A's energy in Wh", data.a_total_act_energy, 1000)
    T.eq("its returned energy", data.a_total_act_ret_energy, 10)
    T.eq("an unread phase keeps its total", data.c_total_act_energy, 3000)
    T.eq("the total energy", data.total_act, 6000)
    T.eq("the total returned", data.total_act_ret, 60)
    local on = { ["switch:0"] = { id = 0, output = true } }
    T.eq(
      "its relay takes only on and off, so a toggle is made from its state",
      Gen1.request("Switch.Toggle", { id = 0 }, shelly, settings, on),
      "/relay/0?turn=off"
    )
    T.eq("an EM still reads as two channels", Gen1.status(raw, settings, { type = "SHEM" })["em1:2"].id, 2)
  end

  T.section("Plug, Plug E and Air: one metered relay")
  do
    for type, app in pairs({ ["SHPLG-1"] = "ShellyPlug", ["SHPLG2-1"] = "ShellyPlugE", ["SHAIR-1"] = "ShellyAir" }) do
      local shelly = { type = type, num_outputs = 1, num_meters = 1 }
      local settings = { relays = { { name = "Fan", btn_type = "toggle" } } }
      local raw = {
        relays = { { ison = true, source = "button" } },
        meters = { { power = 25, total = 120, is_valid = true } },
        tmp = { tC = 31.5, tF = 88.7, is_valid = true },
      }
      T.eq(type .. "'s app name", Gen1.info(shelly, settings).app, app)
      local status = Gen1.status(raw, settings, shelly)
      T.eq(type .. "'s relay", status["switch:0"].output, true)
      T.eq(type .. "'s power", status["switch:0"].apower, 25)
      T.eq(type .. "'s own temperature is no room's", status["temperature:0"], nil)
    end
    local air = { type = "SHAIR-1", num_outputs = 1, num_meters = 1 }
    local raw = {
      relays = { { ison = false } },
      meters = { { power = 0, total = 0, is_valid = true } },
      inputs = { { input = 0, event = "", event_cnt = 0 } },
      ext_temperature = { ["0"] = { hwID = "28ff00000000a1c3", tC = 22.75, tF = 72.95 } },
    }
    local settings = { relays = { { btn_type = "toggle" } } }
    T.eq("the Air's probe", Gen1.status(raw, settings, air)["temperature:100"], { id = 100, tC = 22.75, tF = 72.95 })
    T.eq("its input", Gen1.config(settings, raw, air)["input:0"].type, "switch")
  end

  T.section("first Dimmer: one dimmed light and two inputs")
  do
    local shelly = { type = "SHDM-1", num_outputs = 1, num_meters = 1 }
    local settings = { lights = { { name = "Lounge", btn_type = "one_button" } } }
    local raw = {
      lights = { { ison = true, brightness = 35, mode = "white" } },
      meters = { { power = 18, total = 60, is_valid = true } },
      inputs = { { input = 0, event = "", event_cnt = 0 }, { input = 0, event = "", event_cnt = 0 } },
    }
    local config = Gen1.config(settings, raw, shelly)
    T.eq("a dimmed light", config["light:0"], { id = 0, name = "Lounge" })
    T.eq("its inputs are buttons", config["input:1"].type, "button")
    T.eq("its power", Gen1.status(raw, settings, shelly)["light:0"].apower, 18)
    T.eq(
      "it fades",
      Gen1.request("Light.Set", { id = 0, on = true, brightness = 50, transition_duration = 2 }, shelly, settings),
      "/light/0?turn=on&brightness=50&transition=2000"
    )
  end

  T.section("first Door/Window: its contact and light, with no temperature")
  do
    local shelly = { type = "SHDW-1" }
    local settings = { device = { sleep_mode = true }, sleep_mode = { period = 12, unit = "h" } }
    local raw = {
      sensor = { state = "open", is_valid = true },
      lux = { value = 80, illumination = "dark", is_valid = true },
      bat = { value = 90, voltage = 5.9 },
    }
    local status = Gen1.status(raw, settings, shelly)
    T.eq("open", status["window:0"], { id = 0, open = true })
    T.eq("its light", status["illuminance:0"], { id = 0, lux = 80, illumination = "dark" })
    T.eq("no temperature", status["temperature:0"], nil)
    T.eq("its battery", status["devicepower:0"].battery.percent, 90)
    T.eq(
      "a contact it can't read keeps its part",
      Gen1.status({ sensor = { is_valid = false } }, settings, shelly)["window:0"],
      {
        id = 0,
        errors = { "not valid" },
      }
    )
  end

  T.section("first Bulb: color or tunable white, set at /light, with no fade")
  do
    local bulb = { type = "SHBLB-1", num_meters = 1 }
    local color = { mode = "color", lights = { { name = "Globe" } } }
    local white = { mode = "white", lights = { { name = "Globe" } } }
    local raw = {
      lights = {
        {
          ison = true,
          mode = "color",
          red = 255,
          green = 127,
          blue = 0,
          white = 0,
          gain = 100,
          temp = 5406,
          brightness = 90,
        },
      },
      meters = { { power = 0, is_valid = true } },
    }
    T.eq("in color a color light", Gen1.config(color, raw, bulb)["rgbw:0"], { id = 0, name = "Globe" })
    T.eq("in white a tunable white", Gen1.config(white, raw, bulb)["cct:0"].ct_range, { 3000, 6500 })
    T.eq("its color", Gen1.status(raw, color, bulb)["rgbw:0"].rgb, { 255, 127, 0 })
    T.eq(
      "a color, without the fade it doesn't take",
      Gen1.request("RGBW.Set", { id = 0, on = true, rgb = { 1, 2, 3 }, transition_duration = 2 }, bulb, color),
      "/light/0?turn=on&mode=color&red=1&green=2&blue=3"
    )
    T.eq(
      "a white",
      Gen1.request("CCT.Set", { id = 0, on = true, ct = 4000, transition_duration = 1 }, bulb, white),
      "/light/0?turn=on&mode=white&temp=4000"
    )
    T.truthy("it has modes", Gen1.profiles(white, bulb).profiles.color)
    T.eq("a reading in another mode says which", Gen1.otherMode(bulb, white, raw), "color")
  end

  T.section("first RGBW: one color light or four whites, set at /light")
  do
    local rgbw = { type = "SHRGBWW-01", num_meters = 1 }
    local color = { mode = "color", lights = { { name = "Strip" } } }
    local white = { mode = "white", lights = { {}, {}, {}, {} } }
    local inColor =
      { lights = { { ison = true, mode = "color", red = 10, green = 20, blue = 30, white = 40, gain = 60 } } }
    T.eq("in color one color light", Gen1.config(color, inColor, rgbw)["rgbw:0"], { id = 0, name = "Strip" })
    local status = Gen1.status(inColor, color, rgbw)["rgbw:0"]
    T.eq("its level is the gain", status.brightness, 60)
    T.eq("its white", status.white, 40)
    T.eq(
      "a color, at /light, without a fade",
      Gen1.request(
        "RGBW.Set",
        { id = 0, on = true, rgb = { 1, 2, 3 }, brightness = 50, transition_duration = 1 },
        rgbw,
        color
      ),
      "/light/0?turn=on&red=1&green=2&blue=3&gain=50"
    )
    local inWhite = { lights = {} }
    for i = 1, 4 do
      inWhite.lights[i] = { ison = i == 2, mode = "white", brightness = i * 20 }
    end
    local config = Gen1.config(white, inWhite, rgbw)
    T.truthy("in white four dimmed lights", config["light:3"])
    T.eq("the second's level", Gen1.status(inWhite, white, rgbw)["light:1"].brightness, 40)
    T.eq(
      "each set at /light",
      Gen1.request("Light.Set", { id = 2, on = true, brightness = 70 }, rgbw, white),
      "/light/2?turn=on&brightness=70"
    )
    T.truthy("it has modes", Gen1.profiles(white, rgbw).profiles.color)
  end

  T.section("first Vintage: one dimmed light, with no fade")
  do
    local vintage = { type = "SHBVIN-1", num_meters = 1 }
    local settings = { lights = { {} } }
    T.eq(
      "its level, without the fade it doesn't take",
      Gen1.request("Light.Set", { id = 0, on = true, brightness = 25, transition_duration = 1 }, vintage, settings),
      "/light/0?turn=on&brightness=25"
    )
    T.eq(
      "the later Vintage fades",
      Gen1.request(
        "Light.Set",
        { id = 0, on = true, brightness = 25, transition_duration = 1 },
        { type = "SHVIN-1" },
        settings
      ),
      "/light/0?turn=on&brightness=25&transition=1000"
    )
  end

  T.section("Smoke: its alarm, temperature and battery")
  do
    local shelly = { type = "SHSM-01" }
    local settings = { device = { sleep_mode = true }, sleep_mode = { period = 12, unit = "h" } }
    local raw = {
      is_valid = true,
      smoke = false,
      tmp = { value = 22, units = "C", tC = 22, tF = 71.6, is_valid = true },
      bat = { value = 71, voltage = 2.73 },
    }
    local config = Gen1.config(settings, raw, shelly)
    T.eq("a smoke sensor", config["smoke:0"], { id = 0 })
    T.eq("it sleeps", config.sys.wakeup_period, 43200)
    local status = Gen1.status(raw, settings, shelly)
    T.eq("clear", status["smoke:0"], { id = 0, alarm = false })
    T.eq("its temperature", status["temperature:0"], { id = 0, tC = 22, tF = 71.6 })
    T.eq("its battery", status["devicepower:0"].battery.percent, 71)
    raw.smoke = true
    T.eq("smoke", Gen1.status(raw, settings, shelly)["smoke:0"].alarm, true)
    raw.is_valid = false
    T.eq("a sensor that fails its check can't read", Gen1.status(raw, settings, shelly)["smoke:0"], {
      id = 0,
      errors = { "not valid" },
    })
    T.eq("its fire action reports smoke", Gen1.report({ a = "fire_detected_url" }), { ["smoke:0"] = { alarm = true } })
    T.eq("and its clear action none", Gen1.report({ a = "fire_gone_url" }), { ["smoke:0"] = { alarm = false } })
    T.truthy("the driver sets its fire action", Gen1.REPORT_ACTIONS.fire_detected_url)
    T.truthy("and its clear one", Gen1.REPORT_ACTIONS.fire_gone_url)
  end

  T.section("Sense: motion, temperature, humidity, light and battery")
  do
    local shelly = { type = "SHSEN-1" }
    local settings = { sensors = { motion_duration = 20, temperature_unit = "C" } }
    local raw = {
      motion = true,
      charger = false,
      tmp = { value = 9.55536, is_valid = true, units = "C" },
      hum = { value = 85.548308, is_valid = true },
      lux = { value = 3.896104, is_valid = true },
      bat = { value = 100 },
    }
    local config = Gen1.config(settings, raw, shelly)
    T.eq("no sleep: it stays awake", config.sys.wakeup_period, nil)
    T.eq("a motion sensor", config["motion:0"], { id = 0 })
    local status = Gen1.status(raw, settings, shelly)
    T.eq("motion", status["motion:0"], { id = 0, motion = true })
    T.eq("its temperature in Celsius", status["temperature:0"].tC, 9.55536)
    T.eq("and in Fahrenheit", math.floor(status["temperature:0"].tF * 100 + 0.5) / 100, 49.2)
    T.eq("humidity", status["humidity:0"], { id = 0, rh = 85.548308 })
    T.eq("light", status["illuminance:0"], { id = 0, lux = 3.896104 })
    T.eq("its battery", status["devicepower:0"].battery.percent, 100)
    T.eq("reachable, as it doesn't sleep", status["devicepower:0"].external.present, true)
    raw.tmp = { value = 70, is_valid = true, units = "F" }
    local f = Gen1.status(raw, settings, shelly)["temperature:0"]
    T.eq("a Fahrenheit reading", f.tF, 70)
    T.eq("in Celsius", math.floor(f.tC * 100 + 0.5) / 100, 21.11)
    raw.motion = false
    T.eq("no motion", Gen1.status(raw, settings, shelly)["motion:0"].motion, false)
  end
end

T.finish()
