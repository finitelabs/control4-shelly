-- lib.blind's own tests (test/test_blind_proxy.lua), run against the Shelly Shade in place of the template's rig:
-- the Shelly driver feeds a Shelly Shade the same words the rig's device does, so every case holds for it too.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_shade_blind.lua

local F = require("c4_fixtures")

local HERE = debug.getinfo(1, "S").source:match("@(.*[/\\])") or "./"
local SHADE = HERE .. "../drivers/shelly_shade/driver.lua"

local load = dofile
function dofile(path)
  if type(path) == "string" and path:match("blind_rig%.lua$") then
    return F.dofileBuild(SHADE, "oss")
  end
  return load(path)
end

load(HERE .. "test_blind_proxy.lua")
