-- A fresh controller for the next device a test file loads: the shim's persist, bindings, events and timers, and
-- the driver's Lua VM, with every module the driver loads and every global it sets. A stateful module the driver adds
-- must match one of the patterns below, or the device before carries its state into the next.

local T = require("testlib")

assert(not package.loaded["lib.utils"], "fresh_controller is required before anything that loads the driver's modules")

-- The globals there are before a driver loads.
local bare = {}
for name in pairs(_G) do
  bare[name] = true
end

--- @param sameDirector? boolean Whether only the Lua VM is new, on the controller that is there.
return function(sameDirector)
  for name in pairs(_G) do
    -- The shim's harness calls aren't the driver's.
    if not bare[name] and not name:find("^Shim%u") then
      _G[name] = nil
    end
  end
  T.unload("^constants$", "^deferred$", "^version$", "^lib%.", "^shelly%.", "^drivers%-common%-public%.")
  if not sameDirector then
    T.unload("^c4_shim$", "^c4_local$", "^c4_fixtures$")
    require("c4_local")
  end
end
