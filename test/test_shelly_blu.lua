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

-- What the Shelly answers, by method; a function gets the params, a table with code is an error.
local answers = {}
local calls = {}
local function call(method, params, secret)
  calls[#calls + 1] = { method = method, params = params, secret = secret }
  local answer = answers[method]
  if type(answer) == "function" then
    answer = answer(params)
  end
  if type(answer) == "table" and answer.code then
    return deferred.new():reject(answer)
  end
  return deferred.new():resolve(answer)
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
hostA:sync(config(), status())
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

T.section("a press")
told = {}
hostA:event({ component = "bthomedevice:200", id = 200, event = "single_push", idx = 0 })
local press = Select(toldTo(9000, Protocol.EVENT), 1, "body")
T.eq("goes to the Shelly BLU", Select(press, "event"), "single_push")
T.eq("with its button", Select(press, "idx"), 0)
T.eq("and the packet the Shelly last named", Select(press, "packet"), 8)
told = {}
hostA:event({ component = "bthomedevice:200", id = 200, event = "single_push", idx = 0 })
T.eq("a press with no new packet names none", Select(toldTo(9000, Protocol.EVENT), 1, "body", "packet"), nil)
told = {}
hostB:event({ component = "bthomedevice:205", id = 205, event = "single_push", idx = 0 })
T.eq("another Shelly's press goes to the same one", #toldTo(9000, Protocol.EVENT), 1)
T.eq("from that Shelly", Select(toldTo(9000, Protocol.EVENT), 1, "body", "host"), B)
local now = C4:GetTime()
ShimSetClock(function()
  return now
end)
hostA:changed("bthomedevice:200", { id = 200, packet_id = 20 })
now = now + 5000
told = {}
hostA:event({ component = "bthomedevice:200", id = 200, event = "single_push", idx = 0 })
T.eq("a packet from well before the press names none", Select(toldTo(9000, Protocol.EVENT), 1, "body", "packet"), nil)
told = {}
hostA:event({ component = "bthomedevice:200", id = 200, event = "single_push", idx = 0, packet_id = 33 })
T.eq("an event that names its packet sends that", Select(toldTo(9000, Protocol.EVENT), 1, "body", "packet"), 33)
hostA:sync(config(), status())
told = {}
hostA:event({ component = "bthomedevice:200", id = 200, event = "single_push", idx = 0 })
T.eq("a packet read at a sync names none", Select(toldTo(9000, Protocol.EVENT), 1, "body", "packet"), nil)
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
told = {}
local fewer = config()
fewer["bthomedevice:201"] = nil
hostA:sync(fewer, status())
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
T.eq("nothing until it's done", found, nil)
hostA:event({ component = "bthome", event = "discovery_done", device_count = 3 })
T.eq("then what the Shelly doesn't have yet", found and #found, 2)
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

calls = {}
local appAdded = Blu:new(call)
appAdded:sync({ ["bthomedevice:220"] = { id = 220, addr = "7c:c6:b6:00:00:21", name = "Hall Motion" } }, {})
T.eq("none for a device the driver didn't add", #callsOf("BTHome.AddSensor"), 0)
T.truthy("whose button is still taken", appAdded.devices["bthomedevice:220"].buttons[0])
T.truthy("the driver's adds are kept over a restart", Blu:new(call).added[MOTION])

T.section("removing")
answers["BTHome.DeleteDevice"] = JSON.null
local removed
sensors:remove(sensors.devices["bthomedevice:220"]):next(function()
  removed = true
end)
T.eq("by the device's id", callsOf("BTHome.DeleteDevice")[1].params.id, 220)
T.truthy("and done", removed)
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
keys:sync(keyConfig, { ["bthomedevice:240"] = { id = 240, rssi = -53, battery = 94, key = true } })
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
answers["BTHomeDevice.GetStatus"] = unread
keys:changed("bthomedevice:240", unread)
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
calls, told = {}, {}
answers["BTHomeDevice.SetConfig"] = { restart_required = false }
answers["BTHomeDevice.GetStatus"] = { id = 240, rssi = -50, battery = 93, key = false, last_updated_ts = 150 }
keys:changed("bthomedevice:240", { id = 240, rssi = -50, key = false, last_updated_ts = 150 })
calls, told = {}, {}
answers["BTHomeDevice.GetStatus"] = { id = 240, rssi = -50, battery = 93, key = true, last_updated_ts = 150 }
T.truthy("a Shelly that has the device takes it", keys:key({ addr = KEYED:upper(), key = SECRET:upper() }))
local set = callsOf("BTHomeDevice.SetConfig")[1]
T.eq("for that device", set and set.params.id, 240)
T.eq("as lowercase hex", set and set.params.config.key, SECRET)
T.eq("marked as a secret, for what sends it to keep out of its dump", set and set.secret, true)
T.eq("then reads the device again", #callsOf("BTHomeDevice.GetStatus"), 1)
T.eq("and tells its Shelly BLU it has a key", lastState() and lastState().keyed, true)
local logged = false
for _, line in ipairs(printed) do
  logged = logged or line:lower():find(SECRET, 1, true) ~= nil
end
T.truthy("at the fullest log level, where the take is logged", #printed > 0)
T.falsy("the key is never logged", logged)
calls = {}
T.truthy("no key has it forget the one it had", keys:key({ addr = KEYED }))
T.eq("sent as null", callsOf("BTHomeDevice.SetConfig")[1].params.config.key, require("shelly.rpc").NULL)
calls = {}
T.falsy("a Shelly without the device does nothing", keys:key({ addr = "7c:c6:b6:00:00:41", key = SECRET }))
T.falsy("nor does one given something that isn't a key", keys:key({ addr = KEYED, key = "0011" }))
T.eq("so the Shelly is asked nothing", #calls, 0)
answers["BTHomeDevice.SetConfig"] = { code = -103, message = "Invalid key" }
calls, told = {}, {}
keys:key({ addr = KEYED, key = SECRET })
T.eq("a key the Shelly refuses isn't followed by a read", #callsOf("BTHomeDevice.GetStatus"), 0)
T.eq("and tells nothing", #told, 0)
log:setLogMode("Off")
log:setLogLevel("3 - Info")

T.section("what makes a key")
T.eq("32 hex digits, in lower case", Protocol.keyOf("00112233445566778899AABBCCDDEEFF"), SECRET)
T.eq("with spaces dropped", Protocol.keyOf(" 00112233 44556677\t8899aabb ccddeeff\n"), SECRET)
T.eq("not fewer", Protocol.keyOf("0011223344556677"), nil)
T.eq("not more", Protocol.keyOf(SECRET .. "00"), nil)
T.eq("not other characters", Protocol.keyOf("0011223344556677889g9aabbccddeeff"), nil)
T.eq("not six digits", Protocol.keyOf("123456"), nil)
T.eq("not nothing", Protocol.keyOf(""), nil)
T.eq("not another type", Protocol.keyOf(123), nil)

print = realPrint
T.section("sends")
T.eq("every message goes through the traced send", wrapped, sends)

T.finish()
