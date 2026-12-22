-- Tests for src/shelly/energy.lua: the calls that set each kind of Shelly's energy counters back to zero.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_energy.lua

local T = require("testlib")
require("c4_shim")
local Energy = require("shelly.energy")

local COUNTED = { total = 12.5, by_minute = { 0, 0, 0 } }

T.section("which counters are reset")
T.eq("none without a status", Energy.resets(nil), {})
T.eq("none on an output with no meter", Energy.resets({ ["switch:0"] = { id = 0, output = true } }), {})
T.eq(
  "each metered output's, by name",
  Energy.resets({
    ["switch:1"] = { id = 1, aenergy = COUNTED },
    ["switch:0"] = { id = 0, aenergy = COUNTED, ret_aenergy = COUNTED },
    ["input:0"] = { id = 0 },
    sys = { uptime = 3 },
  }),
  {
    { method = "Switch.ResetCounters", params = { id = 0, type = { "aenergy", "ret_aenergy" } } },
    { method = "Switch.ResetCounters", params = { id = 1, type = { "aenergy" } } },
  }
)
for kind, method in pairs({ cover = "Cover", light = "Light", pm1 = "PM1" }) do
  T.eq("a " .. kind .. "'s", Energy.resets({ [kind .. ":0"] = { id = 0, aenergy = COUNTED } }), {
    { method = method .. ".ResetCounters", params = { id = 0, type = { "aenergy" } } },
  })
end
T.eq(
  "an energy meter's, which takes no names",
  Energy.resets({
    ["em:0"] = { id = 0 },
    ["emdata:0"] = { id = 0, total_act = 5 },
    ["em1data:2"] = { id = 2, total_act_energy = 6.18 },
  }),
  {
    { method = "EM1Data.ResetCounters", params = { id = 2 } },
    { method = "EMData.ResetCounters", params = { id = 0 } },
  }
)
T.eq("not a colored light's, which has no such call", Energy.resets({ ["rgbw:0"] = { id = 0, aenergy = COUNTED } }), {})

T.finish()
