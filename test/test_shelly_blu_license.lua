-- Tests for a Shelly BLU whose Shelly driver has no active license, with the real drivers in their DriverCentral build
-- (shelly_project): its Driver Status says so in place of no Shelly having the device, after its own restart too,
-- until the license is back. A Shelly driver that gives no reason, as an older one, and the open-source build leave
-- the status as it was.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_blu_license.lua

local T = require("testlib")
local S = require("shelly_fixtures")
local Project = require("shelly_project")
local Protocol = require("shelly.blu_protocol")

-- The cloud client is left out, so DC_X is what the test sets: 0, as with no Cloud driver in the project, stops a
-- Shelly driver after the gate's five minutes.
package.preload["cloud-client-byte"] = function()
  return true
end

local HALL = 500
local ADDR = "7c:c6:b6:00:00:01"
local ONLINE = ADDR .. " bound: Online"
local OFFLINE = ADDR .. " bound: Offline: no Shelly has the device"
local UNLICENSED = ADDR .. " bound: Offline: the Shelly driver that has the device has no active license"
local GATE_MS = 5 * 60000

--- A powered Shelly with one BLU device.
--- @return FakeShelly
local function hall()
  local device = S.plus1("192.0.2.21", "020000000021")
  device.config.bthome, device.status.bthome = {}, {}
  local components = {
    {
      key = "bthomedevice:200",
      config = { id = 200, addr = ADDR, name = "BLU 1" },
      status = { id = 200, rssi = -60, battery = 90, packet_id = 1, last_updated_ts = 1797000000 },
    },
  }
  device.answers = {
    ["Shelly.GetComponents"] = function()
      return { components = components, total = #components, offset = 0, cfg_rev = 1 }
    end,
    ["BTHomeDevice.GetKnownObjects"] = function()
      return { objects = {} }
    end,
  }
  return device
end

--- A project with the Hall Shelly's driver and the Shelly BLU it set up, the license gate running.
--- @param build string
--- @return table project
--- @return table host The Shelly driver's Lua VM.
local function project(build)
  local p = Project.new()
  p.build = build
  p:shelly(HALL, "Hall", hall())
  p:run(60000)
  T.eq("the Shelly BLU is online", p:blus(), { ONLINE })
  return p, p.drivers[HALL].G
end

--- @param p table
--- @return table blu The Shelly BLU's driver.
local function bluOf(p)
  for id, device in pairs(p.devices) do
    if device.driverFileName == Protocol.FILE then
      return p.drivers[id]
    end
  end
end

T.section("the Shelly driver's license lapses")
do
  local p, host = project("drivercentral")
  host.DC_X = 0
  p:run(GATE_MS)
  T.eq("the Shelly driver stops", host.Properties["Driver Status"], "No active license")
  T.eq("its Shelly BLU says why", p:blus(), { UNLICENSED })

  for _, how in ipairs(S.STOPS) do
    local blu = bluOf(p)
    blu.run.stop(how)
    blu.run.start()
    p:run(5000)
    T.eq("and says it again after a driver " .. how, p:blus(), { UNLICENSED })
  end

  host.DC_X = 1
  p:run(60000)
  T.eq("the license back, it is online again", p:blus(), { ONLINE })
  p:stop()
end

T.section("the license comes back while the Shelly can't be reached")
do
  local p, host = project("drivercentral")
  host.DC_X = 0
  p:run(GATE_MS)
  T.eq("the Shelly BLU says the license is why", p:blus(), { UNLICENSED })
  p.drivers[HALL].net.devices[1].awake = false
  host.DC_X = 1
  p:run(30000)
  T.eq("then that no Shelly has the device", p:blus(), { OFFLINE })
  p:stop()
end

T.section("the unlicensed Shelly driver is deleted")
do
  local p, host = project("drivercentral")
  host.DC_X = 0
  p:run(GATE_MS)
  T.eq("the Shelly BLU says the license is why", p:blus(), { UNLICENSED })
  p:remove(HALL)
  p:run(60000)
  T.eq("then that no Shelly has the device", p:blus(), { ADDR .. " unbound: Offline: no Shelly has the device" })
  p:stop()
end

T.section("a Shelly driver that gives no reason")
do
  local p, host = project("drivercentral")
  local Blu = host.require("shelly.blu")
  local send = Blu._send
  function Blu:_send(device, command, body, to)
    body.reason = nil
    return send(self, device, command, body, to)
  end
  host.DC_X = 0
  p:run(GATE_MS)
  T.eq("leaves the Shelly BLU saying no Shelly has the device", p:blus(), { OFFLINE })
  p:stop()
end

T.section("the open-source build")
do
  local p = project("oss")
  local blu = bluOf(p).G
  blu.ExecuteCommand(Protocol.GONE, {
    body = blu.SerializeSafe({ addr = ADDR, host = HALL, hostName = "Hall", reason = Protocol.UNLICENSED }),
  })
  T.eq("shows no license reason", p:blus(), { OFFLINE })
  p:stop()
end

T.finish()
