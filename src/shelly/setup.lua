--- Gives the device's parts their companions: a Shelly Light for each light, a Shelly Shade for each shade, a Shelly
--- BLU for each BLU device and a Shelly Thermostat for each valve. The parts come in groups, one for each kind. A group
--- runs once its parts are first known and again when they differ from those of its last full setup, as its parts'
--- signature() tells and its key keeps, or when it is asked for. A run sets up only the parts lib.companions has no
--- record of; one asked for sets up every part. So a part whose companion is deleted or unbound gets none here again
--- until a setup is asked for, the part's connection goes and comes back, or the driver reads another Shelly;
--- shelly.blu itself binds an unbound Shelly BLU again at the next sync. One setup runs at a time; the next group due,
--- or asked for, runs once it ends.

require("drivers-common-public.global.timer")
local log = require("lib.logging")
local persist = require("lib.persist")
local companions = require("lib.companions")

--- Persist key for the MAC of the Shelly whose parts were set up.
local MAC_PERSIST_KEY = "ShellySetUpMac"

--- @class ShellySetupParts The parts of one kind: shelly.lights, shelly.shades, shelly.blu or shelly.thermostats.
--- @field sync fun(self: ShellySetupParts, config: table, status: table): string[]|nil Matches the parts to the
---   device's; returns the keys of the parts whose connection went, taking its Composer binding with it, or nil.
--- @field signature fun(self: ShellySetupParts): string The parts' keys, sorted and joined with commas; empty when
---   there are none.
--- @field needs fun(self: ShellySetupParts, itemName: string): CompanionNeed[] The companions the parts need, each
---   kind by its own rule and all from one file, each with its part's key as signature() has it; itemName is this
---   driver's name in the project.
--- @field covered? fun(self: ShellySetupParts): string[] The keys of the parts needs() leaves out because a companion
---   in the project has them already; they count as set up.
--- @field wanted? fun(self: ShellySetupParts, need: CompanionNeed): boolean, integer|nil Asked just before a need's
---   companion is added: false adds none. A second value says another driver is adding it, and how long until that one
---   is done or gave up, in milliseconds.
--- @field unclaim? fun(self: ShellySetupParts) Called when the companions' file could not be put on the controller, so
---   no other driver waits for this one to add them.

--- @class ShellySetupGroup
--- @field parts ShellySetupParts
--- @field key string Persist key for the signature() of the group's parts at its last full setup, so the group runs
---   when they differ; deleted when parts of the group are forgotten. OnDriverLateInit also reads it once for
---   lib.companions' record.
--- @field noun string What the log calls one part.
--- @field plural string What the log calls several.
--- @field Plural string The same, to start a sentence.
--- @field spares boolean|nil false to take no companion in this room that is bound to nothing.
--- @field asked boolean|nil Whether to set every part of the group up, whatever lib.companions has recorded.
--- @field tried string|nil The signature of the setup tried since the device was last read.
--- @field forgets integer|nil How many times parts of the group were forgotten.

--- @class ShellySetup
--- @field groups ShellySetupGroup[] In the order they are set up.
--- @field started fun(): boolean Whether the driver has started; nothing is set up before.
local Setup = {}
Setup.__index = Setup

--- Have a group run at the next due() for parts lib.companions forgot, even when they are back by then. A setup of the
--- group that runs now may be past them, so its signature isn't saved either.
--- @param group ShellySetupGroup
local function invalidate(group)
  persist:delete(group.key)
  group.tried = nil
  group.forgets = (group.forgets or 0) + 1
end

--- Record a group's parts that needs() leaves out as set up, so none is added for them here once their companion is
--- deleted.
--- @param group ShellySetupGroup
local function markCovered(group)
  if group.parts.covered then
    companions:markDone(group.parts:covered())
  end
end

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

