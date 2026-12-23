-- Tests for src/shelly/thermostats.lua: a SHELLY_THERMOSTAT connection per radiator valve, a BLU TRV's on its
-- gateway and a Gen1 TRV's on itself, the state each is told from its status, the calls a Shelly Thermostat's
-- commands make, a refused call and a device not connected, the connections kept across a restart, and the Shelly
-- Thermostat each valve needs.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_thermostats.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local bindings = require("lib.bindings")
local deferred = require("deferred")
local Thermostats = require("shelly.thermostats")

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
--- What a valve was last told: its info, state and the message's other params; nil for a disconnect.
local function toldTo(id)
  local last = lastTo(id)
  if not last or last.command ~= "UPDATE_STATE" then
    return nil, nil, last and last.command
  end
  return DeserializeSafe(last.params.entity), DeserializeSafe(last.params.state), last.params
end

local calls = {}
local refuse = false
--- The error a refused call rejects with.
local refusal = { code = -1, message = "Deadline exceeded" }
local isConnected = true
local answer = nil
--- What a call other than a read answers.
local callAnswer = nil
--- The trv:0 BluTrv.GetRemoteStatus answers, while set; it is refused while not.
local remote = nil
local remoteReads = 0
--- The error a BluTrv.GetRemoteStatus is refused with, and its answers left waiting, while set.
local remoteError = { code = 404, message = "No handler" }
local heldRemote = nil
--- Reads left unanswered until the test answers them, while set.
local held = nil
--- Every call left unanswered until the test answers it, while set.
local heldAll = nil
local function newThermostats()
  return Thermostats:new(function(method, params)
    if method == "BluTrv.GetRemoteStatus" then
      -- Kept out of calls, as a valve's every change of state asks for one.
      remoteReads = remoteReads + 1
      if heldRemote then
        heldRemote[#heldRemote + 1] = deferred.new()
        return heldRemote[#heldRemote]
      end
      if not remote then
        return deferred.new():reject(remoteError)
      end
      return deferred.new():resolve({ v = 1, status = { ["trv:0"] = remote } })
    end
    calls[#calls + 1] = { method = method, params = params }
    if refuse then
      return deferred.new():reject(refusal)
    end
    if heldAll then
      heldAll[#heldAll + 1] = deferred.new()
      return heldAll[#heldAll]
    end
    local read = method == "BluTrv.GetStatus" or method == "TRV.GetStatus"
    if read and held then
      held[#held + 1] = deferred.new()
      return held[#held]
    end
    return deferred.new():resolve(read and answer or callAnswer)
  end, function()
    return isConnected
  end)
end
local thermostats = newThermostats()

local function lastCall()
  return calls[#calls]
end

-- A BLU TRV as its gateway's BluTrv.GetStatus gives it.
local function bluStatus(over)
  local status = {
    id = 200,
    target_C = 21,
    current_C = 19.5,
    pos = 40,
    errors = {},
    rssi = -60,
    battery = 90,
    packet_id = 12,
    last_updated_ts = os.time() - 60,
    key = false,
    paired = true,
    rpc = true,
    rsv = 4,
    fw_ver = "v1.0.0",
  }
  for k, v in pairs(over or {}) do
    status[k] = v
  end
  return status
end

local config = {
  ["blutrv:200"] = { id = 200, addr = "28:68:47:f0:2a:b9", trv = "bthomedevice:200" },
  ["blutrv:201"] = { id = 201, addr = "28:68:47:f0:2a:ba", name = "Bedroom", trv = "bthomedevice:201" },
  ["bthomedevice:200"] = { id = 200, addr = "28:68:47:f0:2a:b9" },
  ["switch:0"] = { id = 0 },
}

T.section("which valves a device has")
T.eq("a BLU TRV on its gateway, named or numbered", Thermostats.found(config), {
  { key = "blutrv:200", name = "Thermostat 1" },
  { key = "blutrv:201", name = "Bedroom" },
})
T.eq("a Gen1 TRV's own", Thermostats.found({ ["trv:0"] = { id = 0 } }), { { key = "trv:0", name = "Thermostat 1" } })
T.eq("none on a device without", Thermostats.found({ ["switch:0"] = { id = 0 } }), {})
T.eq("the BTHome devices that are TRVs", Thermostats.trvDevices(config), {
  ["bthomedevice:200"] = true,
  ["bthomedevice:201"] = true,
})

T.section("sync")
config["blutrv:201"] = nil
thermostats:sync(config, { ["blutrv:200"] = bluStatus() })
local den = bindings:getDynamicBinding("thermostat", "blutrv:200")
T.truthy("a connection for the valve", den)
T.eq("of class SHELLY_THERMOSTAT", den and den.class, "SHELLY_THERMOSTAT")
T.eq(
  "of the type the Shelly Thermostat's connection takes",
  den and den.type,
  consumerType("../drivers/shelly_thermostat/driver.xml", "SHELLY_THERMOSTAT")
)
T.eq("named Thermostat 1", den and den.displayName, "Thermostat 1")
T.eq("none for a switch", bindings:getDynamicBinding("thermostat", "switch:0"), nil)

local info, state, params = toldTo(den.bindingId)
T.eq("its Shelly Thermostat is told the limits a BLU TRV takes", info, { minC = 4, maxC = 30, boostKnown = false })
local firstTold = nil
for _, message in ipairs(proxied) do
  if message.id == den.bindingId and not firstTold then
    firstTold = message.params
  end
end
T.eq("and its readings", state, { currentC = 19.5, targetC = 21, valve = 40, battery = 90, errors = {} })
T.eq("as a snapshot", firstTold.change, "snapshot")
T.eq("which doesn't say yet whether it tells its boost", DeserializeSafe(firstTold.entity).boostKnown, nil)

T.section("the device's reports")
thermostats:changed("blutrv:200", bluStatus({ target_C = 22, errors = { "not_mounted", 7 } }))
info, state, params = toldTo(den.bindingId)
T.eq("a new target is told", state.targetC, 22)
T.eq("with the errors the device names", state.errors, { "not_mounted" })
T.eq("as a report", params.change, "report")
proxied = {}
thermostats:changed("switch:0", { id = 0, output = true })
T.eq("another component's change tells nothing", #proxied, 0)

T.section("a gateway on older firmware")
-- As a BLU Gateway Gen3 on 1.4.99 gives it: none of the valve's readings.
thermostats:changed("blutrv:200", {
  id = 200,
  rssi = -56,
  battery = 100,
  packet_id = 44,
  last_updated_ts = os.time() - 60,
  paired = true,
  rpc = true,
  rsv = 13,
})
info, state = toldTo(den.bindingId)
T.eq("says its firmware is too old", state.errors, { "gateway_firmware_too_old" })
T.eq("with no readings", state.currentC, nil)
-- As 2.0 gives it after a restart, before the valve first reports.
thermostats:changed("blutrv:200", { id = 200, connected = true, battery = 100, last_updated_ts = os.time() - 60 })
info, state = toldTo(den.bindingId)
T.eq("not when the readings are only unset yet", state.errors, {})
-- A change as 2.0 sends it, taken as the whole status when it comes before the full one.
thermostats:changed("blutrv:200", { last_updated_ts = os.time() - 60, packet_id = 64, rssi = -48 })
info, state = toldTo(den.bindingId)
T.eq("nor from a change that came before the full status", state.errors, {})

T.section("a valve that isn't calibrated")
-- A BLU TRV says 0 then, or where it last was.
thermostats:changed("blutrv:200", bluStatus({ pos = 0, errors = { "not_calibrated", "not_mounted" } }))
info, state = toldTo(den.bindingId)
T.eq("has no valve position", state.valve, nil)
T.eq("its errors told", state.errors, { "not_calibrated", "not_mounted" })
thermostats:changed("blutrv:200", bluStatus({ target_C = 22, pos = 0, errors = { "not_mounted" } }))
info, state = toldTo(den.bindingId)
T.eq("one that is has the 0 it reports", state.valve, 0)

T.section("commands")
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 23.46, id = 1 }) })
T.eq("a target goes through the gateway to the valve", lastCall(), {
  method = "BluTrv.Call",
  params = { id = 200, method = "TRV.SetTarget", params = { id = 0, target_C = 23.5 } },
})
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 45, id = 2 }) })
T.eq("kept to what the valve takes", lastCall().params.params.target_C, 30)
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "boost", minutes = 15, id = 3 }) })
T.eq(
  "a boost, in seconds",
  lastCall().params,
  { id = 200, method = "TRV.SetBoost", params = { id = 0, duration = 900 } }
)
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "boost", id = 4 }) })
T.eq("for the valve's own time without minutes", lastCall().params.params, { id = 0 })
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "stop_boost", id = 5 }) })
T.eq("stopping it", lastCall().params, { id = 200, method = "TRV.ClearBoost", params = { id = 0 } })
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "calibrate", id = 0 }) })
T.eq("a calibration", lastCall().params, { id = 200, method = "TRV.Calibrate", params = { id = 0 } })

