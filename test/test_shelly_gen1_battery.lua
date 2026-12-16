-- Tests for Gen1 battery devices in src/shelly/gen1.lua and src/shelly/gen1_connection.lua: an H&T, a Flood, a
-- Door/Window 2, a Button1 and a Motion read in the Gen2 shapes the sensors and inputs modules take, what an action URL
-- call reports, a device that sleeps shown as Sleeping, and the driver's URLs set in the actions it reports on.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_gen1_battery.lua

local T = require("testlib")
require("c4_shim")
require("drivers-common-public.global.timer")

local deferred = require("deferred")
local Connection = require("shelly.connection")
local Gen1 = require("shelly.gen1")
local Gen1Connection = require("shelly.gen1_connection")
local Wake = require("shelly.wake")

-- What each device gives, as the Gen1 API pages show it.
local HT = {
  shelly = { type = "SHHT-1", mac = "02000000B010", fw = "20230913-112003/v1.14.0-gcb84623", sleep_mode = true },
  settings = {
    device = { hostname = "shellyht-02000000B010", sleep_mode = true },
    sensors = { temperature_threshold = 1, temperature_unit = "C", humidity_threshold = 5 },
    sleep_mode = { period = 12, unit = "h" },
    coiot = { enabled = true, peer = "" },
  },
  status = {
    is_valid = true,
    tmp = { value = 22, units = "C", tC = 22, tF = 71.6, is_valid = true },
    hum = { value = 57, is_valid = true },
    bat = { value = 71, voltage = 2.73 },
    act_reasons = { "button" },
    wifi_sta = { ip = "192.0.2.40", rssi = -60 },
    uptime = 3,
  },
}

local FLOOD = {
  settings = { device = { sleep_mode = true }, sleep_mode = { period = 12, unit = "h" } },
  status = {
    flood = false,
    tmp = { value = 20, units = "C", tC = 20, tF = 68, is_valid = true },
    bat = { value = 15, voltage = 2.5 },
  },
}

local DW2 = {
  settings = { device = { sleep_mode = true }, sleep_mode = { period = 6, unit = "h" } },
  status = {
    tmp = { value = 24.3, units = "C", tC = 24.3, tF = 75.74, is_valid = true },
    lux = { value = 120, illumination = "twilight", is_valid = true },
    accel = { tilt = 0, vibration = -1 },
    sensor = { state = "close", is_valid = true },
    bat = { value = 88, voltage = 2.9 },
  },
}

local BUTTON = {
  shelly = { type = "SHBTN-2" },
  settings = {
    device = { sleep_mode = true },
    sleep_mode = { period = 12, unit = "h" },
    inputs = { { name = "Door" } },
  },
  status = {
    inputs = { { input = 0, event = "S", event_cnt = 11 } },
    bat = { value = 71, voltage = 4.1 },
    charger = false,
  },
}

local MOTION = {
  settings = { motion = { sensitivity = 100, enabled = true }, sleep_mode = { period = 60, unit = "m" } },
  status = {
    lux = { value = 1334, illumination = "dark", is_valid = true },
    sensor = { motion = false, vibration = false, active = true, is_valid = true },
    bat = { value = 21, voltage = 3.1 },
    charger = false,
  },
}