--- Give each of a group's parts that lib.companions has no record of a companion, or every part when the group was
--- asked for: the one it had, one in this room bound to nothing, or a new one.
--- @param group ShellySetupGroup
function Setup:run(group)
  if companions.running then
    return
  end
  local asked = group.asked
  group.asked = nil
  local signature = group.parts:signature()
  -- A setup that fails runs again at the next sync, not straight away.
  group.tried = signature
  local needs = group.parts:needs(C4:GetDeviceDisplayName(C4:GetDeviceID()) or "Shelly")
  markCovered(group)
  if #needs == 0 then
    persist:set(group.key, signature)
    log:print("This Shelly has no %s left to set up", group.plural)
    self:due(false)
    return
  end
  if asked then
    log:print("Setting up %d %s(s)", #needs, group.noun)
  end
  local forgets, again = group.forgets, nil
  --- @param need CompanionNeed
  --- @return boolean
  local function wanted(need)
    if not group.parts.wanted then
      return true
    end
    local needed, wait = group.parts:wanted(need)
    again = wait or again
    return needed
  end
  local options = { spares = group.spares ~= false and "room" or nil, wanted = wanted }
  local run
  if asked then
    run = companions:setup(needs, options)
  else
    run = companions:setupNew(needs, options)
  end
  run:next(function(result)
    -- A part another driver gave a companion while this ran was turned down without a wait.
    markCovered(group)
    local counted = result.kept + result.rebound + result.spares + result.added + result.unwanted + result.failed
    if asked or counted + #result.missing > 0 then
      log:print(
        "%s set up: %d already bound, %d bound again, %d taken from this room, %d added, %d not needed, %d failed",
        group.Plural,
        result.kept,
        result.rebound,
        result.spares,
        result.added,
        result.unwanted,
        result.failed
      )
    end
    if again then
      -- The other driver can fail or be removed, so the group runs once more, adding what still has no companion.
      SetTimer("ShellySetupAgain." .. group.key, again, function()
        group.tried = nil
        self:due(false)
      end)
    end
    if #result.missing > 0 then
      if group.parts.unclaim then
        group.parts:unclaim()
      end
      log:print(
        "Could not put %s on the controller, so no %s was added: install it from the download, then run"
          .. " Set Up Connected Devices",
        table.concat(result.missing, ", "),
        group.noun
      )
    elseif result.failed == 0 and group.forgets == forgets and not again then
      persist:set(group.key, signature)
    end
    -- A sync while this setup ran found it running and set nothing up.
    self:due(false)
  end, function(err)
    log:warn("Could not set up %s: %s", group.plural, tostring(err))
    self:due(false)
  end)
end

--- Set up the first group whose parts differ from those of its last full setup, or that was asked for, once the
--- driver has started.
--- @param synced boolean The device was just read: a group whose setup failed is tried again.
function Setup:due(synced)
  if not self.started() then
    return
  end
  for _, group in ipairs(self.groups) do
    if synced then
      group.tried = nil
      -- A companion another driver has can be one the device got after this group last ran.
      markCovered(group)
    end
  end
  if companions.running then
    return
  end
  for _, group in ipairs(self.groups) do
    local signature = group.parts:signature()
    -- No parts can also mean that the device wasn't read yet since the driver started, as for its BLU devices.
    if group.asked or (signature ~= "" and signature ~= persist:get(group.key, "") and signature ~= group.tried) then
      self:run(group)
      return
    end
  end
end

--- A sync of these parts just removed connections, and their Composer bindings with them: each part that went is set up
--- again if it comes back, even before the next due() or while the group's own setup runs.
--- @param parts ShellySetupParts
--- @param keys string[] The keys of the parts that went.
function Setup:removed(parts, keys)
  companions:forget(keys)
  invalidate(self:group(parts))
end

--- Start from the Shelly the driver was set to before, so the first one read after an update from a version that kept
--- none is compared with it. Call it at every start, before readFrom().
--- @param mac string|nil The MAC the driver keeps for its Shelly.
function Setup:begin(mac)
  if mac and persist:get(MAC_PERSIST_KEY) == nil then
    persist:set(MAC_PERSIST_KEY, mac)
  end
end

--- The Shelly that is read now. Another one's parts are new ones, also where the last one's had the same keys.
--- @param mac string|nil Its MAC, when known.
function Setup:readFrom(mac)
  local last = persist:get(MAC_PERSIST_KEY)
  if not mac or mac == last then
    return
  end
  -- Only an item that kept no MAC at all takes the first Shelly read as its own.
  if last then
    companions:forgetAll()
    for _, group in ipairs(self.groups) do
      invalidate(group)
    end
  end
  persist:set(MAC_PERSIST_KEY, mac)
end

--- Set one part up now, whatever lib.companions has recorded for it.
--- @param parts ShellySetupParts
--- @param key string As signature() has it.
function Setup:ask(parts, key)
  companions:forget({ key })
  invalidate(self:group(parts))
  self:due(false)
end

--- Set up every part of every group whose device has parts, whatever lib.companions has recorded. A part left without
--- a companion is set up again at the next sync.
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
  companions:forgetAll()
  for _, group in ipairs(self.groups) do
    invalidate(group)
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
