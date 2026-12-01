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

- Added a live connection to a Shelly Gen2, Gen3 or Gen4 device by its IP
  address, with the device's password when it has one.
- Added Connection Status, Model, Firmware, Encrypted Connection, Signal
  Strength and MAC Address properties.
- Added Connected and Lost Connection events.
- Added the Refresh Device action.
- Added the Device property, which lists the Shellys found on the network and
  sets IP Address to the one picked.
- Added the Find and Add Shellys action, which adds a driver for each Shelly not
  yet in the project, in the same room.
- Added following the Shelly by its MAC address when its IP address changes.
- Added a relay connection, On and Off events and an OUTPUT_N_STATE variable for
  each output.
- Added a contact sensor connection for each input set to Switch.
- Added a COUNTER_N variable for each input set to Count, and an INPUT_N_PERCENT
  variable for each input set to Analog.
- Added a button link connection and Pressed, Released, Double Pressed, Triple
  Pressed and Long Pressed events for each input set to Button.
- Added the Turn Output On, Turn Output Off, Toggle Output and Turn Output On
  For commands.
- Added OUTPUT_N_POWER, OUTPUT_N_VOLTAGE, OUTPUT_N_CURRENT, OUTPUT_N_ENERGY and
  OUTPUT_N_RETURNED_ENERGY variables for each output that meters power.
- Added the Output N In Use Level and Output N Idle Level properties, In Use and
  Idle events, and an OUTPUT_N_IN_USE variable for each output that meters
  power.
- Added variables for energy meters: per-phase and total power, apparent power,
  voltage, current, power factor, frequency and energy, used and returned, on a
  three-phase meter, and the same per channel on a single-circuit meter.
- Added reading the Shelly's settings again when they change, so connections
  follow renamed, added, removed and retyped outputs and inputs.
- Added the Shelly Shade driver, a Control4 blind for each Shelly cover and for
  its slats, with the Set Up Shades and Calibrate actions.
- Added encrypted connections to Shellys that accept only those, as units that
  ship with firmware 2.0 or later do. The driver finds this out on its own and
  remembers it.
- Added BLU devices through a Gen2 Pro, Gen3 or Gen4 Shelly: the Add BLU Devices
  action and the BLU Device and BLU Key properties to add one, and the Set Up
  BLU Devices action.
- Added the Shelly BLU driver, one per BLU device, which the Shelly driver adds
  and binds on its own: a button link and press events for each button, contact
  sensor connections for door, window and motion sensors, temperature and
  humidity connections, Battery Low, and variables for battery, signal, light
  level and rotation. Every Shelly that hosts the device reports to its one
  Shelly BLU, a press heard by several is acted on once, and Last Host shows
  which Shelly heard it last.
- Added firmware updates: the Firmware Update and Firmware Channel properties,
  the Check for Firmware Update and Update Firmware actions, and the Firmware
  Update Available event. The driver updates a Shelly only when Update Firmware
  runs.
- Added the Restart Device action.
- Added the Device Mode property, which puts a Shelly with modes, such as a 2PM
  or a 3EM, in another mode and sets up its connections for it.
- Added the Zigbee property for a Shelly that can run Zigbee, which hosts no BLU
  devices while it does.
- Added Gen1 Shellys: the Shelly 1, 1PM, 2.5 (relay and roller), Dimmer 2 and
  Plug S, with their outputs, inputs, buttons, roller and light, power metering,
  firmware updates, Restart Device and Device Mode. The driver tells a Gen1
  device apart on its own, hears of its changes through action URLs it sets only
  where none is set, or over CoIoT once this controller is the device's peer,
  and reads it again every 30 seconds. Find and Add Shellys adds them too. The
  action URLs stay on the device after the driver is removed.
- Added Gen1 lights: the RGBW2 in color and white modes, the Duo, the Duo RGBW
  and the Vintage, each with a Shelly Light, and Device Mode between color and
  white.
- Added Gen1 battery sensors: the H&T, Flood, Door/Window 2 and Button1, read
  when they wake and call the driver's action URLs, with Sleeping while they
  sleep, and the Motion. They get the same temperature, humidity, flood and
  battery connections, variables and events as a Gen2 sensor, a Door/Window
  connection and events for the Door/Window 2, a Motion connection and events
  for the Motion, and button presses for the Button1.
- Added the Username property, for a Gen1 Shelly whose login name was changed.
- Added the Use This Controller for CoIoT action and the CoIoT Peer property for
  a Gen1 Shelly. The driver never takes a device off CoIoT multicast on its own,
  as other systems may read it.
