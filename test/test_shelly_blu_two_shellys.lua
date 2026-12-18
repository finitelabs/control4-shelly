-- Tests for one BLU device on two Shellys, from what each Shelly says to what its Shelly BLU does: src/shelly/blu.lua
-- once for each Shelly, telling one src/shelly/blu_device.lua.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_blu_two_shellys.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")
local F = require("c4_fixtures")
local deferred = require("deferred")

local clock = F.virtualClock()

local T0 = 1797000000
-- The time, and how far the controller's clock is behind it, in seconds.
local now, behind, realTime = T0, 0, os.time
os.time = function(t)
  return t and realTime(t) or now - behind
end

local Blu = require("shelly.blu")
local BluDevice = require("shelly.blu_device")
local Protocol = require("shelly.blu_protocol")
local events = require("lib.events")
local bindings = require("lib.bindings")

local ADDR, COMPANION, A, B = "7c:c6:b6:00:00:01", 9000, 501, 502
ShimSetDevices({
  [A] = { deviceName = "Hall Shelly", driverFileName = Protocol.HOST_FILE },
  [B] = { deviceName = "Garage Shelly", driverFileName = Protocol.HOST_FILE },
  [COMPANION] = {
    deviceName = "Back Door",
    driverFileName = Protocol.FILE,
    variables = { ["1001"] = { name = Protocol.ADDRESS_VARIABLE, value = ADDR } },
  },
})

