-- Tests for src/shelly/sensors.lua: temperature and humidity connections and variables, flood, presence zone, door or
-- window and motion contacts and events, illuminance, battery and signal variables, all kept by component key.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_sensors.lua

local T = require("testlib")
require("c4_local")
local S = require("shelly_fixtures")

local sent = {}
function C4:SendToProxy(idBinding, command, params, message)
  sent[#sent + 1] = { id = idBinding, command = command, params = params, message = message }
end
local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end
local now = 0
ShimSetClock(function()
  return now
end)

local bindings = require("lib.bindings")
local events = require("lib.events")
local Sensors = require("shelly.sensors")

-- Shapes as the mock's profiles give them.
local function ht(tC, rh)
  return {
    ["temperature:0"] = { id = 0, tC = tC, tF = tC and (tC * 9 / 5 + 32) or nil },
    ["humidity:0"] = { id = 0, rh = rh },
    ["devicepower:0"] = { id = 0, battery = { V = 3.0, percent = 100 }, external = { present = false } },
    wifi = { rssi = -61.0 },
  }
end
local htConfig = {
  ["temperature:0"] = { id = 0, name = nil, report_thr_C = 0.5 },
  ["humidity:0"] = { id = 0, name = nil, report_thr = 5.0 },
  ["devicepower:0"] = { id = 0 },
}

local function measurement(key)
  return bindings:getDynamicBinding("measurement", key)
end
local function contact(key)
  return bindings:getDynamicBinding("sensor", key)
end
local function eventOf(key)
  return Select(events:getEvents(), "sensor", key)
end
local function firedOnly(key)
  local id = Select(eventOf(key), "eventId")
  return #fired == 1 and fired[1] == id
end
local function commandsTo(id)
  local out = {}
  for _, s in ipairs(sent) do
    if s.id == id then
      out[#out + 1] = s.command .. "/" .. s.message
    end
  end
  return table.concat(out, ",")
end
local function lastValueTo(id)
  for i = #sent, 1, -1 do
    if sent[i].id == id and sent[i].command == "VALUE_CHANGED" then
      return sent[i].params
    end
  end
end

T.section("temperature and humidity")
local sensors = Sensors:new()
sensors:sync(htConfig, ht(21.04, 45.26))
local shim = ShimDynamicBindings()
local t, h = measurement("temperature:0"), measurement("humidity:0")
T.truthy("a connection for each", t and h)
T.eq("temperature is a TEMPERATURE_VALUE", shim[t.bindingId].class, "TEMPERATURE_VALUE")
T.eq("humidity is a HUMIDITY_VALUE", shim[h.bindingId].class, "HUMIDITY_VALUE")
T.eq("the first takes the plain name", shim[t.bindingId].name, "Temperature")
T.eq("as a provider", shim[t.bindingId].provider, true)
T.eq("Celsius to 0.1", Variables["Temperature C"], "21")
T.eq("Fahrenheit to 0.1", Variables["Temperature F"], "69.9")
T.eq("humidity to 0.1", Variables["Humidity"], "45.3")
T.eq("the connection hears the reading", Select(lastValueTo(t.bindingId), "CELSIUS"), 21)
T.eq("humidity as percent", Select(lastValueTo(h.bindingId), "SCALE"), "PERCENT")

sent = {}
sensors:changed("temperature:0", { id = 0, tC = 21.01, tF = 69.8 })
T.eq("a change below the rounding tells nothing", commandsTo(t.bindingId), "")
sensors:changed("temperature:0", { id = 0, tC = 22.5, tF = 72.5 })
T.eq("a change tells the connection", commandsTo(t.bindingId), "VALUE_CHANGED/NOTIFY")
T.eq("and the variable", Variables["Temperature C"], "22.5")
sensors:changed("temperature:0", { id = 0, tC = 23 })
T.eq("Fahrenheit from Celsius where the device gives none", Variables["Temperature F"], "73.4")
sensors:changed("temperature:0", { id = 0, tC = 0 / 0 })
T.eq("a reading that is not a number is dropped", Variables["Temperature C"], "23")

T.section("a value asked for")
sent = {}
now = 10000
OBC[t.bindingId](t.bindingId, "TEMPERATURE_VALUE", true)
T.eq("a bind is told the reading", commandsTo(t.bindingId), "VALUE_CHANGED/NOTIFY")
sent = {}
RFP[t.bindingId](t.bindingId, "GET_SENSOR_VALUE", {})
T.eq("an ask with the bind is answered by it", commandsTo(t.bindingId), "")
now = 12000
RFP[t.bindingId](t.bindingId, "GET_SENSOR_VALUE", {})
T.eq("a later ask is answered", commandsTo(t.bindingId), "VALUE_CHANGED/NOTIFY")

T.section("add-on sensors")
local uni = {
  ["temperature:100"] = { id = 100, tC = 10 },
  ["temperature:101"] = { id = 101, tC = 11 },
  ["humidity:100"] = { id = 100, rh = 50 },
}
local uniConfig = {
  ["temperature:100"] = { id = 100 },
  ["temperature:101"] = { id = 101, name = "Tank" },
  ["humidity:100"] = { id = 100 },
}
local addon = Sensors:new()
addon:sync(uniConfig, uni)
shim = ShimDynamicBindings()
T.eq("the first add-on is Temperature", shim[measurement("temperature:100").bindingId].name, "Temperature")
T.eq("the next is named by the device", shim[measurement("temperature:101").bindingId].name, "Tank")
T.eq("its variables are numbered", Variables["Temperature 2 C"], "11")
T.eq("the first's are plain", Variables["Temperature C"], "10")
T.eq("the H&T's sensors are gone", measurement("humidity:0"), nil)

T.section("both the device's own and an add-on")
local both = Sensors:new()
both:sync({}, { ["temperature:0"] = { id = 0, tC = 30 }, ["temperature:100"] = { id = 100, tC = 5 } })
shim = ShimDynamicBindings()
T.eq("the device's own keeps the plain name", shim[measurement("temperature:0").bindingId].name, "Temperature")
T.eq("the add-on takes the next number", shim[measurement("temperature:100").bindingId].name, "Temperature 2")
T.eq("and its variables", Variables["Temperature 2 C"], "5")

T.section("flood")
local flood = Sensors:new()
fired = {}
sent = {}
flood:sync({ ["flood:0"] = { id = 0, name = nil } }, { ["flood:0"] = { id = 0, alarm = true, mute = false } })
local f = contact("flood:0")
shim = ShimDynamicBindings()
T.truthy("a contact for a flood sensor", f)
T.eq("a CONTACT_SENSOR", shim[f.bindingId].class, "CONTACT_SENSOR")
T.eq("named Flood", shim[f.bindingId].name, "Flood")
T.eq("water shows as STATE_OPENED first", commandsTo(f.bindingId), "STATE_OPENED/NOTIFY")
T.eq("the first sync fires nothing", #fired, 0)
T.eq("Flood Detected named", Select(eventOf("flood:0:detected"), "name"), "Flood Detected")
T.eq(
  "and a Flood Detected variable says so from the first sync, for programming to test",
  Variables["Flood Detected"],
  "1"
)
sent = {}
flood:changed("flood:0", { id = 0, alarm = false, mute = false })
T.eq("dry is CLOSED", commandsTo(f.bindingId), "CLOSED/NOTIFY")
T.truthy("and fires Flood Cleared", firedOnly("flood:0:cleared"))
T.eq("with the variable false", Variables["Flood Detected"], "0")
fired = {}
flood:changed("flood:0", { id = 0, alarm = false, mute = true })
T.eq("the same state fires nothing", #fired, 0)
flood:changed("flood:0", { id = 0, alarm = true })
T.truthy("water again fires Flood Detected", firedOnly("flood:0:detected"))
fired = {}
flood:sync({ ["flood:0"] = { id = 0 } }, { ["flood:0"] = { id = 0, alarm = false } })
T.eq("a change found by a reconnect's sync shows", Select(sent[#sent], "command"), "CLOSED")
T.truthy("and fires its event, as the proxy fires Closed", firedOnly("flood:0:cleared"))
fired = {}
flood:sync({ ["flood:0"] = { id = 0 } }, { ["flood:0"] = { id = 0, alarm = false } })
T.eq("a sync with no change fires nothing", #fired, 0)

T.section("a flood sensor with a cable")
do
  local CONFIG = { ["flood:0"] = { id = 0 } }
  local function reading(errors)
    return { id = 0, alarm = false, mute = false, errors = errors }
  end
  T.eq("one that never said it has one gets no variable", Variables["Flood Cable Unplugged"], nil)
  flood:changed("flood:0", reading({ "other" }))
  T.eq("nor does another error give it one", Variables["Flood Cable Unplugged"], nil)
  flood:tellsCable()
  T.eq("one that can say so starts with it plugged in", Variables["Flood Cable Unplugged"], "0")
  fired, sent = {}, {}
  flood:changed("flood:0", reading({ "cable_unplugged" }))
  T.eq("unplugged shows", Variables["Flood Cable Unplugged"], "1")
  T.eq("and leaves the contact and Flood Detected as they were", #sent + #fired, 0)
  T.eq("Flood Detected too", Variables["Flood Detected"], "0")
  flood:sync(CONFIG, { ["flood:0"] = reading({ "cable_unplugged" }) })
  flood:tellsCable()
  T.eq("it stays while the sensor says so", Variables["Flood Cable Unplugged"], "1")

  S.freshPersist()
  local after = Sensors:new()
  after:restore()
  T.eq("through a restart", after.contacts["flood:0"].unplugged, true)
  after:changed("flood:0", { alarm = true })
  T.eq("a report of water alone says nothing of the cable", Variables["Flood Cable Unplugged"], "1")
  after:sync(CONFIG, { ["flood:0"] = reading() })
  T.eq("a whole status without the error has it back", Variables["Flood Cable Unplugged"], "0")
  after:changed("flood:0", reading({ "cable_unplugged" }))
  after:changed("flood:0", reading())
  T.eq("as does the error gone while the Shelly is awake", Variables["Flood Cable Unplugged"], "0")

  after:sync({ ["flood:0"] = { id = 0 }, ["flood:1"] = { id = 1 } }, {
    ["flood:0"] = reading(),
    ["flood:1"] = { id = 1, alarm = false, errors = { "cable_unplugged" } },
  })
  T.eq("one that says so without being asked gets the variable too", Variables["Flood 2 Cable Unplugged"], "1")
  T.eq("of its own", Variables["Flood Cable Unplugged"], "0")
  after:sync({}, {})
  T.eq("a sensor gone loses it", Variables["Flood Cable Unplugged"], nil)
  T.eq("as does the second", Variables["Flood 2 Cable Unplugged"], nil)
end

T.section("smoke")
do
  local smoke = Sensors:new()
  fired = {}
  sent = {}
  smoke:sync({ ["smoke:0"] = { id = 0, name = nil } }, { ["smoke:0"] = { id = 0, alarm = false, mute = false } })
  local sm = contact("smoke:0")
  shim = ShimDynamicBindings()
  T.truthy("a contact for a smoke sensor", sm)
  T.eq("a CONTACT_SENSOR", shim[sm.bindingId].class, "CONTACT_SENSOR")
  T.eq("named Smoke", shim[sm.bindingId].name, "Smoke")
  T.eq("clear air shows as STATE_CLOSED first", commandsTo(sm.bindingId), "STATE_CLOSED/NOTIFY")
  T.eq("its mute state goes to Smoke Muted", Variables["Smoke Muted"], "0")
  T.eq("Smoke Detected named", Select(eventOf("smoke:0:detected"), "name"), "Smoke Detected")
  T.eq("Smoke Cleared named", Select(eventOf("smoke:0:cleared"), "name"), "Smoke Cleared")
  T.eq("the first sync fires nothing", #fired, 0)
  sent = {}
  T.eq("Smoke Detected false in clear air", Variables["Smoke Detected"], "0")
  smoke:changed("smoke:0", { id = 0, alarm = true, mute = false })
  T.eq("smoke is OPENED", commandsTo(sm.bindingId), "OPENED/NOTIFY")
  T.truthy("and fires Smoke Detected", firedOnly("smoke:0:detected"))
  T.eq("with the Smoke Detected variable true", Variables["Smoke Detected"], "1")
  fired = {}
  smoke:changed("smoke:0", { id = 0, alarm = true, mute = true })
  T.eq("a mute fires nothing", #fired, 0)
  T.eq("but shows", Variables["Smoke Muted"], "1")
  smoke:changed("smoke:0", { id = 0, alarm = false, mute = false })
  T.truthy("clear air again fires Smoke Cleared", firedOnly("smoke:0:cleared"))
  smoke:sync({ ["smoke:0"] = { id = 0 } }, { ["smoke:0"] = { id = 0, alarm = true } })
  T.eq("a status without the mute state keeps Smoke Muted", Variables["Smoke Muted"], "0")
  smoke:sync({}, {})
  T.eq("a smoke sensor gone loses its contact", contact("smoke:0"), nil)
  T.eq("and its mute variable", Variables["Smoke Muted"], nil)
  T.eq("and its state variable", Variables["Smoke Detected"], nil)
  smoke:sync(
    { ["smoke:0"] = { id = 0 }, ["smoke:1"] = { id = 1 } },
    { ["smoke:0"] = { id = 0, alarm = false }, ["smoke:1"] = { id = 1, alarm = true } }
  )
  T.eq("a second smoke sensor's is numbered", Variables["Smoke 2 Detected"], "1")
  smoke:sync({}, {})
end

T.section("a door or window contact and a motion sensor")
local dw = Sensors:new()
fired = {}
sent = {}
dw:sync({ ["window:0"] = { id = 0 } }, { ["window:0"] = { id = 0, open = false } })
local door = contact("window:0")
shim = ShimDynamicBindings()
T.truthy("a contact for a door or window", door)
T.eq("named Door/Window", shim[door.bindingId].name, "Door/Window")
T.eq("closed shows as STATE_CLOSED first", commandsTo(door.bindingId), "STATE_CLOSED/NOTIFY")
T.eq("Door/Window Opened named", Select(eventOf("window:0:opened"), "name"), "Door/Window Opened")
sent = {}
dw:changed("window:0", { id = 0, open = true })
T.eq("open is OPENED", commandsTo(door.bindingId), "OPENED/NOTIFY")
T.truthy("and fires Door/Window Opened", firedOnly("window:0:opened"))
T.eq("with a Door/Window Open variable true", Variables["Door/Window Open"], "1")
local motion = Sensors:new()
fired = {}
motion:sync({ ["motion:0"] = { id = 0 } }, { ["motion:0"] = { id = 0, motion = false } })
local moving = contact("motion:0")
T.truthy("a contact for a motion sensor", moving)
T.eq("Motion Detected false while still", Variables["Motion Detected"], "0")
motion:changed("motion:0", { id = 0, motion = true })
T.truthy("motion fires Motion Detected", firedOnly("motion:0:detected"))
T.eq("with the Motion Detected variable true", Variables["Motion Detected"], "1")
T.eq("named so", Select(eventOf("motion:0:detected"), "name"), "Motion Detected")

T.section("presence zones")
local presence = Sensors:new()
fired = {}
sent = {}
local zoneConfig = {
  presence = { num_tracks = 1, main_zone = "presencezone:200" },
  ["presencezone:200"] = { id = 200, name = nil, enable = true },
  ["presencezone:201"] = { id = 201, name = "Desk", enable = true },
  ["illuminance:0"] = { id = 0, dark_thr = 30, bright_thr = 500 },
}
local zoneStatus = {
  presence = { live_track = false },
  ["presencezone:200"] = { id = 200, value = false, num_objects = 0 },
  ["presencezone:201"] = { id = 201, value = true, num_objects = 2 },
  ["illuminance:0"] = { id = 0, lux = 123.4, illumination = "twilight" },
}
presence:sync(zoneConfig, zoneStatus)
shim = ShimDynamicBindings()
local z1, z2 = contact("presencezone:200"), contact("presencezone:201")
T.eq("zones are numbered from 1", shim[z1.bindingId].name, "Zone 1")
T.eq("or named by the device", shim[z2.bindingId].name, "Desk")
T.eq("vacant shows CLOSED", commandsTo(z1.bindingId), "STATE_CLOSED/NOTIFY")
T.eq("occupied shows OPENED", commandsTo(z2.bindingId), "STATE_OPENED/NOTIFY")
T.eq("people in a zone", Variables["Zone 2 Objects"], "2")
T.eq("named by number even when the zone has a name", Variables["Zone 1 Objects"], "0")
T.eq("illuminance in lux", Variables["Illuminance"], "123")
T.eq("Desk Occupied named", Select(eventOf("presencezone:201:occupied"), "name"), "Desk Occupied")
presence:changed("presencezone:200", { id = 200, value = true, num_objects = 1 })
T.truthy("someone in fires Zone Occupied", firedOnly("presencezone:200:occupied"))
T.eq("and counts them", Variables["Zone 1 Objects"], "1")
fired = {}
presence:changed("presencezone:201", { id = 201, value = false, num_objects = 0 })
T.truthy("leaving fires Zone Vacant", firedOnly("presencezone:201:vacant"))
presence:changed("illuminance:0", { id = 0, lux = 600, illumination = "bright" })
T.eq("illuminance follows", Variables["Illuminance"], "600")

T.section("illuminance without lux")
-- Another device, with nothing kept from the one before.
Sensors:new():sync({}, {})
local dark = Sensors:new()
dark:sync({ ["illuminance:0"] = { id = 0 } }, { ["illuminance:0"] = { id = 0, illumination = "dark" } })
T.eq("no variable when the device gives only words", Variables["Illuminance"], nil)

T.section("illumination")
-- As a Presence Gen4 reports it: a light level and no lux.
local light = Sensors:new()
fired = {}
light:sync({ ["illuminance:0"] = { id = 0 } }, { ["illuminance:0"] = { id = 0, illumination = "twilight" } })
T.eq("the light level shows", Variables["Illumination"], "Twilight")
T.eq("still no lux", Variables["Illuminance"], nil)
T.eq("the first level fires nothing", #fired, 0)
T.eq("Illumination Dark named", Select(eventOf("illuminance:0:dark"), "name"), "Illumination Dark")
T.truthy("and Twilight", eventOf("illuminance:0:twilight"))
T.truthy("and Bright", eventOf("illuminance:0:bright"))
light:changed("illuminance:0", { id = 0, illumination = "dark" })
T.eq("follows a change", Variables["Illumination"], "Dark")
T.truthy("and fires Illumination Dark", firedOnly("illuminance:0:dark"))
fired = {}
light:changed("illuminance:0", { id = 0, illumination = "dark" })
T.eq("the same level fires nothing", #fired, 0)
light:changed("illuminance:0", { id = 0, illumination = "dusk" })
T.eq("a level it doesn't know changes nothing", Variables["Illumination"], "Dark")
T.eq("and fires nothing", #fired, 0)
S.freshPersist()
local relit = Sensors:new()
relit:restore()
relit:sync({ ["illuminance:0"] = { id = 0 } }, { ["illuminance:0"] = { id = 0, illumination = "bright" } })
T.eq("after a restart", Variables["Illumination"], "Bright")
T.truthy("a change from the level kept fires", firedOnly("illuminance:0:bright"))
fired = {}
relit:sync(
  { ["illuminance:0"] = { id = 0 }, ["illuminance:1"] = { id = 1 } },
  { ["illuminance:0"] = { id = 0, illumination = "bright" }, ["illuminance:1"] = { id = 1, illumination = "dark" } }
)
T.eq("a second sensor is numbered", Variables["Illumination 2"], "Dark")
T.eq("named so", Select(eventOf("illuminance:1:dark"), "name"), "Illumination 2 Dark")
T.eq("and its first level fires nothing", #fired, 0)
relit:sync({}, {})
T.eq("a sensor gone loses its variable", Variables["Illumination"], nil)
T.eq("as does the second", Variables["Illumination 2"], nil)
T.eq("and its events", eventOf("illuminance:0:dark"), nil)
T.eq("all of them", eventOf("illuminance:1:bright"), nil)

T.section("illumination from a Gen1 Shelly")
do
  local Gen1 = require("shelly.gen1")
  local function reads(level)
    local lux = { value = 10, illumination = level, is_valid = true }
    return Gen1.sensors({ lux = lux }, {}, { type = "SHDW-2" })
  end
  local door = Sensors:new()
  fired = {}
  door:sync({}, reads("twilight"))
  T.eq("its level shows", Variables["Illumination"], "Twilight")
  door:changed("illuminance:0", reads("dark")["illuminance:0"])
  T.eq("follows a change", Variables["Illumination"], "Dark")
  T.truthy("and fires Illumination Dark", firedOnly("illuminance:0:dark"))
  door:sync({}, {})
end

T.section("battery and signal")
local battery = Sensors:new()
fired = {}
local status = ht(20, 40)
status["devicepower:0"].battery.percent = 15
battery:sync(htConfig, status)
T.eq("battery in percent", Variables["Battery"], "15")
T.eq("signal in dBm", Variables["Signal"], "-61")
T.eq("low at the first sync fires nothing", #fired, 0)
T.eq("Battery Low named", Select(eventOf("battery:low"), "name"), "Battery Low")
battery:changed("devicepower:0", { id = 0, battery = { V = 2.9, percent = 30 } })
T.eq("a rise fires nothing", #fired, 0)
battery:changed("devicepower:0", { id = 0, battery = { V = 2.8, percent = 20 } })
T.truthy("falling to 20 fires Battery Low", firedOnly("battery:low"))
fired = {}
battery:changed("devicepower:0", { id = 0, battery = { V = 2.7, percent = 10 } })
T.eq("staying low fires nothing again", #fired, 0)
local lowStatus = ht(20, 40)
lowStatus["devicepower:0"].battery.percent = 50
battery:sync(htConfig, lowStatus)
fired = {}
lowStatus["devicepower:0"].battery.percent = 18
battery:sync(htConfig, lowStatus)
T.truthy("falling to low while disconnected fires Battery Low at the reconnect", firedOnly("battery:low"))
fired = {}
battery:changed("devicepower:0", { id = 0, battery = { percent = 60 } })
fired = {}
for _, percent in ipairs({ 21, 20, 21, 20, 25, 19 }) do
  battery:changed("devicepower:0", { id = 0, battery = { percent = percent } })
end
T.truthy("wavering around 20 fires Battery Low once", firedOnly("battery:low"))
fired = {}
battery:changed("devicepower:0", { id = 0, battery = { percent = 26 } })
battery:changed("devicepower:0", { id = 0, battery = { percent = 20 } })
T.truthy("and again once it has been back above 25", firedOnly("battery:low"))
fired = {}
battery:changed("wifi", { rssi = -70 })
T.eq("signal follows", Variables["Signal"], "-70")

T.section("nulls in a delta")
local held = Sensors:new()
held:sync(htConfig, ht(20, 40))
held:changed("humidity:0", nil)
T.eq("a removed status leaves the variable", Variables["Humidity"], "40")

T.section("a sensor that can't read")
local unplugged = Sensors:new()
local probe = { ["temperature:100"] = { id = 100 } }
unplugged:sync(probe, { ["temperature:100"] = { id = 100, tC = 21.5, tF = 70.7 } })
local m100 = measurement("temperature:100")
unplugged:changed("temperature:100", { id = 100, tC = NULL, tF = NULL, errors = { "read" } })
T.eq("keeps its Celsius variable, which programming may use", Variables["Temperature C"], "21.5")
T.eq("and its Fahrenheit one", Variables["Temperature F"], "70.7")
T.eq("but has no reading", unplugged.measurements["temperature:100"].value, nil)
sent = {}
RFP[m100.bindingId](m100.bindingId, "GET_VALUE", {})
T.eq("so an ask gets no old reading", lastValueTo(m100.bindingId), nil)
now = now + 5000
OBC[m100.bindingId](m100.bindingId, "TEMPERATURE_VALUE", 1)
T.eq("nor does a bind", lastValueTo(m100.bindingId), nil)
unplugged:sync(probe, { ["temperature:100"] = { id = 100, errors = { "read" } } })
T.eq("a sync of a sensor that can't read keeps the variable too", Variables["Temperature C"], "21.5")
T.eq("with still no reading to give", unplugged.measurements["temperature:100"].value, nil)
unplugged:changed("temperature:100", { id = 100, tC = 22, tF = 71.6 })
T.eq("a reading again shows", Variables["Temperature C"], "22")
do
  local dim = Sensors:new()
  local lit = { ["illuminance:0"] = { id = 0 }, ["devicepower:0"] = { id = 0 } }
  dim:sync(lit, {
    ["illuminance:0"] = { id = 0, lux = 120, illumination = "bright" },
    ["devicepower:0"] = { id = 0, battery = { V = 3, percent = 80 } },
    wifi = { rssi = -55 },
  })
  dim:sync(lit, { ["illuminance:0"] = { id = 0 }, ["devicepower:0"] = { id = 0 }, wifi = {} })
  T.eq("an illuminance sensor with no reading at a sync keeps its variable", Variables["Illuminance"], "120")
  T.eq("and its light level", Variables["Illumination"], "Bright")
  T.eq("as a battery with none keeps its own", Variables["Battery"], "80")
  T.eq("and the signal", Variables["Signal"], "-55")
  dim:sync({}, {})
  T.eq("each goes with its component", Variables["Illuminance"], nil)
  T.eq("the battery too", Variables["Battery"], nil)
end

T.section("a sensor that goes")
local gone = Sensors:new()
gone:sync(htConfig, ht(20, 40))
gone:sync({}, { wifi = { rssi = -50 } })
T.eq("loses its connection", measurement("temperature:0"), nil)
T.eq("its variables", Variables["Temperature C"], nil)
T.eq("and humidity's", Variables["Humidity"], nil)
T.eq("the battery goes with its component", Variables["Battery"], nil)
T.eq("and its event", eventOf("battery:low"), nil)
T.eq("signal stays", Variables["Signal"], "-50")

T.section("a report before the first sync after a restart")
Sensors:new()
  :sync({ ["temperature:0"] = { id = 0 }, ["temperature:100"] = { id = 100 }, ["presencezone:201"] = { id = 201 } }, {
    ["temperature:0"] = { id = 0, tC = 18 },
    ["temperature:100"] = { id = 100, tC = 30 },
    ["presencezone:201"] = { id = 201, value = false, num_objects = 0 },
  })
S.freshPersist()
local early = Sensors:new()
early:restore()
early:changed("temperature:100", { id = 100, tC = 31 })
T.eq("an add-on's reading doesn't land in the device's own variable", Variables["Temperature C"], "18")
T.eq("but in its own, by the number kept from before", Variables["Temperature 2 C"], "31")
early:changed("presencezone:201", { id = 201, value = true, num_objects = 2 })
T.eq("a second zone doesn't land in the first's", Variables["Zone 1 Objects"], nil)
T.eq("but in its own", Variables["Zone 2 Objects"], "2")
early:sync(
  { ["temperature:0"] = { id = 0 }, ["temperature:100"] = { id = 100 }, ["presencezone:201"] = { id = 201 } },
  {
    ["temperature:0"] = { id = 0, tC = 18 },
    ["temperature:100"] = { id = 100, tC = 31 },
    ["presencezone:201"] = { id = 201, value = true, num_objects = 2 },
  }
)
T.eq("the sync shows it in its own", Variables["Temperature 2 C"], "31")
T.eq("and the zone in its own", Variables["Zone 2 Objects"], "2")
Sensors:new():sync({}, {})

T.section("across a restart")
Sensors:new():sync(
  { ["flood:0"] = { id = 0 } },
  { ["flood:0"] = { id = 0, alarm = false }, ["devicepower:0"] = {
    id = 0,
    battery = { percent = 80 },
  } }
)
T.truthy("a flood sensor's event is saved", eventOf("flood:0:detected"))
S.freshPersist()
local restarted = Sensors:new()
restarted:restore()
T.truthy("its contact comes back before the device is reached", restarted.contacts["flood:0"])
restarted:sync({ ["temperature:0"] = { id = 0 } }, { ["temperature:0"] = { id = 0, tC = 5 } })
T.eq("a flood sensor gone while the driver was down loses its connection", contact("flood:0"), nil)
T.eq("and its events", eventOf("flood:0:cleared"), nil)
T.eq("and a battery gone loses its variable", Variables["Battery"], nil)
T.eq("and its event", eventOf("battery:low"), nil)
T.truthy("the new sensor is there", measurement("temperature:0"))

T.section("connections are made in the sensors' order")
do
  local config, want = {}, {}
  for _, kind in ipairs({ "humidity", "temperature" }) do
    for id = 110, 114 do
      config[kind .. ":" .. id] = { id = id }
      want[#want + 1] = kind .. ":" .. id
    end
  end
  local ordered = Sensors:new()
  ordered:sync({}, {})
  S.backwards(function()
    ordered:sync(config, {})
  end)
  local made = TableKeys(bindings:getDynamicBindings(Sensors.MEASUREMENT_NAMESPACE))
  table.sort(made, function(a, b)
    return measurement(a).bindingId < measurement(b).bindingId
  end)
  T.eq("by kind, then by number", made, want)
end

T.finish()
