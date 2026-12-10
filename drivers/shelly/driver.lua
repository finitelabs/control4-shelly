--- Shelly: one Shelly device, Gen1 to Gen4, on the local network. It shows the device's outputs, inputs, sensors and
--- meters itself, and owns the suite's companions: a Shelly Light, Shelly Shade or Shelly Thermostat binds to the
--- light, shade or valve connection this driver adds for each (shelly.light_protocol, shelly.shade_protocol,
--- shelly.thermostat_protocol), and each Shelly BLU, found by its address, is sent the reports of the BLU devices the
--- Shelly hears (shelly.blu_protocol). In the OSS build it also updates every driver of the suite.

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
local BluProtocol = require("shelly.blu_protocol")
local Connection = require("shelly.connection")
local Discovery = require("shelly.discovery")
local Finder = require("shelly.finder")
local FloodSettings = require("shelly.flood_settings")
local Gen1 = require("shelly.gen1")
local Gen1Connection = require("shelly.gen1_connection")
local Link = require("shelly.link")
local companions = require("lib.companions")
local Inputs = require("shelly.inputs")
local Lights = require("shelly.lights")
local Meters = require("shelly.meters")
local Gas = require("shelly.gas")
local Outputs = require("shelly.outputs")
local Power = require("shelly.power")
local Sensors = require("shelly.sensors")
local Shades = require("shelly.shades")
local Thermostats = require("shelly.thermostats")
local System = require("shelly.system")
local Virtuals = require("shelly.virtuals")
local PropertyList = require("shelly.property_list")
local updateSettings = require("lib.update-settings")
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
  LOST_CONNECTION = 2,
  FIRMWARE_UPDATE_AVAILABLE = 3,
}

--- Persist keys for the lights, shades, thermostats and BLU devices the last full setup of each gave a companion, as
--- their signature() gave them.
local LIGHTS_SET_UP_KEY = "ShellyLightsSetUp"
local SHADES_SET_UP_KEY = "ShellyShadesSetUp"
local BLU_SET_UP_KEY = "ShellyBluSetUp"
local THERMOSTATS_SET_UP_KEY = "ShellyThermostatsSetUp"

--- Persist key for the MAC of the device this driver is set up for, as 12 lowercase hex digits.
local MAC_PERSIST_KEY = "ShellyMac"
--- The port the device took encrypted connections on, for a unit that accepts only those.
local TLS_PORT_PERSIST_KEY = "ShellyTlsPort"
--- The device's generation, once known: 1 for Gen1, which the driver reads over HTTP.
local GEN_PERSIST_KEY = "ShellyGen"
--- The device's dynamic components' keys and config, with its MAC, for the first sync after a restart.
local COMPONENTS_PERSIST_KEY = "ShellyComponents"

--- Where a Gen1 device's CoIoT datagrams arrive: a UDP port of this driver's own, the first free one from
--- COIOT_BASE_PORT plus the driver's id modulo COIOT_PORT_SPAN, so drivers on one controller don't collide.
local COIOT_LISTENER = "shelly-coiot"
local COIOT_BASE_PORT = 45000
local COIOT_PORT_SPAN = 1000
local COIOT_PORT_TRIES = 5
--- The port a Gen1 device sends CoIoT from.
local COIOT_DEVICE_PORT = 5683
local gCoiotPort = nil
local closeCoiot
local showDeviceActions
local lights

--- Apply what the device's saved generation decides. Username and CoIoT Peer show only for a Gen1 device, the one
--- generation with a login name that can change and with CoIoT. A Gen1 light fades for at most 5 s, which its Shelly
--- Light offers and times its ramps by, and changes at once on a 0 fade; a later one refuses any fade under 0.5 s.
local function applyGen()
  local gen1 = persist:get(GEN_PERSIST_KEY) == 1
  SetPropertyVisible("Username", gen1)
  SetPropertyVisible("CoIoT Peer", gen1)
  lights.maxFadeMs = gen1 and Gen1.MAX_TRANSITION_MS or nil
  lights.minFadeMs = gen1 and 0 or Lights.MIN_FADE_MS
  if showDeviceActions then
    showDeviceActions()
  end
end

--- Save the device's generation, or forget it, and apply it, so nothing that follows from it waits for the device to
--- be asked again.
--- @param gen integer|nil nil for a device not known yet.
local function keepGen(gen)
  persist:set(GEN_PERSIST_KEY, gen)
  applyGen()
end

--- The picker of found devices, and its idle item, so the same device can be picked again.
local DEVICE = "Device"
local SELECT_OPTION = "(Select)"
local REFRESH_OPTION = " --  Refresh List"
local SEARCHING_OPTION = " --  Searching..."

--- The picker of BLU devices the last scan found, and the key for one that encrypts its reports.
local BLU_DEVICE = "BLU Device"
local BLU_KEY = "BLU Key"

