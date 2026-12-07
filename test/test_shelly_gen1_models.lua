-- Tests for src/shelly/gen1.lua on the older Gen1 models: Shelly 2, 4Pro, 3EM, Plug, Plug E, the first Dimmer,
-- Door/Window, Bulb and RGBW, Smoke, Sense, Air and the first Vintage, each in the shapes its /status gives.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_gen1_models.lua

local T = require("testlib")
require("c4_shim")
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
      { power = 100.5, pf = 0.95, current = 0.46, voltage = 231.1, is_valid = true, total = 1000, total_returned = 10 },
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
  T.eq("its light", status["illuminance:0"], { id = 0, lux = 80 })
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

T.finish()
