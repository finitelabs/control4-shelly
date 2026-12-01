-- Each driver.xml's header against what Director and Composer need to add the driver. A driver
-- with no proxy of its own must say <combo>true</combo>: without it Director answers the add
-- with an error and Composer shows the item with no properties.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_xml.lua

local T = require("testlib")

-- make test runs from the repo root and run_test.sh from test/, so paths start at this file.
local ROOT = (debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or ".") .. "/.."

local function read(path)
  local f = assert(io.open(path, "r"))
  local text = f:read("*a")
  f:close()
  return text
end

-- Every driver folder is checked, so a driver added later can't skip this.
local DRIVERS = {}
local ls = assert(io.popen('ls "' .. ROOT .. '/drivers"'))
for name in ls:lines() do
  local f = io.open(ROOT .. "/drivers/" .. name .. "/driver.xml", "r")
  if f then
    f:close()
    table.insert(DRIVERS, name)
  end
end
ls:close()

T.section("a driver with no proxy is a combo driver, and one with a proxy is not")
T.eq("the drivers folder has drivers", #DRIVERS > 0, true)
for _, name in ipairs(DRIVERS) do
  local xml = read(ROOT .. "/drivers/" .. name .. "/driver.xml")
  local hasProxy = xml:find("<proxy[%s>]") ~= nil
  local combo = xml:match("<combo>(.-)</combo>")
  if hasProxy then
    T.eq(name .. " has a proxy and no combo", combo, nil)
  else
    T.eq(name .. " has no proxy and is a combo driver", combo, "true")
  end
end

T.finish()
