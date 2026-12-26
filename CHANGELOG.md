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

### Fixed

- Fixed the Shelly Thermostat's Temperature connection being listed under
  Audio/Video in Composer and never sending a reading. It is now a Control
  connection that gives the temperature to another driver. A thermostat already
  in a project gets it with the update, and the old entry goes away when the
  controller next restarts.

## v20261223 - 2026-12-23

### Added

- Added a light connection for each relay output, so a Shelly Light can control
  a light the relay switches, in scenes and load groups too
- Added Reset Energy, in Device Specific Actions and Execute Action, which sets
  a Gen2 or later Shelly's energy counts back to zero
- Added a Smoke Test event for smoke sensors that report when they are tested
- Added the Boost Active variable for a BLU TRV. Before, only a Gen1 TRV had it.

### Changed

- Changed firmware updates started from Control4 to restart the Shelly once more
  if it still needs it, except a battery Shelly

### Fixed

- Fixed keypad buttons linked to a Shelly light not lighting their LEDs as the
  light turns on and off

## v20261221 - 2026-12-21

### Fixed

- Fixed a new flood or smoke alarm firing no event, and not reaching the
  sensor's connection, when the driver never heard that the last one had ended
- Fixed a powered Gen1 Shelly that refuses the driver's URL being asked again
  every 15 seconds without end
- Fixed Zigbee showing the last Shelly's state after the driver is pointed at
  another Shelly
- Fixed Firmware Update Available firing again for the same firmware after a
  power cut
- Fixed a flood setting being dropped when a battery Shelly couldn't take it
  just then, rather than kept for its next wake
- Fixed a battery Shelly that wakes within a few seconds of going to sleep not
  being read until its next wake
- Fixed Firmware Update going blank for a sleeping battery Shelly after the
  driver or the controller restarts, until its next wake
- Fixed an output's In Use variable carrying over from the last Shelly after the
  driver is pointed at another one

## v20261219 - 2026-12-19

### Added

- Added the Shelly driver for Gen1, Gen2, Gen3 and Gen4 Shellys on the local
  network, with no cloud service or hub
- Added Find and Add Shellys, which adds a driver for every Shelly it finds on
  the network
- Added a Control4 connection for each relay, button and switch input, with
  events for every press, variables and commands, and a Connected conditional
  for the Shelly
- Added power, energy and three-phase metering, with In Use and Idle events for
  each output
- Added temperature, humidity, flood, door and window, motion, presence, smoke
  and gas sensors, with a Battery Low event
- Added support for battery Shellys, which sleep between reports
- Added the Shelly Light driver for dimmers and color and tunable white lights,
  with ramps, Advanced Lighting Scenes, load groups, and calibration from
  Composer on a dimmer that learns its load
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
