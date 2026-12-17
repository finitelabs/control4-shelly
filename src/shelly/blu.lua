--- The BLU (Bluetooth) devices a Shelly hosts through its BTHome components. Each one is shown by a Shelly BLU
--- companion of its own, keyed by its Bluetooth address, which every Shelly that hosts the device reports to
--- (shelly.blu_protocol). This driver gives each of its BLU devices a connection (class SHELLY_BLU), and a Shelly BLU
--- on it when no Shelly BLU in the project has the device's address yet; it sends what the Shelly hears of each device
--- to the Shelly BLU that has its address, whichever Shelly driver set that one up.
---
--- Adding a device: scan() has the Shelly listen for BLU devices, and add() adds a found one. A device that encrypts
--- its reports is added like any other, and the Shelly can't read it until it has the device's key. The device's
--- Shelly BLU holds that key and gives it to each Shelly that has the device (key()); the driver can't read it from
--- the device.

local log = require("lib.logging")
local bindings = require("lib.bindings")
local persist = require("lib.persist")
local deferred = require("deferred")
local Protocol = require("shelly.blu_protocol")
local RpcClient = require("shelly.rpc")
local Thermostats = require("shelly.thermostats")

require("drivers-common-public.global.lib")
require("lib.utils")

--- @class ShellyBluKeyWait The report a wait for a key's verdict starts from.
--- @field heard integer|nil When the Shelly had last heard the device, as the Shelly counts time.
--- @field packet integer|nil That report's packet id.
--- @field unreadable boolean Whether the Shelly couldn't read it.
--- @field misfit boolean Whether that was for a key that didn't fit.

--- @class BluHosted
--- @field key string Its component key, bthomedevice:N.
--- @field id integer N.
--- @field addr string Its Bluetooth address, lowercase.
--- @field name string Its name: the device's own, or BLU n.
--- @field rssi number|nil
--- @field battery number|nil
--- @field packet integer|nil The packet id the Shelly last reported for it.
--- @field buttons table<integer, boolean> The idx of each button it reports.
--- @field readings table<string, BluReading> By bthomesensor key.
--- @field bindingId integer|nil Its SHELLY_BLU connection.
--- @field keyed boolean|nil Whether the Shelly has a key for it; nil when the Shelly doesn't say.
--- @field unreadable boolean Whether the Shelly can't read its reports, for want of a key that fits.
--- @field misfit boolean|nil Whether the Shelly says that is for a key that doesn't fit.
--- @field heard integer|nil When the Shelly last heard it, as the Shelly counts time.
--- @field keyCheck string|nil Whether the key the Shelly has fits: "waiting" from when it is given one until it says
--- what it made of a report with it, "fits", "wrong"; nil with no key.
--- @field keyBase ShellyBluKeyWait|nil The report the Shelly had just before it was given the key it is waited on for;
--- nil until the Shelly has said.
--- @field keyAsk integer|nil Counts the keys given, so an answer to an earlier one is told from the latest.
--- @field keyGiving string|nil The keyId of the key the Shelly is being given, until it answers.
--- @field reading boolean|nil Whether its status is being read whole.
--- @field readAgain boolean|nil Whether a report came while it was, so it is read once more.
--- @field replacing boolean|nil Whether the status read whole is taking the place of the one held.

--- @class BluDiscovered A BLU device a scan heard, as the Shelly tells it.
--- @field addr string Its Bluetooth address.
--- @field local_name string|nil The name it advertises.
--- @field encrypted boolean|nil Whether its reports are encrypted.
--- @field rssi number|nil Its signal as the Shelly heard it.

--- @class BluFound
--- @field addr string Its Bluetooth address.
--- @field name string|nil The name it advertises.
--- @field encrypted boolean Whether its reports are encrypted, so it needs its key.
--- @field rssi number|nil Its signal as the Shelly heard it.

--- @class ShellyBluNeed : CompanionNeed
--- @field addr string The device's Bluetooth address.

--- @class ShellyBlu
--- @field call fun(method: string, params: table|nil): Deferred Calls a method on the Shelly.
--- @field replace fun(key: string, status: table)|nil Takes a component's status read whole, in place of the one held.
--- @field connected (fun(): boolean)|nil Whether the Shelly can be reached now; taken as reachable when nil.
--- @field host integer This driver's device id.
--- @field devices table<string, BluHosted> By component key.
--- @field found BluFound[] What the last scan found that the Shelly doesn't have yet.
--- @field waits table<string, ShellyBluKeyWait> By device address, what each wait on a key given started from; kept.
--- @field keyIds table<string, string> By device address, the keyId of the key the Shelly last took; kept.
--- @field scanning boolean Whether a scan runs.
--- @field onFound (fun(found: BluFound[], aborted: boolean))|nil Told what the scan found, once it ends.
--- @field scanId integer|nil Which scan was asked for last.
--- @field links integer|nil How many BTHomeControl links the Shelly had at the last sync.
--- @field refusals table<string, boolean> Each Shelly BLU that refused a device's connection, as "addr>id".
--- @field claims table<string, number> By device address, until when this driver counts as adding its Shelly BLU, by
--- C4:GetTime().
--- @field adding table<string, boolean> Each reading the Shelly is making a sensor for, or refused one, as
--- "addr/obj:idx", until the Shelly lists the sensor or no longer has the device; a refused one isn't asked for again
--- before that or a restart of the driver.
--- @field added table<string, boolean> The addresses of the devices this driver added.
--- @field busyUntil number|nil When the Shelly's last scan ends, by C4:GetTime(); it can't be cut short.
--- @field cantHost boolean|nil Whether the Shelly said, at the last scan, that it has no BLU gateway.
--- @field bluetoothOff boolean|nil Whether the Shelly's config, at the last sync, had its Bluetooth off.
--- @field observerOff boolean|nil Whether the Shelly's config, at the last sync, had its Bluetooth observer off.
--- @field turnedBluetoothOn boolean|nil Whether this driver turned the Shelly's Bluetooth on since it started.
--- @field bluetoothFailed boolean|nil Whether the last scan failed because the Shelly's Bluetooth wouldn't turn on.
--- @field restartNeeded boolean|nil Whether the last scan failed because the Bluetooth it turned on waits for a restart.
local Blu = {}
Blu.__index = Blu

