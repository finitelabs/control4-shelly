--- Shelly: one Shelly device, Gen1 to Gen4, on the local network. It shows the device's outputs, inputs, sensors and
--- meters itself, and owns the suite's companions: a Shelly Light, Shelly Shade or Shelly Thermostat binds to the
--- light, shade or valve connection this driver adds for each (shelly.light_protocol, shelly.shade_protocol,
--- shelly.thermostat_protocol), and each Shelly BLU, found by its address, is sent the reports of the BLU devices the
--- Shelly hears (shelly.blu_protocol). It keeps the companion drivers its package embeds current (lib.embedded), and in
--- the OSS build it updates every driver of the suite.

--#ifndef DRIVERCENTRAL
DRIVER_GITHUB_REPO = "finitelabs/control4-shelly"
--#endif

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local persist = require("lib.persist")
local bindings = require("lib.bindings")
local events = require("lib.events")
local values = require("lib.values")
local Battery = require("shelly.battery")
local Blu = require("shelly.blu")
local BluList = require("shelly.blu_list")
local BluProtocol = require("shelly.blu_protocol")
local Connection = require("shelly.connection")
local Discovery = require("shelly.discovery")
local Finder = require("shelly.finder")
local FloodSettings = require("shelly.flood_settings")
local Gen1 = require("shelly.gen1")
local Gen1Connection = require("shelly.gen1_connection")
local Coiot = require("shelly.coiot")
local Link = require("shelly.link")
local Setup = require("shelly.setup")
local Inputs = require("shelly.inputs")
local Lights = require("shelly.lights")
local Meters = require("shelly.meters")
local Gas = require("shelly.gas")
local Energy = require("shelly.energy")
local Outputs = require("shelly.outputs")
local Power = require("shelly.power")
local Sensors = require("shelly.sensors")
local Shades = require("shelly.shades")
local Thermostats = require("shelly.thermostats")
local System = require("shelly.system")
local Virtuals = require("shelly.virtuals")
local PropertyList = require("shelly.property_list")
local updateSettings = require("lib.update-settings")
local companions = require("lib.companions")
local embedded = require("lib.embedded")
--#ifdef DRIVERCENTRAL
local drivercentral = require("lib.drivercentral")
local deferred = require("deferred")
local supportCode = require("lib.support-code")
local diagnostics = require("lib.diagnostics")
--#endif
--#ifndef DRIVERCENTRAL
local driverFilenames = require("lib.driver-filenames")
local githubUpdater = require("lib.github-updater")
--#endif

gInitialized = false

--- Static event ids from driver.xml.
local EVENT = {
  CONNECTED = 1,
  DISCONNECTED = 2,
  FIRMWARE_UPDATE_AVAILABLE = 3,
}

--- Persist key for the MAC of the device this driver is set up for, as 12 lowercase hex digits.
local MAC_PERSIST_KEY = "ShellyMac"
--- The MAC of the device it had before an address was typed, until the one there answers.
local LAST_MAC_PERSIST_KEY = "ShellyLastMac"
--- The port the device took encrypted connections on, for a unit that accepts only those.
local TLS_PORT_PERSIST_KEY = "ShellyTlsPort"
--- The device's generation, once known: 1 for Gen1, which the driver reads over HTTP.
local GEN_PERSIST_KEY = "ShellyGen"
--- The device's dynamic components' keys and config, with its MAC, for the first sync after a restart.
local COMPONENTS_PERSIST_KEY = "ShellyComponents"
--- The signature of each kind's parts at its last full setup, so a kind whose parts differ is set up for the new ones.
local LIGHTS_SET_UP_PERSIST_KEY = "ShellyLightsSetUp"
local SHADES_SET_UP_PERSIST_KEY = "ShellyShadesSetUp"
local BLU_SET_UP_PERSIST_KEY = "ShellyBluSetUp"
local THERMOSTATS_SET_UP_PERSIST_KEY = "ShellyThermostatsSetUp"

--- The picker of found devices, and its idle item, so the same device can be picked again.
local DEVICE = "Device"
local SELECT_OPTION = PropertyList.SELECT
local REFRESH_OPTION = " --  Refresh List"
local SEARCHING_OPTION = " --  Searching..."

--- While the device cannot be reached, how often to look for it at another address: first after
--- FOLLOW_FIRST_MS, then twice as long each time, up to FOLLOW_MAX_MS.
local FOLLOW_FIRST_MS = 30 * ONE_SECOND
local FOLLOW_MAX_MS = 10 * ONE_MINUTE
local FOLLOW_TIMER = "ShellyFollow"
--- How long until a search that got no turn on the mDNS port tries again, at least and at most.
local FOLLOW_TURN_FROM_MS, FOLLOW_TURN_TO_MS = 2500, 5500
--- How many searches in a row may get no turn before they count after all, as something else may hold the port for good.
local FOLLOW_TURN_TRIES = 30

--- While a different Shelly answers at the driver's address, how often to try the address again: a search sees
--- neither every Shelly nor where a host name leads, so it can't always tell when the driver's own is back there.
local WRONG_DEVICE_RETRY_MS = 5 * ONE_MINUTE
local WRONG_DEVICE_TIMER = "ShellyWrongDevice"

--- The devices the last search found, by the item Device shows for each.
--- @type table<string, ShellyFound>
local gFound = {}

--- Whether the device stopped answering at its address, so the driver looks for it elsewhere.
local gLost = false

--- Whether the follow timer runs.
local gFollowing = false

--- How long until the next follow search.
local gFollowDelay = FOLLOW_FIRST_MS

--- How many follow searches in a row got no turn on the mDNS port.
local gTurnsMissed = 0

--- The name each device gave when last asked, by key, for searches that don't ask.
--- @type table<string, string>
local gNames = {}

--- The MAC of a different Shelly that answered at the driver's address, until the driver's own answers.
--- @type string|nil
local gWrongMac = nil

--- Whether the driver is going, for an update or a delete: its connection closes, though the Shelly lost nothing.
local gStopping = false

--- Driver Status while another Shelly answers at the driver's address.
local WRONG_DEVICE_STATUS = "A different Shelly (%s) answers at this address"

