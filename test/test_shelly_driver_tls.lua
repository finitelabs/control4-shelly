-- Tests for drivers/shelly/driver.lua with a Shelly that accepts only encrypted connections: the
-- port it takes them on is kept across a restart, shown in Encrypted Connection, given by a found
-- device, and forgotten when the installer types another address.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_tls.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local JSON = require("JSON")
local deferred = require("deferred")
local Discovery = require("shelly.discovery")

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
function FakeSocket:last()
  return self.sent[#self.sent]
end
function FakeSocket:reply(result)
  self.message(self, JSON:encode({ id = self:last().id, src = "dev", result = result }))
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

-- Found at start: a unit that takes only encrypted connections, as discovery reports it.
local network = {
  {
    key = "02000000a032",
    id = "shelly2pmg4-02000000a032",
    mac = "02000000a032",
    ip = "192.0.2.32",
    port = 80,
    gen = 4,
    app = "S2PMG4",
    tlsPort = 443,
  },
}
local function search()
  return deferred.new():resolve(network)
end
Discovery.search = search

local lists = {}
function C4:UpdatePropertyList(name, value)
  lists[name] = value
end
function C4:UpdateProperty(name, value)
  Properties[name] = value
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = ""
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local INFO = { id = "shelly2pmg4-02000000a030", mac = "02000000A030", gen = 4, app = "S2PMG4", ver = "2.0.0" }

--- @param mac? string The MAC the device reports, INFO's when not given.
local function sync(s, mac)
  s.established(s)
  local info = {}
  for k, v in pairs(INFO) do
    info[k] = v
  end
  info.mac = mac or info.mac
  s:reply(info)
  s:reply({ sys = {} })
  s:reply({ wifi = { rssi = -60 } })
end

local function restart()
  socket().closedByRemote(socket())
  ShimResetEvents()
  ShimRestartDirector()
  return T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
    -- The build loads the driver's modules afresh.
    require("shelly.discovery").search = search
    OnDriverInit()
    ShimLateInit()
  end)
end

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)

T.section("picking a found device that takes only encrypted connections")
local picked
for item in (lists["Device"] or ""):gmatch("[^,]+") do
  if item:find("192.0.2.32", 1, true) then
    picked = item
  end
end
T.truthy("is listed", picked)
UpdateProperty("Device", picked)
OnPropertyChanged("Device")
T.eq("connects over wss without trying plain", socket().url, "wss://192.0.2.32/rpc")
sync(socket(), "02000000A032")
T.eq("and shows the connection is encrypted", Properties["Encrypted Connection"], "Yes")

T.section("after a restart")
do
  local restarted, restartErr = restart()
  T.truthy("loads again", restarted, restartErr)
  T.eq("connects over wss straight away", socket().url, "wss://192.0.2.32/rpc")
end

T.section("a typed address")
UpdateProperty("IP Address", "192.0.2.30")
OnPropertyChanged("IP Address")
T.eq("is tried plain first", socket().url, "ws://192.0.2.30/rpc")
sync(socket())
T.eq("and a plain connection shows as not encrypted", Properties["Encrypted Connection"], "No")

T.section("a unit that redirects to HTTPS")
UpdateProperty("IP Address", "192.0.2.31")
OnPropertyChanged("IP Address")
T.eq("is tried plain first", socket().url, "ws://192.0.2.31/rpc")
socket().buf = "HTTP/1.1 301 Moved Permanently\r\nLocation: https://192.0.2.31/rpc\r\n\r\n"
socket().closedByRemote(socket())
T.eq("then over wss", socket().url, "wss://192.0.2.31/rpc")
sync(socket())
T.eq("connects", Properties["Connection Status"], "Connected")
T.eq("encrypted", Properties["Encrypted Connection"], "Yes")
do
  local restarted, restartErr = restart()
  T.truthy("loads again", restarted, restartErr)
  T.eq("and after a restart connects over wss straight away", socket().url, "wss://192.0.2.31/rpc")
end

T.finish()
