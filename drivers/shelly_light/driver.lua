--- Shelly Light: a Control4 light for one light of a Shelly. The Shelly driver owns the device and binds to this
--- driver's Shelly connection (shelly.light_protocol); the light itself is the shared light library's (lib.light).

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local values = require("lib.values")
local Light = require("lib.light")
local Types = require("lib.light.types")
local Adapter = require("shelly.light_adapter")
local Protocol = require("shelly.light_protocol")
local PropertyList = require("shelly.property_list")
--#ifdef DRIVERCENTRAL
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local diagnostics = require("lib.diagnostics")
local updateSettings = require("lib.update-settings")
--#endif

gInitialized = false

local PROXY_BINDING = 5001
local SHELLY_BINDING = Protocol.CONSUMER_BINDING

local adapter = Adapter:new(SHELLY_BINDING)

local light = Light.new(adapter, {
  api = Types.API,
  proxy = PROXY_BINDING,
  links = { top = 300, toggle = 301, bottom = 302 },
  dims = true,
  color = true,
  cct = true,
  fades = true,
  defaultOn = true,
  scenes = true,
  onModes = true,
  flash = true,
  loadGroups = true,
})

-- Whether the Shelly driver has told this light where it is since the last load, bind or loss.
local gConnected = false

-- The light's calibration, as the Shelly driver last told it.
--- @type { calibrates: boolean, calibrated: boolean|nil, calibrating: boolean|nil }
local gCalibration = { calibrates = false }

local DEVICE_PROPERTIES = { "Device", "Device Specific Actions", "Calibrated" }
local DEVICE_ACTIONS = "Device Specific Actions"
local SELECT_OPTION = "(Select)"
local CALIBRATE_ACTION = "Calibrate"
local NOT_CALIBRATED = "Not calibrated: pick Calibrate in Device Specific Actions"

--- @param status string
local function updateStatus(status)
  UpdateProperty("Driver Status", status)
end

--- The status while connected: calibration that still needs doing shows over plain "Connected".
--- @return string
local function connectedStatus()
  if gCalibration.calibrating then
    return "Calibrating"
  elseif gCalibration.calibrates and gCalibration.calibrated == false then
    return NOT_CALIBRATED
  end
  return "Connected"
end

--- Show the Device group only on a light whose Shelly can calibrate it, with whether it is.
--- @param info ShellyLightInfo
local function showCalibration(info)
  gCalibration = {
    calibrates = info.calibrates == true,
    calibrated = info.calibrated,
    calibrating = info.calibrating == true,
  }
  for _, name in ipairs(DEVICE_PROPERTIES) do
    C4:SetPropertyAttribs(name, gCalibration.calibrates and 0 or 1)
  end
  if gCalibration.calibrates then
    local shown = gCalibration.calibrating and "Calibrating" or (gCalibration.calibrated and "Yes" or "No")
    UpdateProperty("Calibrated", shown)
  end
end

--- Show the light's power and energy, while it meters.
--- @param state ShellyLightState
local function showMetering(state)
  local readings = {
    { name = "POWER", value = tonumber(state.power), format = "%.1f" },
    { name = "ENERGY", value = tonumber(state.energy), format = "%.3f" },
  }
  for _, reading in ipairs(readings) do
    if reading.value then
      values:update(reading.name, tonumber(string.format(reading.format, reading.value)), "NUMBER")
    else
      local saved = values:getValue(reading.name)
      if saved and not saved.deleted then
        values:delete(reading.name)
      end
    end
  end
end

--- The light can't be reached: the proxy shows it offline and keeps its level.
local function lost()
  gConnected = false
  updateStatus("Disconnected")
  light:lost()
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
  updateStatus("Disconnected")
  PropertyList.show(DEVICE_ACTIONS, { SELECT_OPTION, CALIBRATE_ACTION }, SELECT_OPTION)
  showCalibration({ calibrates = false })
  light:start()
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

--- Have the dimmer learn its load: it dims through its range, and shows Calibrated 'Yes' once done.
function EC.Calibrate()
  log:trace("EC.Calibrate()")
  if not gConnected then
    log:print("Not calibrating: the Shelly driver has not reached the light")
    return
  end
  if not gCalibration.calibrates then
    log:print("Not calibrating: this light's Shelly can't calibrate it")
    return
  end
  log:print("Calibrating; the light dims through its range to learn its load")
  SendToProxy(SHELLY_BINDING, Protocol.CALIBRATE, {}, "NOTIFY")
end

---------------------------------------------------------------------------
-- The Shelly connection
---------------------------------------------------------------------------

RFP[Protocol.STATE] = function(idBinding, strCommand, tParams)
  log:trace("RFP.%s(%s, %s)", strCommand, idBinding, tParams)
  -- Late init asks for the state again once the light has started.
  if not gInitialized or idBinding ~= SHELLY_BINDING then
    return
  end
  local info = DeserializeSafe(Select(tParams, "light"))
  local state = DeserializeSafe(Select(tParams, "state"))
  if type(info) ~= "table" or type(state) ~= "table" then
    log:error("RFP.%s called with invalid parameters: %s", strCommand, tParams)
    return
  end
  light:declare(adapter:declare(info))
  local before = gConnected and connectedStatus() or nil
  showCalibration(info)
  gConnected = true
  local status = connectedStatus()
  if status ~= before then
    updateStatus(status)
  end
  light:report(adapter:report(state))
  showMetering(state)
end

RFP[Protocol.OFFLINE] = function(idBinding, strCommand)
  log:trace("RFP.%s(%s)", strCommand, idBinding)
  if gInitialized and idBinding == SHELLY_BINDING then
    lost()
  end
end

OBC[SHELLY_BINDING] = function(_, _, bIsBound)
  log:trace("OBC[SHELLY_BINDING](%s)", bIsBound)
  -- Director binds this at every controller start, before late init, which asks the Shelly driver itself.
  if not gInitialized then
    return
  end
  if toboolean(bIsBound) then
    adapter:refresh()
    return
  end
  lost()
end
