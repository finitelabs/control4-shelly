-- Tests for src/shelly/shades.lua: a SHELLY_SHADE connection per cover and per cover's tilt, the state each is told
-- from its cover's status, the calls a Shelly Shade's commands make, a refused call and a device not connected, the
-- connections kept across a restart, and the Shelly Shade each shade needs.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_shades.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local bindings = require("lib.bindings")
local deferred = require("deferred")
local Shades = require("shelly.shades")

-- Composer binds only connections of the same type: 1 is CONTROL, 2 is PROXY.
local here = debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "./"
local function consumerType(path, class)
  local f = assert(io.open(here .. path, "r"))
  local xml = f:read("*a")
  f:close()
  for conn in xml:gmatch("<connection>(.-)</connection>") do
    if
      conn:find("<classname>" .. class .. "</classname>", 1, true) and conn:find("<consumer>True</consumer>", 1, true)
    then
      return ({ ["1"] = "CONTROL", ["2"] = "PROXY" })[conn:match("<type>(%d+)</type>")]
    end
  end
end

local proxied = {}
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params }
end
local function lastTo(id)
  for i = #proxied, 1, -1 do
    if proxied[i].id == id then
      return proxied[i]
    end
  end
end
--- What a shade was last told: its info, state and the message's other params; nil for a disconnect.
local function toldTo(id)
  local last = lastTo(id)
  if not last or last.command ~= "UPDATE_STATE" then
    return nil, nil, last and last.command
  end
  return DeserializeSafe(last.params.entity), DeserializeSafe(last.params.state), last.params
end

