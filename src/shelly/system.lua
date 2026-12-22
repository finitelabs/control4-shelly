--- The Shelly as a whole: its firmware and updates, Restart, its mode (profile), and Zigbee.
---
--- An update, a restart or a mode change runs only from an action or a property a person sets, but for one restart: a
--- device that still asks for one after an update the driver started gets it, unless it sleeps. A mode change and an
--- update both restart the device; the connection then reads it again in full, and each part of the driver rebuilds
--- from what it finds.

local log = require("lib.logging")
local persist = require("lib.persist")
local PropertyList = require("shelly.property_list")

require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
require("lib.utils")

--- Persist key for the last version offered, so one already told isn't told again after a driver restart.
local ANNOUNCED_PERSIST_KEY = "ShellyFirmwareAnnounced"

--- Persist key for the device's version and what it offers, shown again after a driver restart until it is read: a
--- battery one may sleep for hours.
local OFFER_PERSIST_KEY = "ShellyFirmwareOffer"

--- @class ShellySystem
--- @field call fun(method: string, params: table|nil): Deferred Calls a method on the device.
--- @field onUpdateAvailable fun(version: string) Called when the device offers a firmware it didn't before.
--- @field channel string "stable" or "beta": the channel Update Firmware takes.
--- @field version string|nil The device's version; nil until read.
--- @field available ShellyFirmwareOffers|nil What the device offers; nil until read.
--- @field announced string|nil The last version offered, kept while none is and across restarts; nil until there is
---   one.
--- @field seeded boolean Whether that first read has happened.
--- @field starting boolean Whether an Update Firmware is between its check and the update request.
--- @field updatingTo string|nil The version an update the driver started is going to.
--- @field deviceUpdating boolean|nil Whether the device has shown it is updating since the update began.
--- @field gen1AskedAt integer|nil When a Gen1 device took the update request, as os.time().
--- @field uptime number|nil The device's uptime when last read.
--- @field restarted boolean Whether the device restarted since the update began; a reconnect alone isn't one.
--- @field restartNeeded boolean Whether the device last said it waits for a restart.
--- @field restartUntil integer|nil Until when, as os.time(), a restart the device asks for is the finished update's.
--- @field progress string|nil What an update is doing or did, shown in place of the offer.
--- @field failed boolean Whether that is a failure, kept until the next try.
--- @field onShown fun()|nil Called each time Firmware Update is shown, so what follows the offer can follow it.
--- @field mode string|nil The mode the device is in, as it names it; nil for a device with one mode.
--- @field modeNames string[]|nil The modes the device lists; nil until read.
--- @field changingTo string|nil The mode a change the driver asked for is going to.
--- @field zigbee boolean Whether the device runs Zigbee.
--- @field device integer Counts the devices forgotten, so a late answer of one before is dropped.
local System = {}
System.__index = System

System.FIRMWARE_UPDATE = "Firmware Update"
System.DEVICE_MODE = "Device Mode"
System.ZIGBEE = "Zigbee"

System.UP_TO_DATE = "Up to date"
System.UPDATE_TIMER = "ShellyFirmwareUpdate"
--- How long an update may take, download and restart included, before the driver stops waiting and says it couldn't
--- confirm it.
System.UPDATE_TIMEOUT_MS = 15 * ONE_MINUTE
--- Seconds a Gen1 device has to show it is updating after it took the request; a reading after that which isn't
--- updating, with no restart, is an update that didn't run.
System.GEN1_START_S = 20

--- After an update the driver started: how many seconds the device has to ask for a restart, which is then given to it
--- once, and how long that waits, so the reads that follow the connect are done.
System.RESTART_WINDOW_S = 120
System.RESTART_TIMER = "ShellyRestartAfterUpdate"
System.RESTART_DELAY_MS = 10 * ONE_SECOND

--- How long a mode change is waited on. The device restarts to apply one, and the reconnect that follows tells how
--- it went; a device that takes the call and never restarts would otherwise refuse every later pick.
System.MODE_TIMER = "ShellyModeChange"
System.MODE_TIMEOUT_MS = 3 * ONE_MINUTE

