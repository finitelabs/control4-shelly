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
