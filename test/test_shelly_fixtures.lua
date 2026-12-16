-- Tests for test/shelly_fixtures.lua's driver update and Director restart, which the Shelly suites' restart cases stand
-- on: what Director keeps through each, and that the next driver has nothing of the last one but what it saved.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_fixtures.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local IP, MAC = "192.0.2.21", "02000000A001"

--- @return integer|nil id The connection of the Shelly's relay, as the driver has it.
local function relay()
  return Select(require("lib.bindings"):getDynamicBinding("relay", "switch:0"), "bindingId")
end

for _, how in ipairs(S.STOPS) do
  local kept = how == "update"
  local says = kept and "Director keeps the driver's " or "Director has lost the driver's "
  T.section("a driver " .. how)
  local a = S.plus1(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.run(5)
  local id, on = relay(), net.event("relay", "switch:0:on")
  T.truthy("a relay with its event and variable", id and ShimEvents()[on] and Variables["Output 1 State"])
  local late = false
  SetTimer("FromTheDriverBefore", 1000, function()
    late = true
  end)
  net.sleep(a)
  local had = S.declared()
  local destroyed, tellsDriver = OnDriverDestroyed, false
  OnDriverDestroyed = function()
    tellsDriver = true
    destroyed()
  end
  net.restart(how, function()
    T.eq("the driver is told that it ends only by an update", tellsDriver, kept)
    T.eq(says .. "variable", Variables["Output 1 State"] ~= nil, kept)
    T.eq(says .. "event", ShimEvents()[on] ~= nil, kept)
    T.eq(says .. "connection", ShimDynamicBindings()[id] ~= nil, kept)
    T.eq("no module of the driver before is left", package.loaded["lib.persist"], nil)
    T.eq("nor what it put in a global", RFP[id], nil)
    T.eq("nor one it set", rawget(_G, "gInitialized"), nil)
    T.truthy("but the shim's are there", ShimRestartDirector)
  end)
  T.eq("the relay is back on its connection before the Shelly is reached", relay(), id)
  T.eq("and takes commands", type(RFP[id]), "function")
  T.truthy("with its event", ShimEvents()[on])
  T.truthy("and its variable", Variables["Output 1 State"])
  T.eq("and Director has each connection, event and variable under the id it had", S.declared(), had)
  net.run(5)
  T.eq("a timer of the driver before never fires", late, false)
  net.stop()

  T.section("a driver " .. how .. " after a save that never reached storage")
  a = S.plus1(IP, MAC)
  a.awake = false
  net = S.start({ a }, { ip = IP })
  local save = C4.PersistSetValue
  function C4:PersistSetValue(key, ...)
    if key ~= "ConnectionBindings" then
      save(self, key, ...)
    end
  end
  a.awake = true
  net.run(60)
  T.truthy("the driver has its relay while it runs", relay())
  net.sleep(a)
  net.restart(how)
  T.eq("and the next one doesn't", relay(), nil)
  net.stop()
end

T.finish()