--- How the device lists and changes its modes, which a Gen1 connection answers in the same form.
--- @class ShellyModes
--- @field current fun(info: table): string|nil The mode the device is in, or nil for one with a single mode.
--- @field list fun(call: function): Deferred Resolves with the mode names.
--- @field set fun(call: function, name: string): Deferred Resolves once the device takes the mode.

--- @type ShellyModes
local PROFILES = {
  current = function(info)
    return type(info) == "table" and type(info.profile) == "string" and info.profile or nil
  end,
  list = function(call)
    return call("Shelly.ListProfiles"):next(function(result)
      local names = {}
      for name in pairs(Select(result, "profiles") or {}) do
        names[#names + 1] = tostring(name)
      end
      table.sort(names)
      return names
    end)
  end,
  set = function(call, name)
    return call("Shelly.SetProfile", { name = name })
  end,
}

--- What Composer shows for each mode the device names; a mode not listed shows as the device names it.
System.MODE_LABELS = {
  switch = "Switches",
  cover = "Cover",
  triphase = "Three-Phase Meter",
  monophase = "Three Single-Phase Meters",
  light = "Dimmed Lights",
  rgb = "RGB Light",
  rgbw = "RGBW Light",
  rgbcct = "RGB + Tunable White",
  cctx2 = "Two Tunable White Lights",
  rgbx2light = "RGB + Two Dimmed Lights",
  relay = "Switches",
  roller = "Cover",
  color = "Color Light",
  white = "White",
}

--- What Composer shows for a mode; one the driver has no name for shows as the device names it.
--- @param mode string|nil
--- @return string label
function System.labelOf(mode)
  if mode == nil then
    return ""
  end
  return System.MODE_LABELS[mode] or mode
end

--- @param x any
--- @return string|nil
local function versionOf(x)
  local v = Select(x, "version")
  return type(v) == "string" and v ~= "" and v or nil
end

--- @param err any
--- @return string
local function messageOf(err)
  return tostring(Select(err, "message") or err)
end

--- The connection dropped before the device answered: not a refusal, as the device may be restarting to do it.
local function lost(err)
  return Select(err, "code") == -1 and Select(err, "message") == "disconnected"
end

--- Create it with nothing known of the device, on the stable channel until setChannel() says otherwise.
--- @param call fun(method: string, params: table|nil): Deferred Calls a method on the device.
--- @param onUpdateAvailable fun(version: string) Called when the device offers a firmware it didn't before.
--- @param sleeps (fun(): boolean)|nil Whether the device sleeps between wakes; none given doesn't.
--- @return ShellySystem system
function System:new(call, onUpdateAvailable, sleeps)
  return setmetatable({
    call = call,
    onUpdateAvailable = onUpdateAvailable,
    sleeps = sleeps or function()
      return false
    end,
    channel = "stable",
    version = nil,
    available = nil,
    announced = nil,
    seeded = false,
    starting = false,
    updatingTo = nil,
    uptime = nil,
    restarted = false,
    restartNeeded = false,
    restartUntil = nil,
    progress = nil,
    failed = false,
    onShown = nil,
    mode = nil,
    modeNames = nil,
    changingTo = nil,
    zigbee = false,
    device = 0,
  }, self)
end

--- Forget the device, as when the driver is pointed at another Shelly: its firmware and offer, its mode, its Zigbee
--- state, and an update or a mode change under way. The channel stays, being a setting of the driver's.
function System:forget()
  self.device = self.device + 1
  self:_endUpdate()
  CancelTimer(System.RESTART_TIMER)
  self.restartNeeded, self.restartUntil = false, nil
  CancelTimer(System.MODE_TIMER)
  self.version, self.available, self.announced, self.uptime, self.progress = nil, nil, nil, nil, nil
  persist:delete(ANNOUNCED_PERSIST_KEY)
  persist:delete(OFFER_PERSIST_KEY)
  self.seeded, self.starting, self.failed = false, false, false
  self.mode, self.modeNames, self.changingTo = nil, nil, nil
  self.zigbee = false
  SetPropertyVisible(System.DEVICE_MODE, false)
  UpdateProperty(System.ZIGBEE, "")
  SetPropertyVisible(System.ZIGBEE, false)
  self:_show()
end

--- The firmware Update Firmware would install: the channel's newest, or stable on beta when no beta is newer.
--- @return string|nil version
--- @return string|nil stage
function System:offered()
  local function newer(stage)
    local v = versionOf(Select(self.available, stage))
    if v and v ~= self.version then
      return v
    end
  end
  if self.channel == "beta" and newer("beta") then
    return newer("beta"), "beta"
  end
  if newer("stable") then
    return newer("stable"), "stable"
  end
end

function System:_show()
  local text = self.progress
  if not text then
    local v, stage = self:offered()
    if v then
      text = string.format("%s%s available", stage == "beta" and "Beta " or "", v)
    elseif self.available then
      text = System.UP_TO_DATE
    end
  end
  UpdateProperty(System.FIRMWARE_UPDATE, text or "")
  if self.onShown then
    self.onShown()
  end
end

--- Pick up the last version offered before a driver restart, and what the device offered when last read, which
--- setChannel() then shows.
function System:restore()
  local kept = persist:get(ANNOUNCED_PERSIST_KEY)
  self.announced = type(kept) == "string" and kept or nil
  local offer = persist:get(OFFER_PERSIST_KEY)
  if type(offer) == "table" then
    self.version = offer.version
    self.available = {
      stable = offer.stable and { version = offer.stable } or nil,
      beta = offer.beta and { version = offer.beta } or nil,
    }
  end
end

--- Keep the device's version and what it offers, when either changed.
--- @private
function System:_keepOffer()
  local offer = {
    version = self.version,
    stable = versionOf(Select(self.available, "stable")),
    beta = versionOf(Select(self.available, "beta")),
  }
  local kept = persist:get(OFFER_PERSIST_KEY)
  if
    type(kept) ~= "table"
    or kept.version ~= offer.version
    or kept.stable ~= offer.stable
    or kept.beta ~= offer.beta
  then
    persist:set(OFFER_PERSIST_KEY, offer)
  end
end

--- Keep a version as the last one offered; none leaves the one before.
--- @private
--- @param version string|nil
function System:_announce(version)
  if version and version ~= self.announced then
    self.announced = version
    persist:set(ANNOUNCED_PERSIST_KEY, version)
  end
end

--- Take what the device offers. The first offer of a driver's run is taken in silence; a new one after it is told. None
--- offered isn't news: a device that just started offers nothing until it has checked, then the same version again.
--- @param available ShellyFirmwareOffers|nil
function System:_offer(available)
  self.available = type(available) == "table" and available or {}
  self:_keepOffer()
  local v = self:offered()
  if not self.seeded then
    self.seeded = true
    self:_announce(v)
  elseif v and v ~= self.announced then
    self:_announce(v)
    log:print("Firmware %s is available for this Shelly", v)
    self.onUpdateAvailable(v)
  end
  self:_show()
end

--- Take the channel updates come from, and show what the device offers on it. That offer isn't told as a new one.
--- @param channel string "Stable" or "Beta", as Firmware Channel shows it.
function System:setChannel(channel)
  self.channel = channel == "Beta" and "beta" or "stable"
  -- A channel change isn't news from the device.
  self:_announce(self:offered())
  self:_show()
end

--- The device was read.
--- @param info table Shelly.GetDeviceInfo
--- @param config table Shelly.GetConfig
--- @param status table Shelly.GetStatus
--- @param connected boolean Read in full after connecting, so after any restart.
function System:sync(info, config, status, connected)
  local before = self.version
  self.version = type(Select(info, "ver")) == "string" and info.ver or nil
  self:_seeUptime(Select(status, "sys", "uptime"))
  if connected then
    if self.updatingTo then
      if self.version == self.updatingTo then
        log:print("The Shelly updated to %s", self.version)
        self.progress = nil
        self:_endUpdate()
        self.restartUntil = os.time() + System.RESTART_WINDOW_S
      elseif self.restarted then
        log:warn("The Shelly restarted on %s, not %s", tostring(self.version), self.updatingTo)
        self.progress = "Update did not finish"
        self.failed = true
        self:_endUpdate()
      else
        log:info("Reconnected while updating to %s; still waiting", self.updatingTo)
      end
    elseif not self.failed or (before and self.version and self.version ~= before) then
      -- An update started elsewhere has finished with the restart, even after one from here failed.
      self.progress = nil
      self.failed = false
    end
  end
  self:_seeUpdateState(Select(status, "sys", "update_state"))
  self:_seeRestartNeeded(Select(status, "sys", "restart_required"))
  self:_offer(Select(status, "sys", "available_updates"))
  self:_syncMode(info, connected)
  self:_syncZigbee(config, status)
end

--- A status change.
--- @param key string
--- @param status table|nil
function System:changed(key, status)
  if key == "sys" then
    self:_seeUptime(Select(status, "uptime"))
    self:_seeUpdateState(Select(status, "update_state"))
    self:_seeRestartNeeded(Select(status, "restart_required"))
    self:_offer(Select(status, "available_updates"))
  elseif key == "zigbee" then
    self:_showZigbee(status)
  end
end

local OTA = {
  ota_begin = function()
    return "Updating"
  end,
  ota_progress = function(event)
    local percent = tointeger(event.progress_percent)
    return percent and string.format("Updating: %d%%", percent) or "Updating"
  end,
  ota_success = function()
    return "Restarting to finish the update"
  end,
  ota_error = function(event)
    return "Update failed: " .. tostring(event.msg or "unknown error")
  end,
}

--- A Gen1 device's own update state. It tells no update events, and one that can't fetch the firmware goes back
--- from updating to pending without restarting, sometimes before a reading shows it updating.
--- @param state string|nil "updating", "pending", "idle" or "unknown"; nil from a Gen2 or later device.
function System:_seeUpdateState(state)
  if not self.updatingTo or self.restarted or type(state) ~= "string" then
    return
  end
  if state == "updating" then
    self.deviceUpdating = true
  elseif self.deviceUpdating or (self.gen1AskedAt and os.time() - self.gen1AskedAt >= System.GEN1_START_S) then
    log:warn("The Shelly stopped updating to %s without installing it", self.updatingTo)
    self.progress = "Update failed: the Shelly couldn't download it"
    self.failed = true
    self:_endUpdate()
    self:_show()
  end
end

--- Give the device the restart it asks for after an update the driver started, once.
--- @param needed any The device's restart_required; anything but a boolean says nothing.
function System:_seeRestartNeeded(needed)
  if type(needed) ~= "boolean" then
    return
  end
  self.restartNeeded = needed
  if not needed or not self.restartUntil or os.time() > self.restartUntil or self.sleeps() then
    return
  end
  self.restartUntil = nil
  SetTimer(System.RESTART_TIMER, System.RESTART_DELAY_MS, function()
    if not self.restartNeeded or self.starting or self.updatingTo or self.changingTo then
      return
    end
    log:print("The Shelly needs a restart to finish the update to %s; restarting it", tostring(self.version))
    self:restart()
  end)
end

--- An uptime lower than the last one read means the device restarted.
--- @param uptime any
function System:_seeUptime(uptime)
  uptime = tointeger(uptime)
  if not uptime then
    return
  end
  if self.uptime and uptime < self.uptime then
    self.restarted = true
  end
  self.uptime = uptime
end

--- Start waiting for an update to a version.
--- @param version string
function System:_beginUpdate(version)
  self.updatingTo = version
  self.deviceUpdating = false
  self.gen1AskedAt = nil
  self.restarted = false
  SetTimer(System.UPDATE_TIMER, System.UPDATE_TIMEOUT_MS, function()
    log:warn("Couldn't confirm the update to %s; check the Shelly's firmware", tostring(self.updatingTo))
    self.updatingTo = nil
    self.restarted = false
    self.progress = "Couldn't confirm the update"
    self.failed = false
    self:_show()
  end)
end

function System:_endUpdate()
  CancelTimer(System.UPDATE_TIMER)
  self.updatingTo = nil
  self.restarted = false
  self.deviceUpdating = false
  self.gen1AskedAt = nil
end

--- A device event.
--- @param event ShellyNotifyEvent
--- @return boolean taken The event was an update's.
function System:event(event)
  local name = Select(event, "event")
  if Select(event, "component") ~= "sys" or not OTA[name] then
    return false
  end
  self.progress = OTA[name](event)
  self.failed = name == "ota_error"
  if name == "ota_progress" then
    log:info("%s", self.progress)
  elseif name == "ota_error" then
    log:warn("%s", self.progress)
    self:_endUpdate()
  else
    self.restarted = self.restarted or name == "ota_success"
    log:print("%s", self.progress)
  end
  self:_show()
  return true
end

--- Install the newest firmware on the channel Firmware Channel picks. The device restarts once it has it.
--- @return Deferred|nil done Nil while an update runs.
function System:update()
  if self.updatingTo then
    log:print("The Shelly is already updating to %s", self.updatingTo)
    return nil
  end
  if self.starting then
    log:print("An update is already starting")
    return nil
  end
  self.starting = true
  local device = self.device
  return self.call("Shelly.CheckForUpdate"):next(function(result)
    if device ~= self.device then
      return
    end
    self.starting = false
    self:_offer({ stable = Select(result, "stable"), beta = Select(result, "beta") })
    local v, stage = self:offered()
    if not v then
      log:print("No %s firmware is newer than %s", self.channel, tostring(self.version))
      return
    end
    log:print("Updating the Shelly from %s to %s; it restarts once done", tostring(self.version), v)
    self:_beginUpdate(v)
    self.progress = "Updating to " .. v
    self.failed = false
    self:_show()
    return self.call("Shelly.Update", { stage = stage }):next(function(result)
      -- Only a Gen1 device answers with its update state.
      local state = Select(result, "status")
      if self.updatingTo == v and type(state) == "string" then
        self.gen1AskedAt = os.time()
        self.deviceUpdating = state == "updating"
      end
    end, function(err)
      if device ~= self.device then
        return
      end
      if lost(err) then
        log:info("The connection dropped before the Shelly answered the update; the reconnect will tell")
        return
      end
      self:_endUpdate()
      self.progress = "Update failed: " .. messageOf(err)
      self.failed = true
      log:warn("%s", self.progress)
      self:_show()
    end)
  end, function(err)
    if device ~= self.device then
      return
    end
    self.starting = false
    log:warn("Could not check for firmware: %s", messageOf(err))
  end)
end

--- Restart the device. A refusal is logged and not passed on.
--- @return Deferred done
function System:restart()
  return self.call("Shelly.Reboot"):next(function()
    log:print("The Shelly is restarting")
  end, function(err)
    log:warn("Could not restart the Shelly: %s", messageOf(err))
  end)
end

function System:_syncMode(info, connected)
  local mode = PROFILES.current(info)
  self.mode = mode
  SetPropertyVisible(System.DEVICE_MODE, mode ~= nil)
  if not mode then
    self.modeNames = nil
    return
  end
  if connected and self.changingTo then
    if mode == self.changingTo then
      log:print("The Shelly is now in %s mode", System.labelOf(mode))
    else
      log:warn("The Shelly stayed in %s mode, not %s", System.labelOf(mode), System.labelOf(self.changingTo))
    end
    self.changingTo = nil
    CancelTimer(System.MODE_TIMER)
  end
  if connected or not self.modeNames then
    local device = self.device
    PROFILES.list(self.call):next(function(names)
      if device ~= self.device then
        return
      end
      self.modeNames = names
      local labels = {}
      for i, name in ipairs(names) do
        labels[i] = System.labelOf(name)
      end
      PropertyList.show(System.DEVICE_MODE, labels, self:modeLabel())
    end, function(err)
      if device ~= self.device then
        return
      end
      log:warn("Could not list the Shelly's modes: %s", messageOf(err))
      if self.modeNames and self:modeOf(self:modeLabel()) then
        UpdateProperty(System.DEVICE_MODE, self:modeLabel())
        return
      end
      -- A list without this mode is another device's; with none, the next read asks again.
      self.modeNames = nil
      PropertyList.show(System.DEVICE_MODE, { System.labelOf(mode) }, System.labelOf(mode))
    end)
  else
    UpdateProperty(System.DEVICE_MODE, System.labelOf(mode))
  end
end

--- What Composer shows for the mode the device is in.
--- @return string label
function System:modeLabel()
  return System.labelOf(self.mode)
end

--- The device's mode a Device Mode label names.
--- @param value string|nil
--- @return string|nil mode
function System:modeOf(value)
  if IsEmpty(value) then
    return nil
  end
  local names = self.modeNames or { self.mode }
  for _, name in ipairs(names) do
    if System.labelOf(name) == value then
      return name
    end
  end
  return nil
end

--- Put the device in another mode. It restarts in it, without its webhooks and schedules.
--- @param value string A Device Mode label.
--- @return Deferred|nil done Nil when there's nothing to change.
function System:setMode(value)
  local name = self:modeOf(value)
  if not self.mode or not name or name == self.mode then
    if self.mode and value ~= self:modeLabel() then
      UpdateProperty(System.DEVICE_MODE, self:modeLabel())
    end
    return nil
  end
  if self.changingTo then
    log:print("The Shelly is already changing to %s mode", System.labelOf(self.changingTo))
    UpdateProperty(System.DEVICE_MODE, self:modeLabel())
    return nil
  end
  log:print(
    "Changing the Shelly from %s to %s mode; it restarts, and its connections are set up again",
    self:modeLabel(),
    System.labelOf(name)
  )
  self.changingTo = name
  SetTimer(System.MODE_TIMER, System.MODE_TIMEOUT_MS, function()
    log:warn("Couldn't confirm the change to %s mode; check the Shelly", System.labelOf(name))
    self.changingTo = nil
    if self.mode then
      UpdateProperty(System.DEVICE_MODE, self:modeLabel())
    end
  end)
  local device = self.device
  return PROFILES.set(self.call, name):next(nil, function(err)
    if device ~= self.device then
      return
    end
    if lost(err) then
      log:info("The connection dropped before the Shelly answered the mode change; the reconnect will tell")
      return
    end
    self.changingTo = nil
    CancelTimer(System.MODE_TIMER)
    log:warn("Could not change the Shelly to %s mode: %s", System.labelOf(name), messageOf(err))
    UpdateProperty(System.DEVICE_MODE, self:modeLabel())
  end)
end

function System:_syncZigbee(config, status)
  local zigbee = Select(config, "zigbee")
  SetPropertyVisible(System.ZIGBEE, type(zigbee) == "table")
  local on = Select(zigbee, "enable") == true
  if on ~= self.zigbee then
    if on then
      log:print("This Shelly runs Zigbee, which turns off its Bluetooth gateway: it can't host BLU devices")
    end
    self.zigbee = on
  end
  if type(zigbee) == "table" then
    self:_showZigbee(Select(status, "zigbee"))
  end
end

function System:_showZigbee(status)
  local state = Select(status, "network_state")
  if not self.zigbee then
    UpdateProperty(System.ZIGBEE, "Off")
  elseif type(state) == "string" and state ~= "" then
    UpdateProperty(System.ZIGBEE, "On (" .. state .. ")")
  else
    UpdateProperty(System.ZIGBEE, "On")
  end
end

return System
