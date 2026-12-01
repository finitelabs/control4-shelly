--- Shelly BLU: one BLU (Bluetooth) device, such as a BLU Button or BLU Door/Window, keyed by its Bluetooth address.
--- Every Shelly driver whose Shelly hosts the device reports it here (shelly.blu_protocol); what it shows is
--- shelly.blu_device's.

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local bindings = require("lib.bindings")
local events = require("lib.events")
local values = require("lib.values")
local BluDevice = require("shelly.blu_device")
local Protocol = require("shelly.blu_protocol")
--#ifdef DRIVERCENTRAL
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local diagnostics = require("lib.diagnostics")
local updateSettings = require("lib.update-settings")
--#endif

gInitialized = false

local SHELLY_BINDING = Protocol.CONSUMER_BINDING

--- Another Shelly BLU with the same address, which the Shelly drivers report to instead of this one.
--- @type integer|nil
local gDuplicateOf = nil

--- The device, told its status and host once the handlers below are set.
local device = BluDevice:new()

local function showStatus()
  if not gInitialized then
    return
  end
  local status
  if not device.addr then
    status = "Not set up: bind it to a BLU device's connection on a Shelly driver"
  elseif gDuplicateOf then
    status = string.format(
      "Another Shelly BLU (%s) is this device; remove this one",
      C4:GetDeviceDisplayName(gDuplicateOf) or tostring(gDuplicateOf)
    )
  elseif device:online() then
    status = "Online"
  else
    status = "Offline: no Shelly has the device"
  end
  UpdateProperty("Driver Status", status)
end

device.onStatus = function()
  showStatus()
end
device.onHost = function(name, rssi)
  UpdateProperty("Last Host", name or "")
  UpdateProperty("Signal", rssi and string.format("%d dBm", round(rssi, 0)) or "")
end

--- Ask every Shelly driver for the device.
local function askHosts()
  if not device.addr then
    return
  end
  for id in pairs(C4:GetDevicesByC4iName(Protocol.HOST_FILE) or {}) do
    Protocol.send(id, Protocol.ASK, { addr = device.addr, device = tointeger(C4:GetDeviceID()) })
  end
end

--- When the primary check last ran, so a report runs it at most every RECHECK_MS while this is the primary.
--- @type number|nil
local gCheckedAt = nil
local RECHECK_MS = 5 * ONE_SECOND
local PRIMARY_TIMER = "ShellyBluPrimary"
local PRIMARY_CHECK_MS = 60 * ONE_SECOND

--- See whether another Shelly BLU has this device's address with a lower id, which the Shelly drivers report to
--- instead. A setup on two Shellys at once can add two; deleting the first makes the other the one.
local function checkPrimary()
  gCheckedAt = C4:GetTime()
  local first = device.addr and Protocol.find(device.addr)
  local duplicateOf = first ~= nil and first ~= tointeger(C4:GetDeviceID()) and first or nil
  if duplicateOf == gDuplicateOf then
    return
  end
  gDuplicateOf = duplicateOf
  if duplicateOf then
    log:warn("Shelly BLU %s has this device's address too; the Shelly drivers report to it", duplicateOf)
  else
    log:print("No other Shelly BLU has this device's address now; the Shelly drivers report to this one")
    askHosts()
  end
  showStatus()
end

--- Show this device's address, where each Shelly driver looks for it, and see whether another Shelly BLU has it.
local function showAddress()
  UpdateProperty("Bluetooth Address", device.addr or "")
  if device.addr then
    values:update(Protocol.ADDRESS_VARIABLE, device.addr, "STRING")
  end
  checkPrimary()
  showStatus()
end

--- A report for this device, while this is the Shelly BLU the Shelly drivers report it to. A duplicate checks again
--- at each report, since one reaching it means the first is gone.
--- @param body table|nil
--- @return boolean
local function forMe(body)
  if body == nil or device.addr == nil or body.addr ~= device.addr then
    return false
  end
  if gDuplicateOf or gCheckedAt == nil or C4:GetTime() - gCheckedAt >= RECHECK_MS then
    checkPrimary()
  end
  return not gDuplicateOf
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
  bindings:restoreBindings()
  values:restoreValues()
  device:restore()
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end
  events:restoreEvents()
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true
  showAddress()
  askHosts()
  SetTimer(PRIMARY_TIMER, PRIMARY_CHECK_MS, function()
    checkPrimary()
  end, true)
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

---------------------------------------------------------------------------
-- The Shelly drivers
---------------------------------------------------------------------------

EC[Protocol.STATE] = function(params)
  local body = Protocol.read(params)
  if gInitialized and forMe(body) then
    device:state(body)
  end
end

EC[Protocol.EVENT] = function(params)
  local body = Protocol.read(params)
  if gInitialized and forMe(body) then
    device:event(body)
  end
end

EC[Protocol.GONE] = function(params)
  local body = Protocol.read(params)
  if gInitialized and forMe(body) then
    device:gone(body)
  end
end

RFP[SHELLY_BINDING] = function(idBinding, strCommand, tParams)
  log:trace("RFP.%s(%s)", strCommand, idBinding)
  if strCommand ~= Protocol.ASSIGN or not gInitialized then
    return
  end
  local body = Protocol.read(tParams)
  if not body then
    return
  end
  local changed, refused = device:assign(body.addr)
  if refused then
    -- Its Shelly driver reused a connection another BLU device had: stay this device and let go of that one.
    log:warn(
      "Bound to the connection for BLU device %s, but this is %s; letting go of it",
      tostring(body.addr),
      device.addr
    )
    C4:Unbind(tointeger(C4:GetDeviceID()), SHELLY_BINDING)
    local host = tointeger(body.host)
    if host then
      Protocol.send(host, Protocol.REFUSED, {
        addr = string.lower(tostring(body.addr)),
        had = device.addr,
        device = tointeger(C4:GetDeviceID()),
      })
    end
  elseif changed then
    log:print("This is the BLU device %s", device.addr)
    showAddress()
    askHosts()
  end
end

OBC[SHELLY_BINDING] = function(_, _, bIsBound)
  log:trace("OBC[SHELLY_BINDING](%s)", bIsBound)
  -- At a start, late init asks. Unbound, the other Shelly drivers that have the device still report it.
  if toboolean(bIsBound) and gInitialized then
    SendToProxy(SHELLY_BINDING, Protocol.REFRESH, {}, "NOTIFY")
  end
end
