-- Tests for what the real Shelly driver does about a companion that was deleted from the project: it stays deleted when
-- the Shelly gets another BLU device, light or cover, a connection goes and comes back, or the driver is updated from
-- a pre-release, until Set Up Connected Devices is run or the driver is given another Shelly, Gen1 included. Also that
-- a BLU device whose Shelly BLU was deleted gets one from a Shelly that didn't host it, an unbound Shelly BLU is bound
-- again when the Shelly is read but not by Set Up Connected Devices, and an update from a pre-release keeps every
-- light's connection and companion.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_setup_deleted.lua

local T = require("testlib")
local S = require("shelly_fixtures")
local Project = require("shelly_project")

local HALL, GARAGE = 500, 502
local BLU_FILE, BLU_BINDING, BLU_CLASS = "shelly_blu.c4z", 5001, "SHELLY_BLU"

--- The address of a BLU device.
--- @param i integer
--- @return string
local function addr(i)
  return string.format("7c:c6:b6:00:00:%02x", i)
end

--- Have a Shelly host these BLU devices from now on.
--- @param device FakeShelly
--- @param ... integer
local function host(device, ...)
  local components = {}
  for _, i in ipairs({ ... }) do
    components[#components + 1] = {
      key = "bthomedevice:" .. 199 + i,
      config = { id = 199 + i, addr = addr(i), name = "BLU " .. i },
      status = { id = 199 + i, rssi = -60, battery = 90, packet_id = 1, last_updated_ts = 1797000000 },
    }
  end
  device.blu = components
end

