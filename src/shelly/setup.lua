--- Gives the device's parts their companions: a Shelly Light for each light, a Shelly Shade for each shade, a Shelly
--- BLU for each BLU device and a Shelly Thermostat for each valve. The parts come in groups, one for each kind. A group
--- is set up once its parts are first known and again when they change, as its parts' signature() tells, and
--- remembered under its key once every part has a companion. One setup runs at a time; the next group due, or asked
--- for, runs once it ends. This driver's package carries every companion's driver file, and the project's older
--- companions are updated to this driver's version.

require("lib.utils")
local log = require("lib.logging")
local persist = require("lib.persist")
local companions = require("lib.companions")

--- @class ShellySetupParts The parts of one kind: shelly.lights, shelly.shades, shelly.blu or shelly.thermostats.
--- @field signature fun(self: ShellySetupParts): string What names the parts, in one string that changes when the
---   device's set of them does; empty when there are none.
--- @field needs fun(self: ShellySetupParts, itemName: string): CompanionNeed[] The companions the parts need, each
---   kind by its own rule and all from one file; itemName is this driver's name in the project.

--- @class ShellySetupGroup
--- @field parts ShellySetupParts
--- @field key string Persist key for the parts the group's last full setup gave a companion, as signature() gave them.
--- @field noun string What the log calls one part.
--- @field plural string What the log calls several.
--- @field Plural string The same, to start a sentence.
--- @field spares boolean|nil false to take no companion in this room that is bound to nothing.
--- @field asked boolean|nil Whether to set the group up whatever its last setup did.
--- @field tried string|nil The signature of the setup tried since the device was last read.
--- @field removals integer|nil How many times a connection of the group's went with its binding.

--- @class ShellySetup
--- @field groups ShellySetupGroup[] In the order they are set up.
--- @field started fun(): boolean Whether the driver has started; nothing is set up before.
local Setup = {}
Setup.__index = Setup

--- Create it with its groups; nothing is set up before due() or ask().
--- @param groups ShellySetupGroup[]
--- @param started fun(): boolean
--- @return ShellySetup setup
function Setup:new(groups, started)
  return setmetatable({ groups = groups, started = started }, self)
end

--- The group that sets these parts up. Raises an error when none does, as the driver gives every kind one.
--- @param parts ShellySetupParts
--- @return ShellySetupGroup group
function Setup:group(parts)
  for _, group in ipairs(self.groups) do
    if group.parts == parts then
      return group
    end
  end
  error("no setup group for those parts")
end

--- Update the project's companions that are older than this driver to its version. A file with no companion in the
--- project is left out, as InstallDrivers would put a copy nothing uses in the controller's store.
--- @param files string[] Driver files; one this driver's package doesn't carry, as its own, is left alone.
function Setup.updateCompanions(files)
  local packages = {}
  for _, file in ipairs(files) do
    if not IsEmpty(C4:GetDevicesByC4iName(file) or {}) then
      packages[#packages + 1] = { name = file }
    end
  end
  InstallDrivers(packages):next(nil, function(err)
    log:warn("Could not update the companion drivers: %s", tostring(err))
  end)
end

--- Give each of a group's parts a companion: the one it had, one in this room bound to nothing, or a new one.
--- @param group ShellySetupGroup
function Setup:run(group)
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
    log:print("This Shelly has no %s left to set up", group.plural)
    self:due(false)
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
      log:print(
        "Could not put %s on the controller, so no %s was added: install it from the download, then run"
          .. " Set Up Connected Devices",
        table.concat(result.missing, ", "),
        group.noun
      )
    elseif result.failed == 0 and group.removals == removals then
      -- A connection that went while this ran took its binding, so the next due() runs the group again.
      persist:set(group.key, signature)
    end
    if result.added > 0 then
      -- A copy the store already had has no known version until a companion is made from it.
      Setup.updateCompanions({ needs[1].file })
    end
    -- A sync while this setup ran found it running and set nothing up.
    self:due(false)
  end, function(err)
    log:warn("Could not set up %s: %s", group.plural, tostring(err))
    self:due(false)
  end)
end

--- Set up the first group whose parts changed since its last full setup, once the driver has started.
--- @param synced boolean The device was just read: a group whose setup failed is tried again.
function Setup:due(synced)
  if not self.started() then
    return
  end
  for _, group in ipairs(self.groups) do
    if synced then
      group.tried = nil
    end
  end
  if companions.running then
    return
  end
  for _, group in ipairs(self.groups) do
    local signature = group.parts:signature()
    if group.asked or (signature ~= persist:get(group.key, "") and signature ~= group.tried) then
      self:run(group)
      return
    end
  end
end

--- A connection of these parts went with its binding, so their group needs a setup even if the same connection comes
--- back first, or while the group's own setup runs.
--- @param parts ShellySetupParts
function Setup:removed(parts)
  local group = self:group(parts)
  persist:delete(group.key)
  group.tried = nil
  group.removals = (group.removals or 0) + 1
end

--- Set these parts up now, whatever their group's last setup did.
--- @param parts ShellySetupParts
function Setup:ask(parts)
  self:group(parts).asked = true
  self:due(false)
end

--- Set up every group whose device has parts, whatever its last setup did.
--- @return boolean asked false when the device has no parts to set up.
function Setup:askAll()
  local due = {}
  for _, group in ipairs(self.groups) do
    if group.parts:signature() ~= "" then
      due[#due + 1] = group
    end
  end
  if #due == 0 then
    return false
  end
  for _, group in ipairs(due) do
    group.asked = true
  end
  if companions.running then
    log:print("A setup is already running; the connected devices will follow")
    return true
  end
  self:due(false)
  return true
end

return Setup
