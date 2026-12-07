-- Tests for drivers/shelly/driver.lua with a Gen1 Smoke, which sleeps: read while awake, its smoke connection, the
-- driver's URL set in its fire actions, and a fire call while it sleeps opening the connection.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_gen1_smoke.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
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
--- Answer every waiting request as the device does while awake, until none is left.
local function serve(answers)
  local again = true
  while again do
    again = false
    for _, r in ipairs(requests) do
      if not r.done then
        for _, a in ipairs(answers) do
          if r.url:find(a[1]) then
            r.done = true
            r.d:resolve({ code = 200, body = a[2] })
            again = true
            break
          end
        end
      end
    end
  end
end
local function settle()
  for _, r in ipairs(requests) do
    r.done = true
  end
end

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
  if onComplete then
    onComplete()
  end
end
package.loaded["drivers-common-public.module.websocket"] = {
  new = function(_, url)
    return setmetatable({ url = url }, FakeSocket)
  end,
}

local listening, sent = {}, {}
function C4:CreateServer(port, _, udp)
  if not udp then
    listening[port] = true
  end
  return true
end
function C4:DestroyServer(port)
  listening[port] = nil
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

local proxied = {}
function C4:SendToProxy(id, command)
  proxied[#proxied + 1] = { id = id, command = command }
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.62"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local bindings = require("lib.bindings")
local persist = require("lib.persist")
local KEY = "0123456789abcdef0123456789abcdef"
persist:set("ShellyWebhookKey", KEY)

local SHELLY = { type = "SHSM-01", mac = "02000000B032", auth = false, fw = "20230913-112003/v1.14.0-gcb84623" }
local SETTINGS = {
  device = { hostname = "shellysmoke-02000000B032", sleep_mode = true },
  sensors = { temperature_threshold = 1, temperature_unit = "C" },
  sleep_mode = { period = 12, unit = "h" },
  coiot = { enabled = true, peer = "" },
}
local STATUS = {
  is_valid = true,
  smoke = false,
  tmp = { value = 22, units = "C", tC = 22, tF = 71.6, is_valid = true },
  bat = { value = 71, voltage = 2.73 },
  act_reasons = { "button" },
  wifi_sta = { ip = "192.0.2.62", rssi = -60 },
  uptime = 3,
  mac = "02000000B032",
}
local ACTIONS = {
  actions = {
    fire_detected_url = { { index = 0, enabled = false, urls = {} } },
    fire_gone_url = { { index = 0, enabled = false, urls = {} } },
  },
}

local function port()
  for p in pairs(listening) do
    return p
  end
end

local nextHandle = 100
local function call(query, from)
  nextHandle = nextHandle + 1
  local request = "GET /gen1?" .. query .. " HTTP/1.1\r\nHost: 192.0.2.1\r\n\r\n"
  OnServerDataIn(nextHandle, request, from or "192.0.2.62", "4000")
  return sent[nextHandle] and sent[nextHandle]:match("^HTTP/1.1 (%d+)")
end

local function proxiedTo(id)
  local out = {}
  for _, p in ipairs(proxied) do
    if p.id == id then
      out[#out + 1] = p.command
    end
  end
  return table.concat(out, ",")
end

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)

T.section("a Smoke woken to be added")
T.truthy("loads and starts", ok, err)
answer("/shelly$", SHELLY)
answer("/shelly$", SHELLY)
answer("/settings$", SETTINGS)
answer("/status$", STATUS)
T.eq("connected while awake", Properties["Connection Status"], "Connected")
T.eq("model", Properties["Model"], "ShellySmoke (Gen1)")
local smoke = bindings:getDynamicBinding("sensor", "smoke:0")
T.truthy("a smoke connection", smoke)
T.truthy("and a temperature one", bindings:getDynamicBinding("measurement", "temperature:0"))
T.eq("battery read", Variables["Battery"], "71")
T.eq("no muted state, which it doesn't have", Variables["Smoke Muted"], nil)
answer("/settings/actions$", ACTIONS)
local named = {}
for _ = 1, 2 do
  local set = answer("/settings/actions%?", {})
  named[#named + 1] = set.url:match("name=([%w_]+)")
end
table.sort(named)
T.eq("both fire actions set", named, { "fire_detected_url", "fire_gone_url" })

T.section("smoke while it sleeps")
ShimFireTimers()
answer("/status$", nil, 0)
T.eq("Sleeping", Properties["Connection Status"], "Sleeping")
proxied = {}
T.eq("its fire call answered", call("k=" .. KEY .. "&u=C&a=fire_detected_url"), "200")
T.contains("the connection opens", proxiedTo(smoke.bindingId), "OPENED")
proxied = {}
T.eq("its clear call answered", call("k=" .. KEY .. "&u=C&a=fire_gone_url"), "200")
T.contains("and closes", proxiedTo(smoke.bindingId), "CLOSED")

T.finish()
