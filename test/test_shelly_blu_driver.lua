-- Tests for drivers/shelly_blu/driver.lua: one BLU device reported by several Shelly drivers. Its address from the
-- Shelly driver bound to it; a press heard by two Shellys acted on once; the last Shelly to hear it; offline once no
-- Shelly has it; a restart; and BLU Key, the key of a device that encrypts its reports, given to each Shelly that has
-- the device.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_blu_driver.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local S = require("shelly_fixtures")

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly_blu/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)

local now = 1000000
ShimSetClock(function()
  return now
end)
-- The time by the controller's clock.
local T0 = 1797000000
local wall, realTime = T0, os.time
os.time = function(t)
  return t and realTime(t) or wall
end

local proxied = {}
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params or {} }
end
local function sentTo(id)
  local out = {}
  for _, p in ipairs(proxied) do
    if p.id == id then
      out[#out + 1] = p.command
    end
  end
  return table.concat(out, ",")
end
local devices = {}
function C4:SendToDevice(id, command, params, _, logCommand)
  devices[#devices + 1] =
    { to = id, command = command, body = DeserializeSafe(params.body), raw = params.body, logCommand = logCommand }
end
local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end
local shown = {}
-- Signal the property ever showed without its unit: the Signal variable writing over it.
local signalBare = false
function C4:UpdateProperty(name, value)
  if name == "Signal" and value ~= "" and not tostring(value):find("dBm", 1, true) then
    signalBare = true
  end
  shown[name] = value
  Properties[name] = value
end

local driver = S.driver("shelly_blu")
local bindings = require("lib.bindings")
local Protocol = require("shelly.blu_protocol")

local ME, HOST_A, HOST_B = C4:GetDeviceID(), 501, 502
local ADDR = "7c:c6:b6:00:00:01"
ShimSetDevices({
  [HOST_A] = { deviceName = "Hall Shelly", driverFileName = Protocol.HOST_FILE },
  [HOST_B] = { deviceName = "Garage Shelly", driverFileName = Protocol.HOST_FILE },
})

local function eventId(key)
  return Select(require("lib.events"):getEvents(), "blu", key, "eventId")
end
local function firedCount(key)
  local id, n = eventId(key), 0
  for _, each in ipairs(fired) do
    if each == id then
      n = n + 1
    end
  end
  return n
end

--- The driver ends and starts again.
--- @param how DriverStop
local function restart(how)
  driver.stop(how)
  bindings = require("lib.bindings")
  devices, proxied, shown = {}, {}, {}
  T.truthy("loads again", T.capture(driver.start))
end

local function from(host, command, body)
  body.addr = body.addr or ADDR
  body.host = host
  body.hostName = host == HOST_A and "Hall Shelly" or "Garage Shelly"
  ExecuteCommand(command, { body = SerializeSafe(body) })
end
local function state(host, over)
  local body = {
    rssi = -60,
    battery = 90,
    buttons = { 0 },
    readings = { { obj = 45, idx = 0, value = false }, { obj = 5, idx = 0, value = 120 } },
  }
  for k, v in pairs(over or {}) do
    body[k] = v
  end
  from(host, Protocol.STATE, body)
end
local function press(host, packet, event, idx)
  from(host, Protocol.EVENT, { event = event or "single_push", idx = idx or 0, packet = packet, rssi = -65 })
end

local ok, err = T.capture(driver.start)
T.truthy("loads and starts", ok, err)
T.truthy("says it isn't set up", (shown["Driver Status"] or ""):find("Not set up", 1, true))
T.eq("and asks the Shelly driver bound to it", sentTo(Protocol.CONSUMER_BINDING), Protocol.REFRESH)
state(HOST_A)
T.falsy("a report before it has an address is dropped", shown["Heard By"])

T.section("its address")
ReceivedFromProxy(Protocol.CONSUMER_BINDING, Protocol.ASSIGN, {
  body = SerializeSafe({ addr = ADDR:upper(), host = HOST_A, name = "Hall" }),
})
T.eq("shown", shown["Bluetooth Address"], ADDR)
T.eq("in Address, where the Shelly drivers look", Variables[Protocol.ADDRESS_VARIABLE], ADDR)
T.eq("offline until a Shelly reports it", shown["Driver Status"], "Offline: no Shelly has the device")
local asked = {}
for _, d in ipairs(devices) do
  if d.command == Protocol.ASK then
    asked[#asked + 1] = d.to .. "=" .. tostring(d.body.addr)
  end
end
table.sort(asked)
T.eq("asks every Shelly driver for it", table.concat(asked, ","), HOST_A .. "=" .. ADDR .. "," .. HOST_B .. "=" .. ADDR)

T.section("a Shelly's report")
proxied = {}
state(HOST_A)
T.eq("online", shown["Driver Status"], "Online")
T.eq("the Shelly that heard it", shown["Heard By"], "Hall Shelly (-60 dBm)")
T.eq("at its signal", shown["Signal"], "-60 dBm")
T.eq("Signal", Variables["Signal"], "-60")
T.falsy("which never writes over the Signal property", signalBare)
T.eq("Battery", Variables["Battery"], "90")
T.eq("Illuminance", Variables["Illuminance"], "120")
local button = bindings:getDynamicBinding("button", "0")
local window = bindings:getDynamicBinding("contact", "45:0")
T.eq("a button link", button and button.displayName, "Button")
T.eq("a Door/Window contact", window and window.displayName, "Door/Window")
T.eq("showing its state", window and sentTo(window.bindingId), "STATE_CLOSED")
T.truthy("Pressed", eventId("button:0:pressed"))
T.eq("a Door/Window Opened event", Select(ShimEvents(), eventId("sensor:45:0:opened"), "name"), "Door/Window Opened")
T.eq("and Door/Window Closed", Select(ShimEvents(), eventId("sensor:45:0:closed"), "name"), "Door/Window Closed")
T.eq(
  "a Door/Window Open variable, false while it is closed, for programming to test",
  Variables["Door/Window Open"],
  "0"
)
state(HOST_A, { readings = { { obj = 45, idx = 0, value = true } } })
T.eq("an open window opens its contact", sentTo(window.bindingId), "STATE_CLOSED,OPENED")
T.eq("and fires Door/Window Opened", firedCount("sensor:45:0:opened"), 1)
T.eq("with Door/Window Open true", Variables["Door/Window Open"], "1")
state(HOST_B, { readings = { { obj = 45, idx = 0, value = true } } })
T.eq("the same reading from another Shelly changes nothing", firedCount("sensor:45:0:opened"), 1)

T.section("a reading older than the one shown")
wall = T0 + 200
local function doorAt(open, at)
  return { { obj = 45, idx = 0, value = open, at = at } }
end
state(HOST_A, { readings = doorAt(true, T0 + 100), heard = T0 + 100 })
devices = {}
state(HOST_B, { readings = doorAt(false, T0), heard = T0 + 90 })
T.eq("from another Shelly, isn't shown", Variables["Door/Window Open"], "1")
T.eq("nor asked about, when that Shelly heard nothing since", #devices, 0)
state(HOST_B, { readings = doorAt(false, T0), heard = T0 + 160 })
local ask = devices[1]
T.eq("one that heard the device since is asked", ask and (ask.to .. " " .. ask.command), HOST_B .. " " .. Protocol.ASK)
T.eq("to read its Shelly again", Select(ask, "body", "read"), true)
T.eq("for this device", Select(ask, "body", "addr"), ADDR)
state(HOST_B, { readings = doorAt(false, T0), heard = T0 + 160 })
T.eq("once", #devices, 1)
T.eq("and no other", firedCount("sensor:45:0:closed"), 0)
state(HOST_B, { readings = doorAt(false, T0 + 160), heard = T0 + 160 })
T.eq("and what it then says counts", firedCount("sensor:45:0:closed"), 1)

T.section("a press heard by two Shellys")
proxied = {}
fired = {}
press(HOST_A, 8)
press(HOST_B, 8)
T.eq("fires once", firedCount("button:0:pressed"), 1)
T.eq("taps its link once", sentTo(button.bindingId), "DO_PUSH,DO_CLICK")
now = now + 200
press(HOST_A, 9)
now = now + 200
press(HOST_B, nil)
T.eq("from a Shelly that names no packet, once within the window", firedCount("button:0:pressed"), 2)
now = now + 5000
press(HOST_B, 9)
T.eq("a packet already acted on, even late", firedCount("button:0:pressed"), 2)
press(HOST_A, nil)
press(HOST_A, nil)
T.eq("presses from one Shelly are each acted on", firedCount("button:0:pressed"), 4)
now = now + 5000
press(HOST_A, 10, "long_push")
press(HOST_B, 10, "single_push")
T.eq("another kind of press is its own", firedCount("button:0:long") .. firedCount("button:0:pressed"), "15")
now = now + 5000
from(HOST_A, Protocol.EVENT, { event = "rotate_left", idx = 0, packet = 11 })
T.eq("a turn adds its event and fires it", firedCount("button:0:left"), 1)

T.section("the Shellys that hear it")
state(HOST_B, { rssi = -80 })
T.eq("listed strongest first", shown["Heard By"], "Hall Shelly (-65 dBm), Garage Shelly (-80 dBm)")
T.eq("with its signal", shown["Signal"], "-80 dBm")
T.eq("Signal too", Variables["Signal"], "-80")
press(HOST_A, 12)
T.eq("a press heard counts", shown["Signal"], "-65 dBm")

T.section("battery")
fired = {}
state(HOST_A, { battery = 18 })
T.eq("Battery Low fires as it falls", firedCount("batterylow"), 1)
state(HOST_A, { battery = 22 })
state(HOST_A, { battery = 19 })
T.eq("once until it recovers", firedCount("batterylow"), 1)

T.section("a Shelly removed")
from(HOST_A, Protocol.GONE, {})
T.eq("online while another has it", shown["Driver Status"], "Online")
T.eq("which is all it is heard by", shown["Heard By"], "Garage Shelly (-80 dBm)")
T.eq("and whose signal shows", shown["Signal"], "-80 dBm")
T.eq("in Signal too", Variables["Signal"], "-80")
from(HOST_B, Protocol.GONE, {})
T.eq("offline once none has it", shown["Driver Status"], "Offline: no Shelly has the device")
T.eq("heard by none", shown["Heard By"], "")
from(HOST_B, Protocol.STATE, { addr = "7c:c6:b6:00:00:09", rssi = -50 })
T.eq("another device's report is not this one's", shown["Driver Status"], "Offline: no Shelly has the device")
state(HOST_B)
T.eq("back when one reports it", shown["Driver Status"], "Online")

C4:Bind(ME, window.bindingId, 700, 1, "CONTACT_SENSOR")
for _, how in ipairs(S.STOPS) do
  T.section("a driver " .. how)
  local saved = window.bindingId
  local had = S.declared()
  T.truthy(
    "with a contact, an event and a variable to keep",
    had.connections[saved] and next(had.events) and next(had.variables)
  )
  restart(how)
  T.eq("Director has the driver's connections, events and variables as before", S.declared(), had)
  T.eq("keeps its address", Properties["Bluetooth Address"], ADDR)
  T.eq("and ADDRESS", Variables[Protocol.ADDRESS_VARIABLE], ADDR)
  T.eq("offline until a Shelly reports", shown["Driver Status"], "Offline: no Shelly has the device")
  T.eq("heard by none until one does", shown["Heard By"], "")
  T.eq("with no signal", shown["Signal"], "")
  local asks = 0
  for _, d in ipairs(devices) do
    asks = asks + (d.command == Protocol.ASK and 1 or 0)
  end
  T.eq("asks the Shelly drivers", asks, 2)
  T.eq("a saved contact answers its bind", type(OBC[saved]), "function")
  -- Only Director's own start tells the driver of the connections it has.
  if OBC[saved] and how == "update" then
    T.eq("which no update makes", sentTo(saved), "")
    OBC[saved](saved, "CONTACT_SENSOR", true)
  end
  T.eq("with the state it had", sentTo(saved), "STATE_CLOSED")
  T.truthy("its events are back", eventId("button:0:pressed"))
  state(HOST_A)
  T.eq("online at the first report", shown["Driver Status"], "Online")
end

T.section("two quick presses heard by different Shellys")
fired = {}
now = now + 5000
press(HOST_A, 20)
now = now + 200
press(HOST_B, 21)
T.eq("each with its own packet, both act", firedCount("button:0:pressed"), 2)

T.section("bound to another device's connection")
local unbound = {}
local realUnbind = C4.Unbind
function C4:Unbind(consumer, binding)
  unbound[#unbound + 1] = consumer .. ":" .. binding
  return realUnbind(self, consumer, binding)
end
devices = {}
ReceivedFromProxy(Protocol.CONSUMER_BINDING, Protocol.ASSIGN, {
  body = SerializeSafe({ addr = "7C:C6:B6:00:00:02", host = HOST_B, name = "Porch" }),
})
T.eq("keeps its own address", Properties["Bluetooth Address"], ADDR)
T.eq("and ADDRESS", Variables[Protocol.ADDRESS_VARIABLE], ADDR)
T.eq("lets the connection go", table.concat(unbound, ","), ME .. ":" .. Protocol.CONSUMER_BINDING)
local refusal = devices[1]
T.eq(
  "and tells that Shelly driver",
  refusal and (refusal.to .. " " .. refusal.command),
  HOST_B .. " " .. Protocol.REFUSED
)
T.eq("which device it asked for", Select(refusal, "body", "addr"), "7c:c6:b6:00:00:02")
T.eq("which this one is", Select(refusal, "body", "had"), ADDR)
T.eq("and which Shelly BLU", Select(refusal, "body", "device"), ME)
C4.Unbind = realUnbind
state(HOST_A)
T.eq("still its device's", shown["Driver Status"], "Online")

local DUPLICATE = {
  deviceName = "Hall",
  driverFileName = Protocol.FILE,
  variables = { ["1001"] = { name = Protocol.ADDRESS_VARIABLE, value = ADDR } },
}
local HOSTS = {
  [HOST_A] = { deviceName = "Hall Shelly", driverFileName = Protocol.HOST_FILE },
  [HOST_B] = { deviceName = "Garage Shelly", driverFileName = Protocol.HOST_FILE },
}
local function withDuplicate(on)
  local all = { [HOST_A] = HOSTS[HOST_A], [HOST_B] = HOSTS[HOST_B] }
  all[10] = on and DUPLICATE or nil
  ShimSetDevices(all)
end

T.section("another Shelly BLU for the device added at the same time")
withDuplicate(true)
ShimFireTimers()
T.truthy("the minute's check finds it", (shown["Driver Status"] or ""):find("remove this one", 1, true))
fired = {}
press(HOST_A, 40)
T.eq("and it acts on nothing", firedCount("button:0:pressed"), 0)
withDuplicate(false)
devices = {}
now = now + 100
press(HOST_A, 41)
T.eq("once the other is removed, the next report acts", firedCount("button:0:pressed"), 1)
T.eq("Online again", shown["Driver Status"], "Online")
local reasked = 0
for _, d in ipairs(devices) do
  reasked = reasked + (d.command == Protocol.ASK and 1 or 0)
end
T.eq("and it asks the Shelly drivers for the device", reasked, 2)
withDuplicate(true)
now = now + 6000
press(HOST_A, 42)
T.eq("a report finds one too, without waiting for the minute", firedCount("button:0:pressed"), 1)
T.truthy("and says so", (shown["Driver Status"] or ""):find("remove this one", 1, true))
withDuplicate(false)
now = now + 100
press(HOST_A, 43)

T.section("a second Shelly BLU with the same address")
ShimSetDevices({
  [HOST_A] = { deviceName = "Hall Shelly", driverFileName = Protocol.HOST_FILE },
  [10] = {
    deviceName = "Hall",
    driverFileName = Protocol.FILE,
    variables = { ["1001"] = { name = Protocol.ADDRESS_VARIABLE, value = ADDR } },
  },
})
restart("restart")
T.truthy("says to remove it", (shown["Driver Status"] or ""):find("remove this one", 1, true))
fired = {}
press(HOST_A, 99)
T.eq("and acts on nothing", firedCount("button:0:pressed"), 0)
ShimSetDevices({ [HOST_A] = { deviceName = "Hall Shelly", driverFileName = Protocol.HOST_FILE } })
now = now + 100
press(HOST_A, 100)
T.eq("the first removed, it takes over", firedCount("button:0:pressed"), 1)
T.eq("and is Online", shown["Driver Status"], "Online")

T.section("add to Shellys in range")
ShimSetDevices(HOSTS)
devices = {}
local function pick(action)
  Properties["Device Specific Actions"] = action
  OnPropertyChanged("Device Specific Actions")
end
pick("Add to Shellys in Range")
local spreads = {}
for _, d in ipairs(devices) do
  if d.command == Protocol.SPREAD then
    spreads[#spreads + 1] = d.to .. "=" .. tostring(d.body.addr) .. ">" .. tostring(d.body.device)
  end
end
table.sort(spreads)
T.eq(
  "asks every Shelly driver to add the device",
  table.concat(spreads, ","),
  HOST_A .. "=" .. ADDR .. ">" .. ME .. "," .. HOST_B .. "=" .. ADDR .. ">" .. ME
)
T.eq("the list goes back to (Select)", shown["Device Specific Actions"], "(Select)")
T.eq("says they look", shown["Driver Status"], "Looking for the device on every Shelly")
devices = {}
pick("Add to Shellys in Range")
T.eq("not again while they look", #devices, 0)
from(HOST_A, Protocol.SPREAD_RESULT, { result = "has" })
T.eq("still looking until each answers", shown["Driver Status"], "Looking for the device on every Shelly")
from(HOST_A, Protocol.SPREAD_RESULT, { addr = "7c:c6:b6:00:00:09", result = "added" })
from(HOST_B, Protocol.SPREAD_RESULT, { result = "added" })
T.eq("done once every Shelly answers", shown["Driver Status"], "Online")
pick("Add to Shellys in Range")
from(HOST_A, Protocol.SPREAD_RESULT, { result = "not heard" })
ShimFireTimers("ShellyBluSpread")
T.eq("or when the wait is up", shown["Driver Status"], "Online")

T.section("BLU Key")
-- Made up: no device has this key.
local SECRET = "00112233445566778899aabbccddeeff"
local NEEDS = "Encrypted: enter the device's key in BLU Key"
local WAITING = "Key entered: waiting for the device's next report"
local WRONG = "Wrong key: BLU Key doesn't match the device"
local UNSURE = "Key entered: press the device; if this stays, the key is still wrong"
local REFUSED = "BLU Key must be 32 hex characters"
local printed = {}
local realPrint = print
print = function(...)
  local parts = {}
  for i = 1, select("#", ...) do
    parts[i] = tostring((select(i, ...)))
  end
  printed[#printed + 1] = table.concat(parts, " ")
end
local function logged(text)
  for _, line in ipairs(printed) do
    if line:lower():find(text:lower(), 1, true) then
      return true
    end
  end
  return false
end
local function keysSent()
  local out, to = {}, {}
  for _, d in ipairs(devices) do
    if d.command == Protocol.KEY then
      out[#out + 1] = d
      to[#to + 1] = tostring(d.to)
    end
  end
  table.sort(to)
  return out, table.concat(to, ",")
end
local function typeKey(text)
  Properties["BLU Key"] = text
  OnPropertyChanged("BLU Key")
end
T.truthy(
  "is a password property, which Composer hides",
  xml:find(
    "<name>BLU Key</name>%s*<type>STRING</type>%s*<default/>%s*<description>[^<]*</description>%s*<password>true</password>"
  )
)
ShimSetDevices(HOSTS)
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"
restart("restart")
wall = T0 + 300
state(HOST_B, { battery = 77, keyed = false, unreadable = false, heard = T0 + 290 })
T.eq("a device every Shelly reads needs none", shown["Driver Status"], "Online")
devices = {}
state(HOST_A, {
  battery = 50,
  keyed = false,
  unreadable = true,
  heard = 100,
  readings = { { obj = 5, idx = 0, value = 999 } },
})
T.eq("a Shelly that can't read the device, with no key typed, asks for it", shown["Driver Status"], NEEDS)
T.eq("what that Shelly says of the battery isn't shown as new", Variables["Battery"], "77")
T.eq("nor its readings", Variables["Illuminance"], "120")
T.eq("it is still heard by that Shelly", shown["Heard By"], "Garage Shelly (-60 dBm), Hall Shelly (-60 dBm)")
T.eq("with no key held, none is sent", #keysSent(), 0)

typeKey("123456")
T.eq("one that isn't 32 hex characters is not taken", shown["BLU Key"], "")
T.eq("and Driver Status says why", shown["Driver Status"], REFUSED)
T.eq("and none is sent", #keysSent(), 0)
state(HOST_A, { keyed = false, unreadable = true, heard = 100 })
T.eq("which a later report doesn't write over", shown["Driver Status"], REFUSED)
typeKey(SECRET:sub(1, 31) .. "g")
T.eq("nor is one with another character", shown["BLU Key"], "")
shown["BLU Key"] = nil
typeKey("")
T.eq("an empty one is no key, and no mistake", shown["BLU Key"], nil)
T.eq("so the key is asked for again", shown["Driver Status"], NEEDS)
T.eq("with none held, there is none to forget", #keysSent(), 0)

printed = {}
typeKey(" 00112233 44556677 8899AABB CCDDEEFF ")
local sent, sentTo = keysSent()
T.eq("a key goes to every Shelly driver", sentTo, HOST_A .. "," .. HOST_B)
T.eq("for this device", Select(sent, 1, "body", "addr"), ADDR)
T.eq("from this Shelly BLU", Select(sent, 1, "body", "device"), ME)
T.eq("as 32 lowercase hex digits, spaces dropped", Select(sent, 1, "body", "key"), SECRET)
T.eq("kept out of the controller's log", Select(sent, 1, "logCommand"), false)
T.eq("the property keeps it", shown["BLU Key"], nil)
T.eq("until the Shelly hears the device again, it waits", shown["Driver Status"], WAITING)
T.falsy("the key is never logged, at the fullest log level", logged(SECRET))
T.falsy("nor the message that carries it", sent[1] and logged(sent[1].raw))
T.falsy("nor what was typed", logged("8899AABB"))
T.truthy("the send is traced without it", logged("C4:SendToDevice(" .. HOST_A .. ", " .. Protocol.KEY))

devices = {}
state(HOST_B, { keyed = true, unreadable = false, heard = 91, keyCheck = "fits" })
state(HOST_A, { keyed = false, unreadable = true, heard = 100, keyCheck = "waiting" })
T.eq("a Shelly given the key isn't given it again while it hasn't heard the device", #keysSent(), 0)
state(HOST_A, { keyed = true, unreadable = true, heard = 100, keyCheck = "waiting" })
T.eq("one that took it is waited on until its driver says whether it fits", shown["Driver Status"], WAITING)
state(HOST_A, { keyed = true, unreadable = true, heard = 101, keyCheck = "wrong" })
T.eq("one whose driver says the key doesn't fit has the wrong key", shown["Driver Status"], WRONG)
state(HOST_A, { keyed = true, unreadable = true, heard = 102, keyCheck = "wrong" })
T.eq("and isn't given the same key again", #keysSent(), 0)

typeKey("not a key")
T.eq("a mistake leaves the key held in the property", shown["BLU Key"], SECRET)
T.eq("says so", shown["Driver Status"], REFUSED)
T.eq("and tells no Shelly to forget the key it has", #keysSent(), 0)
state(HOST_A, { keyed = true, unreadable = true, heard = 104, keyCheck = "wrong" })
T.eq("through later reports", shown["Driver Status"], REFUSED)
typeKey(SECRET)
sent, sentTo = keysSent()
T.eq("the same key typed again goes to every Shelly driver again", sentTo, HOST_A .. "," .. HOST_B)
T.eq("as the key it is", Select(sent, 1, "body", "key"), SECRET)
T.eq("and is waited on anew, before any Shelly driver says so", shown["Driver Status"], WAITING)

devices = {}
local OTHER = "ffeeddccbbaa99887766554433221100"
typeKey(OTHER)
sent, sentTo = keysSent()
T.eq("another key goes to every Shelly driver", sentTo, HOST_A .. "," .. HOST_B)
T.eq("and is waited on anew", shown["Driver Status"], WAITING)
state(HOST_A, { keyed = true, unreadable = true, heard = 104, keyCheck = "waiting" })
T.eq("while a Shelly still shows the report it couldn't read", shown["Driver Status"], WAITING)
state(HOST_B, { keyed = true, unreadable = false, heard = 92, keyCheck = "fits" })
T.eq("and while another has yet to say", shown["Driver Status"], WAITING)
wall = T0 + 400
state(HOST_A, { battery = 50, keyed = true, unreadable = false, heard = T0 + 400, keyCheck = "fits" })
T.eq("once each Shelly's driver says the key fits, it is Online", shown["Driver Status"], "Online")
T.eq("and its battery shows", Variables["Battery"], "50")

devices = {}
state(HOST_A, { keyed = false, unreadable = true, heard = 106 })
sent, sentTo = keysSent()
T.eq("a Shelly that lost the key is given it", sentTo, tostring(HOST_A))
T.eq("the key held", Select(sent, 1, "body", "key"), OTHER)
state(HOST_A, { keyed = false, unreadable = true, heard = 106 })
T.eq("once, while it hasn't heard the device since", #keysSent(), 1)
state(HOST_A, { keyed = false, unreadable = true })
T.eq("nor when it doesn't say when it heard it", #keysSent(), 1)
state(HOST_A, { keyed = false, unreadable = true, heard = 107 })
T.eq("one whose Shelly didn't take it is given it again when it hears the device", #keysSent(), 2)
state(HOST_A, { keyed = false, unreadable = true, heard = 108 })
state(HOST_A, { keyed = false, unreadable = true, heard = 109 })
T.eq("three times more in all", #keysSent(), 4)
state(HOST_A, { keyed = false, unreadable = true, heard = 110 })
state(HOST_A, { keyed = false, unreadable = true, heard = 111 })
T.eq("and no more, however often it says so", #keysSent(), 4)
T.eq("while it is waited on", shown["Driver Status"], WAITING)
T.falsy("still never logged", logged(OTHER) or logged(sent[1].raw))
state(HOST_A, { keyed = true, unreadable = false, heard = 112, keyCheck = "fits" })
state(HOST_A, { keyed = false, unreadable = true, heard = 113 })
T.eq("one that had the key and lost it since is given it afresh", #keysSent(), 5)
state(HOST_A, { keyed = true, unreadable = false, heard = 114, keyCheck = "fits" })

devices = {}
state(HOST_B, { unreadable = true, heard = 200 })
sent, sentTo = keysSent()
T.eq("a Shelly that can't read the device and doesn't say whether it has a key is given it", sentTo, tostring(HOST_B))
T.eq("and waited on", shown["Driver Status"], WAITING)
state(HOST_B, { unreadable = true, heard = 200 })
T.eq("once, while it hasn't heard the device since", #keysSent(), 1)
state(HOST_B, { keyed = true, unreadable = true, heard = 201 })
T.eq("one with a key whose driver doesn't say whether it fits is waited on", shown["Driver Status"], WAITING)
T.eq("and isn't given the key again", #keysSent(), 1)
state(HOST_B, { keyed = true, unreadable = false, heard = 202, keyCheck = "fits" })
T.eq("Online once it reads it", shown["Driver Status"], "Online")

-- As a 2PM Gen4 showed when one character of a working key was changed.
devices = {}
typeKey(SECRET)
state(HOST_B, { keyed = true, unreadable = false, heard = 202, keyCheck = "fits" })
state(HOST_A, { keyed = true, unreadable = false, heard = 114, keyCheck = "waiting" })
T.eq(
  "a Shelly given another key is waited on, though it read the device with the one before",
  shown["Driver Status"],
  WAITING
)
state(HOST_A, { keyed = true, unreadable = true, heard = 115, keyCheck = "wrong" })
T.eq("until its driver says the key doesn't fit", shown["Driver Status"], WRONG)
state(HOST_A, { keyed = true, unreadable = true, heard = 115, keyCheck = "wrong" })
sent, sentTo = keysSent()
T.eq("with the key given only when it was typed", sentTo, HOST_A .. "," .. HOST_B)
typeKey(OTHER)
T.eq("the right key typed again is waited on", shown["Driver Status"], WAITING)
state(HOST_B, { keyed = true, unreadable = false, heard = 202, keyCheck = "fits" })
state(HOST_A, { keyed = true, unreadable = true, heard = 115, keyCheck = "waiting" })
T.eq("while its Shelly still shows the report it couldn't read", shown["Driver Status"], WAITING)
state(HOST_A, { battery = 50, keyed = true, unreadable = false, heard = 116, keyCheck = "fits" })
T.eq("and is Online once its driver says the key fits", shown["Driver Status"], "Online")

-- As a 2PM Gen4 paired with the device showed: it says it has no key, with one given or not.
devices = {}
typeKey(SECRET)
state(HOST_A, { keyed = false, unreadable = false, heard = 116, keyCheck = "waiting" })
T.eq("a paired Shelly given a key is waited on", shown["Driver Status"], WAITING)
state(HOST_A, { keyed = false, unreadable = true, heard = 117, keyCheck = "wrong", misfit = true })
T.eq("until its driver says the key doesn't fit", shown["Driver Status"], WRONG)
sent, sentTo = keysSent()
T.eq("and isn't given it again, which would start the wait over", sentTo, HOST_A .. "," .. HOST_B)
typeKey(OTHER)
T.eq("a key typed over a wrong one may be wrong too, which the Shelly won't say", shown["Driver Status"], UNSURE)
state(HOST_A, { keyed = false, unreadable = true, heard = 117, keyCheck = "waiting", misfit = true })
T.eq("for as long as the Shelly has read no report with it", shown["Driver Status"], UNSURE)
state(HOST_B, { keyed = true, unreadable = false, heard = 202, keyCheck = "fits" })
state(HOST_A, { battery = 50, keyed = false, unreadable = false, heard = 118, keyCheck = "fits" })
state(HOST_A, { battery = 50, keyed = false, unreadable = false, heard = 118 })
T.eq("the right key typed again puts it Online", shown["Driver Status"], "Online")

T.section("BLU Key and a Shelly that missed it")
devices = {}
typeKey(SECRET)
local firstId = Select(keysSent(), 1, "body", "keyId")
T.truthy("each key typed is sent with an id", firstId)
T.falsy("that says nothing of the key", SECRET:find(firstId, 1, true))
state(HOST_A, { keyed = false, unreadable = true, heard = 120, keyCheck = "wrong", misfit = true, keyId = firstId })
devices = {}
typeKey(OTHER)
local secondId = Select(keysSent(), 1, "body", "keyId")
T.truthy("another key has another id", secondId and secondId ~= firstId)
-- It couldn't be reached when the key was typed, and comes back with the one before.
ExecuteCommand(Protocol.GONE, { body = SerializeSafe({ addr = ADDR, host = HOST_A, hostName = "Hall Shelly" }) })
devices = {}
local missed = { keyed = false, unreadable = true, heard = 120, keyCheck = "wrong", misfit = true, keyId = firstId }
state(HOST_A, missed)
sent, sentTo = keysSent()
T.eq("a Shelly back with the wrong key from before is given the one held", sentTo, tostring(HOST_A))
T.eq("as the key it is", Select(sent, 1, "body", "key"), OTHER)
T.eq("under the same id", Select(sent, 1, "body", "keyId"), secondId)
state(HOST_A, missed)
T.eq("once", #keysSent(), 1)
state(HOST_A, { keyed = false, unreadable = true, heard = 121, keyCheck = "wrong", misfit = true, keyId = secondId })
T.eq("and not once it has tried that one", #keysSent(), 1)
T.eq("which is then wrong", shown["Driver Status"], WRONG)

-- A Shelly says nothing of a second wrong key, so its driver still waits on that one when it comes back.
typeKey(SECRET)
local silentId = Select(keysSent(), #keysSent(), "body", "keyId")
ExecuteCommand(Protocol.GONE, { body = SerializeSafe({ addr = ADDR, host = HOST_A, hostName = "Hall Shelly" }) })
typeKey(OTHER)
local heldId = Select(keysSent(), #keysSent(), "body", "keyId")
devices = {}
local silent = { keyed = true, unreadable = true, heard = 121, keyCheck = "waiting", misfit = true, keyId = silentId }
state(HOST_A, silent)
sent, sentTo = keysSent()
T.eq("a Shelly back still waiting on an earlier key is given the one held", sentTo, tostring(HOST_A))
T.eq("as the key it is", Select(sent, 1, "body", "key"), OTHER)
state(HOST_A, silent)
T.eq("once", #keysSent(), 1)
silent.keyId = heldId
state(HOST_A, silent)
T.eq("and not while it waits on that one", #keysSent(), 1)
devices = {}
typeKey(SECRET)
local lastId = Select(keysSent(), 1, "body", "keyId")
devices = {}
state(HOST_A, silent)
T.eq("nor is one just given a key, whose driver is yet to say it took it", #keysSent(), 0)
typeKey(OTHER)
secondId = Select(keysSent(), 1, "body", "keyId")
T.truthy("each has its own id", lastId and lastId ~= secondId)
state(HOST_A, { keyed = false, unreadable = true, heard = 121, keyCheck = "wrong", misfit = true, keyId = secondId })
restart("restart")
state(HOST_A, { keyed = true, unreadable = true, heard = 121, keyCheck = "wrong", misfit = true, keyId = secondId })
T.eq("nor after a restart, which keeps the id", #keysSent(), 0)
state(HOST_B, { keyed = true, unreadable = true, heard = 203, keyCheck = "wrong", misfit = true, keyId = "" })
sent, sentTo = keysSent()
T.eq("a Shelly whose key isn't known to be the one held is given it", sentTo, tostring(HOST_B))

T.section("BLU Key held since before keys had ids")
local Device = require("shelly.blu_device")
local held = Device:new(function() end, function() end)
held:setKey(OTHER)
held.hosts = { [HOST_A] = {}, [HOST_B] = {} }
held:_keyed(HOST_B, { keyed = true, unreadable = false, heard = 1, keyCheck = "fits", keyId = "" })
held:_keyed(HOST_A, { keyed = true, unreadable = true, heard = 1, keyCheck = "waiting", misfit = true, keyId = "" })
T.eq("a Shelly that reads the device with it says it is right", held:keyNeed(), "waiting")

T.section("BLU Key right on one Shelly while another hasn't heard the device")
typeKey(OTHER)
local id = Select(devices, #devices, "body", "keyId")
state(HOST_A, { keyed = true, unreadable = true, heard = 121, keyCheck = "waiting", misfit = true, keyId = id })
T.eq("the key may be wrong until a Shelly reads the device with it", shown["Driver Status"], UNSURE)
state(HOST_B, { keyed = false, unreadable = false, heard = 204, keyCheck = "fits", keyId = id })
T.eq("then it is only waited on", shown["Driver Status"], WAITING)
state(HOST_B, { keyed = false, unreadable = false, heard = 205, keyId = id })
T.eq("later too, when that Shelly, being paired, says no more of the key", shown["Driver Status"], WAITING)
state(HOST_A, { keyed = true, unreadable = false, heard = 122, keyCheck = "fits", keyId = id })
T.eq("and Online once both read it", shown["Driver Status"], "Online")

T.section("BLU Key on a duplicate")
devices = {}
withDuplicate(true)
ShimFireTimers()
T.truthy("another Shelly BLU has the device", (shown["Driver Status"] or ""):find("remove this one", 1, true))
typeKey(SECRET)
T.eq("a key typed on the duplicate goes to no Shelly", #keysSent(), 0)
typeKey("")
T.eq("nor does it have any forget the key", #keysSent(), 0)
withDuplicate(false)
ShimFireTimers()
typeKey(OTHER)
devices = {}
state(HOST_A, { keyed = true, unreadable = false, heard = 117, keyCheck = "fits" })
state(HOST_B, { keyed = true, unreadable = false, heard = 203, keyCheck = "fits" })

for _, how in ipairs(S.STOPS) do
  T.section("BLU Key after a driver " .. how)
  restart(how)
  T.eq("the key is kept, and not sent to every Shelly again", #keysSent(), 0)
  state(HOST_A, { keyed = true, unreadable = true, heard = 117, keyCheck = "wrong" })
  T.eq("a Shelly with a key that doesn't fit shows so at once", shown["Driver Status"], WRONG)
  T.eq("and isn't given the key again: it says no more of the device until it has another", #keysSent(), 0)
  state(HOST_A, { keyed = true, unreadable = false, heard = 118, keyCheck = "fits" })
  T.eq("a Shelly that has it is given nothing", #keysSent(), 0)
  state(HOST_B, { keyed = false, unreadable = true, heard = 204 })
  sent, sentTo = keysSent()
  T.eq("one that lacks it is given it when it reports the device", sentTo, tostring(HOST_B))
  T.eq("the key typed before", Select(sent, 1, "body", "key"), OTHER)
  T.eq("and is waited on", shown["Driver Status"], WAITING)
end

T.section("BLU Key and a Shelly that reads the device without one")
restart("restart")
-- A Shelly paired with the device says it has no key and reads every report.
state(HOST_A, { keyed = false, unreadable = false, heard = 300 })
T.eq("a Shelly that has heard and read the device is given no key", #keysSent(), 0)
T.eq("and the device is online", shown["Driver Status"], "Online")
state(HOST_A, { keyed = false, unreadable = false, heard = 301 })
state(HOST_A, { keyed = false, unreadable = false, heard = 302 })
T.eq("nor at its later reports", #keysSent(), 0)
state(HOST_B, { keyed = false, unreadable = false })
sent, sentTo = keysSent()
T.eq("one that hasn't heard the device yet is given it ahead of the first report", sentTo, tostring(HOST_B))
devices = {}
state(HOST_A, { keyed = false, unreadable = true, heard = 303 })
sent, sentTo = keysSent()
T.eq("and one that reads it no longer is given it then", sentTo, tostring(HOST_A))
state(HOST_A, { keyed = true, unreadable = false, heard = 304, keyCheck = "fits" })
state(HOST_B, { keyed = false, unreadable = true, heard = 305 })

devices = {}
typeKey("")
sent, sentTo = keysSent()
T.eq("clearing the key tells every Shelly driver", sentTo, HOST_A .. "," .. HOST_B)
T.eq("to forget it", Select(sent, 1, "body", "key"), nil)
T.eq("and a Shelly that can't read the device has it asked for again", shown["Driver Status"], NEEDS)
from(HOST_B, Protocol.GONE, {})
T.eq("which stops once that Shelly no longer has the device", shown["Driver Status"], "Online")
T.falsy("no key was logged through any of it", logged(SECRET) or logged(OTHER))
print = realPrint

T.section("temperature, humidity and rotation")
local function climate(over)
  local at = { ["69:0"] = 21.5, ["69:1"] = 4.96, ["46:0"] = 44.44, ["63:0"] = -12.34 }
  for key, value in pairs(over or {}) do
    at[key] = value
  end
  local readings = {}
  for key, value in pairs(at) do
    local obj, idx = key:match("^(%d+):(%d+)$")
    readings[#readings + 1] = { obj = tonumber(obj), idx = tonumber(idx), value = value }
  end
  state(HOST_A, { readings = readings, keyed = false, heard = 400 })
end
local function measurement(key)
  return bindings:getDynamicBinding("measurement", key)
end
proxied = {}
climate()
T.eq("Temperature C, to 0.1", Variables["Temperature C"], "21.5")
T.eq("Temperature F, to 0.1", Variables["Temperature F"], "70.7")
T.eq("a second temperature is numbered", Variables["Temperature 2 C"], "5")
T.eq("Humidity, to 0.1", Variables["Humidity"], "44.4")
T.eq("Rotation, to 0.1", Variables["Rotation"], "-12.3")
local warm, cold, humid = measurement("69:0"), measurement("69:1"), measurement("46:0")
T.eq(
  "a TEMPERATURE_VALUE connection",
  warm and (warm.displayName .. " " .. warm.class),
  "Temperature TEMPERATURE_VALUE"
)
T.eq("and one for the second", cold and (cold.displayName .. " " .. cold.class), "Temperature 2 TEMPERATURE_VALUE")
T.eq("a HUMIDITY_VALUE connection", humid and (humid.displayName .. " " .. humid.class), "Humidity HUMIDITY_VALUE")
T.eq("none for rotation", measurement("63:0"), nil)
--- The params of each VALUE_CHANGED a connection was sent.
local function valuesTo(binding)
  local out = {}
  for _, p in ipairs(proxied) do
    if p.id == binding.bindingId and p.command == "VALUE_CHANGED" then
      out[#out + 1] = p.params
    end
  end
  return out
end
T.eq("a connection is told its reading once", #valuesTo(warm), 1)
T.eq("in Celsius", valuesTo(warm)[1].CELSIUS, 21.5)
T.eq("and Fahrenheit", valuesTo(warm)[1].FAHRENHEIT, 70.7)
T.eq("the second its own", valuesTo(cold)[1].CELSIUS, 5)
T.eq("humidity in percent", valuesTo(humid)[1].VALUE .. " " .. valuesTo(humid)[1].SCALE, "44.4 PERCENT")
climate({ ["69:0"] = 21.52 })
T.eq("the same to 0.1 isn't told again", #valuesTo(warm), 1)
climate({ ["69:0"] = 22 })
T.eq("a change is", Select(valuesTo(warm)[2], "CELSIUS"), 22)

T.section("a measurement asked for")
proxied = {}
now = now + 5000
OBC[warm.bindingId](warm.bindingId, warm.class, true)
T.eq("a bind is told the reading", #valuesTo(warm), 1)
ReceivedFromProxy(warm.bindingId, "GET_SENSOR_VALUE", {})
T.eq("an ask with the bind is answered by it", #valuesTo(warm), 1)
now = now + 1500
ReceivedFromProxy(warm.bindingId, "GET_SENSOR_VALUE", {})
T.eq("a later ask is answered", Select(valuesTo(warm)[2], "CELSIUS"), 22)

T.section("a device with several buttons")
local function buttonName(idx)
  return Select(bindings:getDynamicBinding("button", tostring(idx)), "displayName")
end
local function pressedName(idx)
  return Select(require("lib.events"):getEvents(), "blu", "button:" .. idx .. ":pressed", "name")
end
T.eq("one alone is Button", buttonName(0), "Button")
local firstLink, firstEvent = button.bindingId, eventId("button:0:pressed")
state(HOST_A, { buttons = { 0, 1, 2, 3 }, keyed = false, heard = 401 })
T.eq(
  "several are numbered",
  table.concat({ buttonName(0), buttonName(1), buttonName(2), buttonName(3) }, ","),
  "Button 1,Button 2,Button 3,Button 4"
)
T.eq("the first too, in its events", pressedName(0), "Button 1 Pressed")
T.eq("on the connection it had", Select(bindings:getDynamicBinding("button", "0"), "bindingId"), firstLink)
T.eq("and the same event, so its programming stays", eventId("button:0:pressed"), firstEvent)
fired, proxied = {}, {}
now = now + 5000
press(HOST_A, nil, nil, 1)
T.eq("a press fires its own button's event", pressedName(1), "Button 2 Pressed")
T.eq("once", firedCount("button:1:pressed"), 1)
T.eq("and no other's", firedCount("button:0:pressed"), 0)
local taps = {}
for _, p in ipairs(proxied) do
  taps[#taps + 1] = p.id .. " " .. p.command
end
local secondLink = Select(bindings:getDynamicBinding("button", "1"), "bindingId")
T.eq("on its own link", table.concat(taps, ","), secondLink .. " DO_PUSH," .. secondLink .. " DO_CLICK")

os.time = realTime
T.finish()
