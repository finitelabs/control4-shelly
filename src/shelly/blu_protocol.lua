--- What the Shelly driver and a Shelly BLU say to each other. A Shelly BLU is one BLU (Bluetooth) device, keyed by its
--- Bluetooth address; any Shelly that hosts the device reports it, so one Shelly BLU can hear from several Shelly
--- drivers. Every Shelly driver that hosts the device sends to its Shelly BLU by device id (C4:SendToDevice), found
--- through the ADDRESS variable each Shelly BLU keeps. The Shelly driver that set the Shelly BLU up is also bound to it
--- (class SHELLY_BLU), which gives it its address. Every message is one parameter, body, a serialized table.
---
--- Shelly driver to Shelly BLU, each with addr = its address and host = the Shelly driver's device id:
---   BLU_ASSIGN  { name } Over the binding, at a bind and in answer to REFRESH_STATE: this connection's device.
---   BLU_STATE   BluState What the Shelly last heard of the device: at each sync, when it changes, and in answer
---               to BLU_REFRESH.
---   BLU_EVENT   BluEvent A button press or turn, as the Shelly reported it.
---   BLU_GONE    {} This Shelly no longer has the device, can't be reached, or its driver was removed.
--- Shelly BLU to Shelly driver:
---   REFRESH_STATE {} Over the binding: send BLU_ASSIGN.
---   BLU_REFRESH { addr, device } To every Shelly driver, by device id, after a start: each one that has the device
---               sends BLU_STATE to `device`.

--- @class BluState
--- @field addr string
--- @field host integer
--- @field hostName string
--- @field rssi number|nil The signal the Shelly last heard it at, in dBm.
--- @field battery number|nil Its battery, in percent.
--- @field buttons integer[] The idx of each button it reports.
--- @field readings BluReading[]

--- @class BluReading
--- @field obj integer Its BTHome object id.
--- @field idx integer Its index among the device's objects of that id.
--- @field value any What it reads.

--- @class BluEvent
--- @field addr string
--- @field host integer
--- @field hostName string
--- @field rssi number|nil
--- @field event string single_push, double_push, triple_push, long_push, long_double_push, long_triple_push,
--- rotate_left or rotate_right.
--- @field idx integer The button's idx.
--- @field packet integer|nil The device's packet id the Shelly last reported before the event, when it changed since
--- this Shelly's last event for the device; nil when it did not, or the Shelly gives none.

require("drivers-common-public.global.lib")
require("lib.utils")

local BluProtocol = {}

BluProtocol.CLASS = "SHELLY_BLU"
BluProtocol.ASSIGN = "BLU_ASSIGN"
BluProtocol.STATE = "BLU_STATE"
BluProtocol.EVENT = "BLU_EVENT"
BluProtocol.GONE = "BLU_GONE"
BluProtocol.REFRESH = "REFRESH_STATE"
BluProtocol.ASK = "BLU_REFRESH"

--- The Shelly BLU's driver file, and the Shelly driver's, which a Shelly BLU asks after a start.
BluProtocol.FILE = "shelly_blu.c4z"
BluProtocol.HOST_FILE = "shelly.c4z"

--- The Shelly BLU's connection to the Shelly driver that set it up.
BluProtocol.CONSUMER_BINDING = 5001

--- The variable a Shelly BLU keeps its address in, which each Shelly driver reads to find it.
BluProtocol.ADDRESS_VARIABLE = "ADDRESS"

--- @param device integer
--- @param command string
--- @param body table
function BluProtocol.send(device, command, body)
  C4:SendToDevice(device, command, { body = SerializeSafe(body) })
end

--- @param params table|nil
--- @return table|nil body
function BluProtocol.read(params)
  local body = DeserializeSafe(Select(params, "body"))
  return type(body) == "table" and body or nil
end

--- The lowest-id Shelly BLU whose address is addr, or nil.
--- @param addr string
--- @return integer|nil
function BluProtocol.find(addr)
  local lowest
  for id in pairs(C4:GetDevicesByC4iName(BluProtocol.FILE) or {}) do
    id = tointeger(id)
    if id and (lowest == nil or id < lowest) then
      for _, variable in pairs(C4:GetDeviceVariables(id) or {}) do
        if Select(variable, "name") == BluProtocol.ADDRESS_VARIABLE and Select(variable, "value") == addr then
          lowest = id
          break
        end
      end
    end
  end
  return lowest
end

return BluProtocol
