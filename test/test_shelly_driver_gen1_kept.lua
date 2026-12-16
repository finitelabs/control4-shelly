-- Tests for drivers/shelly/driver.lua keeping a powered Gen1 Shelly heard: its action URLs set although a request was
-- lost, and the Shelly looked for once a device that isn't one answers at its address.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_gen1_kept.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local IP, MAC = "192.0.2.21", "02000000B001"

--- How often the driver read the Shelly's actions since last asked.
local function reads(device)
  local count = 0
  for _, target in ipairs(device.calls) do
    count = count + (target == "/settings/actions" and 1 or 0)
  end
  device.calls = {}
  return count
end

for _, case in ipairs({
  { "the request for them", "^/settings/actions$" },
  { "the first one set", "^/settings/actions%?" },
  { "the second one set", "^/settings/actions%?", 1 },
}) do
  T.section("action URLs set 2 minutes after connecting, with one request lost: " .. case[1])
  local a = S.shelly1(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.run(60)
  a.sleepsAt, a.sleepsAfter = case[2], case[3]
  net.run(62)
  a.awake = true
  net.run(60)
  T.eq("it stays connected", Properties["Driver Status"], "Connected")
  net.run(240)
  for _, name in ipairs({ "out_on_url", "out_off_url" }) do
    T.contains("the next try sets " .. name, tostring(a.actions[name][1].urls[1]), "http://192.0.2.1:40345/gen1?")
  end
  reads(a)
  net.run(4 * 3600)
  T.eq("and is the last", reads(a), 0)
  net.stop()
end

T.section("an action URL the Shelly never takes")
do
  local a = S.shelly1(IP, MAC)
  local net = S.start({ a }, { ip = IP })
  net.run(125)
  local action = a.actions.out_on_url[1]
  action.urls[1] = action.urls[1]:gsub(":40345/", ":40344/")
  a.refuses = "name=out_on_url"
  net.restart("update")
  net.run(60)
  reads(a)
  local tries = {}
  for hour = 1, 4 do
    net.run(3600)
    tries[hour] = reads(a)
  end
  T.eq("is tried less and less often, down to once an hour", tries, { 4, 1, 1, 1 })
  net.stop()
end

T.finish()