Blu.NAMESPACE = "blu"

--- How long a scan listens, in seconds, and how long past that the driver waits for the Shelly to say it's done.
Blu.SCAN_SECONDS = Protocol.SCAN_SECONDS
local SCAN_GRACE_MS = 5 * ONE_SECOND
local SCAN_TIMER = "ShellyBluScan"

--- How long a driver counts as adding a device's Shelly BLU once it starts: an add's usual answer time, and some time
--- for the new Shelly BLU to show its address. An add can answer after that, so a driver whose own connection for the
--- device is bound counts as adding it too, until that Shelly BLU shows its address.
local CLAIM_MS = 35 * ONE_SECOND

--- The addresses of the devices this driver added to the Shelly, the only ones it makes sensors for.
local ADDED_PERSIST_KEY = "ShellyBluAdded"
--- Where the waits on keys given are kept, by device address, so a restart of the driver doesn't end them.
local WAITS_PERSIST_KEY = "ShellyBluKeyWaits"
--- Where which key each device's Shelly last took is kept, by device address: its keyId, never the key.
local KEY_IDS_PERSIST_KEY = "ShellyBluKeyIds"

--- The error a Shelly gives for a method it doesn't have.
local NO_HANDLER = 404

--- The errors that are no refusal by the Shelly, so the call is worth making again: the connection dropped, the login
--- or too many calls stopped it, it ran out of time, or the Shelly couldn't just then.
local NOT_REFUSED = { [-1] = true, [401] = true, [429] = true, [-104] = true, [-114] = true }

--- What a Shelly says to a Bluetooth call while its Bluetooth is off.
local BLUETOOTH_STOPPED = "Bluetooth is stopped"

--- What a Shelly's status lists among a device's errors while it can't read its reports: with no key for them, and
--- with one that doesn't fit.
local KEY_ERRORS = { key_missing_or_bad = true, decrypt_failed = true }

--- The one of them that says the Shelly has a key and it doesn't fit. A Shelly paired with the device says it has no
--- key even after it is given one, so this error is what tells a wrong key there.
local WRONG_KEY = "decrypt_failed"

--- The button reading, which an older Shelly gave a sensor for, and the battery's, which the device reports itself.
local BUTTON_OBJECT = 58
local BATTERY_OBJECT = 1

local EVENTS = {
  single_push = true,
  double_push = true,
  triple_push = true,
  long_push = true,
  long_double_push = true,
  long_triple_push = true,
  rotate_left = true,
  rotate_right = true,
}

--- @param key any
--- @param kind string bthomedevice or bthomesensor.
--- @return integer|nil id
local function idOf(key, kind)
  return type(key) == "string" and tointeger(key:match("^" .. kind .. ":(%d+)$")) or nil
end

--- @param name any
--- @return string|nil
local function ownName(name)
  return type(name) == "string" and name:match("%S") and name or nil
end

--- @param addr any
--- @return string|nil
local function addrOf(addr)
  return type(addr) == "string" and addr ~= "" and addr:lower() or nil
end

--- Whether the key a Shelly has fits, going by what it says now of the device.
--- @param keyed boolean|nil
--- @param unreadable boolean
--- @param misfit boolean|nil Whether it says the key it has doesn't fit.
--- @return string|nil check "wrong", "fits", or nil with no key.
local function keyCheckOf(keyed, unreadable, misfit)
  if misfit then
    return "wrong"
  elseif keyed ~= true then
    return nil
  end
  return unreadable and "wrong" or "fits"
end

--- Whether a status lists that the Shelly can't read the device's reports, and that it is for a key that doesn't fit.
--- @param status table|nil The bthomedevice component's status.
--- @return boolean unreadable
--- @return boolean misfit
local function unreadableIn(status)
  local errors = Select(status, "errors")
  local unreadable, misfit = false, false
  for _, each in ipairs(type(errors) == "table" and errors or {}) do
    unreadable = unreadable or KEY_ERRORS[each] == true
    misfit = misfit or each == WRONG_KEY
  end
  return unreadable, misfit
end

--- Whether a status is of a report after the one a key's wait started from: heard later, or heard in the same
--- second with another packet or read differently, or not read for another reason.
--- @param base ShellyBluKeyWait
--- @param heard integer|nil
--- @param packet integer|nil
--- @param unreadable boolean
--- @param misfit boolean
--- @return boolean
local function newerThan(base, heard, packet, unreadable, misfit)
  local was, now = base.heard or 0, heard or 0
  if now ~= was then
    return now > was
  end
  return packet ~= base.packet or unreadable ~= base.unreadable or (misfit and not base.misfit)
end

--- Whether a device's status is from before the one held, by when the Shelly heard the device. One from a Shelly that
--- restarted and doesn't know the time yet isn't.
--- @param device BluHosted
--- @param heard integer|nil
--- @return boolean
local function isOlder(device, heard)
  return heard ~= nil and device.heard ~= nil and heard >= Protocol.CLOCK_SET_S and heard < device.heard
end

--- Take from a device's status whether the Shelly has its key, whether it can read it, when it last heard it, and
--- so whether the key fits. A Shelly given a key says nothing of it until the device's next report, and nothing of
--- later reports it can't read; what it tells of a device also comes some seconds after its status has it. So a
--- key given is waited on until a status shows a report after the one the Shelly had when it was given the key,
--- and otherwise the verdict follows the Shelly. A status older than the one held is one told late, and is left.
--- @param device BluHosted
--- @param status table|nil The bthomedevice component's status.
--- @param whole boolean|nil Whether it was read with the rest of the Shelly, which is then taken as it is.
--- @return boolean changed Whether any of them did, or the Shelly heard a device again that it can't read.
local function takeKeyState(device, status, whole)
  local heard = tointeger(Select(status, "last_updated_ts"))
  if not whole and isOlder(device, heard) then
    return false
  end
  local keyed = nil
  if type(Select(status, "key")) == "boolean" then
    keyed = status.key
  end
  local unreadable, misfit = unreadableIn(status)
  local check = device.keyCheck
  if check ~= "waiting" then
    check = keyCheckOf(keyed, unreadable, misfit)
  elseif
    device.keyBase and newerThan(device.keyBase, heard, tointeger(Select(status, "packet_id")), unreadable, misfit)
  then
    if unreadable and keyed == false then
      -- With no key and no word of one that doesn't fit, the Shelly lost the one it was given.
      check = keyCheckOf(keyed, unreadable, misfit)
    else
      check = unreadable and "wrong" or "fits"
    end
  end
  local changed = keyed ~= device.keyed or unreadable ~= (device.unreadable == true) or check ~= device.keyCheck
  changed = changed or (unreadable and heard ~= device.heard) or misfit ~= (device.misfit == true)
  device.keyed, device.unreadable, device.heard, device.keyCheck = keyed, unreadable, heard, check
  device.misfit = misfit
  if check ~= "waiting" then
    device.keyBase = nil
  end
  return changed
