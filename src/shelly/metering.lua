--- A light's or cover's power and energy: read from its Shelly's status for its companion, and shown there as the
--- Power and Energy variables.

local values = require("lib.values")

require("lib.utils")

local Metering = {}

--- The power and energy of components that make one light or cover, added up.
--- @param ... table|nil The components' statuses to add up.
--- @return number|nil power Watts; nil where none of them meters.
--- @return number|nil energy kWh.
function Metering.read(...)
  local power, energy
  for _, status in pairs({ ... }) do
    local watts = tonumber(Select(status, "apower"))
    if watts then
      power = (power or 0) + watts
    end
    local wh = tonumber(Select(status, "aenergy", "total"))
    if wh then
      energy = (energy or 0) + wh / 1000
    end
  end
  return power, energy
end

--- Show a companion's power and energy, where its Shelly meters. A state without a reading leaves the variable as it
--- was, but for the first one since another light or cover may have been bound: what shows then is the last one's.
--- @param state { power: number|nil, energy: number|nil }
--- @param first boolean Whether this is the first state since the last bind or loss.
function Metering.show(state, first)
  local readings = {
    { name = "Power", value = tonumber(state.power), format = "%.1f" },
    { name = "Energy", value = tonumber(state.energy), format = "%.3f" },
  }
  for _, reading in ipairs(readings) do
    if reading.value then
      values:update(reading.name, tonumber(string.format(reading.format, reading.value)), "NUMBER")
    elseif first and values:getValue(reading.name) then
      -- Not deleted: programming may use it.
      values:update(reading.name, 0, "NUMBER")
    end
  end
end

return Metering
