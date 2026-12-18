-- Tests for src/shelly/blu.lua: each BLU device a Shelly hosts gets a connection and, when none in the project has its
-- address, a Shelly BLU; what the Shelly hears goes to the Shelly BLU with the device's address, from every Shelly
-- that hosts it; adding a found device; what a Shelly says of a device's key, and taking the key its Shelly BLU gives;
-- and what a Shelly that can't host them says.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_blu.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")
local deferred = require("deferred")

local printed = {}
local realPrint = print
print = function(...)
  printed[#printed + 1] = table.concat({ ... }, " ")
  realPrint(...)
end

local bindings = require("lib.bindings")
local Blu = require("shelly.blu")
local Protocol = require("shelly.blu_protocol")

-- What each Shelly BLU was told, by device id.
local told, sends = {}, 0
function C4:SendToDevice(id, command, params)
  sends = sends + 1
  told[#told + 1] = { to = id, command = command, body = DeserializeSafe(params.body) }
end
-- Counts the sends that go through the driver's traced wrapper.
local wrapped, wrapper = 0, SendToDevice
function SendToDevice(...)
  wrapped = wrapped + 1
  return wrapper(...)
end
local function toldTo(id, command)
  local out = {}
  for _, t in ipairs(told) do
    if t.to == id and (command == nil or t.command == command) then
      out[#out + 1] = t
    end
  end
  return out
end
local proxied = {}
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, body = DeserializeSafe(params.body) }
end

-- What the Shelly answers, by method; a function gets the params, a table with code is an error, and HOLD leaves
-- the call waiting until release() answers it.
local answers = {}
local calls = {}
local HOLD, held = {}, {}
local function call(method, params)
  calls[#calls + 1] = { method = method, params = params }
  local answer = answers[method]
  if answer == HOLD then
    held[#held + 1] = { method = method, d = deferred.new() }
    return held[#held].d
  end
  if type(answer) == "function" then
    answer = answer(params)
  end
  if type(answer) == "table" and answer.code then
    return deferred.new():reject(answer)
  end
  return deferred.new():resolve(answer)
end
--- Answer the oldest call of a method left waiting.
local function release(method, answer)
  for i, each in ipairs(held) do
    if each.method == method then
      table.remove(held, i)
      if type(answer) == "table" and answer.code then
        each.d:reject(answer)
      else
        each.d:resolve(answer)
      end
      return true
    end
  end
  return false
end
local function callsOf(method)
  local out = {}
  for _, c in ipairs(calls) do
    if c.method == method then
      out[#out + 1] = c
    end
  end
  return out
end

answers["BTHomeDevice.GetKnownObjects"] = function(params)
  if params.id == 200 then
    return { id = 200, objects = { { obj_id = 1, idx = 0, component = "bthomesensor:200" }, { obj_id = 58, idx = 0 } } }
  end
  return { id = params.id, objects = {} }
end

local HALL, DOOR, CELLAR = "7c:c6:b6:00:00:01", "7c:c6:b6:00:00:02", "7c:c6:b6:00:00:04"

-- Shapes as the BTHome pages give them: a button, a door/window and an H&T.
local function config()
  return {
    ["bthomedevice:200"] = { id = 200, addr = "7C:C6:B6:00:00:01", name = "Hall" },
    ["bthomedevice:201"] = { id = 201, addr = DOOR, name = "Back Door" },
    ["bthomedevice:203"] = { id = 203, addr = CELLAR, name = nil },
    ["bthomesensor:200"] = { id = 200, addr = HALL, obj_id = 1, idx = 0 },
    ["bthomesensor:201"] = { id = 201, addr = DOOR, obj_id = 45, idx = 0 },
    ["bthomesensor:202"] = { id = 202, addr = DOOR, obj_id = 5, idx = 0 },
    ["bthomesensor:205"] = { id = 205, addr = CELLAR, obj_id = 69, idx = 0 },
    sys = {},
  }
end
local function status()
  return {
    ["bthomedevice:200"] = { id = 200, rssi = -62, battery = 100, packet_id = 7 },
    ["bthomedevice:201"] = { id = 201, rssi = -70, battery = 96 },
    ["bthomedevice:203"] = { id = 203, rssi = -80, battery = 15 },
    ["bthomesensor:200"] = { id = 200, value = 100 },
    ["bthomesensor:201"] = { id = 201, value = false },
    ["bthomesensor:202"] = { id = 202, value = 120 },
    ["bthomesensor:205"] = { id = 205, value = 21.5 },
  }
end

-- The project's Shelly BLUs, as { [id] = address }.
local companions = {}
local function project()
  local devices = {}
  for id, addr in pairs(companions) do
    devices[id] = {
      deviceName = "BLU " .. id,
      driverFileName = Protocol.FILE,
      variables = { ["1001"] = { name = Protocol.ADDRESS_VARIABLE, value = addr } },
    }
  end
  ShimSetDevices(devices)
end

local A, B = C4:GetDeviceID(), 777
local hostA = Blu:new(call)
local hostB = Blu:new(call, B)

T.section("devices")
T.eq("a first sync names no device as gone", hostA:sync(config(), status()), nil)
local hall = bindings:getDynamicBinding(Blu.NAMESPACE, HALL)
T.eq("a connection for each, by address", hall and hall.displayName, "Hall")
T.eq("of class SHELLY_BLU", hall and hall.class, Protocol.CLASS)
T.eq("named BLU n without a name", Select(bindings:getDynamicBinding(Blu.NAMESPACE, CELLAR), "displayName"), "BLU 4")
local needs = hostA:needs()
T.eq("with none in the project, each needs a Shelly BLU", #needs, 3)
local hallNeed
for _, need in ipairs(needs) do
  if need.binding == (hall and hall.bindingId) then
    hallNeed = need
  end
end
T.truthy("on its connection", hallNeed)
T.eq("of the Shelly BLU file", hallNeed and (hallNeed.file .. " " .. hallNeed.consumer), "shelly_blu.c4z 5001")
T.eq("named after the device", hallNeed and hallNeed.name, "Hall")
T.eq("by the device's address", hallNeed and hallNeed.key, HALL)
T.eq("and none counts as having one", hostA:covered(), {})
T.eq("nothing is told without one", #told, 0)

T.section("one Shelly BLU for a device on two Shellys")
companions[9000] = HALL
project()
hostB:sync({ ["bthomedevice:205"] = { id = 205, addr = HALL, name = "Hall" } }, {
  ["bthomedevice:205"] = { id = 205, rssi = -75 },
})
T.eq("a second Shelly with the device needs none", #hostB:needs(), 0)
T.eq("and reports to the one there is", #toldTo(9000, Protocol.STATE), 1)
T.eq("saying which Shelly it is", Select(toldTo(9000, Protocol.STATE)[1], "body", "host"), B)
T.eq("the first Shelly needs one only for the others", #hostA:needs(), 2)
T.eq("and counts that one as having its own", hostA:covered(), { HALL })
T.eq("as the second does", hostB:covered(), { HALL })

T.section("what goes to the Shelly BLU")
told = {}
hostA:sync(config(), status())
local state = Select(toldTo(9000, Protocol.STATE), 1, "body")
T.eq("the address", Select(state, "addr"), HALL)
T.eq("its signal", Select(state, "rssi"), -62)
T.eq("its battery", Select(state, "battery"), 100)
T.eq("its button, from what it reports", Select(state, "buttons", 1), 0)
T.eq("and not its battery reading", Select(state, "readings", 1), nil)
companions[9002] = DOOR
project()
told = {}
hostA:sync(config(), status())
local door = Select(toldTo(9002, Protocol.STATE), 1, "body")
local kinds = {}
for _, reading in ipairs(Select(door, "readings") or {}) do
  kinds[reading.obj] = reading.value
end
T.eq("a door's window", kinds[45], false)
T.eq("and its light", kinds[5], 120)
told = {}
hostA:changed("bthomesensor:201", { id = 201, value = true })
T.eq("a change is told", #toldTo(9002, Protocol.STATE), 1)
local opened
for _, reading in ipairs(Select(toldTo(9002, Protocol.STATE), 1, "body", "readings") or {}) do
  if reading.obj == 45 then
    opened = reading.value
  end
end
T.eq("with the new value", opened, true)
told = {}
hostA:changed("bthomedevice:200", { id = 200, packet_id = 8 })
T.eq("a new packet alone tells nothing", #told, 0)
local function windowTold()
  local states = toldTo(9002, Protocol.STATE)
  for _, reading in ipairs(Select(states, #states, "body", "readings") or {}) do
    if reading.obj == 45 then
      return tostring(reading.value) .. " at " .. tostring(reading.at)
    end
  end
end
local timed = status()
timed["bthomesensor:201"].last_updated_ts = 100
hostA:sync(config(), timed)
T.eq("a reading goes with when the Shelly heard it", windowTold(), "false at 100")
told = {}
hostA:changed("bthomesensor:201", { id = 201, value = false, last_updated_ts = 100 })
T.eq("the same again tells nothing", #told, 0)
hostA:changed("bthomesensor:201", { id = 201, value = false, last_updated_ts = 130 })
T.eq("the same value heard later is told", windowTold(), "false at 130")
hostA:changed("bthomedevice:200", { id = 200 })
told = {}
hostA:ask({ addr = HALL, device = 9000 })
local unheard = Select(toldTo(9000, Protocol.STATE), 1, "body")
T.truthy("a device the Shelly hasn't heard since it restarted is told", unheard)
T.eq("with no battery from before", Select(unheard, "battery"), nil)
T.eq("nor signal", Select(unheard, "rssi"), nil)
hostA:sync(config(), timed)

T.section("a press")
told = {}
hostA:event({ component = "bthomedevice:200", id = 200, event = "single_push", idx = 0 })
local press = Select(toldTo(9000, Protocol.EVENT), 1, "body")
T.eq("goes to the Shelly BLU", Select(press, "event"), "single_push")
T.eq("with its button", Select(press, "idx"), 0)
T.eq("and no packet, though the Shelly named one for the device just before", Select(press, "packet"), nil)
told = {}
hostB:event({ component = "bthomedevice:205", id = 205, event = "single_push", idx = 0 })
T.eq("another Shelly's press goes to the same one", #toldTo(9000, Protocol.EVENT), 1)
T.eq("from that Shelly", Select(toldTo(9000, Protocol.EVENT), 1, "body", "host"), B)
told = {}
hostA:event({ component = "bthomedevice:200", id = 200, event = "single_push", idx = 0, packet_id = 33 })
T.eq("an event that names its packet sends that", Select(toldTo(9000, Protocol.EVENT), 1, "body", "packet"), 33)
T.truthy("a BLU device's event is handled here", hostA:event({ component = "bthomedevice:200", event = "x" }))
T.falsy("an input's event isn't a BLU device's", hostA:event({ component = "input:0", event = "single_push" }))

T.section("a Shelly BLU after a start")
told = {}
hostB:ask({ addr = HALL, device = 9000 })
T.eq("is told the device by each Shelly that has it", Select(toldTo(9000, Protocol.STATE), 1, "body", "host"), B)
told = {}
hostB:ask({ addr = DOOR, device = 9002 })
T.eq("and by no other", #told, 0)

T.section("its Shelly driver asks over the connection")
proxied = {}
told = {}
RFP[hall.bindingId](hall.bindingId, Protocol.REFRESH, {})
T.eq("is given the address", Select(proxied, 1, "body", "addr"), HALL)
T.eq("as BLU_ASSIGN", Select(proxied, 1, "command"), Protocol.ASSIGN)

T.section("the Shelly that set it up removed")
C4:Bind(A, hall.bindingId, 9000, Protocol.CONSUMER_BINDING, Protocol.CLASS)
told = {}
hostA:lost()
T.eq("its Shelly BLU is told it's gone from that Shelly", Select(toldTo(9000, Protocol.GONE), 1, "body", "host"), A)
C4:Unbind(9000, Protocol.CONSUMER_BINDING)
told = {}
hostB:sync({ ["bthomedevice:205"] = { id = 205, addr = HALL, name = "Hall" } }, {
  ["bthomedevice:205"] = { id = 205, rssi = -75 },
})
T.eq("another Shelly with the device binds it", C4:GetBoundProviderDevice(9000, Protocol.CONSUMER_BINDING), B)
T.eq("and goes on reporting it", #toldTo(9000, Protocol.STATE), 1)

T.section("another Shelly driver asks it to bind its Shelly BLU")
C4:Unbind(9000, Protocol.CONSUMER_BINDING)
hostB:adopt({ addr = HALL })
T.eq("bound, as it had the device", C4:GetBoundProviderDevice(9000, Protocol.CONSUMER_BINDING), B)
C4:Unbind(9000, Protocol.CONSUMER_BINDING)
hostB:adopt({ addr = DOOR })
T.eq("not for a device it doesn't have", C4:GetBoundProviderDevice(9000, Protocol.CONSUMER_BINDING), 0)
hostB:adopt({ addr = HALL })

T.section("a device gone from the Shelly")
-- The other Shelly's sync above took this one's connections, as both are this driver here.
hostA:sync(config(), status())
told = {}
local fewer = config()
fewer["bthomedevice:201"] = nil
T.eq("is named for the setup", hostA:sync(fewer, status()), { DOOR })
T.eq("its Shelly BLU is told", Select(toldTo(9002, Protocol.GONE), 1, "body", "addr"), DOOR)
T.eq("and its connection goes", bindings:getDynamicBinding(Blu.NAMESPACE, DOOR), nil)

T.section("BTHomeControl links")
printed = {}
local linked = config()
linked["bthomecontrol:200"] = { id = 200 }
hostA:sync(linked, status())
local said = false
for _, line in ipairs(printed) do
  said = said or line:find("1 BTHomeControl link", 1, true) ~= nil
end
T.truthy("are reported", said)

T.section("a scan")
calls = {}
local found
answers["BTHome.StartDeviceDiscovery"] = {}
local started
hostA
  :scan(function(list)
    found = list
  end)
  :next(function()
    started = true
  end)
T.truthy("starts", started)
T.eq("for the scan's length", callsOf("BTHome.StartDeviceDiscovery")[1].params.duration, Blu.SCAN_SECONDS)
local again
hostA:scan(function() end):next(nil, function(reason)
  again = reason
end)
T.truthy("one at a time", again and again:find("already", 1, true))
hostA:event({ component = "bthome", event = "device_discovered", device = { addr = "7C:C6:B6:00:00:01" } })
hostA:event({
  component = "bthome",
  event = "device_discovered",
  device = { addr = "7c:c6:b6:00:00:09", local_name = "SBDW-002C", rssi = -66, encrypted = false },
})
hostA:event({
  component = "bthome",
  event = "device_discovered",
  device = { addr = "7c:c6:b6:00:00:0a", local_name = "SBMO-003Z", rssi = -70, encrypted = true },
})
hostA:event({
  component = "bthome",
  event = "device_discovered",
  device = { addr = "7c:c6:b6:00:00:0e", local_name = "SBTR-EU0001", rssi = -60, encrypted = false },
})
T.eq("nothing until it's done", found, nil)
hostA:event({ component = "bthome", event = "discovery_done", device_count = 4 })
T.eq("then what the Shelly doesn't have yet, but a radiator valve", found and #found, 2)
T.eq("listed by name and address", found and Blu.itemOf(found[1]), "SBDW-002C (7c:c6:b6:00:00:09)")
T.eq("an encrypted one says so", found and Blu.itemOf(found[2]), "SBMO-003Z (7c:c6:b6:00:00:0a) encrypted")

T.section("adding")
answers["BTHome.AddDevice"] = { added = "bthomedevice:204" }
local added
hostA:add(found[1]):next(function(key)
  added = key
end)
T.eq("adds by address and name", callsOf("BTHome.AddDevice")[1].params.config.addr, "7c:c6:b6:00:00:09")
T.eq("with no key for a plain one", callsOf("BTHome.AddDevice")[1].params.config.key, nil)
T.eq("and gives its component", added, "bthomedevice:204")
T.eq("which leaves the found list", #hostA.found, 1)
answers["BTHome.AddDevice"] = { key = "bthomedevice:205" }
added = nil
T.truthy("the next one found encrypts its reports", hostA.found[1].encrypted)
hostA:add(hostA.found[1]):next(function(key)
  added = key
end)
T.eq("and is added the same way", callsOf("BTHome.AddDevice")[2].params.config.addr, "7c:c6:b6:00:00:0a")
T.eq("with no key, which its Shelly BLU gives", callsOf("BTHome.AddDevice")[2].params.config.key, nil)
T.eq("a result under key is read too", added, "bthomedevice:205")

T.section("a Shelly that can't host")
local cant
answers["BTHome.StartDeviceDiscovery"] = { code = 404, message = "No handler for BTHome.StartDeviceDiscovery" }
local plain = Blu:new(call)
plain:scan(function() end):next(nil, function(reason)
  cant = reason
end)
T.truthy("says which Shellys can", cant and cant:find("Gen2 Pro, Gen3 or Gen4", 1, true))
answers["BTHome.StartDeviceDiscovery"] = { code = -114, message = "bluetooth_disabled" }
local off
plain:scan(function() end):next(nil, function(reason)
  off = reason
end)
T.truthy("another refusal gives the Shelly's reason", off and off:find("bluetooth_disabled", 1, true))
T.falsy("and isn't left scanning", plain.scanning)

T.section("a scan the Shelly never ends")
answers["BTHome.StartDeviceDiscovery"] = {}
local late
plain:scan(function(list)
  late = list
end)
ShimFireTimers()
T.eq("ends on the driver's own timer", late and #late, 0)

T.section("a scan stopped early")
answers["BTHome.StartDeviceDiscovery"] = {}
local stopper = Blu:new(call)
local kept
stopper:scan(function(list)
  kept = list
end)
stopper:event({ component = "bthome", event = "device_discovered", device = { addr = "7c:c6:b6:00:00:0b" } })
T.truthy("stopping keeps what it found", stopper:stopScan(false))
T.eq("and lists it", kept and #kept, 1)
T.falsy("no longer scanning", stopper.scanning)
stopper:event({ component = "bthome", event = "device_discovered", device = { addr = "7c:c6:b6:00:00:0c" } })
T.eq("what the Shelly hears after isn't listed", #stopper.found, 1)
T.falsy("stopping again does nothing", stopper:stopScan(false))
local waitSays
stopper:scan(function() end):next(nil, function(reason)
  waitSays = reason
end)
T.truthy("a new scan waits for the Shelly's own to end", waitSays and waitSays:find("scan again in", 1, true))
stopper:event({ component = "bthome", event = "discovery_done", device_count = 1 })
local dropped, droppedAborted
stopper:scan(function(list, aborted)
  dropped, droppedAborted = list, aborted
end)
stopper:event({ component = "bthome", event = "device_discovered", device = { addr = "7c:c6:b6:00:00:0d" } })
T.truthy("aborting", stopper:stopScan(true))
T.eq("lists nothing", dropped and #dropped, 0)
T.truthy("and says it was aborted", droppedAborted)

T.section("a sensor for each reading a Shelly BLU shows")
local MOTION = "7c:c6:b6:00:00:20"
local known = {
  { obj_id = 1, idx = 0 },
  { obj_id = 5, idx = 0 },
  { obj_id = 33, idx = 0 },
  { obj_id = 58, idx = 0 },
  { obj_id = 45, idx = 0, component = "bthomesensor:230" },
  { obj_id = 240, idx = 0 },
}
answers["BTHomeDevice.GetKnownObjects"] = function(params)
  return { id = params.id, objects = params.id == 220 and known or {} }
end
answers["BTHome.AddSensor"] = function(params)
  return { key = "bthomesensor:" .. (240 + params.config.obj_id) }
end
calls = {}
local sensors = Blu:new(call)
answers["BTHome.AddDevice"] = { added = "bthomedevice:220" }
sensors:add({ addr = MOTION, name = "SBMO-003Z" })
local motionConfig = {
  ["bthomedevice:220"] = { id = 220, addr = MOTION, name = "SBMO-003Z" },
  ["bthomesensor:230"] = { id = 230, addr = MOTION, obj_id = 45, idx = 0 },
}
sensors:sync(motionConfig, {})
local added = callsOf("BTHome.AddSensor")
T.eq("one for each shown reading that has none", #added, 2)
local byObj = {}
for _, c in ipairs(added) do
  byObj[c.params.config.obj_id] = c.params.config
end
T.eq("illuminance, by address", byObj[5] and byObj[5].addr, MOTION)
T.eq("and motion", byObj[33] and byObj[33].idx, 0)
T.eq("none for the battery, the button or what no Shelly BLU shows", byObj[1] or byObj[58] or byObj[240], nil)
T.truthy("the button is still taken", sensors.devices["bthomedevice:220"].buttons[0])
calls = {}
sensors:sync(motionConfig, {})
T.eq("not asked again while the Shelly hasn't listed them yet", #callsOf("BTHome.AddSensor"), 0)
known[2].component, known[3].component = "bthomesensor:245", "bthomesensor:273"
sensors:sync(motionConfig, {})
known[2].component, known[3].component = nil, nil

answers["BTHome.AddSensor"] = { code = -103, message = "Resource limit reached" }
calls = {}
sensors:sync(motionConfig, {})
T.eq("asked again once the Shelly no longer has them", #callsOf("BTHome.AddSensor"), 2)
calls = {}
sensors:sync(motionConfig, {})
T.eq("but not again once the Shelly refused", #callsOf("BTHome.AddSensor"), 0)
sensors:sync({}, {})
sensors:sync(motionConfig, {})
T.eq("until the device is removed and added again", #callsOf("BTHome.AddSensor"), 2)
--- How often the Shelly is asked again at the next sync after answering so.
local function askedAfter(answer)
  sensors:sync({}, {})
  answers["BTHome.AddSensor"] = answer
  sensors:sync(motionConfig, {})
  calls = {}
  sensors:sync(motionConfig, {})
  return #callsOf("BTHome.AddSensor")
end
T.eq("again when the connection dropped first", askedAfter({ code = -1, message = "disconnected" }), 2)
T.eq("again when the Shelly took too many calls", askedAfter({ code = 429, message = "Too many requests" }), 2)
T.eq("again when the Shelly wants its password", askedAfter({ code = 401, message = "Unauthorized" }), 2)
T.eq("again when the Shelly ran out of time", askedAfter({ code = -104, message = "Deadline exceeded" }), 2)
T.eq("again when the Shelly couldn't just then", askedAfter({ code = -114, message = "Unavailable" }), 2)
T.eq("not when it has no such method", askedAfter({ code = 404, message = "No handler for BTHome.AddSensor" }), 0)
T.eq("nor when it is full", askedAfter({ code = -108, message = "Resource exhausted" }), 0)
answers["BTHome.AddSensor"] = function()
  return deferred.new():reject({ message = "no active license" })
end
sensors:sync({}, {})
sensors:sync(motionConfig, {})
calls = {}
sensors:sync(motionConfig, {})
T.eq("again when the call never reached the Shelly", #callsOf("BTHome.AddSensor"), 2)

calls = {}
local appAdded = Blu:new(call)
appAdded:sync({ ["bthomedevice:220"] = { id = 220, addr = "7c:c6:b6:00:00:21", name = "Hall Motion" } }, {})
T.eq("none for a device the driver didn't add", #callsOf("BTHome.AddSensor"), 0)
T.truthy("whose button is still taken", appAdded.devices["bthomedevice:220"].buttons[0])
S.freshPersist()
T.truthy("the driver's adds are kept over a restart", Blu:new(call).added[MOTION])

T.section("removing")
answers["BTHome.DeleteDevice"] = JSON.null
local removed
sensors:remove(sensors.devices["bthomedevice:220"]):next(function()
  removed = true
end)
T.eq("by the device's id", callsOf("BTHome.DeleteDevice")[1].params.id, 220)
T.truthy("and done", removed)
S.freshPersist()
T.falsy("it's no longer one the driver added", Blu:new(call).added[MOTION])
answers["BTHome.DeleteDevice"] = { code = -105, message = "busy" }
local why
sensors:remove({ id = 221, name = "Porch" }):next(nil, function(reason)
  why = reason
end)
T.eq("a refusal gives the Shelly's reason", why, "The Shelly could not remove Porch: busy")

T.section("a found device the Shelly has since")
sensors.found = { { addr = MOTION, name = "SBMO-003Z" }, { addr = "7c:c6:b6:00:00:22", name = "SBDW-002C" } }
sensors:sync(motionConfig, {})
T.eq("leaves the found list", #sensors.found, 1)
T.eq("and the rest stay", sensors.found[1].addr, "7c:c6:b6:00:00:22")

T.section("adding a device its Shelly BLU asks for")
local WANT = "7c:c6:b6:00:00:30"
local function spreadOn(blu, addr, heard)
  local result
  blu:spread(addr):next(function(r)
    result = r
  end)
  for _, device in ipairs(heard or {}) do
    blu:event({ component = "bthome", event = "device_discovered", device = device })
  end
  blu:event({ component = "bthome", event = "discovery_done" })
  return result
end
calls = {}
answers["BTHome.StartDeviceDiscovery"] = {}
answers["BTHome.AddDevice"] = { added = "bthomedevice:230" }
T.eq("one the Shelly hears is added", spreadOn(Blu:new(call), WANT:upper(), { { addr = WANT:upper() } }), "added")
T.eq("by its address", callsOf("BTHome.AddDevice")[1].params.config.addr, WANT)
T.eq("one it doesn't hear isn't", spreadOn(Blu:new(call), WANT, { { addr = "7c:c6:b6:00:00:31" } }), "not heard")
local adds = #callsOf("BTHome.AddDevice")
T.eq(
  "one that encrypts its reports is added too",
  spreadOn(Blu:new(call), WANT, { { addr = WANT, encrypted = true } }),
  "added"
)
T.eq("without a key", callsOf("BTHome.AddDevice")[adds + 1].params.config.key, nil)
T.eq("and no answer says a key is needed", Protocol.SPREAD_RESULTS["needs key"], nil)
local stopping = Blu:new(call)
local stoppedAs
stopping:spread(WANT):next(function(r)
  stoppedAs = r
end)
stopping:stopScan(true)
T.eq("a scan aborted on the Shelly says so", stoppedAs, "stopped")
T.eq("one the Shelly has already", spreadOn(hostA, HALL), "has")
local busy = Blu:new(call)
busy:scan(function() end)
T.eq("not while the Shelly looks already", spreadOn(busy, WANT), "busy")
answers["BTHome.AddDevice"] = { code = -105, message = "full" }
T.eq("a refused add", spreadOn(Blu:new(call), WANT, { { addr = WANT } }), "failed")
answers["BTHome.StartDeviceDiscovery"] = { code = 404, message = "No handler for BTHome.StartDeviceDiscovery" }
T.eq("a Shelly with no BLU gateway", spreadOn(Blu:new(call), WANT), "can't host")
answers["BTHome.StartDeviceDiscovery"] = { code = -114, message = "bluetooth_disabled" }
T.eq("another refusal to look", spreadOn(Blu:new(call), WANT), "failed")

T.section("what a Shelly says of a device's key")
local KEYED, SECRET = "7c:c6:b6:00:00:40", "00112233445566778899aabbccddeeff"
companions[9040] = KEYED
project()
local replaced = {}
local keys = Blu:new(call, 555, function(key, status)
  replaced[#replaced + 1] = { key = key, status = status }
end)
local keyConfig = { ["bthomedevice:240"] = { id = 240, addr = KEYED, name = "Tough" } }
-- As a 2PM Gen4 showed a device that encrypts its reports and that it has no key for.
local unread = { id = 240, rssi = -53, key = false, errors = { "key_missing_or_bad" }, last_updated_ts = 100 }
local function lastState()
  local states = toldTo(9040, Protocol.STATE)
  return states[#states] and states[#states].body
end
told = {}
keys:sync(keyConfig, { ["bthomedevice:240"] = unread })
T.eq("one it can't read for want of a key is told as unreadable", lastState().unreadable, true)
T.eq("with no key on the Shelly", lastState().keyed, false)
T.eq("when the Shelly last heard it", lastState().heard, 100)
T.eq("and no battery, as the Shelly has none to give", lastState().battery, nil)
told = {}
keys:sync(keyConfig, { ["bthomedevice:240"] = { id = 240, rssi = -53, battery = 94, key = false } })
T.eq("a plain device isn't", lastState().unreadable, false)
T.eq("though the Shelly has no key for it either", lastState().keyed, false)
T.eq("so there is none to fit", lastState().keyCheck, nil)
told = {}
keys:sync(keyConfig, { ["bthomedevice:240"] = { id = 240, rssi = -53, errors = { "parse_failed" } } })
T.eq("another error isn't a missing key", lastState().unreadable, false)
T.eq("a Shelly that doesn't say whether it has a key is told as not saying", lastState().keyed, nil)
told = {}
-- As a 2PM Gen4 showed the same device with a key that doesn't fit.
keys:sync(keyConfig, {
  ["bthomedevice:240"] = { id = 240, rssi = -53, key = true, errors = { "decrypt_failed" }, last_updated_ts = 100 },
})
T.eq("one it can't read with the key it has is unreadable too", lastState().unreadable, true)
T.eq("with a key on the Shelly", lastState().keyed, true)
T.eq("which doesn't fit, as after a restart with a wrong key in place", lastState().keyCheck, "wrong")
keys:sync(keyConfig, { ["bthomedevice:240"] = { id = 240, rssi = -53, battery = 94, key = true } })
T.eq("one it reads with the key it has: the key fits", lastState().keyCheck, "fits")
told = {}
keys:changed("bthomedevice:240", { id = 240, rssi = -53, key = true, errors = { "decrypt_failed" } })
T.eq("which a report brings as it brings any change", lastState() and lastState().unreadable, true)
keys:sync(keyConfig, { ["bthomedevice:240"] = { id = 240, rssi = -53, battery = 94, key = false } })
told = {}
keys:changed("bthomedevice:240", unread)
T.eq("an error that comes in a report is told", lastState() and lastState().unreadable, true)

T.section("a device the Shelly can't read is read whole at each report")
calls, told, replaced = {}, {}, {}
answers["BTHomeDevice.GetStatus"] =
  { id = 240, rssi = -53, key = false, errors = { "key_missing_or_bad" }, last_updated_ts = 130 }
keys:changed("bthomedevice:240", { id = 240, rssi = -53, last_updated_ts = 130 })
T.eq("the report itself is not taken for what the Shelly reads", #callsOf("BTHomeDevice.GetStatus"), 1)
T.eq("heard again and still unreadable is told, with when", lastState() and lastState().heard, 130)
T.eq("the whole status takes the place of the one held", Select(replaced, 1, "key"), "bthomedevice:240")
calls, told = {}, {}
keys:changed("bthomedevice:240", { id = 240, rssi = -53, last_updated_ts = 130 })
T.eq("the same again is read", #callsOf("BTHomeDevice.GetStatus"), 1)
T.eq("and tells nothing new", #told, 0)
calls, told = {}, {}
answers["BTHomeDevice.GetStatus"] = { id = 240, rssi = -50, battery = 93, key = true, last_updated_ts = 140 }
keys:changed("bthomedevice:240", { id = 240, last_updated_ts = 140 })
T.eq("once the Shelly reads it, it is told as readable", lastState() and lastState().unreadable, false)
T.eq("with a key", lastState().keyed, true)
T.eq("and its battery", lastState().battery, 93)
T.eq("and what it reports is asked for", #callsOf("BTHomeDevice.GetKnownObjects"), 1)
calls, told = {}, {}
keys:changed("bthomedevice:240", { id = 240, rssi = -50, key = true, last_updated_ts = 150 })
T.eq("one it reads isn't read whole again", #callsOf("BTHomeDevice.GetStatus"), 0)
T.eq("nor told for being heard", #told, 0)

T.section("the whole read of a device the Shelly can't read")
local unreadLater = { id = 240, rssi = -53, key = false, errors = { "key_missing_or_bad" }, last_updated_ts = 155 }
answers["BTHomeDevice.GetStatus"] = unreadLater
keys:changed("bthomedevice:240", unreadLater)
calls, told = {}, {}
-- As the driver does: the status read whole comes back as a change to the device.
keys.replace = function(key, status)
  keys:changed(key, status)
end
answers["BTHomeDevice.GetStatus"] =
  { id = 240, rssi = -53, key = false, errors = { "key_missing_or_bad" }, last_updated_ts = 160 }
keys:changed("bthomedevice:240", { id = 240, last_updated_ts = 160 })
T.eq("taking its place isn't a report to read it whole for again", #callsOf("BTHomeDevice.GetStatus"), 1)
T.eq("and is told once", #toldTo(9040, Protocol.STATE), 1)
keys.replace = nil
calls, told = {}, {}
answers["BTHomeDevice.GetStatus"] = { code = -1, message = "timeout" }
keys:changed("bthomedevice:240", { id = 240, last_updated_ts = 170 })
T.eq("a read the Shelly doesn't answer tells nothing", #told, 0)
answers["BTHomeDevice.GetStatus"] =
  { id = 240, rssi = -53, key = false, errors = { "key_missing_or_bad" }, last_updated_ts = 180 }
keys:changed("bthomedevice:240", { id = 240, last_updated_ts = 180 })
T.eq("and the next report is read again", #callsOf("BTHomeDevice.GetStatus"), 2)
T.eq("and told", lastState() and lastState().heard, 180)

T.section("a Shelly BLU gives its device's key")
local log = require("lib.logging")
log:setLogLevel("6 - Ultra")
log:setLogMode("Print")
printed = {}
keys:sync(
  keyConfig,
  { ["bthomedevice:240"] = { id = 240, rssi = -50, battery = 93, key = false, last_updated_ts = 900 } }
)
calls, told = {}, {}
answers["BTHomeDevice.SetConfig"] = { restart_required = false }
answers["BTHomeDevice.GetStatus"] = { id = 240, rssi = -50, battery = 93, key = true, last_updated_ts = 900 }
T.truthy("a Shelly that has the device takes it", keys:key({ addr = KEYED:upper(), key = SECRET:upper() }))
local set = callsOf("BTHomeDevice.SetConfig")[1]
T.eq("for that device", set and set.params.id, 240)
T.eq("as lowercase hex", set and set.params.config.key, SECRET)
T.eq("having read the device before, and reading it again after", #callsOf("BTHomeDevice.GetStatus"), 2)
T.eq(
  "with the read before the key",
  calls[1].method .. "," .. calls[2].method,
  "BTHomeDevice.GetStatus,BTHomeDevice.SetConfig"
)
T.eq("and tells its Shelly BLU it has a key", lastState() and lastState().keyed, true)
local logged = false
for _, line in ipairs(printed) do
  logged = logged or line:lower():find(SECRET, 1, true) ~= nil
end
T.truthy("at the fullest log level, where the take is logged", #printed > 0)
T.falsy("no log line of the driver's own holds the key", logged)
calls, told = {}, {}
answers["BTHomeDevice.GetStatus"] = { id = 240, rssi = -50, battery = 93, key = false, last_updated_ts = 900 }
T.truthy("no key has it forget the one it had", keys:key({ addr = KEYED }))
T.eq("sent as null", callsOf("BTHomeDevice.SetConfig")[1].params.config.key, require("shelly.rpc").NULL)
T.eq("with no read first: there is nothing to wait on", calls[1].method, "BTHomeDevice.SetConfig")
T.eq("with no key there is none to fit, which is told", lastState() and lastState().keyCheck, nil)
calls = {}
T.falsy("a Shelly without the device does nothing", keys:key({ addr = "7c:c6:b6:00:00:41", key = SECRET }))
T.falsy("nor does one given something that isn't a key", keys:key({ addr = KEYED, key = "0011" }))
T.eq("so the Shelly is asked nothing", #calls, 0)
log:setLogMode("Off")
log:setLogLevel("3 - Info")

-- What a 2PM Gen4 (2.2.1) did with a BLU Button Tough: given a key, it says nothing of it until the device's next
-- report, and nothing of later reports it can't read. What it tells of a device comes some seconds after its status
-- has it, so the status read from it can be of a later report than the last one it told.
-- A Shelly whose clock is set gives times like these.
local T0 = 1797000000
local OTHER_KEY = "ffeeddccbbaa99887766554433221100"
local function settle(status)
  held = {}
  local device = keys.devices["bthomedevice:240"]
  if device then
    device.keyCheck, device.keyBase = nil, nil
    keys:_keepWait(device)
  end
  answers["BTHomeDevice.SetConfig"], answers["BTHomeDevice.GetStatus"] = HOLD, HOLD
  keys:sync(keyConfig, { ["bthomedevice:240"] = status })
  calls, told = {}, {}
end
local function states()
  return #toldTo(9040, Protocol.STATE)
end
local function at(ts, packet)
  return { id = 240, rssi = -50, battery = 93, packet_id = packet, key = true, last_updated_ts = T0 + ts }
end
local function failsAt(ts)
  return { id = 240, rssi = -50, key = true, errors = { "decrypt_failed" }, last_updated_ts = T0 + ts }
end
local OK = { restart_required = false }

T.section("a wrong key right after the device reported")
-- The Shelly's status has a report, at 1094, that it hasn't told yet: the last told was at 1078.
settle(at(1078, 124))
keys:key({ addr = KEYED, key = SECRET })
T.eq("a key given is waited on", lastState() and lastState().keyCheck, "waiting")
T.eq("which its Shelly BLU is told at once", states(), 1)
T.eq("the Shelly is read first", calls[1].method, "BTHomeDevice.GetStatus")
T.eq("and not given the key before it answers", #callsOf("BTHomeDevice.SetConfig"), 0)
keys:changed("bthomedevice:240", at(1079, 124))
T.eq("nothing settles the wait before then", lastState().keyCheck, "waiting")
release("BTHomeDevice.GetStatus", at(1094, 125))
T.eq("then it is given the key", #callsOf("BTHomeDevice.SetConfig"), 1)
keys:changed("bthomedevice:240", at(1090, 125))
T.eq("a report told late, from before what the Shelly had then, settles nothing", lastState().keyCheck, "waiting")
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", at(1094, 125))
T.eq("the report it had before the key is no verdict on it", lastState().keyCheck, "waiting")
T.eq("though it is newer than the last it told", keys.devices["bthomedevice:240"].heard, T0 + 1094)
keys:changed("bthomedevice:240", at(1090, 125))
T.eq("nor is that report told late", lastState().keyCheck, "waiting")
T.eq("which doesn't take the time heard back", keys.devices["bthomedevice:240"].heard, T0 + 1094)
keys:changed("bthomedevice:240", failsAt(1102))
T.eq("the next report, which the Shelly can't read, is: wrong", lastState().keyCheck, "wrong")
T.eq("told as unreadable", lastState().unreadable, true)
local toldWrong = states()
answers["BTHomeDevice.GetStatus"] = failsAt(1102)
keys:changed("bthomedevice:240", failsAt(1102))
T.eq("and stays so, with no more said", lastState().keyCheck, "wrong")
T.eq("nor told", states(), toldWrong)

T.section("the right key in place of a wrong one")
settle(failsAt(1102))
T.eq("a wrong key in place shows as wrong", keys.devices["bthomedevice:240"].keyCheck, "wrong")
keys:key({ addr = KEYED, key = OTHER_KEY })
T.eq("the key given is waited on", lastState().keyCheck, "waiting")
release("BTHomeDevice.GetStatus", failsAt(1102))
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", failsAt(1102))
T.eq("the error from before the key is no verdict on it", lastState().keyCheck, "waiting")
answers["BTHomeDevice.GetStatus"] = at(1110, 126)
-- The error stays in the status held: the Shelly's report lists an empty list, which changes nothing in it.
keys:changed("bthomedevice:240", { id = 240, key = true, errors = { "decrypt_failed" }, last_updated_ts = T0 + 1110 })
T.eq("the Shelly reading the device's next report with it says it fits", lastState().keyCheck, "fits")
T.eq("told as readable", lastState().unreadable, false)
T.eq("with its battery", lastState().battery, 93)

T.section("a wrong key on a Shelly paired with the device")
-- As a 2PM Gen4 showed: paired, it says it has no key, before it is given one and after.
local function pairedAt(ts, packet)
  return {
    id = 240,
    rssi = -50,
    battery = 93,
    packet_id = packet,
    key = false,
    paired = true,
    last_updated_ts = T0 + ts,
  }
end
local function pairedFailsAt(ts)
  return { id = 240, rssi = -50, key = false, paired = true, errors = { "decrypt_failed" }, last_updated_ts = T0 + ts }
end
settle(pairedAt(1120, 1))
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", pairedAt(1120, 1))
release("BTHomeDevice.SetConfig", OK)
keys:changed("bthomedevice:240", pairedFailsAt(1130))
T.eq("the next report, which the Shelly can't read, says it's wrong", lastState().keyCheck, "wrong")
release("BTHomeDevice.GetStatus", pairedFailsAt(1130))
T.eq("and it stays wrong when the Shelly is read after", lastState().keyCheck, "wrong")
settle(pairedFailsAt(1130))
T.eq("and over a restart of the driver", keys.devices["bthomedevice:240"].keyCheck, "wrong")
keys:key({ addr = KEYED, key = OTHER_KEY })
release("BTHomeDevice.GetStatus", pairedFailsAt(1130))
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", pairedFailsAt(1130))
T.eq("another key is waited on, over the error from before it", lastState().keyCheck, "waiting")
T.eq("told as taking a wrong one's place", lastState().misfit, true)
S.freshPersist()
local pairedAgain = Blu:new(call, 555)
told = {}
pairedAgain:sync(keyConfig, { ["bthomedevice:240"] = pairedFailsAt(1130) })
T.eq("by a driver restarted meanwhile too", lastState().keyCheck, "waiting")
answers["BTHomeDevice.GetStatus"] = pairedAt(1140, 2)
keys:changed("bthomedevice:240", { id = 240, last_updated_ts = T0 + 1140 })
T.eq("until the Shelly reads a report", lastState().unreadable, false)
T.eq("and it is waited on no more", lastState().keyCheck ~= "waiting" and lastState().keyCheck ~= "wrong", true)

T.section("which key the Shelly took")
settle(pairedAt(1130, 1))
keys:key({ addr = KEYED, key = OTHER_KEY, keyId = "9040:1" })
T.eq("none is known before one is given", lastState().keyId, "")
release("BTHomeDevice.GetStatus", pairedAt(1130, 1))
keys:changed("bthomedevice:240", pairedFailsAt(1131))
T.eq("a verdict ahead of the Shelly's answer", lastState().keyCheck, "wrong")
T.eq("is told as the key's", lastState().keyId, "9040:1")
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", pairedFailsAt(1131))
settle(pairedFailsAt(1132))
keys:key({ addr = KEYED, key = SECRET, keyId = "9040:2" })
release("BTHomeDevice.GetStatus", { code = -1, message = "not connected" })
release("BTHomeDevice.SetConfig", { code = -1, message = "not connected" })
T.eq("one the Shelly couldn't be given leaves the wrong one", lastState().keyCheck, "wrong")
T.eq("told as the key before it", lastState().keyId, "9040:1")
settle(pairedAt(1132, 2))
keys:key({ addr = KEYED, key = SECRET, keyId = "9040:3" })
release("BTHomeDevice.GetStatus", pairedAt(1132, 2))
keys:key({ addr = KEYED, key = OTHER_KEY, keyId = "9040:4" })
release("BTHomeDevice.GetStatus", pairedAt(1132, 2))
T.eq("of two given at once, the last is being taken", keys.devices["bthomedevice:240"].keyGiving, "9040:4")
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.SetConfig", { code = -1, message = "timeout" })
release("BTHomeDevice.GetStatus", pairedFailsAt(1133))
T.eq("and the one the Shelly took once it refuses the last", lastState().keyId, "9040:3")
S.freshPersist()
local keptIds = Blu:new(call, 555)
told = {}
keptIds:sync(keyConfig, { ["bthomedevice:240"] = pairedFailsAt(1132) })
T.eq("which a restart of the driver keeps", lastState().keyId, "9040:3")
settle(pairedAt(1132, 2))
keys:key({ addr = KEYED, key = SECRET, keyId = "9040:5" })
release("BTHomeDevice.GetStatus", pairedAt(1132, 2))
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", pairedAt(1132, 2))
S.freshPersist()
keptIds = Blu:new(call, 555)
told = {}
keptIds:sync(keyConfig, { ["bthomedevice:240"] = pairedAt(1132, 2) })
T.eq("a paired Shelly's wait on a key is kept too", lastState().keyCheck, "waiting")
settle(pairedAt(1132, 2))
keys:key({ addr = KEYED })
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", pairedAt(1133, 2))
told = {}
keys:sync(keyConfig, { ["bthomedevice:240"] = pairedAt(1133, 2) })
T.eq("and forgetting the key forgets", lastState().keyId, "")

T.section("a wrong key's report in the same second as the one before it")
local missingAt1135 =
  { id = 240, rssi = -50, key = false, errors = { "key_missing_or_bad" }, last_updated_ts = T0 + 1135 }
settle(missingAt1135)
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", missingAt1135)
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", pairedFailsAt(1135))
T.eq("is the key's verdict: it failed for a key that doesn't fit", lastState().keyCheck, "wrong")

T.section("a press while a key is waited on")
settle(pairedAt(1141, 3))
local function reads()
  return #callsOf("BTHomeDevice.GetStatus")
end
local press = { component = "bthomedevice:240", event = "single_push", idx = 0 }
keys:event(press)
T.eq("with none waited on, isn't a reason to read the device", reads(), 0)
keys:key({ addr = KEYED, key = OTHER_KEY })
release("BTHomeDevice.GetStatus", pairedAt(1141, 3))
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", pairedAt(1141, 3))
-- The Shelly sends the press at once, and says it heard the device again only later.
local before = reads()
keys:event(press)
T.eq("has the device read", reads(), before + 1)
release("BTHomeDevice.GetStatus", pairedAt(1145, 4))
T.eq("which ends the wait", lastState().keyCheck, "fits")
local doorConfig = {
  ["bthomedevice:240"] = keyConfig["bthomedevice:240"],
  ["bthomesensor:241"] = { id = 241, addr = KEYED, obj_id = 45, idx = 0 },
}
keys:sync(doorConfig, { ["bthomedevice:240"] = pairedAt(1146, 5), ["bthomesensor:241"] = { id = 241, value = false } })
keys:key({ addr = KEYED, key = OTHER_KEY })
release("BTHomeDevice.GetStatus", pairedAt(1146, 5))
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", pairedAt(1146, 5))
before = reads()
keys:changed("bthomesensor:241", { id = 241, value = true })
T.eq("as does a reading of it", reads(), before + 1)
release("BTHomeDevice.GetStatus", pairedAt(1147, 6))
T.eq("which ends the wait too", lastState().keyCheck, "fits")

T.section("a Shelly that lost the key it was given")
settle(at(1150, 3))
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", at(1150, 3))
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", at(1150, 3))
keys:changed(
  "bthomedevice:240",
  { id = 240, rssi = -50, key = false, errors = { "key_missing_or_bad" }, last_updated_ts = T0 + 1160 }
)
T.eq("has none to be wrong", lastState().keyCheck, nil)
T.eq("and can't read the device", lastState().unreadable, true)

T.section("a report in the same second as the one before the key")
settle(at(1200, 30))
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", at(1200, 30))
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", at(1200, 30))
T.eq("the same report again is none", lastState().keyCheck, "waiting")
keys:changed("bthomedevice:240", at(1200, 31))
T.eq("another packet the Shelly reads: the key fits", lastState().keyCheck, "fits")
settle(at(1200, 30))
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", at(1200, 30))
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", at(1200, 30))
keys:changed("bthomedevice:240", failsAt(1200))
T.eq("one it can't read: wrong", lastState().keyCheck, "wrong")

T.section("the Shelly not answering the read before the key")
settle(at(1300, 40))
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", { code = -1, message = "timeout" })
T.eq("it is given the key all the same", #callsOf("BTHomeDevice.SetConfig"), 1)
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", at(1300, 40))
T.eq("and waited on from what was held", lastState().keyCheck, "waiting")
keys:changed("bthomedevice:240", failsAt(1310))
T.eq("until the next report", lastState().keyCheck, "wrong")

T.section("a report between the read and the Shelly taking the key")
settle(at(1400, 50))
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", at(1400, 50))
keys:changed("bthomedevice:240", at(1401, 51))
T.eq("was read with the key before, and is taken for the new key's", lastState().keyCheck, "fits")
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", at(1401, 51))
T.eq("as the read after can't tell", lastState().keyCheck, "fits")
keys:changed("bthomedevice:240", failsAt(1410))
T.eq("the device's next report puts it right", lastState().keyCheck, "wrong")
T.eq("as unreadable", lastState().unreadable, true)

T.section("the next report while the device is being read")
settle(failsAt(1500))
keys:key({ addr = KEYED, key = OTHER_KEY })
release("BTHomeDevice.GetStatus", failsAt(1500))
release("BTHomeDevice.SetConfig", OK)
local reading = #callsOf("BTHomeDevice.GetStatus")
keys:changed("bthomedevice:240", { id = 240, key = true, errors = { "decrypt_failed" }, last_updated_ts = T0 + 1510 })
T.eq("isn't read for twice at once", #callsOf("BTHomeDevice.GetStatus"), reading)
release("BTHomeDevice.GetStatus", failsAt(1500))
T.eq("what was being read may be from before it", lastState().keyCheck, "waiting")
T.eq("so the device is read once more", #callsOf("BTHomeDevice.GetStatus"), reading + 1)
release("BTHomeDevice.GetStatus", at(1510, 60))
T.eq("which brings the verdict", lastState().keyCheck, "fits")
T.eq("and no further read", #callsOf("BTHomeDevice.GetStatus"), reading + 1)

T.section("a key for a device the Shelly has none for")
local keyless = { id = 240, rssi = -53, key = false, errors = { "key_missing_or_bad" }, last_updated_ts = T0 + 1600 }
settle(keyless)
T.eq("no key is none to fit", keys.devices["bthomedevice:240"].keyCheck, nil)
keys:key({ addr = KEYED, key = SECRET })
T.eq("the key given is waited on", lastState().keyCheck, "waiting")
release("BTHomeDevice.GetStatus", keyless)
release("BTHomeDevice.SetConfig", OK)
release(
  "BTHomeDevice.GetStatus",
  { id = 240, rssi = -53, key = true, errors = { "key_missing_or_bad" }, last_updated_ts = T0 + 1600 }
)
T.eq("the Shelly has it", lastState().keyed, true)
T.eq("and is yet to say whether it fits", lastState().keyCheck, "waiting")
answers["BTHomeDevice.GetStatus"] = at(1610, 5)
keys:changed(
  "bthomedevice:240",
  { id = 240, key = true, errors = { "key_missing_or_bad" }, last_updated_ts = T0 + 1610 }
)
T.eq("it fits once the Shelly reads the device's next report with it", lastState().keyCheck, "fits")

T.section("a key for a device that stays silent")
settle({ id = 240, rssi = -53, key = false })
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", { id = 240, rssi = -53, key = false })
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", { id = 240, rssi = -53, key = true })
T.eq("the Shelly says nothing of the key, and it is waited on", lastState().keyCheck, "waiting")
local toldWaiting = states()
keys:changed("bthomedevice:240", { id = 240, rssi = -53, key = true })
T.eq("for as long as the device is silent", lastState().keyCheck, "waiting")
T.eq("with nothing more told", states(), toldWaiting)
keys:changed("bthomedevice:240", failsAt(1700))
T.eq("until its next report, which the Shelly can't read: wrong", lastState().keyCheck, "wrong")
settle(at(1800, 70))
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", at(1800, 70))
release("BTHomeDevice.SetConfig", OK)
release("BTHomeDevice.GetStatus", at(1800, 70))
keys:changed("bthomedevice:240", at(1800, 70))
T.eq("one heard before and silent since is waited on too", lastState().keyCheck, "waiting")
keys:changed("bthomedevice:240", at(1810, 71))
T.eq("until a report the Shelly reads: it fits", lastState().keyCheck, "fits")

T.section("a key the Shelly doesn't take")
settle(at(1900, 80))
keys:key({ addr = KEYED, key = SECRET })
T.eq("is waited on while the Shelly is asked", lastState().keyCheck, "waiting")
release("BTHomeDevice.GetStatus", at(1900, 80))
release("BTHomeDevice.SetConfig", { code = -103, message = "Invalid key" })
T.eq("and no longer once it refuses: the key it has still fits", lastState().keyCheck, "fits")
T.eq("with no read of the device after", #callsOf("BTHomeDevice.GetStatus"), 1)
settle({ id = 240, rssi = -53, key = false, errors = { "key_missing_or_bad" }, last_updated_ts = T0 + 2000 })
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", { code = -1, message = "timeout" })
release("BTHomeDevice.SetConfig", { code = -1, message = "timeout" })
T.eq("one with no key has none to fit again", lastState().keyCheck, nil)
T.eq("and still can't be read", lastState().unreadable, true)

T.section("a key typed again before the Shelly answered for the first")
settle(at(2100, 90))
keys:key({ addr = KEYED, key = SECRET })
keys:key({ addr = KEYED, key = OTHER_KEY })
release("BTHomeDevice.GetStatus", at(2100, 90))
T.eq("the first read's answer gives the Shelly no key", #callsOf("BTHomeDevice.SetConfig"), 0)
release("BTHomeDevice.GetStatus", at(2100, 90))
T.eq(
  "the second's gives it the one typed last",
  Select(callsOf("BTHomeDevice.SetConfig"), 1, "params", "config", "key"),
  OTHER_KEY
)
T.eq("once", #callsOf("BTHomeDevice.SetConfig"), 1)
T.section("a status read answered from before what the Shelly told since")
settle(at(2200, 95))
local taken = 0
keys.replace = function()
  taken = taken + 1
end
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", at(2200, 95))
release("BTHomeDevice.SetConfig", OK)
keys:changed(
  "bthomedevice:240",
  { id = 240, rssi = -50, battery = 70, packet_id = 96, key = true, last_updated_ts = T0 + 2210 }
)
T.eq("what the Shelly told is told on", lastState().battery, 70)
release("BTHomeDevice.GetStatus", at(2200, 95))
T.eq("the older read isn't", lastState().battery, 70)
T.eq("nor does it take the place of the status held", taken, 0)
keys:key({ addr = KEYED, key = OTHER_KEY })
release("BTHomeDevice.GetStatus", at(2210, 96))
release("BTHomeDevice.SetConfig", OK)
release(
  "BTHomeDevice.GetStatus",
  { id = 240, rssi = -50, battery = 60, packet_id = 97, key = true, last_updated_ts = 0 }
)
T.eq("one from a Shelly that restarted and doesn't know the time yet is", lastState().battery, 60)
T.eq("and does", taken, 1)
keys.replace = nil

T.section("a key's wait over a restart of the driver")
-- The Shelly has the key, and still shows the error from the report before it.
local keylessAt100 =
  { id = 240, rssi = -53, key = false, errors = { "key_missing_or_bad" }, last_updated_ts = T0 + 100 }
local staleAt100 = { id = 240, rssi = -53, key = true, errors = { "key_missing_or_bad" }, last_updated_ts = T0 + 100 }
local function giveOverStale()
  settle(keylessAt100)
  keys:key({ addr = KEYED, key = SECRET })
  release("BTHomeDevice.GetStatus", keylessAt100)
  release("BTHomeDevice.SetConfig", OK)
  release("BTHomeDevice.GetStatus", staleAt100)
end
--- A driver started anew, which reads the Shelly as it is.
local function restarted(status)
  S.freshPersist()
  local again = Blu:new(call, 555)
  told = {}
  again:sync(keyConfig, { ["bthomedevice:240"] = status })
  return again
end
giveOverStale()
T.eq("a key given over an old error is waited on", lastState().keyCheck, "waiting")
local again = restarted(staleAt100)
T.eq("and still is by a driver restarted before the device's next report", lastState().keyCheck, "waiting")
T.eq("with the error from before the key not taken for the key's", lastState().unreadable, true)
answers["BTHomeDevice.GetStatus"] = at(110, 5)
again:changed(
  "bthomedevice:240",
  { id = 240, key = true, errors = { "key_missing_or_bad" }, last_updated_ts = T0 + 110 }
)
T.eq("the next report, which the Shelly reads, settles it: the key fits", lastState().keyCheck, "fits")
restarted(staleAt100)
T.eq("a wait that settled isn't taken up at a later restart, which follows the Shelly", lastState().keyCheck, "wrong")

giveOverStale()
again = restarted(staleAt100)
answers["BTHomeDevice.GetStatus"] = failsAt(110)
again:changed("bthomedevice:240", { id = 240, key = true, errors = { "decrypt_failed" }, last_updated_ts = T0 + 110 })
T.eq("a next report the Shelly can't read settles it too: wrong", lastState().keyCheck, "wrong")

giveOverStale()
restarted(failsAt(110))
T.eq("as does a report that came while the driver was down", lastState().keyCheck, "wrong")
giveOverStale()
restarted(at(110, 5))
T.eq("read or not", lastState().keyCheck, "fits")

giveOverStale()
keys:key({ addr = KEYED })
restarted(staleAt100)
T.eq("a key forgotten ends its wait at once, for a restarted driver too", lastState().keyCheck, "wrong")

settle(keylessAt100)
keys:key({ addr = KEYED, key = SECRET })
release("BTHomeDevice.GetStatus", keylessAt100)
restarted(staleAt100)
T.eq("a wait is kept from when the Shelly is given the key", lastState().keyCheck, "waiting")
release("BTHomeDevice.SetConfig", { code = -103, message = "Invalid key" })
restarted(staleAt100)
T.eq("and not once the Shelly refuses the key", lastState().keyCheck, "wrong")

giveOverStale()
keys:sync({}, {})
restarted(staleAt100)
T.eq("nor once the device is gone from the Shelly", lastState().keyCheck, "wrong")
keys:sync(keyConfig, { ["bthomedevice:240"] = staleAt100 })

giveOverStale()
restarted(keylessAt100)
T.eq("a Shelly that has no key after all has none to wait on", lastState().keyCheck, nil)
restarted(staleAt100)
T.eq("which ends the wait", lastState().keyCheck, "wrong")

settle(failsAt(120))
restarted(failsAt(120))
T.eq("a wrong key in place, with no wait, is wrong after a restart", lastState().keyCheck, "wrong")

settle(at(50, 1))
T.eq(
  "a status read with the rest of the Shelly is taken as it is, whatever time heard was held",
  keys.devices["bthomedevice:240"].heard,
  T0 + 50
)
answers["BTHomeDevice.SetConfig"], answers["BTHomeDevice.GetStatus"] = nil, nil
held = {}

T.section("what makes a key")
T.eq("32 hex digits, in lower case", Protocol.keyOf("00112233445566778899AABBCCDDEEFF"), SECRET)
T.eq("with spaces dropped", Protocol.keyOf(" 00112233 44556677\t8899aabb ccddeeff\n"), SECRET)
T.eq("not fewer", Protocol.keyOf("0011223344556677"), nil)
T.eq("not more", Protocol.keyOf(SECRET .. "00"), nil)
T.eq("not other characters", Protocol.keyOf("0011223344556677889g9aabbccddeeff"), nil)
T.eq("not six digits", Protocol.keyOf("123456"), nil)
T.eq("not nothing", Protocol.keyOf(""), nil)
T.eq("not another type", Protocol.keyOf(123), nil)

T.section("sends")
T.eq("every message goes through the traced send", wrapped, sends)

T.section("a device in the place of one removed from the Shelly")
-- The removed one's Shelly BLU stays in the project, bound to nothing.
local companionSetup = require("lib.companions")
-- It asks the controller over a socket, which the shim has only where LuaSocket is installed.
function RefreshNavs() end
local OLD, NEW = "7c:c6:b6:00:00:50", "7c:c6:b6:00:00:51"
local function hosting(addr)
  return { ["bthomedevice:250"] = { id = 250, addr = addr, name = "Landing" } }
end
--- Set a Shelly's BLU devices up as the driver does, each Shelly BLU added taking the address of its connection.
--- @return table|nil result
local function setUp(blu, addr)
  local result
  companionSetup:setup(blu:needs()):next(function(r)
    result = r
  end)
  for _ = 1, 5 do
    ShimAnswerAdds()
    ShimFireTimers()
  end
  local connection = bindings:getDynamicBinding(Blu.NAMESPACE, addr)
  local id = connection and next(C4:GetBoundConsumerDevices(A, connection.bindingId) or {})
  return result, connection and connection.bindingId, id
end
ShimSetDevices({})
ShimSetDriverFiles({ Protocol.FILE })
local landing = Blu:new(call)
landing:sync(hosting(OLD), {})
local _, oldBinding, oldBlu = setUp(landing, OLD)
T.truthy("the first one has its Shelly BLU", oldBlu)
local devices = {
  [oldBlu] = {
    deviceName = "Landing",
    driverFileName = Protocol.FILE,
    variables = { ["1001"] = { name = Protocol.ADDRESS_VARIABLE, value = OLD } },
  },
}
ShimSetDevices(devices)
landing:sync({}, {})
landing:sync(hosting(NEW), {})
local result, newBinding, newBlu = setUp(landing, NEW)
T.neq("gets a connection of its own", newBinding, oldBinding)
T.eq("and a Shelly BLU of its own added", Select(result, "added"), 1)
T.truthy("not the removed one's", newBlu and newBlu ~= oldBlu)
devices[newBlu or 0] = {
  deviceName = "Landing",
  driverFileName = Protocol.FILE,
  variables = { ["1001"] = { name = Protocol.ADDRESS_VARIABLE, value = NEW } },
}
local both = hosting(NEW)
both["bthomedevice:251"] = { id = 251, addr = OLD, name = "Landing" }
landing:sync(both, {})
local back = bindings:getDynamicBinding(Blu.NAMESPACE, OLD)
T.eq("the removed one, added again, has the connection it had", Select(back, "bindingId"), oldBinding)
T.eq("with its Shelly BLU on it", back and next(C4:GetBoundConsumerDevices(A, back.bindingId) or {}), oldBlu)

T.section("a Shelly BLU that is another device's, refused twice")
local refusal = { addr = NEW, had = "7c:c6:b6:00:00:59", device = 9300 }
printed = {}
T.eq("the first time has the device set up again", landing:refused(refusal), NEW)
T.eq("the second doesn't", landing:refused(refusal), nil)
local remedy = false
for _, line in ipairs(printed) do
  remedy = remedy or line:find("then run Set Up Connected Devices", 1, true) ~= nil
end
T.truthy("and what to do about it shows with Log Mode Off", remedy)

print = realPrint
T.finish()
