-- Tests for the setup record the Shelly driver starts at each start: a new item starts with an empty lib.companions
-- record, a setup records each part it sets up, and a later start keeps what is recorded.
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
--- @return table<string, boolean>|nil record The record lib.companions keeps after the start.
local function start()
  freshController(true)
  package.loaded["cloud-client-byte"] = true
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

T.section("A new item")
local record = start()
T.truthy("saves a record", record ~= nil)
T.eq("with nothing in it", keys(record), {})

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

T.section("A later start, after a driver update")
T.capture(OnDriverDestroyed)
ShimUpdateDriver()
T.eq("keeps what is recorded", keys(start()), { "light:5" })

T.finish()