end

--- Take the signal and battery from a device's whole status. A Shelly that restarted has neither until it hears the
--- device again, and one kept from before would be told with no time, as a new one.
--- @param device BluHosted
--- @param status table|nil The bthomedevice component's status.
--- @return boolean changed Whether the Shelly now has another of either.
local function takeLevels(device, status)
  local rssi, battery = tofinite(tonumber(Select(status, "rssi"))), tofinite(tonumber(Select(status, "battery")))
  local changed = (rssi ~= nil and rssi ~= device.rssi) or (battery ~= nil and battery ~= device.battery)
  device.rssi, device.battery = rssi, battery
  return changed
end

--- Create it with what was kept from before a restart: which devices this driver added, and where each one's key
--- stands. restore() brings back the connections, and a sync the devices.
--- @param call fun(method: string, params: table|nil): Deferred
--- @param host integer|nil This driver's device id; C4:GetDeviceID() when nil.
--- @param replace fun(key: string, status: table)|nil Takes a component's status read whole, in place of the one held.
--- @param connected (fun(): boolean)|nil Whether the Shelly can be reached now.
--- @return ShellyBlu blu
function Blu:new(call, host, replace, connected)
  local instance = setmetatable({}, self)
  instance.call = call
  instance.replace = replace
  instance.connected = connected
  instance.host = host or tointeger(C4:GetDeviceID())
  instance.devices = {}
  instance.found = {}
  instance.scanning = false
  instance.links = nil
  instance.refusals = {}
  instance.claims = {}
  instance.adding = {}
  local added = persist:get(ADDED_PERSIST_KEY)
  instance.added = type(added) == "table" and added or {}
  local waits = persist:get(WAITS_PERSIST_KEY)
  instance.waits = type(waits) == "table" and waits or {}
  local keyIds = persist:get(KEY_IDS_PERSIST_KEY)
  instance.keyIds = type(keyIds) == "table" and keyIds or {}
  instance.busyUntil = nil
  return instance
end

-- Reporting ----------------------------------------------------------------------------------------------------------

--- The Shelly BLU a device is reported to: the one that has its address, else the one on its connection, which has
--- it once told.
--- @param device BluHosted
--- @return integer|nil id
function Blu:target(device)
  local id = Protocol.find(device.addr)
  if id then
    return id
  end
  if device.bindingId then
    for consumer in pairs(C4:GetBoundConsumerDevices(self.host, device.bindingId) or {}) do
      return tointeger(consumer)
    end
  end
  return nil
end

--- @param device BluHosted
--- @param command string
--- @param body table
--- @param to integer|nil The Shelly BLU, when known already.
function Blu:_send(device, command, body, to)
  to = to or self:target(device)
  if not to then
    log:debug("%s has no Shelly BLU yet; not telling it %s", device.name, command)
    return
  end
  body.addr = device.addr
  body.host = self.host
  body.hostName = C4:GetDeviceDisplayName(self.host) or "Shelly"
  Protocol.send(to, command, body)
end

