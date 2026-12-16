--- Shelly Shade: a Control4 blind for one aspect of a Shelly's cover, its lift or its slats' tilt. The Shelly driver
--- owns the device and binds to this driver's Shelly connection (shelly.shade_protocol); what the blind proxy is
--- told is the shared blind library's (lib.blind), which knows no transport.

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local values = require("lib.values")
local Blind = require("lib.blind")
local Metering = require("shelly.metering")
local Protocol = require("shelly.shade_protocol")
local PropertyList = require("shelly.property_list")
--#ifdef DRIVERCENTRAL
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local diagnostics = require("lib.diagnostics")
local updateSettings = require("lib.update-settings")
--#endif

gInitialized = false

local PROXY_BINDING = 5001
local DEVICE_ACTIONS = "Device Specific Actions"
local SELECT_OPTION = "(Select)"
local CALIBRATE_ACTION = "Calibrate"
local SHELLY_BINDING = Protocol.CONSUMER_BINDING

local blind = Blind.new(PROXY_BINDING, {
  send = function(command)
    SendToProxy(SHELLY_BINDING, Protocol.COMMAND, { body = SerializeSafe(command) })
  end,
  refresh = function()
    SendToProxy(SHELLY_BINDING, Protocol.REFRESH, {}, "NOTIFY")
  end,
})

-- Whether the Shelly driver has told this shade where it is since the last load, bind or loss.
local gConnected = false
--- The reason the cover's last calibration stopped that was last logged.
local gCalibrationStopped = nil

--- What the device's reasons for stopping a calibration mean; any other shows as it is.
local CALIBRATION_STOPPED = {
  implausible_power_consumption_in_close_dir = "the motor's power draw looked wrong while closing; "
    .. "check the motor and its wiring",
  implausible_power_consumption_in_open_dir = "the motor's power draw looked wrong while opening; "
    .. "check the motor and its wiring",
}

--- The Calibrated property's text for a cover's info, logging a calibration that stopped once.
--- @param info ShellyShadeInfo
--- @return string
local function calibratedText(info)
  local reason = info.calibrated ~= true and info.calibrationStopped or nil
  if reason ~= gCalibrationStopped then
    gCalibrationStopped = reason
    if reason then
      log:warn("The cover's calibration stopped: %s (%s)", CALIBRATION_STOPPED[reason] or reason, reason)
    end
  end
  if info.calibrated == true then
    return "Yes"
  end
  return reason and string.format("No: calibration stopped (%s)", CALIBRATION_STOPPED[reason] or reason) or "No"
end

--- @param status string
local function updateStatus(status)
  UpdateProperty("Driver Status", status)
end

--- The shade can't be reached: the proxy shows it offline, stopped where it was last heard.
local function lost()
  gConnected = false
  blind:offline()
  updateStatus("Disconnected")
  SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = false }, "NOTIFY")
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
  gConnected = false
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")
  values:restoreValues()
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
  blind:load()
  updateStatus("Disconnected")
  SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = false }, "NOTIFY")
  SendToProxy(SHELLY_BINDING, Protocol.REFRESH, {}, "NOTIFY")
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

local DIRECTIONS = { No = "normal", Yes = "reversed", ["Level Only"] = "level" }

function OPC.Reverse_Direction(propertyValue)
  log:trace("OPC.Reverse_Direction('%s')", propertyValue)
  blind:setDirection(DIRECTIONS[propertyValue] or "normal")
end

function OPC.Device_Specific_Actions(propertyValue)
  log:trace("OPC.Device_Specific_Actions('%s')", propertyValue)
  if not gInitialized or propertyValue ~= CALIBRATE_ACTION then
    return
  end
  UpdateProperty(DEVICE_ACTIONS, SELECT_OPTION)
  EC.Calibrate()
end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------

--- Have the cover learn its travel: it runs from end to end, and has a position once done.
function EC.Calibrate()
  log:trace("EC.Calibrate()")
  if not gConnected then
    log:print("Not calibrating: the Shelly driver has not reached the cover")
    return
  end
  log:print("Calibrating; the cover runs from end to end")
  SendToProxy(SHELLY_BINDING, Protocol.CALIBRATE, {}, "NOTIFY")
end

---------------------------------------------------------------------------
-- The blind proxy
---------------------------------------------------------------------------

local function proxyCommand(idBinding, strCommand, tParams)
  log:trace("RFP.%s(%s, %s)", strCommand, idBinding, tParams)
  if idBinding == PROXY_BINDING then
    blind:command(strCommand, tParams or {})
  end
end

for _, cmd in ipairs({ "SET_LEVEL_TARGET", "STOP", "OPEN", "CLOSE", "UP", "DOWN" }) do
  RFP[cmd] = proxyCommand
end

---------------------------------------------------------------------------
-- The Shelly connection
---------------------------------------------------------------------------

RFP[Protocol.STATE] = function(idBinding, strCommand, tParams)
  log:trace("RFP.%s(%s, %s)", strCommand, idBinding, tParams)
  -- Late init asks for the state again once the blind has loaded.
  if not gInitialized or idBinding ~= SHELLY_BINDING then
    return
  end
  local info = DeserializeSafe(Select(tParams, "entity"))
  local state = DeserializeSafe(Select(tParams, "state"))
  if type(info) ~= "table" or type(state) ~= "table" then
    log:error("RFP.%s called with invalid parameters: %s", strCommand, tParams)
    return
  end
  local first = not gConnected
  if first then
    gConnected = true
    updateStatus("Connected")
    SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = true }, "NOTIFY")
  end
  if info.calibrated ~= nil then
    UpdateProperty("Calibrated", calibratedText(info))
  end
  blind:declare(info)
  local refused = tointeger(Select(tParams, "refused"))
  if refused then
    local unsupported = Select(tParams, "unsupported")
    blind:refused(refused, unsupported == true or unsupported == "true")
  end
  blind:report({
    level = state.level,
    target = state.target,
    moving = state.moving,
    partWay = state.partWay,
    answer = Select(tParams, "change") ~= "report",
  })
  Metering.show(state, first)
end

RFP[Protocol.OFFLINE] = function(idBinding, strCommand)
  log:trace("RFP.%s(%s)", strCommand, idBinding)
  if idBinding == SHELLY_BINDING then
    lost()
  end
end

OBC[SHELLY_BINDING] = function(_, _, bIsBound)
  log:trace("OBC[SHELLY_BINDING](%s)", bIsBound)
  -- What the proxy shows was the last cover's: read again at the first state.
  blind:bound()
  if toboolean(bIsBound) then
    -- At a start, late init asks.
    if gInitialized then
      SendToProxy(SHELLY_BINDING, Protocol.REFRESH, {}, "NOTIFY")
    end
    return
  end
  lost()
end
