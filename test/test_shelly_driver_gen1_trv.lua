-- Tests for drivers/shelly/driver.lua with a Shelly TRV (Gen1): a target the valve doesn't take while it saves
-- power waits in the driver, and goes again once the valve answers a read.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_gen1_trv.lua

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
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params }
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
Properties["IP Address"] = "192.0.2.22"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local SHELLY = { type = "SHTRV-01", mac = "02000000B002", auth = false, fw = "20230913-112003/v2.2.4@ee290818" }
local SETTINGS = {
  device = { hostname = "shellytrv-02000000B002" },
  thermostats = { { target_t = { enabled = true, value = 21 }, boost_minutes = 30 } },
  coiot = { enabled = true, peer = "" },
}
local function status(target)
  return {
    thermostats = {
      {
        pos = 40,
        target_t = { enabled = true, value = target },
        tmp = { value = 20.5, is_valid = true },
        boost_minutes = 0,
      },
    },
    bat = { value = 80 },
    calibrated = true,
    wifi_sta = { ip = "192.0.2.22", rssi = -60 },
    uptime = 10,
  }
end

function C4:UpdateProperty(name, value)
  Properties[name] = value
end
function C4:GetDeviceDisplayName()
  return "Bedroom TRV"
end

local bindings = require("lib.bindings")
local persist = require("lib.persist")
local companions = require("lib.companions")
function companions:setup()
  return deferred
    .new()
    :resolve({ kept = 0, rebound = 0, spares = 0, added = 1, unwanted = 0, failed = 0, missing = {} })
end
persist:set("ShellyWebhookSecret", "0123456789abcdef0123456789abcdef", true)

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)
answer("/shelly$", SHELLY)
answer("/shelly$", SHELLY)
answer("/settings$", SETTINGS)
answer("/status$", status(21))
T.eq("connected", Properties["Driver Status"], "Connected")

local function told(binding)
  for i = #proxied, 1, -1 do
    if proxied[i].id == binding.bindingId and proxied[i].params then
      return proxied[i].params
    end
  end
end

T.section("a target the TRV didn't take is sent again once it answers")
local valve = bindings:getDynamicBinding("thermostat", "trv:0")
T.truthy("a thermostat connection for the valve", valve)
ReceivedFromProxy(valve.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 23, id = 7 }) })
answer("target_t=23", nil, 504)
local params = told(valve)
T.eq("the thermostat is told it waits", tonumber(params.waiting), 23)
T.eq("not that it was refused", params.refused, nil)
ReceivedFromProxy(valve.bindingId, "REFRESH_STATE", {})
answer("/status$", status(21))
local again = waiting("target_t=23")
T.truthy("a read the TRV answers sends it again", again)
answer("target_t=23", {})
T.eq("and once it takes it, it waits no more", told(valve).waiting, nil)

T.section("and so does the poll's read")
ReceivedFromProxy(valve.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 18, id = 8 }) })
answer("target_t=18", nil, 504)
T.eq("waiting", tonumber(told(valve).waiting), 18)
T.falsy("nothing sent before the TRV answers", waiting("target_t=18"))
ShimFireTimers()
answer("/status$", status(23))
T.truthy("the poll's read sends it again", waiting("target_t=18"))

T.section("a TRV set to Fahrenheit")
answer("target_t=18", {})
local inF = status(70)
inF.thermostats[1].target_t.units = "F"
inF.thermostats[1].tmp = { value = 68, units = "F", is_valid = true }
ReceivedFromProxy(valve.bindingId, "REFRESH_STATE", {})
answer("/status$", inF)
local state = DeserializeSafe(told(valve).state)
T.eq("reads in Celsius", round(state.currentC, 2) .. " " .. round(state.targetC, 2), "20 21.11")
ReceivedFromProxy(valve.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 20, id = 9 }) })
T.truthy("takes a target in Fahrenheit, though its settings were read before", waiting("target_t=68$"))
answer("target_t=68$", {})

T.section("a waiting target isn't sent to another Shelly the driver is pointed at")
ReceivedFromProxy(valve.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 25, id = 10 }) })
answer("target_t=77$", nil, 504)
T.eq("still waiting", tonumber(told(valve).waiting), 25)
requests = {}
Properties["IP Address"] = "192.0.2.23"
OnPropertyChanged("IP Address")
local OTHER = { type = "SHTRV-01", mac = "02000000B003", auth = false, fw = SHELLY.fw }
while waiting("/shelly$") do
  answer("/shelly$", OTHER)
end
answer("/settings$", SETTINGS)
answer("/status$", status(21))
T.eq("connected to the other valve", Properties["Driver Status"], "Connected")
T.falsy("which is sent nothing of the first one's target", waiting("target_t="))
T.eq("and its thermostat is told nothing waits", told(valve).waiting, nil)

T.finish()
