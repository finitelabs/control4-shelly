-- Tests for the Shelly BLU of a device that several Shellys have, with the real drivers (shelly_project): whichever
-- Shelly driver comes to it first adds one, and another adds it when the first doesn't after all.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_blu_two_drivers.lua

local T = require("testlib")
local S = require("shelly_fixtures")
local Project = require("shelly_project")

local HALL, GARAGE, PORCH = 500, 502, 504

--- The address of a BLU device.
--- @param i integer
--- @return string
local function addr(i)
  return string.format("7c:c6:b6:00:00:%02x", i)
end

--- A powered Shelly that has the first few of the BLU devices, or the ones from another on.
--- @param ip string
--- @param mac string
--- @param count integer The last one it has.
--- @param first? integer
--- @return FakeShelly
local function shelly(ip, mac, count, first)
  local device = S.plus1(ip, mac)
  device.config.bthome, device.status.bthome = {}, {}
  local components = {}
  for i = first or 1, count do
    components[#components + 1] = {
      key = "bthomedevice:" .. 199 + i,
      config = { id = 199 + i, addr = addr(i), name = "BLU " .. i },
      status = { id = 199 + i, rssi = -60, battery = 90, packet_id = 1, last_updated_ts = 1797000000 },
    }
  end
  device.blu = components
  device.answers = {
    ["Shelly.GetComponents"] = function()
      components = device.blu
      return { components = components, total = #components, offset = 0, cfg_rev = 1 }
    end,
    ["BTHomeDevice.GetKnownObjects"] = function()
      return { objects = {} }
    end,
  }
  return device
end

local function hall(count)
  return shelly("192.0.2.21", "020000000021", count)
end
local function garage(count, first)
  return shelly("192.0.2.22", "020000000022", count, first)
end
local function porch(count)
  return shelly("192.0.2.23", "020000000023", count)
end

--- What each device's one Shelly BLU shows.
--- @param count integer
--- @return string[]
local function oneEach(count)
  local out = {}
  for i = 1, count do
    out[i] = addr(i) .. " bound: Online"
  end
  return out
end

--- @param project table
--- @return string[] blus Each Shelly BLU, sorted by address.
local function blus(project)
  local out = project:blus()
  table.sort(out)
  return out
end

--- @param project table
--- @return table<string, integer> counts How many Shelly BLUs have each address.
local function perDevice(project)
  local counts = {}
  for _, blu in ipairs(project:blus()) do
    local address = blu:match("^%S*")
    counts[address] = (counts[address] or 0) + 1
  end
  return counts
end

--- The device a driver comes to last, as it adds them in the order of their connections, 5 s apart.
--- @param project table
--- @param id integer The driver.
--- @param count integer How many devices its Shelly has.
--- @return integer i
local function lastOf(project, id, count)
  local last, highest = 1, 0
  local connections = project.drivers[id].G.require("lib.bindings"):getDynamicBindings("blu")
  for i = 1, count do
    local bindingId = connections[addr(i)].bindingId
    if bindingId > highest then
      last, highest = i, bindingId
    end
  end
  return last
end

local SHELLYS = { { HALL, "Hall", hall }, { GARAGE, "Garage", garage }, { PORCH, "Porch", porch } }

--- The first few Shellys, each with the same three BLU devices, each one's driver some time after the one before.
--- @param count integer
--- @param gap integer In milliseconds.
local function spread(count, gap)
  local project = Project.new()
  for i = 1, count do
    if i > 1 then
      project:run(gap)
    end
    local id, name, make = unpack(SHELLYS[i])
    project:shelly(id, name, make(3))
  end
  project:run(60000)
  T.eq("each device gets one Shelly BLU", blus(project), oneEach(3))
  local all = 0
  for _, driver in pairs(project.drivers) do
    local heardBy, every = driver.G.Properties["Heard By"], true
    for i = 1, count do
      every = every and heardBy and heardBy:find(SHELLYS[i][2]) ~= nil
    end
    all = all + (every and 1 or 0)
  end
  T.eq("which every Shelly reports to", all, 3)
  project:stop()
end

-- Find and Add starts them some 5 s apart, as far apart as a driver's own adds; a controller's start, together.
for _, gap in ipairs({ 0, 300, 1000, 5500, 7000 }) do
  T.section(string.format("three BLU devices on two Shellys, the second's driver %d ms after the first's", gap))
  spread(2, gap)
end
for _, gap in ipairs({ 0, 300, 5500 }) do
  T.section(string.format("three BLU devices on three Shellys, each driver %d ms after the one before", gap))
  spread(3, gap)
end

T.section("a new Shelly BLU that is told its device only after its driver adds the next one")
do
  local project = Project.new()
  project.messageMs = 4000
  project:shelly(HALL, "Hall", hall(2))
  project:run(7000)
  T.eq("it doesn't know its device yet", #project:blus() .. " " .. project:blus()[1]:sub(1, 1), "2  ")
  project:shelly(GARAGE, "Garage", garage(2))
  project:run(60000)
  T.eq("the second driver leaves it to the first", blus(project), oneEach(2))
  project:stop()
end

T.section("two devices, with the file gone from the controller after the first one's Shelly BLU")
do
  local project = Project.new()
  project.messageMs = 4000
  local asked = 0
  project.adds = function()
    asked = asked + 1
    return asked ~= 2
  end
  project:shelly(HALL, "Hall", hall(2))
  project:run(7000)
  T.eq("the one added doesn't know its device yet", #project:blus() .. " " .. project:blus()[1]:sub(1, 1), "1  ")
  project:shelly(GARAGE, "Garage", garage(2))
  project:run(60000)
  T.eq("the second driver adds only the other one's", blus(project), oneEach(2))
  project:stop()
end

T.section("devices deleted from the Shelly before their turn")
do
  local project = Project.new()
  local device = hall(3)
  project:shelly(HALL, "Hall", device)
  project:run(1000)
  device.blu = {}
  project.drivers[HALL].G.ExecuteCommand("Refresh_Device", {})
  project:run(60000)
  T.eq("get no Shelly BLU", #project:blus(), 1)
  project:stop()
end

T.section("a list so long that the other driver's claim has ended when this one comes to the device")
do
  local project = Project.new()
  project:shelly(HALL, "Hall", hall(10))
  project:run(1000)
  local last = lastOf(project, HALL, 10)
  project:shelly(GARAGE, "Garage", garage(last, last))
  project:run(90000)
  T.eq("each device gets one Shelly BLU", blus(project), oneEach(10))
  project:stop()
end

T.section("the other driver adds the device's Shelly BLU, and is deleted before this one comes to the device")
do
  local project = Project.new()
  project:shelly(HALL, "Hall", hall(10))
  project:run(1000)
  local last = lastOf(project, HALL, 10)
  project:shelly(GARAGE, "Garage", garage(last, last))
  project:run(9000)
  T.eq("the other adds it first", perDevice(project)[addr(last)], 1)
  project:remove(GARAGE)
  project:run(80000)
  local ones = {}
  for i = 1, 10 do
    ones[addr(i)] = 1
  end
  T.eq("each device gets one Shelly BLU", perDevice(project), ones)
  project:stop()
end

T.section("shelly_blu.c4z could not be put on the controller")
do
  local project = Project.new()
  project.adds = function()
    return false
  end
  project:shelly(HALL, "Hall", hall(1))
  project:run(1000)
  local net = project:shelly(GARAGE, "Garage", garage(1))
  project:run(10000)
  local printed = table.concat(net.printed, "\n")
  T.contains("the second driver names the missing file too", printed, "Could not put shelly_blu.c4z on the controller")
  T.excludes("and doesn't say that the first is adding one", printed, "is being added by another")
  project:stop()
end

--- Both drivers come to one device together, and the Hall's is first. The controller never answers the add that one
--- asks for, and then `meanwhile` happens.
--- @param meanwhile? fun(project: table, net: table)
--- @param three? boolean A third driver comes to it too.
--- @return table project
local function unanswered(meanwhile, three)
  local project = Project.new()
  local asked = {}
  project.adds = function(from)
    asked[#asked + 1] = from
    if #asked > 1 then
      return true
    end
  end
  local net = project:shelly(HALL, "Hall", hall(1))
  project:shelly(GARAGE, "Garage", garage(1))
  if three then
    project:shelly(PORCH, "Porch", porch(1))
  end
  project:run(1000)
  T.eq("only the first driver asks for it", asked, { HALL })
  if meanwhile then
    meanwhile(project, net)
  end
  project:run(30000)
  project.asked = asked
  return project
end

T.section("the first driver's add is never answered")
do
  local project = unanswered()
  T.eq("the other waits while the first may still add it", project:blus(), {})
  project:run(10000)
  T.eq("then it adds the Shelly BLU", project:blus(), oneEach(1))
  T.eq("once", project.asked, { HALL, GARAGE })
  project:run(120000)
  T.eq("and there it stays", project:blus(), oneEach(1))
  project:stop()
end

T.section("three drivers, and the first one's add is never answered")
do
  local project = unanswered(nil, true)
  T.eq("the others wait while the first may still add it", project:blus(), {})
  project:run(10000)
  T.eq("then one of them adds the Shelly BLU", project:blus(), oneEach(1))
  project:run(120000)
  T.eq("once, by the next driver", project.asked, { HALL, GARAGE })
  T.eq("and there it stays", project:blus(), oneEach(1))
  project:stop()
end

T.section("the first driver is deleted before it adds one")
do
  local project = unanswered(function(project)
    project:remove(HALL)
  end)
  project:run(10000)
  T.eq("the other adds it", project:blus(), oneEach(1))
  project:stop()
end

T.section("the first driver is updated before it adds one")
do
  local project = unanswered(function(_, net)
    net.restart("update")
  end)
  T.eq("it adds it once it's back", project:blus(), oneEach(1))
  T.eq("by itself", project.asked, { HALL, HALL })
  project:run(120000)
  T.eq("and the other adds no second one", project:blus(), oneEach(1))
  project:stop()
end

T.section("the other driver is updated while it waits")
do
  local project = unanswered(function(project)
    project.drivers[GARAGE].net.restart("update")
  end)
  project:run(40000)
  T.eq("it still adds the Shelly BLU the first didn't", project:blus(), oneEach(1))
  project:stop()
end

T.section("a Shelly BLU that was deleted, set up again from both drivers")
do
  local project = Project.new()
  project:shelly(HALL, "Hall", hall(1))
  project:shelly(GARAGE, "Garage", garage(1))
  project:run(60000)
  for id, device in pairs(project.devices) do
    if device.driverFileName == "shelly_blu.c4z" then
      project:remove(id)
      break
    end
  end
  project.adds = function(from)
    return from ~= HALL
  end
  for _, id in ipairs({ HALL, GARAGE }) do
    project.drivers[id].G.ExecuteCommand("Set_Up_Connected_Devices", {})
  end
  project:run(40000)
  T.eq("the other adds it when the first doesn't", project:blus(), oneEach(1))
  project:stop()
end

-- lib.companions gives an add 30 s to answer, and a claim lasts 35 s.
for _, ms in ipairs({ 28000, 32000 }) do
  T.section(string.format("the first driver's add answers at %d s, near the end of its claim", ms / 1000))
  local project = Project.new()
  project.messageMs = 4000
  local late = true
  local join = Project._join
  function project:_join(G, id)
    join(self, G, id)
    if id ~= HALL then
      return
    end
    local add = G.C4.AddDevice
    function G.C4:AddDevice(file, room, name, callback)
      if not late then
        return add(self, file, room, name, callback)
      end
      late = false
      project:after(ms, function()
        local added = project:_add(file, room, name)
        local proxy = { Name = "proxy", Value = tostring(added + 1) }
        callback(added, { Name = "devices", Value = "", Attributes = {}, ChildNodes = { proxy } })
      end)
    end
  end
  local net = project:shelly(HALL, "Hall", hall(1))
  project:shelly(GARAGE, "Garage", garage(1))
  project:run(120000)
  T.falsy("the first add answered late", late)
  local after = table.concat(net.printed, "\n"):find("after its timeout", 1, true) ~= nil
  T.eq(ms > 30000 and "after the add's own timeout" or "before the add's own timeout", after, ms > 30000)
  T.eq("the device still has one Shelly BLU", project:blus(), oneEach(1))
  project:stop()
end

for _, slow in ipairs({ false, true }) do
  T.section(
    slow and "Director restarts while a driver waits on the other's adds, and that one's Shelly answers 20 s late"
      or "Director restarts while a driver waits on the other's adds"
  )
  local project = Project.new()
  local device = hall(3)
  project:shelly(HALL, "Hall", device)
  local net = project:shelly(GARAGE, "Garage", garage(3))
  project:run(10000)
  T.eq("each device has its Shelly BLU", blus(project), oneEach(3))
  T.truthy(
    "and the other driver is to set them up again",
    project.drivers[GARAGE].G.Timer["ShellySetupAgain.ShellyBluSetUp"]
  )
  device.awake = not slow
  net.printed = {}
  project:restart()
  project:run(20000)
  T.contains("which it does at its first sync", table.concat(net.printed, "\n"), "no BLU devices left to set up")
  device.awake = true
  project:run(120000)
  T.eq("and it adds no second one", blus(project), oneEach(3))
  project:stop()
end

T.finish()
