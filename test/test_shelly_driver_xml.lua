-- Each driver.xml's header against what Director and Composer need to add the driver. A driver
-- with no proxy of its own must say <combo>true</combo>: without it Director answers the add
-- with an error and Composer shows the item with no properties.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_xml.lua

local T = require("testlib")

local DRIVERS = { "shelly", "shelly_blu", "shelly_light", "shelly_shade", "shelly_thermostat" }

-- make test runs from the repo root and run_test.sh from test/, so paths start at this file.
local ROOT = (debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or ".") .. "/.."

local function read(path)
  local f = assert(io.open(path, "r"))
  local text = f:read("*a")
  f:close()
  return text
end

T.section("a driver with no proxy is a combo driver, and one with a proxy is not")
for _, name in ipairs(DRIVERS) do
  local xml = read(ROOT .. "/drivers/" .. name .. "/driver.xml")
  local hasProxy = xml:find("<proxy%s") ~= nil
  local combo = xml:match("<combo>(.-)</combo>")
  if hasProxy then
    T.eq(name .. " has a proxy and no combo", combo, nil)
  else
    T.eq(name .. " has no proxy and is a combo driver", combo, "true")
  end
end

T.finish()
