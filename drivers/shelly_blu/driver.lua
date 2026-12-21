--- Shelly BLU: one BLU (Bluetooth) device, such as a BLU Button or BLU Door/Window, keyed by its Bluetooth address.
--- Every Shelly driver whose Shelly hosts the device reports it here (shelly.blu_protocol); what it shows is
--- shelly.blu_device's. For a device that encrypts its reports, BLU Key holds its key, which every Shelly that has the
--- device is given.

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
local PropertyList = require("shelly.property_list")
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

--- The key of a device that encrypts its reports, and whether the last value typed there wasn't a key.
local BLU_KEY = "BLU Key"
local gKeyRefused = false

local DEVICE_ACTIONS = "Device Specific Actions"
local SELECT_OPTION = "(Select)"
local SPREAD_ACTION = "Add to Shellys in Range"
local SPREAD_TIMER = "ShellyBluSpread"
--- How long the Shelly drivers have to answer: a scan's length, and time to add the device.
local SPREAD_WAIT_MS = 45 * ONE_SECOND

--- The Shelly drivers asked to add the device that haven't answered yet, while they look.
--- @type table<integer, boolean>|nil
local gSpreading = nil

--- The device, told its status and host once the handlers below are set.
local device = BluDevice:new()

local function showStatus()
  if not gInitialized then
    return
  end
  local status
  if not device.addr then
    status = "Not set up: bind it to a BLU device's connection on a Shelly driver"
  elseif gSpreading then
    status = "Looking for the device on every Shelly"
  elseif gDuplicateOf then
    status = string.format(
      "Another Shelly BLU (%s) is this device; remove this one",
      C4:GetDeviceDisplayName(gDuplicateOf) or tostring(gDuplicateOf)
    )
  elseif gKeyRefused then
    status = "BLU Key must be 32 hex characters"
  elseif device:keyNeed() == "needed" then
    status = "Encrypted: enter the device's key in BLU Key"
  elseif device:keyNeed() == "bad" then
    status = "Wrong key: BLU Key doesn't match the device"
  elseif device:keyNeed() == "unsure" then
    status = "Key entered: press the device; if this stays, the key is still wrong"
  elseif device:keyNeed() == "waiting" then
    status = "Key entered: waiting for the device's next report"
  elseif device:online() then
    status = "Online"
  --#ifdef DRIVERCENTRAL
  elseif device:goneFor(Protocol.UNLICENSED) then
    status = "Offline: the Shelly driver that has the device has no active license"
  --#endif
  else
    status = "Offline: no Shelly has the device"
  end
  UpdateProperty("Driver Status", status)
end

device.onStatus = function()
  showStatus()
end
--- Show the Shellys that have the device, and the signal the one that last heard it gave.
--- @param _ string|nil
--- @param rssi number|nil
local function showHosts(_, rssi)
  UpdateProperty("Heard By", device:heardBy())
  UpdateProperty("Signal", rssi and string.format("%d dBm", round(rssi, 0)) or "")
end
device.onHost = showHosts

--- Give one Shelly driver the device's key, or tell it there is none. Kept out of every log.
--- @param host integer
--- @param key string|nil
local function sendKey(host, key)
  if device.addr then
    Protocol.send(host, Protocol.KEY, {
      addr = device.addr,
      key = key,
      keyId = device:keyId(),
    }, true)
  end
end
device.onKey = sendKey

--- Have one Shelly driver read its Shelly again.
--- @param host integer
device.onStale = function(host)
  Protocol.send(host, Protocol.ASK, { addr = device.addr, device = tointeger(C4:GetDeviceID()), read = true })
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
--- How often the primary check runs with no report to prompt it, so a duplicate left after the other Shelly BLU is
--- deleted takes over within a minute, even for a device that seldom reports.
local PRIMARY_CHECK_MS = 60 * ONE_SECOND

--- See whether another Shelly BLU has this device's address with a lower id, which the Shelly drivers report to
--- instead. Two can be added by hand, or by two Shelly drivers when an add answers after its claim has ended; deleting
--- the first makes the other the one.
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

--- Stop waiting for the Shelly drivers' answers, naming any that didn't.
local function spreadDone()
  CancelTimer(SPREAD_TIMER)
  for id in pairs(gSpreading or {}) do
    log:print("%s did not answer", C4:GetDeviceDisplayName(id) or tostring(id))
  end
  gSpreading = nil
  showStatus()
end