--- BLU Device lists each device the Shelly has, marked HOSTED_MARK, and each one the last scan found that it doesn't,
--- marked FOUND_MARK; picking one removes or adds it. Scan starts a scan, which shows Scanning until it's done; Stop
--- Scan ends it early and lists what it found, and Abort Scan ends it and lists nothing new.
local SCAN_OPTION = " --  Scan"
local SCANNING_OPTION = " --  Scanning..."
local STOP_SCAN_OPTION = " --  Stop Scan"
local ABORT_SCAN_OPTION = " --  Abort Scan"
local HOSTED_MARK = "[X] "
local FOUND_MARK = "[  ] "

--- The BLU devices the last scan found, by the item BLU Device shows for each.
--- @type table<string, BluFound>
local gBluFound = {}

--- The BLU devices the Shelly has, by the item BLU Device shows for each.
--- @type table<string, BluHosted>
local gBluHosted = {}

--- Shows the Shelly's BLU devices and what a scan found in BLU Device; set where it's defined, below.
local showBluList

--- Show BLU Device and BLU Key, and their group, only on a Shelly that can host BLU devices.
--- @param shown boolean
local function showBluProperties(shown)
  C4:SetPropertyAttribs("BLU", shown and 0 or 1)
  SetPropertyVisible(BLU_DEVICE, shown)
  SetPropertyVisible(BLU_KEY, shown)
end

--- While the device cannot be reached, how often to look for it at another address: first after
--- FOLLOW_FIRST_MS, then twice as long each time, up to FOLLOW_MAX_MS.
local FOLLOW_FIRST_MS = 30 * ONE_SECOND
local FOLLOW_MAX_MS = 10 * ONE_MINUTE
local FOLLOW_TIMER = "ShellyFollow"

--- The devices the last search found, by the item Device shows for each.
--- @type table<string, ShellyFound>
local gFound = {}

--- Whether the device stopped answering at its address, so the driver looks for it elsewhere.
local gLost = false

--- Whether the follow timer runs.
local gFollowing = false

--- How long until the next follow search.
local gFollowDelay = FOLLOW_FIRST_MS

--- The name each device gave when last asked, by key, for searches that don't ask.
--- @type table<string, string>
local gNames = {}

--- Whether a different Shelly than the driver's answered at its address, so the driver stopped
--- talking to it.
local gWrongDevice = false

local startFollowing, stopFollowing, connectDevice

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

--- @param mac string 12 hex digits.
--- @return string mac As 02:00:00:00:C0:DE.
local function macDisplay(mac)
  return (mac:upper():gsub("(%x%x)", "%1:"):sub(1, -2))
end

--- Remember the MAC of the device that answered, when the driver has none yet.
--- @param info table|nil Shelly.GetDeviceInfo's result.
--- @return string|nil other The MAC of a different device than the one remembered, when one answered.
local function learnMac(info)
  local mac = Discovery.macOf(info and info.mac)
  if not mac then
    return nil
  end
  local remembered = persist:get(MAC_PERSIST_KEY)
  if IsEmpty(remembered) then
    persist:set(MAC_PERSIST_KEY, mac)
  elseif remembered ~= mac then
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

--- The actions Device Specific Actions lists, each only while it applies to this Shelly.
local DEVICE_ACTIONS = "Device Specific Actions"
local UPDATE_FIRMWARE_ACTION = "Update Firmware"
local RESTART_ACTION = "Restart Device"
local COIOT_ACTION = "Gen1: Use This Controller for Updates"
local DETACH_ACTION = "Detach Buttons from Lights"
local REATTACH_ACTION = "Reattach Buttons to Lights"

--- Online, or the license's state, which Driver Status shows in place of the device's.
local gDriverStatus = nil

--- How the device answers, as Driver Status shows it while the driver is Online.
local gConnectionStatus = nil

--- Whether the device has settings it applies only once restarted.
local gRestartNeeded = false

local connection
local setUpDue
local groupRemoved
local GROUPS

local outputs = Outputs:new(function(method, params)
  return connection:call(method, params)
end, function()
  return connection:isConnected()
end)
local inputs = Inputs:new()
lights = Lights:new(function(method, params)
  return connection:call(method, params)
end, function()
  return connection:isConnected()
end, function(key, status)
  connection:apply("NotifyFullStatus", { [key] = status })
end)
local shades = Shades:new(function(method, params)
  return connection:call(method, params)
end, function()
  return connection:isConnected()
end)
local thermostats = Thermostats:new(function(method, params)
  return connection:call(method, params)
end, function()
  return connection:isConnected()
end)
local sensors = Sensors:new()
local floodSettings = FloodSettings:new(function(method, params)
  return connection:call(method, params)
end, function()
  return connection:isConnected()
end)
local blu = Blu:new(function(method, params)
  return connection:call(method, params)
end)
local meters = Meters:new()
local gas = Gas:new()
local virtuals = Virtuals:new(function(method, params)
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    return deferred.new():reject({ message = "no active license" })
  end
  --#endif
  return connection:call(method, params)
end)
local system = System:new(function(method, params)
  return connection:call(method, params)
end, function()
  C4:FireEventByID(EVENT.FIRMWARE_UPDATE_AVAILABLE)
end)
local power = Power:new(function()
  return gInitialized == true
end)
local battery