local fired = {}
function C4:FireEventByID(id)
  for key, event in pairs(Select(events:getEvents(), "blu") or {}) do
    if event.eventId == id then
      fired[#fired + 1] = key
    end
  end
end
--- What fired since the last call.
local function firedSince()
  local out = table.concat(fired, ",")
  fired = {}
  return out
end

local contact = {}
function C4:SendToProxy(id, command)
  contact[#contact + 1] = { id = id, command = command }
end
--- What the door's contact was told since the last call.
local function contactSince()
  local window = bindings:getDynamicBinding(BluDevice.CONTACT_NAMESPACE, "45:0")
  local out = {}
  for _, sent in ipairs(contact) do
    if sent.id == Select(window, "bindingId") then
      out[#out + 1] = sent.command
    end
  end
  contact = {}
  return table.concat(out, ",")
end

--- The Shellys, by their drivers' device ids, and the Shelly BLU, which the messages to it go to.
local shellys = {}
local companion
function C4:SendToDevice(id, command, params)
  if id ~= COMPANION then
    return
  end
  local body = DeserializeSafe(params.body)
  if command == Protocol.STATE then
    companion:state(body)
  elseif command == Protocol.EVENT then
    companion:event(body)
  elseif command == Protocol.GONE then
    companion:gone(body)
  end
end
local function start()
  companion = BluDevice:new(function() end, function() end)
  companion.onStale = function(host)
    shellys[host]:read()
  end
  S.freshPersist()
  companion:restore()
  companion:assign(ADDR)
end
start()

local function copy(value)
  if type(value) ~= "table" then
    return value
  end
  local out = {}
  for k, v in pairs(value) do
    out[k] = copy(v)
  end
  return out
end

--- A Shelly with a door sensor: what it has of the device, and what its driver holds of that.
local Shelly = {}
Shelly.__index = Shelly
local DEVICE, WINDOW, LIGHT = "bthomedevice:200", "bthomesensor:201", "bthomesensor:202"

--- @param id integer Its driver's device id.
function Shelly:new(id)
  local shelly = setmetatable({ held = {}, calls = 0, up = true, ahead = 0 }, Shelly)
  shelly.has = { [DEVICE] = { id = 200 }, [WINDOW] = {}, [LIGHT] = {} }
  shelly.config = {
    [DEVICE] = { id = 200, addr = ADDR, name = "Back Door" },
    [WINDOW] = { addr = ADDR, obj_id = 45, idx = 0 },
    [LIGHT] = { addr = ADDR, obj_id = 5, idx = 0 },
  }
  shelly.blu = Blu:new(
    function(method)
      return deferred.new():resolve(method == "BTHomeDevice.GetKnownObjects" and { objects = {} } or {})
    end,
    id,
    nil,
    function()
      return shelly.up
    end
  )
  shelly.blu:sync(shelly.config, copy(shelly.has))
  shellys[id] = shelly
  return shelly
end
--- The Shelly tells its driver what it has of a component.
function Shelly:tells(key)
  if self.late then
    self.waits = self.waits or {}
    self.waits[#self.waits + 1] = { key = key, has = copy(self.has[key]) }
  elseif self.up then
    self.held[key] = copy(self.has[key])
    self.blu:changed(key, self.held[key])
  end
end
--- The Shelly hears a packet of the device. It tells at once only a reading that changed, and the device's own status
--- later.
--- @param at integer|nil When, which the time moves on to; less when the Shelly's clock is behind, 0 or nil when it
--- isn't set.
--- @param open boolean
--- @param over table|nil More that the packet says: battery, rssi, lux.
function Shelly:hears(at, open, over)
  over = over or {}
  now = math.max(now, at or 0)
  at = at and at + self.ahead
  local device, window, light = self.has[DEVICE], self.has[WINDOW], self.has[LIGHT]
  device.last_updated_ts, device.battery = at, over.battery or device.battery or 90
  device.rssi = over.rssi or device.rssi or -60
  local lit, moved = over.lux ~= nil and over.lux ~= light.value, open ~= window.value
  light.value, light.last_updated_ts = over.lux or light.value or 100, at
  window.value, window.last_updated_ts = open, at
  if lit then
    self:tells(LIGHT)
  end
  if moved then
    self:tells(WINDOW)
  end
end
--- What waited reaches its driver, in order.
function Shelly:catchesUp(at)
  now, self.late = at, nil
  for _, told in ipairs(self.waits) do
    self.held[told.key] = told.has
    self.blu:changed(told.key, told.has)
  end
  self.waits = nil
end
function Shelly:press()
  self.blu:event({ component = DEVICE, id = 200, event = "single_push", idx = 0 })
end
--- The driver takes the Shelly's settings again, with what it holds of the device.
function Shelly:sync()
  self.blu:sync(self.config, copy(self.held))
end
--- The driver reads what the Shelly has of each component.
function Shelly:read()
  self.calls = self.calls + 1
  for _, key in ipairs({ DEVICE, LIGHT, WINDOW }) do
    self:tells(key)
  end
end
function Shelly:drops()
  self.up = false
  self.blu:lost()
end
--- The Shelly restarts, and so has nothing of the device until it hears it again.
function Shelly:restarts()
  self:drops()
  self.has = { [DEVICE] = { id = 200 }, [WINDOW] = {}, [LIGHT] = {} }
end
--- The driver reaches the Shelly again: it takes what it held before the drop, then what the Shelly has now.
function Shelly:returns()
  self.up = true
  self:sync()
  self:read()
end

T.section("a press after another's packet is told late")
-- A Shelly sends a press at once, naming no packet, and the status that names its packet seconds later.
local hall, garage = Shelly:new(A), Shelly:new(B)
--- The Shelly tells the status that names the device's last packet.
local function tellsPacket(shelly, packet)
  shelly.has[DEVICE].packet_id = packet
  shelly:tells(DEVICE)
end
tellsPacket(hall, 10)
hall:press()
garage:press()
T.eq("a press both Shellys hear counts once", firedSince(), "button:0:pressed")
clock.run(3000)
tellsPacket(garage, 10)
clock.run(600)
garage:press()
T.eq("the next, heard by the one that told the first's packet late, counts too", firedSince(), "button:0:pressed")
clock.run(5000)
tellsPacket(garage, 11)
tellsPacket(hall, 12)
hall:press()
garage:press()
T.eq("and one both hear counts once, whatever packets they told last", firedSince(), "button:0:pressed")

-- A Shelly tells a reading at once and only when it changes; the device's status, with its signal, battery and when
-- it was last heard, follows up to a minute later. Each time its driver tells the Shelly BLU anything, it tells all it
-- holds.
--- Let time pass until what a Shelly's driver tells is what its Shelly hears then, not what it read on reaching it.
local function settle()
  clock.run(10000)
end
--- Both Shellys as new, having heard the door closed at T0, and settled; nothing fired yet.
--- @param over table|nil How far the Hall's clock is ahead (hall) and the controller's is behind (controller), in
--- seconds.
local function closedDoor(over)
  now, behind = T0, Select(over, "controller") or 0
  companion.hosts, companion.newest, companion.ahead = {}, {}, {}
  hall, garage = Shelly:new(A), Shelly:new(B)
  hall.ahead = Select(over, "hall") or 0
  for _, shelly in ipairs({ hall, garage }) do
    shelly:hears(T0, false)
    shelly:tells(DEVICE)
  end
  settle()
  firedSince()
  contactSince()
end
local OPENED, CLOSED = "sensor:45:0:opened", "sensor:45:0:closed"

T.section("a Shelly back after it couldn't be reached")
closedDoor()
garage:drops()
hall:hears(T0 + 100, true)
garage:hears(T0 + 100, true)
T.eq("the door opens meanwhile, which the other tells", firedSince(), OPENED)
garage:returns()
T.eq("what its driver held from before isn't news", firedSince(), "")
T.eq("nor for the contact", contactSince(), "OPENED")
T.eq("nor for the variable", Variables["Door/Window Open"], "1")

T.section("a Shelly that missed the door opening")
closedDoor()
hall:hears(T0 + 100, true)
firedSince()
garage:sync()
T.eq("its settings read again close nothing", firedSince(), "")
garage:hears(T0 + 200, false)
T.eq("it hears the door close, which is no change there, so it tells nothing", firedSince(), "")
garage:tells(DEVICE)
T.eq("until it tells it heard the device since: then the door is closed", firedSince(), CLOSED)
T.eq("having been read once for it", garage.calls, 1)
hall.has[DEVICE].rssi = -71
hall:tells(DEVICE)
T.eq("and the one that missed the closing doesn't open it again", firedSince(), "")
T.eq("nor is read, having heard nothing since", hall.calls, 0)

T.section("a Shelly that says again and again what it no longer hears of the door")
closedDoor()
hall:hears(T0 + 100, true)
firedSince()
-- A packet that says nothing of the door.
now = T0 + 150
garage.has[DEVICE].last_updated_ts, garage.has[DEVICE].rssi = T0 + 150, -70
garage:tells(DEVICE)
garage:sync()
T.eq("is read once for each time it heard the device", garage.calls, 1)
T.eq("and changes nothing", firedSince(), "")

T.section("one packet both Shellys hear, told in parts")
closedDoor()
hall:hears(T0 + 100, true, { lux = 200 })
garage.has[DEVICE].rssi, garage.has[DEVICE].last_updated_ts = -70, T0 + 100
garage:tells(DEVICE)
garage:hears(T0 + 100, true, { lux = 200 })
T.eq("opens the door once", firedSince(), OPENED)
T.eq("and its contact", contactSince(), "OPENED")

T.section("a reading told ahead of when the device was heard")
closedDoor()
hall:hears(T0 + 100, true)
garage:hears(T0 + 100, true)
garage:hears(T0 + 160, true, { rssi = -50 })
garage:tells(DEVICE)
firedSince()
hall:hears(T0 + 200, false)
T.eq("counts, though the other was heard from later than it says yet", firedSince(), CLOSED)

T.section("two Shellys whose clocks are a little apart")
closedDoor()
hall:hears(T0 + 100, true)
firedSince()
garage:hears(T0 + 50, true)
garage:hears(T0 + 98, false)
T.eq("the slower one's own change counts", firedSince(), CLOSED)
hall.has[DEVICE].rssi = -70
hall:tells(DEVICE)
hall:sync()
T.eq("and what the faster one said before it isn't news again", firedSince(), "")
hall:hears(T0 + 104, true)
hall:tells(DEVICE)
T.eq("until it hears the door open after", firedSince(), OPENED)

T.section("a Shelly back after the door closed and soon opened again")
closedDoor()
hall:hears(T0 + 10, true)
garage:hears(T0 + 10, true)
garage:drops()
hall:hears(T0 + 50, false)
garage:hears(T0 + 50, false)
hall:hears(T0 + 52, true)
firedSince()
now = T0 + 80
garage:returns()
T.eq("its closing is no clock behind the other's", firedSince(), "")
T.eq("so the door stays open", Variables["Door/Window Open"], "1")

T.section("a Shelly whose messages come late, though the connection holds")
closedDoor()
hall:hears(T0 + 60, true)
garage:hears(T0 + 60, true)
firedSince()
hall:hears(T0 + 100, false)
garage.late = true
garage:hears(T0 + 100, false)
hall:hears(T0 + 106, true)
T.eq("the door closes and opens, says the other", firedSince(), CLOSED .. "," .. OPENED)
garage:catchesUp(T0 + 120)
T.eq("the late closing is no slow clock's, and not news", firedSince(), "")
T.eq("so the door stays open", Variables["Door/Window Open"], "1")

closedDoor()
garage.late = true
for _, at in ipairs({ T0 + 60, T0 + 62 }) do
  hall:hears(at, at == T0 + 60)
  garage:hears(at, at == T0 + 60)
end
T.eq("opened and closed within 2 s, says the other", firedSince(), OPENED .. "," .. CLOSED)
garage:catchesUp(T0 + 74)
T.eq("neither counts again", firedSince(), "")

T.section("one Shelly whose clock is set back")
closedDoor()
garage:drops()
hall:hears(T0 + 100, true)
hall:hears(T0 + 40, false)
T.eq("what it says last counts", firedSince(), OPENED .. "," .. CLOSED)

T.section("a Shelly whose clock isn't set")
closedDoor()
hall:hears(T0 + 100, true)
garage:hears(0, true)
garage:hears(0, false)
T.eq("has its readings taken as they come", firedSince(), OPENED .. "," .. CLOSED)
hall.has[DEVICE].rssi = -70
hall:tells(DEVICE)
T.eq("and the other's from before aren't news after", firedSince(), "")
garage:hears(nil, true)
T.eq("nor does it need to say when", firedSince(), OPENED)
hall:hears(T0 + 200, false)
T.eq("the other hears the door close", firedSince(), CLOSED)
garage.has[DEVICE].rssi = -70
garage:tells(DEVICE)
T.eq("and the same reading told again with other news isn't taken again", firedSince(), "")

T.section("a Shelly that restarted and doesn't know the time yet")
closedDoor()
garage:restarts()
hall:hears(T0 + 100, true)
garage:returns()
garage:hears(nil, true)
T.eq("hears the door open too", firedSince(), OPENED)
garage:hears(nil, false)
T.eq("and has its next reading taken as it comes, not as one from before", firedSince(), CLOSED)
T.eq("for the variable too", Variables["Door/Window Open"], "0")

closedDoor()
hall:hears(T0 + 60, true)
garage:hears(T0 + 60, true)
garage:restarts()
garage:returns()
hall:hears(T0 + 100, false)
firedSince()
now = T0 + 130
garage:hears(nil, true)
T.eq("what it hears first counts, though it told the same before it restarted", firedSince(), OPENED)

closedDoor()
garage:restarts()
start()
hall, garage = Shelly:new(A), Shelly:new(B)
garage:returns()
hall:hears(T0 + 100, false)
firedSince()
now = T0 + 130
settle()
garage:hears(nil, true)
T.eq("and though its driver restarted too", firedSince(), OPENED)

T.section("a Shelly with no clock, and one that is told late what it heard")
closedDoor()
hall:hears(T0 + 60, false)
garage:hears(T0 + 60, false)
now = T0 + 70
hall:hears(nil, true)
T.eq("the one with no clock hears the door open", firedSince(), OPENED)
now = T0 + 90
garage:tells(DEVICE)
T.eq("what the other heard before isn't news", firedSince(), "")
garage:hears(T0 + 120, true)
T.eq("nor is it that the door is open", firedSince(), "")
garage:hears(T0 + 130, false)
T.eq("but its closing is", firedSince(), CLOSED)
now = T0 + 140
hall:hears(nil, false)
hall:hears(nil, true)
T.eq("the one with no clock hears it open again", firedSince(), OPENED)
now = T0 + 170
hall.has[DEVICE].rssi = -70
hall:tells(DEVICE)
garage:hears(T0 + 160, false)
garage:tells(DEVICE)
T.eq("and closed, says the other, which heard it since, though the first told of itself later", firedSince(), CLOSED)

T.section("a Shelly with no clock, back after it couldn't be reached")
closedDoor()
garage:hears(nil, false)
garage:tells(DEVICE)
garage:drops()
hall:hears(T0 + 100, true, { battery = 18 })
hall:tells(DEVICE)
garage:hears(nil, true, { battery = 18 })
T.eq("the door opens and the battery falls meanwhile", firedSince(), OPENED .. ",batterylow")
garage:returns()
T.eq("what its driver held from before isn't news", firedSince(), "")

T.section("one Shelly, with no clock, whose driver restarts")
closedDoor()
hall.blu:lost()
hall:hears(nil, true)
firedSince()
start()
hall = Shelly:new(A)
hall:hears(nil, false)
T.eq("what it says first counts, as there is none to say otherwise", firedSince(), CLOSED)

for _, ahead in ipairs({ 90, 24 * 60 * 60 }) do
  T.section("a Shelly whose clock is ahead by " .. ahead .. " s")
  closedDoor({ hall = ahead })
  hall:hears(T0 + 60, false)
  garage:hears(T0 + 60, false)
  hall:hears(T0 + 70, true, { battery = 60 })
  T.eq("hears the door open", firedSince(), OPENED)
  now = T0 + 90
  garage:tells(DEVICE)
  T.eq("what the other heard before isn't news", firedSince(), "")
  garage:hears(T0 + 100, true)
  garage:hears(T0 + 110, false, { battery = 18 })
  garage:tells(DEVICE)
  T.eq("but its closing is, and the battery's fall", firedSince(), CLOSED .. ",batterylow")
  now = T0 + 140
  hall:tells(DEVICE)
  hall:sync()
  T.eq("nothing the first heard before is news again", firedSince(), "")
  T.eq("nor for the battery", Variables["Battery"], "18")
  hall:drops()
  start()
  now = T0 + 200
  hall:returns()
  T.eq("nor once the Shelly BLU restarted and the Shelly was reached again", firedSince(), "")
  T.eq("so the door stays closed", Variables["Door/Window Open"], "0")
end

T.section("a controller whose clock is behind by 90 s")
closedDoor({ controller = 90 })
hall:hears(T0 + 100, true)
garage:hears(T0 + 100, true)
garage:hears(T0 + 110, false)
T.eq("the door opens and closes", firedSince(), OPENED .. "," .. CLOSED)
now = T0 + 135
hall:tells(DEVICE)
now = T0 + 150
garage:tells(DEVICE)
T.eq("which neither tells again", firedSince(), "")

for _, seconds in ipairs({ 60 * 60, -60 * 60 }) do
  T.section("a controller whose clock is an hour " .. (seconds > 0 and "behind" or "ahead"))
  closedDoor({ controller = seconds })
  garage:drops()
  hall:hears(T0 + 100, true, { battery = 18 })
  garage:hears(T0 + 100, true, { battery = 18 })
  hall:tells(DEVICE)
  T.eq("the door opens and the battery falls", firedSince(), OPENED .. ",batterylow")
  now = T0 + 200
  garage:returns()
  T.eq("which a Shelly back after it couldn't be reached doesn't tell again", firedSince(), "")
  settle()
  now = T0 + 210
  garage:hears(nil, false)
  T.eq("one with no clock hears the door close", firedSince(), CLOSED)
  hall:hears(T0 + 220, false)
  hall:hears(T0 + 230, true)
  T.eq("and the other hears it open", firedSince(), OPENED)
end

T.section("every clock ahead, then set right")
closedDoor()
now = T0 + 24 * 60 * 60
hall:hears(now, true)
firedSince()
hall:drops()
start()
now = T0 + 100
garage:sync()
settle()
garage:hears(T0 + 110, true)
garage:hears(T0 + 120, false)
T.eq("a change heard by the right time counts", firedSince(), CLOSED)

T.section("battery")
closedDoor()
garage:drops()
hall:hears(T0 + 100, false, { battery = 18 })
hall:tells(DEVICE)
T.eq("Battery Low fires as it falls", firedSince(), "batterylow")
garage:returns()
garage:sync()
T.eq("a level from before isn't shown", Variables["Battery"], "18")
hall:sync()
T.eq("and Battery Low doesn't fire again", firedSince(), "")
garage:hears(T0 + 200, false, { battery = 17 })
garage:tells(DEVICE)
T.eq("a later one from that Shelly is", Variables["Battery"], "17")

T.section("battery, from a Shelly that restarted and doesn't hear the device")
closedDoor()
hall:hears(T0 + 100, false, { battery = 18 })
hall:tells(DEVICE)
firedSince()
garage:restarts()
garage:returns()
T.eq("the level from before its restart isn't shown", Variables["Battery"], "18")
hall:hears(T0 + 160, false)
hall:tells(DEVICE)
T.eq("and Battery Low doesn't fire again", firedSince(), "")

T.section("battery, from a Shelly that restarted and doesn't know the time yet")
closedDoor()
hall:hears(T0 + 100, false, { battery = 60 })
hall:tells(DEVICE)
garage:drops()
garage:hears(0, false, { battery = 18 })
firedSince()
garage:returns()
T.eq("what it heard since is shown", Variables["Battery"], "18")
T.eq("and Battery Low fires", firedSince(), "batterylow")
garage:hears(0, false, { battery = 17 })
garage:tells(DEVICE)
T.eq("so is the next level", Variables["Battery"], "17")

T.section("the Shelly BLU restarted")
for _, first in ipairs({ "the one that missed it", "the one that heard it" }) do
  closedDoor()
  hall:hears(T0 + 100, true)
  hall:hears(T0 + 100, true, { battery = 18 })
  hall:tells(DEVICE)
  firedSince()
  start()
  local order = first == "the one that missed it" and { garage, hall } or { hall, garage }
  for _, shelly in ipairs(order) do
    shelly.blu:ask({ addr = ADDR, device = COMPANION })
  end
  T.eq("with the door open, " .. first .. " answering first fires nothing", firedSince(), "")
  T.eq("and the door stays open", Variables["Door/Window Open"], "1")
  T.eq("with the battery it had", Variables["Battery"], "18")
end

os.time = realTime
clock.restore()
T.finish()