--- Ask every Shelly driver to look for the device and add it, so every Shelly in range reports it.
local function spread()
  if not device.addr then
    log:print("Not set up yet: bind it to a BLU device's connection on a Shelly driver first")
    return
  end
  if gSpreading then
    log:print("The Shellys are looking for the device already")
    return
  end
  local hosts = {}
  for id in pairs(C4:GetDevicesByC4iName(Protocol.HOST_FILE) or {}) do
    hosts[#hosts + 1] = tointeger(id)
  end
  if #hosts == 0 then
    log:print("No Shelly driver is in the project")
    return
  end
  log:print(
    "Every Shelly looks for the device for %d seconds: put it in its pairing mode while they look",
    Protocol.SCAN_SECONDS
  )
  gSpreading = {}
  for _, id in ipairs(hosts) do
    gSpreading[id] = true
  end
  SetTimer(SPREAD_TIMER, SPREAD_WAIT_MS, spreadDone)
  showStatus()
  -- A Shelly driver can answer at once, so every one is waited on before the first is asked.
  for _, id in ipairs(hosts) do
    Protocol.send(id, Protocol.SPREAD, { addr = device.addr, device = tointeger(C4:GetDeviceID()) })
  end
end

EC[Protocol.SPREAD_RESULT] = function(params)
  log:trace("EC.%s(%s)", Protocol.SPREAD_RESULT, params)
  local body = Protocol.read(params)
  local host = tointeger(Select(body, "host"))
  if not gSpreading or not host or Select(body, "addr") ~= device.addr then
    return
  end
  gSpreading[host] = nil
  local result = tostring(Select(body, "result"))
  log:print("%s %s", tostring(Select(body, "hostName") or host), Protocol.SPREAD_RESULTS[result] or result)
  if next(gSpreading) == nil then
    spreadDone()
  end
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
  device:declareEvents()
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true
  PropertyList.show(DEVICE_ACTIONS, { SELECT_OPTION, SPREAD_ACTION }, SELECT_OPTION)
  showAddress()
  -- No Shelly has reported yet, so what the properties held before the restart is no longer known to be so.
  showHosts()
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

--- The device's key, for one that encrypts its reports. Never logged. A value that isn't 32 hex characters changes
--- nothing: the key held stays, and goes back in the property. A key goes to every Shelly driver each time it is
--- typed, the same one too, so each Shelly that has the device takes it; an empty value has them forget it. At a
--- start the key is only taken up, and a Shelly that lacks it is given it when it reports the device.
OPC.suppressDebug[BLU_KEY] = true
function OPC.BLU_Key(propertyValue)
  log:trace("OPC.BLU_Key('%s')", not IsEmpty(propertyValue) and "****" or "")
  local key = Protocol.keyOf(propertyValue)
  gKeyRefused = key == nil and type(propertyValue) == "string" and propertyValue:match("%S") ~= nil
  if gKeyRefused then
    log:warn("BLU Key must be 32 hex characters, as the device's key is; kept what it was")
    UpdateProperty(BLU_KEY, device.key or "")
  elseif key ~= nil or device.key ~= nil then
    device:setKey(key, gInitialized)
    -- A duplicate tells no Shelly: the key is the other Shelly BLU's to give.
    if gInitialized and not gDuplicateOf then
      log:print(
        key and "Giving the device's key to every Shelly that has it" or "Every Shelly forgets the device's key"
      )
      for id in pairs(C4:GetDevicesByC4iName(Protocol.HOST_FILE) or {}) do
        sendKey(tointeger(id), key)
      end
    end
  end
  showStatus()
end

function OPC.Device_Specific_Actions(propertyValue)
  log:trace("OPC.Device_Specific_Actions('%s')", propertyValue)
  if not gInitialized or propertyValue ~= SPREAD_ACTION then
    return
  end
  UpdateProperty(DEVICE_ACTIONS, SELECT_OPTION)
  spread()
end

function OPC.Log_Level(propertyValue)
  log:trace("OPC.Log_Level('%s')", propertyValue)
  log:setLogLevel(propertyValue)
end

---------------------------------------------------------------------------
-- The Shelly drivers
---------------------------------------------------------------------------

EC[Protocol.STATE] = function(params)
  log:trace("EC.%s(%s)", Protocol.STATE, params)
  local body = Protocol.read(params)
  if gInitialized and forMe(body) then
    device:state(body)
    showStatus()
  end
end

EC[Protocol.EVENT] = function(params)
  log:trace("EC.%s(%s)", Protocol.EVENT, params)
  local body = Protocol.read(params)
  if gInitialized and forMe(body) then
    device:event(body)
  end
end

EC[Protocol.GONE] = function(params)
  log:trace("EC.%s(%s)", Protocol.GONE, params)
  local body = Protocol.read(params)
  if gInitialized and forMe(body) then
    device:gone(body)
    showStatus()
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
