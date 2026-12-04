-- Tests for drivers/shelly_blu/driver.lua: one BLU device reported by several Shelly drivers. Its address from the
-- Shelly driver bound to it; a press heard by two Shellys acted on once; the last Shelly to hear it; offline once no
-- Shelly has it; and a restart.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_blu_driver.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly_blu/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)

local now = 1000000
ShimSetClock(function()
  return now
end)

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
function C4:SendToDevice(id, command, params)
  devices[#devices + 1] = { to = id, command = command, body = DeserializeSafe(params.body) }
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

local bindings = require("lib.bindings")
local events = require("lib.events")
local Protocol = require("shelly.blu_protocol")

local ME, HOST_A, HOST_B = C4:GetDeviceID(), 501, 502
local ADDR = "7c:c6:b6:00:00:01"
ShimSetDevices({
  [HOST_A] = { deviceName = "Hall Shelly", driverFileName = Protocol.HOST_FILE },
  [HOST_B] = { deviceName = "Garage Shelly", driverFileName = Protocol.HOST_FILE },
})

local function eventId(key)
  return Select(events:getEvents(), "blu", key, "eventId")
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

local function start()
  return T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly_blu/driver.lua", "oss")
    OnDriverInit()
    ShimLateInit()
  end)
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
local function press(host, packet, event)
  from(host, Protocol.EVENT, { event = event or "single_push", idx = 0, packet = packet, rssi = -65 })
end

local ok, err = start()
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
T.eq("a window contact", window and window.displayName, "Window")
T.eq("showing its state", window and sentTo(window.bindingId), "STATE_CLOSED")
T.truthy("Pressed", eventId("button:0:pressed"))
T.truthy("Opened", eventId("sensor:45:0:opened"))
state(HOST_A, { readings = { { obj = 45, idx = 0, value = true } } })
T.eq("an open window opens its contact", sentTo(window.bindingId), "STATE_CLOSED,OPENED")
T.eq("and fires Opened", firedCount("sensor:45:0:opened"), 1)
state(HOST_B, { readings = { { obj = 45, idx = 0, value = true } } })
T.eq("the same reading from another Shelly changes nothing", firedCount("sensor:45:0:opened"), 1)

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

T.section("restart")
do
  local saved = window.bindingId
  OBC[saved] = nil
  ShimResetEvents()
  ShimRestartDirector()
  devices, proxied, shown = {}, {}, {}
  local restarted, restartErr = start()
  T.truthy("loads again", restarted, restartErr)
  T.eq("keeps its address", Properties["Bluetooth Address"], ADDR)
  T.eq("and ADDRESS", Variables[Protocol.ADDRESS_VARIABLE], ADDR)
  T.eq("offline until a Shelly reports", shown["Driver Status"], "Offline: no Shelly has the device")
  local asks = 0
  for _, d in ipairs(devices) do
    asks = asks + (d.command == Protocol.ASK and 1 or 0)
  end
  T.eq("asks the Shelly drivers", asks, 2)
  T.eq("a saved contact answers its bind", type(OBC[saved]), "function")
  if OBC[saved] then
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
ShimRestartDirector()
shown = {}
start()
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

T.finish()
