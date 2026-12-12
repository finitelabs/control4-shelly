-- Tests for drivers/shelly/driver.lua's Device picker, following a device to a new address by its
-- MAC, and the Find and Add Shellys action.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_find_and_add.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local JSON = require("JSON")
local deferred = require("deferred")
local Discovery = require("shelly.discovery")

local clock = F.virtualClock()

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
end
function FakeSocket:delete(onComplete)
  self.deleted = true
  if onComplete then
    onComplete()
  end
end
function FakeSocket:replyError(code)
  local last = self.sent[#self.sent]
  self.message(self, JSON:encode({ id = last.id, src = "dev", error = { code = code, message = "" } }))
end
function FakeSocket:reply(result)
  local last = self.sent[#self.sent]
  self.message(self, JSON:encode({ id = last.id, src = "dev", result = result }))
end
package.loaded["drivers-common-public.module.websocket"] = {
  new = function(_, url)
    local s = setmetatable({ url = url, sent = {}, buf = "" }, FakeSocket)
    sockets[#sockets + 1] = s
    return s
  end,
}
local function socket()
  return sockets[#sockets]
end

-- What the network answers: set per section.
local network = {}
local searches, lastOpts = 0, nil
Discovery.search = function(opts)
  searches = searches + 1
  lastOpts = opts
  local copy = {}
  for i, d in ipairs(network) do
    copy[i] = d
  end
  return deferred.new():resolve(copy)
end

local PORCH = {
  key = "02000000c0de",
  id = "shellyplus1pm-02000000c0de",
  mac = "02000000c0de",
  ip = "192.0.2.10",
  port = 80,
  gen = 2,
  app = "Plus1PM",
  name = "Porch Light",
}
local GARAGE = {
  key = "02000000beef",
  id = "shellypro2-02000000beef",
  mac = "02000000beef",
  ip = "192.0.2.11",
  port = 80,
  gen = 2,
  app = "Pro2",
}
local KITCHEN = {
  key = "02000000f00d",
  id = "shelly1pmg4-02000000f00d",
  mac = "02000000f00d",
  ip = "192.0.2.12",
  port = 80,
  gen = 4,
  app = "S1PMG4",
  name = "Kitchen, Island",
}
local CELLAR = { key = "shellyspot-0a1b2c", id = "shellyspot-0a1b2c", ip = "192.0.2.20", port = 80, gen = 1 }
network = { PORCH, GARAGE, KITCHEN, CELLAR }

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = ""
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local lists = {}
function C4:UpdatePropertyList(name, value)
  lists[name] = value
end
local hidden = {}
function C4:SetPropertyAttribs(name, attrib)
  hidden[name] = attrib
end
function C4:UpdateProperty(name, value)
  Properties[name] = value
end

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)

local function items()
  local out = {}
  for item in (lists["Device"] or ""):gmatch("[^,]+") do
    out[#out + 1] = item
  end
  return out
end

T.section("the picker")
T.truthy("loads and starts", ok, err)
T.eq("searched at start", searches, 1)
T.eq("lists every Shelly found, idle item first", items(), {
  "(Select)",
  " --  Refresh List",
  "Porch Light (192.0.2.10)",
  "shellypro2-02000000beef (192.0.2.11)",
  "Kitchen  Island (192.0.2.12)",
  "shellyspot-0a1b2c (192.0.2.20) Gen1 not yet supported",
})
T.eq("idle item selected", Properties["Device"], "(Select)")
T.eq(
  "a driver with no device has nothing to restart, so Device Specific Actions hides",
  hidden["Device Specific Actions"],
  1
)

T.section("Refresh List")
network = { PORCH, GARAGE }
local pending = deferred.new()
local realSearch = Discovery.search
Discovery.search = function(opts)
  searches = searches + 1
  lastOpts = opts
  return pending
end
local before = searches
T.capture(function()
  Properties["Device"] = " --  Refresh List"
  OnPropertyChanged("Device")
end)
T.eq("searches again", searches, before + 1)
T.eq("asking the names", lastOpts and lastOpts.names, true)
T.eq("shows Searching while it looks", items(), { " --  Searching..." })
T.eq("picked", Properties["Device"], " --  Searching...")
T.capture(function()
  Properties["Device"] = " --  Searching..."
  OnPropertyChanged("Device")
end)
T.eq("picking Searching does nothing", searches, before + 1)
local _, _, said = T.capture(function()
  pending:resolve({ PORCH, GARAGE })
end)
T.eq("then lists what it found", items(), {
  "(Select)",
  " --  Refresh List",
  "Porch Light (192.0.2.10)",
  "shellypro2-02000000beef (192.0.2.11)",
})
T.eq("back to the idle item", Properties["Device"], "(Select)")
T.contains("says how many it found", said, "Found 2 Shelly device(s)")
T.eq("adds nothing", ShimPendingAdds(), 0)
T.eq("nor sets IP Address", Properties["IP Address"], "")
pending = deferred.new()
T.capture(function()
  Properties["Device"] = " --  Refresh List"
  OnPropertyChanged("Device")
  pending:reject("no network")
end)
T.eq("a search that fails leaves the idle list, not Searching", items(), { "(Select)", " --  Refresh List" })
Discovery.search = realSearch
network = { PORCH, GARAGE, KITCHEN, CELLAR }
T.capture(function()
  Properties["Device"] = " --  Refresh List"
  OnPropertyChanged("Device")
end)

T.section("picking a Gen1 device")
T.capture(function()
  Properties["Device"] = "shellyspot-0a1b2c (192.0.2.20) Gen1 not yet supported"
  OnPropertyChanged("Device")
end)
T.eq("IP Address left alone", Properties["IP Address"], "")
T.eq("back to the idle item", Properties["Device"], "(Select)")
T.eq("nothing opened", socket(), nil)

T.section("picking a device")
local persist = require("lib.persist")
-- As after a Gen1 Shelly: its generation kept and its Username shown.
local function asGen1()
  persist:set("ShellyGen", 1)
  PropertyVisibility["Username"], hidden["Username"] = true, 0
end
asGen1()
T.capture(function()
  Properties["Device"] = "shellypro2-02000000beef (192.0.2.11)"
  OnPropertyChanged("Device")
end)
T.eq("sets IP Address", Properties["IP Address"], "192.0.2.11")
T.eq("remembers its MAC", persist:get("ShellyMac"), "02000000beef")
T.eq("and its generation", persist:get("ShellyGen"), 2)
T.eq("which hides what only a Gen1 has, before the Shelly is asked", hidden["Username"], 1)
T.eq("connects there", socket() and socket().url, "ws://192.0.2.11/rpc")
T.eq("back to the idle item", Properties["Device"], "(Select)")
T.eq(
  "with a device, Device Specific Actions offers Restart Device",
  lists["Device Specific Actions"],
  "(Select),Restart Device"
)
T.eq("and shows", hidden["Device Specific Actions"], 0)

T.section("following the device to a new address")
do
  local s = socket()
  s.established(s)
  -- The generation kept is an older guess: what the Shelly itself says is kept in its place, and applied.
  asGen1()
  s:reply({ id = GARAGE.id, mac = "02000000BEEF", gen = 2, app = "Pro2", ver = "1.4.4" })
  s:reply({ sys = {} })
  s:reply({ wifi = { rssi = -60 } })
  T.eq("connected", Properties["Driver Status"], "Connected")
  T.eq("the generation the Shelly gives is kept", persist:get("ShellyGen"), 2)
  T.eq("and applied", hidden["Username"], 1)
  network = { PORCH, { key = GARAGE.key, id = GARAGE.id, mac = GARAGE.mac, ip = "192.0.2.41", port = 80, gen = 2 } }
  local before = searches
  asGen1()
  s.offline(s)
  T.eq("losing it searches", searches, before + 1)
  T.eq("IP Address follows the MAC", Properties["IP Address"], "192.0.2.41")
  T.eq("with the generation the search found", persist:get("ShellyGen"), 2)
  T.eq("applied as it is kept", hidden["Username"], 1)
  T.eq("and reconnects there", socket().url, "ws://192.0.2.41/rpc")
  local s2 = socket()
  s2.established(s2)
  s2:reply({ id = GARAGE.id, mac = "02000000BEEF", gen = 2, app = "Pro2", ver = "1.4.4" })
  s2:reply({ sys = {} })
  s2:reply({})
  before = searches
  clock.run(60000)
  T.eq("no searching once it answers", searches, before)
end

T.section("when another Shelly takes its address, it follows the driver's device")
do
  network = {}
  local s = socket()
  s.offline(s)
  clock.run(5000)
  local s3 = socket()
  T.eq("reconnects to the same address", s3.url, "ws://192.0.2.41/rpc")
  s3.established(s3)
  s3:reply({ id = PORCH.id, mac = "02000000C0DE", gen = 2, app = "Plus1PM", ver = "1.4.4" })
  s3:reply({ sys = {} })
  s3:reply({})
  T.contains("names the other Shelly", Properties["Driver Status"], "02:00:00:00:C0:DE")
  T.truthy("stops talking to it", s3.deleted)
  T.eq("keeps the driver's MAC", persist:get("ShellyMac"), "02000000beef")
  -- The other Shelly leaves, and the driver's answers at its old address again.
  network = { { key = GARAGE.key, id = GARAGE.id, mac = GARAGE.mac, ip = "192.0.2.41", port = 80, gen = 2 } }
  local opened = #sockets
  clock.run(30000)
  T.eq("found at the same address, it reconnects", #sockets, opened + 1)
  local again = socket()
  again.established(again)
  again:reply({ id = PORCH.id, mac = "02000000C0DE", gen = 2, app = "Plus1PM", ver = "1.4.4" })
  again:reply({ sys = {} })
  again:reply({})
  network = { { key = GARAGE.key, id = GARAGE.id, mac = GARAGE.mac, ip = "192.0.2.97", port = 80, gen = 2 } }
  clock.run(30000)
  T.eq("followed the driver's device", Properties["IP Address"], "192.0.2.97")
  local s4 = socket()
  T.eq("and connects there", s4.url, "ws://192.0.2.97/rpc")
  s4.established(s4)
  s4:reply({ id = GARAGE.id, mac = "02000000BEEF", gen = 2, app = "Pro2", ver = "1.4.4" })
  s4:reply({ sys = {} })
  s4:reply({})
  T.eq("connected", Properties["Driver Status"], "Connected")
end

T.section("a device that answers with a password error is no longer looked for")
do
  network = {}
  local s = socket()
  s.offline(s)
  clock.run(5000)
  local s5 = socket()
  s5.established(s5)
  s5:reply({ id = GARAGE.id, mac = "02000000BEEF", gen = 2, app = "Pro2", ver = "1.4.4" })
  s5:replyError(401)
  T.eq("asks for the password", Properties["Driver Status"], "Password Required")
  local before = searches
  clock.run(600000)
  T.eq("no more searching", searches, before)
end

T.section("a search while the device is not lost moves nothing")
do
  network = { { key = GARAGE.key, id = GARAGE.id, mac = GARAGE.mac, ip = "192.0.2.77", port = 80, gen = 2 } }
  T.capture(function()
    ExecuteCommand("Find_and_Add_Shellys", {})
    ShimAnswerAdds()
  end)
  T.eq("IP Address kept", Properties["IP Address"], "192.0.2.97")
end

T.section("a typed address is for whichever Shelly answers there")
T.capture(function()
  Properties["IP Address"] = "192.0.2.10"
  OnPropertyChanged("IP Address")
end)
T.eq("the remembered MAC is dropped", persist:get("ShellyMac"), nil)
do
  local s = socket()
  s.established(s)
  s:reply({ id = PORCH.id, mac = "02000000C0DE", gen = 2, app = "Plus1PM", ver = "1.4.4" })
  s:reply({ sys = {} })
  s:reply({})
  T.eq("the MAC that answered is learned", persist:get("ShellyMac"), "02000000c0de")
  network = { { key = PORCH.key, id = PORCH.id, mac = PORCH.mac, ip = "192.0.2.10", port = 80, gen = 2 } }
  local opened = #sockets
  s.offline(s)
  T.eq("a device found where it was stays put", Properties["IP Address"], "192.0.2.10")
  T.eq("and isn't reconnected early", #sockets, opened)
end

T.section("searches while lost skip names and grow further apart")
do
  T.eq("following asks no names", lastOpts and lastOpts.names, false)
  local before = searches
  clock.run(30000)
  T.eq("the next after 30 s", searches, before + 1)
  clock.run(59999)
  T.eq("then a minute's wait", searches, before + 1)
  clock.run(1)
  T.eq("searched again", searches, before + 2)
  clock.run(120000)
  T.eq("then two minutes", searches, before + 3)
end

T.section("a host name in IP Address is the installer's, and is kept")
do
  T.capture(function()
    Properties["IP Address"] = "porch.local"
    OnPropertyChanged("IP Address")
  end)
  local s = socket()
  s.established(s)
  s:reply({ id = PORCH.id, mac = "02000000C0DE", gen = 2, app = "Plus1PM", ver = "1.4.4" })
  s:reply({ sys = {} })
  s:reply({})
  network = { { key = PORCH.key, id = PORCH.id, mac = PORCH.mac, ip = "192.0.2.55", port = 80, gen = 2 } }
  local before = searches
  s.offline(s)
  T.eq("searched", searches, before + 1)
  T.eq("the host name stays", Properties["IP Address"], "porch.local")
  T.contains(
    "a search that asks no names still lists the name heard before",
    lists["Device"],
    "Porch Light (192.0.2.55)"
  )
end

T.section("Find and Add Shellys")
network = { PORCH, GARAGE, KITCHEN, CELLAR }
local ME, OTHER = tonumber(C4:GetDeviceID()), 500
ShimSetRoom(7)
ShimSetDevices({
  [ME] = { deviceName = "Porch Light", driverFileName = "example.c4z", roomId = 7 },
  [OTHER] = { deviceName = "Garage", driverFileName = "example.c4z", roomId = 3 },
  [501] = { deviceName = "Shelly", driverFileName = "example.c4z", roomId = 3 },
})
-- Each driver's properties as GET_PROPERTIES_SYNC reads them, kept current by UPDATE_PROPERTY.
local deviceProps = {
  [ME] = { ["IP Address"] = "192.0.2.10", ["MAC Address"] = "" },
  [OTHER] = { ["IP Address"] = "192.0.2.99", ["MAC Address"] = "02:00:00:00:BE:EF" },
  -- A driver not set up yet: its properties have no values.
  [501] = { ["IP Address"] = "", ["MAC Address"] = "" },
}
ShimSetUIRequest(function(id, request)
  if request ~= "GET_PROPERTIES_SYNC" then
    return ""
  end
  local props = deviceProps[tonumber(id)] or {}
  local out = { "<properties>" }
  for name, value in pairs(props) do
    out[#out + 1] = string.format("<property><name>%s</name><value>%s</value></property>", name, value)
  end
  out[#out + 1] = "</properties>"
  return table.concat(out)
end)
local sentTo = {}
local sendToDevice = C4.SendToDevice
function C4:SendToDevice(id, command, params, ...)
  sentTo[#sentTo + 1] = { id = tonumber(id), command = command, params = params }
  if command == "UPDATE_PROPERTY" then
    -- A driver always reports every property it has; a new one starts with an empty MAC Address.
    deviceProps[tonumber(id)] = deviceProps[tonumber(id)] or { ["MAC Address"] = "" }
    deviceProps[tonumber(id)][params.Name] = params.Value
  end
  return sendToDevice(self, id, command, params, ...)
end
ShimSetDriverFiles({ "example.c4z" })

local _, _, output = T.capture(function()
  ExecuteCommand("Find_and_Add_Shellys", {})
end)
T.eq("one add at a time", ShimPendingAdds(), 1)
T.contains("says what it found", output, "Found 4 Shelly device(s); adding 1")
T.eq("Find and Add asks the names", lastOpts and lastOpts.names, true)
T.eq("Device leaves out a Shelly another Shelly driver is set up for, but keeps this one's", items(), {
  "(Select)",
  " --  Refresh List",
  "Porch Light (192.0.2.10)",
  "Kitchen  Island (192.0.2.12)",
  "shellyspot-0a1b2c (192.0.2.20) Gen1 not yet supported",
})
local searchesBefore = searches
local _, _, busy = T.capture(function()
  ExecuteCommand("Find_and_Add_Shellys", {})
end)
T.contains("a second press while adding waits", busy, "already being added")
T.eq("without searching again", searches, searchesBefore)
local addRejected
require("shelly.finder").add("example.c4z", 7, {}):next(nil, function(e)
  addRejected = e
end)
T.contains("Finder refuses a second add itself", addRejected, "already being added")
T.capture(function()
  ShimAnswerAdds()
end)
local added = {}
for id, d in pairs(C4:GetDevices({ C4iNames = "example.c4z" })) do
  if id ~= ME and id ~= OTHER and id ~= 501 then
    added[#added + 1] = { id = id, name = d.deviceName, room = d.roomId }
  end
end
T.eq("only the missing Gen2 or later device is added", #added, 1)
T.eq("its timeout is canceled", Timer["ShellyAdd_02000000f00d"], nil)
T.eq("named from the device", added[1] and added[1].name, "Kitchen, Island")
T.eq("in this driver's room", added[1] and added[1].room, 7)
local pointed
for _, s in ipairs(sentTo) do
  if s.id == (added[1] and added[1].id) and s.command == "UPDATE_PROPERTY" then
    pointed = s.params
  end
end
T.eq("given the device's IP Address", pointed, { Name = "IP Address", Value = "192.0.2.12" })
T.eq("and once added, Device leaves it out", items(), {
  "(Select)",
  " --  Refresh List",
  "Porch Light (192.0.2.10)",
  "shellyspot-0a1b2c (192.0.2.20) Gen1 not yet supported",
})

T.section("the name when the device has none")
local Finder = require("shelly.finder")
local function nameOf(id, gen, app, name)
  return Finder.nameFor({ id = id, mac = id:match("%-(%x+)$"):lower(), gen = gen, app = app, name = name })
end
T.eq("the product name and the end of the MAC", Finder.nameFor(GARAGE), "Shelly Pro 2 00BEEF")
T.eq("a Gen4 model", nameOf("shelly2pmg4-0200001a2b3c", 4, "S2PMG4"), "Shelly 2PM Gen4 1A2B3C")
T.eq("a Gen3 model", nameOf("shellyhtg3-02000000c0de", 3, "HTG3"), "Shelly H&T Gen3 00C0DE")
T.eq("a Gen2 model", nameOf("shellyplus1pm-02000000c0de", 2, "Plus1PM"), "Shelly Plus 1PM 00C0DE")
T.eq("two of one model differ", nameOf("shelly2pmg4-02000034a945", 4, "S2PMG4"), "Shelly 2PM Gen4 34A945")
T.eq("a Gen1 model, by its host name", nameOf("shellyswitch25-02000000B001", 1), "Shelly 2.5 00B001")
T.eq("a Gen1 host name with a dash", nameOf("shellyplug-s-0200000A1B2C", 1), "Shelly Plug S 0A1B2C")
T.eq(
  "a Gen1 model goes by its host name, not the app name it announces",
  nameOf("shellydimmer2-0200004D5E6F", 1, "dimmer-l51"),
  "Shelly Dimmer 2 4D5E6F"
)
T.eq("as an RGBW2 does", nameOf("shellyrgbw2-020000123456", 1, "rgbw2"), "Shelly RGBW2 123456")
T.eq("and a 2.5", nameOf("shellyswitch25-020000D40517", 1, "switch25"), "Shelly 2.5 D40517")
T.eq(
  "a Gen1 host name with a short MAC",
  Finder.nameFor({ id = "shellydw2-0A1B2C", gen = 1 }),
  "Shelly Door/Window 2 0A1B2C"
)
T.eq("a model not seen yet", nameOf("shelly1pmg5-02000000c0de", 5, "S1PMG5"), "Shelly 1PM Gen5 00C0DE")
T.eq("an app name with no known part", nameOf("shellynew-02000000c0de", 2, "NewThing"), "Shelly NewThing 00C0DE")
T.eq("an empty app name", nameOf("shellyx-02000000c0de", 2, ""), "Shelly 00C0DE")
T.eq("a Gen1 model the driver doesn't connect to", nameOf("shellyspot-0200000a1b2c", 1), "Shelly 0A1B2C")
T.eq("without a model", Finder.nameFor({ id = "shellyx-02000000abcd", mac = "02000000abcd", gen = 2 }), "Shelly 00ABCD")
T.eq("the device's own name wins", nameOf("shelly2pmg4-0200001a2b3c", 4, "S2PMG4", "Porch"), "Porch")

T.section("every Gen1 model has a product name")
local Gen1 = require("shelly.gen1")
local Models = require("shelly.models")
local unnamed, unmapped = {}, {}
for model, app in pairs(Gen1.MODELS) do
  if not Models.name(app) then
    unnamed[#unnamed + 1] = model
  end
end
for prefix, model in pairs(Gen1.PREFIXES) do
  if not Gen1.MODELS[model] then
    unmapped[#unmapped + 1] = prefix
  end
end
T.eq("each type's app name is listed", unnamed, {})
T.eq("each host name prefix names a type", unmapped, {})
T.eq("a host name gives its app name", Gen1.appOfId("shellyswitch25-02000000B001"), "Shelly25")
T.eq("an unknown host name gives none", Gen1.appOfId("shellyspot-0a1b2c"), nil)
T.truthy("a listed host name is supported", Gen1.supportedId("shellydimmer2-02000000B001"))
T.falsy("an unknown one is not", Gen1.supportedId("shellyspot-0a1b2c"))
T.eq("no app name gives no product name", Models.name(nil), nil)
T.eq("a Gen1 app name keeps its listed name", Models.name("Shelly25"), "2.5")
T.eq("as does one that ends like a generation", Models.name("ShellyRGBW2"), "RGBW2")

T.section("a later model's name is built from its app name")
local BUILT = {
  Plus1 = "Plus 1",
  Plus1PM = "Plus 1PM",
  Plus2PM = "Plus 2PM",
  Plus1Mini = "Plus 1 Mini",
  Plus1PMMini = "Plus 1PM Mini",
  PlusPMMini = "Plus PM Mini",
  PlusI4 = "Plus i4",
  PlusPlugS = "Plus Plug S",
  PlugUS = "Plus Plug US",
  PlusPlugIT = "Plus Plug IT",
  PlusPlugUK = "Plus Plug UK",
  PlusWallDimmer = "Plus Wall Dimmer",
  Plus10V = "Plus 0-10V Dimmer",
  PlusRGBWPM = "Plus RGBW PM",
  PlusUni = "Plus Uni",
  PlusHT = "Plus H&T",
  PlusSmoke = "Plus Smoke",
  Pro1 = "Pro 1",
  Pro1PM = "Pro 1PM",
  Pro2 = "Pro 2",
  Pro2PM = "Pro 2PM",
  Pro3 = "Pro 3",
  Pro4PM = "Pro 4PM",
  ProDimmer1PM = "Pro Dimmer 1PM",
  ProDimmer2PM = "Pro Dimmer 2PM",
  ProRGBWWPM = "Pro RGBWW PM",
  ProDualCoverPM = "Pro Dual Cover PM",
  ProEM = "Pro EM",
  Pro3EM = "Pro 3EM",
  BluGw = "BLU Gateway",
  S1G3 = "1 Gen3",
  S1PMG3 = "1PM Gen3",
  S2PMG3 = "2PM Gen3",
  Mini1G3 = "1 Mini Gen3",
  Mini1PMG3 = "1PM Mini Gen3",
  MiniPMG3 = "PM Mini Gen3",
  I4G3 = "i4 Gen3",
  PlugSG3 = "Plug S Gen3",
  DimmerG3 = "Dimmer Gen3",
  HTG3 = "H&T Gen3",
  EMG3 = "EM Gen3",
  ["3EMG3"] = "3EM Gen3",
  S3EMG3 = "3EM Gen3",
  BluGwG3 = "BLU Gateway Gen3",
  S1G4 = "1 Gen4",
  S1PMG4 = "1PM Gen4",
  S2PMG4 = "2PM Gen4",
  Mini1G4 = "1 Mini Gen4",
  Mini1PMG4 = "1PM Mini Gen4",
  DimmerG4 = "Dimmer Gen4",
  DimmerG4US = "Dimmer Gen4 US",
  FloodSensorG4 = "Flood Gen4",
  PresenceG4 = "Presence Gen4",
  PresenceG4ZB = "Presence Gen4",
  -- Not seen yet.
  S1PMG5 = "1PM Gen5",
  Mini1PMG5 = "1PM Mini Gen5",
  Plus1G5 = "Plus 1 Gen5",
  S2PMG4UL = "2PM Gen4 UL",
  PowerStripG4 = "PowerStrip Gen4",
  ProbeG4 = "Probe Gen4",
  MiniatureG4 = "Miniature Gen4",
  Sensor = "Sensor",
  NewThing = "NewThing",
  Plus = "Plus",
  Pro = "Pro",
  Mini = "Mini",
  G4 = "G4",
  [""] = "",
}
local wrong = {}
for app, name in pairs(BUILT) do
  local got = Models.name(app)
  if got ~= name then
    wrong[#wrong + 1] = string.format("%s: %s, not %s", app, tostring(got), name)
  end
end
table.sort(wrong)
T.eq("every app name gives its product name", wrong, {})
T.eq("a number gives none", Models.name(4), nil)

T.section("several missing devices are spaced")
network = {
  GARAGE,
  KITCHEN,
  {
    key = "020000001234",
    id = "shellyplusi4-020000001234",
    mac = "020000001234",
    ip = "192.0.2.13",
    port = 80,
    gen = 2,
    app = "PlusI4",
  },
}
ShimSetDevices({ [ME] = { deviceName = "Porch Light", driverFileName = "example.c4z", roomId = 7 } })
T.capture(function()
  ExecuteCommand("Find_and_Add_Shellys", {})
end)
T.eq("first add asked", ShimPendingAdds(), 1)
T.capture(function()
  ShimAnswerAdds()
end)
clock.run(4999)
T.eq("the next waits for the spacing", ShimPendingAdds(), 0)
clock.run(1)
T.eq("then it is asked", ShimPendingAdds(), 1)
local _, _, done = T.capture(function()
  ShimAnswerAdds()
  clock.run(5000)
  ShimAnswerAdds()
end)
T.contains("reports the count", done, "Added 3 Shelly driver(s), 0 failed, 0 skipped")
T.eq("no errors along the way", clock.errors, {})

T.section("nothing missing")
local _, _, none = T.capture(function()
  ExecuteCommand("Find_and_Add_Shellys", {})
end)
T.contains("says so", none, "already has a driver")
T.eq("adds nothing", ShimPendingAdds(), 0)

T.section("a device another driver adds meanwhile is skipped")
do
  local BASEMENT = {
    key = "020000005678",
    id = "shellyplus2pm-020000005678",
    mac = "020000005678",
    ip = "192.0.2.14",
    port = 80,
    gen = 2,
    app = "Plus2PM",
  }
  local ATTIC = {
    key = "02000000abcd",
    id = "shellyplus1-02000000abcd",
    mac = "02000000abcd",
    ip = "192.0.2.15",
    port = 80,
    gen = 2,
    app = "Plus1",
  }
  network = { BASEMENT, ATTIC }
  ShimSetDevices({ [ME] = { deviceName = "Porch Light", driverFileName = "example.c4z", roomId = 7 } })
  T.capture(function()
    ExecuteCommand("Find_and_Add_Shellys", {})
  end)
  T.eq("the first is asked", ShimPendingAdds(), 1)
  T.capture(function()
    ShimAnswerAdds()
  end)
  -- Another Shelly driver's Find and Add adds the attic's driver during the spacing.
  ShimSetDevices({
    [ME] = { deviceName = "Porch Light", driverFileName = "example.c4z", roomId = 7 },
    [600] = { deviceName = "Attic", driverFileName = "example.c4z", roomId = 4 },
  })
  deviceProps[600] = { ["IP Address"] = "192.0.2.15", ["MAC Address"] = "" }
  local _, _, out = T.capture(function()
    clock.run(5000)
  end)
  T.eq("the attic isn't added twice", ShimPendingAdds(), 0)
  T.contains("reports the skip", out, "Added 1 Shelly driver(s), 0 failed, 1 skipped")
end

T.section("an add the controller refuses or never answers counts as failed")
do
  network = {
    {
      key = "02000000aaaa",
      id = "shellyplus1-02000000aaaa",
      mac = "02000000aaaa",
      ip = "192.0.2.16",
      port = 80,
      gen = 2,
    },
  }
  ShimSetDevices({ [ME] = { deviceName = "Porch Light", driverFileName = "example.c4z", roomId = 7 } })
  ShimSetDriverFiles({})
  local _, _, refused = T.capture(function()
    ExecuteCommand("Find_and_Add_Shellys", {})
    ShimAnswerAdds()
  end)
  T.contains("a refused add", refused, "Added 0 Shelly driver(s), 1 failed")
  ShimSetDriverFiles({ "example.c4z" })
  T.capture(function()
    ExecuteCommand("Find_and_Add_Shellys", {})
  end)
  local _, _, late = T.capture(function()
    clock.run(30000)
  end)
  T.contains("no answer in 30 s", late, "Added 0 Shelly driver(s), 1 failed")
  T.capture(function()
    ShimAnswerAdds()
  end)
end

T.section("destroyed")
local searchStopped = false
Discovery.stop = function()
  searchStopped = true
end
OnDriverDestroyed()
T.falsy("no follow timer left", Timer["ShellyFollow"] ~= nil)
T.truthy("a search under way is ended", searchStopped)

clock.restore()
T.finish()
