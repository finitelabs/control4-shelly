--- A component's own scaling of its reading, set in the Shelly app: a count input's xcounts, an analog input's
--- xpercent or a voltmeter's xvoltage, each { expr, unit } in its config.

local Scaling = {}

--- Whether a scaling is set. The device gives the scaled value as null while it can't work out the expression, so a
--- scaled variable follows this setting rather than its reading.
--- @param scaling any The component's config entry for it, such as config.xcounts.
--- @return boolean set
function Scaling.isSet(scaling)
  return type(scaling) == "table" and type(scaling.expr) == "string" and scaling.expr ~= ""
end

return Scaling
