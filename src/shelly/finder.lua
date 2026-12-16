--- Adding a Shelly driver for each Shelly found that the project doesn't have yet.
---
--- A device counts as in the project when a Shelly driver shows its MAC Address or, when one of the
--- two has no MAC to compare, has its IP Address: a driver whose Shelly lost its address to another
--- one still shows its own MAC. Each new driver goes in the room given, named from the device, and
--- gets the device's IP Address and this driver's update settings. Adds run one at a time, spaced so
--- Director keeps up. A Gen1 model the driver doesn't connect to yet is left out.

require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
require("lib.utils")
local deferred = require("deferred")
local log = require("lib.logging")
--#ifdef DRIVERCENTRAL
local diagnostics = require("lib.diagnostics")
--#endif
local Discovery = require("shelly.discovery")
local Gen1 = require("shelly.gen1")
local Models = require("shelly.models")

--- Between one add and the next, so Director keeps up.
local ADD_SPACING_MS = 5 * ONE_SECOND
--- How long Director gets to answer an add before the next one goes ahead: it answers within seconds, and an add it
--- never answers mustn't hold up the rest.
local ADD_TIMEOUT_MS = 30 * ONE_SECOND

--- The settings every Shelly driver keeps the same. lib.update-settings shares one only when someone changes it, so a
--- new driver is given them.
local UPDATE_SETTINGS = { "Automatic Updates", "Update Channel" }

--- @class ShellyKnown
--- @field id integer The driver's device id.
--- @field mac string|nil The MAC Address it shows, as 12 lowercase hex digits.
--- @field ip string The IP Address it is set to.

--- @class ShellyAddResult
--- @field added integer Drivers added.
--- @field failed integer Adds the controller refused or never answered.
--- @field skipped integer Devices another driver was set up for while the adds ran.
--- @field names string[] The names the added drivers got, in order.

local Finder = {}

--- Whether an add is under way.
Finder.running = false

--- @param value string
--- @return string
local function trim(value)
  return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- The Shelly drivers in the project, with the MAC and address each is set up for.
--- @param file string The Shelly driver's file, as shelly.c4z.
--- @param except integer|nil A driver to leave out.
--- @return ShellyKnown[] known One per driver.
function Finder.known(file, except)
  local known = {}
  for id, device in pairs(C4:GetDevices({ C4iNames = file }) or {}) do
    id = tointeger(id)
    if id and id ~= except and device.driverFileName == file then
      local props = GetDeviceProperties(id)
      known[#known + 1] = {
        id = id,
        mac = Discovery.macOf(props["MAC Address"]),
        -- A property with no value can come back as an empty table.
        ip = type(props["IP Address"]) == "string" and trim(props["IP Address"]) or "",
      }
    end
  end
  return known
end