T.section("a BLU TRV's boost")
do
  local function change(rsv)
    proxied = {}
    thermostats:changed("blutrv:200", bluStatus({ rsv = rsv, target_C = 22 }))
    return toldTo(den.bindingId)
  end
  info, state = change(50)
  T.eq("not known on a gateway that can't tell", { info.boostKnown, state.boosting }, { false, nil })
  remote = { id = 0, pos = 0 }
  info, state = change(50)
  T.eq("known once it can", { info.boostKnown, state.boosting }, { true, false })
  local reads = remoteReads
  change(50)
  T.eq("not read again without a change of state", remoteReads, reads)
  T.eq("so told once", #proxied, 1)
  remote = { id = 0, pos = 100, boost = { started_at = os.time() - 10, duration = 60 } }
  info, state = change(54)
  T.eq("boosting while one runs", state.boosting, true)
  remote = { id = 0, pos = 0 }
  info, state = change(55)
  T.eq("not once it is stopped", state.boosting, false)
  remote = { id = 0, pos = 100, boost = { started_at = os.time() - 100, duration = 60 } }
  info, state = change(56)
  T.eq("nor once it ran out, though the gateway still has it", state.boosting, false)
  remote = { id = 0, pos = 100, boost = { started_at = os.time() - 10, duration = 60 } }
  info, state = change(1)
  T.eq("read when the count starts over", state.boosting, true)
  local realTime = os.time
  local later = realTime() + 60
  os.time = function(...)
    return select("#", ...) > 0 and realTime(...) or later
  end
  proxied = {}
  ShimFireTimers("ThermostatBoostblutrv:200")
  info, state = toldTo(den.bindingId)
  T.eq("over at its end", state and state.boosting, false)
  os.time = realTime
  remote = { id = 0, pos = 0 }
  change(2)

  local restarted = newThermostats()
  heldRemote, proxied = {}, {}
  restarted:sync(config, { ["blutrv:200"] = bluStatus({ rsv = 3 }) })
  info, state = toldTo(den.bindingId)
  T.eq("after a restart nothing is said of a boost", { info.boostKnown, state.boosting }, {})
  heldRemote[1]:resolve({
    status = { ["trv:0"] = { id = 0, boost = { started_at = os.time() - 10, duration = 60 } } },
  })
  info, state = toldTo(den.bindingId)
  T.eq("until its gateway tells of the one still running", { info.boostKnown, state.boosting }, { true, true })
  heldRemote = nil

  restarted = newThermostats()
  remote, remoteError = nil, { code = -1, message = "Deadline exceeded" }
  proxied = {}
  restarted:sync(config, { ["blutrv:200"] = bluStatus({ rsv = 3 }) })
  info = toldTo(den.bindingId)
  T.eq("nor when the read only failed", info.boostKnown, nil)
  remoteError = { code = 404, message = "No handler" }
  proxied = {}
  restarted:changed("blutrv:200", bluStatus({ rsv = 3 }))
  info = toldTo(den.bindingId)
  T.eq("a gateway without the call can't say", info.boostKnown, false)
  T.eq("told once", #proxied, 2)

  remote, remoteError = { id = 0, pos = 100, boost = { started_at = os.time() - 10, duration = 60 } }, nil
  local moved = newThermostats()
  proxied = {}
  moved:sync(config, { ["blutrv:200"] = bluStatus({ rsv = 3 }) })
  info, state = toldTo(den.bindingId)
  T.eq("a valve boosts", { info.boostKnown, state.boosting }, { true, true })
  moved:forget()
  T.eq("another gateway's valve doesn't end that boost", Timer["ThermostatBoostblutrv:200"], nil)
  heldRemote, proxied = {}, {}
  moved:sync(config, { ["blutrv:200"] = bluStatus({ rsv = 3 }) })
  info, state = toldTo(den.bindingId)
  T.eq("nor is it told as boosting", { info.boostKnown, state.boosting }, {})
  heldRemote[1]:reject({ code = 404, message = "No handler" })
  info, state = toldTo(den.bindingId)
  T.eq("nor once its gateway can't say", { info.boostKnown, state.boosting }, { false })
  heldRemote, remote, remoteError = nil, nil, { code = 404, message = "No handler" }
  thermostats:sync(config, { ["blutrv:200"] = bluStatus({ target_C = 22 }) })
end

T.section("a refused command")
refuse = true
proxied = {}
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 18, id = 9 }) })
info, state, params = toldTo(den.bindingId)
T.eq("is told as refused, naming the command", params and params.refused, 9)
T.eq("as an answer", params and params.change, "answer")
T.eq("with the valve's readings as they were", state and state.targetC, 22)
refuse = false
local before = #calls
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "dance", id = 10 }) })
T.eq("one it can't carry out sends nothing", #calls, before)
info, state, params = toldTo(den.bindingId)
T.eq("and is told refused", params and params.refused, 10)

T.section("a command the valve refuses")
-- The gateway answers the valve's own refusal as a result, not an error.
callAnswer = { code = -102, message = "Error" }
proxied = {}
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "boost", minutes = 5, id = 12 }) })
info, state, params = toldTo(den.bindingId)
T.eq("is told as refused, naming the command", params and params.refused, 12)
T.eq("as an answer", params and params.change, "answer")
callAnswer = {}
proxied = {}
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "boost", minutes = 5, id = 13 }) })
T.eq("one the valve takes tells nothing", #proxied, 0)
callAnswer = nil

T.section("a device not connected")
isConnected = false
before = #calls
proxied = {}
ReceivedFromProxy(den.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 18, id = 11 }) })
T.eq("sends nothing", #calls, before)
T.eq("and tells its Shelly Thermostat it can't be reached", lastTo(den.bindingId).command, "UPDATE_DISCONNECT")
isConnected = true

T.section("a read")
answer = bluStatus({ target_C = 20 })
ReceivedFromProxy(den.bindingId, "REFRESH_STATE", {})
T.eq("asks the gateway for the valve", lastCall(), { method = "BluTrv.GetStatus", params = { id = 200 } })
info, state, params = toldTo(den.bindingId)
T.eq("and tells what it read", state.targetC, 20)
T.eq("as an answer", params.change, "answer")

T.section("a read answered after a newer status")
held = {}
ReceivedFromProxy(den.bindingId, "REFRESH_STATE", {})
thermostats:changed("blutrv:200", bluStatus({ target_C = 24 }))
held[1]:resolve(bluStatus({ target_C = 20 }))
held = nil
info, state = toldTo(den.bindingId)
T.eq("keeps the newer", state.targetC, 24)

T.section("a valve's own sensors, where the gateway tells the room temperature")
local sensed = newThermostats()
local sensedConfig = {
  ["blutrv:200"] = { id = 200, trv = "bthomedevice:200" },
  ["bthomedevice:200"] = { id = 200, addr = "28:68:47:F0:2A:B9" },
  ["bthomedevice:201"] = { id = 201, addr = "28:68:47:f0:2a:ff" },
  ["bthomesensor:200"] = { id = 200, addr = "28:68:47:f0:2a:b9", obj_id = 1, idx = 0 },
  ["bthomesensor:201"] = { id = 201, addr = "28:68:47:f0:2a:b9", obj_id = 69, idx = 0 },
  ["bthomesensor:202"] = { id = 202, addr = "28:68:47:f0:2a:b9", obj_id = 69, idx = 1 },
  ["bthomesensor:203"] = { id = 203, addr = "28:68:47:f0:2a:b9", obj_id = 69, idx = 2 },
  ["bthomesensor:204"] = { id = 204, addr = "28:68:47:f0:2a:ff", obj_id = 69, idx = 1 },
}
local heardAt = os.time() - 20
-- The gateway's status of the valve still has the room temperature from hours ago.
local old = bluStatus({ current_C = 22.5 })
proxied = {}
sensed:sync(sensedConfig, { ["blutrv:200"] = old })
info, state = toldTo(den.bindingId)
T.eq("before the sensor is read, no temperature is told rather than the gateway's old one", state.currentC, nil)
T.eq("and the rest is", state.targetC, 21)
sensed:sync(sensedConfig, {
  ["blutrv:200"] = old,
  ["bthomesensor:202"] = { id = 202, value = 22.9, last_updated_ts = heardAt },
})
info, state = toldTo(den.bindingId)
T.eq("the sensor's reading is told, not the gateway's old one", state and state.currentC, 22.9)
held = {}
before = #calls
proxied = {}
sensed:changed("bthomesensor:204", { id = 204, value = 18 })
T.eq("another device's sensor tells nothing", #proxied, 0)
sensed:changed("bthomesensor:202", { id = 202, value = 23, last_updated_ts = heardAt + 10 })
info, state, params = toldTo(den.bindingId)
T.eq("a new reading is told", state and state.currentC, 23)
T.eq("as a report", params and params.change, "report")
T.eq("with nothing read", #calls, before)
sensed:changed("blutrv:200", bluStatus({ current_C = 22.5, target_C = 23 }))
info, state = toldTo(den.bindingId)
T.eq("a new target leaves it", state.currentC .. " " .. state.targetC, "23 23")
sensed:changed("bthomesensor:203", { id = 203, value = 17.5, last_updated_ts = heardAt + 20 })
T.eq("another of its sensors reads the valve", lastCall(), { method = "BluTrv.GetStatus", params = { id = 200 } })
sensed:changed("bthomesensor:200", { id = 200, value = 80 })
T.eq("one read at a time", #calls, before + 1)
held[1]:resolve(bluStatus({ current_C = 22.5, target_C = 23 }))
info, state = toldTo(den.bindingId)
T.eq("whose old room temperature isn't told, nor the external one", state.currentC, 23)
T.eq("a change that came meanwhile reads it once more", #calls, before + 2)
held[2]:reject({ code = -1, message = "disconnected" })
T.eq("a read that fails isn't tried again", #calls, before + 2)

sensed:sync(sensedConfig, {
  ["blutrv:200"] = bluStatus({ last_updated_ts = os.time() - Thermostats.STALE_S - 60 }),
  ["bthomesensor:202"] = { id = 202, value = 23.1, last_updated_ts = heardAt },
})
info, state = toldTo(den.bindingId)
T.eq("a valve its sensor was just heard from isn't shown as not heard", state.errors, {})
sensed:sync(sensedConfig, {
  ["blutrv:200"] = bluStatus({ current_C = 21.5 }),
  ["bthomesensor:202"] = { id = 202, value = nil, last_updated_ts = 0 },
})
info, state = toldTo(den.bindingId)
T.eq("with no reading yet, the gateway's stands", state.currentC, 21.5)
held = nil

T.section("a bind")
proxied = {}
OBC[den.bindingId](den.bindingId, "SHELLY_THERMOSTAT", true)
T.eq("tells the bound Shelly Thermostat the valve", lastTo(den.bindingId).params.change, "snapshot")

T.section("a lost connection")
proxied = {}
thermostats:lost()
T.eq("tells every Shelly Thermostat", lastTo(den.bindingId).command, "UPDATE_DISCONNECT")
T.eq("and leaves no check for a quiet valve running", Timer["ThermostatHeardblutrv:200"], nil)

T.section("a restart")
local denId = den.bindingId
RFP[denId] = nil
S.freshPersist()
thermostats = newThermostats()
thermostats:restore()
T.eq("the valves come back from the saved connections", thermostats:signature(), "blutrv:200")
T.eq("on the same connection", thermostats.items["blutrv:200"].bindingId, denId)
ReceivedFromProxy(denId, "REFRESH_STATE", {})
T.eq("taking their Shelly Thermostats' messages before the device is reached", lastCall().method, "BluTrv.GetStatus")

T.section("what each valve needs")
config["blutrv:201"] = { id = 201, addr = "28:68:47:f0:2a:ba", name = "Bedroom", trv = "bthomedevice:201" }
thermostats:sync(config, { ["blutrv:200"] = bluStatus(), ["blutrv:201"] = bluStatus({ id = 201 }) })
local needs = thermostats:needs("Gateway")
T.eq("a Shelly Thermostat per valve", #needs, 2)
T.eq("bound to its connection", needs[1].binding, denId)
T.eq("from the Shelly Thermostat driver", needs[1].file, "shelly_thermostat.c4z")
T.eq("on its Shelly connection", needs[1].consumer .. " " .. needs[1].class, "5002 SHELLY_THERMOSTAT")
T.eq("named after this driver and the valve", needs[2].name, "Gateway Bedroom")
T.eq("by the valve's key", needs[2].key, "blutrv:201")

T.section("a valve the device no longer has")
config["blutrv:201"] = nil
T.eq("is removed, named for the setup", thermostats:sync(config, { ["blutrv:200"] = bluStatus() }), { "blutrv:201" })
T.eq("its connection goes", bindings:getDynamicBinding("thermostat", "blutrv:201"), nil)
T.eq("and one valve is named as this driver", thermostats:needs("Gateway")[1].name, "Gateway")
T.eq("a sync that loses none says so", thermostats:sync(config, { ["blutrv:200"] = bluStatus() }), nil)

T.section("a Gen1 TRV")
local gen1 = newThermostats()
local trvStatus = { id = 0, current_C = 18, target_C = 21, pos = 10, battery = 70, boost_minutes = 5, errors = {} }
gen1:sync({ ["trv:0"] = { id = 0 } }, { ["trv:0"] = trvStatus })
local trv = bindings:getDynamicBinding("thermostat", "trv:0")
info, state = toldTo(trv.bindingId)
T.eq("takes what a Gen1 TRV takes, and says whether it boosts", info, { minC = 4, maxC = 31, boostKnown = true })
T.eq("boosting while minutes are left", state.boosting, true)
gen1:changed("trv:0", { id = 0, pos = 40, boost_minutes = 0, errors = { "not_calibrated" } })
info, state = toldTo(trv.bindingId)
T.eq("not once none are", state.boosting, false)
T.eq("and no valve position while uncalibrated", state.valve, nil)
ReceivedFromProxy(trv.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 31, id = 1 }) })
T.eq("its calls go to the device itself", lastCall(), { method = "TRV.SetTarget", params = { id = 0, target_C = 31 } })
ReceivedFromProxy(trv.bindingId, "REFRESH_STATE", {})
T.eq("as its reads do", lastCall(), { method = "TRV.GetStatus", params = { id = 0 } })
ReceivedFromProxy(trv.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "calibrate", id = 0 }) })
T.eq("and a calibration", lastCall(), { method = "TRV.Calibrate", params = { id = 0 } })

T.section("a target a Gen1 TRV didn't take")
proxied = {}
refuse = true
refusal = { code = 0, message = "timed out" }
ReceivedFromProxy(trv.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 22, id = 2 }) })
info, state, params = toldTo(trv.bindingId)
T.eq("is not told refused", params.refused, nil)
T.eq("but as waiting for the valve", params.waiting, 22)
refuse = false
local before = #calls
gen1:heard()
T.eq(
  "is sent again once the TRV answers",
  calls[#calls],
  { method = "TRV.SetTarget", params = { id = 0, target_C = 22 } }
)
T.eq("once only", #calls, before + 1)
info, state, params = toldTo(trv.bindingId)
T.eq("and is no longer waiting once it takes it", params.waiting, nil)
gen1:heard()
T.eq("nothing is sent again after that", #calls, before + 1)

refuse = true
ReceivedFromProxy(trv.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 23, id = 3 }) })
refuse = false
gen1:changed("trv:0", { id = 0, target_C = 23, errors = {} })
info, state, params = toldTo(trv.bindingId)
T.eq("one the TRV reports as its own stops waiting", params.waiting, nil)
before = #calls
gen1:heard()
T.eq("and isn't sent again", #calls, before)

refuse = true
ReceivedFromProxy(trv.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 21, id = 30 }) })
refuse = false
gen1:changed("trv:0", { id = 0, target_C = 20.5, errors = {} })
info, state, params = toldTo(trv.bindingId)
T.eq("the next setpoint down isn't it", params.waiting, 21)
gen1:changed("trv:0", { id = 0, target_C = (70 - 32) * 5 / 9, errors = {} })
info, state, params = toldTo(trv.bindingId)
T.eq("one it holds as the nearest whole degree Fahrenheit is", params.waiting, nil)

