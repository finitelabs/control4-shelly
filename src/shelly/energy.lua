--- Setting a Shelly's energy counters back to zero: which calls do it, from what the device's status says it counts.
--- An energy meter's stored history stays, as only its totals are reset. A Gen1 device's counters aren't reset.

require("lib.utils")

local Energy = {}

--- The component types that count energy in their own status, by the method that resets them. RGB, RGBW, CCT and RGBCCT
--- lights have none.
local COUNTERS = {
  switch = "Switch.ResetCounters",
  cover = "Cover.ResetCounters",
  light = "Light.ResetCounters",
  pm1 = "PM1.ResetCounters",
}

--- The energy meters' data components.
local METERS = { emdata = "EMData.ResetCounters", em1data = "EM1Data.ResetCounters" }

--- The calls that reset every energy counter a device has, in key order.
--- @param status table<string, table>|nil The device's status by component key.
--- @return { method: string, params: table }[] calls
function Energy.resets(status)
  local keys = {}
  for key in pairs(type(status) == "table" and status or {}) do
    keys[#keys + 1] = key
  end
  table.sort(keys)
  local calls = {}
  for _, key in ipairs(keys) do
    local kind, id = tostring(key):match("^(%w+):(%d+)$")
    id = tointeger(id)
    if METERS[kind] then
      calls[#calls + 1] = { method = METERS[kind], params = { id = id } }
    elseif COUNTERS[kind] then
      -- Named, since a switch asked to reset without a type also loses its on time and switch count.
      local types = {}
      for _, field in ipairs({ "aenergy", "ret_aenergy" }) do
        if tonumber(Select(status, key, field, "total")) then
          types[#types + 1] = field
        end
      end
      if #types > 0 then
        calls[#calls + 1] = { method = COUNTERS[kind], params = { id = id, type = types } }
      end
    end
  end
  return calls
end

return Energy