--- List what Device Specific Actions can do for this Shelly now, and hide it when that is nothing.
function showDeviceActions()
  if not battery then
    return
  end
  local items = { SELECT_OPTION }
  if system:offered() then
    items[#items + 1] = UPDATE_FIRMWARE_ACTION
  end
  -- The generation is known once the driver has reached its device, which a blank driver hasn't.
  if not battery.battery and persist:get(GEN_PERSIST_KEY) ~= nil then
    items[#items + 1] = RESTART_ACTION
  end
  if persist:get(GEN_PERSIST_KEY) == 1 then
    items[#items + 1] = COIOT_ACTION
  end
  if #lights:attached() > 0 then
    items[#items + 1] = DETACH_ACTION
  end
  if #lights:detachedByDriver() > 0 then
    items[#items + 1] = REATTACH_ACTION
  end
  PropertyList.show(DEVICE_ACTIONS, items, SELECT_OPTION)
  SetPropertyVisible(DEVICE_ACTIONS, #items > 1)
end
system.onShown = showDeviceActions

--- Show Driver Status: the license's state, or else how the device answers, with the restart it waits for.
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
  if gRestartNeeded and (shown == Connection.STATUS.CONNECTED or shown == Connection.STATUS.SLEEPING) then
    local how = battery.battery and "restart the Shelly" or string.format("'%s'", RESTART_ACTION)
    shown = string.format("%s: restart needed (%s to apply)", shown, how)
  end
  UpdateProperty("Driver Status", shown)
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

local callbacks = {
  onStatus = function(text, connected)
    if text == Connection.STATUS.SLEEPING and battery.failure then
      text = battery.failure
    end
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
    local other = learnMac(conn.info)
    if other then
      -- The driver's device may have moved, and this one taken its address.
      log:warn("A different Shelly (%s) answers at %s; looking for this driver's", other, ipAddress())
      gWrongDevice = true
      conn:stop()
      showConnectionStatus(string.format(WRONG_DEVICE_STATUS, macDisplay(other)))
      gLost = true
      startFollowing()
      return
    end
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
    system:sync(conn.info, conn.config, conn.status, connected)
    outputs:sync(conn.config, conn.status)
    inputs:sync(conn.config, conn.status)
    power:sync(conn.config, conn.status)
    meters:sync(conn.config, conn.status)
    gas:sync(conn.config, conn.status)
    sensors:sync(conn.config, conn.status)
    floodSettings:sync(conn.config)
    blu:sync(conn.config, conn.status)
    showBluList(blu.found)
    showBluProperties(conn.config.bthome ~= nil and not system.zigbee)
    lights:sync(conn.config, conn.status)
    if shades:sync(conn.config, conn.status) then
      groupRemoved(GROUPS[2])
    end
    if thermostats:sync(conn.config, conn.status) then
      groupRemoved(GROUPS[4])
    end
    setUpDue(true)
    if connected then
      C4:FireEventByID(EVENT.CONNECTED)
    end
    battery:synced(conn, connected)
    showDeviceActions()
  end,
  onChange = function(key, status)
    if key == "wifi" then
      showSignal(status)
    elseif key == "sys" then
      showRestartNeeded(Select(status, "restart_required"))
    end
    system:changed(key, status)
    outputs:changed(key, status)
    inputs:changed(key, status)
    power:changed(key, status)
    meters:changed(key, status)
    gas:changed(key, status)
    sensors:changed(key, status)
    blu:changed(key, status)
    lights:changed(key, status)
    virtuals:changed(key, status)
    thermostats:changed(key, status)
    if shades:changed(key, status) then
      if shades:sync(connection.config, connection.status) then
        groupRemoved(GROUPS[2])
      end
      setUpDue(false)
    end
  end,
  onComponents = function(conn)
    virtuals:sync(conn.components)
    local kept = {}
    for _, component in ipairs(conn.components) do
      kept[#kept + 1] = { key = component.key, config = component.config }
    end
    persist:set(COMPONENTS_PERSIST_KEY, { mac = conn.componentsMac, components = kept })
  end,
  onEvent = function(event)
    battery:event(event)
    if event.event == "config_changed" then
      if event.component == "sys" and event.restart_required == true then
        showRestartNeeded(true)
      end
      connection:reloadConfig()
    elseif event.component == "sys" and (event.event == "component_added" or event.event == "component_removed") then
      connection:loadComponents()
    elseif not system:event(event) and not blu:event(event) and not virtuals:event(event) then
      inputs:event(event)
    end
  end,
  onLost = function()
    UpdateProperty("Encrypted Connection", "No")
    blu:lost()
    lights:lost()
    shades:lost()
    thermostats:lost()
    if not gWrongDevice and not battery.battery then
      C4:FireEventByID(EVENT.LOST_CONNECTION)
    end
  end,
  onHeard = function()
    thermostats:heard()
  end,
}

--- Stop listening for CoIoT.
function closeCoiot()
  if gCoiotPort then
    pcall(function()
      C4:DestroyServer(gCoiotPort)
    end)
    log:debug("Stopped listening for CoIoT on port %d", gCoiotPort)
    gCoiotPort = nil
  end
end

--- The CoIoT peer a Gen1 device should send to: this controller, on the driver's own UDP port.
--- @return string|nil peer As 192.0.2.1:45123, or nil when no port could be opened.
local function coiotPeer()
  if not gCoiotPort then
    local first = COIOT_BASE_PORT + (tointeger(C4:GetDeviceID()) or 0) % COIOT_PORT_SPAN
    for port = first, first + COIOT_PORT_TRIES - 1 do
      local ok, err = C4:CreateServer(port, "", true, COIOT_LISTENER)
      if ok then
        gCoiotPort = port
        break
      end
      log:debug("No CoIoT listener on port %d: %s", port, tostring(err))
    end
    if not gCoiotPort then
      log:warn(
        "Could not listen for CoIoT; the Gen1 Shelly is read every %d seconds",
        Gen1Connection.POLL_MS / ONE_SECOND
      )
      return nil
    end
  end
  return string.format("%s:%d", C4:GetControllerNetworkAddress(), gCoiotPort)
end

--- @param extra table
--- @return table
local function withCallbacks(extra)
  for k, v in pairs(callbacks) do
    extra[k] = v
  end
  return extra
end

local gen2 = Connection:new(withCallbacks({ src = "c4-shelly-" .. C4:GetDeviceID(), timerPrefix = "Shelly" }))
local keptComponents = persist:get(COMPONENTS_PERSIST_KEY)
gen2:restoreComponents(Select(keptComponents, "mac"), Select(keptComponents, "components"))

connection = Link:new({
  gen2 = gen2,
  gen1 = Gen1Connection:new(withCallbacks({
    timerPrefix = "ShellyGen1",
    coiotPeer = coiotPeer,
    -- The device's MAC before the connection has read it, as after a driver restart.
    knownMac = function()
      return persist:get(MAC_PERSIST_KEY)
    end,
    onPeer = function(text)
      UpdateProperty("CoIoT Peer", text)
    end,
    actionUrl = function()
      if not battery:serve(true) then
        return nil
      end
      return battery:base() .. Gen1Connection.ACTION_PATH .. "?k=" .. battery:key()
    end,
  })),
  timerPrefix = "Shelly",
  onStatus = callbacks.onStatus,
  onGen = function(gen)
    keepGen(gen)
    if gen ~= 1 then
      battery:serve(false)
      closeCoiot()
    end
  end,
})

battery = Battery:new({
  connection = connection,
  owner = C4:GetDeviceID(),
  controllerAddress = function()
    return C4:GetControllerNetworkAddress()
  end,
  deviceAddress = ipAddress,
  onFailure = showConnectionStatus,
  onOther = function(path, params, address)
    if path ~= Gen1Connection.ACTION_PATH then
      return false
    end
    -- The generation kept, as a call may come at a restart before the connection is set up.
    if persist:get(GEN_PERSIST_KEY) == 1 then
      connection.gen1:report(params)
    end
    -- A device that sleeps can't be looked for on the network, so a call with the driver's key tells where it is.
    battery:follow(address)
    connection:wake()
    return true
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

function connectDevice()
  log:trace("connectDevice()")
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not connecting: no active license")
    return
  end
  --#endif
  gWrongDevice = false
  connection:configure(
    Properties["IP Address"],
    Properties["Password"],
    persist:get(TLS_PORT_PERSIST_KEY),
    tointeger(persist:get(GEN_PERSIST_KEY)),
    Properties["Username"]
  )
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
    if device.mac == mac then
      if device.ip ~= ip or gWrongDevice then
        -- How it answers where it is now, as the search saw it; a plain try that's redirected finds it otherwise.
        keepTlsPort(device.tlsPort or (device.port == 443 and 443 or nil))
      end
      keepGen(device.gen)
      if device.ip ~= ip then
        log:info("The Shelly answers at %s now; following it", device.ip)
        UpdateProperty("IP Address", device.ip)
        connectDevice()
      elseif gWrongDevice then
        log:info("The Shelly answers at %s again", ip)
        connectDevice()
      end
      return
    end
  end
end

--- Look for Shellys, show them in Device, and follow the driver's device.
--- @param names boolean|nil false skips asking each device its name, as following needs only MACs.
--- @return Deferred<ShellyFound[], nil> found What the search found, empty when it failed.
local function search(names)
  return Discovery.search({ names = names ~= false }):next(function(found)
    showFound(found)
    follow(found)
    return found
  end, function(err)
    log:warn("Could not look for Shellys: %s", tostring(err))
    return {}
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
    showFound(found)
    log:print("Found %d Shelly device(s); Device lists each one no other Shelly driver uses", #found)
  end)
end

function stopFollowing()
  gFollowing = false
  CancelTimer(FOLLOW_TIMER)
end

--- Search for the driver's device, and schedule the next search further out.
local function followTick()
  search(false)
  SetTimer(FOLLOW_TIMER, gFollowDelay, followTick)
  gFollowDelay = math.min(gFollowDelay * 2, FOLLOW_MAX_MS)
end

--- Look for the driver's device now, and again with a growing wait while it cannot be reached.
function startFollowing()
  if gFollowing or IsEmpty(persist:get(MAC_PERSIST_KEY)) then
    return
  end
  gFollowing = true
  gFollowDelay = FOLLOW_FIRST_MS
  followTick()
end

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
  -- A device connection's close timer dies with the old run on an update, so its 6100-6199 address can stay set.
  -- An empty host frees it: Director refills an address cleared any other way, and unlike a disconnect it fires no
  -- offline handler.
  for i = 6100, 6199 do
    local address = C4:GetBindingAddress(i)
    if address ~= nil and address ~= "" then
      pcall(C4.CreateNetworkConnection, C4, i, "")
    end
  end
  log:trace("OnDriverInit()")
  bindings:restoreBindings()
  values:restoreValues()
  virtuals:restore()
  outputs:restore()
  inputs:restore()
  sensors:restore()
  floodSettings:restore()
  gas:restore()
  blu:restore()
  showBluProperties(next(bindings:getDynamicBindings(Blu.NAMESPACE)) ~= nil)
  lights:restore()
  shades:restore()
  thermostats:restore()
  power:hideLevels()
  battery:restore()
  applyGen()
  -- Shown once the device is read, on one that has modes or Zigbee.
  SetPropertyVisible(System.DEVICE_MODE, false)
  SetPropertyVisible(System.ZIGBEE, false)
end

function OnDriverDestroyed()
  log:trace("OnDriverDestroyed()")
  stopFollowing()
  Discovery.stop()
  connection:stop()
  battery:stop()
  closeCoiot()
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end
  events:restoreEvents()
  showBluList(blu.found)

  -- Fire OnPropertyChanged once per property to set initial globals. The router runs each
  -- handler in its own xpcall and reports a failure itself, so one property's error doesn't
  -- stop the rest.
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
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
  drivercentral:startGate(function(licensed)
    showDriverStatus(licensed and "Online" or drivercentral.UNLICENSED_STATUS)
    if licensed then
      battery:restore()
      start()
    else
      stopFollowing()
      connection:stop()
      battery:stop()
      closeCoiot()
    end
  end)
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
    persist:delete(MAC_PERSIST_KEY)
    persist:delete(TLS_PORT_PERSIST_KEY)
    keepGen(nil)
    Lights.forgetInputModes()
    floodSettings:forget()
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
  if device.mac ~= persist:get(MAC_PERSIST_KEY) then
    Lights.forgetInputModes()
    floodSettings:forget()
  end
  if device.mac then
    persist:set(MAC_PERSIST_KEY, device.mac)
  else
    persist:delete(MAC_PERSIST_KEY)
  end
  keepTlsPort(device.tlsPort)
  keepGen(device.gen)
  gLost = false
  stopFollowing()
  UpdateProperty("IP Address", device.ip)
  connectDevice()
end

function OPC.Webhook_Port(propertyValue)
  log:trace("OPC.Webhook_Port('%s')", propertyValue)
  battery:setPort(propertyValue)
end

function OnServerStatusChanged(nPort, strStatus)
  log:debug("OnServerStatusChanged(%s, %s)", nPort, strStatus)
  battery:serverStatus(tonumber(nPort), strStatus)
end

function OnServerConnectionStatusChanged(nHandle, nPort, strStatus)
  battery.listener:connection(nHandle, strStatus)
end

--- Whether data arrived on the CoIoT listener. A controller that passes no identifier gives the port; whether that is
--- the listener's or the device's own CoIoT port, 5683, a webhook's HTTP request is never CoIoT.
--- @return boolean
local function isCoiot(data, port, identifier)
  if identifier ~= nil then
    return identifier == COIOT_LISTENER
  end
  port = tointeger(port)
  return gCoiotPort ~= nil
    and (port == gCoiotPort or port == COIOT_DEVICE_PORT)
    and not tostring(data or ""):match("^%u+ ")
end

function OnServerDataIn(nHandle, strData, strClientAddress, strPort, identifier)
  if identifier == Discovery.LISTENER then
    Discovery.heard(strData, strClientAddress, strPort)
    return
  end
  if isCoiot(strData, strPort, identifier) then
    connection.gen1:coiot(strData, strClientAddress)
    return
  end
  battery.listener:data(nHandle, strData, strClientAddress)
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

--- Look for Shellys and add a driver, in this driver's room, for each Gen2 or later one the
--- project doesn't have yet.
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

--- Show the Shelly's BLU devices and what the last scan found in BLU Device, unless a scan runs.
--- @param found BluFound[]
function showBluList(found)
  if blu.scanning then
    return
  end
  gBluFound, gBluHosted = {}, {}
  local hosted = {}
  for _, device in pairs(blu.devices) do
    hosted[#hosted + 1] = device
  end
  table.sort(hosted, function(a, b)
    return a.name == b.name and a.addr < b.addr or a.name < b.name
  end)
  local items = { SELECT_OPTION, SCAN_OPTION }
  for _, device in ipairs(hosted) do
    local item = HOSTED_MARK .. Blu.itemOf(device)
    gBluHosted[item] = device
    items[#items + 1] = item
  end
  for _, device in ipairs(found) do
    local item = FOUND_MARK .. Blu.itemOf(device)
    if not gBluFound[item] then
      gBluFound[item] = device
      items[#items + 1] = item
    end
  end
  PropertyList.show(BLU_DEVICE, items, SELECT_OPTION)
end

--- Show BLU Device as scanning, with its Stop Scan and Abort Scan options.
local function showScanning()
  PropertyList.show(BLU_DEVICE, { SCANNING_OPTION, STOP_SCAN_OPTION, ABORT_SCAN_OPTION }, SCANNING_OPTION)
end

--- Have the Shelly look for BLU devices nearby, and list the ones it doesn't have yet in BLU Device.
local function scanForBlu()
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not looking for BLU devices: no active license")
    return
  end
  --#endif
  if not connection:isConnected() then
    log:print("Connect to the Shelly first; it looks for the BLU devices")
    return
  end
  if system.zigbee then
    log:print(
      "This Shelly runs Zigbee, which turns off its Bluetooth gateway; turn Zigbee off in the Shelly app to add BLU devices"
    )
    return
  end
  blu
    :scan(function(found, aborted)
      showBluList(found)
      if aborted then
        log:print("Stopped looking for BLU devices; nothing is listed")
      elseif #found == 0 then
        log:print("Found no BLU devices the Shelly doesn't have yet")
      else
        log:print("Found %d BLU device(s); pick one in BLU Device to add it", #found)
      end
    end)
    :next(nil, function(reason)
      showBluList(blu.found)
      log:print("%s", tostring(reason))
    end)
  if blu.scanning then
    showScanning()
    log:print(
      "Looking for BLU devices for %d seconds; put each one in its pairing mode so it keeps sending",
      Blu.SCAN_SECONDS
    )
  end
end

--- Picking a found BLU device adds it to the Shelly, with BLU Key for one that encrypts its reports; picking one the
--- Shelly has removes it.
function OPC.BLU_Device(propertyValue)
  log:trace("OPC.BLU_Device('%s')", propertyValue)
  if not gInitialized or IsEmpty(propertyValue) or propertyValue == SELECT_OPTION then
    return
  end
  if propertyValue == STOP_SCAN_OPTION or propertyValue == ABORT_SCAN_OPTION then
    if not blu:stopScan(propertyValue == ABORT_SCAN_OPTION) then
      showBluList(blu.found)
    end
    return
  elseif blu.scanning then
    UpdateProperty(BLU_DEVICE, SCANNING_OPTION)
    return
  end
  UpdateProperty(BLU_DEVICE, SELECT_OPTION)
  if propertyValue == SCAN_OPTION then
    scanForBlu()
    return
  end
  local hosted = gBluHosted[propertyValue]
  if hosted then
    blu:remove(hosted):next(function()
      log:print("Removed %s from the Shelly", hosted.name)
      connection:loadComponents()
    end, function(reason)
      log:print("%s", tostring(reason))
    end)
    return
  end
  local found = gBluFound[propertyValue]
  if not found then
    return
  end
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not adding: no active license")
    return
  end
  --#endif
  -- The key is for this one device: it doesn't stay for the next, added or not.
  local bluKey = found.encrypted and Properties[BLU_KEY] or nil
  UpdateProperty(BLU_KEY, "")
  blu:add(found, bluKey):next(function(key)
    log:print("Added %s as %s", Blu.itemOf(found), tostring(key))
    showBluList(blu.found)
    connection:reloadConfig()
    connection:refresh()
  end, function(reason)
    log:print("%s", tostring(reason))
  end)
end

OPC.suppressDebug[BLU_KEY] = true
function OPC.BLU_Key(propertyValue)
  log:trace("OPC.BLU_Key('%s')", not IsEmpty(propertyValue) and "****" or "")
end

--- The companions the driver gives the device's parts. Each group is set up once its parts are first known and again
--- when they change, as its signature() tells, and remembered under its key once every part has a companion.
GROUPS = {
  { parts = lights, key = LIGHTS_SET_UP_KEY, noun = "light", plural = "lights", Plural = "Lights" },
  { parts = shades, key = SHADES_SET_UP_KEY, noun = "shade", plural = "shades", Plural = "Shades" },
  -- No spares: one bound to nothing may be another device's, its Shelly driver gone.
  {
    parts = blu,
    key = BLU_SET_UP_KEY,
    noun = "BLU device",
    plural = "BLU devices",
    Plural = "BLU devices",
    spares = false,
  },
  {
    parts = thermostats,
    key = THERMOSTATS_SET_UP_KEY,
    noun = "thermostat",
    plural = "thermostats",
    Plural = "Thermostats",
  },
}

--- Give each of a group's parts a companion: the one it had, one in this room bound to nothing, or a new one. One
--- setup runs at a time; the next group due, or asked for, runs once it ends.
--- @param group table One of GROUPS.
local function setUp(group)
  if companions.running then
    return
  end
  group.asked = nil
  local signature = group.parts:signature()
  -- A setup that fails runs again at the next sync, not straight away.
  group.tried = signature
  local needs = group.parts:needs(C4:GetDeviceDisplayName(C4:GetDeviceID()) or "Shelly")
  if #needs == 0 then
    persist:set(group.key, signature)
    log:print("This Shelly has no %s to set up", group.plural)
    setUpDue(false)
    return
  end
  log:print("Setting up %d %s(s)", #needs, group.noun)
  local removals = group.removals
  companions:setup(needs, { spares = group.spares ~= false and "room" or nil }):next(function(result)
    log:print(
      "%s set up: %d already bound, %d bound again, %d taken from this room, %d added, %d failed",
      group.Plural,
      result.kept,
      result.rebound,
      result.spares,
      result.added,
      result.failed
    )
    if #result.missing > 0 then
      log:warn("The controller has no %s, so no %s was added", table.concat(result.missing, ", "), group.noun)
    elseif result.failed == 0 and group.removals == removals then
      -- A connection that went while this ran took its binding, so the next setUpDue runs the group again.
      persist:set(group.key, signature)
    end
    -- A sync while this setup ran found it running and set nothing up.
    setUpDue(false)
  end, function(err)
    log:warn("Could not set up %s: %s", group.plural, tostring(err))
    setUpDue(false)
  end)
end

--- Set up the first group whose parts changed since its last full setup, once the driver has started.
--- @param synced boolean The device was just read: a group whose setup failed is tried again.
function setUpDue(synced)
  if not gInitialized then
    return
  end
  for _, group in ipairs(GROUPS) do
    if synced then
      group.tried = nil
    end
  end
  if companions.running then
    return
  end
  for _, group in ipairs(GROUPS) do
    local signature = group.parts:signature()
    if group.asked or (signature ~= persist:get(group.key, "") and signature ~= group.tried) then
      setUp(group)
      return
    end
  end
end

--- A group's connection went with its binding, so the group needs a setup even if the same one comes back first,
--- or while its own setup runs.
--- @param group table One of GROUPS.
function groupRemoved(group)
  persist:delete(group.key)
  group.tried = nil
  group.removals = (group.removals or 0) + 1
end

--- Set up every group whose device has parts, on asking. Setup also runs on its own after each sync, so this is for
--- when a companion was removed or bound to something else by hand.
function EC.Set_Up_Connected_Devices()
  log:trace("EC.Set_Up_Connected_Devices()")
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    log:warn("Not setting up connected devices: no active license")
    return
  end
  --#endif
  local due = {}
  for _, group in ipairs(GROUPS) do
    if group.parts:signature() ~= "" then
      due[#due + 1] = group
    end
  end
  if #due == 0 then
    if connection:isConnected() then
      log:print("This Shelly has nothing to set up")
    else
      log:print("Connect to the Shelly first, so the driver knows its parts")
    end
    return
  end
  for _, group in ipairs(due) do
    group.asked = true
  end
  if companions.running then
    log:print("A setup is already running; the connected devices will follow")
    return
  end
  setUpDue(false)
end

--- A Shelly BLU started and asks after its device.
EC[BluProtocol.ASK] = function(params)
  log:trace("EC.%s(%s)", BluProtocol.ASK, params)
  blu:ask(BluProtocol.read(params))
end

--- A Shelly BLU let go of a device's connection, being another device's: set the BLU devices up again soon, after the
--- Shelly driver that has that device binds it.
EC[BluProtocol.REFUSED] = function(params)
  log:trace("EC.%s(%s)", BluProtocol.REFUSED, params)
  if blu:refused(BluProtocol.read(params)) then
    SetTimer("ShellyBluRetry", 5 * ONE_SECOND, function()
      GROUPS[3].asked = true
      setUpDue(false)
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
  if not connection:isConnected() then
    answer("offline")
    return
  end
  if system.zigbee or Select(connection, "config", "bthome") == nil then
    answer("can't host")
    return
  end
  blu:spread(addr):next(function(result)
    showBluList(blu.found)
    if result == "added" then
      log:print("Added the BLU device %s, as its Shelly BLU asked", addr)
      connection:reloadConfig()
      connection:refresh()
    end
    answer(result)
  end)
  if blu.scanning then
    showScanning()
    log:print("Looking for the BLU device %s for %d seconds, as its Shelly BLU asked", addr, Blu.SCAN_SECONDS)
  end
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
  connection:refresh()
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
  if not connection:isConnected() and not (whileAsleep and battery.battery) then
    log:print("Not %s: the Shelly isn't connected", doing)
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

--- Tests whether the driver is connected to its Shelly, the state its Connected and Lost Connection events report.
--- @param strConditionName string
--- @param tParams table VALUE ("Connected" or "Disconnected") and LOGIC.
--- @return boolean result
function TC.SHELLY_CONNECTED(strConditionName, tParams)
  log:trace("TC.SHELLY_CONNECTED(%s, %s)", strConditionName, tParams)
  local test = Select(tParams, "VALUE") == "Connected"
  if Select(tParams, "LOGIC") == "NOT_EQUAL" then
    return test ~= connection:isConnected()
  end
  return test == connection:isConnected()
end

function EC.Restart_Device()
  log:trace("EC.Restart_Device()")
  if canAct("restarting") then
    system:restart()
  end
end

--- Make this controller the Gen1 device's CoIoT peer. The device then stops multicasting CoIoT, so other systems
--- reading it lose its pushed changes, and it takes the peer at its next restart.
function EC.Gen1_Use_This_Controller_for_Updates()
  log:trace("EC.Gen1_Use_This_Controller_for_Updates()")
  if persist:get(GEN_PERSIST_KEY) ~= 1 then
    log:print("Not setting a CoIoT peer: only a Gen1 Shelly has one")
    return
  end
  if not canAct("setting the CoIoT peer", true) then
    return
  end
  log:print(
    "Making this controller the Shelly's CoIoT peer: it stops multicasting, so other systems reading it lose its pushed changes"
  )
  if not connection.gen1:useForCoiot() then
    log:warn("Could not listen for CoIoT, so the Shelly's peer is left as it is")
  end
end

--- Picking an action runs it, and the list goes back to its idle item so the same action can be picked again.
function OPC.Device_Specific_Actions(propertyValue)
  log:trace("OPC.Device_Specific_Actions('%s')", propertyValue)
  if not gInitialized or IsEmpty(propertyValue) or propertyValue == SELECT_OPTION then
    return
  end
  UpdateProperty(DEVICE_ACTIONS, SELECT_OPTION)
  if propertyValue == UPDATE_FIRMWARE_ACTION then
    EC.Update_Firmware()
  elseif propertyValue == RESTART_ACTION then
    EC.Restart_Device()
  elseif propertyValue == COIOT_ACTION then
    EC.Gen1_Use_This_Controller_for_Updates()
  elseif propertyValue == DETACH_ACTION then
    if canAct("detaching the buttons") then
      lights:detach()
    end
  elseif propertyValue == REATTACH_ACTION then
    if canAct("reattaching the buttons") then
      lights:reattach()
    end
  end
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
  local item = outputs:byNumber(params and params.Output)
  if not item then
    log:warn("This Shelly has no output %s", tostring(params and params.Output))
  end
  return item
end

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

--- Make a gas sensor call, when the driver may act and the Shelly has a gas sensor.
--- @param doing string What the call does, for the log.
--- @param method string
local function gasCall(doing, method)
  if not canAct(doing) then
    return
  end
  if not gas.present then
    log:warn("Not %s: this Shelly has no gas sensor", doing)
    return
  end
  connection:call(method, { id = 0 }):next(nil, function(err)
    log:warn("Could not finish %s: %s", doing, tostring(Select(err, "message")))
  end)
end

function EC.Open_Gas_Valve()
  log:trace("EC.Open_Gas_Valve()")
  gasCall("opening the gas valve", "Valve.Open")
end

function EC.Close_Gas_Valve()
  log:trace("EC.Close_Gas_Valve()")
  gasCall("closing the gas valve", "Valve.Close")
end

function EC.Start_Gas_Self_Test()
  log:trace("EC.Start_Gas_Self_Test()")
  gasCall("starting the gas self-test", "Gas.SelfTest")
end

function EC.Mute_Smoke_Alarm()
  log:trace("EC.Mute_Smoke_Alarm()")
  if not canAct("muting the smoke alarm") then
    return
  end
  local ids = {}
  for key, _ in pairs(Select(connection, "status") or {}) do
    local id = tointeger(key:match("^smoke:(%d+)$"))
    if id then
      ids[#ids + 1] = id
    end
  end
  if #ids == 0 then
    log:warn("Not muting the smoke alarm: this Shelly has no smoke sensor")
    return
  end
  table.sort(ids)
  for _, id in ipairs(ids) do
    connection:call("Smoke.Mute", { id = id }):next(nil, function(err)
      log:warn("Could not mute the smoke alarm: %s", tostring(Select(err, "message")))
    end)
  end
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

function EC.Set_Flood_Alarm_Mode(params)
  log:trace("EC.Set_Flood_Alarm_Mode(%s)", params)
  if canAct("changing the flood alarm mode", true) then
    floodSettings:setMode(Select(params, "Mode"))
  end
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
GCPL = GCPL or {}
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

function EC.Mute_Gas_Alarm()
  log:trace("EC.Mute_Gas_Alarm()")
  gasCall("muting the gas alarm", "Gas.Mute")
end

function EC.Unmute_Gas_Alarm()
  log:trace("EC.Unmute_Gas_Alarm()")
  gasCall("unmuting the gas alarm", "Gas.Unmute")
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
