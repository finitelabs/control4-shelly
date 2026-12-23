--- What the Shelly driver and a Shelly Thermostat say to each other over the thermostat's connection (class
--- SHELLY_THERMOSTAT). The Shelly driver owns the device and speaks Shelly's RPC; the Shelly Thermostat owns one
--- radiator valve as a Control4 thermostat.
---
--- Shelly driver to Shelly Thermostat, each table serialized:
---   UPDATE_STATE      { entity = ShellyThermostatInfo, state = ShellyThermostatState, change = ShellyThermostatChange,
---                       refused = integer|nil, waiting = number|nil } The valve's readings: at each sync, after
---                     each change the device reports, in answer to REFRESH_STATE, and when the device refused the
---                     command with id `refused`. `waiting` is a target in Celsius that didn't reach a Gen1 TRV, which
---                     the Shelly driver sends again once the TRV answers.
---   UPDATE_DISCONNECT {} The device can't be reached, or no longer has this valve.
--- Shelly Thermostat to Shelly driver:
---   ENTITY_COMMAND    { body = ShellyThermostatCommand } Set the target, start or stop a boost, or calibrate.
---   REFRESH_STATE     {} Read the valve and send UPDATE_STATE, when the device is reached.

--- @class ShellyThermostatInfo
--- @field minC number The lowest target it takes, in Celsius.
--- @field maxC number The highest target it takes, in Celsius.
--- @field boostKnown boolean|nil Whether it can say that a boost is running; nil while that isn't known yet.

--- @class ShellyThermostatState
--- @field currentC number|nil The temperature it reads, in Celsius.
--- @field targetC number|nil The temperature it holds the room at, in Celsius.
--- @field valve number|nil How far the valve is open, 0 to 100; absent while it isn't calibrated.
--- @field battery number|nil Its battery, 0 to 100.
--- @field boosting boolean|nil Whether a boost is running; absent where the device doesn't say.
--- @field errors string[] What the device says is wrong, in its own words; for a BLU TRV also not_heard when its
--- gateway hasn't heard from it in a while, and gateway_firmware_too_old when the gateway's status lacks its readings.

--- @alias ShellyThermostatChange
--- | "snapshot" # Told at a sync.
--- | "report" # The device reported a change.
--- | "answer" # The answer to a read or a refused command.

--- @class ShellyThermostatCommand
--- @field op "target"|"boost"|"stop_boost"|"calibrate"
--- @field targetC number|nil The target in Celsius, with target.
--- @field minutes number|nil How long to boost, with boost; the device's own default when absent.
--- @field id integer The command's id, named again by `refused`.

local ThermostatProtocol = {}

ThermostatProtocol.CLASS = "SHELLY_THERMOSTAT"
ThermostatProtocol.STATE = "UPDATE_STATE"
ThermostatProtocol.OFFLINE = "UPDATE_DISCONNECT"
ThermostatProtocol.COMMAND = "ENTITY_COMMAND"
ThermostatProtocol.REFRESH = "REFRESH_STATE"

--- The Shelly Thermostat's driver file, which the Shelly driver adds for each valve.
ThermostatProtocol.FILE = "shelly_thermostat.c4z"

--- The Shelly Thermostat's connection to its Shelly driver.
ThermostatProtocol.CONSUMER_BINDING = 5002

return ThermostatProtocol
