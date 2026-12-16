-- Tests for drivers/shelly/driver.lua's DriverCentral build with a Flood Gen4: once the license lapses, the driver
-- stops taking the sleeping device's webhooks, and takes them again when the license comes back.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_battery_license.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local cloud = require("dc_cloud")
cloud.answer = { AC = 1, AS = "License Activated" }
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
    local s = setmetatable({ url = url, sent = {} }, FakeSocket)
    sockets[#sockets + 1] = s
    return s
  end,
}
local function socket()
  return sockets[#sockets]
end

-- The controller's servers by port; a request reaches only an open one.
local listening, sent = {}, {}
function C4:CreateServer(port)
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
local proxied = {}
function C4:SendToProxy(idBinding, command)
  proxied[#proxied + 1] = { id = idBinding, command = command }
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.17"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local INFO =
  { id = "shellyfloodsg4-02000000a007", mac = "02000000A007", gen = 4, app = "FloodSensorG4", ver = "1.8.99" }
local CONFIG = { ["flood:0"] = { id = 0, alarm_mode = "normal" }, ["devicepower:0"] = { id = 0 }, sys = {} }
local STATUS = {
  ["flood:0"] = { id = 0, alarm = false, mute = false },
  ["devicepower:0"] = { id = 0, battery = { V = 3.0, percent = 90 }, external = { present = false } },
  wifi = { rssi = -60, sta_ip = "192.0.2.17" },
}

--- The port and key in the URLs of the webhooks the driver set.
local hookPort, hookMac, hookKey

local function wake()
  local s = socket()
  s.established(s)
  s:reply(INFO)
  s:reply(CONFIG)
  s:reply(STATUS)
  local nextId = 0
  while s:last().method and s:last().method:match("^Webhook%.") and not s:last().answered do
    local call = s:last()
    call.answered = true
    local url = call.params and call.params.urls and call.params.urls[1]
    if url then
      hookPort = tonumber(url:match(":(%d+)/shelly"))
      hookMac, hookKey = url:match("[?&]m=(%x+)&k=(%x+)")
    end
    nextId = nextId + 1
    s:reply(call.method == "Webhook.List" and { hooks = {}, rev = 1 } or { id = nextId, rev = 2 })
  end
  return s
end

local nextHandle = 0
local function webhook(query)
  if not listening[hookPort] then
    return nil
  end
  nextHandle = nextHandle + 1
  local request = "GET /shelly?"
    .. query
    .. "&m="
    .. hookMac
    .. "&k="
    .. hookKey
    .. " HTTP/1.1\r\nHost: 192.0.2.1\r\n\r\n"
  OnServerDataIn(nextHandle, request, "192.0.2.17", tostring(hookPort))
  return sent[nextHandle] and sent[nextHandle]:match("^HTTP/1.1 (%d+)")
end

local function eventId(name)
  return Select(require("lib.events"):getEvents(), "sensor", name, "eventId")
end

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "drivercentral")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)
wake()
T.truthy("sets the webhooks", hookKey)
local drivercentral = require("lib.drivercentral")

T.section("licensed")
do
  local before = #fired
  T.eq("answers the alarm", webhook("c=flood:0&e=alarm"), "200")
  T.eq("fires Flood Detected", fired[before + 1], eventId("flood:0:detected"))
  webhook("c=flood:0&e=alarm_off")
end

T.section("the license lapses")
do
  T.capture(function()
    drivercentral:_set(false)
  end)
  local before = #fired
  T.eq("stops listening for webhooks", webhook("c=flood:0&e=alarm"), nil)
  T.eq("fires nothing", #fired, before)
  local persist = require("lib.persist")
  ExecuteCommand("Execute Action", { Action = "Set Flood Alarm Mode to Rain" })
  T.eq(
    "the driver knows the Flood's alarm mode",
    Select(persist:get("ShellyFloodSettings"), "device", "alarm_mode"),
    "normal"
  )
  T.eq(
    "and Execute Action keeps no flood alarm mode change for it",
    Select(persist:get("ShellyFloodSettings"), "wanted", "alarm_mode"),
    nil
  )
end

T.section("Webhook Port changed after the license lapses")
do
  local opened, before = #sockets, #fired
  OPC.Webhook_Port(tostring(hookPort + 50))
  T.eq("opens no port", next(listening), nil)
  OPC.Webhook_Port(tostring(hookPort))
  T.eq("nor does changing it back", next(listening), nil)
  T.eq("so the device's webhook isn't taken", webhook("c=flood:0&e=alarm"), nil)
  T.eq("nothing fires", #fired, before)
  T.eq("and the driver doesn't connect to the device", #sockets, opened)
end

T.section("the license comes back")
do
  T.capture(function()
    drivercentral:_set(true)
  end)
  T.truthy("listens again", listening[hookPort])
end

T.section("another Webhook Port set while the license is lapsed")
do
  webhook("c=flood:0&e=alarm_off")
  T.capture(function()
    drivercentral:_set(false)
  end)
  OPC.Webhook_Port(tostring(hookPort + 50))
  T.eq("opens no port yet", next(listening), nil)
  T.capture(function()
    drivercentral:_set(true)
  end)
  T.truthy("which is listened on once the license is back", listening[hookPort + 50])
  local before = #fired
  T.eq("as is the one the sleeping device still calls", webhook("c=flood:0&e=alarm"), "200")
  T.eq("so its alarm fires", fired[before + 1], eventId("flood:0:detected"))
  webhook("c=flood:0&e=alarm_off")
  local called = hookPort
  wake()
  T.eq("its webhooks move at its wake", hookPort, called + 50)
  T.falsy("and the old port closes", listening[called])
end

T.section("a port tried again after the license lapses")
do
  local port = hookPort
  listening[port] = nil
  OnServerStatusChanged(port, "OFFLINE")
  T.truthy("a port that stops listening is to be tried again", Timer["ShellyWebhookPortRetry"] ~= nil)
  T.capture(function()
    drivercentral:_set(false)
  end)
  ShimFireTimers("ShellyWebhookPortRetry")
  local open = {}
  for p in pairs(listening) do
    open[#open + 1] = p
  end
  T.eq("isn't, once the license has lapsed", open, {})
  T.capture(function()
    drivercentral:_set(true)
  end)
end

T.section("an error in a controller callback")
do
  local diagnostics = require("lib.diagnostics")
  local captured = {}
  local capture = diagnostics.captureError
  function diagnostics.captureError(_, message, _, source)
    captured[#captured + 1] = { message = message, source = source }
  end
  local Battery = require("shelly.battery")
  local serverStatus = Battery.serverStatus
  function Battery.serverStatus()
    error("boom")
  end
  local raised = not T.capture(function()
    OnServerStatusChanged(hookPort, "OFFLINE")
  end)
  Battery.serverStatus, diagnostics.captureError = serverStatus, capture
  T.eq("is caught", raised, false)
  T.eq("and reported", captured[1] and captured[1].source, "Shelly.OnServerStatusChanged")
end

T.finish()