--- A powered Shelly that hosts BLU devices.
--- @param ip string
--- @param mac string
--- @param ... integer
--- @return FakeShelly
local function gateway(ip, mac, ...)
  local device = S.plus1(ip, mac)
  device.config.bthome, device.status.bthome = {}, {}
  host(device, ...)
  device.answers = {
    ["Shelly.GetComponents"] = function()
      return { components = device.blu, total = #device.blu, offset = 0, cfg_rev = 1 }
    end,
    ["BTHomeDevice.GetKnownObjects"] = function()
      return { objects = {} }
    end,
  }
  return device
end

--- The Shelly BLU of a device.
--- @param project table
--- @param i integer
--- @return integer|nil id
local function bluOf(project, i)
  for id, device in pairs(project.devices) do
    if device.driverFileName == BLU_FILE and project.drivers[id].G.Properties["Bluetooth Address"] == addr(i) then
      return id
    end
  end
end

--- The devices that have a Shelly BLU bound to a Shelly driver.
--- @param project table
--- @return string
local function bound(project)
  local out = {}
  for _, blu in ipairs(project:blus()) do
    out[#out + 1] = blu:match(":(%x%x) bound") and tostring(tonumber(blu:match(":(%x%x) bound"), 16)) or blu
  end
  table.sort(out)
  return table.concat(out, ",")
end

--- @param project table
--- @param id integer
--- @param command string
local function run(project, id, command)
  project.drivers[id].G.ExecuteCommand(command, {})
  project:run(40000)
end

T.section("a Shelly BLU that was deleted, when another BLU device is paired")
do
  local project = Project.new()
  local device = gateway("192.0.2.21", "020000000021", 1, 2)
  project:shelly(HALL, "Hall", device)
  project:run(20000)
  T.eq("each device has one", bound(project), "1,2")
  project:remove(bluOf(project, 1))
  run(project, HALL, "Refresh_Device")
  T.eq("it stays deleted at a sync", bound(project), "2")
  host(device, 1, 2, 3)
  run(project, HALL, "Refresh_Device")
  T.eq("and when another device is paired, which gets one", bound(project), "2,3")
  project.drivers[HALL].net.restart("update")
  project:run(40000)
  T.eq("and when the driver is updated", bound(project), "2,3")
  project:remove(bluOf(project, 2))
  host(device, 1, 3)
  run(project, HALL, "Refresh_Device")
  host(device, 1, 2, 3)
  run(project, HALL, "Refresh_Device")
  T.eq("a device removed from the Shelly and paired again gets one again", bound(project), "2,3")
  run(project, HALL, "Set_Up_Connected_Devices")
  T.eq("and Set Up Connected Devices adds the first one's", bound(project), "1,2,3")
  project:stop()
end

T.section("a Shelly BLU that was unbound")
do
  local project = Project.new()
  project:shelly(HALL, "Hall", gateway("192.0.2.21", "020000000021", 1, 2))
  project:run(20000)
  local first, C4 = bluOf(project, 1), project.drivers[HALL].G.C4
  C4:Unbind(first, BLU_BINDING)
  run(project, HALL, "Set_Up_Connected_Devices")
  T.eq("stays unbound when Set Up Connected Devices is run", C4:GetBoundProviderDevice(first, BLU_BINDING), 0)
  run(project, HALL, "Refresh_Device")
  T.eq("is bound again when the Shelly is read", C4:GetBoundProviderDevice(first, BLU_BINDING), HALL)
  T.eq("and no Shelly BLU is added", bound(project), "1,2")
  project:stop()
end

T.section("a device paired again while the BLU devices are set up")
do
  local project = Project.new()
  local device = gateway("192.0.2.21", "020000000021", 1, 2)
  project:shelly(HALL, "Hall", device)
  project:run(20000)
  project:remove(bluOf(project, 1))
  project:remove(bluOf(project, 2))
  host(device, 1, 2, 3)
  project.drivers[HALL].G.ExecuteCommand("Refresh_Device", {})
  project:run(1000)
  T.eq("the third one's is added", bound(project), "3")
  host(device, 1, 3)
  project.drivers[HALL].G.ExecuteCommand("Refresh_Device", {})
  project:run(500)
  host(device, 1, 2, 3)
  run(project, HALL, "Refresh_Device")
  T.eq("it gets its own after that", bound(project), "2,3")
  project:stop()
end

T.section("a device that another Shelly driver was to add")
do
  local project = Project.new()
  local hall, garage = gateway("192.0.2.21", "020000000021", 1), gateway("192.0.2.22", "020000000022", 1)
  project:shelly(HALL, "Hall", hall)
  project:shelly(GARAGE, "Garage", garage)
  project:run(60000)
  project:remove(bluOf(project, 1))
  project.adds = function(from)
    if from ~= HALL then
      return true
    end
  end
  host(hall, 1, 2)
  host(garage, 1, 2)
  for _, id in ipairs({ HALL, GARAGE }) do
    project.drivers[id].G.ExecuteCommand("Refresh_Device", {})
  end
  project:run(20000)
  T.eq("isn't added while that one may do so", bound(project), "")
  project:run(30000)
  T.eq("then is, without the deleted one's", bound(project), "2")
  project:stop()
end

T.section("a device whose Shelly BLU was deleted, added to a Shelly that didn't host it")
do
  local project = Project.new()
  local garage = gateway("192.0.2.22", "020000000022", 2)
  project:shelly(HALL, "Hall", gateway("192.0.2.21", "020000000021", 1))
  project:shelly(GARAGE, "Garage", garage)
  project:run(40000)
  project:remove(bluOf(project, 1))
  run(project, HALL, "Refresh_Device")
  T.eq("the Shelly that hosted it adds none", bound(project), "2")
  host(garage, 1, 2)
  run(project, GARAGE, "Refresh_Device")
  T.eq("the other one adds it one", bound(project), "1,2")
  project:stop()
end

T.section("Shelly BLUs bound by hand to other devices' connections")
do
  local project = Project.new()
  project:shelly(HALL, "Hall", gateway("192.0.2.21", "020000000021", 1, 2, 3, 4, 5))
  project:run(50000)
  for _, i in ipairs({ 1, 4, 5 }) do
    project:remove(bluOf(project, i))
  end
  local second, third = bluOf(project, 2), bluOf(project, 3)
  local G = project.drivers[HALL].G
  local connections = G.require("lib.bindings"):getDynamicBindings("blu")
  G.C4:Bind(HALL, connections[addr(4)].bindingId, second, BLU_BINDING, BLU_CLASS)
  G.C4:Bind(HALL, connections[addr(5)].bindingId, third, BLU_BINDING, BLU_CLASS)
  project:run(60000)
  T.eq("each goes back to its own", { bluOf(project, 2), bluOf(project, 3) }, { second, third })
  T.eq("and those devices get one each, but no other does", bound(project), "2,3,4,5")
  project:stop()
end

--- Start a Shelly driver whose companions the controller adds.
--- @param device FakeShelly
--- @param other FakeShelly|nil Another Shelly on the network.
--- @param saved table<string, any>|nil What an earlier version of the driver saved, by persist key.
--- @param before (fun())|nil Puts in the project what that version left there, before the driver loads.
--- @return table net
--- @return fun(seconds: number) run Lets time pass.
--- @return fun(namespace: string, key: string): integer|nil companion The companion on a connection of the driver's.
--- @return fun(id: integer) delete Deletes a companion from the project.
local function started(device, other, saved, before)
  local net = S.start({ device, other }, {
    ip = device.ip,
    controller = function()
      ShimResetDynamicBindings()
      ShimSetDevices({})
      ShimSetDriverFiles({ "shelly_light.c4z", "shelly_shade.c4z" })
      require("c4_fixtures").captureTcpClient()
      for key, value in pairs(saved or {}) do
        require("lib.persist"):set(key, value)
      end
      if before then
        before()
      end
    end,
  })
  local function runFor(seconds)
    for _ = 1, seconds do
      net.run(1)
      ShimAnswerAdds()
    end
  end
  local function companion(namespace, key)
    local binding = require("lib.bindings"):getDynamicBinding(namespace, key)
    return binding and next(C4:GetBoundConsumerDevices(C4:GetDeviceID(), binding.bindingId) or {}) or nil
  end
  local function delete(id)
    local connections, devices = ShimConnections(), C4:GetDevices({})
    for i = #connections, 1, -1 do
      if connections[i].consumer == id then
        table.remove(connections, i)
      end
    end
    devices[id], devices[id + 1] = nil, nil
    ShimSetDevices(devices)
  end
  runFor(40)
  return net, runFor, companion, delete
end

T.section("a Shelly Shade that was deleted")
do
  local device = S.plus1("192.0.2.23", "020000000023")
  device.config = {
    ["cover:0"] = { id = 0, name = "Patio", slat = { enable = true } },
    ["cover:1"] = { id = 1, name = "Den" },
    sys = {},
  }
  device.status["cover:0"] = { id = 0, state = "stopped", current_pos = 40, slat_pos = 30, pos_control = true }
  device.status["cover:1"] = { id = 1, state = "stopped", current_pos = 10, pos_control = true }
  local net, runFor, companion, delete = started(device)
  local tilt, den = companion("shade", "cover:0:tilt"), companion("shade", "cover:1")
  T.truthy("each shade has its own", tilt and den and companion("shade", "cover:0"))
  delete(den)
  net.notify(device, "NotifyStatus", { ["cover:0"] = { pos_control = false } })
  runFor(40)
  T.eq("the slats' connection goes with the calibration", companion("shade", "cover:0:tilt"), nil)
  T.eq("and the deleted one stays deleted", companion("shade", "cover:1"), nil)
  net.notify(device, "NotifyStatus", { ["cover:0"] = { pos_control = true } })
  runFor(40)
  T.eq("the slats have their Shelly Shade again once it is back", companion("shade", "cover:0:tilt"), tilt)
  T.eq("and the deleted one stays deleted", companion("shade", "cover:1"), nil)
  ExecuteCommand("Set_Up_Connected_Devices", {})
  runFor(40)
  T.truthy("until it is asked for", companion("shade", "cover:1"))
end

T.section("a cover that leaves the Shelly's settings and comes back, after the other's Shelly Shade was deleted")
do
  local device = S.plus1("192.0.2.25", "020000000025")
  local function coversAre(...)
    device.config = { sys = {} }
    for _, id in ipairs({ ... }) do
      device.config["cover:" .. id] = { id = id, name = "C" .. id }
      device.status["cover:" .. id] = { id = id, state = "stopped", current_pos = 10, pos_control = true }
    end
  end
  coversAre(0, 1)
  local net, runFor, companion, delete = started(device)
  local den = companion("shade", "cover:1")
  T.truthy("each cover has its own", den and companion("shade", "cover:0"))
  delete(companion("shade", "cover:0"))
  local function reread()
    ExecuteCommand("Refresh_Device", {})
    runFor(40)
  end
  coversAre(0)
  reread()
  T.eq("a cover gone from the settings loses its connection", companion("shade", "cover:1"), nil)
  coversAre(0, 1)
  reread()
  T.eq("and has its Shelly Shade again once it is back", companion("shade", "cover:1"), den)
  T.eq("and the deleted one stays deleted", companion("shade", "cover:0"), nil)
  T.eq("with no error on the way", net.clock.errors, {})
end

T.section("a Shelly Light that was deleted")
do
  local device = S.plus1("192.0.2.24", "020000000024")
  local function lightsAre(...)
    device.config = { sys = {} }
    for _, id in ipairs({ ... }) do
      device.config["light:" .. id] = { id = id }
      device.status["light:" .. id] = { id = id, output = false, brightness = 50 }
    end
  end
  lightsAre(0, 1)
  local net, runFor, companion, delete = started(device)
  local second = companion("light", "light:1")
  T.truthy("each light has its own", second and companion("light", "light:0"))
  delete(companion("light", "light:0"))
  local function reread()
    ExecuteCommand("Refresh_Device", {})
    runFor(40)
  end
  lightsAre(0)
  reread()
  T.eq("the other light's connection goes in another mode", companion("light", "light:1"), nil)
  lightsAre(0, 1, 2)
  reread()
  T.eq("and has its Shelly Light again once it is back", companion("light", "light:1"), second)
  T.truthy("a new light gets one", companion("light", "light:2"))
  T.eq("and the deleted one stays deleted", companion("light", "light:0"), nil)
  ExecuteCommand("Set_Up_Connected_Devices", {})
  runFor(40)
  T.truthy("until it is asked for", companion("light", "light:0"))
  T.eq("with no error on the way", net.clock.errors, {})
end

--- A Shelly with this many lights.
--- @param last string The last two hex digits of its MAC, and those of its IP address.
--- @param count integer
--- @return FakeShelly
local function dimmer(last, count)
  local device = S.plus1("192.0.2." .. last, "0200000000" .. last)
  device.config = { sys = {} }
  for id = 0, count - 1 do
    device.config["light:" .. id] = { id = id }
    device.status["light:" .. id] = { id = id, output = false, brightness = 50 }
  end
  return device
end

for _, how in ipairs({ "picked", "typed" }) do
  T.section("another Shelly " .. how .. ", after a Shelly Light was deleted")
  local wrong, right = dimmer("31", 2), dimmer("32", 2)
  local net, runFor, companion, delete = started(wrong, right)
  local kept = companion("light", "light:1")
  delete(companion("light", "light:0"))
  net.pick("IP Address", wrong.ip)
  runFor(40)
  T.eq("the same Shelly's address typed again adds none", companion("light", "light:0"), nil)
  if how == "picked" then
    net.pickDevice(right)
  else
    net.pick("IP Address", right.ip)
  end
  runFor(40)
  T.truthy("the other Shelly's light gets one", companion("light", "light:0"))
  T.eq("and the one still there stays in use", companion("light", "light:1"), kept)
  net.stop()
end

--- A powered Gen1 Dimmer 2 that has learned its load.
--- @param last string The last two digits of its MAC, and those of its IP address.
--- @return FakeShelly
local function gen1Dimmer(last)
  local ip, mac = "192.0.2." .. last, "02000000B0" .. last
  return S.gen1({
    ip = ip,
    awake = true,
    shelly = { type = "SHDM-2", mac = mac, auth = false, fw = "20230913-114008/v1.14.0-gcb84623" },
    settings = {
      device = { hostname = "shellydimmer2-" .. mac },
      lights = { { name = "Den", btn_type = "one_button" } },
      calibrated = true,
      coiot = { enabled = true, peer = "" },
    },
    status = {
      lights = { { ison = false, source = "input", mode = "white", brightness = 70, transition = 0 } },
      meters = { { power = 0, is_valid = true, total = 0 } },
      inputs = { { input = 0, event = "", event_cnt = 0 }, { input = 0, event = "", event_cnt = 0 } },
      calibrated = true,
      wifi_sta = { ip = ip, rssi = -50 },
      uptime = 1000,
      mac = mac,
    },
    actions = {
      out_on_url = { { index = 0, enabled = false, urls = {} } },
      out_off_url = { { index = 0, enabled = false, urls = {} } },
    },
  })
end

for _, how in ipairs({ "picked", "typed" }) do
  T.section("another Gen1 Shelly " .. how .. ", after a Shelly Light was deleted")
  local wrong, right = gen1Dimmer("41"), gen1Dimmer("42")
  local net, runFor, companion, delete = started(wrong, right)
  T.truthy("the first Shelly's light has one", companion("light", "light:0"))
  delete(companion("light", "light:0"))
  if how == "picked" then
    net.pickDevice(right)
  else
    net.pick("IP Address", right.ip)
  end
  runFor(40)
  T.truthy("the other Shelly's light gets one", companion("light", "light:0"))
  net.stop()
end

-- A pre-release kept its Shelly's MAC once read, and dropped it when its address was typed.
for _, case in ipairs({
  { "that kept its Shelly's MAC", { ShellyLightsSetUp = "light:0,light:1", ShellyMac = "020000000033" } },
  { "whose address was typed again", { ShellyLightsSetUp = "light:0,light:1" } },
}) do
  T.section("an item updated from a pre-release " .. case[1] .. ", after its Shelly Lights were deleted")
  local device = dimmer("33", 2)
  local net, runFor, companion = started(device, nil, case[2])
  T.eq("the first sync adds them none", { companion("light", "light:0"), companion("light", "light:1") }, {})
  device.config["light:2"] = { id = 2 }
  device.status["light:2"] = { id = 2, output = false, brightness = 50 }
  ExecuteCommand("Refresh_Device", {})
  runFor(40)
  T.truthy("a new light gets one", companion("light", "light:2"))
  T.eq("and they still have none", { companion("light", "light:0"), companion("light", "light:1") }, {})
  net.stop()
end

-- The light modes of the Pro RGBWW PM and the Plus RGBW PM, with the keys the last pre-release gave their lights'
-- connections: the device's components, but rgbcct:N for an rgb:N and a cct:N that are one light.
for _, case in ipairs({
  { "ProRGBWWPM", "light", { "light:0", "light:1", "light:2", "light:3", "light:4" } },
  { "ProRGBWWPM", "rgbx2light", { "light:0", "light:1", "rgb:0" } },
  { "ProRGBWWPM", "cctx2", { "cct:0", "cct:1" } },
  { "ProRGBWWPM", "rgbcct", { "rgbcct:0" } },
  { "PlusRGBWPM", "rgb", { "rgb:0" } },
  { "PlusRGBWPM", "rgbw", { "rgbw:0" } },
}) do
  T.section("an item updated from a pre-release, with its Shelly Lights: " .. case[1] .. " in mode " .. case[2])
  local mac, keys = "020000000035", case[3]
  local device = S.gen2({
    ip = "192.0.2.35",
    awake = true,
    info = {
      id = "shelly" .. case[1]:lower() .. "-" .. mac,
      mac = mac,
      gen = 2,
      app = case[1],
      ver = "1.4.4",
      profile = case[2],
    },
    config = { sys = {} },
    status = { wifi = { rssi = -50, sta_ip = "192.0.2.35" }, sys = { uptime = 1000, available_updates = {} } },
  })
  for _, key in ipairs(keys) do
    local kind, id = key:match("^(%a+):(%d+)$")
    for _, part in ipairs(kind == "rgbcct" and { "rgb", "cct" } or { kind }) do
      device.config[part .. ":" .. id] = { id = tonumber(id) }
      device.status[part .. ":" .. id] = { id = tonumber(id), output = false, brightness = 50 }
    end
  end
  local saved, lights, companions = { ShellyMac = mac, ShellyLightsSetUp = table.concat(keys, ",") }, {}, {}
  for i, key in ipairs(keys) do
    -- Named as the pre-release named a light the device gives no name.
    lights[key] = {
      key = key,
      bindingId = 5011 + i,
      type = "PROXY",
      provider = true,
      displayName = "Light " .. i,
      class = "SHELLY_LIGHT",
    }
    companions[key] = 9000 + 2 * i
  end
  saved.ConnectionBindings = { light = lights }
  local net, runFor, companion = started(device, nil, saved, function()
    local devices = {}
    for _, key in ipairs(keys) do
      local id = companions[key]
      devices[id] = {
        deviceName = key,
        driverFileName = "shelly_light.c4z",
        roomId = C4:RoomGetId(),
        proxies = { [id + 1] = true },
      }
      devices[id + 1] = { deviceName = key, driverFileName = "proxy.c4i", roomId = C4:RoomGetId() }
      C4:Bind(C4:GetDeviceID(), lights[key].bindingId, id, 5002, "SHELLY_LIGHT")
    end
    ShimSetDevices(devices)
  end)
  runFor(20)
  local now, was = {}, {}
  for key, binding in pairs(require("lib.bindings"):getDynamicBindings("light")) do
    now[key] = { binding.bindingId, companion("light", key) }
  end
  for _, key in ipairs(keys) do
    was[key] = { lights[key].bindingId, companions[key] }
  end
  T.eq("every light keeps its connection and its companion", now, was)
  T.eq("and no companion is added", #TableKeys(C4:GetDevicesByC4iName("shelly_light.c4z") or {}), #keys)
  net.stop()
end

T.section("an item updated from a pre-release, given another Shelly before its own was read")
do
  local own, other = dimmer("33", 2), dimmer("34", 2)
  own.awake = false
  local net, runFor, companion =
    started(own, other, { ShellyLightsSetUp = "light:0,light:1", ShellyMac = "020000000033" })
  net.pickDevice(other)
  runFor(60)
  T.truthy("the other Shelly's lights get one each", companion("light", "light:0") and companion("light", "light:1"))
  net.stop()
end

T.section("another Shelly picked that doesn't answer, after a Shelly Light was deleted")
do
  local own, silent = dimmer("31", 2), dimmer("32", 2)
  local net, runFor, companion, delete = started(own, silent)
  delete(companion("light", "light:0"))
  own.config["cover:0"] = { id = 0 }
  own.status["cover:0"] = { id = 0, state = "stopped", current_pos = 10, pos_control = true }
  ExecuteCommand("Refresh_Device", {})
  net.run(1)
  T.truthy("a new shade is being set up", require("lib.companions").running)
  silent.awake = false
  net.pickDevice(silent)
  runFor(40)
  T.eq("the light gets none once that ends", companion("light", "light:0"), nil)
  net.pickDevice(own)
  runFor(40)
  T.eq("nor when the first Shelly is picked again", companion("light", "light:0"), nil)
  net.pickDevice(silent)
  silent.awake = true
  runFor(90)
  T.truthy("but does when the other one answers", companion("light", "light:0"))
  net.stop()
end

T.section("another Shelly picked that answers only after a driver update, after a Shelly Light was deleted")
do
  local own, other = dimmer("31", 2), dimmer("32", 2)
  local net, runFor, companion, delete = started(own, other)
  delete(companion("light", "light:0"))
  other.awake = false
  net.pickDevice(other)
  runFor(10)
  net.restart("update")
  other.awake = true
  runFor(90)
  T.truthy("the other Shelly's light gets one", companion("light", "light:0"))
  net.stop()
end

T.finish()
