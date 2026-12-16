-- Tests for how the Shelly driver updates the project's older companions to its own version: one Shelly item does it
-- when the driver starts, and a setup that added companions checks the file it added them from.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_companion_updates.lua

local T = require("testlib")
local freshController = require("fresh_controller")
local F = require("c4_fixtures")

local HOST = "shelly.c4z"
local LIGHT = "shelly_light.c4z"
local COMPANIONS = { "shelly_blu.c4z", LIGHT, "shelly_shade.c4z", "shelly_thermostat.c4z" }
local OLD, NEW = "20261101", "20261216"

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")

local me
function C4:GetDeviceID()
  return me
end
function C4:GetDriverFileName()
  return HOST
end
function C4:UpdateProperty(name, value)
  Properties[name] = value
end
F.answerConfig(xml)
local configInfo = C4.GetDriverConfigInfo
function C4:GetDriverConfigInfo(section)
  return section == "version" and NEW or configInfo(self, section)
end

--- Sets the version a file's items run, which Director unpacks once the project has one.
--- @param file string
--- @param version string|nil None when the project has no item of it.
local function setRunning(file, version)
  ShimFiles("C4Z_ROOT/" .. file:gsub("%.c4z$", ""))["driver.xml"] = version
    and "<devicedata><version>" .. version .. "</version></devicedata>"
end

--- A new project: the Shelly items, an item on the old version for each companion file given, and a store with the old
--- copy of those and none of the rest. This driver's package carries every companion.
--- @param shellys integer[]
--- @param used string[]
local function project(shellys, used)
  local devices = {}
  for _, id in ipairs(shellys) do
    devices[id] = { deviceName = "Shelly", driverFileName = HOST, roomId = 7 }
  end
  for _, file in ipairs(COMPANIONS) do
    ShimFiles("C4Z/c4z")[file] = "new " .. file
    ShimFiles("C4Z_ROOT")[file] = nil
    setRunning(file, nil)
  end
  for i, file in ipairs(used) do
    devices[500 + i] = { deviceName = file, driverFileName = file, roomId = 7 }
    ShimFiles("C4Z_ROOT")[file] = "old " .. file
    setRunning(file, OLD)
  end
  ShimSetDevices(devices)
end

--- Gives the Shelly item with this id its own Lua VM, with nothing of the driver's loaded yet.
--- @param id integer
local function freshItem(id)
  me = id
  freshController(true)
  -- What the build writes in.
  package.loaded["lib.driver-filenames"] = { HOST, COMPANIONS[1], COMPANIONS[2], COMPANIONS[3], COMPANIONS[4] }
  -- DriverCentral's client, before its Cloud driver answers.
  package.loaded["cloud-client-byte"] = true
end

--- Starts the Shelly item with this id.
--- @param id integer
--- @param build string
--- @param prepare? fun() Called before the driver loads.
--- @return string output
local function start(id, build, prepare)
  freshItem(id)
  F.seedProperties(xml)
  Properties["Log Level"], Properties["Log Mode"] = "6 - Ultra", "Print"
  require("shelly.discovery").search = function()
    return require("deferred").new():resolve({})
  end
  if prepare then
    prepare()
  end
  local ok, err, output = T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", build)
    OnDriverInit()
    ShimLateInit()
  end)
  T.truthy(string.format("item %d loads and starts", id), ok, err)
  return output
end

