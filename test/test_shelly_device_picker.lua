-- Tests for drivers/shelly/driver.lua's Device picker and following a device to a new address by
-- its MAC.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_device_picker.lua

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
local searches = 0
Discovery.search = function()
  searches = searches + 1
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
local CELLAR = { key = "shelly1-0a1b2c", id = "shelly1-0a1b2c", ip = "192.0.2.20", port = 80, gen = 1 }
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
  "Porch Light (192.0.2.10)",
  "shellypro2-02000000beef (192.0.2.11)",
  "Kitchen  Island (192.0.2.12)",
  "shelly1-0a1b2c (192.0.2.20) Gen1 not yet supported",
})
T.eq("idle item selected", Properties["Device"], "(Select)")

T.section("picking a Gen1 device")
T.capture(function()
  Properties["Device"] = "shelly1-0a1b2c (192.0.2.20) Gen1 not yet supported"
  OnPropertyChanged("Device")
end)
T.eq("IP Address left alone", Properties["IP Address"], "")
T.eq("back to the idle item", Properties["Device"], "(Select)")
T.eq("nothing opened", socket(), nil)

T.section("picking a device")
local persist = require("lib.persist")
T.capture(function()
  Properties["Device"] = "shellypro2-02000000beef (192.0.2.11)"
  OnPropertyChanged("Device")
end)
T.eq("sets IP Address", Properties["IP Address"], "192.0.2.11")
T.eq("remembers its MAC", persist:get("ShellyMac"), "02000000beef")
T.eq("connects there", socket() and socket().url, "ws://192.0.2.11/rpc")
T.eq("back to the idle item", Properties["Device"], "(Select)")

T.section("following the device to a new address")
do
  local s = socket()
  s.established(s)
  s:reply({ id = GARAGE.id, mac = "02000000BEEF", gen = 2, app = "Pro2", ver = "1.4.4" })
  s:reply({ sys = {} })
  s:reply({ wifi = { rssi = -60 } })
  T.eq("connected", Properties["Connection Status"], "Connected")
  network = { PORCH, { key = GARAGE.key, id = GARAGE.id, mac = GARAGE.mac, ip = "192.0.2.41", port = 80, gen = 2 } }
  local before = searches
  s.offline(s)
  T.eq("losing it searches", searches, before + 1)
  T.eq("IP Address follows the MAC", Properties["IP Address"], "192.0.2.41")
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

T.section("destroyed")
OnDriverDestroyed()
T.falsy("no follow timer left", Timer["ShellyFollow"] ~= nil)

clock.restore()
T.finish()
