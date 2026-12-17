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

- Added the Shelly driver for Gen1, Gen2, Gen3 and Gen4 Shellys over the local
  network with no cloud service or hub, encrypted where a Shelly offers it, and
  Find and Add Shellys to add a driver for every Shelly it finds on the network
- Added a Control4 connection for each relay, button and switch input, with
  events for every press, variables and commands, and a Connected conditional
  for the Shelly
- Added power, energy and three-phase metering, with In Use and Idle events for
  each output
- Added flood, door and window, motion, presence, smoke and gas sensors as
  connections, variables and events, and temperature and humidity as connections
  and variables, with Battery Low
- Added support for battery Shellys, which sleep between reports
- Added the Shelly Light driver for dimmers and color and tunable white lights,
  with ramps, and calibration from Composer on a dimmer that learns its load
- Added the Shelly Shade driver for covers and their slats, with calibration
  from Composer
- Added the Shelly Thermostat driver for the BLU TRV on a BLU Gateway Gen3 and
  the Gen1 TRV, which a room can use as its thermostat, with boost, and
  calibration from Composer
- Added the Shelly BLU driver for Bluetooth buttons and sensors that a Shelly
  hosts
- Added the Shelly's virtual components as variables Control4 programming can
  set, with Changed events and virtual button presses
- Added firmware checks and updates, device modes and restarts from Composer,
  with update and restart commands for programming
- Added automatic driver updates for the whole suite
  <!-- #ifdef DRIVERCENTRAL -->
- Added a Support Code property, Cloud Monitoring and a Diagnostics Snapshot
  action
  <!-- #endif -->
