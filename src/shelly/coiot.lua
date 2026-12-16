--- Where a Gen1 device's CoIoT datagrams arrive: a UDP port of this driver's own, the first free one from BASE_PORT
--- plus the driver's id modulo PORT_SPAN, so drivers on one controller don't collide. The port opens when the peer is
--- first asked for and stays open until closed. When the driver's own port is taken at that moment, as it may be
--- just after a restart, the next free one opens meanwhile and the driver's own is tried again for a while.

require("lib.utils")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

local log = require("lib.logging")
local Gen1Connection = require("shelly.gen1_connection")

--- @class ShellyCoiot
--- @field port integer|nil The port a device is told: the driver's own once it is open, else the one opened meanwhile.
--- @field ports table<integer, boolean> Every port the listener is open on.
local Coiot = {}
Coiot.__index = Coiot

--- The identifier the controller passes with what arrives on the listener.
Coiot.LISTENER = "shelly-coiot"

local BASE_PORT = 45000
local PORT_SPAN = 1000
local PORT_TRIES = 5
--- The port a Gen1 device sends CoIoT from.
local DEVICE_PORT = 5683

--- Seconds between tries to open the driver's own port, and how many: a driver that restarts, as for an update, may
--- find the port still held a while by the driver it replaces, and a device set before keeps sending there.
local RETRY_S = 15
local RETRIES = 8
local RETRY_TIMER = "ShellyCoiotPortRetry"

--- Create the listener; no port opens before peer() is asked for one.
--- @return ShellyCoiot coiot
function Coiot:new()
  return setmetatable({ ports = {} }, self)
end

--- @private
--- @param port integer
--- @return boolean open
function Coiot:_open(port)
  local ok, err = C4:CreateServer(port, "", true, Coiot.LISTENER)
  if not ok then
    log:debug("No CoIoT listener on port %d: %s", port, tostring(err))
    return false
  end
  self.ports[port] = true
  return true
end

--- Stop listening for CoIoT.
function Coiot:close()
  CancelTimer(RETRY_TIMER)
  for port in pairs(self.ports) do
    pcall(function()
      C4:DestroyServer(port)
    end)
    log:debug("Stopped listening for CoIoT on port %d", port)
  end
  self.ports = {}
  self.port = nil
end

--- @private
--- Try the driver's own port again a while from now, and tell devices that port once it opens. The port opened
--- meanwhile stays open, for a device told that one.
--- @param own integer
--- @param left integer Tries left.
function Coiot:_retry(own, left)
  SetTimer(RETRY_TIMER, RETRY_S * ONE_SECOND, function()
    if self.port == nil or self.ports[own] then
      return
    end
    if self:_open(own) then
      log:info("Listening for CoIoT on port %d again", own)
      self.port = own
    elseif left > 1 then
      self:_retry(own, left - 1)
    end
  end)
end

--- The CoIoT peer a Gen1 device should send to: this controller, on the driver's own UDP port.
--- @return string|nil peer As 192.0.2.1:45123, or nil when no port could be opened.
function Coiot:peer()
  if not self.port then
    local own = BASE_PORT + (tointeger(C4:GetDeviceID()) or 0) % PORT_SPAN
    for port = own, own + PORT_TRIES - 1 do
      if self:_open(port) then
        self.port = port
        break
      end
    end
    if not self.port then
      log:warn(
        "Could not listen for CoIoT; the Gen1 Shelly is read every %d seconds",
        Gen1Connection.POLL_MS / ONE_SECOND
      )
      return nil
    end
    if self.port ~= own then
      self:_retry(own, RETRIES)
    end
  end
  return string.format("%s:%d", C4:GetControllerNetworkAddress(), self.port)
end

--- Whether data arrived on the listener. A controller that passes no identifier gives the port; whether that is the
--- listener's or the device's own CoIoT port, a webhook's HTTP request is never CoIoT.
--- @param data string|nil
--- @param port any The port the controller gave.
--- @param identifier string|nil The listener's identifier, from a controller that passes one.
--- @return boolean heard
function Coiot:hears(data, port, identifier)
  if identifier ~= nil then
    return identifier == Coiot.LISTENER
  end
  port = tointeger(port)
  return self.port ~= nil
    and (self.ports[port] == true or port == DEVICE_PORT)
    and not tostring(data or ""):match("^%u+ ")
end

return Coiot
