-- A fresh controller for the next device a test file loads: the shim's persist, bindings, events and timers, and
-- every module the driver loads. A stateful module the driver adds must match one of these patterns, or the device
-- before carries its state into the next.

local T = require("testlib")

return function()
  T.unload(
    "^c4_shim$",
    "^c4_local$",
    "^c4_fixtures$",
    "^constants$",
    "^deferred$",
    "^version$",
    "^lib%.",
    "^shelly%.",
    "^drivers%-common%-public%."
  )
  require("c4_local")
end
