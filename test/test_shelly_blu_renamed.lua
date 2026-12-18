-- Tests for drivers/shelly_blu/driver.lua's door/window sensor names, which the builds before the first release gave as
-- Window: a new Shelly BLU names a door/window sensor's connection Door/Window and its variable Door/Window Open, and a
-- second one's Door/Window 2 and Door/Window 2 Open, with Door/Window 2 Opened and Closed events. One those builds made
-- comes up from a driver update or a Director restart with only the new names: each connection keeps its id and the
-- device bound to it, each event its id, and each variable under its new name holds the state the old one had.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_blu_renamed.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local ADDR, HOST = "7c:c6:b6:00:00:01", 501
-- The devices bound to the two contacts.
local DOOR_PEER, PATIO_PEER = 700, 701
local T0 = 1797000000
-- The controller's clock in milliseconds, and the time in seconds.
local now, wall, realTime = 1000000, T0, os.time
os.time = function(t)
  return t and realTime(t) or wall
end

local sent = {}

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
    function C4:SendToProxy(id, command)
      sent[#sent + 1] = id .. ":" .. command
    end
    function C4:SendToDevice() end
  end)
end

--- A Shelly reports the device's two door/window readings, open and closed, or as given.
--- @param first boolean|nil
--- @param second boolean|nil
local function report(first, second)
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
        { obj = 45, idx = 0, value = first ~= false, at = wall },
        { obj = 45, idx = 1, value = second == true, at = wall },
      },
    }),
  })
end

--- Every name Director has for the driver's variables, events and connections.
--- @return string names
local function declaredNames()
  local out = {}
  for _, kind in pairs(S.declared()) do
    for _, name in pairs(kind) do
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return table.concat(out, ",")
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

--- Whether a device is bound to one of the driver's connections, as Director has it.
--- @param bindingId integer
--- @param peer integer
--- @return boolean
local function boundTo(bindingId, peer)
  return Select(C4:GetBoundConsumerDevices(C4:GetDeviceID(), bindingId), peer) ~= nil
end

T.section("a new Shelly BLU with two door/window readings")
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
T.eq("the first's events are Opened and Closed", Select(event("sensor:45:0:opened"), "name"), "Opened")
T.eq("the second's are Door/Window 2 Opened", Select(event("sensor:45:1:opened"), "name"), "Door/Window 2 Opened")
T.eq("and Door/Window 2 Closed", Select(event("sensor:45:1:closed"), "name"), "Door/Window 2 Closed")
local fresh = declaredNames()
T.falsy("no name is the old one", ("," .. fresh):find(",Window", 1, true))

for _, how in ipairs(S.STOPS) do
  T.section("a Shelly BLU from a build before the first release, through a driver " .. how)
  driver = controller()
  -- What such a build left, through the same libraries: a Window and a Window 2 contact, each bound to a device, their
  -- events, and Window Open and Window 2 Open variables.
  local bindings, events, values = require("lib.bindings"), require("lib.events"), require("lib.values")
  local me = C4:GetDeviceID()
  values:restoreValues()
  require("lib.persist"):set("ShellyBluDevice", {
    addr = ADDR,
    buttons = {},
    sensors = {
      ["45:0"] = { kind = "window", suffix = "", detected = true },
      ["45:1"] = { kind = "window", suffix = "2", detected = false },
    },
  })
  local old = {}
  for key, name in pairs({ ["45:0"] = "Window", ["45:1"] = "Window 2" }) do
    old[key] = bindings:getOrAddDynamicBinding("contact", key, "PROXY", true, name, "CONTACT_SENSOR").bindingId
  end
  local label = { ["45:0"] = "", ["45:1"] = "Window 2 " }
  local said = { ["45:0"] = "", ["45:1"] = "(Window 2) " }
  for _, key in ipairs({ "45:0", "45:1" }) do
    events:getOrAddEvent(
      "blu",
      "sensor:" .. key .. ":opened",
      label[key] .. "Opened",
      "When the device " .. said[key] .. "is opened"
    )
    events:getOrAddEvent(
      "blu",
      "sensor:" .. key .. ":closed",
      label[key] .. "Closed",
      "When the device " .. said[key] .. "is closed"
    )
  end
  local opened = event("sensor:45:1:opened").eventId
  values:update("Window Open", true, "BOOL")
  values:update("Window 2 Open", false, "BOOL")
  C4:Bind(me, old["45:0"], DOOR_PEER, 1, "CONTACT_SENSOR")
  C4:Bind(me, old["45:1"], PATIO_PEER, 1, "CONTACT_SENSOR")
  T.truthy("which has the old names", Variables["Window Open"] and Variables["Window 2 Open"])

  driver.stop(how)
  sent = {}
  T.truthy("loads and starts", T.capture(driver.start))
  T.eq("the Window contact is Door/Window", Select(contact("45:0"), "displayName"), "Door/Window")
  T.eq("at the id it had", Select(contact("45:0"), "bindingId"), old["45:0"])
  T.eq("as Director has it", Select(ShimDynamicBindings()[old["45:0"]], "name"), "Door/Window")
  T.truthy("still bound to its device", boundTo(old["45:0"], DOOR_PEER))
  T.eq("the Window 2 contact is Door/Window 2", Select(contact("45:1"), "displayName"), "Door/Window 2")
  T.eq("at the id it had", Select(contact("45:1"), "bindingId"), old["45:1"])
  T.truthy("still bound to its device", boundTo(old["45:1"], PATIO_PEER))
  T.eq("Door/Window Open holds what Window Open did", Variables["Door/Window Open"], "1")
  T.eq("Door/Window 2 Open what Window 2 Open did", Variables["Door/Window 2 Open"], "0")
  T.eq("Window Open is gone", Variables["Window Open"], nil)
  T.eq("and Window 2 Open", Variables["Window 2 Open"], nil)
  T.eq("Window 2 Opened is Door/Window 2 Opened", S.declared().events[opened], "Door/Window 2 Opened")
  T.falsy("no name is the old one", ("," .. declaredNames()):find(",Window", 1, true))

  report(false, true)
  T.eq("a report shows in the new variables", Variables["Door/Window Open"] .. Variables["Door/Window 2 Open"], "01")
  T.contains("and on the contacts", table.concat(sent, ","), old["45:0"] .. ":CLOSED")
  T.eq("Director has the names a new Shelly BLU has", declaredNames(), fresh)
  driver.stop(how)
  T.truthy("loads again", T.capture(driver.start))
  T.eq(
    "the old variables stay gone",
    tostring(Variables["Window Open"]) .. tostring(Variables["Window 2 Open"]),
    "nilnil"
  )
  T.eq("the new ones keep their states", Variables["Door/Window Open"] .. Variables["Door/Window 2 Open"], "01")
  T.truthy("and the contacts their devices", boundTo(old["45:0"], DOOR_PEER) and boundTo(old["45:1"], PATIO_PEER))
end

T.finish()
