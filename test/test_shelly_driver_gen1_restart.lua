-- Tests for drivers/shelly/driver.lua restarting with a Gen1 Shelly it already knows: the generation and the
-- address it answered at are kept, so the device isn't asked its generation again, and what follows from the
-- generation has to come from what was kept.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_gen1_restart.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local S = require("shelly_fixtures")
local deferred = require("deferred")

-- Every HTTP request, answered by the test as the device.
local requests = {}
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

local driver = S.driver("shelly", function()
  -- Nothing answers what the driver before had asked, and its connections are gone.
  requests, sockets = {}, {}
  package.loaded["lib.http"] = {
    get = function(_, url, headers)
      local d = deferred.new()
      requests[#requests + 1] = { url = url, headers = headers, d = d }
      return d
    end,
  }
  package.loaded["drivers-common-public.module.websocket"] = {
    new = function(_, url)
      local s = setmetatable({ url = url, buf = "" }, FakeSocket)
      sockets[#sockets + 1] = s
      return s
    end,
  }
  require("shelly.discovery").openUdp = function()
    return nil
  end
end)

function C4:CreateServer()
  return true
end
function C4:DestroyServer() end
function C4:GetControllerNetworkAddress()
  return "192.0.2.1"
end
local visible = {}
function C4:SetPropertyAttribs(name, attrib)
  visible[name] = attrib == 0
end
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
Properties["IP Address"] = "192.0.2.23"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

-- A color light controller in color mode, as it answers.
local SHELLY = { type = "SHRGBW2", mac = "02000000B003", auth = false, fw = "20230913-112003/v1.14.0-gcb84623" }
local SETTINGS = {
  device = { hostname = "shellyrgbw2-02000000B003" },
  mode = "color",
  lights = { { name = "Strip" } },
  coiot = { enabled = true, peer = "" },
}
local STATUS = {
  lights = { { ison = true, mode = "color", red = 0, green = 0, blue = 255, white = 0, gain = 50 } },
  meters = { { power = 4, is_valid = true } },
  inputs = {},
  wifi_sta = { ip = "192.0.2.23", rssi = -50 },
  uptime = 100,
}

T.section("a Gen1 Shelly the driver doesn't know yet")
T.truthy("loads and starts", T.capture(driver.start))
T.truthy("a Gen2 connection is tried too", #sockets > 0)
answer("/shelly$", SHELLY)
answer("/shelly$", SHELLY)
answer("/settings$", SETTINGS)
answer("/status$", STATUS)
T.eq("connected", Properties["Driver Status"], "Connected")

for _, how in ipairs(S.STOPS) do
  T.section("a driver " .. how .. " with a Gen1 Shelly the driver already knows")
  driver.stop(how)
  visible, proxied = {}, {}
  T.truthy("loads again", T.capture(driver.start))
  T.eq("no Gen2 connection is tried", #sockets, 0)
  T.truthy("Username shown from the start", visible["Username"])
  answer("/shelly$", SHELLY)
  answer("/settings$", SETTINGS)
  answer("/status$", STATUS)
  T.eq("connected", Properties["Driver Status"], "Connected")
  T.eq("the device was read once, and not asked its generation as well", asked("/shelly$"), 1)

  T.section("its light keeps a Gen1 light's fades")
  local strip = require("lib.bindings"):getDynamicBinding("light", "rgbw:0")
  T.truthy("a Shelly Light for the color light", strip)
  local info, state = stateTo(strip and strip.bindingId)
  T.truthy("which is told where the light is", info and state and state.on)
  T.eq("with no shortest fade, as it changes at once", info and info.minFadeMs, nil)
  T.eq("and its 5 s longest fade", info and info.maxFadeMs, 5000)
end

T.finish()
