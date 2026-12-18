--- Shelly Thermostat: a Control4 thermostat for one Shelly radiator valve, a BLU TRV on a BLU Gateway or a Gen1 Shelly
--- TRV. The Shelly driver owns the device and binds to this driver's Shelly connection (shelly.thermostat_protocol).
---
--- A valve only heats, to the target it is given, so the thermostat has a heat setpoint and Heat as its one mode.

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local values = require("lib.values")
local Thermostat = require("lib.thermostat")
local Protocol = require("shelly.thermostat_protocol")
local PropertyList = require("shelly.property_list")
--#ifdef DRIVERCENTRAL
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local diagnostics = require("lib.diagnostics")
local updateSettings = require("lib.update-settings")
--#endif

gInitialized = false

local SHELLY_BINDING = Protocol.CONSUMER_BINDING

--- How long a new target shows before a report that disagrees is taken. A BLU TRV takes a call through its
--- gateway, which can take up to a minute, and reports the change after.
local TARGET_WAIT_MS = 90 * ONE_SECOND

--- The id a boost or calibration carries. The thermostat's command ids start at 1, so a refused one is never taken
--- for one of them.
local VALVE_ACTION_ID = 0

local DEVICE_ACTIONS = "Device Specific Actions"
local SELECT_OPTION = "(Select)"
local CALIBRATE_ACTION = "Calibrate"

--- Whether the Shelly driver has told this thermostat its valve since the last load, bind or loss.
local gConnected = false
--- The id of the last target sent. A Gen1 TRV that missed it waits on it.
--- @type integer|nil
local gTargetId = nil

--- @param status string
local function updateStatus(status)
  UpdateProperty("Driver Status", status)
end

--- @param command ShellyThermostatCommand
local function sendCommand(command)
  SendToProxy(SHELLY_BINDING, Protocol.COMMAND, { body = SerializeSafe(command) }, "NOTIFY")
end

--- What the valve takes.
--- @param info ShellyThermostatInfo
--- @return ThermostatDevice
local function deviceOf(info)
  --- @type ThermostatDevice
  return {
    setpoints = "heat",
    ranges = { heat = { min = tonumber(info.minC), max = tonumber(info.maxC) } },
    step = 0.5,
    temperatureStep = 0.1,
    hvacModes = { "Heat" },
    feedback = { waitMs = TARGET_WAIT_MS },
  }
end

--- The valve's state.
--- @param state ShellyThermostatState
--- @param waits integer|nil The target command the Shelly driver holds for a Gen1 TRV that missed it, which it sends
---   again the next time the TRV answers.
--- @return ThermostatReport
local function reportOf(state, waits)
  local heating = (tonumber(state.valve) or 0) > 0 or state.boosting == true
  --- @type ThermostatReport
  return {
    kind = "push",
    temperature = tonumber(state.currentC),
    heat = tonumber(state.targetC),
    hvacMode = "Heat",
    holdMode = "Off",
    hvacState = heating and "Heat" or "Off",
    waits = waits,
  }
end

