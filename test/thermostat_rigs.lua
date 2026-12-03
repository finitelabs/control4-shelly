--- The shelly_thermostat conformance rigs: the driver as it ships, behind a fake of the Shelly connection alone.
--- Each rig is one kind of Shelly radiator valve, as the Shelly driver relays it: a BLU TRV, which takes a target
--- through its gateway and reports it a while after, and a Gen1 TRV, which reports it in its answer.

local Rig = require("thermostat_rig")
local Protocol = require("shelly.thermostat_protocol")

local ROOT = (debug.getinfo(1, "S").source:match("^@(.*)/") or ".") .. "/.."
local SHELLY = Protocol.CONSUMER_BINDING
-- The Shelly driver answers a command at once, with the state it last read.
local ANSWER_MS = 50

--- @class ShellyRigValve
--- @field info ShellyThermostatInfo
--- @field applyMs integer How long after a command the valve reports the new target.

--- @type ShellyRigValve
local BLU_TRV = { info = { minC = 4, maxC = 30, boostKnown = false }, applyMs = 3000 }
--- @type ShellyRigValve
local GEN1_TRV = { info = { minC = 4, maxC = 31, boostKnown = true }, applyMs = ANSWER_MS }

--- A fake valve behind the driver's Shelly connection.
--- @param h ThermostatRigHarness
--- @param valve ShellyRigValve
--- @param state ThermostatRigState
--- @return ThermostatRigDevice
local function device(h, valve, state)
  local s = { currentC = state.temperature or 19.5, targetC = state.heat or 21, valve = 30, battery = 80 }
  local connected = true

  --- @param change ShellyThermostatChange
  local function tell(change)
    if not connected then
      return
    end
    local wire = { currentC = s.currentC, targetC = s.targetC, valve = s.valve, battery = s.battery, errors = {} }
    ReceivedFromProxy(SHELLY, Protocol.STATE, {
      entity = SerializeSafe(valve.info),
      state = SerializeSafe(wire),
      change = change,
    })
  end

  --- @param command ShellyThermostatCommand
  local function take(command)
    if command.op == "target" then
      local target = math.max(valve.info.minC, math.min(valve.info.maxC, tonumber(command.targetC)))
      h.clock.at(ANSWER_MS, function()
        tell("answer")
      end)
      h.clock.at(valve.applyMs, function()
        s.targetC = math.floor(target * 10 + 0.5) / 10
        tell("report")
      end)
    end
  end

  local prior = C4.SendToProxy
  C4.SendToProxy = function(self, id, cmd, params, ...)
    if tonumber(id) == SHELLY then
      if not connected then
        return
      end
      if cmd == Protocol.COMMAND then
        take(DeserializeSafe(params.body))
      elseif cmd == Protocol.REFRESH then
        h.clock.at(ANSWER_MS, function()
          tell("answer")
        end)
      end
      return
    end
    return prior(self, id, cmd, params, ...)
  end

  --- @type ThermostatRigDevice
  local fake = {}

  function fake.state()
    return { temperature = s.currentC, hvacMode = "Heat", heat = s.targetC }
  end

  function fake.set(change)
    s.currentC = change.temperature or s.currentC
    s.targetC = change.heat or s.targetC
    h.clock.at(ANSWER_MS, function()
      tell("report")
    end)
  end

  function fake.drop()
    connected = false
    ReceivedFromProxy(SHELLY, Protocol.OFFLINE, {})
  end

  function fake.back()
    connected = true
    h.clock.at(ANSWER_MS, function()
      tell("snapshot")
    end)
  end

  return fake
end

--- A rig for one valve. OnDriverInit is not called: its --#ifdef DRIVERCENTRAL arms are plain comments in
--- unpreprocessed source, so both would run and need the cloud client. The rig leaves gInitialized as
--- OnDriverInit would, as the repo's other driver harnesses do.
--- @param name string
--- @param valve ShellyRigValve
--- @return ThermostatRig
local function rig(name, valve)
  --- @type ThermostatRig
  local r = { name = name, settleMs = valve.applyMs + 1000 }
  function r.load(h, state)
    local fake = device(h, valve, state or {})
    gInitialized = false
    dofile(ROOT .. "/drivers/shelly_thermostat/driver.lua")
    ShimLateInit()
    return fake
  end
  return r
end

return {
  version = Rig.VERSION,
  rigs = {
    shelly_thermostat = {
      rig("a BLU TRV", BLU_TRV),
      rig("a Gen1 TRV", GEN1_TRV),
    },
  },
}
