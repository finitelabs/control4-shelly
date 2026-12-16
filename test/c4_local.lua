-- The Control4 calls this repo's drivers make that c4_shim.lua doesn't have. c4_shim.lua is the template's, so they
-- stay here until it takes them. Require this from a suite that loads code asking for them: unlike c4_shim, the test
-- runner doesn't preload it.

require("c4_shim")

-- What C4:GetCodeItems answers, as measured on OS 4.3.0: an empty list for an event never programmed, and for a
-- programmed one a root item whose subitems are its lines. The root stays, empty, once the lines are removed.
local codeLines = {}

--- @param id integer
--- @param display string
--- @param subitems table[]
--- @return table item One code item, with the fields a controller answers.
local function codeItem(id, display, subitems)
  return {
    id = id,
    type = 1,
    enabled = true,
    creator = 0,
    creatorstate = "",
    device = 0,
    display = display,
    cmdcond = { xml = "" },
    subitems = subitems,
  }
end

function C4:GetCodeItems(deviceId, eventId)
  local lines = codeLines[eventId]
  if tonumber(deviceId) ~= tonumber(C4:GetDeviceID()) or lines == nil then
    return { codeitems = {} }
  end
  local subitems = {}
  for i, display in ipairs(lines) do
    subitems[i] = codeItem(i, display, {})
  end
  return { codeitems = { codeItem(0, "", subitems) } }
end

--- Program one of the driver's events with the given lines; none leaves the empty root.
--- @param eventId integer
--- @param lines string[] Each line's display text.
function ShimProgramEvent(eventId, lines)
  codeLines[eventId] = lines
end
