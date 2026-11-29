require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local Connection = require("shelly.connection")
--#ifdef DRIVERCENTRAL
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local updateSettings = require("lib.update-settings")
--#endif

--- Static event ids from driver.xml.
local EVENT = {
  CONNECTED = 1,
  LOST_CONNECTION = 2,
}

--- Show the identity the device reported on connect.
--- @param conn ShellyConnection The connection that just synced.
local function showDevice(conn)
  local info = conn.info or {}
  local model = IsEmpty(info.app) and tostring(info.model or "")
    or string.format("%s (Gen%s)", info.app, info.gen or "?")
  UpdateProperty("Model", model)
  UpdateProperty("Firmware", tostring(info.ver or ""))
  UpdateProperty("MAC Address", tostring(info.mac or ""))
  UpdateProperty("Encrypted Connection", "No")
end

--- Show the Wi-Fi signal from a wifi status.
--- @param wifi table|nil The wifi component's status.
local function showSignal(wifi)
  local rssi = type(wifi) == "table" and tonumber(wifi.rssi) or nil
  UpdateProperty("Signal Strength", rssi and string.format("%d dBm", rssi) or "")
end

local connection = Connection:new({
  src = "c4-shelly-" .. C4:GetDeviceID(),
  timerPrefix = "Shelly",
  onStatus = function(text)
    C4:UpdateProperty("Connection Status", text)
    if text == Connection.STATUS.ENCRYPTED_ONLY then
      UpdateProperty("Encrypted Connection", "Yes")
    end
  end,
  onSync = function(conn, connected)
    showDevice(conn)
    showSignal(conn.status.wifi)
    if connected then
      C4:FireEventByID(EVENT.CONNECTED)
    end
  end,
  onChange = function(key, status)
    if key == "wifi" then
      showSignal(status)
    end
  end,
  onLost = function()
    C4:FireEventByID(EVENT.LOST_CONNECTION)
  end,
})

local function connectDevice()
  log:trace("connectDevice()")
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not connecting: no active license")
    return
  end
  --#endif
  connection:configure(Properties["IP Address"], Properties["Password"])
end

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
end

function OnDriverDestroyed()
  log:trace("OnDriverDestroyed()")
  connection:stop()
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end

  -- Fire OnPropertyChanged once per property to set initial globals. The router runs each
  -- handler in its own xpcall and reports a failure itself, so one property's error doesn't
  -- stop the rest.
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true
  UpdateProperty("Driver Status", "Online")
  --#ifdef DRIVERCENTRAL
  drivercentral:startGate(function(licensed)
    UpdateProperty("Driver Status", licensed and "Online" or drivercentral.UNLICENSED_STATUS)
    if licensed then
      connectDevice()
    else
      connection:stop()
      C4:UpdateProperty("Connection Status", drivercentral.UNLICENSED_STATUS)
    end
  end)
  --#endif
  connectDevice()
end

function OPC.Driver_Status(propertyValue)
  log:trace("OPC.Driver_Status('%s')", propertyValue)
  if not gInitialized then
    UpdateProperty("Driver Status", "Initializing", false)
    return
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
--#endif

function OPC.IP_Address(propertyValue)
  log:trace("OPC.IP_Address('%s')", propertyValue)
  if gInitialized then
    connectDevice()
  end
end

OPC.suppressDebug["Password"] = true
function OPC.Password(propertyValue)
  log:trace("OPC.Password('%s')", not IsEmpty(propertyValue) and "****" or "")
  if gInitialized then
    connectDevice()
  end
end

function EC.Refresh_Device()
  log:trace("EC.Refresh_Device()")
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not refreshing: no active license")
    return
  end
  --#endif
  connection:refresh()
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
