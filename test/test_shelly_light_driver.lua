-- Tests for drivers/shelly_light/driver.lua's connection to the Shelly driver: STATE brings the light online with
-- its power and energy, OFFLINE and an unbind take it offline, and a bind asks for the state.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_light_driver.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local Light = require("lib.light")

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly_light/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)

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

local updates = {}
function C4:UpdateProperty(name, value)
  updates[name] = value
end

local SHELLY = 5002

local ok, err = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly_light/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)
T.truthy("loads and starts", ok, err)
local light = Light.made[#Light.made]
T.eq("disconnected until the Shelly driver speaks", updates["Driver Status"], "Disconnected")
T.eq("and asks it for the state", lastTo(SHELLY), "REFRESH_STATE")

local function state(over)
  local s = { on = true, brightness = 50, power = 7.06, energy = 1.2346 }
  for k, v in pairs(over or {}) do
    s[k] = v
  end
  ReceivedFromProxy(SHELLY, "UPDATE_STATE", {
    light = SerializeSafe({ kind = "light", color = false }),
    state = SerializeSafe(s),
  })
end

T.section("UPDATE_STATE")
state()
T.eq("brings the light online", light.online, true)
T.eq("connected", updates["Driver Status"], "Connected")
T.eq("its power in W to 0.1", Variables["POWER"], "7.1")
T.eq("its energy in kWh to 0.001", Variables["ENERGY"], "1.235")
state({ power = false, energy = false })
T.eq("a light that stops metering loses its power", Variables["POWER"], nil)
T.eq("and its energy", Variables["ENERGY"], nil)
ReceivedFromProxy(SHELLY, "UPDATE_STATE", { light = "{", state = "{" })
T.eq("a STATE it can't read changes nothing", light.online, true)

T.section("losing the Shelly")
ReceivedFromProxy(SHELLY, "UPDATE_DISCONNECT", {})
T.eq("OFFLINE takes the light offline", light.online, false)
T.eq("disconnected", updates["Driver Status"], "Disconnected")
state()
OBC[SHELLY](SHELLY, "SHELLY_LIGHT", false)
T.eq("an unbind does too", light.online, false)
proxied = {}
OBC[SHELLY](SHELLY, "SHELLY_LIGHT", true)
T.eq("a bind asks for the state", lastTo(SHELLY), "REFRESH_STATE")

T.finish()
