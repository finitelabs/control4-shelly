<!-- Copyright 2026 Finite Labs, LLC. All rights reserved. -->

# <span style="color:#4594D1">Shelly</span>

<img alt="Shelly" src="./images/header.png" width="240"/>

______________________________________________________________________

# <span style="color:#4594D1">Overview</span>

This driver connects Control4 to a Shelly device on the local network. It keeps
a live connection to the device, so changes made from the Shelly app or the
device itself show up at once.

# <span style="color:#4594D1">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Installer Setup](#installer-setup)
  - [Driver Properties](#driver-properties)
    - [Driver Settings](#driver-settings)
    - [Device Settings](#device-settings)
  - [Driver Actions](#driver-actions)
- [Programming](#programming)
  - [Events](#events)
- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#4594D1">System Requirements</span>

- Control4 OS 3.3+

> [!IMPORTANT]
> Update the controller to a supported OS before adding the driver.

# <span style="color:#4594D1">Installer Setup</span>

1. Add each Shelly to the Wi-Fi network with the Shelly app.
1. Give each Shelly a fixed IP address, with a DHCP reservation in the router.
1. Add the driver to the project and pick the Shelly in **Device**. For a Shelly
   the search can't see, enter its address in **IP Address** instead.
1. If the Shelly has a password, enter it in **Password**.

**Connection Status** reads `Connected` once the driver reaches the device.

To add the rest of the house's Shellys at once, run **Find and Add Shellys** on
that driver. It adds a driver for each Shelly not yet in the project, named from
the device, in the same room, and points each one at its device. Enter
**Password** on each new driver whose Shelly has one.

The driver follows its Shelly by its MAC address, so a new IP address from the
router is picked up on its own. A reservation still keeps another device from
taking the Shelly's address.

> [!CAUTION]
> Deleting the driver from a project also deletes its bindings and programming.

## Driver Properties

### Driver Settings

#### Driver Status (read-only)

Displays the current status of the driver.

#### Driver Version (read-only)

Displays the current version of the driver. To read it from Composer's Lua tab:

```lua
print(Properties["Driver Version"])
```

The Lua tab prints the build date it was stamped with:

```
20261014
```

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug | 5 - Trace | 6 - Ultra \]

Sets the logging level. Default is `3 - Info`.

> [!TIP]
> To capture a log for a support request:
>
> 1. Set **Log Level** to `5 - Trace`.
> 1. Set **Log Mode** to `Print`.
> 1. Send the output from Composer's Lua tab as described under
>    [Support](#support).

#### Log Mode \[ **_Off_** | Print | Log | Print and Log \]

Sets the logging mode. Default is `Off`.

> [!WARNING]
> `Log` and `Print and Log` write to the controller's log files. Set it back to
> `Off` when you are done.

### Device Settings

#### Device

Lists the Shellys found on the network as `Name (address)`, with the name set on
the device, or its id when it has none. Picking one sets **IP Address** and
makes it this driver's device. The list is filled when the driver starts with
**IP Address** blank, each time **Find and Add Shellys** runs, and each time the
driver looks for its device while the device is offline.

Gen1 Shellys are listed with `Gen1 not yet supported`. This version of the
driver doesn't connect to them, so picking one changes nothing.

#### IP Address

The Shelly's IP address on the local network, set by **Device** or typed in. A
typed address is for whichever Shelly answers there: the driver takes that
device's MAC address when it connects.

When the device stops answering, the driver looks for it on the network, first
after 30 seconds and then twice as long each time up to every 10 minutes, and
moves **IP Address** to the address it answers at now.

#### Password

The device's password, if one is set in the Shelly app or the device's web page.
Leave it blank for a device without one.

#### Connection Status (read-only)

Displays the state of the connection to the device:

- `Connected`: the driver has a live connection.
- `Connecting`: the driver is opening the connection.
- `Set the IP Address`: **IP Address** is blank.
- `Password Required`: the device has a password and **Password** is blank.
- `Password Incorrect`: the device refused **Password**. The driver waits for a
  new password before it tries again.
- `Too many failed logins, retrying in 60 seconds`: the device is refusing
  logins for a while after several wrong passwords.
- `Offline, retrying in N seconds`: the device didn't answer. The wait grows up
  to 5 minutes between tries.
- `Encrypted Connection Required (not yet supported)`: the device accepts only
  encrypted connections. This version of the driver can't connect to it.
- `A different Shelly (02:00:00:00:C0:DE) answers at this address`: another
  Shelly took the address. The driver stops talking to it and looks for its own
  device on the network.

#### Model (read-only)

Displays the device's model and generation, as the device reports it.

#### Firmware (read-only)

Displays the device's installed firmware version.

#### Encrypted Connection (read-only)

Displays `Yes` when the device accepts only encrypted connections.

#### Signal Strength (read-only)

Displays the device's Wi-Fi signal in dBm, updated as the device reports it.

#### MAC Address (read-only)

Displays the device's hardware address.

## Driver Actions

### Find and Add Shellys

Searches the network and adds a driver, in this driver's room, for each Gen2,
Gen3 or Gen4 Shelly the project doesn't have yet. A Shelly counts as in the
project when a Shelly driver shows its MAC address or has its IP address. Each
new driver is named from the device, or from its model and the end of its MAC
address, and gets the device's IP address. The drivers are added one at a time,
a few seconds apart; the Lua tab shows how many were added.

Nothing is ever added unless this action is run.

### Refresh Device

Reads the device's full status again, or reconnects if the driver is not
connected.

# <span style="color:#4594D1">Programming</span>

## Events

### Connected

Fires when the driver connects to the Shelly, at start and after every
reconnect.

### Lost Connection

Fires when the driver loses its connection to the Shelly.

# <span style="color:#4594D1">Support</span>

If you have any questions or issues, you can file an issue on GitHub:

https://github.com/finitelabs/control4-shelly/issues/new

> Include the driver version and the controller's OS version in the issue.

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