--- Show what the thermostat proxy doesn't: valve position, battery, boost and what the valve says is wrong.
--- @param info ShellyThermostatInfo
--- @param state ShellyThermostatState
--- @param waiting number|nil
local function updateReadings(info, state, waiting)
  -- -1 while the valve has no position, as when it isn't calibrated.
  values:update("Valve Position", state.valve and round(state.valve, 0) or -1, "NUMBER")
  if state.battery then
    values:update("Battery", round(state.battery, 0), "NUMBER")
  end
  if state.boosting ~= nil then
    values:update("Boost Active", state.boosting, "BOOL")
  elseif info.boostKnown == false and values:getValue("Boost Active") then
    -- Left from a valve bound before this one.
    values:update("Boost Active", false, "BOOL")
  end
  local errors = {}
  for _, err in ipairs(state.errors or {}) do
    errors[#errors + 1] = (tostring(err):gsub("_", " "))
  end
  if waiting then
    table.insert(errors, 1, "Target waiting for the valve")
  end
  UpdateProperty("Device Status", #errors > 0 and table.concat(errors, ", ") or "OK")
end

--- shelly_thermostat's adapter: its transport is the Shelly connection on binding 5002.
--- @class ShellyThermostatAdapter : ThermostatAdapter
local Adapter = {}
Adapter.__index = Adapter

--- Put one command on the Shelly connection. The valve takes a target only: its one mode is always Heat.
--- @param cmd ThermostatCommand
function Adapter:send(cmd)
  if cmd.kind ~= "state" or not cmd.sets.heat then
    return
  end
  gTargetId = cmd.id
  sendCommand({ op = "target", targetC = cmd.heat, id = cmd.id })
end

--- Ask the Shelly driver for the valve's state.
function Adapter:refresh()
  SendToProxy(SHELLY_BINDING, Protocol.REFRESH, {}, "NOTIFY")
end

--- @type Thermostat
local thermostat = Thermostat.new(setmetatable({}, Adapter), {
  api = 2,
  outputs = { temperature = 5010 },
})

--- The valve can't be reached.
local function lost()
  gConnected = false
  gTargetId = nil
  updateStatus("Disconnected")
  thermostat:lost()
end

---------------------------------------------------------------------------
-- Lifecycle
---------------------------------------------------------------------------

function OnDriverInit()
  --#ifdef DRIVERCENTRAL
  drivercentral:startClient()
  --#else
  C4:AllowExecute(true)
  --#endif
  gInitialized = false
  gConnected, gTargetId = false, nil
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")
  values:restoreValues()
  -- Battery was Battery Level before the first release: Battery takes its reading, and it goes.
  local former = values:getValue("Battery Level")
  if former and not former.deleted then
    values:update("Battery", former.value, "NUMBER")
    values:delete("Battery Level")
  end
  -- There to program before the valve first reports.
  for _, name in ipairs({ "Valve Position", "Battery" }) do
    if values:getValue(name) == nil then
      values:update(name, -1, "NUMBER")
    end
  end
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true
  PropertyList.show(DEVICE_ACTIONS, { SELECT_OPTION, CALIBRATE_ACTION }, SELECT_OPTION)
  updateStatus("Waiting for thermostat")
  thermostat:start()
end

--#ifdef DRIVERCENTRAL
OnDriverLateInit = diagnostics:wrapLateInit(OnDriverLateInit)
--#endif

---------------------------------------------------------------------------
-- Property handlers
---------------------------------------------------------------------------

function OPC.Driver_Status(propertyValue)
  log:trace("OPC.Driver_Status('%s')", propertyValue)
  if not gInitialized then
    UpdateProperty("Driver Status", "Initializing", false)
  end
end

function OPC.Driver_Version(propertyValue)
  log:trace("OPC.Driver_Version('%s')", propertyValue)
  C4:UpdateProperty("Driver Version", C4:GetDriverConfigInfo("version"))
end

--#ifdef DRIVERCENTRAL
function OPC.Automatic_Updates(propertyValue)
  log:trace("OPC.Automatic_Updates('%s')", propertyValue)
  if gInitialized then
    updateSettings:share("Automatic Updates", propertyValue)
  end
end

--- An update setting changed on another item.
function EC.SET_UPDATE_SETTING(params)
  log:trace("EC.SET_UPDATE_SETTING(%s)", params)
  updateSettings:take(params)
end

--- Not logged: the value is the code.
function OPC.Support_Code(propertyValue)
  supportCode:enter(propertyValue)
end

--- Turns Cloud Monitoring on or off.
--- @param propertyValue string
function OPC.Cloud_Monitoring(propertyValue)
  diagnostics:setEnabled(propertyValue == "Enabled")
end

--- Prints a diagnostics report, and sends it while Cloud Monitoring is on.
function EC.DiagnosticsSnapshot()
  diagnostics:dumpSnapshot()
end
--#endif

--- Shows the thermostat only in the room it is in, and connects it to no other room.
function EC.Show_Only_in_This_Room()
  log:trace("EC.Show_Only_in_This_Room()")
  KeepOnlyInThisRoom()
end

function OPC.Log_Mode(propertyValue)
  log:trace("OPC.Log_Mode('%s')", propertyValue)
  log:setLogMode(propertyValue)
  CancelTimer("LogMode")
  if not log:isEnabled() then
    UpdateProperty("Log Level", "3 - Info", true)
    return
  end
  log:warn("Log mode '%s' will expire in 3 hours", propertyValue)
  SetTimer("LogMode", 3 * ONE_HOUR, function()
    log:warn("Setting log mode to 'Off' (timer expired)")
    UpdateProperty("Log Mode", "Off", true)
  end)
  OnPropertyChanged("Log Level")
end

function OPC.Log_Level(propertyValue)
  log:trace("OPC.Log_Level('%s')", propertyValue)
  log:setLogLevel(propertyValue)
end

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------

--- Open the valve fully for a while: the Minutes given, or the valve's own default.
--- @param tParams table|nil
function EC.Start_Boost(tParams)
  log:trace("EC.Start_Boost(%s)", tParams)
  if not gConnected then
    log:print("Not boosting: the Shelly driver has not reached the valve")
    return
  end
  local minutes = tointeger(tonumber(Select(tParams, "Minutes")))
  sendCommand({ op = "boost", minutes = minutes and minutes > 0 and minutes or nil, id = VALVE_ACTION_ID })
end

function EC.Stop_Boost()
  log:trace("EC.Stop_Boost()")
  if not gConnected then
    log:print("Not stopping the boost: the Shelly driver has not reached the valve")
    return
  end
  sendCommand({ op = "stop_boost", id = VALVE_ACTION_ID })
end

function OPC.Device_Specific_Actions(propertyValue)
  log:trace("OPC.Device_Specific_Actions('%s')", propertyValue)
  if not gInitialized or propertyValue ~= CALIBRATE_ACTION then
    return
  end
  UpdateProperty(DEVICE_ACTIONS, SELECT_OPTION)
  EC.Calibrate()
end

--- Have the valve learn how far its pin travels, which it needs before it can heat.
function EC.Calibrate()
  log:trace("EC.Calibrate()")
  if not gConnected then
    log:print("Not calibrating: the Shelly driver has not reached the valve")
    return
  end
  sendCommand({ op = "calibrate", id = VALVE_ACTION_ID })
end

---------------------------------------------------------------------------
-- The Shelly connection
---------------------------------------------------------------------------

RFP[Protocol.STATE] = function(idBinding, strCommand, tParams)
  log:trace("RFP.%s(%s, %s)", strCommand, idBinding, tParams)
  -- Late init asks for the state once it is ready.
  if not gInitialized or idBinding ~= SHELLY_BINDING then
    return
  end
  local info = DeserializeSafe(Select(tParams, "entity"))
  local state = DeserializeSafe(Select(tParams, "state"))
  if type(info) ~= "table" or type(state) ~= "table" or not tonumber(info.minC) or not tonumber(info.maxC) then
    log:error("RFP.%s called with invalid parameters: %s", strCommand, tParams)
    return
  end
  if not gConnected then
    gConnected = true
    updateStatus("Connected")
  end
  local waiting = tonumber(Select(tParams, "waiting"))
  updateReadings(info, state, waiting)
  thermostat:declare(deviceOf(info))
  thermostat:report(reportOf(state, waiting and gTargetId or nil))
  local refused = tointeger(Select(tParams, "refused"))
  if refused then
    log:warn("The valve refused command %s", refused)
    thermostat:refused(refused)
  end
end

RFP[Protocol.OFFLINE] = function(idBinding, strCommand)
  log:trace("RFP.%s(%s)", strCommand, idBinding)
  if idBinding == SHELLY_BINDING then
    lost()
  end
end

OBC[SHELLY_BINDING] = function(_, _, bIsBound)
  log:trace("OBC[SHELLY_BINDING](%s)", bIsBound)
  if not toboolean(bIsBound) then
    lost()
    return
  end
  -- Another valve may be bound: it shows once it reports. At a start, late init asks.
  if gInitialized then
    gConnected, gTargetId = false, nil
    updateStatus("Waiting for thermostat")
    thermostat:bound()
  end
end
