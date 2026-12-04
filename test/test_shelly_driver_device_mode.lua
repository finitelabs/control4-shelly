-- Tests for drivers/shelly/driver.lua's connections across a configuration change and back: a 2PM's Device Mode
-- going switch, cover, switch, and an input's type going button, switch, button. Each connection that comes back
-- keeps its id and the links made to it in Composer.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_device_mode.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local JSON = require("JSON")

require("shelly.discovery").openUdp = function()
  return nil
end

-- A fake WebSocket in place of the module, so the test can answer as the device.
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
function FakeSocket:reply(result)
  local last = self.sent[#self.sent]
  self.message(self, JSON:encode({ id = last.id, src = "dev", result = result }))
end
package.loaded["drivers-common-public.module.websocket"] = {
  new = function(_, url)
    local s = setmetatable({ url = url, sent = {} }, FakeSocket)
    sockets[#sockets + 1] = s
    return s
  end,
}

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.10"

function C4:SendToProxy() end

local bindings = require("lib.bindings")
local deferred = require("deferred")
local companions = require("lib.companions")
-- The Shelly Shade a cover asks for is added by the companion setup, which is not under test here.
function companions:setup()
  return deferred.new():resolve({ kept = 0, rebound = 0, spares = 0, added = 0, failed = 0, missing = {} })
end

local ME = tonumber(C4:GetDeviceID())
-- What Composer links to: two lights driven by the relays, a contact sensor and a keypad button.
local LIGHT1, LIGHT2, SENSOR, KEYPAD = 800, 801, 810, 820
ShimSetDeviceBindings(LIGHT1, { { id = 1, type = "CONTROL", provider = false, name = "Relay", class = "RELAY" } })
ShimSetDeviceBindings(LIGHT2, { { id = 1, type = "CONTROL", provider = false, name = "Relay", class = "RELAY" } })
ShimSetDeviceBindings(SENSOR, {
  { id = 1, type = "CONTROL", provider = false, name = "Contact Sensor", class = "CONTACT_SENSOR" },
})
ShimSetDeviceBindings(KEYPAD, {
  { id = 300, type = "CONTROL", provider = true, name = "Button 1 Link", class = "BUTTON_LINK" },
})

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)

local switchMode = {
  ["switch:0"] = { id = 0, in_mode = "follow" },
  ["switch:1"] = { id = 1, in_mode = "follow" },
  ["input:0"] = { id = 0, type = "button" },
  ["input:1"] = { id = 1, type = "switch" },
  sys = {},
}
local coverMode = {
  ["cover:0"] = { id = 0, name = "Patio" },
  ["input:0"] = { id = 0, type = "button" },
  ["input:1"] = { id = 1, type = "switch" },
  sys = {},
}

local s = sockets[#sockets]
s.established(s)
s:reply({ id = "shelly2pmg4-02000000a00f", mac = "02000000A00F", gen = 4, app = "S2PMG4", ver = "1.6.0" })
s:reply(switchMode)
s:reply({
  ["switch:0"] = { id = 0, output = false },
  ["switch:1"] = { id = 1, output = false },
  ["input:0"] = { id = 0 },
  ["input:1"] = { id = 1, state = false },
})

--- The device reports a settings change; the driver reads them again and gets `config`.
local function changeTo(config)
  s.message(
    s,
    '{"src":"dev","method":"NotifyEvent","params":{"ts":2,"events":[{"component":"sys","event":"config_changed","ts":2}]}}'
  )
  T.eq("the settings are read again", s.sent[#s.sent].method, "Shelly.GetConfig")
  s:reply(config)
end

--- Whether Composer's link from provider/pBinding to consumer/cBinding is there.
local function linked(provider, pBinding, consumer, cBinding)
  for _, c in ipairs(ShimConnections()) do
    if
      c.provider == provider
      and c.providerBinding == pBinding
      and c.consumer == consumer
      and c.consumerBinding == cBinding
    then
      return true
    end
  end
  return false
end

local function idOf(namespace, key)
  return Select(bindings:getDynamicBinding(namespace, key), "bindingId")
end

T.section("the connections are made and linked in Composer")
local relay0, relay1 = idOf("relay", "switch:0"), idOf("relay", "switch:1")
local link, contact = idOf("button", "input:0"), idOf("contact", "input:1")
T.truthy("a relay per output, a button link and a contact", relay0 and relay1 and link and contact)
C4:Bind(ME, relay0, LIGHT1, 1, "RELAY")
C4:Bind(ME, relay1, LIGHT2, 1, "RELAY")
C4:Bind(ME, contact, SENSOR, 1, "CONTACT_SENSOR")
C4:Bind(KEYPAD, 300, ME, link, "BUTTON_LINK")

T.section("Device Mode goes to cover: the relays go")
changeTo(coverMode)
T.eq("output 1's relay is gone", idOf("relay", "switch:0"), nil)
T.eq("output 2's relay is gone", idOf("relay", "switch:1"), nil)
T.eq("and its light is unlinked", C4:GetBoundProviderDevice(LIGHT1, 1), 0)
local shade = idOf("shade", "cover:0")
T.truthy("a shade connection takes their place", shade)
T.truthy("on an id of its own", shade ~= relay0 and shade ~= relay1, shade)

T.section("Device Mode goes back to switch: the relays come back linked")
changeTo(switchMode)
T.eq("the shade connection is gone", idOf("shade", "cover:0"), nil)
T.eq("output 1's relay keeps its id", idOf("relay", "switch:0"), relay0)
T.eq("output 2's relay keeps its id", idOf("relay", "switch:1"), relay1)
T.truthy("light 1 is linked to it again", linked(ME, relay0, LIGHT1, 1))
T.truthy("light 2 is linked to it again", linked(ME, relay1, LIGHT2, 1))

T.section("an input goes button, switch, button: its link comes back")
switchMode["input:0"].type = "switch"
changeTo(switchMode)
T.eq("the button link is gone", idOf("button", "input:0"), nil)
T.truthy("a contact takes its place", idOf("contact", "input:0"))
switchMode["input:0"].type = "button"
changeTo(switchMode)
T.eq("the button link keeps its id", idOf("button", "input:0"), link)
T.truthy("the keypad button is linked to it again", linked(KEYPAD, 300, ME, link))

T.section("an input goes switch, button, switch: its contact comes back")
switchMode["input:1"].type = "button"
changeTo(switchMode)
T.eq("the contact is gone", idOf("contact", "input:1"), nil)
T.eq("and the sensor unlinked", C4:GetBoundProviderDevice(SENSOR, 1), 0)
switchMode["input:1"].type = "switch"
changeTo(switchMode)
T.eq("the contact keeps its id", idOf("contact", "input:1"), contact)
T.truthy("the sensor is linked to it again", linked(ME, contact, SENSOR, 1))

T.finish()
