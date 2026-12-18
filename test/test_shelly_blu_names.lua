-- Tests for drivers/shelly_blu/driver.lua's contact sensor names, which follow the Shelly's: a door/window sensor's
-- connection is Door/Window, its variable Door/Window Open and its events Door/Window Opened and Closed, and a second
-- one's Door/Window 2, Door/Window 2 Open and Door/Window 2 Opened and Closed. A motion sensor's events are Motion
-- Detected and Cleared, and a second one's Motion 2 Detected and Cleared. Each reading fires its own events, and an
-- event whose name changes is renamed in OnDriverLateInit, never before.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_blu_names.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local ADDR, HOST = "7c:c6:b6:00:00:01", 501
local T0 = 1797000000
-- The controller's clock in milliseconds, and the time in seconds.
local now, wall, realTime = 1000000, T0, os.time
os.time = function(t)
  return t and realTime(t) or wall
end

local fired = {}

--- A new controller with a Shelly BLU on it, its driver not loaded yet.
--- @return DriverRun
local function controller()
  require("fresh_controller")()
  local F = require("c4_fixtures")
  local xml = assert(io.open(F.repoRoot() .. "/drivers/shelly_blu/driver.xml")):read("*a")
  F.seedProperties(xml)
  F.answerConfig(xml)
  ShimSetClock(function()
    return now
  end)
  return S.driver("shelly_blu", function()
    ShimSetDevices({ [HOST] = { deviceName = "Hall Shelly", driverFileName = "shelly.c4z" } })
    function C4:SendToProxy() end
    function C4:SendToDevice() end
    function C4:FireEventByID(id)
      fired[#fired + 1] = id
    end
  end)
end

--- A Shelly reports the device's two door/window readings, open and closed, or as given, and two motion readings, the
--- second one detecting when asked.
--- @param first boolean|nil
--- @param second boolean|nil
--- @param motion2 boolean|nil
local function report(first, second, motion2)
  now, wall = now + 60000, wall + 60
  ExecuteCommand(require("shelly.blu_protocol").STATE, {
    body = SerializeSafe({
      addr = ADDR,
      host = HOST,
      hostName = "Hall Shelly",
      rssi = -60,
      battery = 90,
      heard = wall,
      readings = {
        { obj = 33, idx = 0, value = false, at = wall },
        { obj = 33, idx = 1, value = motion2 == true, at = wall },
        { obj = 45, idx = 0, value = first ~= false, at = wall },
        { obj = 45, idx = 1, value = second == true, at = wall },
      },
    }),
  })
end

--- @param key string
--- @return table|nil event
local function event(key)
  return Select(require("lib.events"):getEvents(), "blu", key)
end

--- @param key string
--- @return Binding|nil
local function contact(key)
  return require("lib.bindings"):getDynamicBinding("contact", key)
end

T.section("a Shelly BLU with two door/window and two motion readings")
local driver = controller()
T.truthy("loads and starts", T.capture(driver.start))
ReceivedFromProxy(require("shelly.blu_protocol").CONSUMER_BINDING, require("shelly.blu_protocol").ASSIGN, {
  body = SerializeSafe({ addr = ADDR, host = HOST, name = "Hall" }),
})
report(true, false)
T.eq("names the first's connection Door/Window", Select(contact("45:0"), "displayName"), "Door/Window")
T.eq("and the second's Door/Window 2", Select(contact("45:1"), "displayName"), "Door/Window 2")
T.eq("Director has those names", ShimDynamicBindings()[contact("45:1").bindingId].name, "Door/Window 2")
T.eq("Door/Window Open holds the first's state", Variables["Door/Window Open"], "1")
T.eq("Door/Window 2 Open the second's", Variables["Door/Window 2 Open"], "0")
T.eq("the first's events are Door/Window Opened", Select(event("sensor:45:0:opened"), "name"), "Door/Window Opened")
T.eq("and Door/Window Closed", Select(event("sensor:45:0:closed"), "name"), "Door/Window Closed")
T.eq("the second's are Door/Window 2 Opened", Select(event("sensor:45:1:opened"), "name"), "Door/Window 2 Opened")
T.eq("and Door/Window 2 Closed", Select(event("sensor:45:1:closed"), "name"), "Door/Window 2 Closed")
T.eq("a motion sensor's are Motion Detected", Select(event("sensor:33:0:detected"), "name"), "Motion Detected")
T.eq("and Motion Cleared", Select(event("sensor:33:0:cleared"), "name"), "Motion Cleared")
T.eq("a second one's Motion 2 Detected", Select(event("sensor:33:1:detected"), "name"), "Motion 2 Detected")
T.eq("and Motion 2 Cleared", Select(event("sensor:33:1:cleared"), "name"), "Motion 2 Cleared")

T.section("each reading firing its own events")
fired = {}
report(false, true)
T.eq(
  "the first door closing and the second opening",
  table.concat(fired, ","),
  event("sensor:45:0:closed").eventId .. "," .. event("sensor:45:1:opened").eventId
)
report(false, true, true)
T.eq("and the second motion sensor seeing motion", fired[3], event("sensor:33:1:detected").eventId)

for _, how in ipairs(S.STOPS) do
  T.section("a driver " .. how .. " where an event's saved name differs from this version's")
  local saved = require("lib.events"):getEvents()
  local openedId = saved.blu["sensor:45:0:opened"].eventId
  saved.blu["sensor:45:0:opened"].name = "Opened"
  require("lib.persist"):set("Events", saved)
  driver.stop(how)
  local early, add = 0, C4.AddEvent
  C4.AddEvent = function(...)
    early = early + 1
    return add(...)
  end
  T.truthy("loads", T.capture(driver.init))
  C4.AddEvent = add
  T.eq("declaring no event before OnDriverLateInit, when a controller has no C4:AddEvent yet", early, 0)
  T.truthy("and starts", T.capture(ShimLateInit))
  T.eq("renames it there, under the same id", S.declared().events[openedId], "Door/Window Opened")
end

T.finish()