local calls = {}
local refuse = false
local isConnected = true
local answer = nil
--- Reads left unanswered until the test answers them, while set.
local held = nil
local function newShades()
  return Shades:new(function(method, params)
    calls[#calls + 1] = { method = method, params = params }
    if refuse then
      return deferred.new():reject({ code = -109, message = "Cover position is unknown; calibrate first" })
    end
    if method == "Cover.GetStatus" and held then
      held[#held + 1] = deferred.new()
      return held[#held]
    end
    return deferred.new():resolve(method == "Cover.GetStatus" and answer or nil)
  end, function()
    return isConnected
  end)
end
local shades = newShades()

local function lastCall()
  return calls[#calls]
end

-- A cover's status as a calibrated Shelly that doesn't meter it gives it.
local function coverStatus(over)
  local status = {
    id = 0,
    source = "init",
    state = "stopped",
    current_pos = 40,
    pos_control = true,
  }
  for k, v in pairs(over or {}) do
    status[k] = v
  end
  return status
end

T.section("which shades a device has")
local found = Shades.found({
  ["cover:1"] = { id = 1, slat = { enable = true } },
  ["cover:0"] = { id = 0, name = "Patio", slat = { enable = false } },
  ["switch:0"] = { id = 0 },
  sys = {},
}, { ["cover:0"] = { pos_control = true }, ["cover:1"] = { pos_control = true } })
T.eq("a lift per cover, and a tilt for the one with slats", #found, 3)
T.eq("numbered in id order, a named cover taking its name", found[1].key .. " " .. found[1].name, "cover:0 Patio")
T.eq("the others are Shade N", found[2].key .. " " .. found[2].name, "cover:1 Shade 2")
T.eq("its tilt follows it", found[3].key .. " " .. found[3].name, "cover:1:tilt Shade 2 Tilt")
T.eq("as the tilt aspect", found[3].aspect, "tilt")

local uncalibrated = Shades.found(
  { ["cover:0"] = { id = 0, slat = { enable = true } } },
  { ["cover:0"] = { pos_control = false } }
)
T.eq("no tilt for a cover with slats that isn't calibrated", #uncalibrated, 1)

T.section("sync")
local config = {
  ["cover:0"] = { id = 0, slat = { enable = true } },
  ["switch:0"] = { id = 0 },
}
shades:sync(config, { ["cover:0"] = coverStatus({ slat_pos = 30 }) })
local lift = bindings:getDynamicBinding("shade", "cover:0")
local tilt = bindings:getDynamicBinding("shade", "cover:0:tilt")
T.truthy("a connection for the cover's lift", lift)
T.truthy("and one for its tilt", tilt)
T.eq("of class SHELLY_SHADE", lift and lift.class, "SHELLY_SHADE")
T.eq(
  "of the type the Shelly Shade's connection takes",
  lift and lift.type,
  consumerType("../drivers/shelly_shade/driver.xml", "SHELLY_SHADE")
)
T.eq("named Shade 1", lift and lift.displayName, "Shade 1")
T.eq("and Shade 1 Tilt", tilt and tilt.displayName, "Shade 1 Tilt")
T.eq("none for a switch", bindings:getDynamicBinding("shade", "switch:0"), nil)

local info, state, params = toldTo(lift.bindingId)
T.eq("the lift is told on sync, as a snapshot", params and params.change, "snapshot")
T.eq("a calibrated cover reports and takes a level", info, {
  aspect = "lift",
  position = true,
  go = true,
  stop = true,
  ends = true,
  motion = true,
  calibrated = true,
})
T.eq("at its position, still", state, { level = 40, moving = "stopped" })
info, state = toldTo(tilt.bindingId)
T.eq("the tilt takes a level but has no ends of its own", info, {
  aspect = "tilt",
  position = true,
  go = true,
  stop = true,
  ends = false,
  calibrated = true,
})
T.eq("at its slats' position", state, { level = 30, moving = "stopped" })

T.section("the device's reports")
proxied = {}
shades:changed("cover:0", coverStatus({ state = "opening", current_pos = 55, target_pos = 80, slat_pos = 100 }))
info, state, params = toldTo(lift.bindingId)
T.eq("a report is told as one", params and params.change, "report")
T.eq("with where it is heading", state, { level = 55, target = 80, moving = "opening" })
info, state = toldTo(tilt.bindingId)
T.eq("the tilt is told its slats while the cover travels, not that they are still", state, { level = 100 })
shades:changed("cover:0", coverStatus({ state = "open", current_pos = 100, slat_pos = 100 }))
_, state = toldTo(lift.bindingId)
T.eq("an end is the cover stopped there", state, { level = 100, moving = "stopped" })
shades:changed("cover:0", coverStatus({ state = "calibrating", current_pos = 100 }))
_, state = toldTo(lift.bindingId)
T.eq("while calibrating, nothing of its travel is told", state, {})

T.section("a cover whose power is metered")
local function metered(over)
  local status = coverStatus({ apower = 142.5, aenergy = { total = 1234.5 }, slat_pos = 30 })
  for k, v in pairs(over or {}) do
    status[k] = v
  end
  return status
end
for _, case in ipairs({
  { name = "opening", over = { state = "opening", target_pos = 80 } },
  { name = "stopped", over = {} },
  { name = "calibrating", over = { state = "calibrating" } },
  { name = "without a position", over = { state = "open", pos_control = false } },
}) do
  shades:changed("cover:0", metered(case.over))
  _, state = toldTo(lift.bindingId)
  T.eq("the lift is told its power and its energy in kWh, " .. case.name, { state.power, state.energy }, {
    142.5,
    1.2345,
  })
  _, state = toldTo(tilt.bindingId)
  T.eq("and its slats neither, so it isn't counted twice", { state.power, state.energy }, {})
end
shades:changed("cover:0", coverStatus({ slat_pos = 30 }))
_, state = toldTo(lift.bindingId)
T.eq("a cover that isn't metered has neither", { state.power, state.energy }, {})

T.section("a calibration that stopped")
local aborted = { "cal_abort:implausible_power_consumption_in_close_dir" }
shades:changed("cover:0", coverStatus({ state = "closed", current_pos = nil, pos_control = false, errors = aborted }))
info = toldTo(lift.bindingId)
T.eq("the shade is told why", info.calibrationStopped, "implausible_power_consumption_in_close_dir")
info = toldTo(tilt.bindingId)
T.eq("and so is its tilt", info and info.calibrationStopped, "implausible_power_consumption_in_close_dir")
shades:changed(
  "cover:0",
  coverStatus({ state = "stopped", current_pos = nil, pos_control = false, errors = { "overtemp" } })
)
T.eq("another error is no reason", toldTo(lift.bindingId).calibrationStopped, nil)
shades:changed(
  "cover:0",
  coverStatus({ state = "calibrating", current_pos = nil, pos_control = false, errors = aborted })
)
T.eq("not while the next calibration runs", toldTo(lift.bindingId).calibrationStopped, nil)
shades:changed("cover:0", coverStatus({ errors = aborted }))
T.eq("nor once the cover is calibrated", toldTo(lift.bindingId).calibrationStopped, nil)
proxied = {}
shades:changed("switch:0", { id = 0, output = true })
T.eq("another component's report tells no shade", #proxied, 0)

T.section("a cover with no position")
shades:changed("cover:0", coverStatus({ state = "stopped", current_pos = nil, pos_control = false }))
info, state = toldTo(lift.bindingId)
T.eq("takes and reports no level", info.position == false and info.go == false, true)
T.eq("but still takes its ends and a stop", info.ends == true and info.stop == true, true)
T.eq("and is not calibrated", info.calibrated, false)
T.eq("part way, it has no level", state, { moving = "stopped", partWay = true })
shades:changed(
  "cover:0",
  coverStatus({ state = "stopped", current_pos = nil, pos_control = false, ends_unknown = true })
)
_, state = toldTo(lift.bindingId)
T.eq("one that doesn't tell its ends apart isn't said to be part way", state, { moving = "stopped" })
shades:changed("cover:0", coverStatus({ state = "closed", current_pos = nil, pos_control = false }))
_, state = toldTo(lift.bindingId)
T.eq("at the closed end it is closed", state, { level = 0, moving = "stopped" })
shades:changed("cover:0", coverStatus({ state = "open", current_pos = nil, pos_control = false }))
_, state = toldTo(lift.bindingId)
T.eq("and at the open end, open", state, { level = 100, moving = "stopped" })
info, state = toldTo(tilt.bindingId)
T.eq("its slats take no level either", info.position == false and info.go == false, true)
T.eq("and have none", state, { moving = "stopped" })
shades:changed("cover:0", coverStatus({ slat_pos = 30 }))

T.section("commands")
local function send(binding, body)
  ReceivedFromProxy(binding.bindingId, "ENTITY_COMMAND", { body = SerializeSafe(body) })
  return lastCall()
end
T.eq(
  "the lift's open is the cover's",
  send(lift, { op = "open", id = 1 }),
  { method = "Cover.Open", params = { id = 0 } }
)
T.eq("and close", send(lift, { op = "close", id = 2 }), { method = "Cover.Close", params = { id = 0 } })
T.eq("and stop", send(lift, { op = "stop", id = 3 }), { method = "Cover.Stop", params = { id = 0 } })
T.eq(
  "a level goes to the position",
  send(lift, { op = "go", level = 30.4, id = 4 }),
  { method = "Cover.GoToPosition", params = { id = 0, pos = 30 } }
)
T.eq(
  "the tilt's level goes to the slats",
  send(tilt, { op = "go", level = 75, id = 5 }),
  { method = "Cover.GoToPosition", params = { id = 0, slat_pos = 75 } }
)
T.eq(
  "its open opens them",
  send(tilt, { op = "open", id = 6 }),
  { method = "Cover.GoToPosition", params = { id = 0, slat_pos = 100 } }
)
T.eq(
  "and its close closes them",
  send(tilt, { op = "close", id = 7 }),
  { method = "Cover.GoToPosition", params = { id = 0, slat_pos = 0 } }
)
T.eq("its stop stops the cover", send(tilt, { op = "stop", id = 8 }), { method = "Cover.Stop", params = { id = 0 } })
local before = #calls
send(lift, { op = "spin", id = 9 })
T.eq("a command it can't carry out sends nothing", #calls, before)

T.section("a refused command")
refuse = true
proxied = {}
send(lift, { op = "go", level = 60, id = 10 })
local _, _, refusedParams = toldTo(lift.bindingId)
T.eq("is told as the answer naming the command", refusedParams and refusedParams.change, "answer")
T.eq("with its id", refusedParams and refusedParams.refused, 10)
T.eq("as refused, not unsupported", refusedParams and refusedParams.unsupported, false)
refuse = false

T.section("a device not connected")
isConnected = false
proxied = {}
before = #calls
send(lift, { op = "open", id = 11 })
T.eq("is sent nothing", #calls, before)
local _, _, command = toldTo(lift.bindingId)
T.eq("and the shade is told it can't be reached", command, "UPDATE_DISCONNECT")
ReceivedFromProxy(lift.bindingId, "REFRESH_STATE", {})
_, _, command = toldTo(lift.bindingId)
T.eq("a read is answered so too", command, "UPDATE_DISCONNECT")
isConnected = true

T.section("a read")
answer = coverStatus({ current_pos = 65, slat_pos = 20 })
ReceivedFromProxy(lift.bindingId, "REFRESH_STATE", {})
T.eq("reads the cover", lastCall(), { method = "Cover.GetStatus", params = { id = 0 } })
_, state, params = toldTo(lift.bindingId)
T.eq("and tells what it finds, as the answer", params.change .. " " .. tostring(state.level), "answer 65")
T.eq("and keeps it for the tilt too", Shades.state(shades.items["cover:0:tilt"]).level, 20)

T.section("a read answered after a newer status")
held = {}
ReceivedFromProxy(lift.bindingId, "REFRESH_STATE", {})
shades:changed("cover:0", coverStatus({ current_pos = 80, slat_pos = 20 }))
held[1]:resolve(coverStatus({ current_pos = 65, slat_pos = 20 }))
held = nil
_, state = toldTo(lift.bindingId)
T.eq("keeps the newer position", state.level, 80)

T.section("calibrate")
ReceivedFromProxy(tilt.bindingId, "CALIBRATE", {})
T.eq("a Shelly Shade's Calibrate calibrates its cover", lastCall(), { method = "Cover.Calibrate", params = { id = 0 } })
isConnected = false
calls = {}
ReceivedFromProxy(tilt.bindingId, "CALIBRATE", {})
T.eq("nothing is sent while not connected", calls, {})
isConnected = true

T.section("a bind")
proxied = {}
OBC[lift.bindingId](lift.bindingId, "SHELLY_SHADE", true)
_, _, params = toldTo(lift.bindingId)
T.eq("tells the shade where it is, as a snapshot", params and params.change, "snapshot")

T.section("a lost connection")
proxied = {}
shades:lost()
T.eq(
  "each shade is told",
  lastTo(lift.bindingId).command .. " " .. lastTo(tilt.bindingId).command,
  "UPDATE_DISCONNECT UPDATE_DISCONNECT"
)

T.section("a restart")
local liftId, tiltId = lift.bindingId, tilt.bindingId
RFP[liftId], RFP[tiltId] = nil, nil
S.freshPersist()
shades = newShades()
shades:restore()
T.eq("the shades come back from the saved connections", shades:signature(), "cover:0,cover:0:tilt")
T.eq(
  "on the same connections",
  shades.items["cover:0"].bindingId .. " " .. shades.items["cover:0:tilt"].bindingId,
  liftId .. " " .. tiltId
)
T.eq("named as they were", shades.items["cover:0:tilt"].name, "Shade 1 Tilt")
proxied = {}
ReceivedFromProxy(liftId, "REFRESH_STATE", {})
T.eq("taking their Shelly Shades' messages before the device is reached", lastCall().method, "Cover.GetStatus")
config["cover:1"] = { id = 1, name = "Kitchen" }
shades:sync(config, { ["cover:0"] = coverStatus(), ["cover:1"] = coverStatus({ id = 1 }) })
T.eq("a sync keeps them where they were", shades.items["cover:0"].bindingId, liftId)
local kitchen = bindings:getDynamicBinding("shade", "cover:1")
T.truthy("and adds a new cover's", kitchen and kitchen.bindingId ~= liftId and kitchen.bindingId ~= tiltId)
T.eq("named as the device names it", kitchen and kitchen.displayName, "Kitchen")

T.section("what each shade needs")
local needs = shades:needs("Den Shelly")
T.eq("a Shelly Shade per shade", #needs, 3)
T.eq("bound to its connection", needs[1].binding, liftId)
T.eq("from the Shelly Shade driver", needs[1].file, "shelly_shade.c4z")
T.eq("on its Shelly connection", needs[1].consumer .. " " .. needs[1].class, "5002 SHELLY_SHADE")
T.eq("named after this driver and the shade", needs[2].name, "Den Shelly Shade 1 Tilt")
T.eq("by the shade's key", needs[2].key, "cover:0:tilt")

T.section("a cover the device no longer has")
config["cover:0"].slat = { enable = false }
config["cover:1"] = nil
proxied = {}
local gone = shades:sync(config, { ["cover:0"] = coverStatus() })
T.eq("each shade that went is named for the setup", gone, { "cover:0:tilt", "cover:1" })
T.eq("its tilt connection goes when slats are turned off", bindings:getDynamicBinding("shade", "cover:0:tilt"), nil)
T.eq("after its Shelly Shade is told", lastTo(tiltId).command, "UPDATE_DISCONNECT")
T.eq("as does a cover that went", bindings:getDynamicBinding("shade", "cover:1"), nil)
T.eq("the lift stays", shades:signature(), "cover:0")
T.eq("and one shade is named as this driver", shades:needs("Den Shelly")[1].name, "Den Shelly")
T.eq("a sync that loses none names none", shades:sync(config, { ["cover:0"] = coverStatus() }), nil)

T.section("a connected cover that hasn't reported")
isConnected = true
config["cover:0"] = { id = 0 }
proxied = {}
shades:sync(config, {})
local liftNow = shades.items["cover:0"].bindingId
local _, unknown, told = toldTo(liftNow)
T.eq("is told an empty state, not that it's offline", told and told.change, "snapshot")
T.eq("with no level", unknown, {})
answer = nil
shades:refresh(shades.items["cover:0"])
_, unknown, told = toldTo(liftNow)
T.eq("and a read that finds nothing still leaves it online", told and told.change, "answer")
isConnected = false
shades:refresh(shades.items["cover:0"])
T.eq("while a Shelly that isn't connected is told offline", lastTo(liftNow).command, "UPDATE_DISCONNECT")
isConnected = true

T.finish()
