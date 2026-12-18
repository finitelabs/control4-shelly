-- Tests for drivers/shelly/driver.lua when one of its parts raises an error on what the Shelly reports: the error is
-- logged, and the other parts, the companions and the connection carry on.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_part_errors.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local JSON = require("JSON")
local deferred = require("deferred")

require("shelly.discovery").openUdp = function()
  return nil
end

-- A fake WebSocket in place of the module, so the test can answer as the device. Like the module, it catches what the
-- driver raises while taking a message or a loss.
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
function FakeSocket:SetClosedByRemoteFunction() end
function FakeSocket:Start() end
function FakeSocket:Send(text)
  self.sent[#self.sent + 1] = JSON:decode(text)
end
function FakeSocket:delete(onComplete)
  if onComplete then
    onComplete()
  end
end
function FakeSocket:notify(status)
  pcall(self.message, self, JSON:encode({ src = "dev", method = "NotifyStatus", params = status }))
end
--- Answer the oldest call of this method that has none yet.
function FakeSocket:answer(method, result)
  for _, call in ipairs(self.sent) do
    if call.method == method and not call.answered then
      call.answered = true
      pcall(self.message, self, JSON:encode({ id = call.id, src = "dev", result = result }))
      return
    end
  end
  error("no call of " .. method)
end
function FakeSocket:asked(method)
  for _, call in ipairs(self.sent) do
    if call.method == method and not call.answered then
      return true
    end
  end
  return false
end
package.loaded["drivers-common-public.module.websocket"] = {
  new = function(_, url)
    local s = setmetatable({ url = url, sent = {}, buf = "" }, FakeSocket)
    sockets[#sockets + 1] = s
    return s
  end,
}

local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end
function C4:UpdateProperty(name, value)
  Properties[name] = value
end
local proxied = {}
function C4:SendToProxy(idBinding, command)
  proxied[idBinding] = command
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.10"
Properties["Log Mode"] = "Print"

local setups = 0
require("lib.companions").setup = function(_, needs)
  setups = setups + 1
  return deferred
    .new()
    :resolve({ kept = #needs, rebound = 0, spares = 0, added = 0, unwanted = 0, failed = 0, missing = {} })
end

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)

local errors = {}
ON_HANDLER_ERROR = function(source, message)
  errors[#errors + 1] = source .. ": " .. tostring(message):match("[^\n]*")
end

--- Run fn with one of the driver's parts raising in this method.
local function failing(module, method, fn)
  local class = require(module)
  local real = class[method]
  class[method] = function()
    error(module .. " failed")
  end
  errors = {}
  T.capture(fn)
  class[method] = real
end

local INFO = { id = "shelly2pmg4-02000000a00f", mac = "02000000A00F", gen = 4, app = "S2PMG4", ver = "1.6.0" }
local ADDR = "02:00:00:00:a0:10"
local CONFIG = {
  ["light:0"] = { id = 0 },
  ["cover:0"] = { id = 0 },
  ["blutrv:200"] = { id = 200, addr = ADDR, trv = "bthomedevice:200" },
  sys = {},
}
local STATUS = {
  ["light:0"] = { id = 0, output = true, brightness = 40 },
  ["cover:0"] = { id = 0, state = "stopped", current_pos = 40, pos_control = true },
  ["blutrv:200"] = { id = 200, target_C = 21, current_C = 24.7, pos = 0, errors = {} },
}
local function connect()
  local s = sockets[#sockets]
  s.established(s)
  s:answer("Shelly.GetDeviceInfo", INFO)
  s:answer("Shelly.GetConfig", CONFIG)
  s:answer("Shelly.GetStatus", STATUS)
  return s
end

T.section("every part takes a sync")
T.capture(connect)
local bindings = require("lib.bindings")
local light = bindings:getDynamicBinding("light", "light:0").bindingId
local companions = {
  light = light,
  shade = bindings:getDynamicBinding("shade", "cover:0").bindingId,
  thermostat = bindings:getDynamicBinding("thermostat", "blutrv:200").bindingId,
}
T.eq("connected", Properties["Driver Status"], "Connected")
for name, id in pairs(companions) do
  T.eq("the " .. name .. " is told its state", proxied[id], "UPDATE_STATE")
end

T.section("an error as the connection goes")
fired = {}
failing("shelly.blu", "lost", function()
  pcall(sockets[#sockets].offline, sockets[#sockets])
end)
T.contains("is logged", errors[1], "shelly.blu failed")
for name, id in pairs(companions) do
  T.eq("the " .. name .. " is still told", proxied[id], "UPDATE_DISCONNECT")
end
T.eq("the event still fires", fired, { 2 })
T.contains("Driver Status says so", Properties["Driver Status"], "Offline")
T.truthy("and the driver connects again", Timer["ShellyReconnect"])

T.section("an error on a sync")
fired = {}
ShimFireTimers("ShellyReconnect")
failing("shelly.outputs", "sync", connect)
T.eq("is logged once, naming the part", #errors == 1 and errors[1]:match("^[^:]+"), "Shelly.outputs")
for name, id in pairs(companions) do
  T.eq("the " .. name .. " is still told its state", proxied[id], "UPDATE_STATE")
end
T.eq("the event still fires", fired, { 1 })
T.truthy("and the components are read", sockets[#sockets]:asked("Shelly.GetComponents"))

T.section("an error on a report")
proxied = {}
failing("shelly.meters", "changed", function()
  sockets[#sockets]:notify({ ["light:0"] = { id = 0, brightness = 75 } })
end)
T.contains("is logged", errors[1], "shelly.meters failed")
T.eq("the light is still told", proxied[light], "UPDATE_STATE")

T.section("an error on a sync the components bring")
failing("shelly.sensors", "sync", function()
  sockets[#sockets]:answer("Shelly.GetComponents", {
    components = {
      { key = "bthomedevice:200", status = { id = 200 }, config = { id = 200, addr = ADDR } },
    },
    offset = 0,
    total = 1,
  })
end)
T.contains("is logged", errors[1], "shelly.sensors failed")

T.section("an error in a companion's part holds the setup back")
CONFIG["light:1"] = { id = 1 }
STATUS["light:1"] = { id = 1, output = false }
setups = 0
T.capture(function()
  ExecuteCommand("Refresh_Device", {})
end)
failing("shelly.shades", "sync", function()
  local s = sockets[#sockets]
  s:answer("Shelly.GetConfig", CONFIG)
  s:answer("Shelly.GetStatus", STATUS)
end)
T.contains("the error is logged", errors[1], "shelly.shades failed")
T.eq("and nothing is set up on what may be half a list", setups, 0)
T.capture(function()
  ExecuteCommand("Refresh_Device", {})
  local s = sockets[#sockets]
  s:answer("Shelly.GetConfig", CONFIG)
  s:answer("Shelly.GetStatus", STATUS)
end)
T.eq("the next sync sets up the new light", setups, 1)

T.finish()
