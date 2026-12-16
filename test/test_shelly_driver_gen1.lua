-- Tests for drivers/shelly/driver.lua with a Gen1 Shelly: an address whose /shelly says Gen1
-- moves the driver to HTTP, its relays and buttons get their connections, the output commands
-- become Gen1 requests, CoIoT and action URLs read it again, and the generation is kept.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_gen1.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local JSON = require("JSON")
local deferred = require("deferred")

require("shelly.discovery").openUdp = function()
  return nil
end

-- Every HTTP request, answered by the test as the device.
local requests = {}
package.loaded["lib.http"] = {
  get = function(_, url, headers)
    local d = deferred.new()
    requests[#requests + 1] = { url = url, headers = headers, d = d }
    return d
  end,
}
local function answer(pattern, body, code)
  for _, r in ipairs(requests) do
    if not r.done and r.url:find(pattern) then
      r.done = true
      if code then
        r.d:reject({ code = code, error = "HTTP " .. code })
      else
        r.d:resolve({ code = 200, body = body })
      end
      return r
    end
  end
  error("no request for " .. pattern)
end
local function waiting(pattern)
  for _, r in ipairs(requests) do
    if not r.done and r.url:find(pattern) then
      return r
    end
  end
end

-- The Gen2 connection's WebSocket, which tries while the generation isn't known.
local sockets = {}
local FakeSocket = {}
FakeSocket.__index = FakeSocket
for _, name in ipairs({
  "SetEstablishedFunction",
  "SetProcessMessageFunction",
  "SetOfflineFunction",
  "SetClosedByRemoteFunction",
}) do
  FakeSocket[name] = function(self, f)
    self[name:match("^Set(.+)Function$")] = f
  end
end
function FakeSocket:Start() end
function FakeSocket:Send(text)
  self.lastId = JSON:decode(text).id
end
function FakeSocket:reply(result)
  self.ProcessMessage(self, JSON:encode({ id = self.lastId, src = "dev", result = result }))
end
function FakeSocket:delete(onComplete)
  self.deleted = true
  if onComplete then
    onComplete()
  end
end
package.loaded["drivers-common-public.module.websocket"] = {
  new = function(_, url)
    local s = setmetatable({ url = url, buf = "" }, FakeSocket)
    sockets[#sockets + 1] = s
    return s
  end,
}

local servers, destroyed = {}, {}
function C4:CreateServer(port, _, udp, identifier)
  servers[#servers + 1] = { port = port, udp = udp, identifier = identifier }
  return true
end
function C4:DestroyServer(port)
  destroyed[#destroyed + 1] = port
end
function C4:GetControllerNetworkAddress()
  return "192.0.2.1"
end
local visible = {}
function C4:SetPropertyAttribs(name, attrib)
  visible[name] = attrib == 0
end
local lists = {}
function C4:UpdatePropertyList(name, value)
  lists[name] = value
end

local proxied = {}
function C4:SendToProxy(idBinding, command)
  proxied[#proxied + 1] = { id = idBinding, command = command }
end
local function lastTo(id)
  for i = #proxied, 1, -1 do
    if proxied[i].id == id then
      return proxied[i].command
    end
  end
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.21"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local SHELLY =
  { type = "SHSW-25", mac = "02000000B001", auth = false, fw = "20230913-112003/v1.14.0-gcb84623", num_meters = 2 }
local SETTINGS = {
  device = { hostname = "shellyswitch25-02000000B001" },
  mode = "relay",
  relays = { { name = "Ceiling", btn_type = "toggle" }, { btn_type = "momentary" } },
  coiot = { enabled = true, peer = "" },
}
local function status(on, count)
  return {
    relays = { { ison = on == true }, { ison = false } },
    meters = { { power = 0, total = 0 }, { power = 0, total = 0 } },
    inputs = { { input = 0, event = "", event_cnt = 0 }, { input = 0, event = "S", event_cnt = count or 0 } },
    wifi_sta = { ip = "192.0.2.21", rssi = -50 },
    uptime = 10,
  }
end

function C4:UpdateProperty(name, value)
  Properties[name] = value
end

local bindings = require("lib.bindings")
local persist = require("lib.persist")
local KEY = "0123456789abcdef0123456789abcdef"
persist:set("ShellyWebhookSecret", KEY, true)

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)

T.section("an address whose /shelly says Gen1")
T.truthy("loads and starts", ok, err)
T.falsy("Username hidden until the device is known to be Gen1", visible["Username"])
T.eq("the Gen2 connection tries meanwhile", sockets[1] and sockets[1].url, "ws://192.0.2.21/rpc")
local probe = answer("/shelly$", SHELLY)
T.eq("the device is asked its generation", probe.url, "http://192.0.2.21/shelly")
T.truthy("the Gen2 attempt is dropped", sockets[1].deleted)
T.eq("the Gen1 connection reads /shelly", waiting("/shelly$") ~= nil, true)
answer("/shelly$", SHELLY)
answer("/settings$", SETTINGS)
answer("/status$", status(false))
T.eq("connected", Properties["Driver Status"], "Connected")
T.eq("model", Properties["Model"], "Shelly25 (Gen1)")
T.eq("firmware", Properties["Firmware"], "1.14.0")
T.eq("the generation is kept", persist:get("ShellyGen"), 1)
T.truthy("Username shown", visible["Username"])
T.truthy("Device Mode shown for a device with modes", visible["Device Mode"])
T.eq("the MAC learned", persist:get("ShellyMac"), "02000000b001")

T.section("connections")
local relay0 = bindings:getDynamicBinding("relay", "switch:0")
local button = bindings:getDynamicBinding("button", "input:1")
local contact = bindings:getDynamicBinding("contact", "input:0")
T.truthy("a relay per output", relay0 and bindings:getDynamicBinding("relay", "switch:1"))
T.truthy("a button link for the momentary input, a contact for the toggle", button and contact)
T.falsy("a device that multicasts keeps multicasting", waiting("coiot_peer"))
T.eq("CoIoT Peer shows it", Properties["CoIoT Peer"], "multicast")
T.truthy("CoIoT Peer shown", visible["CoIoT Peer"])
local udp
for _, server in ipairs(servers) do
  if server.udp then
    udp = server
  end
end
T.truthy("on a UDP listener", udp and udp.udp == true and udp.identifier == "shelly-coiot")

T.section("Gen1: Use This Controller for Updates")
T.contains(
  "is in Device Specific Actions on a Gen1",
  lists["Device Specific Actions"],
  "Gen1: Use This Controller for Updates"
)
T.eq(
  "and Execute Action lists the same actions",
  "(Select)," .. table.concat(GetCommandParamList("Execute Action", "Action"), ","),
  lists["Device Specific Actions"]
)
OPC.Device_Specific_Actions("Gen1: Use This Controller for Updates")
T.contains("sets this controller as the peer", waiting("coiot_peer").url, "coiot_peer=192.0.2.1%3A" .. udp.port)
local peered = {}
for k, v in pairs(SETTINGS) do
  peered[k] = v
end
peered.coiot = { enabled = true, peer = "192.0.2.1:" .. udp.port }
answer("coiot_peer", peered)
T.eq("CoIoT Peer says a restart is needed", Properties["CoIoT Peer"], "192.0.2.1:" .. udp.port .. ", after a restart")

T.section("commands")
ExecuteCommand("Turn_Output_On", { Output = "Output 1" })
local cmd = answer("/relay/", { ison = true })
T.eq("a Gen1 request", cmd.url, "http://192.0.2.21/relay/0?turn=on")
answer("/status$", status(true))
T.eq("the new state reaches its relay", lastTo(relay0.bindingId), "CLOSED")

T.section("a change at the wall right after two commands that end where they began")
do
  ExecuteCommand("Turn_Output_Off", { Output = "Output 1" })
  ExecuteCommand("Turn_Output_On", { Output = "Output 1" })
  answer("/relay/", { ison = false })
  answer("/relay/", { ison = true })
  answer("/status$", status(true))
  T.eq("the relay ends on", lastTo(relay0.bindingId), "CLOSED")
  T.falsy("and is read no more", waiting("/status$"))
  OnServerDataIn(1, '\80\30\0\9\255{"G":[[0,1101,0]]}', "192.0.2.21", "5683", "shelly-coiot")
  answer("/status$", status(false))
  T.eq("the wall's off shows at once", lastTo(relay0.bindingId), "OPENED")
  ExecuteCommand("Toggle_Output", { Output = "Output 1" })
  T.contains("and Toggle Output changes it", answer("/relay/", { ison = true }).url, "turn=toggle")
  answer("/status$", status(true))
  T.eq("to on", lastTo(relay0.bindingId), "CLOSED")
end

T.section("CoIoT")
OnServerDataIn(1, '\80\30\0\0\255{"G":[[0,1101,1]]}', "192.0.2.21", "5683", "shelly-coiot")
T.truthy("a datagram reads /status", waiting("/status$"))
answer("/status$", status(true, 1))
T.eq("a press reaches the button link", lastTo(button.bindingId), "DO_CLICK")
OnServerDataIn(1, '\80\30\0\1\255{"G":[[0,1101,0]]}', "192.0.2.21", tostring(udp.port), nil)
T.truthy("with no identifier, by the listener's port", waiting("/status$"))
answer("/status$", status(true, 1))
OnServerDataIn(1, '\80\30\0\2\255{"G":[[0,1101,1]]}', "192.0.2.21", "5683", nil)
T.truthy("or the device's CoIoT port", waiting("/status$"))
answer("/status$", status(true, 1))

T.section("an action URL")
local function hook(k)
  OnServerDataIn(7, "GET /gen1?m=02000000b001&k=" .. k .. " HTTP/1.1\r\nHost: x\r\n\r\n", "192.0.2.21", "40001", nil)
end
hook("wrong")
T.falsy("without the driver's key reads nothing", waiting("/status$"))
hook(KEY)
T.truthy("with it reads /status", waiting("/status$"))
answer("/status$", status(true, 1))

T.section("a search on a controller that passes no identifier")
do
  local Discovery = require("shelly.discovery")
  local openUdp = Discovery.openUdp
  Discovery.openUdp = function()
    return {
      settimeout = function() end,
      setsockname = function() end,
      sendto = function(_, data)
        return #data
      end,
      receivefrom = function() end,
      close = function() end,
    }
  end
  -- A Gen1 Shelly's answer, as it comes in on the mDNS port: one PTR record.
  local service, id = "\5_http\4_tcp\5local\0", "shellyswitch25-02000000B055"
  local target = string.char(#id) .. id .. service
  local data = "\0\0\132\0\0\0\0\1\0\0\0\0" .. service .. "\0\12\0\1\0\0\0\120\0" .. string.char(#target) .. target
  T.capture(function()
    OPC.Device(" --  Refresh List")
    OnServerDataIn(1, data, "192.0.2.55", "5353", nil)
    hook(KEY)
    for _ = 1, 10 do
      ShimFireTimers("ShellyDiscovery")
    end
  end)
  T.contains("finds a Gen1 Shelly", lists["Device"], id .. " (192.0.2.55)")
  T.truthy("and an action URL's call meanwhile still reads /status", waiting("/status$"))
  answer("/status$", status(true, 1))
  local _, _, out = T.capture(function()
    OPC.Device(" --  Refresh List")
    OnServerStatusChanged(5353, "OFFLINE")
    for _ = 1, 10 do
      ShimFireTimers("ShellyDiscovery")
    end
  end)
  T.contains("one the controller refuses the port late says what it may miss", out, "a Gen1 Shelly may be missing")
  Discovery.openUdp = openUdp
end

T.section("another Shelly at its address")
do
  local Discovery = require("shelly.discovery")
  local found, searches = {}, 0
  local search = Discovery.search
  Discovery.search = function()
    searches = searches + 1
    return deferred.new():resolve(found)
  end
  Properties["Password"] = "pw"
  OnPropertyChanged("Password")
  local others = {
    { "one with a password", { type = "SHSW-1", mac = "02000000B0FF", auth = true } },
    { "one the driver doesn't connect to", { type = "SHSPOT-1", mac = "02000000B0FF", auth = false } },
  }
  for i, other in ipairs(others) do
    local name, ip = other[1] .. ": ", "192.0.2." .. (21 + i)
    answer("/shelly$", SHELLY)
    T.contains(
      name .. "the driver's own gets the login",
      answer("/settings$", SETTINGS).headers.Authorization,
      "Basic "
    )
    answer("/status$", status(false))
    T.eq(name .. "connected", Properties["Driver Status"], "Connected")
    found = {}
    requests = {}
    for _ = 1, 3 do
      ShimFireTimers("ShellyGen1Poll")
      answer("/status$", nil, 0)
    end
    ShimFireTimers("ShellyGen1Reconnect")
    local before, asked = searches, #requests
    T.eq(name .. "asked who it is without a login", answer("/shelly$", other[2]).headers.Authorization, nil)
    T.eq(name .. "and nothing more", #requests, asked)
    T.eq(
      name .. "Driver Status names it",
      Properties["Driver Status"],
      "A different Shelly (02:00:00:00:B0:FF) answers at this address"
    )
    T.eq(name .. "the driver's is looked for at once", searches, before + 1)
    found =
      { { key = "02000000b001", id = SETTINGS.device.hostname, mac = "02000000b001", ip = ip, port = 80, gen = 1 } }
    ShimFireTimers("ShellyFollow")
    T.eq(name .. "and followed once found", Properties["IP Address"], ip)
  end
  local function connectOwn()
    answer("/shelly$", SHELLY)
    answer("/settings$", SETTINGS)
    local own = status(false)
    own.mac, own.uptime = SHELLY.mac, 5000
    answer("/status$", own)
    T.eq("the driver's own is connected", Properties["Driver Status"], "Connected")
    found, requests = {}, {}
  end
  --- The requests that only the driver's own Shelly may get.
  local function setAnything()
    for _, r in ipairs(requests) do
      if r.url:find("coiot_peer") or r.url:find("/settings") or r.url:find("turn=") then
        return r.url
      end
    end
  end
  local OTHER = { type = "SHSW-25", mac = "02000000B0FF", auth = false, fw = SHELLY.fw, num_meters = 2 }
  local LOCKED = { type = "SHSW-25", mac = "02000000B0FF", auth = true, fw = SHELLY.fw, num_meters = 2 }
  for i, case in ipairs({
    {
      "one that started before the driver's own",
      OTHER,
      function()
        local reading = status(true)
        reading.mac, reading.uptime = OTHER.mac, 90000
        ShimFireTimers("ShellyGen1Poll")
        answer("/status$", reading)
      end,
    },
    {
      "one that started since",
      OTHER,
      function()
        local reading = status(true)
        reading.mac, reading.uptime = OTHER.mac, 50
        ShimFireTimers("ShellyGen1Poll")
        answer("/status$", reading)
      end,
    },
    {
      "one that refuses the login of a poll",
      LOCKED,
      function()
        ShimFireTimers("ShellyGen1Poll")
        answer("/status$", nil, 401)
      end,
    },
    {
      "one that refuses the login of a command",
      LOCKED,
      function()
        ExecuteCommand("Turn_Output_On", { Output = "Output 1" })
        answer("/relay/", nil, 401)
        table.remove(requests, 1)
      end,
    },
    {
      "one that answers Refresh Device",
      OTHER,
      function()
        ExecuteCommand("Refresh_Device", {})
        T.eq("asked who it is without a login", answer("/shelly$", OTHER).headers.Authorization, nil)
      end,
    },
  }) do
    local name, ip = case[1] .. ", between two reads: ", "192.0.2." .. (60 + i)
    connectOwn()
    local fired = {}
    local fire = C4.FireEventByID
    function C4:FireEventByID(id)
      fired[#fired + 1] = id
    end
    local before = searches
    case[3]()
    T.eq(name .. "asked who it is without a login", answer("/shelly$", case[2]).headers.Authorization, nil)
    C4.FireEventByID = fire
    T.eq(
      name .. "Driver Status names it",
      Properties["Driver Status"],
      "A different Shelly (02:00:00:00:B0:FF) answers at this address"
    )
    T.eq(name .. "Disconnected fires, as the driver's own was connected", fired, { 2 })
    T.eq(name .. "its settings are neither read nor changed", setAnything(), nil)
    ExecuteCommand("Turn_Output_On", { Output = "Output 1" })
    T.eq(name .. "and its output isn't switched", setAnything(), nil)
    T.eq(name .. "the driver's is looked for at once", searches, before + 1)
    found =
      { { key = "02000000b001", id = SETTINGS.device.hostname, mac = "02000000b001", ip = ip, port = 80, gen = 1 } }
    ShimFireTimers("ShellyFollow")
    T.eq(name .. "and followed once found", Properties["IP Address"], ip)
  end
  answer("/shelly$", SHELLY)
  answer("/settings$", nil, 401)
  T.eq("a refusal from the driver's own shows", Properties["Driver Status"], "Username or Password Incorrect")
  T.falsy("and it isn't looked for", Timer["ShellyFollow"] ~= nil)

  requests = {}
  Properties["Password"] = ""
  OnPropertyChanged("Password")
  answer("/shelly$", SHELLY)
  answer("/settings$", SETTINGS)
  answer("/status$", status(false))
  requests = {}
  -- One with a short id gives only the end of its MAC; the one before it in the list has another.
  found = {
    { key = "shellyswitch25-00b002", id = "shellyswitch25-00B002", ip = "192.0.2.51", port = 80, gen = 1 },
    { key = "shellyswitch25-00b001", id = "shellyswitch25-00B001", ip = "192.0.2.50", port = 80, gen = 1 },
  }
  for _ = 1, 3 do
    ShimFireTimers("ShellyGen1Poll")
    answer("/status$", nil, 0)
  end
  T.eq("a Shelly with a short id is followed too", Properties["IP Address"], "192.0.2.50")
  T.truthy("and connected to", waiting("192.0.2.50/shelly$"))
  Discovery.search = search
  requests = {}
end

T.section("the generation is forgotten with a typed address")
T.capture(function()
  -- As pasted, with a space after it, which the request mustn't carry.
  Properties["IP Address"] = "192.0.2.30 "
  OnPropertyChanged("IP Address")
end)
T.eq("forgotten", persist:get("ShellyGen"), nil)
T.falsy("and with it what followed from it: Username hides until the Shelly there is known", visible["Username"])
T.truthy("asked again", waiting("192.0.2.30/shelly$"))
answer("192.0.2.30/shelly$", { id = "shellyplus1-02000000c0de", gen = 2, app = "Plus1", mac = "02000000C0DE" })
T.eq("a Gen2 answer keeps the Gen2 connection", sockets[#sockets].url, "ws://192.0.2.30/rpc")
T.eq("and remembers it", persist:get("ShellyGen"), 2)
T.falsy("Username hidden", visible["Username"])
local function closed(port)
  for _, p in ipairs(destroyed) do
    if p == port then
      return true
    end
  end
  return false
end
T.truthy("the CoIoT listener is closed on a switch to Gen2", closed(udp.port))

T.section("a Gen1 Shelly at a later one's address")
do
  local PLUS1 = { id = "shellyplus1-02000000c0de", gen = 2, app = "Plus1", mac = "02000000C0DE", ver = "1.4.4" }
  local OTHER = { type = "SHSW-25", mac = "02000000B0FF", auth = false }
  local named = "A different Shelly (02:00:00:00:B0:FF) answers at this address"
  local function connectPlus1()
    local s = sockets[#sockets]
    s.Established(s)
    s:reply(PLUS1)
    s:reply({ sys = {} })
    s:reply({})
    T.eq("the driver's own is connected", Properties["Driver Status"], "Connected")
    requests = {}
  end
  connectPlus1()
  for _ = 1, 3 do
    local s = sockets[#sockets]
    s.Offline(s)
    ShimFireTimers("ShellyReconnect")
  end
  answer("/shelly$", OTHER)
  T.eq("is named", Properties["Driver Status"], named)
  T.eq("the driver's own keeps its generation", persist:get("ShellyGen"), 2)
  T.falsy("and Username stays hidden", visible["Username"])
  T.falsy("the other one is asked nothing more", waiting("/"))
  for _, try in ipairs({
    {
      "the next try",
      function()
        ShimFireTimers("ShellyWrongDevice")
      end,
    },
    {
      "Refresh Device",
      function()
        ExecuteCommand("Refresh_Device", {})
      end,
    },
  }) do
    try[2]()
    answer("/shelly$", OTHER)
    T.eq(try[1] .. " asks who answers at once, so names it still", Properties["Driver Status"], named)
    T.truthy("and lets go of it", sockets[#sockets].deleted)
  end
  ShimFireTimers("ShellyWrongDevice")
  connectPlus1()

  -- One that accepts only encrypted connections answers /shelly with a redirect too, so never says who it is there.
  local s = sockets[#sockets]
  s.Offline(s)
  ShimFireTimers("ShellyReconnect")
  s = sockets[#sockets]
  s.upgradeAnswer = "HTTP/1.1 307 Temporary Redirect\r\nLocation: https://192.0.2.30/rpc\r\n\r\n"
  s.Offline(s)
  connectPlus1()
  T.eq("encrypted now", Properties["Encrypted Connection"], "Yes")
  for _ = 1, 3 do
    s = sockets[#sockets]
    s.Offline(s)
    ShimFireTimers("ShellyReconnect")
  end
  answer("/shelly$", OTHER)
  T.eq("named after an encrypted one too", Properties["Driver Status"], named)
  ShimFireTimers("ShellyWrongDevice")
  answer("/shelly$", nil, 307)
  T.eq("which is tried encrypted", sockets[#sockets].url, "wss://192.0.2.30/rpc")
  connectPlus1()
end

T.section("the CoIoT listener is closed with the driver")
destroyed = {}
T.capture(function()
  Properties["IP Address"] = "192.0.2.21"
  OnPropertyChanged("IP Address")
end)
answer("192.0.2.21/shelly$", SHELLY)
answer("/shelly$", SHELLY)
answer("/settings$", SETTINGS)
answer("/status$", status(false))
local again
for _, server in ipairs(servers) do
  if server.udp then
    again = server
  end
end
T.truthy("listening again for Gen1", again and not closed(again.port))
T.eq("connected", Properties["Driver Status"], "Connected")
local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end
OnDriverDestroyed()
T.truthy("closed when the driver goes", closed(again.port))
T.eq("which fires no Disconnected, as the Shelly lost nothing", fired, {})

T.section("the webhook key")
ShimPersistLand()
T.eq("is kept encrypted", C4:PersistGetValue("ShellyWebhookSecret", true), KEY)
T.truthy("never as it is", C4:PersistGetValue("ShellyWebhookSecret") ~= KEY)

T.finish()