--- @return string
local function ipAddress()
  return ((Properties["IP Address"] or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- @return string file This driver's file, which Find and Add adds more of.
local function driverFile()
  return C4.GetDriverFileName and C4:GetDriverFileName() or "shelly.c4z"
end

--- Whether another Shelly driver in the project is set up for a device too, as while its address is mistyped in one.
--- @param mac any The device's MAC.
--- @return boolean
local function shared(mac)
  mac = Discovery.macOf(mac)
  for _, known in ipairs(mac and Finder.known(driverFile(), tointeger(C4:GetDeviceID())) or {}) do
    if known.mac == mac then
      return true
    end
  end
  return false
end

--- @param mac string 12 hex digits.
--- @return string mac As 02:00:00:00:C0:DE.
local function macDisplay(mac)
  return (mac:upper():gsub("(%x%x)", "%1:"):sub(1, -2))
end

--- The MAC of the device that answered, when it isn't the one this driver is set up for.
--- @param info table|nil Shelly.GetDeviceInfo's result, or a Gen1 device's /shelly.
--- @return string|nil other
local function otherMac(info)
  local mac, remembered = Discovery.macOf(Select(info, "mac")), persist:get(MAC_PERSIST_KEY)
  if mac and not IsEmpty(remembered) and remembered ~= mac then
    return mac
  end
  return nil
end

--- A device version as released versions read: some builds append a build tag, as 1.2.2-i4g3prod0,
--- which other models' firmware doesn't. Betas keep their suffix.
--- @param ver any
--- @return string
local function shortVersion(ver)
  return (tostring(ver or ""):gsub("%-%w*prod%d*$", ""))
end

--- Show the identity the device reported on connect.
--- @param conn ShellyConnection The connection that just synced.
local function showDevice(conn)
  local info = conn.info or {}
  local model = IsEmpty(info.app) and tostring(info.model or "")
    or string.format("%s (Gen%s)", info.app, info.gen or "?")
  UpdateProperty("Model", model)
  UpdateProperty("Firmware", shortVersion(info.ver))
  UpdateProperty("MAC Address", tostring(info.mac or ""))
  UpdateProperty("Encrypted Connection", conn.tlsPort and "Yes" or "No")
end

--- Remember the port the driver's device takes encrypted connections on, or that it takes plain ones.
--- @param port integer|nil
local function keepTlsPort(port)
  if port then
    persist:set(TLS_PORT_PERSIST_KEY, port)
  else
    persist:delete(TLS_PORT_PERSIST_KEY)
  end
end

--- Show the Wi-Fi signal from a wifi status.
--- @param wifi table|nil The wifi component's status.
local function showSignal(wifi)
  local rssi = type(wifi) == "table" and tonumber(wifi.rssi) or nil
  UpdateProperty("Signal Strength", rssi and string.format("%d dBm", rssi) or "")
end

local DEVICE_ACTIONS = "Device Specific Actions"
local RESTART_ACTION = "Restart Device"

--- @class ShellyAction
--- @field label string What Device Specific Actions and Execute Action list for it.
--- @field has fun(): boolean Whether this Shelly can take it now.
--- @field run fun()
--- @field listed (fun(): boolean)|nil Whether Execute Action lists it, when that differs from has: programming made now
--- can run it later, when it applies.
--- @field inProperty boolean|nil false for one a property of its own already offers.

--- Each action Device Specific Actions and Execute Action take, in the order they list them; filled in once the calls
--- they make are defined. One the Shelly no longer has still runs, and says why it sends nothing.
--- @type ShellyAction[]
local ACTIONS = {}

--- Online, or the license's state, which Driver Status shows in place of the device's.
local gDriverStatus = nil

--- How the device answers, as Driver Status shows it while the driver is Online.
local gConnectionStatus = nil

--- Whether the device has settings it applies only once restarted.
local gRestartNeeded = false

--- The device's connection and its wake-up, each built after the parts that call it, so they reach it here. Both are
--- set by the time the driver starts.
--- @type { connection: ShellyLink|nil, battery: ShellyBattery|nil }
local driver = {}

--- Calls a method on the device. A call made without a license is refused here.
--- @param method string
--- @param params table|nil
--- @return Deferred answer Resolves with the device's answer.
local function call(method, params)
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    return deferred.new():reject({ message = "no active license" })
  end
  --#endif
  return driver.connection:call(method, params)
end

--- @return boolean connected Whether the device can be called now.
local function isConnected()
  return driver.connection:isConnected()
end

--- @return boolean sleeps Whether the device sleeps between wakes.
local function sleeps()
  return driver.battery.battery
end

local outputs = Outputs:new(call, isConnected)
local inputs = Inputs:new()
local lights = Lights:new(call, isConnected, function(key, status)
  driver.connection:apply("NotifyFullStatus", { [key] = status })
end)
local shades = Shades:new(call, isConnected)
local thermostats = Thermostats:new(call, isConnected, function(key, status)
  driver.connection.status[key] = status
end)
local sensors = Sensors:new()
local floodSettings = FloodSettings:new(call, isConnected, sleeps)
local blu = Blu:new(call, nil, function(key, status)
  driver.connection:apply("NotifyFullStatus", { [key] = status })
end, isConnected)
local bluList = BluList:new(blu)
local meters = Meters:new()
local gas = Gas:new()
local virtuals = Virtuals:new(call)
local system = System:new(call, function()
  C4:FireEventByID(EVENT.FIRMWARE_UPDATE_AVAILABLE)
end, sleeps)
local power = Power:new(function()
  return gInitialized == true
end)
local coiot = Coiot:new()

--- The actions this Shelly can take now: none before the driver has started.
--- @param forProperty boolean|nil Leave out the ones a property of their own offers.
--- @return string[]
local function actionLabels(forProperty)
  local labels = {}
  if not driver.battery then
    return labels
  end
  for _, action in ipairs(ACTIONS) do
    local listed = not forProperty and action.listed or action.has
    if not (forProperty and action.inProperty == false) and listed() then
      labels[#labels + 1] = action.label
    end
  end
  return labels
end

--- List what Device Specific Actions can do for this Shelly now, and hide it when that is nothing.
local function showDeviceActions()
  if not driver.battery then
    return
  end
  local items = { SELECT_OPTION }
  for _, label in ipairs(actionLabels(true)) do
    items[#items + 1] = label
  end
  PropertyList.show(DEVICE_ACTIONS, items, SELECT_OPTION)
  SetPropertyVisible(DEVICE_ACTIONS, #items > 1)
end
system.onShown = showDeviceActions

--- Apply what the device's saved generation decides. Username and CoIoT Peer show only for a Gen1 device, the one
--- generation with a login name that can change and with CoIoT. A Gen1 light that takes a fade time takes at most 5 s,
--- which its Shelly Light offers and times its ramps by, and changes at once on a 0 fade; a later one refuses any fade
--- under 0.5 s.
local function applyGen()
  local gen1 = persist:get(GEN_PERSIST_KEY) == 1
  SetPropertyVisible("Username", gen1)
  SetPropertyVisible("CoIoT Peer", gen1)
  lights.maxFadeMs = gen1 and Gen1.MAX_TRANSITION_MS or nil
  lights.minFadeMs = gen1 and 0 or Lights.MIN_FADE_MS
  showDeviceActions()
end

--- Save the device's generation, or forget it, and apply it, so nothing that follows from it waits for the device to
--- be asked again.
--- @param gen integer|nil nil for a device not known yet.
local function keepGen(gen)
  persist:set(GEN_PERSIST_KEY, gen)
  if gen and gen ~= 1 then
    -- What a Gen1 Shelly the driver had before calls.
    driver.battery:serve(false)
    coiot:close()
  end
  applyGen()
end

--- Show Driver Status: the license's state, or else how the device answers, with the restart it waits for, whether
--- it can't take one of the driver's webhooks or action URLs, and whether a flood setting waits for its next wake.
--- A sleeping device the driver can't listen for shows that instead.
--- @param text string|nil Online, or the license's state; nil keeps the last.
local function showDriverStatus(text)
  gDriverStatus = text or gDriverStatus
  if gDriverStatus == nil then
    return
  end
  if gDriverStatus ~= "Online" then
    UpdateProperty("Driver Status", gDriverStatus)
    return
  end
  local shown = gConnectionStatus or Connection.STATUS.CONNECTING
  if shown == Connection.STATUS.SLEEPING and driver.battery.failure then
    UpdateProperty("Driver Status", driver.battery.failure)
    return
  end
  local notes = {}
  local reached = shown == Connection.STATUS.CONNECTED or shown == Connection.STATUS.SLEEPING
  if gRestartNeeded and reached then
    local how = driver.battery.battery and "restart the Shelly" or string.format("'%s'", RESTART_ACTION)
    notes[#notes + 1] = string.format("restart needed (%s to apply)", how)
  end
  if reached and driver.battery.noRoom then
    notes[#notes + 1] = persist:get(GEN_PERSIST_KEY) == 1 and "an action on the Shelly can't take the driver's URL"
      or "no room on the Shelly for a webhook"
  end
  if shown == Connection.STATUS.SLEEPING and floodSettings:waiting() then
    notes[#notes + 1] = "flood settings wait for the next wake"
  end
  if #notes > 0 then
    shown = shown .. ": " .. table.concat(notes, "; ")
  end
  UpdateProperty("Driver Status", shown)
end

floodSettings.onWaiting = function()
  showDriverStatus()
end

--- Show how the device answers in Driver Status.
--- @param text string
local function showConnectionStatus(text)
  gConnectionStatus = text
  showDriverStatus()
end

--- Note whether the device waits for a restart to apply its settings.
--- @param needed any The device's restart_required; anything but a boolean says nothing.
local function showRestartNeeded(needed)
  if type(needed) ~= "boolean" or needed == gRestartNeeded then
    return
  end
  gRestartNeeded = needed
  if needed then
    log:print("The Shelly needs a restart to apply changed settings")
  end
  showDriverStatus()
end

--- Connect to the device at IP Address, as its saved generation and port say to.
--- @param ask boolean|nil Whether to ask who answers there too, as another Shelly did last.
local function connectDevice(ask)
  log:trace("connectDevice(%s)", ask)
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not connecting: no active license")
    return
  end
  --#endif
  CancelTimer(WRONG_DEVICE_TIMER)
  driver.connection:configure(
    ipAddress(),
    Properties["Password"],
    persist:get(TLS_PORT_PERSIST_KEY),
    tointeger(persist:get(GEN_PERSIST_KEY)),
    Properties["Username"],
    ask
  )
end

--- Forget what the Shelly the driver had showed or had under way: what another shows comes once that one answers.
local function forgetShown()
  for _, name in ipairs({ "Model", "MAC Address", "Firmware", "Signal Strength", "CoIoT Peer" }) do
    UpdateProperty(name, "")
  end
  gRestartNeeded = false
  system:forget()
  blu:forget()
  bluList:show(blu.found)
  driver.connection:forget()
end

--- Forget what is kept for the Shelly the driver had, as it has another now.
local function forgetKept()
  lights:forget()
  floodSettings:forget()
  thermostats:forget()
  driver.battery:forget()
  inputs:forget()
  gas:forget()
  power:forget()
end

--- Point the driver at a Shelly. A typed address may be the same Shelly's, new or not, so what is kept for that one
--- stays until the Shelly there tells which it is.
--- @param mac string|nil The Shelly's MAC, when known.
local function pointAt(mac)
  local last = persist:get(MAC_PERSIST_KEY) or persist:get(LAST_MAC_PERSIST_KEY)
  if mac == nil or mac ~= last then
    forgetShown()
  end
  if mac and mac ~= last then
    forgetKept()
  end
  persist:set(MAC_PERSIST_KEY, mac)
  persist:set(LAST_MAC_PERSIST_KEY, not mac and last or nil)
end

--- Remember the MAC of the device the driver got through to, when it has none yet. One that isn't the Shelly the driver
--- had before its address was typed gets nothing kept for that one.
--- @param info table|nil The device's info.
local function learnMac(info)
  local mac = Discovery.macOf(Select(info, "mac"))
  if not mac or not IsEmpty(persist:get(MAC_PERSIST_KEY)) then
    return
  end
  if mac ~= persist:get(LAST_MAC_PERSIST_KEY) then
    forgetKept()
  end
  persist:delete(LAST_MAC_PERSIST_KEY)
  persist:set(MAC_PERSIST_KEY, mac)
end

--- @param device ShellyFound
--- @return string
local function deviceItem(device)
  local item = string.format("%s (%s)", device.name or gNames[device.key] or device.id, device.ip)
  if device.gen < 2 and not Gen1.supportedId(device.id) then
    item = item .. " Gen1 not yet supported"
  end
  -- Composer splits the list at commas.
  return (item:gsub(",", " "))
end

--- Show what a search found in Device, but for a Shelly another Shelly driver in the project is set up for.
--- @param found ShellyFound[]
local function showFound(found)
  found = Finder.free(found, Finder.known(driverFile(), tointeger(C4:GetDeviceID())))
  gFound = {}
  local items = { SELECT_OPTION, REFRESH_OPTION }
  for _, device in ipairs(found) do
    if device.name then
      gNames[device.key] = device.name
    end
    local item = deviceItem(device)
    if not gFound[item] then
      gFound[item] = device
      items[#items + 1] = item
    end
  end
  PropertyList.show(DEVICE, items, SELECT_OPTION)
end

--- Point IP Address at where the driver's device answers now, once it was lost where it was. A
--- host name in IP Address is the installer's, and is kept.
--- @param found ShellyFound[]
local function follow(found)
  local mac, ip = persist:get(MAC_PERSIST_KEY), ipAddress()
  if not gLost or IsEmpty(mac) or not ip:match("^%d+%.%d+%.%d+%.%d+$") then
    return
  end
  for _, device in ipairs(found) do
    if Discovery.matches(device, mac) then
      if device.ip ~= ip or gWrongMac then
        -- How it answers where it is now, as the search saw it; a plain try that's redirected finds it otherwise.
        keepTlsPort(device.tlsPort or (device.port == 443 and 443 or nil))
      end
      keepGen(device.gen)
      if device.ip ~= ip then
        log:info("The Shelly answers at %s now; following it", device.ip)
        UpdateProperty("IP Address", device.ip)
        connectDevice()
      elseif gWrongMac then
        log:info("The Shelly answers at %s again", ip)
        connectDevice()
      end
      return
    end
  end
end

--- Look for Shellys, show them in Device, and follow the driver's device.
--- @param names boolean|nil false skips asking each device its name, as following needs only MACs, and only logs why a
--- search failed, as following searches again and again.
--- @return Deferred<ShellyFound[]|nil, nil> found What the search found; nil when it failed.
local function search(names)
  return Discovery.search({ names = names ~= false }):next(function(found)
    showFound(found)
    follow(found)
    if names ~= false and Discovery.portTaken then
      log:print("Another Shelly driver was searching too, so a Gen1 Shelly may be missing; if one is, search again")
    end
    return found
  end, function(err)
    if names == false then
      log:warn("Could not look for Shellys: %s", tostring(err))
    else
      log:print("Could not look for Shellys: %s", tostring(err))
    end
    return nil
  end)
end

--- Search again and list what's found in Device, adding nothing.
local function refreshDevices()
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not looking for Shellys: no active license")
    PropertyList.show(DEVICE, { SELECT_OPTION, REFRESH_OPTION }, SELECT_OPTION)
    return
  end
  --#endif
  PropertyList.show(DEVICE, { SEARCHING_OPTION }, SEARCHING_OPTION)
  search():next(function(found)
    -- A search that failed shows nothing itself, so Device would stay at Searching.
    showFound(found or {})
    if found then
      log:print("Found %d Shelly device(s); Device lists each one no other Shelly driver uses", #found)
    end
  end)
end

--- Stop looking for the driver's device.
local function stopFollowing()
  gFollowing = false
  CancelTimer(FOLLOW_TIMER)
  CancelTimer(WRONG_DEVICE_TIMER)
end

--- Search for the driver's device, and schedule the next search further out. A search for a Gen1 Shelly that got no
--- turn on the mDNS port doesn't count and runs again in a few seconds, a time that differs by driver. Drivers that
--- lose their Shellys together, as in a power cut, would otherwise meet at that port every time, and one always win.
local function followTick()
  local wait = gFollowDelay
  SetTimer(FOLLOW_TIMER, wait, followTick)
  gFollowDelay = math.min(wait * 2, FOLLOW_MAX_MS)
  search(false):next(function()
    local mayBeGen1 = (persist:get(GEN_PERSIST_KEY) or 1) == 1
    gTurnsMissed = Discovery.portTaken and gTurnsMissed + 1 or 0
    if gFollowing and mayBeGen1 and gTurnsMissed > 0 and gTurnsMissed <= FOLLOW_TURN_TRIES then
      gFollowDelay = wait
      local spread = (tointeger(C4:GetDeviceID()) or 0) * 370 % (FOLLOW_TURN_TO_MS - FOLLOW_TURN_FROM_MS)
      SetTimer(FOLLOW_TIMER, FOLLOW_TURN_FROM_MS + spread, followTick)
    end
  end)
end

--- Look for the driver's device now, and again with a growing wait while it cannot be reached.
local function startFollowing()
  if gFollowing or IsEmpty(persist:get(MAC_PERSIST_KEY)) then
    return
  end
  gFollowing = true
  gFollowDelay = FOLLOW_FIRST_MS
  gTurnsMissed = 0
  followTick()
end

--- The companions the driver gives the device's parts, with the persist key each kind is remembered under.
local setup = Setup:new({
  { parts = lights, key = LIGHTS_SET_UP_PERSIST_KEY, noun = "light", plural = "lights", Plural = "Lights" },
  { parts = shades, key = SHADES_SET_UP_PERSIST_KEY, noun = "shade", plural = "shades", Plural = "Shades" },
  -- No spares: one bound to nothing may be another device's, its Shelly driver gone.
  {
    parts = blu,
    key = BLU_SET_UP_PERSIST_KEY,
    noun = "BLU device",
    plural = "BLU devices",
    Plural = "BLU devices",
    spares = false,
  },
  {
    parts = thermostats,
    key = THERMOSTATS_SET_UP_PERSIST_KEY,
    noun = "thermostat",
    plural = "thermostats",
    Plural = "Thermostats",
  },
}, function()
  return gInitialized
end)

--- Whether the device that answered is the driver's. Another one is let go and the driver's looked for, as it may have
--- moved and this one taken its address.
--- @param info table|nil The device's info, or a Gen1 device's /shelly.
--- @return boolean accepted
local function accepts(info)
  local other = otherMac(info)
  if not other then
    return true
  end
  driver.connection:stop()
  showConnectionStatus(string.format(WRONG_DEVICE_STATUS, macDisplay(other)))
  gLost = true
  if other ~= gWrongMac then
    log:warn("A different Shelly (%s) answers at %s; looking for this driver's", other, ipAddress())
    gWrongMac = other
    -- It may be looked for already, with the next search minutes away: this starts over with one now.
    stopFollowing()
  end
  SetTimer(WRONG_DEVICE_TIMER, WRONG_DEVICE_RETRY_MS, function()
    connectDevice(true)
  end)
  startFollowing()
  return false
end

--- Give one part of the driver its share of what the Shelly reported. An error in it is logged here, so the parts
--- after it still get theirs.
--- @param name string What the log calls the part.
--- @param fn function
--- @param ... any What fn takes.
--- @return boolean ok
--- @return any result What fn returned; nil after an error.
local function part(name, fn, ...)
  local args, n = { ... }, select("#", ...)
  local ok, result = xpcall(function()
    return fn(unpack(args, 1, n))
  end, debug.traceback)
  if not ok then
    ON_HANDLER_ERROR("Shelly." .. name, result)
    return false, nil
  end
  return true, result
end

--- Give parts that have companions their share of what the Shelly reported, and tell the setup which of them went.
--- @param name string What the log calls the parts.
--- @param parts ShellySetupParts
--- @param conn table Its config and status by component key.
--- @return boolean ok
local function syncParts(name, parts, conn)
  local ok, gone = part(name, parts.sync, parts, conn.config, conn.status)
  if gone then
    part("setup", setup.removed, setup, parts, gone)
  end
  return ok
end

local callbacks = {
  accepts = accepts,
  onStatus = function(text, _connected)
    showConnectionStatus(text)
    if text:find("^Offline") then
      gLost = true
      startFollowing()
    elseif text ~= Connection.STATUS.CONNECTING then
      -- Connected, or refused for a password: the device answers where it is.
      gLost = false
      stopFollowing()
    end
  end,
  onSync = function(conn, connected)
    -- A Gen1 device keeps no connection open, so another one may answer between two reads.
    if not accepts(conn.info) then
      return
    end
    gWrongMac = nil
    learnMac(conn.info)
    part("setup", setup.readFrom, setup, Discovery.macOf(Select(conn.info, "mac")))
    -- Kept only once the device is known to be the driver's: another one's redirect says nothing about it.
    keepTlsPort(conn.tlsPort)
    local gen = tointeger(Select(conn.info, "gen"))
    if gen and gen ~= persist:get(GEN_PERSIST_KEY) then
      keepGen(gen)
    end
    showDevice(conn)
    if connected then
      showRestartNeeded(Select(conn.status, "sys", "restart_required"))
    end
    showSignal(conn.status.wifi)
    part("system", system.sync, system, conn.info, conn.config, conn.status, connected)
    part("outputs", outputs.sync, outputs, conn.config, conn.status)
    part("inputs", inputs.sync, inputs, conn.config, conn.status)
    part("power", persist.defer, persist, power.sync, power, conn.config, conn.status)
    part("meters", persist.defer, persist, meters.sync, meters, conn.config, conn.status)
    part("gas", gas.sync, gas, conn.config, conn.status)
    part("sensors", sensors.sync, sensors, conn.config, conn.status)
    part("floodSettings", floodSettings.sync, floodSettings, conn.config)
    local bluOk = syncParts("blu", blu, conn)
    part("bluList", function()
      bluList:show(blu.found)
      bluList:showProperties(conn.config.bthome ~= nil and not system.zigbee)
    end)
    lights.fades = Gen1.fades(Select(conn.info, "model"))
    local lightsOk = syncParts("lights", lights, conn)
    local shadesOk = syncParts("shades", shades, conn)
    local thermostatsOk = syncParts("thermostats", thermostats, conn)
    -- A part that failed may know only some of what the Shelly has, so the setup waits for a sync that takes it all.
    if bluOk and lightsOk and shadesOk and thermostatsOk then
      part("setup", setup.due, setup, true)
    end
    if connected then
      C4:FireEventByID(EVENT.CONNECTED)
    end
    part("battery", driver.battery.synced, driver.battery, conn, connected)
    if gen == 1 or driver.battery.battery then
      -- Neither kind's components are ever read, which would drop those of a Shelly the driver had before.
      part("virtuals", virtuals.sync, virtuals, {})
    end
    part("actions", showDeviceActions)
  end,
  onChange = function(key, status)
    if key == "wifi" then
      showSignal(status)
    elseif key == "sys" then
      showRestartNeeded(Select(status, "restart_required"))
    end
    part("system", system.changed, system, key, status)
    part("outputs", outputs.changed, outputs, key, status)
    part("inputs", inputs.changed, inputs, key, status)
    part("power", persist.defer, persist, power.changed, power, key, status)
    part("meters", persist.defer, persist, meters.changed, meters, key, status)
    part("gas", gas.changed, gas, key, status)
    if key == Gas.VALVE_KEY then
      part("actions", showDeviceActions)
    end
    part("sensors", sensors.changed, sensors, key, status)
    part("blu", blu.changed, blu, key, status)
    part("lights", lights.changed, lights, key, status)
    part("virtuals", virtuals.changed, virtuals, key, status)
    part("thermostats", thermostats.changed, thermostats, key, status)
    local _, shadesDue = part("shades", shades.changed, shades, key, status)
    if shadesDue and syncParts("shades", shades, driver.connection) then
      part("setup", setup.due, setup, false)
    end
    local _, batteryChanged = part("battery", driver.battery.changed, driver.battery, key)
    if batteryChanged then
      part("actions", showDeviceActions)
    end
  end,
  onComponents = function(conn)
    part("virtuals", virtuals.sync, virtuals, conn.components)
    local kept = {}
    for _, component in ipairs(conn.components) do
      kept[#kept + 1] = { key = component.key, config = component.config }
    end
    persist:set(COMPONENTS_PERSIST_KEY, { mac = conn.componentsMac, components = kept })
  end,
  onEvent = function(event)
    driver.battery:event(event)
    if event.event == "config_changed" then
      if event.component == "sys" and event.restart_required == true then
        showRestartNeeded(true)
      end
      driver.connection:reloadConfig()
    elseif event.component == "sys" and (event.event == "component_added" or event.event == "component_removed") then
      driver.connection:loadComponents()
    elseif event.event == "alarm" then
      part("sensors", sensors.alarmed, sensors, event.component)
    elseif event.event == "alarm_test" then
      part("sensors", sensors.tested, sensors, event.component)
    elseif not system:event(event) and not blu:event(event) and not virtuals:event(event) then
      inputs:event(event)
    end
  end,
  onLost = function()
    UpdateProperty("Encrypted Connection", "No")
    part("inputs", inputs.lost, inputs)
    part("blu", blu.lost, blu)
    part("outputs", outputs.lost, outputs)
    part("lights", lights.lost, lights)
    part("shades", shades.lost, shades)
    part("thermostats", thermostats.lost, thermostats)
    if not gStopping and not driver.battery.battery then
      C4:FireEventByID(EVENT.DISCONNECTED)
    end
  end,
  onHeard = function()
    thermostats:heard()
  end,
}

local gen2 = Connection:new(TableMerge(callbacks, { src = "c4-shelly-" .. C4:GetDeviceID(), timerPrefix = "Shelly" }))
local keptComponents = persist:get(COMPONENTS_PERSIST_KEY)
gen2:restoreComponents(Select(keptComponents, "mac"), Select(keptComponents, "components"))

driver.connection = Link:new({
  gen2 = gen2,
  gen1 = Gen1Connection:new(TableMerge(callbacks, {
    timerPrefix = "ShellyGen1",
    coiotPeer = function()
      return coiot:peer()
    end,
    -- The device's MAC before the connection has read it, as after a driver restart.
    knownMac = function()
      return persist:get(MAC_PERSIST_KEY)
    end,
    onPeer = function(text)
      UpdateProperty("CoIoT Peer", text)
    end,
    actionUrl = function(mac)
      if not driver.battery:serve(true) then
        return nil
      end
      local query = string.format("?m=%s&k=%s", Discovery.macOf(mac) or "", driver.battery:key())
      return driver.battery:base() .. Gen1Connection.ACTION_PATH .. query
    end,
    shared = shared,
  })),
  timerPrefix = "Shelly",
  onStatus = callbacks.onStatus,
  accepts = accepts,
  calls = function()
    return driver.battery.calls
  end,
  pending = function()
    return driver.battery.pending
  end,
  onGen = keepGen,
})

--- A report only a Gen1 Shelly sends came. While the generation isn't known, the connection used is the Gen2 one, which
--- takes nothing of it: one from the Shelly at IP Address has the driver connect as to a Gen1 one. With a host name there,
--- the sender may also be the Shelly the driver had before, so the one at that name is asked.
--- @param address string Where it came from.
--- @return boolean taken
local function gen1Reported(address)
  local ip = ipAddress()
  if ip == "" or persist:get(GEN_PERSIST_KEY) ~= nil then
    return false
  end
  if address == ip then
    keepGen(1)
    if gInitialized then
      connectDevice()
    end
    return true
  elseif not ip:match("^%d+%.%d+%.%d+%.%d+$") then
    driver.connection:askAgain()
    return true
  end
  return false
end

driver.battery = Battery:new({
  connection = driver.connection,
  owner = C4:GetDeviceID(),
  controllerAddress = function()
    return C4:GetControllerNetworkAddress()
  end,
  deviceAddress = ipAddress,
  deviceMac = function()
    return persist:get(MAC_PERSIST_KEY)
  end,
  shared = shared,
  onFailure = function()
    showDriverStatus()
  end,
  onNoRoom = function()
    showDriverStatus()
  end,
  onSupported = function(supported)
    if supported["flood.cable_unplugged"] then
      sensors:tellsCable()
    end
    if supported["smoke.alarm_test"] then
      sensors:tellsTest()
    end
  end,
  onUnknown = function(path, address)
    if path ~= Gen1Connection.ACTION_PATH or not gen1Reported(address) then
      driver.connection:wake()
    end
  end,
  otherPath = Gen1Connection.ACTION_PATH,
  onOther = function(params, address)
    -- The generation kept, as a call may come at a restart before the connection is set up.
    if persist:get(GEN_PERSIST_KEY) == 1 then
      driver.connection.gen1:report(params)
    end
    -- A device that sleeps can't be looked for on the network, so its call tells where it is.
    driver.battery:follow(address)
    driver.connection:wake()
  end,
  follow = function(address)
    -- A host name in IP Address is the installer's, and is kept.
    local ip = ipAddress()
    if ip ~= "" and not ip:match("^%d+%.%d+%.%d+%.%d+$") then
      return
    end
    UpdateProperty("IP Address", address)
    connectDevice()
  end,
})

--- Connect, and list the Shellys on the network in Device when the driver has no address yet.
local function start()
  if not (PropertyLists and PropertyLists[DEVICE]) then
    PropertyList.show(DEVICE, { SELECT_OPTION, REFRESH_OPTION }, SELECT_OPTION)
  end
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    return
  end
  --#endif
  driver.battery:watch()
  if driver.battery.battery and persist:get(GEN_PERSIST_KEY) == 1 then
    -- A sleeping Gen1 device set to send CoIoT here does so at each wake, which tells the driver it woke.
    coiot:peer()
  end
  connectDevice()
  if ipAddress() == "" then
    search()
  end
end

--#ifndef DRIVERCENTRAL
--- Update every driver the repo builds from GitHub. One Shelly item, the lowest id, checks for the whole project.
--- @param forceUpdate? boolean Update even when the drivers are up to date.
function UpdateDrivers(forceUpdate)
  log:trace("UpdateDrivers(%s)", forceUpdate)
  githubUpdater
    :updateAll(DRIVER_GITHUB_REPO, driverFilenames, Properties["Update Channel"] == "Prerelease", forceUpdate)
    :next(function(updatedDrivers)
      if not IsEmpty(updatedDrivers) then
        log:info("Updated driver(s): %s", table.concat(updatedDrivers, ","))
      else
        log:info("No driver updates available")
      end
    end, function(err)
      log:error("An error occurred updating drivers: %s", err)
    end)
end

--- Whether this is the Shelly item with the lowest id, the one that checks for updates.
--- @return boolean
local function isUpdateLeader()
  local lowest
  for id, _ in pairs(C4:GetDevicesByC4iName(C4:GetDriverFileName()) or {}) do
    id = tointeger(id)
    if id and (lowest == nil or id < lowest) then
      lowest = id
    end
  end
  return lowest == nil or lowest == C4:GetDeviceID()
end
--#endif

--- The event fires held until the driver has declared its events, in order.
--- @type { namespace: string, key: string }[]
local gHeldFires = {}

--- Hold every event fire from now on. A Shelly that sleeps may call before OnDriverLateInit, and after a Director
--- restart an event fired before it is declared there runs nothing; the state it told is saved by then, so nothing
--- would fire it again.
local function holdFires()
  gHeldFires = {}
  events.fire = function(_, namespace, key)
    gHeldFires[#gHeldFires + 1] = { namespace = namespace, key = key }
  end
end

--- Fire the events held, now that they are declared, and hold no more.
local function releaseFires()
  -- Uncovers the library's own method.
  events.fire = nil
  for _, held in ipairs(gHeldFires) do
    events:fire(held.namespace, held.key)
  end
  gHeldFires = {}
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
  -- A device connection's close timer dies with the old run on an update, so its 6100-6199 address can stay set. An
  -- empty host frees it with no offline handler; Director refills an address cleared any other way.
  for i = 6100, 6199 do
    local address = C4:GetBindingAddress(i)
    if address ~= nil and address ~= "" then
      pcall(C4.CreateNetworkConnection, C4, i, "")
    end
  end
  log:trace("OnDriverInit()")
  holdFires()
  bindings:restoreBindings()
  -- A meter can push many readings a second, and each write stores every value, so only what the power meters give
  -- waits. A sensor's state doesn't: one that sleeps may not repeat it for hours.
  values:setWriteBehind(ONE_MINUTE)
  values:restoreValues()
  virtuals:restore()
  outputs:restore()
  inputs:restore()
  sensors:restore()
  floodSettings:restore()
  system:restore()
  gas:restore()
  blu:restore()
  bluList:showProperties(next(bindings:getDynamicBindings(Blu.NAMESPACE)) ~= nil)
  lights:restore()
  shades:restore()
  thermostats:restore()
  power:hideLevels()
  driver.battery:restore()
  applyGen()
  -- Shown once the device is read, on one that has modes or Zigbee.
  SetPropertyVisible(System.DEVICE_MODE, false)
  SetPropertyVisible(System.ZIGBEE, false)
end

function OnDriverDestroyed()
  log:trace("OnDriverDestroyed()")
  gStopping = true
  --#ifdef DRIVERCENTRAL
  -- The license gate stopped the connection already, so stopping it won't tell the Shelly BLUs this driver is going.
  if blu.reason then
    blu.reason = nil
    blu:lost()
  end
  --#endif
  persist:flush()
  stopFollowing()
  Discovery.stop()
  driver.connection:stop()
  driver.battery:stop()
  coiot:close()
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end
  companions:begin()
  embedded:install()
  events:restoreEvents()
  releaseFires()
  bluList:show(blu.found)

  -- OnPropertyChanged runs each handler in its own xpcall and reports a failure itself, so one property's error
  -- doesn't stop the rest.
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  -- A list sent from OnDriverInit isn't promised to reach Composer, so the two shown there go out again.
  PropertyList.forget(DEVICE_ACTIONS)
  PropertyList.forget(FloodSettings.MODE_PROPERTY)
  showDeviceActions()
  floodSettings:show()
  --#ifndef DRIVERCENTRAL
  SetTimer("UpdateCheck", 30 * ONE_MINUTE, function()
    if isUpdateLeader() and toboolean(Properties["Automatic Updates"]) then
      log:info("Checking for driver updates")
      UpdateDrivers()
    end
  end, true)
  --#endif
  gInitialized = true
  showDriverStatus("Online")
  --#ifdef DRIVERCENTRAL
  drivercentral:startGate(diagnostics:wrap(function(licensed)
    showDriverStatus(licensed and "Online" or drivercentral.UNLICENSED_STATUS)
    -- Each Shelly BLU this Shelly reports shows why it stopped, and stops saying so once the license is back.
    blu.reason = not licensed and BluProtocol.UNLICENSED or nil
    if licensed then
      blu:lost()
      driver.battery:restore()
      start()
    else
      stopFollowing()
      driver.connection:stop()
      driver.battery:stop()
      coiot:close()
    end
  end, "LicenseGate"))
  --#endif
  start()
end

--#ifdef DRIVERCENTRAL
OnDriverLateInit = diagnostics:wrapLateInit(OnDriverLateInit)
--#endif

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

function OPC.Automatic_Updates(propertyValue)
  log:trace("OPC.Automatic_Updates('%s')", propertyValue)
  if gInitialized then
    updateSettings:share("Automatic Updates", propertyValue)
  end
end

--#ifndef DRIVERCENTRAL
function OPC.Update_Channel(propertyValue)
  log:trace("OPC.Update_Channel('%s')", propertyValue)
  if gInitialized then
    updateSettings:share("Update Channel", propertyValue)
  end
end

function EC.Update_Drivers(_params)
  log:trace("EC.Update_Drivers()")
  log:print("Updating drivers")
  UpdateDrivers(true)
end
--#endif

--- An update setting changed on another item.
function EC.SET_UPDATE_SETTING(params)
  log:trace("EC.SET_UPDATE_SETTING(%s)", params)
  updateSettings:take(params)
end

--#ifdef DRIVERCENTRAL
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

--- An address the installer types is for whichever Shelly answers there, so the MAC is learned
--- again on connect.
function OPC.IP_Address(propertyValue)
  log:trace("OPC.IP_Address('%s')", propertyValue)
  if gInitialized then
    pointAt(nil)
    persist:delete(TLS_PORT_PERSIST_KEY)
    keepGen(nil)
    gLost = false
    stopFollowing()
    connectDevice()
  end
end

--- Picking a found device sets IP Address to its address and makes it the driver's device.
function OPC.Device(propertyValue)
  log:trace("OPC.Device('%s')", propertyValue)
  if
    not gInitialized
    or IsEmpty(propertyValue)
    or propertyValue == SELECT_OPTION
    or propertyValue == SEARCHING_OPTION
  then
    return
  end
  if propertyValue == REFRESH_OPTION then
    refreshDevices()
    return
  end
  local device = gFound[propertyValue]
  UpdateProperty(DEVICE, SELECT_OPTION)
  if not device then
    return
  end
  if device.gen < 2 and not Gen1.supportedId(device.id) then
    log:warn("%s is a Gen1 Shelly this driver doesn't connect to yet", propertyValue)
    return
  end
  log:info("Using the Shelly %s", propertyValue)
  pointAt(device.mac)
  -- The other Shelly drivers read it to tell which Shellys have a driver.
  UpdateProperty("MAC Address", (device.mac or ""):upper())
  keepTlsPort(device.tlsPort)
  keepGen(device.gen)
  gLost = false
  stopFollowing()
  UpdateProperty("IP Address", device.ip)
  connectDevice()
end

function OPC.Webhook_Port(propertyValue)
  log:trace("OPC.Webhook_Port('%s')", propertyValue)
  if not gInitialized then
    return
  end
  driver.battery:setPort(propertyValue)
  --#ifdef DRIVERCENTRAL
  -- The port is kept; it is listened on once the license is back.
  if not drivercentral:licensed() then
    driver.battery:stop()
  end
  --#endif
end

function OnServerStatusChanged(nPort, strStatus)
  log:debug("OnServerStatusChanged(%s, %s)", nPort, strStatus)
  Discovery.serverStatus(nPort, strStatus)
  driver.battery:serverStatus(tonumber(nPort), strStatus)
end

function OnServerConnectionStatusChanged(nHandle, _nPort, strStatus)
  driver.battery.listener:connection(nHandle, strStatus)
end

function OnServerDataIn(nHandle, strData, strClientAddress, strPort, identifier)
  if Discovery.hears(strPort, identifier) then
    Discovery.heard(strData, strClientAddress, strPort)
    return
  end
  if coiot:hears(strData, strPort, identifier) then
    if driver.connection.active ~= driver.connection.gen1 then
      -- The Gen1 connection still has the last Shelly, which goes on sending here.
      gen1Reported(strClientAddress)
    elseif driver.connection.gen1:coiot(strData, strClientAddress) then
      driver.battery:heard()
    end
    return
  end
  driver.battery.listener:data(nHandle, strData, strClientAddress)
end

--#ifdef DRIVERCENTRAL
OnServerStatusChanged = diagnostics:wrap(OnServerStatusChanged, "Shelly.OnServerStatusChanged")
OnServerConnectionStatusChanged =
  diagnostics:wrap(OnServerConnectionStatusChanged, "Shelly.OnServerConnectionStatusChanged")
OnServerDataIn = diagnostics:wrap(OnServerDataIn, "Shelly.OnServerDataIn")
--#endif

function OPC.Username(propertyValue)
  log:trace("OPC.Username('%s')", propertyValue)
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

for n = 1, Power.LEVEL_OUTPUTS do
  local inUse, idle = Power.levelProperties(n)
  for _, property in ipairs({ inUse, idle }) do
    local handler = property:gsub(" ", "_")
    OPC[handler] = function(propertyValue)
      log:trace("OPC.%s('%s')", handler, propertyValue)
      power:levelsChanged(n)
    end
  end
end

--- Look for Shellys and add a driver, in this driver's room, for each one this driver connects to that the project
--- doesn't have yet.
function EC.Find_and_Add_Shellys()
  log:trace("EC.Find_and_Add_Shellys()")
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not adding: no active license")
    return
  end
  --#endif
  if Finder.running then
    log:print("Shellys are already being added")
    return
  end
  search():next(function(found)
    if not found then
      return
    end
    if #found == 0 then
      log:print(
        "Found no Shellys: check that they are on the controller's local network, then run Find and Add Shellys again"
      )
      return
    end
    local file = driverFile()
    local missing = Finder.missing(found, Finder.known(file))
    if #missing == 0 then
      log:print("Found %d Shelly device(s); each one this driver connects to already has a driver", #found)
      return
    end
    log:print("Found %d Shelly device(s); adding %d", #found, #missing)
    return Finder.add(file, tointeger(C4:RoomGetId()) or 0, missing):next(function(result)
      log:print("Added %d Shelly driver(s), %d failed, %d skipped", result.added, result.failed, result.skipped)
      showFound(found)
    end, function(err)
      log:warn("Could not add Shellys: %s", tostring(err))
      showFound(found)
    end)
  end)
end

--- Have the Shelly look for BLU devices nearby, and list the ones it doesn't have yet in BLU Device.
local function scanForBlu()
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not looking for BLU devices: no active license")
    return
  end
  --#endif
  if not driver.connection:isConnected() then
    log:print("Connect to the Shelly first; it looks for the BLU devices")
    return
  end
  if system.zigbee then
    log:print(
      "This Shelly runs Zigbee, which turns off its Bluetooth gateway; "
        .. "turn Zigbee off in the Shelly app to add BLU devices"
    )
    return
  end
  blu
    :scan(function(found, aborted)
      bluList:show(found)
      if aborted then
        log:print("Stopped looking for BLU devices; nothing is listed")
      elseif #found == 0 then
        log:print("Found no BLU devices the Shelly doesn't have yet")
      else
        log:print("Found %d BLU device(s); pick one in BLU Device to add it", #found)
      end
    end)
    :next(nil, function(reason)
      bluList:show(blu.found)
      log:print("%s", tostring(reason))
    end)
  if blu.scanning then
    bluList:showScanning()
    log:print(
      "Looking for BLU devices for %d seconds; put each one in its pairing mode so it keeps sending",
      Blu.SCAN_SECONDS
    )
  end
end

--- Picking a found BLU device adds it to the Shelly; picking one the Shelly has removes it.
function OPC.BLU_Device(propertyValue)
  log:trace("OPC.BLU_Device('%s')", propertyValue)
  if not gInitialized or IsEmpty(propertyValue) or propertyValue == SELECT_OPTION then
    return
  end
  if propertyValue == BluList.STOP_SCAN or propertyValue == BluList.ABORT_SCAN then
    if not blu:stopScan(propertyValue == BluList.ABORT_SCAN) then
      bluList:show(blu.found)
    end
    return
  elseif blu.scanning then
    UpdateProperty(BluList.DEVICE, BluList.SCANNING)
    return
  end
  UpdateProperty(BluList.DEVICE, SELECT_OPTION)
  if propertyValue == BluList.SCAN then
    scanForBlu()
    return
  end
  local hosted = bluList.hosted[propertyValue]
  if hosted then
    blu:remove(hosted):next(function()
      log:print("Removed %s from the Shelly", hosted.name)
      driver.connection:loadComponents()
    end, function(reason)
      log:print("%s", tostring(reason))
    end)
    return
  end
  local found = bluList.found[propertyValue]
  if not found then
    return
  end
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not adding: no active license")
    return
  end
  --#endif
  blu:add(found):next(function(key)
    log:print("Added %s as %s", Blu.itemOf(found), tostring(key))
    if found.encrypted then
      log:print("It encrypts its reports: type its key in BLU Key on its Shelly BLU, so the Shelly can read them")
    end
    bluList:show(blu.found)
    driver.connection:refresh()
  end, function(reason)
    log:print("%s", tostring(reason))
  end)
end

--- Set up every part of every group whose device has parts, on asking. Setup also runs on its own after each sync, but
--- only for parts lib.companions has no record of, so this is for when a companion was deleted or bound to something
--- else by hand.
function EC.Set_Up_Connected_Devices()
  log:trace("EC.Set_Up_Connected_Devices()")
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not setting up connected devices: no active license")
    return
  end
  --#endif
  if setup:askAll() then
    return
  end
  if driver.connection:isConnected() then
    log:print("This Shelly has nothing to set up")
  else
    log:print("Connect to the Shelly first, so the driver knows its parts")
  end
end

--- A Shelly BLU started and asks after its device, or has the Shelly read again for a reading that may be out of date.
EC[BluProtocol.ASK] = function(params)
  log:trace("EC.%s(%s)", BluProtocol.ASK, params)
  local body = BluProtocol.read(params)
  if Select(body, "read") == true then
    driver.connection:loadComponents()
  else
    blu:ask(body)
  end
end

--- A Shelly BLU let go of a device's connection, being another device's: set the device up again soon, after the Shelly
--- driver that has that one's device binds it.
EC[BluProtocol.REFUSED] = function(params)
  log:trace("EC.%s(%s)", BluProtocol.REFUSED, params)
  local addr = blu:refused(BluProtocol.read(params))
  if addr then
    SetTimer("ShellyBluRetry" .. addr, 5 * ONE_SECOND, function()
      setup:ask(blu, addr)
    end)
  end
end

--- A Shelly BLU asks every Shelly driver to look for its device and add it, so every Shelly in range reports it.
EC[BluProtocol.SPREAD] = function(params)
  log:trace("EC.%s(%s)", BluProtocol.SPREAD, params)
  local body = BluProtocol.read(params)
  local addr, to = Select(body, "addr"), tointeger(Select(body, "device"))
  if type(addr) ~= "string" or not to then
    return
  end
  local function answer(result)
    BluProtocol.send(to, BluProtocol.SPREAD_RESULT, {
      addr = addr,
      host = tointeger(C4:GetDeviceID()),
      hostName = C4:GetDeviceDisplayName(C4:GetDeviceID()) or "Shelly",
      result = result,
    })
  end
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    answer("unlicensed")
    return
  end
  --#endif
  if not driver.connection:isConnected() then
    answer("offline")
    return
  end
  if system.zigbee or Select(driver.connection, "config", "bthome") == nil then
    answer("can't host")
    return
  end
  blu:spread(addr):next(function(result)
    bluList:show(blu.found)
    if result == "added" then
      log:print("Added the BLU device %s, as its Shelly BLU asked", addr)
      driver.connection:refresh()
    end
    answer(result)
  end)
  if blu.scanning then
    bluList:showScanning()
    log:print("Looking for the BLU device %s for %d seconds, as its Shelly BLU asked", addr, Blu.SCAN_SECONDS)
  end
end

--- A Shelly BLU gives its device's key, or takes it back. Never logged: the message is the key.
EC.suppressDebug[BluProtocol.KEY] = true
EC[BluProtocol.KEY] = function(params)
  local body = BluProtocol.read(params)
  log:trace("EC.%s(%s)", BluProtocol.KEY, tostring(Select(body, "addr")))
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    return
  end
  --#endif
  blu:key(body)
end

--- Two Shelly drivers about to add a Shelly BLU for the same device: the first to say so adds it.
EC[BluProtocol.ADDING] = function(params)
  log:trace("EC.%s(%s)", BluProtocol.ADDING, params)
  blu:othersAdd(BluProtocol.read(params))
end

EC[BluProtocol.ADDING_TOO] = function(params)
  log:trace("EC.%s(%s)", BluProtocol.ADDING_TOO, params)
  blu:yield(BluProtocol.read(params))
end

--- Another Shelly driver asks this one to bind its Shelly BLU for a device.
EC[BluProtocol.ADOPT] = function(params)
  log:trace("EC.%s(%s)", BluProtocol.ADOPT, params)
  blu:adopt(BluProtocol.read(params))
end

function EC.Refresh_Device()
  log:trace("EC.Refresh_Device()")
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not refreshing: no active license")
    return
  end
  --#endif
  if gWrongMac then
    connectDevice(true)
  else
    driver.connection:refresh()
  end
end

--- Whether the driver may act on the device now, saying why not.
--- @param doing string What the action does, for the log.
--- @param whileAsleep? boolean A sleeping device takes it at its next wake.
--- @return boolean
local function canAct(doing, whileAsleep)
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not %s: no active license", doing)
    return false
  end
  --#endif
  if driver.connection:isConnected() then
    return true
  end
  if not (whileAsleep and driver.battery.battery) then
    log:print("Not %s: the Shelly isn't connected", doing)
    return false
  end
  if IsEmpty(persist:get(MAC_PERSIST_KEY)) then
    -- Kept for the last Shelly, it would be dropped once another answers at the address typed.
    log:print("Not %s: wake the Shelly first, so the driver knows which one it is", doing)
    return false
  end
  return true
end

function EC.Update_Firmware()
  log:trace("EC.Update_Firmware()")
  if canAct("updating") then
    system:update()
  end
end

--- Tests whether the driver is connected to its Shelly, the state its Connected and Disconnected events report.
--- @param strConditionName string
--- @param tParams table VALUE ("Connected" or "Disconnected") and LOGIC.
--- @return boolean result
function TC.SHELLY_CONNECTED(strConditionName, tParams)
  log:trace("TC.SHELLY_CONNECTED(%s, %s)", strConditionName, tParams)
  local test = Select(tParams, "VALUE") == "Connected"
  if Select(tParams, "LOGIC") == "NOT_EQUAL" then
    return test ~= driver.connection:isConnected()
  end
  return test == driver.connection:isConnected()
end

function EC.Restart_Device()
  log:trace("EC.Restart_Device()")
  if canAct("restarting") then
    system:restart()
  end
end

--- Make this controller the Gen1 device's CoIoT peer. The device then stops multicasting CoIoT, so other systems
--- reading it lose its pushed changes, and it takes the peer at its next restart.
local function useControllerForCoiot()
  if persist:get(GEN_PERSIST_KEY) ~= 1 then
    log:print("Not setting a CoIoT peer: only a Gen1 Shelly has one")
    return
  end
  if not canAct("setting the CoIoT peer", true) then
    return
  end
  log:print(
    "Making this controller the Shelly's CoIoT peer: it stops multicasting, "
      .. "so other systems reading it lose its pushed changes"
  )
  if not driver.connection.gen1:useForCoiot() then
    log:warn("Could not listen for CoIoT, so the Shelly's peer is left as it is")
  end
end

--- Run the action with this label.
--- @param label any
--- @return boolean found Whether it is an action the driver takes.
local function runAction(label)
  for _, action in ipairs(ACTIONS) do
    if action.label == label then
      action.run()
      return true
    end
  end
  return false
end

--- Picking an action runs it, and the list goes back to its idle item so the same action can be picked again.
function OPC.Device_Specific_Actions(propertyValue)
  log:trace("OPC.Device_Specific_Actions('%s')", propertyValue)
  if not gInitialized or IsEmpty(propertyValue) or propertyValue == SELECT_OPTION then
    return
  end
  UpdateProperty(DEVICE_ACTIONS, SELECT_OPTION)
  runAction(propertyValue)
end

function OPC.Firmware_Channel(propertyValue)
  log:trace("OPC.Firmware_Channel('%s')", propertyValue)
  system:setChannel(propertyValue)
end

--- Picking a mode puts the device in it: it restarts, and the driver reads it again and rebuilds its connections.
function OPC.Device_Mode(propertyValue)
  log:trace("OPC.Device_Mode('%s')", propertyValue)
  if not gInitialized or system:modeOf(propertyValue) == system.mode then
    return
  end
  if not canAct("changing mode") then
    UpdateProperty(System.DEVICE_MODE, system:modeLabel())
    return
  end
  system:setMode(propertyValue)
end

--- The output a programming command names, when the driver may act on it.
--- @param params table|nil
--- @return ShellyOutput|nil
local function commandOutput(params)
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not switching: no active license")
    return nil
  end
  --#endif
  local item = outputs:byChoice(params and params.Output)
  if not item then
    log:warn("Not switching: '%s' isn't one of this Shelly's outputs", tostring(params and params.Output))
  end
  return item
end

--- The output commands' Output list: this Shelly's outputs.
--- @param paramName string
--- @return string[]|nil
local function outputChoices(paramName)
  if paramName == "Output" then
    return outputs:choices()
  end
end

GCPL.Turn_Output_On = outputChoices
GCPL.Turn_Output_Off = outputChoices
GCPL.Toggle_Output = outputChoices
GCPL.Turn_Output_On_For = outputChoices

function EC.Turn_Output_On(params)
  log:trace("EC.Turn_Output_On(%s)", params)
  local item = commandOutput(params)
  if item then
    outputs:set(item, true)
  end
end

function EC.Turn_Output_Off(params)
  log:trace("EC.Turn_Output_Off(%s)", params)
  local item = commandOutput(params)
  if item then
    outputs:set(item, false)
  end
end

function EC.Toggle_Output(params)
  log:trace("EC.Toggle_Output(%s)", params)
  local item = commandOutput(params)
  if item then
    outputs:toggle(item)
  end
end

function EC.Turn_Output_On_For(params)
  log:trace("EC.Turn_Output_On_For(%s)", params)
  local item = commandOutput(params)
  if item then
    outputs:set(item, true, tonumber(params.Seconds))
  end
end

--- Make a gas sensor call, when the driver may act and the Shelly has a gas sensor, and its valve when the call needs one.
--- @param doing string What the call does, for the log.
--- @param method string
--- @param needsValve boolean|nil
local function gasCall(doing, method, needsValve)
  if not canAct(doing) then
    return
  end
  if not gas.present then
    log:warn("Not %s: this Shelly has no gas sensor", doing)
    return
  end
  if needsValve and not gas.valve then
    log:warn("Not %s: this Shelly has no valve connected", doing)
    return
  end
  call(method, { id = 0 }):next(nil, function(err)
    log:warn("Could not finish %s: %s", doing, tostring(Select(err, "message")))
  end)
end

--- The Shelly's smoke sensors, by id in order: from their connections, which a sleeping Shelly keeps through a restart.
--- @return integer[]
local function smokeIds()
  local ids = {}
  for key, _ in pairs(sensors.contacts) do
    local id = tointeger(key:match("^smoke:(%d+)$"))
    if id then
      ids[#ids + 1] = id
    end
  end
  table.sort(ids)
  return ids
end

local function muteSmokeAlarm()
  if not canAct("muting the smoke alarm") then
    return
  end
  local ids = smokeIds()
  if #ids == 0 then
    log:warn("Not muting the smoke alarm: this Shelly has no smoke sensor")
    return
  end
  for _, id in ipairs(ids) do
    call("Smoke.Mute", { id = id }):next(nil, function(err)
      log:warn("Could not mute the smoke alarm: %s", tostring(Select(err, "message")))
    end)
  end
end

--- Set the Shelly's energy counters back to zero, then read it again, as it doesn't tell them until it next counts.
local function resetEnergy()
  if not canAct("resetting the energy") then
    return
  end
  local resets = Energy.resets(driver.connection.status)
  local waiting = #resets
  if waiting == 0 then
    log:warn("Not resetting the energy: this Shelly has no energy counter the driver can reset")
    return
  end
  local function done()
    waiting = waiting - 1
    if waiting == 0 and driver.connection:isConnected() then
      driver.connection:refresh()
    end
  end
  log:print("Setting the Shelly's energy counters back to zero")
  for _, reset in ipairs(resets) do
    call(reset.method, reset.params):next(done, function(err)
      log:warn("Could not reset the energy with %s: %s", reset.method, tostring(Select(err, "message")))
      done()
    end)
  end
end

--- @param label string A Flood Alarm Mode item.
local function setFloodAlarmMode(label)
  if canAct("changing the flood alarm mode", true) then
    floodSettings:setMode(label)
  end
end

do
  ACTIONS[#ACTIONS + 1] = {
    label = "Update Firmware",
    has = function()
      return system:offered()
    end,
    run = function()
      EC.Update_Firmware()
    end,
  }
  ACTIONS[#ACTIONS + 1] = {
    label = RESTART_ACTION,
    has = function()
      -- The generation is known once the driver has reached its device, which a blank driver hasn't.
      return not driver.battery.battery and persist:get(GEN_PERSIST_KEY) ~= nil
    end,
    run = function()
      EC.Restart_Device()
    end,
  }
  ACTIONS[#ACTIONS + 1] = {
    label = "Reset Energy",
    has = function()
      return persist:get(GEN_PERSIST_KEY) ~= 1 and #Energy.resets(driver.connection.status) > 0
    end,
    run = resetEnergy,
  }
  ACTIONS[#ACTIONS + 1] = {
    label = "Gen1: Use This Controller for Updates",
    has = function()
      return persist:get(GEN_PERSIST_KEY) == 1
    end,
    run = useControllerForCoiot,
  }
  local function hasDetachableButtons()
    return #lights:attached() > 0 or #lights:detachedByDriver() > 0
  end
  ACTIONS[#ACTIONS + 1] = {
    label = "Detach Buttons from Lights",
    has = function()
      return #lights:attached() > 0
    end,
    listed = hasDetachableButtons,
    run = function()
      if not canAct("detaching the buttons") then
        return
      end
      if #lights:attached() == 0 then
        log:warn("Not detaching the buttons: none are attached to a light")
        return
      end
      lights:detach()
    end,
  }
  ACTIONS[#ACTIONS + 1] = {
    label = "Reattach Buttons to Lights",
    has = function()
      return #lights:detachedByDriver() > 0
    end,
    listed = hasDetachableButtons,
    run = function()
      if not canAct("reattaching the buttons") then
        return
      end
      if #lights:detachedByDriver() == 0 then
        log:warn("Not reattaching the buttons: the driver detached none")
        return
      end
      lights:reattach()
    end,
  }
  local function gasAction(label, doing, method, needsValve)
    ACTIONS[#ACTIONS + 1] = {
      label = label,
      has = function()
        return gas.present and (not needsValve or gas.valve)
      end,
      run = function()
        gasCall(doing, method, needsValve)
      end,
    }
  end
  gasAction("Open Gas Valve", "opening the gas valve", "Valve.Open", true)
  gasAction("Close Gas Valve", "closing the gas valve", "Valve.Close", true)
  gasAction("Start Gas Self Test", "starting the gas self-test", "Gas.SelfTest")
  gasAction("Mute Gas Alarm", "muting the gas alarm", "Gas.Mute")
  gasAction("Unmute Gas Alarm", "unmuting the gas alarm", "Gas.Unmute")
  ACTIONS[#ACTIONS + 1] = {
    label = "Mute Smoke Alarm",
    has = function()
      return #smokeIds() > 0
    end,
    run = muteSmokeAlarm,
  }
  for _, mode in ipairs(FloodSettings.labels()) do
    ACTIONS[#ACTIONS + 1] = {
      label = "Set Flood Alarm Mode to " .. mode,
      has = function()
        return floodSettings:modeLabel() ~= nil
      end,
      run = function()
        setFloodAlarmMode(mode)
      end,
      inProperty = false,
    }
  end
end

function GCPL.Execute_Action(paramName)
  if paramName == "Action" then
    return actionLabels()
  end
end

function EC.Execute_Action(params)
  log:trace("EC.Execute_Action(%s)", params)
  local label = Select(params, "Action")
  if runAction(label) then
    return
  end
  log:warn("Not running '%s': it isn't an action this driver takes", tostring(label))
end

--- Picking a mode puts the Shelly's flood sensor in it; a Shelly that sleeps takes it at its next wake.
function OPC.Flood_Alarm_Mode(propertyValue)
  log:trace("OPC.Flood_Alarm_Mode('%s')", propertyValue)
  if not gInitialized or IsEmpty(propertyValue) or propertyValue == floodSettings:modeLabel() then
    return
  end
  if not canAct("changing the flood alarm mode", true) then
    floodSettings:show()
    return
  end
  floodSettings:setMode(propertyValue)
end

--- A typed time goes to the Shelly's flood sensor at the nearest step it takes; a Shelly that sleeps takes it at its
--- next wake.
function OPC.Flood_Hold_Time(propertyValue)
  log:trace("OPC.Flood_Hold_Time('%s')", propertyValue)
  if not gInitialized or IsEmpty(propertyValue) or floodSettings:hold() == nil then
    return
  end
  if
    FloodSettings.holdOf(propertyValue) == floodSettings:hold() or not canAct("changing the flood hold time", true)
  then
    floodSettings:show()
    return
  end
  floodSettings:setHold(propertyValue)
end

--- The Press Virtual Button command's lists: the device's virtual buttons, and the presses.
function GCPL.Press_Virtual_Button(paramName)
  if paramName == "Button" then
    return virtuals:buttonNames()
  end
  local presses = {}
  for _, p in ipairs(Virtuals.PRESSES) do
    presses[#presses + 1] = p.name
  end
  return presses
end

function EC.Press_Virtual_Button(params)
  log:trace("EC.Press_Virtual_Button(%s)", params)
  if not canAct("pressing a virtual button") then
    return
  end
  local pressed = virtuals:press(Select(params, "Button"), Select(params, "Press"))
  if pressed then
    pressed:next(nil, function(err)
      log:warn("Could not press %s: %s", tostring(Select(params, "Button")), tostring(Select(err, "message")))
    end)
  end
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