T.section("what each device reads as")
do
  local ht = Gen1.status(HT.status, HT.settings, HT.shelly)
  T.eq("an H&T's temperature", ht["temperature:0"], { id = 0, tC = 22, tF = 71.6 })
  T.eq("its humidity", ht["humidity:0"], { id = 0, rh = 57 })
  T.eq("its battery", Select(ht, "devicepower:0", "battery"), { percent = 71, V = 2.73 })
  local config = Gen1.config(HT.settings, HT.status, HT.shelly)
  T.eq("it sleeps up to 12 hours", Select(config, "sys", "wakeup_period"), 12 * 3600)
  T.truthy("so it counts as a battery device", Wake.isBattery(Gen1.info(HT.shelly, HT.settings), config, ht))
  T.truthy("its sensors are in its config", config["temperature:0"] and config["humidity:0"])

  local flood = Gen1.status(FLOOD.status, FLOOD.settings, {})
  T.eq("a Flood's water", flood["flood:0"], { id = 0, alarm = false })
  T.eq("and temperature", Select(flood, "temperature:0", "tC"), 20)

  local dw = Gen1.status(DW2.status, DW2.settings, {})
  T.eq("a Door/Window 2's contact", dw["window:0"], { id = 0, open = false })
  T.eq("its light", dw["illuminance:0"], { id = 0, lux = 120, illumination = "twilight" })
  T.eq("its temperature", Select(dw, "temperature:0", "tC"), 24.3)

  local button = Gen1.status(BUTTON.status, BUTTON.settings, BUTTON.shelly)
  T.eq("a Button1's input", button["input:0"], { id = 0, state = false })
  T.eq(
    "is a button, with no setting for it",
    Select(Gen1.config(BUTTON.settings, BUTTON.status, BUTTON.shelly), "input:0", "type"),
    "button"
  )

  local motion = Gen1.status(MOTION.status, MOTION.settings, {})
  T.eq("a Motion's motion", motion["motion:0"], { id = 0, motion = false })
  T.eq("its light", Select(motion, "illuminance:0", "lux"), 1334)
  local motionConfig = Gen1.config(MOTION.settings, MOTION.status, {})
  T.falsy("a Motion stays on Wi-Fi, so doesn't count as sleeping", Wake.isBattery({}, motionConfig, motion))
  T.eq("but has its battery", Select(motion, "devicepower:0", "battery", "percent"), 21)

  local failed = Gen1.status({ tmp = { tC = 85, is_valid = false } }, {}, {})
  T.eq("a failed sensor has no reading", failed["temperature:0"], { id = 0, errors = { "not valid" } })
  -- A sensor that fails gives its part with null values, which JSON decoding leaves out.
  local nulls = { tmp = { is_valid = false }, hum = { is_valid = false }, lux = { is_valid = false }, sensor = {} }
  local kept = Gen1.config({}, nulls, { type = "SHDW-2" })
  for _, key in ipairs({ "temperature:0", "humidity:0", "illuminance:0", "window:0" }) do
    T.truthy("a failed " .. key .. " keeps its component", kept[key])
  end
  T.eq(
    "a contact with no state has no reading",
    Gen1.status(nulls, {}, { type = "SHDW-2" })["window:0"],
    { id = 0, errors = { "not valid" } }
  )
  T.truthy("nor does a Motion with none", Gen1.status({ sensor = {} }, {}, { type = "SHMOS-01" })["motion:0"].errors)
end

T.section("what an action URL call reports")
do
  local patches, press = Gen1.report({ k = "abc", u = "C", a = "report_url?hum=60&temp=25.00&id=shellyht-x" })
  T.eq("an H&T's readings after the device's own ?", patches, {
    ["temperature:0"] = { tC = 25, tF = 77 },
    ["humidity:0"] = { rh = 60 },
  })
  T.eq("no press", press, nil)
  patches = Gen1.report({ k = "abc", u = "F", a = "report_url", temp = "77.00", hum = "60" })
  T.eq("or as more of the query, in Fahrenheit", Select(patches, "temperature:0", "tC"), 25)
  patches = Gen1.report({ a = "report_url?temp=19.50&flood=1&batV=2.80&id=shellyflood-x", u = "C" })
  T.eq("a Flood's water", patches["flood:0"], { alarm = true })
  T.eq("a Flood's water gone", Gen1.report({ a = "flood_gone_url" }), { ["flood:0"] = { alarm = false } })
  patches = Gen1.report({ a = "report_url?state=open&lux=100&temp=25.00&tilt=1&vibration=0&id=shellydw2-x" })
  T.eq("a Door/Window 2's contact", patches["window:0"], { open = true })
  T.eq("and its light", patches["illuminance:0"], { lux = 100 })
  T.eq("a close", Gen1.report({ a = "close_url" }), { ["window:0"] = { open = false } })
  T.eq("motion", Gen1.report({ a = "motion_on" }), { ["motion:0"] = { motion = true } })
  local _, kind = Gen1.report({ a = "double_shortpush_url" })
  T.eq("a Button1's double press", kind, "SS")
  T.eq("as a Gen2 double push", Gen1.pressEvents(0, kind), { { component = "input:0", id = 0, event = "double_push" } })
  T.eq("an action the driver doesn't read reports nothing", Gen1.report({ a = "temp_over_url" }), {})
