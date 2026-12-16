-- Tests for drivers/shelly/driver.lua with a Gen1 Gas: its Gas contact and variables, a leak, and the valve,
-- self-test and mute commands as Gen1 requests.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_gas.lua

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
  FakeSocket[name] = function() end
end
function FakeSocket:Start() end
function FakeSocket:Send() end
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

local SHELLY = { type = "SHGS-1", mac = "02000000B015", auth = false, fw = "20230913-112003/v1.14.0-gcb84623" }
local SETTINGS = {
  device = { hostname = "shellygas-02000000B015" },
  set_volume = 11,
  coiot = { enabled = true, peer = "" },
}
local function status(alarm, valve)
  return {
    gas_sensor = { sensor_state = "normal", self_test_state = "completed", alarm_state = alarm or "none" },
    concentration = { ppm = alarm == "heavy" and 9000 or 0, is_valid = true },
    valves = { { state = valve or "opened" } },
    wifi_sta = { ip = "192.0.2.21", rssi = -50 },
    uptime = 10,
  }
end

function C4:UpdateProperty(name, value)
  Properties[name] = value
end
local lists = {}
function C4:UpdatePropertyList(name, value)
  lists[name] = value
end

local bindings = require("lib.bindings")
local persist = require("lib.persist")
persist:set("ShellyWebhookSecret", "0123456789abcdef0123456789abcdef", true)

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)

T.section("a Gen1 Gas")
T.truthy("loads and starts", ok, err)
answer("/shelly$", SHELLY)
answer("/shelly$", SHELLY)
answer("/settings$", SETTINGS)
answer("/status$", status())
T.eq("connected", Properties["Driver Status"], "Connected")
T.eq("model", Properties["Model"], "ShellyGas (Gen1)")
local gas = bindings:getDynamicBinding("gas", "gas:0")
T.truthy("a Gas connection", gas)
T.eq("the alarm", Variables["Gas Alarm"], "none")
T.eq("the valve", Variables["Gas Valve"], "opened")
T.eq("no outputs", bindings:getDynamicBinding("relay", "switch:0"), nil)

T.section("a leak")
OnServerDataIn(1, '\80\30\0\0\255{"G":[]}', "192.0.2.21", "5683", "shelly-coiot")
answer("/status$", status("heavy"))
T.eq("opens the Gas contact", lastTo(gas.bindingId), "OPENED")
T.eq("shows heavy", Variables["Gas Alarm"], "heavy")
T.eq("and the concentration", Variables["Gas Concentration"], "9000")

T.section("commands")
T.eq(
  "Execute Action lists the gas actions, the valve's too, after the device's own",
  table.concat(GetCommandParamList("Execute Action", "Action"), ","),
  "Restart Device,Gen1: Use This Controller for Updates,"
    .. "Open Gas Valve,Close Gas Valve,Start Gas Self Test,Mute Gas Alarm,Unmute Gas Alarm"
)
T.eq(
  "Device Specific Actions offers the same",
  lists["Device Specific Actions"],
  "(Select),Restart Device,Gen1: Use This Controller for Updates,"
    .. "Open Gas Valve,Close Gas Valve,Start Gas Self Test,Mute Gas Alarm,Unmute Gas Alarm"
)
T.eq("the output commands list no output", #GetCommandParamList("Turn Output On", "Output"), 0)
local function sends(action, pattern)
  ExecuteCommand("Execute Action", { Action = action })
  local r = waiting(pattern)
  if r then
    answer(pattern, { ok = true })
    answer("/status$", status("heavy", "closed"))
  end
  return r and r.url
end
T.eq("Close Gas Valve", sends("Close Gas Valve", "/settings/valve/"), "http://192.0.2.21/settings/valve/0?go=close")
T.eq("the valve shows closed", Variables["Gas Valve"], "closed")
T.eq("Open Gas Valve", sends("Open Gas Valve", "/settings/valve/"), "http://192.0.2.21/settings/valve/0?go=open")
T.eq("Start Gas Self Test", sends("Start Gas Self Test", "/self_test"), "http://192.0.2.21/self_test")
T.eq("Mute Gas Alarm", sends("Mute Gas Alarm", "/mute"), "http://192.0.2.21/mute")
T.eq("Unmute Gas Alarm", sends("Unmute Gas Alarm", "/unmute"), "http://192.0.2.21/unmute")

T.section("a valve that is disconnected")
ExecuteCommand("Execute Action", { Action = "Mute Gas Alarm" })
answer("/mute", { ok = true })
answer("/status$", status("heavy", "not_connected"))
T.eq("the valve shows not connected", Variables["Gas Valve"], "not_connected")
T.eq(
  "Execute Action leaves the valve out",
  table.concat(GetCommandParamList("Execute Action", "Action"), ","),
  "Restart Device,Gen1: Use This Controller for Updates,Start Gas Self Test,Mute Gas Alarm,Unmute Gas Alarm"
)
T.eq(
  "and so does Device Specific Actions, as soon as the valve reports it",
  lists["Device Specific Actions"],
  "(Select),Restart Device,Gen1: Use This Controller for Updates,Start Gas Self Test,Mute Gas Alarm,Unmute Gas Alarm"
)
T.eq("Open Gas Valve sends nothing", sends("Open Gas Valve", "/settings/valve/"), nil)
T.eq("nor does Close Gas Valve", sends("Close Gas Valve", "/settings/valve/"), nil)

T.section("a leak that begins while the driver is down")
do
  ExecuteCommand("Execute Action", { Action = "Mute Gas Alarm" })
  answer("/mute", { ok = true })
  answer("/status$", status("none"))
  T.eq("no leak before it stops", lastTo(gas.bindingId), "CLOSED")
  ShimResetEvents()
  ShimRestartDirector()
  requests, proxied = {}, {}
  local fired = {}
  function C4:FireEventByID(id)
    fired[#fired + 1] = Select(ShimEvents(), id, "name")
  end
  local restarted, restartErr = T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
    OnDriverInit()
    ShimLateInit()
  end)
  T.truthy("the driver starts again", restarted, restartErr)
  answer("/shelly$", SHELLY)
  answer("/settings$", SETTINGS)
  answer("/status$", status("heavy"))
  T.eq("the leak opens the Gas contact", lastTo(gas.bindingId), "OPENED")
  T.eq("and fires its events", table.concat(fired, ","), "Gas Detected,Gas Heavy Leak")
end

T.section("every command in driver.xml")
local commands = 0
for block in xml:match("<commands>(.-)</commands>"):gmatch("<command>(.-)</command>") do
  local name = block:match("<name>(.-)</name>")
  commands = commands + 1
  -- ExecuteCommand turns only spaces into _, so any other character in a name finds no handler.
  T.eq(name .. " has a handler", type(EC[(name:gsub("%s+", "_"))]), "function")
end
T.truthy("were all checked", commands > 0)

T.finish()
