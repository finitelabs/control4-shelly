--- Where a Gen1 device's CoIoT datagrams arrive: a UDP port of this driver's own, the first free one from BASE_PORT
--- plus the driver's id modulo PORT_SPAN, so drivers on one controller don't collide. The port opens when the peer is
--- first asked for and stays open until closed.

require("lib.utils")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

local log = require("lib.logging")
local Gen1Connection = require("shelly.gen1_connection")

--- @class ShellyCoiot
--- @field port integer|nil The port the listener is open on.
local Coiot = {}
Coiot.__index = Coiot

--- The identifier the controller passes with what arrives on the listener.
Coiot.LISTENER = "shelly-coiot"

local BASE_PORT = 45000
local PORT_SPAN = 1000
local PORT_TRIES = 5
--- The port a Gen1 device sends CoIoT from.
local DEVICE_PORT = 5683

--- @return ShellyCoiot
function Coiot:new()
  return setmetatable({}, self)
end

--- Stop listening for CoIoT.
function Coiot:close()
  if self.port then
    pcall(function()
      C4:DestroyServer(self.port)
    end)
    log:debug("Stopped listening for CoIoT on port %d", self.port)
    self.port = nil
  end
end

--- The CoIoT peer a Gen1 device should send to: this controller, on the driver's own UDP port.
--- @return string|nil peer As 192.0.2.1:45123, or nil when no port could be opened.
function Coiot:peer()
  if not self.port then
    local first = BASE_PORT + (tointeger(C4:GetDeviceID()) or 0) % PORT_SPAN
    for port = first, first + PORT_TRIES - 1 do
      local ok, err = C4:CreateServer(port, "", true, Coiot.LISTENER)
      if ok then
        self.port = port
        break
      end
      log:debug("No CoIoT listener on port %d: %s", port, tostring(err))
    end
    if not self.port then
      log:warn(
        "Could not listen for CoIoT; the Gen1 Shelly is read every %d seconds",
        Gen1Connection.POLL_MS / ONE_SECOND
      )
      return nil
    end
  end
  return string.format("%s:%d", C4:GetControllerNetworkAddress(), self.port)
end

--- Whether data arrived on the listener. A controller that passes no identifier gives the port; whether that is the
--- listener's or the device's own CoIoT port, a webhook's HTTP request is never CoIoT.
--- @param data string|nil
--- @param port any The port the controller gave.
--- @param identifier string|nil The listener's identifier, from a controller that passes one.
--- @return boolean
function Coiot:hears(data, port, identifier)
  if identifier ~= nil then
    return identifier == Coiot.LISTENER
  end
  port = tointeger(port)
  return self.port ~= nil and (port == self.port or port == DEVICE_PORT) and not tostring(data or ""):match("^%u+ ")
end

return Coiot
