-- Tests for src/shelly/setup.lua with the real lib.companions: which parts of the device a setup gives a companion when
-- the driver starts it and when it is asked for, after companions were deleted or unbound, after parts went, came back
-- or were left without one by a setup that failed, for parts another driver's companion has, and for another device.
-- Also what a setup logs.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_setup.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
require("lib.utils")

local clock = F.virtualClock()
local companions = require("lib.companions")
local persist = require("lib.persist")
local Setup = require("shelly.setup")

local ME, ROOM = C4:GetDeviceID(), 10
local FILE, CONSUMER, CLASS = "shelly_light.c4z", 5002, "SHELLY_LIGHT"

-- It asks the controller over a socket, which the shim has only where LuaSocket is installed.
function RefreshNavs() end
print = function() end

-- The companions asked for, by name, and those the controller never answers for.
local added, unanswered = {}, {}
local addDevice = C4.AddDevice
function C4:AddDevice(file, room, name, callback)
  added[#added + 1] = name
  if not unanswered[name] then
    addDevice(self, file, room, name, callback)
  end
end
--- What was asked for since the last call.
local function addedSince()
  local names = table.concat(added, ",")
  added = {}
  return names
end

-- What was logged at the print level, each line as written.
local printed = {}
local log = require("lib.logging")
local logPrint = log.print
function log:print(text, ...)
  printed[#printed + 1] = text:format(...)
  return logPrint(self, text, ...)
end

-- How many setups lib.companions started, whatever they set up.
local runs = 0
local setupAll = companions.setup
function companions:setup(needs, options)
  runs = runs + 1
  return setupAll(self, needs, options)
end

--- The parts lib.companions has recorded as set up.
--- @return string
local function recorded()
  local keys = TableKeys(persist:get("CompanionsSetUp", {}) or {})
  table.sort(keys)
  return table.concat(keys, ",")
end

--- Parts of one kind, each on a binding of its own, named by its key.
local Parts = {}
Parts.__index = Parts

--- @param first integer The first part's binding.
local function newParts(first)
  return setmetatable({ first = first, bindings = {}, here = {}, count = 0 }, Parts)
end

--- The device has these parts from now on.
--- @param ... string
function Parts:have(...)
  self.here = {}
  for _, key in ipairs({ ... }) do
    if not self.bindings[key] then
      self.bindings[key] = self.first + self.count
      self.count = self.count + 1
    end
    self.here[key] = true
  end
end

function Parts:signature()
  local keys = TableKeys(self.here)
  table.sort(keys)
  return table.concat(keys, ",")
end

--- One need for each part, but those another driver's companion has, when `covers` says which.
function Parts:needs()
  local needs = {}
  for key in self:signature():gmatch("[^,]+") do
    if not (self.covers and self.covers[key]) then
      needs[#needs + 1] =
        { key = key, binding = self.bindings[key], file = FILE, consumer = CONSUMER, class = CLASS, name = key }
    end
  end
  return needs
end

--- The companion bound to a part, nil when none is.
--- @param key string
--- @return integer|nil id
function Parts:companion(key)
  return (next(C4:GetBoundConsumerDevices(ME, self.bindings[key]) or {}))
end

--- The parts that have a companion.
--- @return string
function Parts:bound()
  local keys = {}
  for key in pairs(self.bindings) do
    if self:companion(key) then
      keys[#keys + 1] = key
    end
  end
  table.sort(keys)
  return table.concat(keys, ",")
end

--- Delete a part's companion from the project.
--- @param key string
function Parts:delete(key)
  local id = self:companion(key)
  C4:Unbind(id, CONSUMER)
  local devices = C4:GetDevices({})
  devices[id], devices[id + 1] = nil, nil
  ShimSetDevices(devices)
end

local lamps, blinds, setup

--- A part's connection goes with its binding, and the sync that found it gone tells the setup. The companion that was
--- on it stays, bound to nothing.
--- @param parts table
--- @param key string
local function lose(parts, key)
  parts.here[key] = nil
  C4:RemoveDynamicBinding(parts.bindings[key])
  setup:removed(parts, { key })
end

--- Let the setups under way run out.
local function settle()
  for _ = 1, 60 do
    ShimAnswerAdds()
    clock.run(1000)
  end
end

--- The device was read.
local function sync()
  setup:due(true)
end

--- A project in which each of these lamps has its companion.
--- @param ... string
local function fresh(...)
  ShimResetDynamicBindings()
  ShimSetDevices({ [ROOM] = { deviceName = "Kitchen", driverFileName = "roomdevice.c4i" } })
  ShimSetRoom(ROOM)
  ShimSetDriverFiles({ FILE })
  companions:reset()
  companions:begin({})
  persist:delete("TestLamps")
  persist:delete("TestBlinds")
  persist:delete("ShellySetUpMac")
  unanswered = {}
  lamps, blinds = newParts(100), newParts(200)
  setup = Setup:new({
    { parts = lamps, key = "TestLamps", noun = "lamp", plural = "lamps", Plural = "Lamps" },
    { parts = blinds, key = "TestBlinds", noun = "blind", plural = "blinds", Plural = "Blinds" },
  }, function()
    return true
  end)
  lamps:have(...)
  sync()
  settle()
  addedSince()
end

T.section("a companion that was deleted")
fresh("attic", "cellar")
T.eq("each part has its companion", lamps:bound(), "attic,cellar")
lamps:delete("attic")
sync()
settle()
T.eq("isn't added again while the parts stay the same", addedSince(), "")
lamps:have("attic", "cellar", "hall")
sync()
settle()
T.eq("nor with a new part, which gets its own", addedSince(), "hall")
T.eq("so the others are as they were", lamps:bound(), "cellar,hall")
lose(lamps, "hall")
sync()
settle()
T.eq("nor when a part goes", addedSince(), "")
T.truthy("but a setup asked for", setup:askAll())
settle()
T.eq("adds it", addedSince(), "attic")
T.eq("on its part", lamps:bound(), "attic,cellar")

T.section("a companion that was unbound")
fresh("attic", "cellar")
local attic = lamps:companion("attic")
C4:Unbind(attic, CONSUMER)
lamps:have("attic", "cellar", "hall")
sync()
settle()
T.eq("a new part gets one of its own, not this one", addedSince(), "hall")
T.eq("which stays unbound", lamps:bound(), "cellar,hall")
setup:askAll()
settle()
T.eq("a setup asked for binds it again", lamps:companion("attic"), attic)
T.eq("and adds none", addedSince(), "")

T.section("one part asked for")
fresh("attic", "cellar", "hall")
lamps:delete("attic")
lamps:delete("cellar")
setup:ask(lamps, "cellar")
settle()
T.eq("gets its companion alone", addedSince(), "cellar")
T.eq("and the other deleted one stays deleted", lamps:bound(), "cellar,hall")

T.section("a connection that goes with its binding and comes back")
fresh("attic", "cellar", "hall")
lamps:delete("attic")
local cellar = lamps:companion("cellar")
lose(lamps, "cellar")
lamps:have("attic", "cellar", "hall")
sync()
settle()
T.eq("before the next setup is due: has its companion again", lamps:companion("cellar"), cellar)
T.eq("and the deleted one stays deleted", addedSince(), "")
lose(lamps, "cellar")
sync()
settle()
lamps:have("attic", "cellar", "hall")
sync()
settle()
T.eq("after it: has it again too", lamps:companion("cellar"), cellar)
T.eq("with the deleted one still deleted", addedSince(), "")

T.section("a connection that goes and comes back while its group is set up")
lamps:have("attic", "cellar", "hall", "porch")
sync()
T.truthy("a setup runs", companions.running)
lose(lamps, "cellar")
lamps:have("attic", "cellar", "hall", "porch")
settle()
T.eq("it has its companion again once that ends", lamps:companion("cellar"), cellar)
T.eq("and only the new part gets a new one", addedSince(), "porch")

T.section("a connection that goes and comes back while another group is set up")
blinds:have("north")
sync()
T.truthy("a setup runs", companions.running)
lose(lamps, "cellar")
lamps:have("attic", "cellar", "hall", "porch")
settle()
T.eq("it has its companion again once that ends", lamps:companion("cellar"), cellar)
T.eq("and only the other group's part gets a new one", addedSince(), "north")

T.section("a part that leaves the device and comes back")
fresh("attic", "cellar", "hall")
lamps:delete("attic")
lamps:delete("cellar")
lose(lamps, "cellar")
sync()
settle()
T.eq("is gone", addedSince(), "")
lamps:have("attic", "cellar", "hall")
sync()
settle()
T.eq("is set up again, alone", addedSince(), "cellar")

T.section("a group whose part went for good")
fresh("attic", "cellar")
lose(lamps, "cellar")
local before = runs
sync()
settle()
T.truthy("is set up once at most", runs <= before + 1)
T.eq("which adds nothing", addedSince(), "")
T.eq("and saves its parts", persist:get("TestLamps"), "attic")
before = runs
sync()
settle()
T.eq("so the next sync sets nothing up", runs, before)

T.section("another device whose parts have the same keys")
fresh("attic", "cellar")
cellar = lamps:companion("cellar")
lamps:delete("attic")
setup:readFrom("020000000031")
sync()
settle()
T.eq("the first one known is the one the parts were set up for", addedSince(), "")
setup:readFrom("020000000031")
setup:readFrom(nil)
sync()
settle()
T.eq("nothing is set up while it is the same, or not known", addedSince(), "")
setup:readFrom("020000000032")
sync()
settle()
T.eq("another one's part without a companion gets one", addedSince(), "attic")
T.eq("and the other keeps its own", lamps:companion("cellar"), cellar)

T.section("a new part whose setup fails")
fresh("attic", "cellar")
lamps:delete("attic")
unanswered.hall = true
lamps:have("attic", "cellar", "hall", "porch")
sync()
settle()
T.eq("is tried once until the next sync", addedSince(), "hall,porch")
T.eq("and the parts aren't saved", persist:get("TestLamps"), "attic,cellar")
unanswered = {}
sync()
settle()
T.eq("the next sync sets up the one that still has none", addedSince(), "hall")
T.eq("and saves them all", persist:get("TestLamps"), "attic,cellar,hall,porch")
T.eq("with the deleted one left deleted", lamps:bound(), "cellar,hall,porch")

T.section("a .c4z file that is missing from the controller")
fresh("attic", "cellar")
lamps:delete("attic")
ShimSetDriverFiles({})
lamps:have("attic", "cellar", "hall")
sync()
settle()
T.eq("the new part stays without", lamps:bound(), "cellar")
T.eq("nor are the parts saved", persist:get("TestLamps"), "attic,cellar")
ShimSetDriverFiles({ FILE })
addedSince()
sync()
settle()
T.eq("until the file is there at a sync", addedSince(), "hall")
lamps:delete("cellar")
ShimSetDriverFiles({})
setup:askAll()
settle()
T.eq("a setup asked for without it gives none", lamps:bound(), "hall")
ShimSetDriverFiles({ FILE })
addedSince()
sync()
settle()
T.eq("and is done once the file is there", addedSince(), "attic,cellar")

T.section("the order of the groups")
fresh()
lamps:have("attic", "cellar")
blinds:have("north")
sync()
settle()
T.eq("a first setup goes through them in turn", addedSince(), "attic,cellar,north")
lamps:delete("attic")
blinds:delete("north")
setup:askAll()
settle()
T.eq("as does one asked for", addedSince(), "attic,north")
lamps:delete("attic")
blinds:delete("north")
blinds:have("north", "south")
sync()
T.truthy("one asked for while another runs", companions.running and setup:askAll())
settle()
T.eq("follows it, and starts over with the first", addedSince(), "south,attic,north")

-- An asked setup ignores the record. In the driver askAll empties the record first, so this marks the part set up
-- by hand to tell the two apart.
T.section("a setup asked for, for a part recorded as set up while it waits")
fresh("attic", "cellar")
lamps:delete("attic")
blinds:have("north")
sync()
T.truthy("waits for the one that runs", companions.running and setup:askAll())
companions:markDone({ "attic" })
settle()
T.eq("sets the part up all the same", addedSince(), "north,attic")

T.section("parts not known yet, as after a restart of the driver")
fresh("attic", "cellar")
blinds:have("north")
sync()
settle()
addedSince()
lamps:delete("attic")
lamps:have()
blinds:delete("north")
setup:ask(blinds, "north")
settle()
T.eq("another group is set up", addedSince(), "north")
T.eq("while theirs keeps its parts", persist:get("TestLamps"), "attic,cellar")
lamps:have("attic", "cellar")
before = runs
sync()
settle()
T.eq("and they aren't set up again once known", addedSince(), "")
T.eq("nor is a setup started for them", runs, before)
lamps:have()
setup:askAll()
settle()
lamps:have("attic", "cellar")
sync()
settle()
T.eq("unless a setup was asked for meanwhile", addedSince(), "attic")

T.section("what a setup logs")
fresh("attic", "cellar")
lamps:delete("attic")
lose(lamps, "cellar")
printed = {}
before = runs
sync()
settle()
T.eq("one the driver starts runs", runs, before + 1)
T.eq("and logs nothing when it sets nothing up", printed, {})
printed = {}
setup:askAll()
settle()
T.eq("one asked for logs what it sets up and how it went", printed, {
  "Setting up 1 lamp(s)",
  "Lamps set up: 0 already bound, 0 bound again, 0 taken from this room, 1 added, 0 not needed, 0 failed",
})

T.section("a part whose companion another driver is adding")
--- @param asks fun() Starts the setup, with the attic's companion deleted and the hall's held up by another driver.
local function contested(asks)
  fresh("attic", "cellar")
  lamps:delete("attic")
  local waits = true
  function lamps:wanted(need)
    if need.key == "hall" and waits then
      return false, 40000
    end
    return true
  end
  lamps:have("attic", "cellar", "hall")
  asks()
  for _ = 1, 30 do
    ShimAnswerAdds()
    clock.run(1000)
  end
  T.eq("it gets none yet", lamps:companion("hall"), nil)
  waits = false
  settle()
end
contested(sync)
T.eq("then it alone gets one, as the other driver added none", addedSince(), "hall")
contested(function()
  setup:askAll()
end)
T.eq("a setup asked for gives the deleted one's part a new one as well", addedSince(), "attic,hall")

T.section("a part whose companion another driver has")
fresh("attic")
lamps.covers = { cellar = true }
function lamps:covered()
  local keys = TableKeys(self.covers)
  table.sort(keys)
  return keys
end
lamps:have("attic", "cellar")
sync()
settle()
T.eq("gets none here", addedSince(), "")
T.eq("and is recorded as set up", recorded(), "attic,cellar")
lamps.covers = {}
lamps:have("attic", "cellar", "hall")
sync()
settle()
T.eq("once that companion is deleted, a new part doesn't bring it one here", addedSince(), "hall")
setup:askAll()
settle()
T.eq("but a setup asked for does", addedSince(), "cellar")
function lamps:wanted(need)
  -- Another driver gives it one as its turn comes, so it waits on none.
  if need.key == "porch" then
    self.covers.porch = true
    return false
  end
  return true
end
lamps:have("attic", "cellar", "hall", "porch")
sync()
settle()
T.eq("one that gets one while a setup runs gets none here", addedSince(), "")
T.eq("and is recorded once that setup ends", recorded(), "attic,cellar,hall,porch")
lamps.wanted = nil
lamps.covers = {}
lamps:have("attic", "cellar", "hall", "porch", "shed")
sync()
settle()
T.eq("so it isn't added once that companion is deleted either", addedSince(), "shed")

T.section("a group whose parts all have another driver's companion")
fresh()
lamps.covers = { attic = true }
function lamps:covered()
  local keys = TableKeys(self.covers)
  table.sort(keys)
  return keys
end
lamps:have("attic")
setup:askAll()
T.eq("has them recorded by a setup asked for, which adds none", recorded(), "attic")
T.eq("and saves its parts, so a sync doesn't run it again", persist:get("TestLamps"), "attic")
lamps.covers = {}
lamps:have("attic", "hall")
sync()
settle()
T.eq("so a new part brings back none of theirs", addedSince(), "hall")

T.section("a part another driver's companion got since its group last ran")
fresh("attic")
lamps.covers = { cellar = true }
function lamps:covered()
  local keys = TableKeys(self.covers)
  table.sort(keys)
  return keys
end
lamps:have("attic", "cellar")
persist:set("TestLamps", "attic,cellar")
before = runs
sync()
T.eq("sets nothing up", runs, before)
T.eq("but is recorded at the next sync", recorded(), "attic,cellar")

T.eq("with no error on the way", clock.errors, {})
T.finish()
