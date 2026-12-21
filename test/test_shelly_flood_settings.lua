-- Tests for src/shelly/flood_settings.lua: a flood sensor's alarm mode and hold time, shown from the device, sent
-- to it when it can be called, and kept for one that can't until it syncs again.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_flood_settings.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local F = require("c4_fixtures")
local deferred = require("deferred")

local hidden, lists = {}, {}
function C4:SetPropertyAttribs(name, attrib)
  hidden[name] = attrib
end
function C4:UpdateProperty(name, value)
  Properties[name] = value
end
function C4:UpdatePropertyList(name, list)
  lists[name] = list
end

local xml = assert(io.open(F.repoRoot() .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)

local persist = require("lib.persist")
local FloodSettings = require("shelly.flood_settings")

local MODE, HOLD = FloodSettings.MODE_PROPERTY, FloodSettings.HOLD_PROPERTY

--- A device that answers when the test says so, and sleeps between wakes if battery is set. Each call waits in `calls`
--- with its promise.
local calls, connected = {}, true
local function make(battery)
  calls, connected = {}, true
  return FloodSettings:new(function(method, params)
    local d = deferred.new()
    calls[#calls + 1] = { method = method, params = params, d = d }
    return d
  end, function()
    return connected
  end, function()
    return battery == true
  end)
end

--- The errors a Shelly gives a change it couldn't take just then. A refused login also ends the connection.
local PASSING = {
  { code = 401, message = "Unauthorized", drops = true },
  { code = 429, message = "Too many requests" },
  { code = -104, message = "Deadline exceeded" },
  { code = -114, message = "Unavailable" },
}

local function flood(mode, hold)
  return { id = 0, name = nil, alarm_mode = mode, report_holdoff = hold }
end
local function last()
  return calls[#calls]
end

T.section("what the device takes")
do
  T.eq("Flood: Economic is the device's disabled", FloodSettings.modeOf("Flood: Economic"), "disabled")
  T.eq("Rain is rain", FloodSettings.modeOf("Rain"), "rain")
  T.eq("the device's own name is no item", FloodSettings.modeOf("disabled"), nil)
  T.eq("a mode the driver doesn't know shows as the device names it", FloodSettings.labelOf("quiet"), "quiet")
  T.eq("7 s goes to the nearest step", FloodSettings.holdOf("7"), 5)
  T.eq("8 s too", FloodSettings.holdOf(8), 10)
  T.eq("more than the device takes is its most", FloodSettings.holdOf(90), 60)
  T.eq("less than none is none", FloodSettings.holdOf(-3), 0)
  T.eq("text is no time", FloodSettings.holdOf("soon"), nil)
end

T.section("a Shelly with no flood sensor")
do
  persist:delete("ShellyFloodSettings")
  local settings = make()
  settings:sync({ ["switch:0"] = { id = 0 }, sys = {} })
  T.eq("hides the mode", hidden[MODE], 1)
  T.eq("and the hold time", hidden[HOLD], 1)
  T.falsy("takes no mode", settings:setMode("Rain"))
  T.falsy("and no hold time", settings:setHold(10))
  T.eq("and calls nothing", #calls, 0)
end

T.section("a flood sensor whose config has a null alarm mode")
do
  local settings = make()
  settings:sync({ ["flood:0"] = { id = 0, alarm_mode = nil, report_holdoff = 0 } })
  T.eq("hides the mode", hidden[MODE], 1)
  T.eq("and the hold time", hidden[HOLD], 1)
end

T.section("a flood sensor shows its settings")
do
  local settings = make()
  settings:sync({ ["flood:0"] = flood("rain", 15) })
  T.eq("shows the mode", hidden[MODE], 0)
  T.eq("as the Shelly app names it", Properties[MODE], "Rain")
  T.eq("with the four modes", lists[MODE], "Flood: Intense,Flood: Normal,Flood: Economic,Rain")
  T.eq("shows the hold time", hidden[HOLD], 0)
  T.eq("in seconds", Properties[HOLD], "15")
  T.eq("calls nothing", #calls, 0)

  settings:sync({ ["flood:0"] = flood("disabled", 0) })
  T.eq("a change made in the Shelly app shows at the next sync", Properties[MODE], "Flood: Economic")

  settings:sync({ ["flood:0"] = flood("quiet", 0) })
  T.eq("a mode the driver doesn't know shows too", Properties[MODE], "quiet")
  T.eq("as an item of its own", lists[MODE], "Flood: Intense,Flood: Normal,Flood: Economic,Rain,quiet")

  settings:sync({ ["flood:0"] = { id = 0, alarm_mode = "normal" } })
  T.eq("firmware with no hold time hides it", hidden[HOLD], 1)
  T.eq("and keeps the mode", hidden[MODE], 0)
end

T.section("a connected device takes a mode at once")
do
  local settings = make()
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  T.truthy("takes the pick", settings:setMode("Flood: Intense"))
  T.eq("calls the device", last().method, "Flood.SetConfig")
  T.eq("for the sensor, with the mode alone", last().params, { id = 0, config = { alarm_mode = "intense" } })
  T.eq("shows the pick meanwhile", Properties[MODE], "Flood: Intense")
  last().d:resolve({ restart_required = false })
  T.eq("keeps showing it", Properties[MODE], "Flood: Intense")
  T.eq("and keeps nothing to send", Select(persist:get("ShellyFloodSettings"), "wanted", "alarm_mode"), nil)
  settings:sync({ ["flood:0"] = flood("intense", 0) })
  T.eq("sends nothing more", #calls, 1)

  settings:setMode("Flood: Intense")
  T.eq("the mode it is in already sends nothing", #calls, 1)
end

T.section("a refusal shows the device's mode again")
do
  local settings = make()
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  settings:setMode("Flood: Normal")
  last().d:reject({ code = -103, message = "Invalid argument 'alarm_mode': not supported mode!" })
  T.eq("back to the device's mode", Properties[MODE], "Rain")
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  T.eq("and doesn't try again", #calls, 1)
end

T.section("a sleeping device takes a mode when it wakes")
do
  persist:delete("ShellyFloodSettings")
  local settings = make(true)
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  connected = false
  T.truthy("takes the pick", settings:setMode("Flood: Normal"))
  T.eq("calls nothing while it sleeps", #calls, 0)
  T.eq("shows the pick", Properties[MODE], "Flood: Normal")

  S.freshPersist()
  local restarted = make(true)
  connected = false
  restarted:restore()
  T.eq("a driver restart keeps the property shown", hidden[MODE], 0)
  T.eq("with the pick", Properties[MODE], "Flood: Normal")
  T.eq("and still calls nothing", #calls, 0)

  connected = true
  restarted:sync({ ["flood:0"] = flood("rain", 0) })
  T.eq("the wake sends it", last() and last().params, { id = 0, config = { alarm_mode = "normal" } })
  last().d:reject({ code = -1, message = "disconnected" })
  T.eq("a Shelly that slept before it answered keeps the pick", Properties[MODE], "Flood: Normal")
  restarted:sync({ ["flood:0"] = flood("rain", 0) })
  T.eq("and the next wake sends it again", #calls, 2)
  last().d:resolve({ restart_required = false })
  restarted:sync({ ["flood:0"] = flood("normal", 0) })
  T.eq("once", #calls, 2)

  connected = false
  restarted:setMode("Rain")
  restarted:setMode("Flood: Normal")
  connected = true
  restarted:sync({ ["flood:0"] = flood("normal", 0) })
  T.eq("a pick changed back before the wake sends nothing", #calls, 2)

  connected = false
  restarted:setMode("Rain")
  connected = true
  restarted:sync({ ["flood:0"] = flood("rain", 0) })
  T.eq("nor does a pick the Shelly app made first", #calls, 2)
  T.eq("which leaves nothing waiting", Select(persist:get("ShellyFloodSettings"), "wanted", "alarm_mode"), nil)
end

T.section("a sleeping device that can't take a mode just then")
do
  for _, failure in ipairs(PASSING) do
    local why = " (" .. failure.message .. ")"
    local settings = make(true)
    settings:sync({ ["flood:0"] = flood("rain", 0) })
    connected = false
    settings:setMode("Flood: Normal")
    connected = true
    settings:sync({ ["flood:0"] = flood("rain", 0) })
    connected = not failure.drops
    last().d:reject({ code = failure.code, message = failure.message })
    T.eq("keeps the pick" .. why, Properties[MODE], "Flood: Normal")
    T.truthy("which still waits" .. why, settings:waiting())
    T.eq(
      "through a driver restart" .. why,
      Select(persist:get("ShellyFloodSettings"), "wanted", "alarm_mode"),
      "normal"
    )
    T.eq("and isn't sent again until then" .. why, #calls, 1)
    connected = true
    settings:sync({ ["flood:0"] = flood("rain", 0) })
    T.eq(
      "the next wake sends it again" .. why,
      calls[2] and calls[2].params,
      { id = 0, config = { alarm_mode = "normal" } }
    )
    last().d:resolve({ restart_required = false })
    T.falsy("and once it is taken nothing waits" .. why, settings:waiting())
  end
end

T.section("a powered device that can't take a mode just then")
do
  for _, failure in ipairs(PASSING) do
    local why = " (" .. failure.message .. ")"
    local settings = make(false)
    settings:sync({ ["flood:0"] = flood("rain", 0) })
    settings:setMode("Flood: Normal")
    connected = not failure.drops
    last().d:reject({ code = failure.code, message = failure.message })
    T.eq("shows the device's mode again" .. why, Properties[MODE], "Rain")
    T.falsy("with nothing waiting" .. why, settings:waiting())
    connected = true
    settings:sync({ ["flood:0"] = flood("rain", 0) })
    T.eq("and doesn't try again" .. why, #calls, 1)
  end

  local settings = make(false)
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  settings:setMode("Flood: Normal")
  -- A dropped connection fails its calls before it counts as closed.
  last().d:reject({ code = -1, message = "disconnected" })
  T.eq("one that drops before it answers keeps the pick", Properties[MODE], "Flood: Normal")
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  T.eq(
    "and sends it once it connects again",
    calls[2] and calls[2].params,
    { id = 0, config = { alarm_mode = "normal" } }
  )
end

T.section("the hold time")
do
  local settings = make()
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  T.truthy("takes a typed time", settings:setHold("12"))
  T.eq("and sends the nearest step", last().params, { id = 0, config = { report_holdoff = 10 } })
  T.eq("which it shows", Properties[HOLD], "10")
  last().d:resolve({ restart_required = false })
  settings:sync({ ["flood:0"] = flood("rain", 10) })

  Properties[HOLD] = "11"
  settings:setHold("11")
  T.eq("a time that rounds to the device's sends nothing", #calls, 1)
  T.eq("and shows the device's", Properties[HOLD], "10")

  connected = false
  settings:setHold(30)
  settings:setMode("Flood: Economic")
  T.eq("a sleeping device is sent nothing", #calls, 1)
  connected = true
  settings:sync({ ["flood:0"] = flood("rain", 10) })
  T.eq("the wake sends the mode first, in a call of its own", #calls, 2)
  T.eq("with the mode alone", last().params, { id = 0, config = { alarm_mode = "disabled" } })
  last().d:resolve({ restart_required = false })
  T.eq("then the time, in another", #calls, 3)
  T.eq("with the time alone", last().params, { id = 0, config = { report_holdoff = 30 } })
  last().d:resolve({ restart_required = false })
  T.eq("the mode shows", Properties[MODE], "Flood: Economic")
  T.eq("and the time", Properties[HOLD], "30")
  T.eq("and nothing more is sent", #calls, 3)

  settings:sync({ ["flood:0"] = flood("disabled", 25) })
  T.eq("what the device stored shows once it is read again", Properties[HOLD], "25")
  T.eq("with nothing sent for it", #calls, 3)
end

T.section("the mode refused while the hold time is taken")
do
  local settings = make(true)
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  connected = false
  settings:setMode("Flood: Normal")
  settings:setHold(30)
  connected = true
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  T.eq("the mode goes first", last().params, { id = 0, config = { alarm_mode = "normal" } })
  last().d:reject({ code = -103, message = "Invalid argument 'alarm_mode': not supported mode!" })
  T.eq("its refusal still sends the time", calls[2] and calls[2].params, { id = 0, config = { report_holdoff = 30 } })
  calls[2].d:resolve({ restart_required = false })
  T.eq("the mode shows the device's again", Properties[MODE], "Rain")
  T.eq("and the time is the one typed", Properties[HOLD], "30")
  T.eq("which no longer waits", Select(persist:get("ShellyFloodSettings"), "wanted", "report_holdoff"), nil)
end

T.section("a sync while a change is on its way")
do
  local settings = make()
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  settings:setMode("Flood: Normal")
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  T.eq("carrying the settings from before it sends nothing more", #calls, 1)
  calls[1].d:resolve({ restart_required = false })
  T.eq("and once the device takes the change, it isn't sent again", #calls, 1)
  T.eq("the mode shows", Properties[MODE], "Flood: Normal")
  T.eq("and no longer waits", Select(persist:get("ShellyFloodSettings"), "wanted", "alarm_mode"), nil)
end

T.section("a device that no longer has a setting")
do
  local settings = make()
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  connected = false
  settings:setMode("Flood: Normal")
  settings:setHold(20)
  connected = true
  settings:sync({ ["flood:0"] = { id = 0, alarm_mode = "rain" } })
  T.eq("is sent the one it has", last().params, { id = 0, config = { alarm_mode = "normal" } })
  last().d:resolve({ restart_required = false })
  T.eq("and not the one it lost", #calls, 1)
  T.eq("whose property hides", hidden[HOLD], 1)
  T.eq("and whose pick is dropped", Select(persist:get("ShellyFloodSettings"), "wanted", "report_holdoff"), nil)

  connected = false
  settings:setMode("Flood: Intense")
  connected = true
  settings:sync({ ["switch:0"] = { id = 0 } })
  T.eq("a device with no flood sensor now is sent nothing", #calls, 1)
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  T.eq("and the pick doesn't come back with the sensor", #calls, 1)
  T.eq("which shows its own mode", Properties[MODE], "Rain")
end

T.section("a pick made while another is on its way")
do
  local settings = make()
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  settings:setMode("Flood: Normal")
  settings:setMode("Rain")
  T.eq("waits for the first to settle", #calls, 1)
  calls[1].d:resolve({ restart_required = false })
  T.eq("then goes too", last().params, { id = 0, config = { alarm_mode = "rain" } })
  last().d:resolve({ restart_required = false })
  T.eq("and shows", Properties[MODE], "Rain")
end

T.section("a pick made while one the device then refuses is on its way")
do
  local settings = make()
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  settings:setMode("Flood: Normal")
  settings:setMode("Flood: Intense")
  calls[1].d:reject({ code = -103, message = "Invalid argument 'alarm_mode': not supported mode!" })
  T.eq("goes out after the refusal", calls[2] and calls[2].params, { id = 0, config = { alarm_mode = "intense" } })
  calls[2].d:resolve({ restart_required = false })
  T.eq("and shows", Properties[MODE], "Flood: Intense")
end

T.section("a Shelly with two flood sensors")
do
  local function second(mode)
    return { id = 1, alarm_mode = mode, report_holdoff = 0 }
  end
  local settings = make()
  settings:sync({ ["flood:0"] = flood("rain", 0), ["flood:1"] = second("normal") })
  T.eq("shows the first one's mode", Properties[MODE], "Rain")
  settings:setMode("Flood: Normal")
  T.eq("sends the mode to the one not in it", last().params, { id = 0, config = { alarm_mode = "normal" } })
  last().d:resolve({ restart_required = false })
  T.eq("and not to the other", #calls, 1)

  settings = make()
  settings:sync({ ["flood:0"] = flood("rain", 0), ["flood:1"] = second("rain") })
  settings:setMode("Flood: Normal")
  T.eq("with both in another mode, the first is sent it", last().params.id, 0)
  last().d:resolve({ restart_required = false })
  T.eq("then the second", calls[2] and calls[2].params, { id = 1, config = { alarm_mode = "normal" } })
  calls[2].d:resolve({ restart_required = false })
  T.eq("and that is all", #calls, 2)
end

T.section("another Shelly")
do
  local settings = make()
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  connected = false
  settings:setMode("Flood: Normal")
  settings:setHold(20)
  settings:forget()
  T.eq("forgetting hides the mode", hidden[MODE], 1)
  T.eq("and the hold time", hidden[HOLD], 1)
  T.eq("and keeps nothing", persist:get("ShellyFloodSettings"), nil)
  connected = true
  settings:sync({ ["flood:0"] = flood("rain", 0) })
  T.eq("so the next Shelly is sent nothing", #calls, 0)
  T.eq("and shows its own mode", Properties[MODE], "Rain")
end

T.finish()