end

local function newHarness(actionUrl)
  local h = { requests = {}, statuses = {}, changes = {}, events = {}, lost = 0 }
  h.conn = Gen1Connection:new({
    timerPrefix = "B1",
    onStatus = function(text)
      h.statuses[#h.statuses + 1] = text
    end,
    onSync = function(conn)
      -- As the driver's battery module does once it sees the device sleeps.
      conn:setSleepy(Wake.isBattery(conn.info, conn.config, conn.status))
      h.synced = conn.status
    end,
    onChange = function(key, value)
      h.changes[key] = value
    end,
    onLost = function()
      h.lost = h.lost + 1
    end,
    onEvent = function(event)
      h.events[#h.events + 1] = event.event
    end,
    coiotPeer = function()
      return "192.0.2.1:45001"
    end,
    actionUrl = function()
      return actionUrl
    end,
    get = function(url)
      local d = deferred.new()
      h.requests[#h.requests + 1] = { url = url, d = d }
      return d
    end,
  })
  function h.status()
    return h.statuses[#h.statuses]
  end
  function h.waiting()
    local out = {}
    for _, r in ipairs(h.requests) do
      if not r.done then
        out[#out + 1] = r.url
      end
    end
    return out
  end
  function h.answer(pattern, body, code, optional)
    for _, r in ipairs(h.requests) do
      if not r.done and r.url:find(pattern) then
        r.done = true
        if code then
          r.d:reject({ code = code, error = "HTTP " .. code })
        else
          r.d:resolve({ code = 200, body = body })
        end
        return r
      end
    end
    if not optional then
      error("no request for " .. pattern)
    end
  end
  return h
end

T.section("a sleeping device shows Sleeping, and waits for its next call")
do
  local h = newHarness("http://192.0.2.1:40001/gen1?k=abc")
  h.conn:configure("192.0.2.40", "")
  h.answer("/shelly$", HT.shelly)
  h.answer("/settings$", HT.settings)
  h.answer("/status$", HT.status)
  T.eq("read while awake", h.status(), Connection.STATUS.CONNECTED)
  T.truthy("and known to sleep", h.conn.sleepy)
  T.falsy("no CoIoT wait for a device that sleeps", Timer["B1CoIoT"])
  T.eq("its actions aren't read until the battery module asks", h.waiting(), {})
  h.conn:read()
  h.answer("/status$", nil, 0)
  T.eq("one read it doesn't answer: asleep", h.status(), Connection.STATUS.SLEEPING)
  T.falsy("so no retry", Timer["B1Reconnect"])
  T.falsy("and no poll", Timer["B1Poll"])
  h.conn:wake()
  T.eq("a call reads its status first, as its settings are known", h.waiting(), { "http://192.0.2.40/status" })
  h.answer("/status$", nil, 0)
  T.eq("asleep again before it could be read", h.status(), Connection.STATUS.SLEEPING)
  h.conn:wake()
  local woke = {}
  for k, v in pairs(HT.status) do
    woke[k] = v
  end
  woke.bat = { value = 9, voltage = 2.4 }
  woke.mac = "02000000B010"
  h.answer("/status$", woke)
  T.eq("one request reads it", h.status(), Connection.STATUS.CONNECTED)
  T.eq("with its battery", Select(h.conn.status, "devicepower:0", "battery", "percent"), 9)
  T.eq("and nothing else asked", h.waiting(), {})
  h.conn:read()
  h.answer("/status$", nil, 0)
  h.conn:wake()
  h.answer("/status$", { mac = "02000000FFFF", tmp = HT.status.tmp })
  T.truthy("another device answering is asked who it is", h.waiting()[1]:find("/shelly$"))
  h.answer("/shelly$", nil, 0)
  h.conn:wake()
  local inF = {}
  for k, v in pairs(woke) do
    inF[k] = v
  end
  inF.tmp = { value = 71.6, units = "F", tC = 22, tF = 71.6, is_valid = true }
  h.answer("/status$", inF)
  T.truthy("a device switched to Fahrenheit is read in full again", (h.waiting()[1] or ""):find("/shelly$"))
  h.answer("/shelly$", nil, 0)
end

T.section("a Motion that drops off Wi-Fi goes Offline, as a powered Shelly does")
do
  local h = newHarness()
  h.conn:configure("192.0.2.44", "")
  h.answer("/shelly$", { type = "SHMOS-01", mac = "02000000B013", fw = "20230913-112003/v1.14.0-gcb84623" })
  h.answer("/settings$", MOTION.settings)
  h.answer("/status$", MOTION.status)
  T.eq("connected", h.status(), Connection.STATUS.CONNECTED)
  T.falsy("not taken for a sleeping device", h.conn.sleepy)
  for i = 1, 2 do
    h.conn:read()
    h.answer("/status$", nil, 0)
    T.eq("still connected after " .. i .. " failed reads", h.status(), Connection.STATUS.CONNECTED)
  end
  h.conn:read()
  h.answer("/status$", nil, 0)
  T.truthy("Offline after the third", h.status():find("^Offline"), h.status())
  T.eq("told of the loss once", h.lost, 1)
  T.truthy("and a retry", Timer["B1Reconnect"])
  h.conn:stop()
end

T.section("a read sent before an action's call doesn't undo what the call reports")
do
  local h = newHarness()
  h.conn:configure("192.0.2.45", "")
  h.answer("/shelly$", { type = "SHMOS-01", mac = "02000000B014", fw = "20230913-112003/v1.14.0-gcb84623" })
  h.answer("/settings$", MOTION.settings)
  h.answer("/status$", MOTION.status)
  h.conn:read()
  h.conn:report({ k = "abc", a = "motion_on" })
  T.eq("the call shows motion", h.changes["motion:0"] and h.changes["motion:0"].motion, true)
  h.conn:wake()
  h.answer("/status$", MOTION.status)
  T.eq("the read sent before it is not taken", h.changes["motion:0"].motion, true)
  local after = {}
  for k, v in pairs(MOTION.status) do
    after[k] = v
  end
  after.sensor = { motion = true, vibration = false, active = true, is_valid = true }
  h.answer("/status$", after)
  T.eq("the read after it is", h.changes["motion:0"].motion, true)
  T.eq("and none is left waiting", #h.waiting(), 0)
  h.conn:stop()
end

T.section("settings read again after an action's call don't undo what the call reports")
do
  local h = newHarness()
  h.conn:configure("192.0.2.45", "")
  h.answer("/shelly$", { type = "SHMOS-01", mac = "02000000B014", fw = "20230913-112003/v1.14.0-gcb84623" })
  h.answer("/settings$", MOTION.settings)
  h.answer("/status$", MOTION.status)
  h.conn:report({ k = "abc", a = "motion_on" })
  T.eq("the call shows motion", h.conn.status["motion:0"].motion, true)
  -- Refresh Device, a restart seen or a mode mismatch reads the settings again before the next status.
  h.conn:reloadConfig()
  h.answer("/settings$", MOTION.settings)
  T.eq("the status told with the settings still shows it", h.synced and h.synced["motion:0"].motion, true)
  T.eq("as does the connection's", h.conn.status["motion:0"].motion, true)
  h.conn:read()
  h.answer("/status$", MOTION.status)
  T.eq("until a read sent after the call says otherwise", h.conn.status["motion:0"].motion, false)
  h.conn:reloadConfig()
  h.answer("/settings$", MOTION.settings)
  T.eq("after which the settings bring nothing of the call back", h.conn.status["motion:0"].motion, false)
  h.conn:stop()
end

T.section("at a restart, a device known to sleep shows Sleeping, not Offline")
do
  local h = newHarness()
  h.conn:setSleepy(true)
  h.conn:configure("192.0.2.40", "")
  h.answer("/shelly$", nil, 0)
  T.eq("sleeping", h.status(), Connection.STATUS.SLEEPING)
  T.falsy("with no retry", Timer["B1Reconnect"])
end

T.section("a call's report reaches the sensors, and its press is told once")
do
  local h = newHarness("http://192.0.2.1:40001/gen1?k=abc")
  h.conn:configure("192.0.2.41", "")
  h.answer("/shelly$", BUTTON.shelly)
  h.answer("/settings$", BUTTON.settings)
  h.answer("/status$", BUTTON.status)
  h.conn:report({ k = "abc", a = "shortpush_url" })
  T.eq("the call's press", h.events, { "btn_down", "btn_up" })
  h.conn:read()
  h.answer("/status$", {
    inputs = { { input = 0, event = "S", event_cnt = 12 } },
    bat = { value = 70, voltage = 4.1 },
    charger = false,
  })
  T.eq("the read that counts it doesn't tell it again", h.events, { "btn_down", "btn_up" })
  h.conn:read()
  h.answer("/status$", {
    inputs = { { input = 0, event = "L", event_cnt = 13 } },
    bat = { value = 70, voltage = 4.1 },
    charger = false,
  })
  T.eq("a later press the read finds is told", h.events, { "btn_down", "btn_up", "btn_down", "long_push", "btn_up" })

  local asleep = newHarness()
  asleep.conn:setSleepy(true)
  asleep.conn:report({ k = "abc", u = "C", a = "report_url?hum=61&temp=21.50&id=shellyht-x" })
  T.eq("a report while the device can't be read", asleep.changes["temperature:0"], { id = 0, tC = 21.5, tF = 70.7 })
  T.eq("its humidity", asleep.changes["humidity:0"], { id = 0, rh = 61 })
end

T.section("a press told by its action URL and by a read is told once, in either order")
do
  local now = 1000000
  ShimSetClock(function()
    return now
  end)
  local function inputs(event, count)
    return { inputs = { { input = 0, event = event, event_cnt = count } }, bat = { value = 70, voltage = 4.1 } }
  end
  local function presses(h)
    local n = 0
    for _, e in ipairs(h.events) do
      if e == "btn_up" or e == "double_push" then
        n = n + 1
      end
    end
    return n
  end
  local h = newHarness("http://192.0.2.1:40001/gen1?k=abc")
  h.conn:configure("192.0.2.43", "")
  h.answer("/shelly$", BUTTON.shelly)
  h.answer("/settings$", BUTTON.settings)
  h.answer("/status$", inputs("S", 11))

  h.conn:read()
  h.conn:report({ k = "abc", a = "shortpush_url" })
  T.eq("the call first, with a read in flight", presses(h), 1)
  h.answer("/status$", inputs("S", 11))
  T.eq("which reads the old count", presses(h), 1)
  h.conn:read()
  h.answer("/status$", inputs("S", 12))
  T.eq("then a read at the new count doesn't tell it again", presses(h), 1)
  h.conn:read()
  h.answer("/status$", inputs("S", 13))
  T.eq("the next press, read without a call, is told", presses(h), 2)

  now = now + 60000
  h.conn:read()
  h.answer("/status$", inputs("SS", 14))
  T.eq("a read first tells the press", presses(h), 3)
  now = now + 500
  h.conn:report({ k = "abc", a = "double_shortpush_url" })
  T.eq("and its call, coming after, doesn't tell it again", presses(h), 3)
  now = now + 500
  h.conn:report({ k = "abc", a = "shortpush_url" })
  T.eq("the next press's call is told", presses(h), 4)
  h.conn:read()
  h.answer("/status$", inputs("S", 15))
  T.eq("and not again by its read", presses(h), 4)
  now = now + 60000
  h.conn:report({ k = "abc", a = "shortpush_url" })
  h.conn:report({ k = "abc", a = "shortpush_url" })
  T.eq("two calls before a read are two presses", presses(h), 6)
  h.conn:read()
  h.answer("/status$", inputs("S", 17))
  T.eq("and their read tells neither again", presses(h), 6)
  ShimSetClock(nil)
end

T.section("the driver's URL goes in each action the device reports on, naming it")
do
  local base = "http://192.0.2.1:40001/gen1?k=abc"
  local h = newHarness(base)
  h.conn:configure("192.0.2.42", "")
  h.answer("/shelly$", { type = "SHWT-1", mac = "02000000B011", fw = "20230913-112003/v1.14.0-gcb84623" })
  h.answer("/settings$", {
    device = { sleep_mode = true },
    sleep_mode = { period = 12, unit = "h" },
    sensors = { temperature_unit = "F" },
  })
  h.answer("/status$", FLOOD.status)
  local done
  h.conn:setUpReports():next(function(result)
    done = result.set
  end)
  h.answer("/settings/actions$", {
    actions = {
      report_url = { { index = 0, enabled = false, urls = {} } },
      flood_detected_url = { { index = 0, enabled = true, urls = { "http://installer/siren" } } },
      flood_gone_url = { { index = 0, enabled = false, urls = { "http://192.0.2.1:40001/gen1?k=abc&u=C&a=x" } } },
      temp_over_url = { { index = 0, enabled = false, urls = {} } },
    },
  })
  local set = {}
  for _ = 1, 10 do
    local w = h.waiting()
    if #w == 0 then
      break
    end
    set[#set + 1] = w[1]
    h.answer("/settings/actions%?", {})
  end
  T.eq("three set", done, 3)
  T.contains(
    "the driver's URL ahead of the installer's siren, which stays",
    set[1],
    "name=flood_detected_url&enabled=true&urls[]=http%3A%2F%2F192.0.2.1%3A40001%2Fgen1%3Fk%3Dabc%26u%3DF%26a%3D"
      .. "flood_detected_url&urls[]=http%3A%2F%2Finstaller%2Fsiren"
  )
  T.contains("the driver's own, moved", set[2], "name=flood_gone_url")
  T.contains(
    "named, in the device's scale",
    set[2],
    "urls[]=http%3A%2F%2F192.0.2.1%3A40001%2Fgen1%3Fk%3Dabc%26u%3DF%26a%3Dflood_gone_url"
  )
  T.contains("the report, which was empty", set[3], "name=report_url")
  T.excludes("an action the driver doesn't read left alone", table.concat(set, " "), "temp_over")
  T.truthy(
    "the key still first in the query, before the readings the device adds",
    Wake.carries("http://192.0.2.1:40001/gen1?k=abc&u=F&a=report_url", "abc")
  )
end

T.section("a device that lists its action URLs as objects takes them back as objects")
do
  local base = "http://192.0.2.1:40001/gen1?k=abc"
  local h = newHarness(base)
  h.conn:configure("192.0.2.46", "")
  h.answer("/shelly$", { type = "SHMOS-01", mac = "02000000B015", fw = "20230913-112003/v1.14.0-gcb84623" })
  h.answer("/settings$", MOTION.settings)
  h.answer("/status$", MOTION.status)
  -- The read it sends on connecting finds nothing to set.
  h.answer("/settings/actions$", { actions = {} }, nil, true)
  local done
  h.conn:setUpActions(true):next(function(n)
    done = n
  end)
  h.answer("/settings/actions$", {
    actions = {
      motion_on = { { index = 0, enabled = true, urls = { { url = base, int = "0000-0000" } } } },
      motion_off = {
        {
          index = 0,
          enabled = true,
          urls = {
            { url = "http://installer/log", int = "0000-0000" },
            { url = "http://192.0.2.9:40001/gen1?k=abc", int = "0800-2000" },
          },
        },
      },
      tamper_alarm_on = {
        { index = 0, enabled = true, urls = { { url = "http://installer/siren", int = "0000-0000" } } },
      },
      bright_url = { { index = 0, enabled = false, urls = {} } },
    },
  })
  local set = {}
  for _ = 1, 10 do
    local w = h.answer("/settings/actions%?", {}, nil, true)
    if not w then
      break
    end
    set[#set + 1] = w.url
  end
  local all = table.concat(set, " ")
  T.eq("only the driver's moved URL is set", done, 1)
  T.excludes("the driver's own URL, already right, is not set again", all, "name=motion_on")
  T.contains("the moved one is set", set[1] or "", "name=motion_off")
  T.contains("someone else's URL beside it kept first", set[1] or "", "urls[0][url]=http%3A%2F%2Finstaller%2Flog")
  T.contains("with its time window", set[1] or "", "urls[0][int]=0000-0000")
  T.contains(
    "the driver's as an object's url",
    set[1] or "",
    "urls[1][url]=http%3A%2F%2F192.0.2.1%3A40001%2Fgen1%3Fk%3Dabc"
  )
  T.contains("keeping its time window", set[1] or "", "urls[1][int]=0800-2000")
  T.excludes("the old address is not kept as well", set[1] or "name=", "192.0.2.9")
  T.excludes("nor a third URL added", set[1] or "name=", "urls[2]")
  T.excludes("not as a plain URL", all, "urls[]=")
  T.excludes("someone else's URL in an object is left alone", all, "tamper_alarm")
  h.conn:stop()
end

T.section("an empty action on such a device gets the driver's URL as an object, in the slot's time window")
do
  local base = "http://192.0.2.1:40001/gen1?k=abc"
  local h = newHarness(base)
  h.conn:configure("192.0.2.47", "")
  h.answer("/shelly$", { type = "SHMOS-01", mac = "02000000B016", fw = "20230913-112003/v1.14.0-gcb84623" })
  h.answer("/settings$", MOTION.settings)
  h.answer("/status$", MOTION.status)
  -- The read it sends on connecting finds nothing to set.
  h.answer("/settings/actions$", { actions = {} }, nil, true)
  h.conn:setUpActions(true)
  h.answer("/settings/actions$", {
    actions = {
      motion_on = { { index = 0, enabled = false, urls = { { url = "", int = "0800-2000" } } } },
      motion_off = { { index = 0, enabled = false, urls = { { url = "", int = 2000 } } } },
    },
  })
  local off = (h.answer("name=motion_off", {}, nil, true) or {}).url or ""
  T.contains("a slot's window that isn't text is not sent", off, "urls[0][url]=")
  T.contains("the whole day instead", off, "urls[0][int]=0000-0000")
  local w = (h.answer("name=motion_on", {}, nil, true) or {}).url or ""
  T.contains("the empty one is set", w, "name=motion_on")
  T.contains("with the driver's URL", w, "urls[0][url]=http%3A%2F%2F192.0.2.1%3A40001%2Fgen1%3Fk%3Dabc")
  T.contains("in the empty slot's time window", w, "urls[0][int]=0800-2000")
  h.conn:stop()
end

T.section("on firmware that takes objects but lists every action empty, the object form is tried and then kept")
do
  local base = "http://192.0.2.1:40001/gen1?k=abc"
  local enc = "http%3A%2F%2F192.0.2.1%3A40001%2Fgen1%3Fk%3Dabc"
  local h = newHarness(base)
  h.conn:configure("192.0.2.48", "")
  h.answer("/shelly$", { type = "SHMOS-01", mac = "02000000B017", fw = "20230913-112003/v1.14.0-gcb84623" })
  h.answer("/settings$", MOTION.settings)
  h.answer("/status$", MOTION.status)
  -- The read it sends on connecting finds nothing to set.
  h.answer("/settings/actions$", { actions = {} }, nil, true)
  local done
  h.conn:setUpActions(true):next(function(n)
    done = n
  end)
  local function listing(name, urls)
    return { actions = { [name] = { { index = 0, enabled = true, urls = urls } } } }
  end
  h.answer("/settings/actions$", {
    actions = {
      motion_on = { { index = 0, enabled = false, urls = {} } },
      motion_off = { { index = 0, enabled = false, urls = {} } },
    },
  })
  local first = h.answer("name=motion_off", listing("motion_off", {}), nil, true)
  T.contains("the first write is a plain URL", first and first.url or "", "urls[]=" .. enc)
  T.eq("which the device ignored, so nothing is counted yet", done, nil)
  local retry = h.answer("name=motion_off", listing("motion_off", { { url = base, int = "0000-0000" } }), nil, true)
  T.contains("it is tried again as an object", retry and retry.url or "", "urls[0][url]=" .. enc)
  T.contains("for the whole day", retry and retry.url or "", "urls[0][int]=0000-0000")
  local on = h.answer("name=motion_on", listing("motion_on", { { url = base, int = "0000-0000" } }), nil, true)
  T.contains("the next action goes out as an object at once", on and on.url or "", "urls[0][url]=" .. enc)
  T.eq("and both count once they're listed", done, 2)
  T.eq("with nothing left waiting", #h.waiting(), 0)
  h.conn:stop()
end

T.section("an action the device doesn't keep in either form is not counted")
do
  local base = "http://192.0.2.1:40001/gen1?k=abc"
  local h = newHarness(base)
  h.conn:configure("192.0.2.49", "")
  h.answer("/shelly$", { type = "SHMOS-01", mac = "02000000B018", fw = "20230913-112003/v1.14.0-gcb84623" })
  h.answer("/settings$", MOTION.settings)
  h.answer("/status$", MOTION.status)
  h.answer("/settings/actions$", { actions = {} }, nil, true)
  local done
  h.conn:setUpActions(true):next(function(n)
    done = n
  end)
  local empty = { actions = { motion_on = { { index = 0, enabled = false, urls = {} } } } }
  h.answer("/settings/actions$", empty)
  T.truthy("a plain write", h.answer("name=motion_on", empty, nil, true))
  T.truthy("then an object one", h.answer("urls%[0%]%[url%]", empty, nil, true))
  T.eq("and none counted", done, 0)
  T.eq("nor tried a third time", #h.waiting(), 0)
  h.conn:stop()
end

T.section("firmware that lists plain URLs still gets plain URLs, someone else's kept beside the driver's")
do
  local base = "http://192.0.2.1:40001/gen1?k=abc"
  local h = newHarness(base)
  h.conn:configure("192.0.2.50", "")
  h.answer("/shelly$", { type = "SHMOS-01", mac = "02000000B019", fw = "20230913-112003/v1.14.0-gcb84623" })
  h.answer("/settings$", MOTION.settings)
  h.answer("/status$", MOTION.status)
  h.answer("/settings/actions$", { actions = {} }, nil, true)
  local done
  h.conn:setUpActions(true):next(function(n)
    done = n
  end)
  h.answer("/settings/actions$", {
    actions = {
      motion_on = {
        { index = 0, enabled = true, urls = { "http://installer/log", "http://192.0.2.9:40001/gen1?k=abc" } },
      },
    },
  })
  local kept = { actions = { motion_on = { { index = 0, enabled = true, urls = { "http://installer/log", base } } } } }
  local w = (h.answer("name=motion_on", kept, nil, true) or {}).url or ""
  T.contains(
    "both go out as plain URLs, in order",
    w,
    "urls[]=http%3A%2F%2Finstaller%2Flog&urls[]=http%3A%2F%2F192.0.2.1%3A40001%2Fgen1%3Fk%3Dabc"
  )
  T.excludes("not as objects", w, "urls[0]")
  T.eq("counted once", done, 1)
  T.eq("with no second write", #h.waiting(), 0)
  h.conn:stop()
end

T.finish()
