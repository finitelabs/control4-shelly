-- Each driver.xml's header against what Director and Composer need to add the driver. A driver
-- with no proxy of its own must say <combo>true</combo>: without it Director answers the add
-- with an error and Composer shows the item with no properties.
--
-- And the Shelly driver's command lists against the driver's own: a command's choices are typed into driver.xml, so
-- programming shows them without the driver running, and must be the ones the driver takes.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_xml.lua

local T = require("testlib")

local ROOT = require("c4_fixtures").repoRoot()

local function read(path)
  local f = assert(io.open(path, "r"))
  local text = f:read("*a")
  f:close()
  return text
end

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

--- The items of a command's LIST param, as driver.xml types them.
--- @param xml string
--- @param command string
--- @param param string
--- @return string[]
local function choices(xml, command, param)
  local items = {}
  local body = xml:match("<command>%s*<name>" .. command .. "</name>(.-)</command>") or ""
  local list = body:match("<param>%s*<name>" .. param .. "</name>(.-)</param>") or ""
  for item in list:gmatch("<item>(.-)</item>") do
    items[#items + 1] = item
  end
  return items
end

T.section("a command's choices are the ones the driver takes")
do
  local xml = read(ROOT .. "/drivers/shelly/driver.xml")
  local function paramType(command, param)
    local body = xml:match("<command>%s*<name>" .. command .. "</name>(.-)</command>") or ""
    return (body:match("<param>%s*<name>" .. param .. "</name>%s*<type>(.-)</type>"))
  end
  for _, command in ipairs({ "Turn Output On", "Turn Output Off", "Toggle Output", "Turn Output On For" }) do
    T.eq(command .. " lists the Shelly's own outputs", paramType(command, "Output"), "DYNAMIC_LIST")
  end
  T.eq("Execute Action lists the Shelly's own actions", paramType("Execute Action", "Action"), "DYNAMIC_LIST")
  local presses = {}
  for i, press in ipairs(require("shelly.virtuals").PRESSES) do
    presses[i] = press.name
  end
  T.eq("Press Virtual Button lists every press", choices(xml, "Press Virtual Button", "Press"), presses)
end

T.finish()
