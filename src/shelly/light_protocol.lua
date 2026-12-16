--- What the Shelly driver and a Shelly Light say to each other over the light's connection (class SHELLY_LIGHT). The
--- Shelly driver owns the device and speaks Shelly's RPC; the Shelly Light owns the Control4 light and speaks this.
---
--- Shelly driver to Shelly Light, each table serialized:
---   UPDATE_STATE      { light = ShellyLightInfo, state = ShellyLightState } The light's facts and where it is now: at
---                     each sync, after each change the device reports, and in answer to REFRESH_STATE.
---   UPDATE_DISCONNECT {} The device can't be reached, or no longer has this light.
--- Shelly Light to Shelly driver:
---   ENTITY_COMMAND    { body = ShellyLightSet } Put the light somewhere.
---   REFRESH_STATE     {} Send UPDATE_STATE now, when the device is reached.
---   CALIBRATE         {} Have the dimmer learn its load (Light.Calibrate), on a light whose info says it calibrates.

--- @class ShellyLightInfo
--- @field kind ShellyLightKind
--- @field color boolean It shows full color.
--- @field minK integer|nil Its warmest white in Kelvin, on a light with tunable white.
--- @field maxK integer|nil Its coolest white in Kelvin.
--- @field fades boolean Whether the device runs a change over the time it is given; it makes any change at once when false.
--- @field maxFadeMs integer|nil The longest fade the device runs, on one that has a limit below the proxy's.
--- @field minFadeMs integer|nil The shortest fade the device takes, on one that refuses a shorter one, 0 included.
--- @field calibrates boolean The device can learn the light's load: a dimmer that has Light.Calibrate.
--- @field calibrated boolean|nil Whether it has learned it, on a light that calibrates.
--- @field calibrating boolean|nil Whether it is learning it now, on a light that calibrates.

--- @class ShellyLightState
--- @field on boolean
--- @field brightness number 0 to 100.
--- @field rgb integer[]|nil Red, green and blue, each 0 to 255, while it shows a color.
--- @field ct integer|nil Kelvin, while it shows a white.
--- @field power number|nil Watts, on a light that meters.
--- @field energy number|nil kWh used since the device counted from, on a light that meters.

--- @class ShellyLightSet
--- @field on boolean
--- @field brightness number|nil 1 to 100; absent to leave it.
--- @field rgb integer[]|nil A color to show.
--- @field ct integer|nil A white to show, in Kelvin.
--- @field seconds number|nil How long the change takes; absent for an instant change.

--- @alias ShellyLightKind
--- | "light" # One dimmed channel: light:N.
--- | "rgb" # A color light: rgb:N.
--- | "rgbw" # A color light with a white channel: rgbw:N.
--- | "cct" # A tunable white light: cct:N.
--- | "rgbcct" # A light with color and tunable white: rgbcct:N.
--- | "joined" # A color light and a tunable white light on one strip: rgb:N and cct:N, as one light.

local LightProtocol = {}

LightProtocol.CLASS = "SHELLY_LIGHT"
LightProtocol.STATE = "UPDATE_STATE"
LightProtocol.OFFLINE = "UPDATE_DISCONNECT"
LightProtocol.SET = "ENTITY_COMMAND"
LightProtocol.REFRESH = "REFRESH_STATE"
LightProtocol.CALIBRATE = "CALIBRATE"

--- The Shelly Light's driver file, which the Shelly driver adds for each light.
LightProtocol.FILE = "shelly_light.c4z"

--- The Shelly Light's connection to its Shelly driver.
LightProtocol.CONSUMER_BINDING = 5002

return LightProtocol
