--- What the Shelly driver and a Shelly Shade say to each other over the shade's connection (class SHELLY_SHADE). The
--- Shelly driver owns the device and speaks Shelly's RPC; the Shelly Shade owns one aspect of a cover (its lift, or
--- its slats' tilt) as a Control4 blind, through the shared blind library (lib.blind), and speaks that library's words.
---
--- Shelly driver to Shelly Shade, each table serialized:
---   UPDATE_STATE      { entity = ShellyShadeInfo, state = ShellyShadeState, change = ShellyShadeChange,
---                       refused = integer|nil, unsupported = boolean|nil } Where the cover is: at each sync, after
---                     each change the device reports, in answer to REFRESH_STATE, and when the device refused the
---                     command with id `refused`.
---   UPDATE_DISCONNECT {} The device can't be reached, or no longer has this cover.
--- Shelly Shade to Shelly driver:
---   ENTITY_COMMAND    { body = ShellyShadeCommand } Move the cover.
---   REFRESH_STATE     {} Read the cover and send UPDATE_STATE, when the device is reached.
---   CALIBRATE         {} Have the cover learn its travel.

--- @class ShellyShadeInfo
--- @field aspect "lift"|"tilt"
--- @field position boolean It reports its level.
--- @field go boolean It takes a level.
--- @field stop boolean It takes a stop.
--- @field ends boolean It takes open and close of its own.
--- @field motion boolean|nil It says opening or closing for as long as it moves; absent for slats, which never do.
--- @field calibrated boolean The cover knows its travel, so has a position.
--- @field calibrationStopped string|nil Why the cover's last calibration stopped, as the device gives it, until the next one starts or succeeds.

--- @class ShellyShadeState
--- @field level number|nil 0 closed to 100 open; absent while not known.
--- @field target number|nil Where it is heading, while it travels to a level.
--- @field moving "opening"|"closing"|"stopped"|nil
--- @field partWay boolean|nil A cover with no level says it stopped at neither end.
--- @field power number|nil The motor's power in watts, on a lift whose device meters it.
--- @field energy number|nil kWh used since the device counted from, on a lift whose device meters it.

--- @alias ShellyShadeChange
--- | "snapshot" # Told at a sync.
--- | "report" # The device reported a change.
--- | "answer" # The answer to a read or a refused command.

--- @class ShellyShadeCommand
--- @field op "open"|"close"|"stop"|"go"
--- @field level number|nil 0 to 100, with go.
--- @field id integer The command's id, named again by `refused`.

local ShadeProtocol = {}

ShadeProtocol.CLASS = "SHELLY_SHADE"
ShadeProtocol.STATE = "UPDATE_STATE"
ShadeProtocol.OFFLINE = "UPDATE_DISCONNECT"
ShadeProtocol.COMMAND = "ENTITY_COMMAND"
ShadeProtocol.REFRESH = "REFRESH_STATE"
ShadeProtocol.CALIBRATE = "CALIBRATE"

--- The Shelly Shade's driver file, which the Shelly driver adds for each shade.
ShadeProtocol.FILE = "shelly_shade.c4z"

--- The Shelly Shade's connection to its Shelly driver.
ShadeProtocol.CONSUMER_BINDING = 5002

return ShadeProtocol
