-- Tests for drivers/shelly/driver.lua's BLU wiring: a connection and a Shelly BLU set up for each BLU device on sync,
-- what the Shelly hears sent to that Shelly BLU, BLU Device scanning, adding what the Shelly found and removing what
-- it has, a device's key taken from its Shelly BLU and kept out of the log, and the Shelly BLUs told when the driver
-- goes.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_blu.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local S = require("shelly_fixtures")
local JSON = require("JSON")

-- A fake WebSocket in place of the module, so the test can answer as the device.
local sockets = {}
local FakeSocket = {}
FakeSocket.__index = FakeSocket
function FakeSocket:SetEstablishedFunction(f)
  self.established = f
end
function FakeSocket:SetProcessMessageFunction(f)
  self.message = f
end
function FakeSocket:SetOfflineFunction(f)
  self.offline = f
end
function FakeSocket:SetClosedByRemoteFunction(f)
  self.closedByRemote = f
end
function FakeSocket:Start() end
function FakeSocket:Send(text)
  self.sent[#self.sent + 1] = JSON:decode(text)
  self.sent[#self.sent].text = text
  -- Whether the real module would print this frame: it prints each one it sends while this is on.
  self.sent[#self.sent].dumped = DEBUG_WEBSOCKET == true
end
function FakeSocket:delete(onComplete)
  self.deleted = true
  if onComplete then
    onComplete()
  end
end
function FakeSocket:reply(result)
  local last = self.sent[#self.sent]
  self.message(self, JSON:encode({ id = last.id, src = "dev", result = result }))
end
--- Answer the latest call of a method, wherever it sits among those waiting.
function FakeSocket:answer(method, result, err)
  for i = #self.sent, 1, -1 do
    local frame = self.sent[i]
    if frame.method == method and not frame.answered then
      frame.answered = true
      self.message(self, JSON:encode({ id = frame.id, src = "dev", result = result, error = err }))
      return frame
    end
  end
end
function FakeSocket:calls(method)
  local out = {}
  for _, frame in ipairs(self.sent) do
    if frame.method == method then
      out[#out + 1] = frame
    end
  end
  return out
end
function FakeSocket:notify(method, params)
  self.message(self, JSON:encode({ src = "dev", method = method, params = params }))
end

local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end
local printed = {}
local realPrint = print
print = function(...)
  printed[#printed + 1] = table.concat({ ... }, " ")
  realPrint(...)
end
local function said(text)
  for _, line in ipairs(printed) do
    if line:find(text, 1, true) then
      return true
    end
  end
  return false
end
local lists = {}
function C4:UpdatePropertyList(name, list)
  lists[name] = list
end
local shown = {}
function C4:UpdateProperty(name, value)
  shown[name] = value
end
local attribs = {}
function C4:SetPropertyAttribs(name, attrib)
  attribs[name] = attrib
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.10"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local proxied = {}
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params }
end
local told = {}
function C4:SendToDevice(id, command, params)
  told[#told + 1] = { to = id, command = command, body = DeserializeSafe(params.body) }
end
local function toldTo(id, command)
  local out = {}
  for _, t in ipairs(told) do
    if t.to == id and t.command == command then
      out[#out + 1] = t.body
    end
  end
  return out
end

-- Companion setups asked for, answered at once.
local setups = {}

local driver = S.driver("shelly", function()
  package.loaded["drivers-common-public.module.websocket"] = {
    new = function(_, url)
      local s = setmetatable({ url = url, sent = {}, buf = "" }, FakeSocket)
      sockets[#sockets + 1] = s
      return s
    end,
  }
  require("shelly.discovery").openUdp = function()
    return nil
  end
  require("lib.companions").setup = function(self, needs, options)
    setups[#setups + 1] = { needs = needs, options = options }
    -- Each is recorded as set up, as lib.companions does.
    local keys = {}
    for _, need in ipairs(needs) do
      keys[#keys + 1] = need.key
    end
    self:markDone(keys)
    local done = { kept = 0, rebound = 0, spares = 0, added = #needs, unwanted = 0, failed = 0, missing = {} }
    return require("deferred").new():resolve(done)
  end
end)

local bindings = require("lib.bindings")
local Protocol = require("shelly.blu_protocol")
local Blu = require("shelly.blu")
local events = require("lib.events")

local HALL, DOOR = "02:00:00:00:b0:01", "02:00:00:00:b0:02"
local COMPANION = 9000

local ok, err = T.capture(driver.start)
T.truthy("loads and starts", ok, err)
T.eq("BLU Device hidden until the Shelly says it can host", attribs["BLU Device"], 1)
T.eq("and offers Scan from the start", lists["BLU Device"], "(Select), --  Scan")
T.eq("no BLU Key on the Shelly driver: a device's key is its Shelly BLU's", Properties["BLU Key"], nil)
T.eq("so none is shown or hidden", attribs["BLU Key"], nil)

local s = sockets[#sockets]
local function sync(config, status)
  s.established(s)
  s:reply({ id = "shellyi4g3-02000000b000", mac = "02000000B000", gen = 3, app = "I4G3", ver = "1.6.0" })
  s:reply(config)
  s:reply(status)
end
local config = {
  ["input:0"] = { id = 0, type = "button" },
  ble = {},
  bthome = {},
  ["bthomedevice:200"] = { id = 200, addr = HALL, name = "Hall" },
  ["bthomedevice:201"] = { id = 201, addr = DOOR, name = "Back Door" },
  ["bthomesensor:200"] = { id = 200, addr = HALL, obj_id = 1, idx = 0 },
  ["bthomesensor:201"] = { id = 201, addr = DOOR, obj_id = 45, idx = 0, name = "Window" },
  ["bthomesensor:202"] = { id = 202, addr = DOOR, obj_id = 5, idx = 0 },
  sys = {},
}
local status = {
  ["input:0"] = { id = 0 },
  ["bthomedevice:200"] = { id = 200, rssi = -62, battery = 100, packet_id = 40 },
  ["bthomedevice:201"] = { id = 201, rssi = -70, battery = 96 },
  ["bthomesensor:200"] = { id = 200, value = 100 },
  ["bthomesensor:201"] = { id = 201, value = false },
  ["bthomesensor:202"] = { id = 202, value = 120 },
}
sync(config, status)
for _, frame in ipairs(s:calls("BTHomeDevice.GetKnownObjects")) do
  frame.answered = true
  local objects = frame.params.id == 200 and { { obj_id = 58, idx = 0 } } or {}
  s.message(s, JSON:encode({ id = frame.id, src = "dev", result = { id = frame.params.id, objects = objects } }))
end

T.section("on sync")
local hall = bindings:getDynamicBinding(Blu.NAMESPACE, HALL)
local door = bindings:getDynamicBinding(Blu.NAMESPACE, DOOR)
T.eq("a connection for each BLU device", hall and hall.displayName, "Hall")
T.eq("named as the Shelly names it", door and door.displayName, "Back Door")
T.eq("no BLU variables on the Shelly driver", Variables["BLU_1_BATTERY"], nil)
T.eq("a Shelly with BTHome shows BLU Device", attribs["BLU Device"], 0)

T.section("BLU setup")
local blus
for _, setup in ipairs(setups) do
  if Select(setup, "needs", 1, "file") == Protocol.FILE then
    blus = setup
  end
end
T.eq("a Shelly BLU for each device", blus and #blus.needs, 2)
T.eq("never one left bound to nothing, which may be another device's", blus and blus.options.spares, nil)
T.eq(
  "on its connection",
  blus and (blus.needs[1].binding .. "," .. blus.needs[2].binding),
  math.min(hall.bindingId, door.bindingId) .. "," .. math.max(hall.bindingId, door.bindingId)
)
-- The setup bound one to Hall, which takes its address from the connection.
ShimSetDevices({
  [COMPANION] = { deviceName = "Hall", driverFileName = Protocol.FILE, variables = {} },
  [600] = { deviceName = "Garage Shelly", driverFileName = Protocol.HOST_FILE },
})
C4:Bind(C4:GetDeviceID(), hall.bindingId, COMPANION, Protocol.CONSUMER_BINDING, Protocol.CLASS)
proxied, told = {}, {}
ReceivedFromProxy(hall.bindingId, Protocol.REFRESH, {})
local assign = proxied[1] and DeserializeSafe(proxied[1].params.body)
T.eq("which is given its address", Select(assign, "addr"), HALL)
local first = toldTo(COMPANION, Protocol.STATE)[1]
T.eq("and told the device", Select(first, "battery"), 100)
T.eq("its button", Select(first, "buttons", 1), 0)
ShimSetDevices({
  [COMPANION] = {
    deviceName = "Hall",
    driverFileName = Protocol.FILE,
    variables = { ["1001"] = { name = Protocol.ADDRESS_VARIABLE, value = HALL } },
  },
})
local before = #setups
ExecuteCommand("Set_Up_Connected_Devices", {})
T.eq("Set Up Connected Devices asks again", #setups, before + 1)
T.eq("for the device with none", #setups[#setups].needs, 1)
T.eq("only", setups[#setups].needs[1].binding, door.bindingId)

T.section("what the Shelly hears")
told = {}
s:notify("NotifyStatus", { ["bthomedevice:200"] = { id = 200, packet_id = 41 } })
s:notify("NotifyEvent", { events = { { component = "bthomedevice:200", id = 200, event = "single_push", idx = 0 } } })
local press = toldTo(COMPANION, Protocol.EVENT)[1]
T.eq("a press goes to its Shelly BLU", Select(press, "event"), "single_push")
T.eq("naming no packet, as the Shelly's event names none", Select(press, "packet"), nil)
T.eq("from this Shelly", Select(press, "host"), C4:GetDeviceID())
T.falsy("and isn't taken for an input's", Select(events:getEvents(), "input", "input:200:single"))
told = {}
s:notify("NotifyStatus", { ["bthomedevice:200"] = { id = 200, battery = 90 } })
T.eq("a battery change is told", Select(toldTo(COMPANION, Protocol.STATE), 1, "battery"), 90)

T.section("a Shelly BLU asks after a start")
told = {}
ExecuteCommand(Protocol.ASK, { body = SerializeSafe({ addr = HALL, device = COMPANION }) })
T.eq("is told the device", #toldTo(COMPANION, Protocol.STATE), 1)
local lists0 = #s:calls("Shelly.GetComponents")
ExecuteCommand(Protocol.ASK, { body = SerializeSafe({ addr = HALL, device = COMPANION }) })
T.eq("with no read of the Shelly", #s:calls("Shelly.GetComponents"), lists0)

T.section("a Shelly BLU gives its device's key")
local secret = "0123456789abcdef0123456789abcdef"
local function keyed(addr, key)
  ExecuteCommand(Protocol.KEY, { body = SerializeSafe({ addr = addr, key = key, device = COMPANION }) })
end
printed = {}
told = {}
local sets = #s:calls("BTHomeDevice.SetConfig")
-- As at Ultra with Print, where each handler's arguments and each frame sent are printed. The socket here prints
-- nothing itself and notes whether the real module would have.
local dumps = DEBUG_WEBSOCKET
DEBUGPRINT, DEBUG_WEBSOCKET = true, true
keyed(HALL, secret)
T.eq("its Shelly BLU is told at once that the key is waited on", #toldTo(COMPANION, Protocol.STATE), 1)
T.eq("before the Shelly says whether it fits", Select(toldTo(COMPANION, Protocol.STATE), 1, "keyCheck"), "waiting")
T.eq(
  "the Shelly isn't given the key before it says what it has of the device",
  #s:calls("BTHomeDevice.SetConfig"),
  sets
)
s:answer("BTHomeDevice.GetStatus", { id = 200, rssi = -62, battery = 90, packet_id = 41, last_updated_ts = 50 })
DEBUGPRINT = false
local set = s:calls("BTHomeDevice.SetConfig")[sets + 1]
T.eq("the Shelly is given it for that device", set and set.params.id, 200)
T.eq("as the device's key", set and set.params.config.key, secret)
T.eq("in a frame sent as any other, which the module prints at Ultra with Print", set and set.dumped, true)
s:answer("BTHomeDevice.SetConfig", { restart_required = false })
local reads = s:calls("BTHomeDevice.GetStatus")
T.eq("then the device is read again", reads[#reads] and reads[#reads].params.id, 200)
T.eq("in a frame sent the same way", reads[#reads] and reads[#reads].dumped, true)
DEBUG_WEBSOCKET = dumps
s:answer("BTHomeDevice.GetStatus", { id = 200, rssi = -62, battery = 90, key = true, last_updated_ts = 50 })
T.eq("and its Shelly BLU told the Shelly has a key", Select(toldTo(COMPANION, Protocol.STATE), 2, "keyed"), true)
T.falsy("no log line or handler dump of the driver's own holds the key, at the fullest log level", said(secret))
T.falsy("nor in any other case", said(secret:upper()))
T.falsy("nor the message that carried it", said(SerializeSafe({ addr = HALL, key = secret, device = COMPANION })))
T.truthy("the command is named with its address only", said("EC." .. Protocol.KEY .. "(" .. HALL .. ")"))
T.truthy(
  "while other commands are still shown",
  (function()
    printed = {}
    DEBUGPRINT = true
    ExecuteCommand(Protocol.ASK, { body = SerializeSafe({ addr = "02:00:00:00:b0:98", device = COMPANION }) })
    DEBUGPRINT = false
    return said("ExecuteCommand: " .. Protocol.ASK)
  end)()
)
sets = #s:calls("BTHomeDevice.SetConfig")
keyed(HALL, nil)
set = s:calls("BTHomeDevice.SetConfig")[sets + 1]
T.truthy("no key has the Shelly forget it", set and set.text:find('"key":null', 1, true))
s:answer("BTHomeDevice.SetConfig", { restart_required = false })
s:answer("BTHomeDevice.GetStatus", { id = 200, rssi = -62, battery = 90, key = false, last_updated_ts = 50 })
sets = #s:calls("BTHomeDevice.SetConfig")
keyed("02:00:00:00:b0:99", secret)
T.eq("a key for a device this Shelly doesn't have is left alone", #s:calls("BTHomeDevice.SetConfig"), sets)
keyed(HALL, "not a key")
T.eq("and so is one that isn't a key", #s:calls("BTHomeDevice.SetConfig"), sets)

T.section("the Shelly's settings read again after a key change")
-- As a Shelly answers: its BLU devices are in what it lists, a page at a time, and not in Shelly.GetConfig.
local function listed(...)
  local out = {}
  for _, key in ipairs({ ... }) do
    out[#out + 1] = { key = key, config = config[key], status = status[key] }
  end
  return out
end
s:answer("Shelly.GetComponents", {
  components = listed(
    "bthomedevice:200",
    "bthomedevice:201",
    "bthomesensor:200",
    "bthomesensor:201",
    "bthomesensor:202"
  ),
  offset = 0,
  total = 5,
})
told = {}
s:notify("NotifyEvent", {
  events = { { component = "bthomedevice:200", id = 200, event = "config_changed", restart_required = false } },
})
s:answer("Shelly.GetConfig", { ["input:0"] = config["input:0"], ble = {}, bthome = {}, sys = {} })
T.eq("the Shelly BLU is told the device still", #toldTo(COMPANION, Protocol.STATE) > 0, true)
s:answer("Shelly.GetComponents", {
  components = listed("bthomedevice:200", "bthomedevice:201", "bthomesensor:200"),
  offset = 0,
  total = 5,
})
s:answer("Shelly.GetComponents", {
  components = listed("bthomesensor:201", "bthomesensor:202"),
  offset = 3,
  total = 5,
})
T.eq("and never that it is gone", #toldTo(COMPANION, Protocol.GONE), 0)
T.truthy("its connection stays", bindings:getDynamicBinding(Blu.NAMESPACE, HALL))

T.section("a Shelly BLU asks for a reading that may be out of date")
told = {}
local lists0 = #s:calls("Shelly.GetComponents")
ExecuteCommand(Protocol.ASK, { body = SerializeSafe({ addr = HALL, device = COMPANION, read = true }) })
T.eq("the Shelly is read again", #s:calls("Shelly.GetComponents"), lists0 + 1)
T.eq("before anything is told", #told, 0)
s:answer("Shelly.GetComponents", {
  components = listed(
    "bthomedevice:200",
    "bthomedevice:201",
    "bthomesensor:200",
    "bthomesensor:201",
    "bthomesensor:202"
  ),
  offset = 0,
  total = 5,
})
for _, frame in ipairs(s:calls("BTHomeDevice.GetKnownObjects")) do
  if not frame.answered then
    frame.answered = true
    local objects = frame.params.id == 200 and { { obj_id = 58, idx = 0 } } or {}
    s.message(s, JSON:encode({ id = frame.id, src = "dev", result = { id = frame.params.id, objects = objects } }))
  end
end

T.section("a device the Shelly can't read")
told = {}
s:notify("NotifyStatus", {
  ["bthomedevice:200"] = { id = 200, rssi = -53, key = false, errors = { "key_missing_or_bad" }, last_updated_ts = 60 },
})
local unread = toldTo(COMPANION, Protocol.STATE)[1]
T.eq("is told to its Shelly BLU as unreadable", unread and unread.unreadable, true)
T.eq("with no key on the Shelly", unread and unread.keyed, false)
T.eq("and when the Shelly heard it", unread and unread.heard, 60)
told = {}
local objects = #s:calls("BTHomeDevice.GetKnownObjects")
reads = #s:calls("BTHomeDevice.GetStatus")
-- The Shelly's next report lists only what changed, so nothing in it says the error went.
s:notify("NotifyStatus", { ["bthomedevice:200"] = { id = 200, rssi = -53, key = true, last_updated_ts = 61 } })
T.eq("its next report has the driver read it whole", #s:calls("BTHomeDevice.GetStatus"), reads + 1)
T.eq("and tells nothing by itself", #toldTo(COMPANION, Protocol.STATE), 0)
s:answer("BTHomeDevice.GetStatus", { id = 200, rssi = -53, battery = 90, key = true, last_updated_ts = 61 })
local readNow = toldTo(COMPANION, Protocol.STATE)[1]
T.eq("which shows the Shelly reads it now", readNow and readNow.unreadable, false)
T.eq("with its key", readNow and readNow.keyed, true)
T.eq("and what the device reports is asked for again", #s:calls("BTHomeDevice.GetKnownObjects"), objects + 1)
told = {}
s:notify("NotifyStatus", { ["bthomedevice:200"] = { id = 200, battery = 80 } })
local later = toldTo(COMPANION, Protocol.STATE)[1]
T.eq("a later report doesn't bring the old error back", later and later.unreadable, false)
T.eq("and is told as any other", later and later.battery, 80)

T.section("whether a key fits, as the Shelly says it")
-- As a 2PM Gen4 did with a BLU Button Tough: given a key, it says nothing of it until the device's next report, and
-- what it tells of the device comes seconds after its status has it.
local function lastTold()
  local states = toldTo(COMPANION, Protocol.STATE)
  return states[#states]
end
local hadBefore = { id = 200, rssi = -62, battery = 80, packet_id = 42, key = true, last_updated_ts = 1094 }
told = {}
keyed(HALL, secret)
T.eq("a key in place of one that works is waited on", Select(lastTold(), "keyCheck"), "waiting")
s:answer("BTHomeDevice.GetStatus", hadBefore)
s:answer("BTHomeDevice.SetConfig", { restart_required = false })
s:answer("BTHomeDevice.GetStatus", hadBefore)
T.eq(
  "a report the Shelly had before the key, and hadn't told yet, is no verdict",
  Select(lastTold(), "keyCheck"),
  "waiting"
)
s.message(
  s,
  '{"src":"dev","method":"NotifyStatus","params":{"bthomedevice:200":{"id":200,"packet_id":42,'
    .. '"last_updated_ts":1090}}}'
)
T.eq("nor is one told late", Select(lastTold(), "keyCheck"), "waiting")
s.message(
  s,
  '{"src":"dev","method":"NotifyStatus","params":{"bthomedevice:200":{"id":200,"battery":null,'
    .. '"errors":["decrypt_failed"],"packet_id":null,"last_updated_ts":1102,"rssi":-55}}}'
)
T.eq("the next report, which the Shelly can't read, makes it the wrong key", Select(lastTold(), "keyCheck"), "wrong")
T.eq("told as unreadable", Select(lastTold(), "unreadable"), true)

local failed = { id = 200, rssi = -55, key = true, errors = { "decrypt_failed" }, last_updated_ts = 1102 }
told = {}
keyed(HALL, "ffeeddccbbaa99887766554433221100")
T.eq("the right key in its place is waited on", Select(lastTold(), "keyCheck"), "waiting")
s:answer("BTHomeDevice.GetStatus", failed)
s:answer("BTHomeDevice.SetConfig", { restart_required = false })
s:answer("BTHomeDevice.GetStatus", failed)
T.eq("the error from before the key is no verdict on it", Select(lastTold(), "keyCheck"), "waiting")
reads = #s:calls("BTHomeDevice.GetStatus")
s.message(
  s,
  '{"src":"dev","method":"NotifyStatus","params":{"bthomedevice:200":{"id":200,"battery":90,'
    .. '"errors":[],"packet_id":43,"last_updated_ts":1110}}}'
)
T.eq("the device's next report has it read whole", #s:calls("BTHomeDevice.GetStatus"), reads + 1)
s:answer("BTHomeDevice.GetStatus", {
  id = 200,
  rssi = -55,
  battery = 90,
  packet_id = 43,
  key = true,
  last_updated_ts = 1110,
})
T.eq("which shows the key fits", Select(lastTold(), "keyCheck"), "fits")
T.eq("and the device read", Select(lastTold(), "unreadable"), false)
T.eq("with its battery", Select(lastTold(), "battery"), 90)

T.section("Scan in BLU Device")
OPC.BLU_Device(" --  Scan")
local start = s:calls("BTHome.StartDeviceDiscovery")[1]
T.eq("asks the Shelly to look", start and start.params.duration, 30)
s:answer("BTHome.StartDeviceDiscovery", JSON.null)
T.truthy("and says to put each device in its pairing mode", said("pairing mode"))
T.eq(
  "BLU Device shows the scan, with Stop and Abort",
  lists["BLU Device"],
  " --  Scanning..., --  Stop Scan, --  Abort Scan"
)
s:notify("NotifyEvent", {
  events = {
    {
      component = "bthome",
      event = "device_discovered",
      device = { addr = "02:00:00:00:b0:03", local_name = "SBMO-003Z", encrypted = false },
    },
    {
      component = "bthome",
      event = "device_discovered",
      device = { addr = "02:00:00:00:b0:04", local_name = "SBHT-003C", encrypted = true },
    },
    { component = "bthome", event = "discovery_done", device_count = 2 },
  },
})
T.eq(
  "lists what it found in BLU Device",
  lists["BLU Device"],
  "(Select), --  Scan,[X] Back Door (02:00:00:00:b0:02),[X] Hall (02:00:00:00:b0:01),[  ] SBMO-003Z (02:00:00:00:b0:03),[  ] SBHT-003C (02:00:00:00:b0:04) encrypted"
)
T.truthy("and says so", said("Found 2 BLU device(s)"))

T.section("BLU Device")
printed = {}
OPC.BLU_Device("[  ] SBHT-003C (02:00:00:00:b0:04) encrypted")
local add = s:calls("BTHome.AddDevice")[1]
T.eq("one that encrypts its reports is added like any other", add and add.params.config.addr, "02:00:00:00:b0:04")
T.eq("with no key", add and add.params.config.key, nil)
local reloads = #s:calls("Shelly.GetConfig")
s:answer("BTHome.AddDevice", { added = "bthomedevice:202" })
T.truthy("says it's added", said("Added SBHT-003C"))
T.truthy("and where its key is typed", said("BLU Key on its Shelly BLU"))
T.eq(
  "drops it from the list",
  lists["BLU Device"],
  "(Select), --  Scan,[X] Back Door (02:00:00:00:b0:02),[X] Hall (02:00:00:00:b0:01),[  ] SBMO-003Z (02:00:00:00:b0:03)"
)
T.eq("and reads the Shelly's settings again", #s:calls("Shelly.GetConfig"), reloads + 1)
printed = {}
OPC.BLU_Device("[  ] SBMO-003Z (02:00:00:00:b0:03)")
local plain = s:calls("BTHome.AddDevice")[2]
T.eq("one that doesn't encrypt is added the same way", plain and plain.params.config.key, nil)
s:answer("BTHome.AddDevice", nil, { code = -103, message = "Too many devices" })
OPC.BLU_Device(" --  Scan")
s:answer("BTHome.StartDeviceDiscovery", JSON.null)
s:notify("NotifyEvent", {
  events = {
    {
      component = "bthome",
      event = "device_discovered",
      device = { addr = "02:00:00:00:b0:05", local_name = "SBBT-002C", encrypted = true },
    },
    { component = "bthome", event = "discovery_done", device_count = 1 },
  },
})
printed = {}
OPC.BLU_Device("[  ] SBBT-002C (02:00:00:00:b0:05) encrypted")
s:answer("BTHome.AddDevice", nil, { code = -103, message = "Too many devices" })
T.truthy("an add that fails says why", said("Too many devices"))
T.falsy("and says nothing of a key for a device it didn't add", said("BLU Key"))

T.section("Scan, Stop Scan and Abort Scan in BLU Device")
local scans = #s:calls("BTHome.StartDeviceDiscovery")
OPC.BLU_Device(" --  Scan")
T.eq("Scan asks the Shelly to look", #s:calls("BTHome.StartDeviceDiscovery"), scans + 1)
s:answer("BTHome.StartDeviceDiscovery", JSON.null)
s:notify("NotifyEvent", {
  events = {
    {
      component = "bthome",
      event = "device_discovered",
      device = { addr = "02:00:00:00:b0:06", local_name = "SBDW-002C", encrypted = false },
    },
  },
})
OPC.BLU_Device(" --  Scanning...")
T.eq("picking Scanning does nothing", lists["BLU Device"], " --  Scanning..., --  Stop Scan, --  Abort Scan")
T.eq("and Scanning is what BLU Device shows", shown["BLU Device"], " --  Scanning...")
OPC.BLU_Device(" --  Stop Scan")
T.eq(
  "Stop Scan lists what it found so far",
  lists["BLU Device"],
  "(Select), --  Scan,[X] Back Door (02:00:00:00:b0:02),[X] Hall (02:00:00:00:b0:01),[  ] SBDW-002C (02:00:00:00:b0:06)"
)
printed = {}
OPC.BLU_Device(" --  Scan")
T.truthy("a scan right after waits for the Shelly's own to end", said("scan again in"))
s:notify("NotifyEvent", { events = { { component = "bthome", event = "discovery_done", device_count = 1 } } })
OPC.BLU_Device(" --  Scan")
s:answer("BTHome.StartDeviceDiscovery", JSON.null)
s:notify("NotifyEvent", {
  events = {
    {
      component = "bthome",
      event = "device_discovered",
      device = { addr = "02:00:00:00:b0:07", local_name = "SBBT-002C", encrypted = false },
    },
  },
})
OPC.BLU_Device(" --  Abort Scan")
T.eq(
  "Abort Scan lists nothing new",
  lists["BLU Device"],
  "(Select), --  Scan,[X] Back Door (02:00:00:00:b0:02),[X] Hall (02:00:00:00:b0:01)"
)
T.truthy("and says so", said("nothing is listed"))
OPC.BLU_Device(" --  Stop Scan")
T.eq(
  "Stop Scan with no scan shows the list again",
  lists["BLU Device"],
  "(Select), --  Scan,[X] Back Door (02:00:00:00:b0:02),[X] Hall (02:00:00:00:b0:01)"
)
s:notify("NotifyEvent", { events = { { component = "bthome", event = "discovery_done", device_count = 1 } } })
printed = {}
OPC.BLU_Device(" --  Scan")
T.eq("Scanning shows before the Shelly answers", shown["BLU Device"], " --  Scanning...")
OPC.BLU_Device(" --  Scan")
T.eq("Scan again while scanning keeps Scanning", shown["BLU Device"], " --  Scanning...")
T.eq("and doesn't ask the Shelly twice", #s:calls("BTHome.StartDeviceDiscovery"), scans + 3)
OPC.BLU_Device(" --  Abort Scan")
T.truthy("Abort before the Shelly answers still stops it", said("nothing is listed"))
s:answer("BTHome.StartDeviceDiscovery", JSON.null)
T.eq(
  "and the Shelly's answer doesn't bring Scanning back",
  lists["BLU Device"],
  "(Select), --  Scan,[X] Back Door (02:00:00:00:b0:02),[X] Hall (02:00:00:00:b0:01)"
)

T.section("removing a device in BLU Device")
local deletes = #s:calls("BTHome.DeleteDevice")
OPC.BLU_Device("[X] Back Door (02:00:00:00:b0:02)")
local delete = s:calls("BTHome.DeleteDevice")[deletes + 1]
T.eq("asks the Shelly to remove it", delete and delete.params.id, 201)
printed = {}
s:answer("BTHome.DeleteDevice", JSON.null)
T.truthy("and says so", said("Removed Back Door from the Shelly"))
T.eq("BLU Device goes back to its idle item", shown["BLU Device"], "(Select)")

printed = {}
OPC.BLU_Device("[X] Hall (02:00:00:00:b0:01)")
s:answer("BTHome.DeleteDevice", nil, { code = -105, message = "busy" })
T.truthy("a refused removal says why", said("The Shelly could not remove Hall: busy"))

T.section("a Shelly BLU that is another device's")
ShimSetDevices({
  [COMPANION] = {
    deviceName = "Hall",
    driverFileName = Protocol.FILE,
    variables = { ["1001"] = { name = Protocol.ADDRESS_VARIABLE, value = HALL } },
  },
  [600] = { deviceName = "Garage Shelly", driverFileName = Protocol.HOST_FILE },
  [C4:GetDeviceID()] = { deviceName = "Hall Shelly", driverFileName = Protocol.HOST_FILE },
})
told, printed = {}, {}
local refusal = { body = SerializeSafe({ addr = DOOR, had = "02:00:00:00:b0:09", device = 9100 }) }
local asked = #setups
ExecuteCommand(Protocol.REFUSED, refusal)
T.eq("asks every Shelly driver to bind it", #toldTo(600, Protocol.ADOPT), 1)
T.eq("for its device", Select(toldTo(600, Protocol.ADOPT), 1, "addr"), "02:00:00:00:b0:09")
T.eq("this one too", #toldTo(C4:GetDeviceID(), Protocol.ADOPT), 1)
T.eq("and sets up nothing yet", #setups, asked)
ShimFireTimers()
T.eq("sets the device up again soon after", #setups, asked + 1)
T.eq("for the device left without one", Select(setups[#setups], "needs", 1, "binding"), door.bindingId)
T.eq("alone", #Select(setups[#setups], "needs"), 1)
ExecuteCommand(Protocol.REFUSED, refusal)
ShimFireTimers()
T.eq("the same refusal again sets nothing up", #setups, asked + 1)
T.truthy("and says what to do", said("then run Set Up Connected Devices"))

for _, how in ipairs(S.STOPS) do
  T.section("a driver " .. how)
  driver.stop(how)
  T.truthy("loads again", T.capture(driver.start))
  bindings = require("lib.bindings")
  T.eq("the connection is back before the Shelly is reached", type(RFP[hall.bindingId]), "function")
  T.eq("still bound", C4:GetBoundProviderDevice(COMPANION, Protocol.CONSUMER_BINDING), C4:GetDeviceID())
  s = sockets[#sockets]
  told, before = {}, #setups
  sync(config, status)
  T.eq("and its Shelly BLU is told the device once it is", #toldTo(COMPANION, Protocol.STATE), 1)
  T.eq("with nothing set up again", #setups, before)
end

T.section("a device removed from the Shelly")
told = {}
config["bthomedevice:200"] = nil
config["bthomesensor:200"] = nil
sync(config, status)
T.eq("not before the Shelly lists what it has", #toldTo(COMPANION, Protocol.GONE), 0)
s:answer("Shelly.GetComponents", {
  components = listed("bthomedevice:201", "bthomesensor:201", "bthomesensor:202"),
  offset = 0,
  total = 3,
})
T.eq("its Shelly BLU is told it's gone", Select(toldTo(COMPANION, Protocol.GONE), 1, "addr"), HALL)
T.eq("and its connection goes", bindings:getDynamicBinding(Blu.NAMESPACE, HALL), nil)

T.section("a device only in the dynamic components, as on current firmware")
local components = {
  {
    key = "bthomedevice:200",
    config = { id = 200, addr = HALL, name = "Hall" },
    status = { id = 200, rssi = -60, battery = 80 },
  },
  {
    key = "bthomesensor:200",
    config = { id = 200, addr = HALL, obj_id = 1, idx = 0 },
    status = { id = 200, value = 80 },
  },
}
sync(config, status)
s:answer("Shelly.GetComponents", { components = components, offset = 0, total = #components })
hall = bindings:getDynamicBinding(Blu.NAMESPACE, HALL)
T.eq("gets its connection", hall and hall.displayName, "Hall")
told = {}
sync(config, status)
T.eq(
  "which a fresh read of the settings, without it, keeps",
  bindings:getDynamicBinding(Blu.NAMESPACE, HALL) ~= nil,
  true
)
s:answer("Shelly.GetComponents", { components = {}, offset = 0, total = 0 })
T.eq("until the components say it's gone", bindings:getDynamicBinding(Blu.NAMESPACE, HALL), nil)

for _, how in ipairs(S.STOPS) do
  T.section("a dynamic-only device over a driver " .. how)
  sync(config, status)
  s:answer("Shelly.GetComponents", { components = components, offset = 0, total = #components })
  local before = bindings:getDynamicBinding(Blu.NAMESPACE, HALL)
  driver.stop(how)
  T.truthy("loads again", T.capture(driver.start))
  bindings = require("lib.bindings")
  s = sockets[#sockets]
  sync(config, status)
  local after = bindings:getDynamicBinding(Blu.NAMESPACE, HALL)
  T.eq(
    "the first sync, before the components are read, keeps its connection",
    after and after.bindingId,
    before and before.bindingId
  )
  s:answer("Shelly.GetComponents", { components = components, offset = 0, total = #components })
  T.eq(
    "and the read keeps it",
    Select(bindings:getDynamicBinding(Blu.NAMESPACE, HALL), "bindingId"),
    before and before.bindingId
  )
  s:answer("Shelly.GetComponents", { components = {}, offset = 0, total = 0 })
end

T.section("a Shelly BLU asks every Shelly to add its device")
local ASKER = 9001
local function answered()
  local list = toldTo(ASKER, Protocol.SPREAD_RESULT)
  return Select(list, #list, "result")
end
sync(config, status)
told = {}
local looks = #s:calls("BTHome.StartDeviceDiscovery")
ExecuteCommand(Protocol.SPREAD, { body = SerializeSafe({ addr = HALL, device = ASKER }) })
T.eq("one the Shelly has: it says so", answered(), "has")
T.eq("without looking", #s:calls("BTHome.StartDeviceDiscovery"), looks)
T.eq("naming this Shelly", Select(toldTo(ASKER, Protocol.SPREAD_RESULT), 1, "host"), C4:GetDeviceID())
ExecuteCommand(Protocol.SPREAD, { body = SerializeSafe({ addr = "02:00:00:00:b0:06", device = ASKER }) })
T.eq("another it looks for", #s:calls("BTHome.StartDeviceDiscovery"), looks + 1)
s:answer("BTHome.StartDeviceDiscovery", JSON.null)
T.eq("BLU Device shows it looking", shown["BLU Device"], " --  Scanning...")
s:notify("NotifyEvent", {
  events = {
    { component = "bthome", event = "device_discovered", device = { addr = "02:00:00:00:b0:06", local_name = "SBBT" } },
    { component = "bthome", event = "discovery_done", device_count = 1 },
  },
})
local asked = s:calls("BTHome.AddDevice")
T.eq("and adds it when it hears it", Select(asked, #asked, "params", "config", "addr"), "02:00:00:00:b0:06")
printed = {}
s:answer("BTHome.AddDevice", { added = "bthomedevice:206" })
T.eq("then answers", answered(), "added")
T.truthy("and says why it added one", said("as its Shelly BLU asked"))
local STOPPED = { code = -114, message = "Cannot start discovery : Precondition failed: Bluetooth is stopped!" }
config.ble = { enable = false }
sync(config, status)
looks = #s:calls("BTHome.StartDeviceDiscovery")
printed = {}
told = {}
ExecuteCommand(Protocol.SPREAD, { body = SerializeSafe({ addr = "02:00:00:00:b0:07", device = ASKER }) })
local turnOn = s:calls("BLE.SetConfig")
T.eq("a Shelly with Bluetooth off has it turned on", Select(turnOn, 1, "params", "config", "enable"), true)
T.eq("before it looks", #s:calls("BTHome.StartDeviceDiscovery"), looks)
s:answer("BLE.SetConfig", { restart_required = false })
T.truthy("says it turned it on", said("Bluetooth was off; turned it on"))
T.eq("then looks", #s:calls("BTHome.StartDeviceDiscovery"), looks + 1)
s:answer("BTHome.StartDeviceDiscovery", JSON.null)
s:notify("NotifyEvent", { events = { { component = "bthome", event = "discovery_done", device_count = 0 } } })
T.eq("and answers what it found", answered(), "not heard")
sync(config, status)
T.eq("the settings read before it turned it on don't turn it on again", #s:calls("BLE.SetConfig"), 1)
printed = {}
told = {}
ExecuteCommand(Protocol.SPREAD, { body = SerializeSafe({ addr = "02:00:00:00:b0:07", device = ASKER }) })
s:answer("BTHome.StartDeviceDiscovery", nil, STOPPED)
T.eq("one turned off since is turned on when the Shelly says so", #s:calls("BLE.SetConfig"), 2)
s:answer("BLE.SetConfig", nil, { code = -1, message = "Internal error" })
T.eq("one that won't turn on says so", answered(), "bluetooth off")
T.truthy("and says to turn it on in the Shelly app", said("turn it on in the Shelly app"))
config.ble = nil
sync(config, status)

T.section("An older Shelly whose Bluetooth turns on only once restarted")
-- Its config has an observer, off too, and BLE.SetConfig answers that it needs a restart.
config.ble = { enable = true }
sync(config, status)
config.ble = { enable = false, rpc = { enable = true }, observer = { enable = false } }
sync(config, status)
looks = #s:calls("BTHome.StartDeviceDiscovery")
local setConfigs0 = #s:calls("BLE.SetConfig")
printed = {}
told = {}
ExecuteCommand(Protocol.SPREAD, { body = SerializeSafe({ addr = "02:00:00:00:b0:07", device = ASKER }) })
turnOn = s:calls("BLE.SetConfig")
T.eq("asks for it", #turnOn, setConfigs0 + 1)
T.eq("turns Bluetooth on", Select(turnOn, #turnOn, "params", "config", "enable"), true)
T.eq("with its observer", Select(turnOn, #turnOn, "params", "config", "observer", "enable"), true)
s:answer("BLE.SetConfig", { restart_required = true })
T.eq("doesn't look before the restart", #s:calls("BTHome.StartDeviceDiscovery"), looks)
T.eq("answers that it needs a restart", answered(), "restart needed")
T.truthy("and says to restart it", said("pick 'Restart Device', then try again"))
config.ble = { enable = true, rpc = { enable = true }, observer = { enable = true } }
sync(config, status)
printed = {}
OPC.BLU_Device(" --  Scan")
T.eq("once restarted it looks without turning anything on", #s:calls("BLE.SetConfig"), setConfigs0 + 1)
s:answer("BTHome.StartDeviceDiscovery", JSON.null)
s:notify("NotifyEvent", { events = { { component = "bthome", event = "discovery_done", device_count = 0 } } })

T.section("A Shelly with Bluetooth on but its observer off")
config.ble = { enable = true, observer = { enable = false } }
sync(config, status)
setConfigs0 = #s:calls("BLE.SetConfig")
looks = #s:calls("BTHome.StartDeviceDiscovery")
printed = {}
OPC.BLU_Device(" --  Scan")
turnOn = s:calls("BLE.SetConfig")
T.eq("turns its observer on first", Select(turnOn, #turnOn, "params", "config", "observer", "enable"), true)
T.eq("before it looks", #s:calls("BTHome.StartDeviceDiscovery"), looks)
s:answer("BLE.SetConfig", { restart_required = false })
T.truthy("says it turned the observer on", said("Bluetooth observer was off; turned it on"))
T.eq("then looks", #s:calls("BTHome.StartDeviceDiscovery"), looks + 1)
s:answer("BTHome.StartDeviceDiscovery", JSON.null)
s:notify("NotifyEvent", { events = { { component = "bthome", event = "discovery_done", device_count = 0 } } })
config.ble = nil
sync(config, status)

T.section("Scan and add in BLU Device with Bluetooth stopped")
printed = {}
local setConfigs = #s:calls("BLE.SetConfig")
looks = #s:calls("BTHome.StartDeviceDiscovery")
OPC.BLU_Device(" --  Scan")
s:answer("BTHome.StartDeviceDiscovery", nil, STOPPED)
T.eq("Scan turns Bluetooth on", #s:calls("BLE.SetConfig"), setConfigs + 1)
s:answer("BLE.SetConfig", { restart_required = false })
T.eq("and looks again", #s:calls("BTHome.StartDeviceDiscovery"), looks + 2)
s:answer("BTHome.StartDeviceDiscovery", JSON.null)
T.eq("which shows as scanning", shown["BLU Device"], " --  Scanning...")
T.falsy("without the Shelly's error", said("Bluetooth is stopped"))
s:notify("NotifyEvent", {
  events = {
    { component = "bthome", event = "device_discovered", device = { addr = "02:00:00:00:b0:09", local_name = "SBMO" } },
    { component = "bthome", event = "discovery_done", device_count = 1 },
  },
})
OPC.BLU_Device("[  ] SBMO (02:00:00:00:b0:09)")
local adds = #s:calls("BTHome.AddDevice")
s:answer("BTHome.AddDevice", nil, STOPPED)
T.eq("an add turns Bluetooth on too", #s:calls("BLE.SetConfig"), setConfigs + 2)
s:answer("BLE.SetConfig", { restart_required = false })
T.eq("and adds it again", #s:calls("BTHome.AddDevice"), adds + 1)
s:answer("BTHome.AddDevice", { added = "bthomedevice:207" })
T.truthy("which says it's added", said("Added SBMO"))

T.section("a Shelly that can't host")
printed = {}
OPC.BLU_Device(" --  Scan")
s:answer("BTHome.StartDeviceDiscovery", nil, { code = 404, message = "No handler for BTHome.StartDeviceDiscovery" })
T.truthy("says so", said("can't host BLU devices"))
sync({ ["input:0"] = { id = 0, type = "button" }, sys = {} }, { ["input:0"] = { id = 0 } })
T.eq("and one without BTHome hides BLU Device", attribs["BLU Device"], 1)

T.section("a Shelly that can't be reached")
config["bthomedevice:200"] = { id = 200, addr = HALL, name = "Hall" }
sync(config, status)
told = {}
s.closedByRemote(s)
T.eq("tells each Shelly BLU it no longer reports the device", #toldTo(COMPANION, Protocol.GONE), 1)
told = {}
ExecuteCommand(Protocol.ASK, { body = SerializeSafe({ addr = HALL, device = COMPANION }) })
T.eq("a Shelly BLU that asks is told the same", #toldTo(COMPANION, Protocol.GONE), 1)
T.eq("and not what the Shelly last said of the device", #toldTo(COMPANION, Protocol.STATE), 0)
told = {}
ReceivedFromProxy(hall.bindingId, Protocol.REFRESH, {})
T.eq("as is one that asks on its connection", #toldTo(COMPANION, Protocol.GONE), 1)
T.eq("which gets no state either", #toldTo(COMPANION, Protocol.STATE), 0)
told = {}
ExecuteCommand(Protocol.KEY, { body = SerializeSafe({ addr = HALL, key = secret, device = COMPANION }) })
T.eq("nor does one that gives a key", #toldTo(COMPANION, Protocol.STATE), 0)
OPC.IP_Address("192.0.2.10")
s = sockets[#sockets]

T.section("the driver removed")
sync(config, status)
told = {}
OnDriverDestroyed()
T.eq("tells each Shelly BLU", Select(toldTo(COMPANION, Protocol.GONE), 1, "host"), C4:GetDeviceID())

print = realPrint
T.finish()
