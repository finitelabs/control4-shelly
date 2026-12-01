--- Shelly Thermostat: a Control4 thermostat for one Shelly radiator valve, a BLU TRV on a BLU Gateway or a Gen1 Shelly
--- TRV. The Shelly driver owns the device and binds to this driver's Shelly connection (shelly.thermostat_protocol).
---
--- A valve only heats, to the target it is given, so the proxy gets the heat setpoint model with Heat as its one
--- mode. A new target shows at once and is held until the valve reports it, or for PENDING_S at most.

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local values = require("lib.values")
local Protocol = require("shelly.thermostat_protocol")
--#ifdef DRIVERCENTRAL
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local diagnostics = require("lib.diagnostics")
local updateSettings = require("lib.update-settings")
--#endif

gInitialized = false

local PROXY_BINDING = 5001
local SHELLY_BINDING = Protocol.CONSUMER_BINDING
local TEMPERATURE_BINDING = 5010

--- The proxy's SCALE variable, which holds the scale Navigator shows.
local SCALE_VARIABLE = 1100

--- How long a new target is shown before the valve reports it. A BLU TRV takes a call through its gateway, which
--- Shelly says can take up to a minute, and reports the change after.
local PENDING_S = 90

--- The valve's limits and readings, as the Shelly driver last told them.
--- @type ShellyThermostatInfo|nil
local gInfo = nil
--- @type ShellyThermostatState|nil
local gState = nil
--- Whether the Shelly driver has told this thermostat its valve since the last load, bind or loss.
local gConnected = false
--- A target sent and not yet reported back: { targetC, id, ts, waiting }. waiting while the Shelly driver holds it
--- for a TRV that didn't take it, which it sends again once the TRV answers.
local gPending = nil
--- The last command's id.
local gCommandId = 0
--- The scale the proxy was last told to show, "C" or "F".
local gScale = nil
--- The capabilities last pushed, serialized, so they go again only when they change.
local gCapabilities = nil

--- @param status string
local function updateStatus(status)
  UpdateProperty("Driver Status", status)
end

--- The target the proxy shows: the one sent while it is pending, else the valve's.
--- @return number|nil
local function shownTarget()
  return gPending and gPending.targetC or (gState and gState.targetC)
end

--- @param celsius number
--- @return string
local function degrees(celsius)
  return tostring(round(celsius, 1))
end

--- Tell the proxy what the valve takes: its modes, and its target's limits in both scales.
local function pushCapabilities()
  if not gInfo then
    return
  end
  local minC, maxC = tonumber(gInfo.minC), tonumber(gInfo.maxC)
  local caps = {
    SETPOINT_HEAT_MIN_C = minC,
    SETPOINT_HEAT_MAX_C = maxC,
    SETPOINT_HEAT_MIN_F = math.ceil(c2f(minC)),
    SETPOINT_HEAT_MAX_F = math.floor(c2f(maxC)),
  }
  local serialized = Serialize(caps)
  if serialized == gCapabilities then
    return
  end
  gCapabilities = serialized
  SendToProxy(PROXY_BINDING, "ALLOWED_HVAC_MODES_CHANGED", { MODES = "Heat" }, "NOTIFY")
  -- Without it the proxy's hold list stays empty.
  SendToProxy(PROXY_BINDING, "ALLOWED_HOLD_MODES_CHANGED", { MODES = "Off" }, "NOTIFY")
  local params = {}
  for name, value in pairs(caps) do
    params[name] = tostring(value)
  end
  SendToProxy(PROXY_BINDING, "DYNAMIC_CAPABILITIES_CHANGED", params, "NOTIFY")
end

