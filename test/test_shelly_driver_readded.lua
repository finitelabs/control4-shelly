-- Tests for drivers/shelly/driver.lua added for a Shelly that a Shelly driver was removed from: that driver's webhooks
-- and action URLs, which stay on the Shelly, give way to the new one's, and no one else's do, such as those of a
-- driver still set up for it.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_readded.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

--- An action's first entry's URLs.
local function urls(device, action)
  return device.actions[action][1].urls
end

T.section("a sleeping Gen1 Shelly whose driver was deleted and added again")
do
  local a = S.gen1Flood("192.0.2.40", "02000000B011")
  local elsewhere = "http://192.0.2.9:40123/gen1?k=" .. ("a"):rep(32)
  a.actions.flood_gone_url[1] = { index = 0, enabled = true, urls = { "http://installer/siren", elsewhere } }
  local first = S.start({ a }, { ip = "192.0.2.40", id = 123 })
  first.wake(a, 5)
  first.stop()
  local old = urls(a, "report_url")[1]
  T.contains("the first driver's URL is on the Shelly", tostring(old), "http://192.0.2.1:40123/gen1?")

  local net = S.start({ a }, { ip = "192.0.2.40", id = 456 })
  net.wake(a, 5)
  net.run(60)
  T.eq("the new driver is set up, and the Shelly asleep", Properties["Driver Status"], "Sleeping")
  T.eq("its URL takes the old one's place", #urls(a, "report_url"), 1)
  T.contains("in each action", urls(a, "flood_detected_url")[1], "http://192.0.2.1:40456/gen1?")
  T.contains("ahead of any others", urls(a, "flood_gone_url")[1], "http://192.0.2.1:40456/gen1?")
  T.eq("an installer's and another controller's stay", { unpack(urls(a, "flood_gone_url"), 2) }, {
    "http://installer/siren",
    elsewhere,
  })
  a.awake, a.status.flood = true, true
  net.report(a, "flood_detected_url")
  T.eq("so its alarm reaches the new driver", net.told("sensor", "flood:0"), "OPENED")
  net.stop()
end

T.section("a powered Gen1 Shelly whose driver was deleted and added again")
do
  local a = S.shelly1("192.0.2.21", "02000000B001")
  local first = S.start({ a }, { ip = "192.0.2.21", id = 123 })
  first.run(125)
  first.stop()
  T.contains("the first driver's URL is on the Shelly", tostring(urls(a, "out_on_url")[1]), ":40123/gen1?")
  a.actions.out_off_url[1].urls = { "http://installer/off" }
  local net = S.start({ a }, { ip = "192.0.2.21", id = 456 })
  net.run(5)
  T.contains("the new driver's takes its place at once", urls(a, "out_on_url")[1], ":40456/gen1?")
  T.eq("and an installer's stays", urls(a, "out_off_url"), { "http://installer/off" })
  net.stop()
end

T.section("a Gen4 battery Shelly, full, whose driver was deleted and added again")
do
  local a = S.flood("192.0.2.17", "02000000A007")
  local first = S.start({ a }, { ip = "192.0.2.17", id = 123 })
  first.wake(a, 5)
  first.stop()
  T.eq("the first driver's webhooks are on the Shelly", #a.hooks, 2)
  local old = a.hooks[1].urls[1]
  local elsewhere = old:gsub("192.0.2.1:", "192.0.2.9:")
  local function add(name, url)
    a.nextHook = a.nextHook + 1
    a.hooks[#a.hooks + 1] =
      { id = a.nextHook, name = name, event = "flood.alarm", cid = 0, enable = true, urls = { url } }
  end
  add("c4-123-flood0-alarm", elsewhere)
  add("siren", old)
  for i = 1, 6 do
    add("installer " .. i, "http://installer/" .. i)
  end
  T.eq("which is full", #a.hooks, 10)

  local net = S.start({ a }, { ip = "192.0.2.17", id = 456 })
  net.wake(a, 5)
  T.eq("the new driver has room for all of its own", Properties["Driver Status"], "Sleeping")
  local names = {}
  for _, hook in ipairs(a.hooks) do
    names[#names + 1] = hook.name
  end
  T.eq("in place of the removed driver's alone", names, {
    "c4-123-flood0-alarm",
    "siren",
    "installer 1",
    "installer 2",
    "installer 3",
    "installer 4",
    "installer 5",
    "installer 6",
    "c4-456-flood0-alarm",
    "c4-456-flood0-alarm_off",
  })
  T.eq("another controller's stays", a.hooks[1].urls[1], elsewhere)
  net.stop()
end

--- A Gen1 Flood whose alarm calls another system too.
--- @return FakeShelly
local function besideSiren(...)
  local device = S.gen1Flood(...)
  device.actions.flood_detected_url[1] = { index = 0, enabled = true, urls = { "http://installer/siren" } }
  return device
end

T.section("a second driver given a Shelly that another one in the project is set up for")
for _, case in ipairs({
  { "a Gen4 Flood", S.flood, 60 },
  { "a Gen4 Flood, refreshed before it shows sleeping", S.flood, 2 },
  { "a Gen1 Flood", S.gen1Flood, 60 },
  { "a Gen1 Flood, refreshed before it shows sleeping", S.gen1Flood, 2 },
  { "a Gen1 Flood, not refreshed", S.gen1Flood, 60, true },
  { "a Gen1 Flood that calls another system too", besideSiren, 60 },
}) do
  local name, a = case[1], case[2]("192.0.2.17", "02000000A007")
  --- The ids of the drivers the Shelly calls on an alarm.
  local function called()
    local out = {}
    for _, hook in ipairs(a.hooks or {}) do
      if hook.event == "flood.alarm" then
        out[#out + 1] = hook.urls[1]:match(":40(%d+)/")
      end
    end
    for _, url in ipairs(a.actions and urls(a, "flood_detected_url") or {}) do
      out[#out + 1] = url:match(":40(%d+)/")
    end
    return out
  end
  local first = S.start({ a }, { ip = "192.0.2.17", id = 123 })
  first.wake(a, 5)
  T.eq(name .. " calls the first", called(), { "123" })
  local its = { ["MAC Address"] = Properties["MAC Address"], ["IP Address"] = Properties["IP Address"] }
  first.stop()

  local net = S.start({ a }, { ip = "192.0.2.17", id = 456 })
  ShimSetDevices({ [123] = { deviceName = "Shelly", driverFileName = C4:GetDriverFileName(), roomId = 7 } })
  local real = GetDeviceProperties
  GetDeviceProperties = function(id)
    return id == 123 and its or real(id)
  end
  net.wake(a, 5)
  net.run(case[3])
  T.eq("and still does", called()[1], "123")
  T.eq("beside the second, where it keeps more than one call", #called(), a.hooks and 2 or 1)
  its["MAC Address"] = "02:00:00:00:C0:DE"
  if not case[4] then
    ExecuteCommand("Refresh_Device", {})
  end
  net.wake(a, 5)
  net.run(60)
  T.eq("once the first is set up for another, only the second is called", called(), { "456" })
  GetDeviceProperties = real
  net.stop()
end

T.finish()