--- Tell a device's Shelly BLU what the Shelly says of it, or that this Shelly no longer reports it while the Shelly
--- can't be reached.
--- @param device BluHosted
--- @param to integer|nil
function Blu:_tell(device, to)
  if self.connected and not self.connected() then
    self:_send(device, Protocol.GONE, {}, to)
    return
  end
  local buttons, readings = {}, {}
  for idx in pairs(device.buttons) do
    buttons[#buttons + 1] = idx
  end
  table.sort(buttons)
  for _, reading in pairs(device.readings) do
    readings[#readings + 1] = reading
  end
  self:_send(device, Protocol.STATE, {
    rssi = device.rssi,
    battery = device.battery,
    buttons = buttons,
    readings = readings,
    keyed = device.keyed,
    unreadable = device.unreadable == true,
    heard = device.heard,
    keyCheck = device.keyCheck,
    misfit = device.misfit == true,
    -- The one being given counts already: its verdict can come before the Shelly's answer.
    keyId = device.keyGiving or self.keyIds[device.addr] or "",
  }, to)
end

--- A Shelly BLU asked after a start: tell it the device, when this Shelly has it.
--- @param body table|nil
function Blu:ask(body)
  local addr, to = addrOf(Select(body, "addr")), tointeger(Select(body, "device"))
  for _, device in pairs(self.devices) do
    if device.addr == addr and to then
      self:_tell(device, to)
    end
  end
end

--- Tell each device's Shelly BLU this Shelly no longer reports it: it can't be reached, or its driver is going.
function Blu:lost()
  for _, device in pairs(self.devices) do
    self:_send(device, Protocol.GONE, {})
  end
end

--- @param device BluHosted
function Blu:_connect(device)
  local binding =
    bindings:getOrAddDynamicBinding(Blu.NAMESPACE, device.addr, "CONTROL", true, device.name, Protocol.CLASS)
  if not binding then
    log:warn("%s: could not add its connection", device.name)
    return
  end
  device.bindingId = binding.bindingId
  RFP[binding.bindingId] = function(idBinding, command)
    if command ~= Protocol.REFRESH then
      return
    end
    SendToProxy(idBinding, Protocol.ASSIGN, {
      body = SerializeSafe({ addr = device.addr, host = self.host, name = device.name }),
    }, "NOTIFY")
    -- One brought back from before a restart is told once the Shelly is read.
    if self.devices[device.key or ""] == device then
      self:_tell(device)
    end
  end
end

--- Bind a device's Shelly BLU that its Shelly driver let go of, so it has one again.
--- @param device BluHosted
function Blu:_adopt(device)
  local id = device.bindingId and Protocol.find(device.addr)
  if not id or tointeger(C4:GetBoundProviderDevice(id, Protocol.CONSUMER_BINDING)) ~= 0 then
    return
  end
  if next(C4:GetBoundConsumerDevices(self.host, device.bindingId) or {}) ~= nil then
    return
  end
  log:info("%s's Shelly BLU (%s) is bound to no Shelly driver; binding it to this one", device.name, id)
  Bind(self.host, device.bindingId, id, Protocol.CONSUMER_BINDING, Protocol.CLASS)
end

--- Another Shelly driver let a device's connection go to a new device: bind the Shelly BLU it had here, when this
--- Shelly has the device, so no setup takes that one for another device.
--- @param body table|nil
function Blu:adopt(body)
  local addr = addrOf(Select(body, "addr"))
  for _, device in pairs(self.devices) do
    if device.addr == addr then
      self:_adopt(device)
    end
  end
end

--- A Shelly BLU this driver bound to a device's connection is another device's already, and let go of it. Every Shelly
--- driver that has that one's device is asked to bind it, so the next setup adds the device a Shelly BLU of its own.
--- @param body table|nil
--- @return string|nil again The address of the device to set up again; nil the second time the same Shelly BLU refuses
--- the same device.
function Blu:refused(body)
  local addr, had, id = addrOf(Select(body, "addr")), addrOf(Select(body, "had")), tointeger(Select(body, "device"))
  if not addr or not had or not id then
    return nil
  end
  for host in pairs(C4:GetDevicesByC4iName(Protocol.HOST_FILE) or {}) do
    Protocol.send(tointeger(host), Protocol.ADOPT, { addr = had })
  end
  local key = addr .. ">" .. id
  if self.refusals[key] then
    log:print(
      "BLU device %s can't get a Shelly BLU of its own while Shelly BLU %s, which is BLU device %s, is bound to no"
        .. " Shelly driver: remove that one if %s is gone, then run Set Up Connected Devices",
      addr,
      id,
      had,
      had
    )
    return nil
  end
  self.refusals[key] = true
  log:info("Shelly BLU %s is BLU device %s, not %s; setting up %s again", id, had, addr, addr)
  return addr
end

--- Keep what a device's wait on a key started from while the wait is open, and drop it once it isn't. Without it a
--- driver restarted before the device's next report would take the error from before a key that fits for the
--- key's.
--- @param device BluHosted
function Blu:_keepWait(device)
  local base = device.keyCheck == "waiting" and device.keyBase or nil
  if self.waits[device.addr] ~= base then
    self.waits[device.addr] = base
    persist:set(WAITS_PERSIST_KEY, self.waits)
  end
end

--- Take what a device's status says of its key (takeKeyState), and keep or drop its wait to match.
--- @param device BluHosted
--- @param status table|nil
--- @param whole boolean|nil
--- @return boolean changed
function Blu:_keyState(device, status, whole)
  local changed = takeKeyState(device, status, whole)
  self:_keepWait(device)
  return changed
end

--- Read a device's status whole, and tell its Shelly BLU when what it says of the device's key changed. A report
--- from the Shelly lists only what changed, and an error that went isn't listed, so a device the Shelly couldn't read
--- is read this way.
--- @param device BluHosted
function Blu:_readStatus(device)
  if device.reading then
    -- What is being read may be from before this report.
    device.readAgain = true
    return
  end
  device.reading = true
  local function done()
    device.reading = nil
    if device.readAgain then
      device.readAgain = nil
      if self.devices[device.key] == device then
        self:_readStatus(device)
      end
    end
    return nil
  end
  self.call("BTHomeDevice.GetStatus", { id = device.id }):next(function(status)
    if self.devices[device.key] ~= device or type(status) ~= "table" then
      return done()
    end
    if isOlder(device, tointeger(status.last_updated_ts)) then
      -- What is held then stays, in the status held too.
      return done()
    end
    local couldnt = device.unreadable
    local changed = self:_keyState(device, status)
    if takeLevels(device, status) or changed then
      self:_tell(device)
    end
    if couldnt and not device.unreadable then
      -- What it reports shows only now that the Shelly reads it.
      self:_knownObjects(device)
    end
    if self.replace then
      -- Marked, so the change this makes isn't taken for a report to read again for.
      device.replacing = true
      self.replace(device.key, status)
      device.replacing = nil
    end
    return done()
  end, function(err)
    log:debug("Could not read %s again: %s", device.name, tostring(Select(err, "message") or err))
    return done()
  end)
end

--- Read a device waited on for its key when a press or a reading of it comes. The Shelly could read that report, but
--- may not say it heard the device again for most of a minute.
--- @param device BluHosted
function Blu:_heardWaiting(device)
  if device.keyCheck == "waiting" then
    self:_readStatus(device)
  end
end

--- Have the Shelly take a device's key, or forget it, then read the device's status again.
--- @param device BluHosted
--- @param key string|nil
--- @param ask integer|nil The count of the key given, for one waited on.
--- @param keyId string|nil Which key it is.
function Blu:_setKey(device, key, ask, keyId)
  local config = { key = key or RpcClient.NULL }
  device.keyGiving = key and keyId or nil
  local function answered()
    if ask == nil or ask == device.keyAsk then
      device.keyGiving = nil
    end
  end
  self.call("BTHomeDevice.SetConfig", { id = device.id, config = config }):next(function()
    answered()
    self.keyIds[device.addr] = key and keyId or nil
    persist:set(KEY_IDS_PERSIST_KEY, self.keyIds)
    log:info("%s: the Shelly %s", device.name, key and "took its key" or "forgot its key")
    if self.devices[device.key] == device then
      self:_readStatus(device)
    end
    return nil
  end, function(err)
    answered()
    log:warn(
      "%s: the Shelly could not %s: %s",
      device.name,
      key and "take its key" or "forget its key",
      tostring(Select(err, "message") or err)
    )
    if self.devices[device.key] == device and (ask == nil or ask == device.keyAsk) then
      -- No key was taken, so there is none to wait on: back to what the Shelly says of the one it has.
      local check = keyCheckOf(device.keyed, device.unreadable == true, device.misfit)
      device.keyBase = nil
      if check ~= device.keyCheck then
        device.keyCheck = check
        self:_tell(device)
      end
      self:_keepWait(device)
    end
    return nil
  end)
end

--- A Shelly BLU gave its device's key, or took it back: have the Shelly take it, when it has the device. Whether a
--- key fits is waited on from here, which its Shelly BLU is told at once. What the wait starts from is read from
--- the Shelly just before it is given the key, since what the Shelly told last of the device may be seconds old;
--- when it can't be read, what is held serves.
--- @param body BluKey|nil
--- @return boolean has Whether this Shelly has the device.
function Blu:key(body)
  local addr, given = addrOf(Select(body, "addr")), Select(body, "key")
  local key = Protocol.keyOf(given)
  if given ~= nil and not key then
    -- Not a key a Shelly takes, and not a request to forget one.
    return false
  end
  for _, device in pairs(self.devices) do
    if device.addr == addr then
      local was = device.keyCheck
      device.keyAsk = (device.keyAsk or 0) + 1
      device.keyCheck, device.keyBase = key and "waiting" or nil, nil
      self:_keepWait(device)
      if device.keyCheck ~= was then
        self:_tell(device)
      end
      if not key then
        self:_setKey(device, nil)
        return true
      end
      local ask = device.keyAsk
      local function give(base)
        if self.devices[device.key] == device and device.keyAsk == ask then
          device.keyBase = base
          self:_keepWait(device)
          self:_setKey(device, key, ask, type(body.keyId) == "string" and body.keyId or nil)
        end
        return nil
      end
      self.call("BTHomeDevice.GetStatus", { id = device.id }):next(function(status)
        local unreadable, misfit = unreadableIn(status)
        return give({
          heard = tointeger(Select(status, "last_updated_ts")),
          packet = tointeger(Select(status, "packet_id")),
          unreadable = unreadable,
          misfit = misfit,
        })
      end, function()
        return give({
          heard = device.heard,
          packet = device.packet,
          unreadable = device.unreadable == true,
          misfit = device.misfit == true,
        })
      end)
      return true
    end
  end
  return false
end

-- Sync ---------------------------------------------------------------------------------------------------------------

--- Add a button for each button reading a device has reported, as the Shelly lists them. For a device this driver
--- added, also have the Shelly make a sensor for each reading a Shelly BLU shows that it has none for: it reports a
--- reading only through a sensor, which older firmware doesn't make on its own, and the Shelly app makes only for a
--- device it adds.
--- @param device BluHosted
function Blu:_knownObjects(device)
  self.call("BTHomeDevice.GetKnownObjects", { id = device.id }):next(function(result)
    if self.devices[device.key] ~= device then
      return nil
    end
    local added = false
    for _, object in ipairs(Select(result, "objects") or {}) do
      local obj, idx = tointeger(object.obj_id), tointeger(object.idx)
      if obj == BUTTON_OBJECT and idx and not device.buttons[idx] then
        device.buttons[idx] = true
        added = true
      elseif obj and idx and Protocol.READINGS[obj] and self.added[device.addr] then
        if type(object.component) == "string" then
          self.adding[device.addr .. "/" .. obj .. ":" .. idx] = nil
        else
          self:_addSensor(device, obj, idx)
        end
      end
    end
    if added then
      self:_tell(device)
    end
    return nil
  end, function(err)
    log:debug("Could not list what %s reports: %s", device.name, tostring(err and err.message))
    return nil
  end)
end

--- Have the Shelly make a sensor for one of a device's readings. The Shelly then says a component was added, and the
--- next read of its components brings the sensor in.
--- @param device BluHosted
--- @param obj integer
--- @param idx integer
function Blu:_addSensor(device, obj, idx)
  local key = device.addr .. "/" .. obj .. ":" .. idx
  if self.adding[key] then
    return
  end
  self.adding[key] = true
  self.call("BTHome.AddSensor", { config = { addr = device.addr, obj_id = obj, idx = idx } }):next(function(result)
    log:info("Added %s's %s reading as %s", device.name, Protocol.READINGS[obj], tostring(Select(result, "key")))
    return nil
  end, function(err)
    log:warn(
      "The Shelly could not add %s's %s reading: %s",
      device.name,
      Protocol.READINGS[obj],
      tostring(Select(err, "message") or err)
    )
    local code = Select(err, "code")
    -- One with no code never left the driver.
    if code == nil or NOT_REFUSED[code] then
      self.adding[key] = nil
    end
    return nil
  end)
end

--- Bring back each device's connection from before a restart, so a bound Shelly BLU stays bound.
function Blu:restore()
  for addr, binding in pairs(bindings:getDynamicBindings(Blu.NAMESPACE)) do
    self:_connect({ addr = addr, name = binding.displayName or addr, buttons = {}, readings = {} })
  end
end

--- Match the BLU devices and their readings to the Shelly's BTHome components, and tell each one's Shelly BLU.
--- @param config table<string, table> Shelly.GetConfig's result.
--- @param status table<string, table> The device's status by component key.
--- @return string[]|nil gone The addresses of the devices whose connection went, taking its Composer binding with it;
--- nil when none did.
function Blu:sync(config, status)
  config = type(config) == "table" and config or {}
  status = type(status) == "table" and status or {}
  -- The config read before the driver turned Bluetooth on still says off; a Shelly turned off since says so on a call.
  if Select(config, "ble", "enable") == true then
    self.turnedBluetoothOn = nil
  end
  self.bluetoothOff = Select(config, "ble", "enable") == false and not self.turnedBluetoothOn
  self.observerOff = Select(config, "ble", "observer", "enable") == false and not self.turnedBluetoothOn

  local byAddr, links = {}, 0
  local was = self.devices
  local trvs = Thermostats.trvDevices(config)
  self.devices = {}
  for key, cfg in pairs(config) do
    local id, addr = idOf(key, "bthomedevice"), addrOf(Select(cfg, "addr"))
    -- A BLU TRV is a Shelly Thermostat, not a Shelly BLU.
    if id and addr and not trvs[key] then
      local device = was[key]
      if not device or device.addr ~= addr then
        device = { key = key, id = id, addr = addr, buttons = {}, readings = {} }
      end
      device.name = ownName(Select(cfg, "name")) or ("BLU " .. (id - 199))
      device.readings = {}
      self.devices[key] = device
      byAddr[addr] = device
    elseif type(key) == "string" and key:match("^bthomecontrol:%d+$") then
      links = links + 1
    end
  end
  for key, sensor in pairs(config) do
    local device = idOf(key, "bthomesensor") and byAddr[addrOf(Select(sensor, "addr")) or ""]
    local obj, idx = tointeger(Select(sensor, "obj_id")), tointeger(Select(sensor, "idx")) or 0
    if device and obj == BUTTON_OBJECT then
      device.buttons[idx] = true
    elseif device and obj and obj ~= BATTERY_OBJECT then
      device.readings[key] = {
        obj = obj,
        idx = idx,
        value = Select(status, key, "value"),
        at = tointeger(Select(status, key, "last_updated_ts")),
      }
    end
  end

  for key, device in pairs(was) do
    if self.devices[key] ~= device then
      log:info("%s is gone from this Shelly", device.name)
      self:_send(device, Protocol.GONE, {})
    end
  end
  local waiting = false
  for addr in pairs(self.waits) do
    if not byAddr[addr] then
      self.waits[addr], waiting = nil, true
    end
  end
  if waiting then
    persist:set(WAITS_PERSIST_KEY, self.waits)
  end
  local forgot = false
  for addr in pairs(self.keyIds) do
    if not byAddr[addr] then
      self.keyIds[addr], forgot = nil, true
    end
  end
  if forgot then
    persist:set(KEY_IDS_PERSIST_KEY, self.keyIds)
  end
  for key in pairs(self.adding) do
    if not byAddr[key:match("^[^/]+")] then
      self.adding[key] = nil
    end
  end
  local gone
  for addr in pairs(bindings:getDynamicBindings(Blu.NAMESPACE)) do
    if not byAddr[addr] then
      -- Its id stays its own: the next device given it would be given this one's Shelly BLU too.
      bindings:retireBinding(Blu.NAMESPACE, addr)
      gone = gone or {}
      gone[#gone + 1] = addr
    end
  end
  if gone then
    table.sort(gone)
  end

  for key, device in pairs(self.devices) do
    local s = status[key]
    takeLevels(device, s)
    device.packet = tointeger(Select(s, "packet_id"))
    local unreadable, misfit = unreadableIn(s)
    local lost = Select(s, "key") == false and unreadable and not misfit
    if device.keyCheck == nil and self.waits[device.addr] and not lost then
      -- A wait a restart of the driver cut short: what the Shelly says now is judged as it would have been.
      device.keyCheck, device.keyBase = "waiting", self.waits[device.addr]
    end
    self:_keyState(device, s, true)
    self:_connect(device)
    self:_adopt(device)
    self:_tell(device)
    self:_knownObjects(device)
  end
  for i = #self.found, 1, -1 do
    if byAddr[self.found[i].addr] then
      table.remove(self.found, i)
    end
  end

  if links ~= self.links then
    if links > 0 then
      log:print(
        "This Shelly has %d BTHomeControl link(s) from BLU buttons straight to its outputs. The Shelly acts on them"
          .. " itself; the driver leaves them as they are, so they can work against programming on the same outputs",
        links
      )
    end
    self.links = links
  end
  return gone
end

--- Tell a device's Shelly BLU a reading or the device's signal or battery changed, or that a device with readings was
--- heard again.
--- @param key string
--- @param status table|nil The component's whole status.
function Blu:changed(key, status)
  if type(status) ~= "table" then
    return
  end
  local device = self.devices[key]
  if device then
    device.packet = tointeger(status.packet_id) or device.packet
    if device.unreadable then
      if not device.replacing then
        self:_readStatus(device)
      end
      return
    end
    local was = device.heard
    local changed = self:_keyState(device, status)
    -- A Shelly says nothing of a reading it heard again unchanged, only that it heard the device.
    changed = changed or (device.heard ~= was and next(device.readings) ~= nil)
    if takeLevels(device, status) or changed then
      self:_tell(device)
    end
    return
  end
  for _, each in pairs(self.devices) do
    local reading = each.readings[key]
    if reading then
      local at = tointeger(status.last_updated_ts)
      -- The same value heard later is told too: it can be news to a Shelly BLU that another Shelly told otherwise.
      if status.value ~= nil and (status.value ~= reading.value or at ~= reading.at) then
        reading.value, reading.at = status.value, at
        self:_tell(each)
      end
      self:_heardWaiting(each)
      return
    end
  end
end

--- Act on an event the Shelly sent, when it is a BLU device's or the scan's.
--- @param event ShellyNotifyEvent
--- @return boolean handled
function Blu:event(event)
  if type(event) ~= "table" then
    return false
  end
  if event.component == "bthome" then
    if event.event == "device_discovered" then
      self:_discovered(event.device)
    elseif event.event == "discovery_done" then
      self.busyUntil = nil
      self:_scanDone()
    end
    return true
  end
  local device = self.devices[event.component or ""]
  if not device then
    return false
  end
  if event.event == "new_objects" then
    self:_knownObjects(device)
  elseif EVENTS[event.event] then
    self:_send(device, Protocol.EVENT, {
      event = event.event,
      idx = tointeger(event.idx) or 0,
      -- Never the status's: a Shelly tells a device's status seconds late, so that one can be an earlier press's.
      packet = tointeger(event.packet_id),
      rssi = device.rssi,
    })
    self:_heardWaiting(device)
  end
  return true
end

--- Every device's address, the key needs() gives it, sorted, so a setup runs again when one is added or removed.
--- @return string signature
function Blu:signature()
  local addrs = {}
  for _, device in pairs(self.devices) do
    addrs[#addrs + 1] = device.addr
  end
  table.sort(addrs)
  return table.concat(addrs, ",")
end

--- A Shelly BLU for each device that no Shelly BLU in the project has the address of, named after the device, keyed by
--- its address.
--- @return ShellyBluNeed[] needs
function Blu:needs()
  local list = {}
  for _, device in pairs(self.devices) do
    if device.bindingId and not self:target(device) then
      list[#list + 1] = device
    end
  end
  table.sort(list, function(a, b)
    return a.bindingId < b.bindingId
  end)
  local needs = {}
  for _, device in ipairs(list) do
    needs[#needs + 1] = {
      key = device.addr,
      binding = device.bindingId,
      file = Protocol.FILE,
      consumer = Protocol.CONSUMER_BINDING,
      class = Protocol.CLASS,
      name = device.name,
      addr = device.addr,
    }
  end
  return needs
end

--- The addresses of the devices that needs() leaves out, as a Shelly BLU in the project has them already or is on their
--- connection.
--- @return string[] addrs
function Blu:covered()
  local addrs = {}
  for _, device in pairs(self.devices) do
    if device.bindingId and self:target(device) then
      addrs[#addrs + 1] = device.addr
    end
  end
  table.sort(addrs)
  return addrs
end

--- Whether a device still needs a Shelly BLU now that its turn to be added came: this Shelly still has it, none in the
--- project has its address, and no other Shelly driver is adding one. C4:SendToDevice runs the other driver's handler,
--- and that one's answer, before it returns, so of two drivers the first to claim the device adds it.
--- @param need ShellyBluNeed
--- @return boolean wanted
--- @return integer|nil again When another driver is adding one, how long until it has, or gave up, in milliseconds.
function Blu:wanted(need)
  local addr, present = need.addr, false
  for _, device in pairs(self.devices) do
    present = present or device.addr == addr
  end
  if not present or Protocol.find(addr) then
    return false
  end
  self.claims[addr] = C4:GetTime() + CLAIM_MS
  for host in pairs(C4:GetDevicesByC4iName(Protocol.HOST_FILE) or {}) do
    host = tointeger(host)
    if host ~= self.host then
      Protocol.send(host, Protocol.ADDING, { addr = addr, host = self.host })
    end
    if not self.claims[addr] then
      log:print("%s is being added by another Shelly driver", need.name)
      return false, CLAIM_MS
    end
  end
  return true
end

--- Another Shelly driver is about to add a Shelly BLU for a device: tell it when this one is adding it.
--- @param body table|nil
function Blu:othersAdd(body)
  local addr, host = addrOf(Select(body, "addr")), tointeger(Select(body, "host"))
  local till = self.claims[addr or ""]
  local bound = false
  for _, device in pairs(self.devices) do
    if
      device.addr == addr
      and device.bindingId
      and next(C4:GetBoundConsumerDevices(self.host, device.bindingId) or {})
    then
      bound = true
    end
  end
  if host and (bound or (till and C4:GetTime() < till)) then
    Protocol.send(host, Protocol.ADDING_TOO, { addr = addr })
  end
end

--- The Shelly BLU file could not be put on the controller, so this driver is adding none. A device that did get one
--- stays claimed, as that Shelly BLU may not show its address yet.
function Blu:unclaim()
  for _, need in ipairs(self:needs()) do
    self.claims[need.addr] = nil
  end
end

--- Another Shelly driver is adding the Shelly BLU this one was about to.
--- @param body table|nil
function Blu:yield(body)
  self.claims[addrOf(Select(body, "addr")) or ""] = nil
end

-- Adding devices ----------------------------------------------------------------------------------------------------

--- What Composer lists for a BLU device: its name and address, then encrypted for one whose reports are.
--- @param found BluFound
--- @return string item
function Blu.itemOf(found)
  local item = string.format("%s (%s)", found.name or "BLU device", found.addr)
  if found.encrypted then
    item = item .. " encrypted"
  end
  -- Composer splits the list at commas.
  return (item:gsub(",", " "))
end

--- @param device BluDiscovered|nil
function Blu:_discovered(device)
  local addr = addrOf(Select(device, "addr"))
  if not self.scanning or not addr then
    return
  end
  -- A BLU TRV pairs with its gateway in the Shelly app, as a valve, not as a BLU device.
  if (ownName(device.local_name) or ""):match("^SBTR%-") then
    return
  end
  for _, have in pairs(self.devices) do
    if have.addr == addr then
      return
    end
  end
  for _, found in ipairs(self.found) do
    if found.addr == addr then
      return
    end
  end
  local found = {
    addr = addr,
    name = ownName(device.local_name),
    encrypted = device.encrypted == true,
    rssi = tonumber(device.rssi),
  }
  self.found[#self.found + 1] = found
  log:info("Found %s", Blu.itemOf(found))
end

--- End the scan and give onFound what it found.
--- @param aborted boolean|nil Whether it was aborted, so its finds are dropped.
function Blu:_scanDone(aborted)
  if not self.scanning then
    return
  end
  self.scanning = false
  CancelTimer(SCAN_TIMER)
  if self.onFound then
    self.onFound(self.found, aborted == true)
  end
end

--- Stop listening before the scan's time is up; onFound gets what it found, or nothing when it's dropped. The Shelly
--- itself listens on until its time is up, which no method cuts short; what it hears after this is left out.
--- @param drop boolean|nil Whether to drop what it found.
--- @return boolean stopped false when no scan runs.
function Blu:stopScan(drop)
  if not self.scanning then
    return false
  end
  if drop then
    self.found = {}
  end
  self:_scanDone(drop)
  return true
end

--- Drop what was heard on the last Shelly, as when the driver is pointed at another: a scan still running ends, and
--- the next one needn't wait for that one to be over.
function Blu:forget()
  self:stopScan(true)
  self.found = {}
  self.busyUntil = nil
end

--- Turn the Shelly's Bluetooth on, with its observer where it has one, which hosting BLU devices needs. Newer
--- firmware applies it at once; older firmware only once the Shelly restarts.
--- @return Deferred on Rejects with { bluetooth = true, restart = boolean|nil, message }, the reason as a sentence.
function Blu:_bluetoothOn()
  local config = { enable = true }
  if self.observerOff then
    config.observer = { enable = true }
  end
  local what = self.bluetoothOff and "Bluetooth" or "Bluetooth observer"
  return self.call("BLE.SetConfig", { config = config }):next(function(result)
    self.bluetoothOff = false
    self.observerOff = false
    self.turnedBluetoothOn = true
    log:print("The Shelly's %s was off; turned it on to host BLU devices", what)
    if Select(result, "restart_required") == true then
      return deferred.new():reject({
        bluetooth = true,
        restart = true,
        message = "its Bluetooth is now on but works only once the Shelly restarts; "
          .. "pick 'Restart Device', then try again",
      })
    end
    return nil
  end, function(err)
    return deferred.new():reject({
      bluetooth = true,
      message = "its Bluetooth is off and could not be turned on ("
        .. tostring(Select(err, "message") or err)
        .. "); turn it on in the Shelly app",
    })
  end)
end

--- Call a method that needs the Shelly's Bluetooth, turning it on first when it's off.
--- @param method string
--- @param params table
--- @return Deferred result
function Blu:_withBluetooth(method, params)
  local function call()
    return self.call(method, params)
  end
  if self.bluetoothOff or self.observerOff then
    return self:_bluetoothOn():next(call)
  end
  return call():next(nil, function(err)
    if not tostring(Select(err, "message") or ""):find(BLUETOOTH_STOPPED, 1, true) then
      return deferred.new():reject(err)
    end
    return self:_bluetoothOn():next(call)
  end)
end

--- Have the Shelly listen for BLU devices. onFound gets what it found once it's done, and whether it was aborted.
--- @param onFound fun(found: BluFound[], aborted: boolean)
--- @return Deferred started Resolves once the Shelly listens; rejects with the reason it can't, as a sentence.
function Blu:scan(onFound)
  if self.scanning then
    return deferred.new():reject("The Shelly is already looking for BLU devices")
  end
  -- A scan stopped early still runs on the Shelly, and its end would end the next one.
  local wait = self.busyUntil and math.ceil((self.busyUntil - C4:GetTime()) / ONE_SECOND)
  if wait and wait > 0 then
    return deferred
      .new()
      :reject(string.format("The Shelly is still finishing its last scan; scan again in %d seconds", wait))
  end
  -- The scan counts from the ask, so a stop sent before the Shelly answers still ends it.
  self.scanning = true
  self.found = {}
  self.onFound = onFound
  self.busyUntil = C4:GetTime() + Blu.SCAN_SECONDS * ONE_SECOND + SCAN_GRACE_MS
  local scanId = (self.scanId or 0) + 1
  self.scanId = scanId
  return self:_withBluetooth("BTHome.StartDeviceDiscovery", { duration = Blu.SCAN_SECONDS }):next(function()
    if self.scanning and self.scanId == scanId then
      SetTimer(SCAN_TIMER, Blu.SCAN_SECONDS * ONE_SECOND + SCAN_GRACE_MS, function()
        self:_scanDone()
      end)
    end
    return nil
  end, function(err)
    if self.scanId == scanId then
      self.scanning = false
      self.onFound = nil
      self.busyUntil = nil
    end
    self.cantHost = Select(err, "code") == NO_HANDLER
    self.bluetoothFailed = Select(err, "bluetooth") == true
    self.restartNeeded = Select(err, "restart") == true
    if self.cantHost then
      return deferred.new():reject(
        "This Shelly can't host BLU devices. A Gen2 Pro, Gen3 or Gen4 Shelly on its standard firmware can;"
          .. " a Gen2 Plus, the original BLU Gateway and a Gen4 in Zigbee mode can't"
      )
    end
    return deferred.new():reject("The Shelly can't look for BLU devices: " .. tostring(Select(err, "message") or err))
  end)
end

--- Remove a device from the Shelly. Its Shelly BLU stays in the project and shows offline once no Shelly has it.
--- @param device BluHosted
--- @return Deferred removed Rejects with the reason, as a sentence.
function Blu:remove(device)
  return self.call("BTHome.DeleteDevice", { id = device.id }):next(function()
    if self.added[device.addr] then
      self.added[device.addr] = nil
      persist:set(ADDED_PERSIST_KEY, self.added)
    end
    return nil
  end, function(err)
    return deferred
      .new()
      :reject("The Shelly could not remove " .. device.name .. ": " .. tostring(Select(err, "message") or err))
  end)
end

--- Look for a device and add it, when the Shelly hears it and doesn't have it yet. Resolves with one of
--- Protocol.SPREAD_RESULTS's keys; never rejects.
--- @param addr string
--- @return Deferred result
function Blu:spread(addr)
  addr = addrOf(addr) or ""
  for _, have in pairs(self.devices) do
    if have.addr == addr then
      return deferred.new():resolve("has")
    end
  end
  if self.scanning or (self.busyUntil and self.busyUntil > C4:GetTime()) then
    return deferred.new():resolve("busy")
  end
  local result = deferred.new()
  self
    :scan(function(found, aborted)
      if aborted then
        result:resolve("stopped")
        return
      end
      for _, each in ipairs(found) do
        if each.addr == addr then
          self:add(each):next(function()
            result:resolve("added")
          end, function(reason)
            log:print("%s", tostring(reason))
            result:resolve("failed")
          end)
          return
        end
      end
      result:resolve("not heard")
    end)
    :next(nil, function(reason)
      log:print("%s", tostring(reason))
      result:resolve(
        self.cantHost and "can't host"
          or self.restartNeeded and "restart needed"
          or self.bluetoothFailed and "bluetooth off"
          or "failed"
      )
      return nil
    end)
  return result
end

--- Add a found device to the Shelly. One that encrypts its reports is added without its key, which its Shelly BLU
--- gives once it has it.
--- @param found BluFound
--- @return Deferred added Resolves with its component key; rejects with the reason, as a sentence.
function Blu:add(found)
  local cfg = { addr = found.addr, name = found.name }
  return self:_withBluetooth("BTHome.AddDevice", { config = cfg }):next(function(result)
    self.added[found.addr] = true
    persist:set(ADDED_PERSIST_KEY, self.added)
    for i, have in ipairs(self.found) do
      if have.addr == found.addr then
        table.remove(self.found, i)
        break
      end
    end
    -- The new component's key comes back as added or as key.
    return Select(result, "added") or Select(result, "key")
  end, function(err)
    return deferred
      .new()
      :reject("The Shelly could not add " .. Blu.itemOf(found) .. ": " .. tostring(Select(err, "message") or err))
  end)
end

return Blu
