--- What the Shelly driver and a Shelly BLU say to each other. A Shelly BLU is one BLU (Bluetooth) device, keyed by its
--- Bluetooth address; any Shelly that hosts the device reports it, so one Shelly BLU can hear from several Shelly
--- drivers. Every Shelly driver that hosts the device sends to its Shelly BLU by device id (SendToDevice), found
--- through the Address variable each Shelly BLU keeps. The Shelly driver that set the Shelly BLU up is also bound to it
--- (class SHELLY_BLU), which gives it its address. Every message is one parameter, body, a serialized table.
---
--- Shelly driver to Shelly BLU, each with addr = its address and host = the Shelly driver's device id:
---   BLU_ASSIGN  {} Over the binding, at a bind and in answer to REFRESH_STATE: this connection's device.
---   BLU_STATE   BluState What the Shelly last heard of the device: at each sync, when it changes, when a device with
---               readings is heard again, and in answer to BLU_REFRESH.
---   BLU_EVENT   BluEvent A button press or turn, as the Shelly reported it.
---   BLU_GONE    { reason } This Shelly no longer has the device, can't be reached, or its driver was removed. reason
---               says why it can't be reached, when its driver knows: BluProtocol.UNLICENSED for no active license.
--- Shelly BLU to Shelly driver:
---   REFRESH_STATE {} Over the binding: send BLU_ASSIGN.
---   BLU_REFUSED { addr, had, device } By device id, to the Shelly driver whose BLU_ASSIGN named addr while the Shelly
---               BLU is already `had`: it let go of the connection, and keeps had's.
--- Shelly driver to Shelly driver:
---   BLU_ADOPT   { addr } By device id, to every Shelly driver: one that has addr binds its Shelly BLU when that is
---               bound to none.
---   BLU_ADDING  { addr, host } By device id, to every other Shelly driver: host is about to add a Shelly BLU for addr.
---   BLU_ADDING_TOO { addr } Back to host, inside its send: this Shelly driver is adding one already.
---   BLU_REFRESH { addr, device, read } To every Shelly driver, by device id, after a start: each one that has the
---               device sends BLU_STATE to `device`. With read, to one whose reading may be out of date: it reads its
---               Shelly again and sends what changed.
--- Shelly BLU to every Shelly driver, and back:
---   BLU_SPREAD  { addr, device } Look for the device and add it, when the Shelly can hear it and doesn't have it.
---   BLU_SPREAD_RESULT { addr, host, hostName, result } To `device`: how that went, one of BluProtocol.SPREAD_RESULTS.
--- Shelly BLU to Shelly drivers, by device id:
---   BLU_KEY     { addr, key, keyId } The key of a device that encrypts its reports, as 32 hex digits, or no
---               key to forget it: each Shelly that has the device takes it. Sent to every Shelly driver when the key
---               is typed, and to one whose BLU_STATE says its Shelly has no key, or one that doesn't fit and isn't
---               the one held, while the Shelly BLU holds one. keyId says which typed key it is, and nothing of it.

--- @class BluState
--- @field addr string
--- @field host integer
--- @field hostName string
--- @field rssi number|nil The signal the Shelly last heard it at, in dBm.
--- @field battery number|nil Its battery, in percent.
--- @field buttons integer[] The idx of each button it reports.
--- @field readings BluReading[]
--- @field keyed boolean|nil Whether the Shelly has a key for the device; nil when it doesn't say.
--- @field unreadable boolean|nil Whether the Shelly can't read the device's reports: it has no key for them, or one
--- that doesn't fit.
--- @field heard integer|nil When the Shelly last heard the device, as the Shelly counts time, read or not.
--- @field keyCheck string|nil Whether the key the Shelly has fits the device, as its driver judges it: "waiting"
--- from when the Shelly is given a key until it says what it made of a report with it, then "fits" or "wrong"; nil
--- with no key, and from a driver that doesn't judge.
--- @field keyId string|nil The keyId of the key the Shelly last took, "" for none known; nil from a driver that
--- doesn't say.
--- @field misfit boolean|nil Whether the last report the Shelly told of failed for a key that didn't fit. With keyCheck
--- "waiting", the key given took a wrong one's place, and the Shelly says nothing if it doesn't fit either.

--- @class BluReading
--- @field obj integer Its BTHome object id.
--- @field idx integer Its index among the device's objects of that id.
--- @field value any What it reads.
--- @field at integer|nil When the Shelly last heard it, as the Shelly counts time. A Shelly tells a reading only when it
--- changes, so it may have heard the same since; nil or 0 from one whose clock isn't set.