refuse = true
ReceivedFromProxy(trv.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 24, id = 4 }) })
refuse = false
ReceivedFromProxy(trv.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 25, id = 5 }) })
before = #calls
gen1:heard()
T.eq("a newer target that went through replaces it", #calls, before)

refuse = true
ReceivedFromProxy(trv.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 22, id = 8 }) })
refuse = false
heldAll = {}
ReceivedFromProxy(trv.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 25, id = 9 }) })
local outstanding = heldAll
heldAll = nil
before = #calls
gen1:heard()
T.eq("a newer target still on its way replaces it too", #calls, before)
outstanding[1]:resolve(nil)
gen1:heard()
T.eq("and nothing older is sent once it lands", #calls, before)

refuse = true
refusal = { code = 400, message = "Bad target_t" }
ReceivedFromProxy(trv.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "target", targetC = 26, id = 6 }) })
info, state, params = toldTo(trv.bindingId)
T.eq("one the TRV answers and refuses is told refused", params.refused, 6)
T.eq("not waiting", params.waiting, nil)
refusal = { code = 0, message = "timed out" }
ReceivedFromProxy(trv.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ op = "boost", minutes = 5, id = 7 }) })
info, state, params = toldTo(trv.bindingId)
T.eq("a boost that didn't reach it is told refused, not held", params.refused, 7)
refuse = false
refusal = { code = -1, message = "Deadline exceeded" }

