--- Events the installer may have programmed. A component the device drops on its own (a firmware update, a Device
--- Mode or profile change) takes its events with it only when no programming hangs off them; deleting an event deletes
--- its programming, and a change back could not bring it back.

local log = require("lib.logging")
local events = require("lib.events")

require("drivers-common-public.global.lib")

local Programming = {}

--- Whether programming may hang off an event. Only an answer that shows none (no items, or a root with no lines)
--- reads as unused; any other is kept.
--- @param eventId integer
--- @return boolean used
function Programming.uses(eventId)
  local ok, answer = pcall(C4.GetCodeItems, C4, C4:GetDeviceID(), eventId)
  local items = ok and type(answer) == "table" and answer.codeitems
  if type(items) ~= "table" then
    return true
  end
  for _, item in pairs(items) do
    local root = type(item) == "table" and item.id == 0 and item.display == ""
    if not (root and type(item.subitems) == "table" and next(item.subitems) == nil) then
      return true
    end
  end
  return false
end

local kept = {}

--- Delete the event of a component the device no longer has, unless programming uses it, which keeps it.
--- @param namespace string
--- @param key string
--- @return boolean deleted
function Programming.dropEvent(namespace, key)
  local id = Select(events:getEvents(), namespace, key, "eventId")
  if id ~= nil and Programming.uses(id) then
    if not kept[id] then
      kept[id] = true
      log:info("Kept the event for %s, which the device no longer has: programming uses it", key)
    end
    return false
  end
  events:deleteEvent(namespace, key)
  return true
end

return Programming