--- The devices found that no Shelly driver is set up for.
--- @param found ShellyFound[] What a search found.
--- @param known ShellyKnown[] The Shelly drivers in the project.
--- @return ShellyFound[] free In the order found.
function Finder.free(found, known)
  local free = {}
  for _, device in ipairs(found) do
    local taken = false
    for _, k in ipairs(known) do
      local same = Discovery.matches(device, k.mac)
      if same == nil then
        same = k.ip ~= "" and k.ip == device.ip
      end
      taken = taken or same
    end
    if not taken then
      free[#free + 1] = device
    end
  end
  return free
end

--- The devices found that the driver connects to and no Shelly driver is set up for.
--- @param found ShellyFound[] What a search found.
--- @param known ShellyKnown[] The Shelly drivers in the project.
--- @return ShellyFound[] missing In the order found.
function Finder.missing(found, known)
  local missing = {}
  for _, device in ipairs(Finder.free(found, known)) do
    if device.gen >= 2 or Gen1.supportedId(device.id) then
      missing[#missing + 1] = device
    end
  end
  return missing
end

--- The name a new driver gets: the device's own, else its model's product name and the end of its MAC, as Shelly 2PM
--- Gen4 1A2B3C. A device found without a model goes by the end of its MAC alone.
--- @param device ShellyFound
--- @return string name
function Finder.nameFor(device)
  if not IsEmpty(device.name) then
    return device.name
  end
  local tail = (device.mac or device.id:match("%-(%x+)$") or ""):sub(-6):upper()
  -- A Gen1 device announces an app name of its own, as dimmer-l51; its host name tells the model.
  local app = device.app
  if device.gen == 1 then
    app = Gen1.appOfId(device.id)
  end
  local model = Models.name(app) or ""
  return (trim(string.format("Shelly %s %s", model, tail)):gsub("%s+", " "))
end

--- Adds one device's driver and points it at the device.
--- @param file string
--- @param room integer
--- @param device ShellyFound
--- @return Deferred<integer|nil, string> added The new driver's id; nil when the controller could not add it, and
--- rejected when it never answered.
local function add(file, room, device)
  local d, settled = deferred.new(), false
  local name = Finder.nameFor(device)
  local timer = "ShellyAdd_" .. device.key
  SetTimer(timer, ADD_TIMEOUT_MS, function()
    settled = true
    d:reject(string.format("no answer to adding %s in %d s", name, ADD_TIMEOUT_MS / 1000))
  end)
  log:info("Adding %s for the Shelly at %s in room %s", name, device.ip, room)
  local function added(deviceId, info)
    deviceId = tointeger(deviceId)
    if deviceId == 0 then
      deviceId = nil
    end
    if deviceId then
      -- Even one added after its timeout is pointed at its device, so it isn't left unset.
      SetDeviceProperties(deviceId, { ["IP Address"] = device.ip })
      for _, setting in ipairs(UPDATE_SETTINGS) do
        if Properties[setting] ~= nil then
          SendToDevice(deviceId, "SET_UPDATE_SETTING", { Name = setting, Value = Properties[setting] })
        end
      end
    end
    if settled then
      if deviceId then
        log:warn("%s was added as %s after its timeout", name, deviceId)
      end
      return
    end
    settled = true
    CancelTimer(timer)
    if not deviceId then
      log:warn("The controller could not add %s: %s", file, type(info) == "table" and info.Value or "")
    end
    d:resolve(deviceId)
  end
  --#ifdef DRIVERCENTRAL
  added = diagnostics:wrap(added, "Shelly.AddDevice")
  --#endif
  C4:AddDevice(file, room, name, added)
  return d
end

--- Adds a driver for each device given, one at a time. The project is read again before each
--- add, so a device another Shelly driver's Find and Add got to first is skipped.
--- @param file string The Shelly driver's file, as shelly.c4z.
--- @param room integer The room the new drivers go in.
--- @param devices ShellyFound[] The devices to add, as Finder.missing gives them.
--- @return Deferred<ShellyAddResult, string> result Rejected only when an add is already under way.
function Finder.add(file, room, devices)
  if Finder.running then
    return reject("Shellys are already being added")
  end
  Finder.running = true
  --- @type ShellyAddResult
  local result = { added = 0, failed = 0, skipped = 0, names = {} }
  local done = deferred.new()
  local i = 0
  local function nextOne()
    i = i + 1
    local device = devices[i]
    if not device then
      Finder.running = false
      done:resolve(result)
      return
    end
    if #Finder.missing({ device }, Finder.known(file)) == 0 then
      log:info("The Shelly at %s has a driver now; skipping it", device.ip)
      result.skipped = result.skipped + 1
      nextOne()
      return
    end
    add(file, room, device)
      :next(function(id)
        if id then
          result.added = result.added + 1
          result.names[#result.names + 1] = Finder.nameFor(device)
        else
          result.failed = result.failed + 1
        end
      end, function(err)
        log:warn("Adding a Shelly driver failed: %s", tostring(err))
        result.failed = result.failed + 1
      end)
      :next(function()
        if devices[i + 1] then
          return delay(ADD_SPACING_MS):next(nextOne)
        end
        nextOne()
      end)
  end
  nextOne()
  return done
end

return Finder