--- @class BluEvent
--- @field addr string
--- @field host integer
--- @field hostName string
--- @field rssi number|nil
--- @field event string single_push, double_push, triple_push, long_push, long_double_push, long_triple_push,
--- rotate_left or rotate_right.
--- @field idx integer The button's idx.
--- @field packet integer|nil The packet id the Shelly's own event names; nil when it names none.

--- @class BluKey
--- @field addr string
--- @field key string|nil 32 hex digits; nil to forget the key.
--- @field keyId string|nil Which typed key it is.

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
BluProtocol.REFUSED = "BLU_REFUSED"
BluProtocol.ADOPT = "BLU_ADOPT"
BluProtocol.ADDING = "BLU_ADDING"
BluProtocol.ADDING_TOO = "BLU_ADDING_TOO"
BluProtocol.SPREAD = "BLU_SPREAD"
BluProtocol.KEY = "BLU_KEY"
--- The reason a BLU_GONE gives while the Shelly driver has no active license.
BluProtocol.UNLICENSED = "unlicensed"
--- How long a Shelly listens for BLU devices, in seconds.
BluProtocol.SCAN_SECONDS = 30
BluProtocol.SPREAD_RESULT = "BLU_SPREAD_RESULT"

--- What a Shelly driver answers BLU_SPREAD with, and what each means, as the Shelly BLU logs it.
BluProtocol.SPREAD_RESULTS = {
  added = "added it",
  has = "has it already",
  ["not heard"] = "did not hear it",
  busy = "was looking for BLU devices already; try again in a minute",
  stopped = "stopped looking before it was done",
  ["can't host"] = "can't host BLU devices",
  ["restart needed"] = "turned its Bluetooth on, which works once it restarts; restart it, then try again",
  ["bluetooth off"] = "has Bluetooth off and could not turn it on; turn it on in the Shelly app to host BLU devices",
  offline = "is not connected",
  unlicensed = "has no active license",
  failed = "could not add it",
}

--- The Shelly BLU's driver file, and the Shelly driver's, which a Shelly BLU asks after a start.
BluProtocol.FILE = "shelly_blu.c4z"
BluProtocol.HOST_FILE = "shelly.c4z"

--- The Shelly BLU's connection to the Shelly driver that set it up.
BluProtocol.CONSUMER_BINDING = 5001

--- The variable a Shelly BLU keeps its address in, which each Shelly driver reads to find it.
BluProtocol.ADDRESS_VARIABLE = "Address"

--- 2020, in seconds: a time a Shelly gives from before that is from one whose clock isn't set.
BluProtocol.CLOCK_SET_S = 1577836800

--- The readings a Shelly BLU shows, by BTHome object id. For a device it added itself, the Shelly driver has the
--- Shelly make a sensor for any of these the device lacks.
BluProtocol.READINGS = {
  [33] = "motion",
  [45] = "window",
  [2] = "temperature",
  [69] = "temperature",
  [3] = "humidity",
  [46] = "humidity",
  [5] = "illuminance",
  [63] = "rotation",
}

--- A key as each Shelly takes it, from what an installer typed.
--- @param text any
--- @return string|nil key 32 lowercase hex digits; nil for anything else, an empty value too.
function BluProtocol.keyOf(text)
  if type(text) ~= "string" then
    return nil
  end
  local key = text:gsub("%s", ""):lower()
  return #key == 32 and key:match("^%x+$") or nil
end

--- Send a message to a Shelly driver or a Shelly BLU by its device id, bound to it or not.
--- @param device integer
--- @param command string
--- @param body table
--- @param secret boolean|nil Whether the body holds a secret, such as a key, which no log is to show.
function BluProtocol.send(device, command, body, secret)
  if secret then
    SendSecretToDevice(device, command, { body = SerializeSafe(body) })
  else
    SendToDevice(device, command, { body = SerializeSafe(body) })
  end
end

--- The table a message carries, from the parameters it arrived with.
--- @param params table|nil
--- @return table|nil body
function BluProtocol.read(params)
  local body = DeserializeSafe(Select(params, "body"))
  return type(body) == "table" and body or nil
end

--- The lowest-id Shelly BLU whose address is addr, or nil.
--- @param addr string
--- @return integer|nil id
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