--- Show the valve's readings: on the proxy, the temperature output, the variables and Device Status.
local function pushState()
  if not gConnected or not gState then
    return
  end
  local current, target = gState.currentC, shownTarget()
  if current then
    SendToProxy(PROXY_BINDING, "TEMPERATURE_CHANGED", { TEMPERATURE = degrees(current), SCALE = "C" }, "NOTIFY")
    SendToProxy(TEMPERATURE_BINDING, "VALUE_CHANGED", SensorValueParams(current, "CELSIUS"), "NOTIFY")
  end
  if target then
    SendToProxy(PROXY_BINDING, "HEAT_SETPOINT_CHANGED", { SETPOINT = degrees(target), SCALE = "C" }, "NOTIFY")
  end
  SendToProxy(PROXY_BINDING, "HVAC_MODE_CHANGED", { MODE = "Heat" }, "NOTIFY")
  local heating = (tonumber(gState.valve) or 0) > 0 or gState.boosting == true
  SendToProxy(PROXY_BINDING, "HVAC_STATE_CHANGED", { STATE = heating and "Heat" or "Off" }, "NOTIFY")
  SendToProxy(PROXY_BINDING, "HOLD_MODE_CHANGED", { MODE = "Off" }, "NOTIFY")

  -- -1 while the valve has no position, as when it isn't calibrated.
  values:update("VALVE_POSITION", gState.valve and round(gState.valve, 0) or -1, "NUMBER")
  if gState.battery then
    values:update("BATTERY_LEVEL", round(gState.battery, 0), "NUMBER")
  end
  if gState.boosting ~= nil then
    values:update("BOOST_ACTIVE", gState.boosting, "BOOL")
  end
  local errors = {}
  for _, err in ipairs(gState.errors or {}) do
    errors[#errors + 1] = (tostring(err):gsub("_", " "))
  end
  if gPending and gPending.waiting then
    table.insert(errors, 1, "Target waiting for the valve")
  end
  UpdateProperty("Device Status", #errors > 0 and table.concat(errors, ", ") or "OK")
end

--- Stop waiting for the valve to report a target.
local function clearPending()
  gPending = nil
  CancelTimer("Pending")
end

--- The valve can't be reached: the proxy shows it offline, no target is held, and its limits go again with the next
--- state.
local function lost()
  gConnected = false
  gCapabilities = nil
  clearPending()
  updateStatus("Disconnected")
  SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = false }, "NOTIFY")
end

--- @param op string
--- @param fields table|nil
--- @return integer id
local function send(op, fields)
  gCommandId = gCommandId + 1
  local command = { op = op, id = gCommandId }
  for k, v in pairs(fields or {}) do
    command[k] = v
  end
  SendToProxy(SHELLY_BINDING, Protocol.COMMAND, { body = SerializeSafe(command) }, "NOTIFY")
  return gCommandId
end

--- Wait PENDING_S for the valve to report the pending target, then show its own.
local function armPending()
  local celsius = gPending.targetC
  SetTimer("Pending", PENDING_S * ONE_SECOND, function()
    log:warn("The valve did not report the target %s °C; showing what it reports", degrees(celsius))
    gPending = nil
    pushState()
  end)
end

--- Send a new target and show it while the valve takes it.
--- @param celsius number
local function setTarget(celsius)
  if not gConnected or not gInfo then
    log:warn("Not setting the target: the Shelly driver has not reached the valve")
    return
  end
  celsius = math.max(tonumber(gInfo.minC), math.min(tonumber(gInfo.maxC), round(celsius * 2, 0) / 2))
  local id = send("target", { targetC = celsius })
  gPending = { targetC = celsius, id = id, ts = os.time() }
  armPending()
  pushState()
end

--- Show the scale the proxy has, else the project's, so the proxy needn't be told it twice.
--- @param scale string|nil "C" or "F"
local function applyScale(scale)
  if not scale or scale == gScale then
    return
  end
  gScale = scale
  SendToProxy(PROXY_BINDING, "SCALE_CHANGED", { SCALE = scale }, "NOTIFY")
end

--- The proxy item this driver drives.
--- @return integer|nil
local function proxyId()
  return (next(C4:GetBoundConsumerDevices(C4:GetDeviceID(), PROXY_BINDING) or {}))
end

--- The scale to show: the proxy's, once someone chose one, else the project's. An untouched proxy holds a bare
--- letter; a chosen scale is the whole word.
--- @return string
local function chosenScale()
  local id = proxyId()
  local value = id and C4:GetVariable(id, SCALE_VARIABLE) or nil
  if type(value) == "string" and #value > 1 and TemperatureScaleLetter(value) then
    return TemperatureScaleLetter(value)
  end
  return TemperatureScaleLetter(C4:GetTemperatureScale()) or "F"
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
  gInfo, gState, gScale, gCapabilities = nil, nil, nil, nil
  clearPending()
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
  applyScale(chosenScale())
  local id = proxyId()
  if id then
    -- A scale picked in Navigator reaches the proxy's variable even when SET_SCALE doesn't reach the driver.
    RegisterVariableListener(id, SCALE_VARIABLE, function()
      applyScale(chosenScale())
    end)
  end
  updateStatus("Waiting for thermostat")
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
  send("boost", { minutes = minutes and minutes > 0 and minutes or nil })
end

function EC.Stop_Boost()
  log:trace("EC.Stop_Boost()")
  if not gConnected then
    log:print("Not stopping the boost: the Shelly driver has not reached the valve")
    return
  end
  send("stop_boost")
end

---------------------------------------------------------------------------
-- The thermostat proxy
---------------------------------------------------------------------------

--- The setpoint a proxy command carries, in Celsius. A Fahrenheit project's proxy rounds CELSIUS to a whole degree,
--- so FAHRENHEIT is the exact one there.
--- @param tParams table|nil
--- @return number|nil
local function setpointCelsius(tParams)
  if gScale == "F" then
    local fahrenheit = tofinite(tonumber_expect_period(Select(tParams, "FAHRENHEIT")))
    if fahrenheit then
      return f2c(fahrenheit)
    end
  end
  return CelsiusFromParams(tParams, "CELSIUS")
