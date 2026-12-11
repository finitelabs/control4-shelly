--- The product name of a Shelly model, without "Shelly", by the app name a device gives: a Gen2 or later device's own,
--- or the one Gen1.MODELS gives a Gen1 type. A Gen1 model's is listed. A later model's is built from its app name:
--- the name Shelly sells it under for the models seen, and one in the same form for a model not seen yet.

local Models = {}

--- Gen1 models, by app name.
local GEN1 = {
  Shelly1 = "1",
  Shelly1PM = "1PM",
  Shelly1L = "1L",
  Shelly2 = "2",
  Shelly25 = "2.5",
  Shelly4Pro = "4Pro",
  ShellyPlug = "Plug",
  ShellyPlugE = "Plug E",
  ShellyPlugS = "Plug S",
  ShellyPlugUS = "Plug US",
  ShellyI3 = "i3",
  ShellyUNI = "Uni",
  ShellyAir = "Air",
  ShellyDimmer = "Dimmer",
  ShellyDimmer2 = "Dimmer 2",
  ShellyRGBW = "RGBW",
  ShellyRGBW2 = "RGBW2",
  ShellyBulb = "Bulb",
  ShellyBulbDuo = "Duo",
  ShellyColorBulb = "Duo RGBW",
  ShellyVintage = "Vintage",
  ShellyEM = "EM",
  Shelly3EM = "3EM",
  ShellyHT = "H&T",
  ShellyFlood = "Flood",
  ShellyDoorWindow = "Door/Window",
  ShellyDoorWindow2 = "Door/Window 2",
  ShellySmoke = "Smoke",
  ShellyButton1 = "Button1",
  ShellyMotion = "Motion",
  ShellyMotion2 = "Motion 2",
  ShellySense = "Sense",
  ShellyGas = "Gas",
  ShellyTRV = "TRV",
}

--- Later models whose app name doesn't give the product name.
local WHOLE = {
  PlugUS = "Plus Plug US",
  PresenceG4ZB = "Presence Gen4",
}

--- How Shelly writes the words an app name runs together or shortens.
local WORDS = {
  ["10V"] = "0-10V Dimmer",
  BluGw = "BLU Gateway",
  Dimmer1PM = "Dimmer 1PM",
  Dimmer2PM = "Dimmer 2PM",
  DualCoverPM = "Dual Cover PM",
  FloodSensor = "Flood",
  HT = "H&T",
  I4 = "i4",
  PlugIT = "Plug IT",
  PlugS = "Plug S",
  PlugUK = "Plug UK",
  RGBWPM = "RGBW PM",
  RGBWWPM = "RGBWW PM",
  WallDimmer = "Wall Dimmer",
}

--- The product lines an app name begins with.
local LINES = { "Plus", "Pro" }

--- A later model's product name, from the parts of its app name: S2PMG4 is 2PM Gen4, Mini1PMG3 is 1PM Mini Gen3,
--- Plus1PM is Plus 1PM and DimmerG4US is Dimmer Gen4 US. A part with no rule stays as the device gave it.
--- @param app string
--- @return string name
local function built(app)
  local body, generation, region = app:match("^(.+)G(%d)(%u?%u?)$")
  local tail = ""
  if body then
    tail = " Gen" .. generation .. (region ~= "" and " " .. region or "")
  else
    body = app
  end
  local line = ""
  for _, word in ipairs(LINES) do
    local rest = body:match("^" .. word .. "([%u%d].*)$")
    if rest then
      line, body = word .. " ", rest
      break
    end
  end
  local size = ""
  local sized = body:match("^Mini([%u%d].*)$") or body:match("^(.+)Mini$")
  if sized then
    size, body = " Mini", sized
  end
  body = body:match("^S(%d.*)$") or body
  return line .. (WORDS[body] or body) .. size .. tail
end

--- A model's product name.
--- @param app any The app name, as S2PMG4 or Shelly25.
--- @return string|nil name As 2PM Gen4 or 2.5; nil when there is no app name.
function Models.name(app)
  if type(app) ~= "string" then
    return nil
  end
  return GEN1[app] or WHOLE[app] or built(app)
end

return Models
