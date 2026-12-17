-- Tests for the setup record the Shelly driver starts at each start: what earlier versions saved as set up becomes
-- lib.companions' record the first time, so an update adds back no companion the integrator deleted.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_setup_record.lua

local T = require("testlib")
local freshController = require("fresh_controller")
local F = require("c4_fixtures")

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")

--- Starts the Shelly driver in a fresh Lua VM on the controller that is there, with its saved values kept, then updates
--- it.
--- @param seed? table<string, string> Values to save before the start, as an earlier version did.
--- @return table<string, boolean>|nil record The record lib.companions keeps after the start.
local function start(seed)
  freshController(true)
  package.loaded["cloud-client-byte"] = true
  local persist = require("lib.persist")
  for key, value in pairs(seed or {}) do
    persist:set(key, value)
  end
  F.answerConfig(xml)
  F.seedProperties(xml)
  require("shelly.discovery").search = function()
    return require("deferred").new():resolve({})
  end
  local ok, err = T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
    OnDriverInit()
    ShimLateInit()
  end)
  T.truthy("the driver loads and starts", ok, err)
  -- A driver update: the driver saves what it holds before its Lua VM goes, and every write lands.
  T.capture(OnDriverDestroyed)
  ShimUpdateDriver()
  return require("lib.persist"):get("CompanionsSetUp")
end

--- @param record table<string, boolean>|nil
--- @return string[]
local function keys(record)
  local found = {}
  for key in pairs(record or {}) do
    found[#found + 1] = key
  end
  table.sort(found)
  return found
end

T.section("An item updated from a version that kept its own record")
local SAVED =
  { "7c:c6:b6:00:00:01", "blutrv:200", "cover:0", "cover:0:tilt", "light:0", "native:1", "rgbcct:2", "trv:0" }
local record = start({
  ShellyLightsSetUp = "light:0,native:1,rgbcct:2,",
  ShellyShadesSetUp = "cover:0,cover:0:tilt",
  ShellyBluSetUp = "7c:c6:b6:00:00:01",
  ShellyThermostatsSetUp = "trv:0,blutrv:200",
})
T.eq("records every part the four saved groups held", keys(record), SAVED)

T.section("A start leaves the four saved keys as they are")
do
  local persist = require("lib.persist")
  T.eq("as the parts each kind had at its last setup", {
    persist:get("ShellyLightsSetUp"),
    persist:get("ShellyShadesSetUp"),
    persist:get("ShellyBluSetUp"),
    persist:get("ShellyThermostatsSetUp"),
  }, { "light:0,native:1,rgbcct:2,", "cover:0,cover:0:tilt", "7c:c6:b6:00:00:01", "trv:0,blutrv:200" })
end

T.section("A later start, after a group's parts changed")
T.eq("leaves the record as it was", keys(start({ ShellyLightsSetUp = "light:0,light:1" })), SAVED)

T.section("A setup after the first start")
do
  ShimSetDriverFiles({ "shelly_light.c4z" })
  local parts = {}
  function parts:signature()
    return "light:5"
  end
  function parts:needs()
    return {
      {
        key = "light:5",
        binding = 5012,
        file = "shelly_light.c4z",
        consumer = 5002,
        class = "SHELLY_LIGHT",
        name = "Den",
      },
    }
  end
  local setup = require("shelly.setup"):new({
    { parts = parts, key = "TestSetUp", noun = "light", plural = "lights", Plural = "Lights" },
  }, function()
    return true
  end)
  T.capture(function()
    setup:due(true)
    ShimAnswerAdds()
    ShimFireTimers()
  end)
  local after = require("lib.persist"):get("CompanionsSetUp") or {}
  T.eq("adds a companion", ShimPendingAdds(), 0)
  T.truthy("records the part it set up", after["light:5"], keys(after))
end

T.section("A new item")
freshController()
record = start()
T.truthy("saves a record", record ~= nil)
T.eq("with nothing in it", keys(record), {})

T.finish()
