# <span style="color:#4594D1">Changelog</span>

<!--
Template for a new release entry (copy below the heading, fill in, uncomment):

## v[Version] - YYYY-MM-DD

### Added
- Added

### Fixed
- Fixed

### Changed
- Changed

### Removed
- Removed
-->

## Unreleased

### Added

- Added a local connection to Shelly Gen1, Gen2, Gen3 and Gen4 devices, with
  Find and Add Shellys to add every one on the network.
- Added relays, inputs and buttons as Control4 connections, with their events,
  variables and commands.
- Added power, energy and three-phase metering, with In Use and Idle events for
  each output.
- Added temperature, humidity, flood, door and window, motion and presence
  readings, with Battery Low.
- Added battery Shellys that sleep between reports, read each time they wake.
- Added the Shelly Light driver for Shelly dimmers and color and tunable white
  lights.
- Added the Shelly Shade driver for Shelly covers and their slats, with
  calibration.
- Added the Shelly BLU driver for Bluetooth buttons and sensors that a Shelly
  hosts.
- Added encrypted connections, found and used on their own.
- Added firmware checks and updates, device modes and restarts from Composer and
  programming.
- Added a Connected conditional for programming.
- Added automatic driver updates for the whole suite.
- Added the Gen1 i3, Plug US, 1L, Uni and EM, with Short Then Long and Long Then
  Short Pressed events on the i3's buttons.
- Added the Uni's analog voltage and add-on temperature and humidity sensors,
  and the EM's reactive power per channel.
- Added the Gen1 Gas, with a Gas contact connection, its alarm, concentration,
  sensor, self-test and valve as variables, gas events, and commands for its
  valve, self-test and alarm.
- Added the Plus Smoke, with a Smoke contact connection, Smoke Detected and
  Smoke Cleared, its mute state as a variable, and a Mute Smoke Alarm command.
- Added events for inputs set to Count and Analog, with their pulse rate and
  their readings in the unit set in the Shelly app as variables.
- Added virtual components: a variable for each boolean, number, text and enum
  that programming can set, a Changed event for each, press events for virtual
  buttons, and a Press Virtual Button command.
- Added the Shelly Thermostat driver for the BLU TRV on a BLU Gateway Gen3 and
  the Gen1 TRV, with the room temperature, the heat setpoint, valve position and
  battery, and Start Boost and Stop Boost commands.

### Fixed

- Gen1 relays, plugs, dimmers and other Gen1 devices with outputs no longer have
  a Temperature connection. It showed the device's own internal temperature, not
  the room's.

<!-- #ifdef OSS -->

- Fixed the Prerelease Update Channel installing an older release when a newer
  beta was out.
- Fixed Update Drivers going back to an older release after Update Channel was
  set to Production.

<!-- #endif -->
