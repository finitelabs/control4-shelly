-- Tests for drivers/shelly/driver.lua with a battery Shelly: Sleeping instead
-- of retrying, webhooks set while it is awake and queued while it sleeps, and
-- a webhook's readings reaching the same variables and connections the
-- WebSocket feeds.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_battery.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local JSON = require("JSON")

require("shelly.discovery").openUdp = function()
  return nil
end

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

-- A controller's servers by port: a port another service holds can't be opened, and a request reaches only an open one.
local servers, sent, listening, taken = {}, {}, {}, {}
function C4:CreateServer(port)
  if taken[port] or listening[port] then
    return false, "Address already in use"
  end
  servers[#servers + 1] = port
  listening[port] = true
  return true
end
function C4:DestroyServer(port)
  if port then
    listening[port] = nil
  else
    listening = {}
  end
end
function C4:ServerSend(handle, data)
  sent[handle] = data
end
function C4:ServerCloseClient() end
function C4:GetControllerNetworkAddress()
  return "192.0.2.1"
end
local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end
function C4:UpdateProperty(name, value)
  Properties[name] = value
end
local hidden = {}
function C4:SetPropertyAttribs(name, attrib)
  hidden[name] = attrib
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.16"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local INFO = { id = "shellyhtg3-02000000a006", mac = "02000000A006", gen = 3, app = "HTG3", ver = "1.6.0" }
local CONFIG = {
  ["temperature:0"] = { id = 0 },
  ["humidity:0"] = { id = 0 },
  ["devicepower:0"] = { id = 0 },
  sys = { sleep = { wakeup_period = 7200 } },
}
local STATUS = {
  ["temperature:0"] = { id = 0, tC = 21.0, tF = 69.8 },
  ["humidity:0"] = { id = 0, rh = 45.0 },
  ["devicepower:0"] = { id = 0, battery = { V = 3.0, percent = 90 }, external = { present = false } },
  wifi = { rssi = -58, sta_ip = "192.0.2.16" },
}

--- Answer the connect sequence on the current socket.
local function sync()
  local s = socket()
  s.established(s)
  s:reply(INFO)
  s:reply(CONFIG)
  s:reply(STATUS)
  return s
end

--- The port the device's webhooks call and the key they carry: those in the URLs the driver set last.
local hookPort, hookKey

--- Answer the webhook calls on a socket from a list of hooks, the way a device does.
local function answerHooks(s, hooks)
  local calls = {}
  local nextId = 100
  while s:last() and s:last().method and s:last().method:match("^Webhook%.") and not s:last().answered do
    local call = s:last()
    call.answered = true
    calls[#calls + 1] = call
    local url = call.params and call.params.urls and call.params.urls[1]
    hookPort = url and tonumber(url:match(":(%d+)/shelly")) or hookPort
    hookKey = url and url:match("[?&]k=(%x+)") or hookKey
    if call.method == "Webhook.List" then
      s:reply({ hooks = hooks, rev = 1 })
    elseif call.method == "Webhook.Create" then
      nextId = nextId + 1
      s:reply({ id = nextId, rev = 2 })
    else
      s:reply({ rev = 2 })
    end
  end
  return calls
end

local function methods(calls)
  local names = {}
  for _, call in ipairs(calls) do
    names[#names + 1] = call.method
  end
  return table.concat(names, ",")
end

--- A webhook from the device, on the port its webhooks call and with their key unless the query has one; nil when
--- nothing listens there.
local nextHandle = 1000
local function webhook(query, address, port)
  port = port or hookPort
  if not listening[port] then
    return nil
  end
  nextHandle = nextHandle + 1
  local handle = nextHandle
  if not query:find("k=", 1, true) then
    query = query .. "&k=" .. hookKey
  end
  local request = "GET /shelly?" .. query .. " HTTP/1.1\r\nHost: 192.0.2.1\r\n\r\n"
  OnServerDataIn(handle, request, address or "192.0.2.16", tostring(port))
  return sent[handle] and sent[handle]:match("^HTTP/1.1 (%d+)")
end

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)
T.eq("the port is hidden for a device not known to sleep", hidden["Webhook Port"], 1)
T.eq("no listener yet", #servers, 0)

T.eq("Device Specific Actions shows for a Shelly not known to sleep", hidden["Device Specific Actions"], 0)

T.section("first wake")
local s = sync()
local foreign = { id = 1, name = "garage", event = "temperature.change", cid = 0, enable = true, urls = { "http://x" } }
local calls = answerHooks(s, { foreign })
T.eq("listens on the driver's port", servers[1], 40000 + C4:GetDeviceID() % 10000)
T.eq("shows the port", Properties["Webhook Port"], tostring(servers[1]))
T.eq("and unhides it", hidden["Webhook Port"], 0)
T.eq("lists, then creates its own", methods(calls), "Webhook.List,Webhook.Create,Webhook.Create")
T.eq("never touches the foreign one", calls[2].params.id, nil)
T.eq(
  "points at the controller",
  calls[3].params.urls[1],
  "http://192.0.2.1:" .. servers[1] .. "/shelly?c=temperature:0&e=change&tC=${ev.tC}&tF=${ev.tF}&k=" .. hookKey
)
T.eq("with the driver's own key", #hookKey, 32)
T.eq("a sleeping Shelly has no Restart Device, so Device Specific Actions hides", hidden["Device Specific Actions"], 1)
T.eq("for its component", calls[3].params.cid, 0)
T.eq("named with the driver's prefix", calls[3].params.name, "c4-" .. C4:GetDeviceID() .. "-temperature0-change")
T.eq("temperature read", Variables["TEMPERATURE_C"], "21")

T.section("asleep")
local lostBefore = #fired
s.closedByRemote(s)
T.eq("shows Sleeping", Properties["Connection Status"], "Sleeping")
T.eq("no reconnect timer", Timer["ShellyReconnect"], nil)
T.eq("keeps the last reading", Variables["TEMPERATURE_C"], "21")
T.eq("fires no Lost Connection", #fired, lostBefore)

T.section("a webhook while asleep")
local sockets0 = #sockets
T.eq("answers the device", webhook("c=temperature:0&e=change&tC=19.5&tF=67.1"), "200")
T.eq("the reading reaches its variable", Variables["TEMPERATURE_C"], "19.5")
T.eq("and wakes the connection", #sockets, sockets0 + 1)
T.eq("refuses one without the driver's key", webhook("c=temperature:0&e=change&tC=5&k=" .. ("0"):rep(32)), "403")
T.eq("which changes nothing", Variables["TEMPERATURE_C"], "19.5")
socket().offline(socket())
T.eq("asleep again when the socket is gone", Properties["Connection Status"], "Sleeping")

T.section("set again after a wake")
webhook("c=humidity:0&e=change&rh=50")
T.eq("humidity read", Variables["HUMIDITY"], "50")
s = sync()
local hooks = {}
for _, call in ipairs(calls) do
  if call.method == "Webhook.Create" then
    hooks[#hooks + 1] = {
      id = #hooks + 2,
      name = call.params.name,
      event = call.params.event,
      cid = call.params.cid,
      enable = true,
      urls = call.params.urls,
    }
  end
end
hooks[#hooks + 1] = foreign
T.eq("already set: lists only", methods(answerHooks(s, hooks)), "Webhook.List")

T.section("a refresh while awake")
EC.Refresh_Device()
T.eq("reads the status", s:last().method, "Shelly.GetStatus")
s:reply(STATUS)
T.eq("and doesn't list the webhooks again", s:last().method, "Shelly.GetStatus")

T.section("a port change while awake")
OPC.Webhook_Port("41500")
calls = answerHooks(s, hooks)
T.eq("points its own at the new port at once", methods(calls), "Webhook.List,Webhook.Update,Webhook.Update")
for _, hook in ipairs(hooks) do
  if hook.name and hook.name:find("^c4%-") then
    for _, call in ipairs(calls) do
      if call.params and call.params.id == hook.id then
        hook.urls = call.params.urls
      end
    end
  end
end

T.section("a port change while the webhooks are being set")
do
  s.message(
    s,
    '{"src":"dev","method":"NotifyEvent","params":{"events":[{"component":"sys","event":"config_changed","cfg_rev":8}]}}'
  )
  s:reply(CONFIG)
  T.eq("lists the webhooks", s:last().method, "Webhook.List")
  s:reply({ hooks = { hooks[2], hooks[3] }, rev = 1 })
  T.eq("creates the missing one", s:last().method, "Webhook.Create")
  OPC.Webhook_Port("41600")
  T.eq("waits for the run under way", s:last().method, "Webhook.Create")
  s:reply({ id = hooks[1].id, rev = 2 })
  calls = answerHooks(s, hooks)
  T.eq("then sets them again for the new port", methods(calls), "Webhook.List,Webhook.Update,Webhook.Update")
  T.truthy("at the new port", calls[2].params.urls[1]:find(":41600/shelly", 1, true))
  for _, call in ipairs(calls) do
    for _, hook in ipairs(hooks) do
      if call.params and call.params.id == hook.id then
        hook.urls = call.params.urls
      end
    end
  end
end

T.section("a profile change")
s.message(
  s,
  '{"src":"dev","method":"NotifyEvent","params":{"events":[{"component":"sys","event":"config_changed","cfg_rev":9}]}}'
)
T.eq("reads the settings again", s:last().method, "Shelly.GetConfig")
s:reply(CONFIG)
T.eq(
  "and sets the webhooks the profile cleared",
  methods(answerHooks(s, {})),
  "Webhook.List,Webhook.Create,Webhook.Create"
)

T.section("queued while asleep")
s.closedByRemote(s)
OPC.Webhook_Port("41000")
T.eq("listens on the new port", servers[#servers], 41000)
T.eq("nothing sent while asleep", s:last().method, "Webhook.Create")
T.eq("the old port still answers the webhooks that call it", webhook("c=temperature:0&e=change&tC=18"), "200")
T.eq("which wake the driver", Variables["TEMPERATURE_C"], "18")
s = sync()
calls = answerHooks(s, hooks)
T.eq("on the next wake, points its own at the new port", methods(calls), "Webhook.List,Webhook.Update,Webhook.Update")
T.truthy("at the new port", calls[2].params.urls[1]:find(":41000/shelly", 1, true))
T.eq("by its own id", calls[2].params.id, 2)
T.falsy("then closes the old port", listening[41600])
T.truthy("and keeps the new", listening[41000])

T.section("after a restart")
do
  s.closedByRemote(s)
  ShimResetEvents()
  ShimRestartDirector()
  listening = {}
  local before = #servers
  local restarted, restartErr = T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
    OnDriverInit()
  end)
  T.truthy("loads again", restarted, restartErr)
  T.eq("listens before the device is reached", servers[before + 1], 41000)
  T.eq("still answers a webhook", webhook("c=temperature:0&e=change&tC=17"), "200")
  T.eq("whose reading reaches its variable before the device is reached", Variables["TEMPERATURE_C"], "17")
end

T.section("a port another service holds")
do
  ShimLateInit()
  s = sync()
  answerHooks(s, hooks)
  s.closedByRemote(s)
  taken[42000] = true
  OPC.Webhook_Port("42000")
  T.eq("listens on the next free port", servers[#servers], 42001)
  T.eq("and shows it", Properties["Webhook Port"], "42001")
  T.eq("which the driver keeps", Properties["Connection Status"], "Sleeping")
  T.eq("a webhook on it is answered", webhook("c=temperature:0&e=change&tC=16", nil, 42001), "200")
  s = sync()
  calls = answerHooks(s, hooks)
  T.truthy("and the device's webhooks move to it", calls[2].params.urls[1]:find(":42001/shelly", 1, true))

  listening[42001] = nil
  OnServerStatusChanged(42001, "OFFLINE")
  T.eq("a port that stops listening moves to the next", servers[#servers], 42002)
  T.eq("shown", Properties["Webhook Port"], "42002")
  calls = answerHooks(s, hooks)
  T.truthy("and the webhooks follow at once", calls[2].params.urls[1]:find(":42002/shelly", 1, true))

  s.closedByRemote(s)
  for port = 43000, 43004 do
    taken[port] = true
  end
  OPC.Webhook_Port("43000")
  T.eq("with no free port asked for, the one in use stays", Properties["Webhook Port"], "42002")
  T.eq("and still answers", webhook("c=temperature:0&e=change&tC=15"), "200")
  socket().offline(socket())

  for port = 42003, 42007 do
    taken[port] = true
  end
  listening[42002] = nil
  OnServerStatusChanged(42002, "OFFLINE")
  local failure = "No free port for the webhooks (tried 42003-42007)"
  T.eq("no free port at all shows in Connection Status", Properties["Connection Status"], failure)
  T.eq("a webhook reaches nothing", webhook("c=temperature:0&e=change&tC=15"), nil)
  taken[43000] = nil
  OPC.Webhook_Port("43000")
  T.eq("a port freed again is used", servers[#servers], 43000)
  T.eq("and shown", Properties["Webhook Port"], "43000")
end

T.section("a device at a new address")
do
  local port = tonumber(Properties["Webhook Port"])
  local before = #sockets
  T.eq(
    "a webhook with the key from a new address is answered",
    webhook("c=temperature:0&e=change&tC=14", "192.0.2.40", port),
    "200"
  )
  T.eq("which the driver follows", Properties["IP Address"], "192.0.2.40")
  T.eq("and wakes there", socket().url, "ws://192.0.2.40/rpc")
  T.eq("once", #sockets, before + 1)
  T.eq("the reading reaches its variable", Variables["TEMPERATURE_C"], "14")
  socket().offline(socket())

  Properties["IP Address"] = ""
  T.eq(
    "with no IP Address, one with the key is answered",
    webhook("c=temperature:0&e=change&tC=13", "192.0.2.41", port),
    "200"
  )
  T.eq("and sets it", Properties["IP Address"], "192.0.2.41")
  T.eq("its reading too", Variables["TEMPERATURE_C"], "13")

  Properties["IP Address"] = "shelly-ht.local"
  local printed = {}
  local realPrint = print
  print = function(...)
    printed[#printed + 1] = table.concat({ ... }, " ")
  end
  local answered = webhook("c=temperature:0&e=change&tC=12", "192.0.2.42", port)
  print = realPrint
  T.eq("for a device given by host name, a report is answered", answered, "200")
  T.eq("and its reading read", Variables["TEMPERATURE_C"], "12")
  T.eq("the host name stays", Properties["IP Address"], "shelly-ht.local")
  T.falsy("and no move is logged", table.concat(printed, "\n"):find("now; following it", 1, true))
end

T.finish()