end

function RFP.SET_SETPOINT_HEAT(idBinding, _, tParams)
  log:trace("RFP.SET_SETPOINT_HEAT(%s, %s)", idBinding, tParams)
  if idBinding ~= PROXY_BINDING then
    return
  end
  local celsius = setpointCelsius(tParams)
  if celsius then
    setTarget(celsius)
  end
end

--- Move the target one step in the scale shown: half a degree Celsius, or a degree Fahrenheit.
--- @param idBinding integer
--- @param delta integer 1 or -1
local function stepTarget(idBinding, delta)
  if idBinding ~= PROXY_BINDING then
    return
  end
  local target = shownTarget()
  if not target then
    log:warn("Not stepping the target: the valve has reported none")
    return
  end
  if gScale == "F" then
    setTarget(f2c(round(c2f(target), 0) + delta))
  else
    setTarget(target + delta * 0.5)
  end
end

function RFP.INC_SETPOINT_HEAT(idBinding)
  log:trace("RFP.INC_SETPOINT_HEAT(%s)", idBinding)
  stepTarget(idBinding, 1)
end

function RFP.DEC_SETPOINT_HEAT(idBinding)
  log:trace("RFP.DEC_SETPOINT_HEAT(%s)", idBinding)
  stepTarget(idBinding, -1)
end

--- A valve only heats: any other mode is refused, and the proxy shown Heat again.
function RFP.SET_MODE_HVAC(idBinding, _, tParams)
  log:trace("RFP.SET_MODE_HVAC(%s, %s)", idBinding, tParams)
  if idBinding ~= PROXY_BINDING then
    return
  end
  local mode = Select(tParams, "MODE")
  if mode ~= "Heat" then
    log:warn("Ignoring HVAC mode %s: the valve only heats", tostring(mode))
  end
  if gConnected then
    SendToProxy(PROXY_BINDING, "HVAC_MODE_CHANGED", { MODE = "Heat" }, "NOTIFY")
  end
end

function RFP.SET_MODE_HOLD(idBinding, _, tParams)
  log:trace("RFP.SET_MODE_HOLD(%s, %s)", idBinding, tParams)
  if idBinding ~= PROXY_BINDING then
    return
  end
  if gConnected then
    SendToProxy(PROXY_BINDING, "HOLD_MODE_CHANGED", { MODE = "Off" }, "NOTIFY")
  end
end

--- The scale picked in Navigator. Director writes the proxy's variable as well, which may come after.
function RFP.SET_SCALE(idBinding, _, tParams)
  log:trace("RFP.SET_SCALE(%s, %s)", idBinding, tParams)
  if idBinding ~= PROXY_BINDING then
    return
  end
  local scale = TemperatureScaleLetter(Select(tParams, "SCALE"))
  if scale == "C" or scale == "F" then
    applyScale(scale)
  end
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
  gInfo, gState = info, state
  if not gConnected then
    gConnected = true
    updateStatus("Connected")
    SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = true }, "NOTIFY")
  end
  pushCapabilities()
  local waiting = tonumber(Select(tParams, "waiting"))
  if waiting then
    -- The Shelly driver holds it until the TRV answers, so it shows with no time limit.
    CancelTimer("Pending")
    gPending = { targetC = waiting, id = gPending and gPending.id, ts = os.time(), waiting = true }
  elseif gPending and gPending.waiting then
    gPending.waiting = nil
    armPending()
  end
  if gPending then
    local refused = tointeger(Select(tParams, "refused"))
    local target = tonumber(state.targetC)
    if refused == gPending.id then
      log:warn("The valve refused the target %s °C", degrees(gPending.targetC))
      clearPending()
    elseif target and math.abs(target - gPending.targetC) < 0.05 then
      clearPending()
    end
  end
  pushState()
end

RFP[Protocol.OFFLINE] = function(idBinding, strCommand)
  log:trace("RFP.%s(%s)", strCommand, idBinding)
  if idBinding == SHELLY_BINDING then
    lost()
  end
end

OBC[SHELLY_BINDING] = function(_, _, bIsBound)
  log:trace("OBC[SHELLY_BINDING](%s)", bIsBound)
  -- What the proxy shows was the last valve's: the capabilities and readings come again with the first state.
  gCapabilities, gState = nil, nil
  clearPending()
  if toboolean(bIsBound) then
    -- At a start, late init asks.
    if gInitialized then
      SendToProxy(SHELLY_BINDING, Protocol.REFRESH, {}, "NOTIFY")
    end
    return
  end
  lost()
end
