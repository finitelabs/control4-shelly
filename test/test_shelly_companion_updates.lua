-- Tests for how the Shelly driver keeps the companion drivers its package embeds current: one Shelly item updates the
-- ones the project uses when the driver starts, through lib.embedded, and a setup that added companions checks the file
-- it added them from.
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
-- In the order of the embedded_drivers answer, as the build writes them into lib.embedded.
local COMPANIONS = { LIGHT, "shelly_shade.c4z", "shelly_thermostat.c4z", "shelly_blu.c4z" }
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
  package.loaded["lib.embedded"] =
    F.builtEmbedded(string.format('["%s"] = { "%s" },', HOST, table.concat(COMPANIONS, '", "')))
  -- DriverCentral's client, before its Cloud driver answers.
  package.loaded["cloud-client-byte"] = true
end

--- Starts the Shelly item with this id.
--- @param id integer
--- @param build string
local function start(id, build)
  freshItem(id)
  F.seedProperties(xml)
  Properties["Log Level"], Properties["Log Mode"] = "6 - Ultra", "Print"
  require("shelly.discovery").search = function()
    return require("deferred").new():resolve({})
  end
  local ok, err = T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", build)
    OnDriverInit()
    ShimLateInit()
  end)
  T.truthy(string.format("item %d loads and starts", id), ok, err)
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

--- The package names of the drivers the embedded_drivers answer has `host` embed, in the answer's order. A long answer
--- goes on in indented lines.
--- @param host string The host's folder.
--- @return string[]
local function embeddedBy(host)
  local text = assert(io.open(root .. "/.copier-answers.yml")):read("*a")
  local value, found = {}, false
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    if found and line:match("^%s+%S") then
      value[#value + 1] = line
    elseif found then
      break
    elseif line:match("^embedded_drivers:") then
      found, value[1] = true, line:sub(#"embedded_drivers:" + 1)
    end
  end
  local files = {}
  for pair in table.concat(value, " "):gsub("['\"]", ""):gmatch("%S+") do
    local name, folders = pair:match("^([^:]+):(.+)$")
    if name == host then
      for folder in folders:gmatch("[^,]+") do
        local project = assert(io.open(root .. "/drivers/" .. folder .. "/driver.c4zproj")):read("*a")
        files[#files + 1] = assert(project:match('<Driver[^>]-name="([^"]+)"'), folder) .. ".c4z"
      end
    end
  end
  return files
end

T.section("shelly.c4z embeds every driver the Shelly driver adds companions from")
do
  freshItem(1)
  local made = {
    require("shelly.light_protocol").FILE,
    require("shelly.shade_protocol").FILE,
    require("shelly.thermostat_protocol").FILE,
    require("shelly.blu_protocol").FILE,
  }
  local embedded = embeddedBy("shelly")
  local sorted = {}
  for i, file in ipairs(embedded) do
    sorted[i] = file
  end
  table.sort(sorted)
  table.sort(made)
  T.eq("the embedded_drivers answer names each companion's file", sorted, made)
  T.eq("in the order these tests give lib.embedded", embedded, COMPANIONS)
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

  T.section("Only the files the project uses are updated at start, " .. build)
  project({ 120 }, { LIGHT })
  start(120, build)
  T.eq("Director is asked to update only the one in use", asked(tcp), { LIGHT })
  T.eq("the store has this driver's " .. LIGHT, ShimFiles("C4Z_ROOT")[LIGHT], "new " .. LIGHT)
  for i = 2, #COMPANIONS do
    T.eq("a file no item uses isn't put in the store: " .. COMPANIONS[i], ShimFiles("C4Z_ROOT")[COMPANIONS[i]], nil)
  end
  tcp.restore()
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