--- The files Director was asked to update since the last call, in order.
--- @param tcp table What F.captureTcpClient gave.
--- @return string[]
local function asked(tcp)
  local files = {}
  for _, write in ipairs(tcp.writes) do
    files[#files + 1] = write:match("UpdateProjectC4i.->([%w_]+%.c4z)<")
  end
  tcp.writes = {}
  return files
end

for _, build in ipairs({ "oss", "drivercentral" }) do
  T.section("Every Shelly item starts after an update, and only the lowest id updates the companions, " .. build)
  project({ 130, 120, 125 }, COMPANIONS)
  local tcp = F.captureTcpClient()
  start(130, build)
  T.eq("a higher id asks for nothing", asked(tcp), {})
  T.eq("and leaves the store alone", ShimFiles("C4Z_ROOT")[LIGHT], "old " .. LIGHT)
  start(120, build)
  T.eq("the lowest asks for each file once", asked(tcp), COMPANIONS)
  for _, file in ipairs(COMPANIONS) do
    T.eq("with this driver's copy of " .. file, ShimFiles("C4Z_ROOT")[file], "new " .. file)
  end
  start(125, build)
  T.eq("another higher id asks for nothing, though Director has updated none yet", asked(tcp), {})

  T.section("A companion file with no item in the project is left out of the store, " .. build)
  project({ 120 }, { LIGHT })
  start(120, build)
  T.eq("only the one in use is updated", asked(tcp), { LIGHT })
  T.eq("the store has no other", {
    ShimFiles("C4Z_ROOT")["shelly_blu.c4z"],
    ShimFiles("C4Z_ROOT")["shelly_shade.c4z"],
    ShimFiles("C4Z_ROOT")["shelly_thermostat.c4z"],
  }, {})
  tcp.restore()
end

T.section("Without a license the companions wait for it")
do
  project({ 120 }, { LIGHT })
  local tcp = F.captureTcpClient()
  local drivercentral
  start(120, "drivercentral", function()
    drivercentral = require("lib.drivercentral")
    drivercentral.PRODUCT_ID = 0
  end)
  T.eq("nothing is updated at the start", asked(tcp), {})
  T.capture(function()
    drivercentral.PRODUCT_ID, DC_X = 1008, 1
    DC_OnDriverStatus()
  end)
  T.eq("they are once it is back", asked(tcp), { LIGHT })
  DC_X = nil
  tcp.restore()
end

T.section("A controller that doesn't give the driver's file name")
do
  project({ 120, 130 }, { LIGHT })
  local tcp, fileName = F.captureTcpClient(), C4.GetDriverFileName
  C4.GetDriverFileName = nil
  start(130, "oss")
  T.eq("still has the lowest id alone", asked(tcp), {})
  start(120, "oss")
  T.eq("update them", asked(tcp), { LIGHT })
  C4.GetDriverFileName = fileName
  tcp.restore()
end

T.section("An update that can't be made is logged, and the driver starts")
do
  project({ 120 }, { LIGHT })
  local write = C4.FileWrite
  C4.FileWrite = function()
    return -1
  end
  local output = start(120, "oss")
  C4.FileWrite = write
  T.contains("with the reason", output, "Could not update the companion drivers: failed to write " .. LIGHT)
end

T.section("A setup that adds a companion from an old copy in the store updates it")
do
  project({ 120 }, {})
  ShimFiles("C4Z_ROOT")[LIGHT] = "old " .. LIGHT
  freshItem(120)
  local tcp = F.captureTcpClient()
  local parts = {}
  function parts:signature()
    return "light:0"
  end
  function parts:needs()
    return { { binding = 5012, file = LIGHT, consumer = 5002, class = "SHELLY_LIGHT", name = "Kitchen" } }
  end
  local setup = require("shelly.setup"):new({
    { parts = parts, key = "TestSetUp", noun = "light", plural = "lights", Plural = "Lights" },
  }, function()
    return true
  end)
  T.capture(function()
    setup:due(true)
  end)
  T.eq("one is being added", ShimPendingAdds(), 1)
  T.eq("from the copy the store had, whose version nothing tells", ShimFiles("C4Z_ROOT")[LIGHT], "old " .. LIGHT)
  setRunning(LIGHT, OLD)
  T.capture(function()
    ShimAnswerAdds()
    ShimFireTimers()
  end)
  T.eq("once the setup ends, Director is asked to update it", asked(tcp), { LIGHT })
  T.eq("to this driver's copy", ShimFiles("C4Z_ROOT")[LIGHT], "new " .. LIGHT)
  tcp.restore()
end

T.finish()