T.section("a Gen1 TRV gets one target at a time, the newest")
local function setTarget(celsius, id)
  ReceivedFromProxy(
    trv.bindingId,
    "ENTITY_COMMAND",
    { body = SerializeSafe({ op = "target", targetC = celsius, id = id }) }
  )
end
--- The targets sent since a call count.
local function targetsSince(count)
  local out = {}
  for i = count + 1, #calls do
    out[#out + 1] = calls[i].method == "TRV.SetTarget" and calls[i].params.target_C or calls[i].method
  end
  return out
end
local timedOut = { code = 0, message = "timed out" }
-- A TRV saving power misses the first target, whose request times out after a second one was asked for.
heldAll = {}
before = #calls
setTarget(20, 20)
setTarget(21, 21)
T.eq("a newer target waits for the one on its way", targetsSince(before), { 20 })
heldAll[1]:reject(timedOut)
T.eq("which missed, so the newer one goes instead of it", targetsSince(before), { 20, 21 })
heldAll[2]:resolve(nil)
heldAll = nil
T.eq("and nothing waits for the valve", gen1.items["trv:0"].unsent, nil)
before = #calls
gen1:heard()
T.eq("so hearing the valve sends no older target over it", #calls, before)

heldAll = {}
before = #calls
setTarget(22, 22)
setTarget(23, 23)
setTarget(24, 24)
heldAll[1]:resolve(nil)
T.eq("of the targets asked for meanwhile only the last is sent", targetsSince(before), { 22, 24 })
heldAll[2]:resolve(nil)
heldAll = nil

refuse, refusal = true, timedOut
setTarget(19, 25)
refuse = false
heldAll = {}
before = #calls
gen1:heard()
setTarget(25, 26)
T.eq("a target asked for while a missed one is sent again waits for that call", targetsSince(before), { 19 })
heldAll[1]:resolve(nil)
T.eq("and goes after it", targetsSince(before), { 19, 25 })
heldAll[2]:resolve(nil)
heldAll = nil
T.eq("with nothing left waiting", gen1.items["trv:0"].unsent, nil)

refuse, refusal = true, timedOut
setTarget(27, 27)
refusal = { code = 400, message = "Bad target_t" }
proxied = {}
gen1:heard()
info, state, params = toldTo(trv.bindingId)
T.eq("a waiting target the valve then refuses is told refused", params and params.refused, 27)
T.eq("and waits no more", params and params.waiting, nil)
refuse = false
before = #calls
gen1:heard()
T.eq("nor is it sent again", #calls, before)
refusal = { code = -1, message = "Deadline exceeded" }

T.section("a target that waits for a Gen1 TRV outlasts a restart")
refuse, refusal = true, timedOut
setTarget(22.5, 28)
refuse = false
RFP[trv.bindingId] = nil
S.freshPersist()
local restarted = newThermostats()
restarted:restore()
T.eq("the driver knows it again", restarted.items["trv:0"].unsent, 22.5)
proxied = {}
restarted:sync({ ["trv:0"] = { id = 0 } }, { ["trv:0"] = trvStatus })
info, state, params = toldTo(trv.bindingId)
T.eq("and tells it as waiting", params.waiting, 22.5)
before = #calls
restarted:heard()
T.eq("sends it once the valve answers", targetsSince(before), { 22.5 })
info, state, params = toldTo(trv.bindingId)
T.eq("after which nothing waits", params.waiting, nil)
RFP[trv.bindingId] = nil
S.freshPersist()
restarted = newThermostats()
restarted:restore()
T.eq("nor after the next restart", restarted.items["trv:0"].unsent, nil)

refuse = true
setTarget(23.5, 29)
refuse = false
T.eq("a target waits", restarted.items["trv:0"].unsent, 23.5)
restarted:forget()
before = #calls
restarted:heard()
T.eq("a driver pointed at another Shelly sends it nothing of it", #calls, before)
RFP[trv.bindingId] = nil
S.freshPersist()
restarted = newThermostats()
restarted:restore()
T.eq("after a restart either", restarted.items["trv:0"].unsent, nil)
refusal = { code = -1, message = "Deadline exceeded" }

T.section("a BLU TRV its gateway hasn't heard")
local blu = newThermostats()
local bluConfig = { ["blutrv:202"] = { id = 202, addr = "28:68:47:f0:2a:bc", trv = "bthomedevice:202" } }
blu:sync(bluConfig, { ["blutrv:202"] = bluStatus({ id = 202, last_updated_ts = os.time() - Thermostats.STALE_S - 5 }) })
local quietTrv = bindings:getDynamicBinding("thermostat", "blutrv:202")
info, state = toldTo(quietTrv.bindingId)
T.eq("for longer than it reports is shown not heard", state.errors, { "not_heard" })
blu:changed("blutrv:202", bluStatus({ id = 202, last_updated_ts = os.time() - 60 }))
info, state = toldTo(quietTrv.bindingId)
T.eq("not once it is heard again", state.errors, {})
answer = bluStatus({ id = 202, last_updated_ts = os.time() - Thermostats.STALE_S - 5 })
before = #calls
ShimFireTimers()
T.eq("the gateway is asked again once it would count as not heard", calls[#calls], {
  method = "BluTrv.GetStatus",
  params = { id = 202 },
})
info, state, params = toldTo(quietTrv.bindingId)
T.eq("and a valve it still hasn't heard is shown so", state.errors, { "not_heard" })
T.eq("as a report", params.change, "report")
answer = nil

T.section("a connected valve that hasn't reported")
local quiet = newThermostats()
proxied = {}
quiet:sync({ ["trv:1"] = { id = 1 } }, {})
local q = bindings:getDynamicBinding("thermostat", "trv:1")
info, state = toldTo(q.bindingId)
T.eq("is told with no readings, not offline", state, { errors = {} })

T.finish()
