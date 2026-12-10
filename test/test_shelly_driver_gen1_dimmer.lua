-- Tests for drivers/shelly/driver.lua with a Gen1 dimmer that learns its load: its Shelly Light is told whether the
-- dimmer has learned it, a CALIBRATE from the Shelly Light becomes the device's own request, and the device is read
-- again while it learns, until it says it has.
--
-- The device is a Dimmer 2 on firmware 1.14.0, as one answered: within two seconds of the request /status shows
-- calib_running 1 with calib_progress 0, which stays 0 for about ten seconds, then goes from 50 up to 93; then in
-- one step calibrated is true, calib_progress 100 and calib_running 0, and the light is off at brightness 10. The
-- whole run took 125 seconds.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_gen1_dimmer.lua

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
local function answer(pattern, body)
  for _, r in ipairs(requests) do
    if not r.done and r.url:find(pattern) then
      r.done = true
      r.d:resolve({ code = 200, body = body })
      return r
    end
  end
  error("no request for " .. pattern)
end
local function asked(pattern)
  local count = 0
  for _, r in ipairs(requests) do
    if r.url:find(pattern) then
      count = count + 1
    end
  end
  return count
end
local function waiting(pattern)
  local count = 0
  for _, r in ipairs(requests) do
    if not r.done and r.url:find(pattern) then
      count = count + 1
    end
  end
  return count
end

-- The Gen2 connection's WebSocket, which a driver that knows its device is Gen1 never opens.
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

function C4:CreateServer()
  return true
end
function C4:DestroyServer() end
function C4:GetControllerNetworkAddress()
  return "192.0.2.1"
end
function C4:SetPropertyAttribs() end
function C4:UpdatePropertyList() end
function C4:UpdateProperty(name, value)
  Properties[name] = value
end

local proxied = {}
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params }
end
local function stateTo(id)
  for i = #proxied, 1, -1 do
    if proxied[i].id == id and proxied[i].command == "UPDATE_STATE" then
      return DeserializeSafe(proxied[i].params.light), DeserializeSafe(proxied[i].params.state)
    end
  end
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.25"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local SHELLY = { type = "SHDM-2", mac = "02000000B025", auth = false, fw = "20230913-114008/v1.14.0-gcb84623" }
local SETTINGS = {
  device = { hostname = "shellydimmer2-02000000B025" },
  lights = { { name = "Den", btn_type = "one_button" } },
  calibrated = false,
  coiot = { enabled = true, peer = "" },
}

--- /status as the dimmer gives it.
--- @param calibrated boolean
--- @param running integer calib_running.
--- @param progress integer calib_progress.
--- @param brightness? integer
--- @return table
local function status(calibrated, running, progress, brightness)
  return {
    lights = { { ison = false, source = "input", mode = "white", brightness = brightness or 70, transition = 0 } },
    meters = { { power = 0, is_valid = true, total = 0 } },
    inputs = { { input = 0, event = "", event_cnt = 0 }, { input = 0, event = "", event_cnt = 0 } },
    calibrated = calibrated,
    calib_progress = progress,
    calib_status = 0,
    calib_running = running,
    loaderror = 0,
    wifi_sta = { ip = "192.0.2.25", rssi = -50 },
    uptime = 400,
  }
end

local bindings = require("lib.bindings")
local persist = require("lib.persist")
-- What the driver kept of its device, so it reads it as Gen1 from the start.
persist:set("ShellyGen", 1)
persist:set("ShellyReachedHost", "192.0.2.25")
persist:set("ShellyMac", "02000000b025")
persist:set("ShellyWebhookKey", "0123456789abcdef0123456789abcdef")

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)

T.section("a Gen1 dimmer that hasn't learned its load")
T.truthy("loads and starts", ok, err)
T.eq("no Gen2 connection is tried", #sockets, 0)
answer("/shelly$", SHELLY)
answer("/settings$", SETTINGS)
answer("/status$", status(false, 0, 0))
T.eq("connected", Properties["Driver Status"], "Connected")
local den = bindings:getDynamicBinding("light", "light:0")
T.truthy("a Shelly Light for its light", den)
local binding = den and den.bindingId
local info, state = stateTo(binding)
T.truthy("which is told where the light is", info and state)
T.eq("that the dimmer can learn its load", info and info.calibrates, true)
T.eq("that it hasn't", info and info.calibrated, false)
T.eq("and isn't learning it", info and info.calibrating, false)
T.eq("with nothing asked of the device to know so", asked("calibrate"), 0)

T.section("CALIBRATE from its Shelly Light")
ReceivedFromProxy(binding, "CALIBRATE", {})
T.eq("is the device's own request", asked("/settings%?calibrate=1$"), 1)
T.eq("and nothing else", asked("calibrate"), 1)
answer("/settings%?calibrate=1$", SETTINGS)
T.eq("then the device is read", waiting("/status$"), 1)
answer("/status$", status(false, 1, 0))
info = stateTo(binding)
T.eq("which shows it learning", info and info.calibrating, true)
T.eq("not yet learned", info and info.calibrated, false)
T.eq("and still able to", info and info.calibrates, true)

T.section("the device is read again while it learns")
T.eq("nothing waits until the next read is due", waiting("/status$"), 0)
for _, progress in ipairs({ 0, 50, 72, 93 }) do
  ShimFireTimers("ShellyLightCalibration0")
  T.eq("read at " .. progress, waiting("/status$"), 1)
  answer("/status$", status(false, 1, progress))
  info = stateTo(binding)
  T.eq("still learning at " .. progress, info and info.calibrating, true)
  T.eq("not learned at " .. progress, info and info.calibrated, false)
end

T.section("until it says it has")
ShimFireTimers("ShellyLightCalibration0")
T.eq("read once more", waiting("/status$"), 1)
answer("/status$", status(true, 0, 100, 10))
info, state = stateTo(binding)
T.eq("learned", info and info.calibrated, true)
T.eq("no longer learning", info and info.calibrating, false)
T.eq("and able to learn it again", info and info.calibrates, true)
T.eq("the light is off, as the device left it", state and state.on, false)
T.eq("at the level the device left it", state and state.brightness, 10)
local reads = asked("/status$")
ShimFireTimers("ShellyLightCalibration0")
T.eq("and the device is read no more for it", asked("/status$"), reads)

T.section("CALIBRATE on a dimmer that has learned its load")
ReceivedFromProxy(binding, "CALIBRATE", {})
T.eq("is sent again", asked("/settings%?calibrate=1$"), 2)

T.finish()
