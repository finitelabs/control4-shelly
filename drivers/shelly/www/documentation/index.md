<!-- Copyright 2026 Finite Labs, LLC. Licensed under the GNU AGPL-3.0. -->

<style>
@media print {
   .noprint {
      visibility: hidden;
      display: none;
   }
   * {
        -webkit-print-color-adjust: exact;
        print-color-adjust: exact;
    }
}
</style>

<img alt="Shelly" src="./images/header.png" width="500"/>

______________________________________________________________________

# <span style="color:#4594D1">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4 or Shelly.

This driver connects Control4 to a Shelly device on the local network. It keeps
a live connection to the device, so changes made from the Shelly app or the
device itself show up at once. A battery Shelly, which sleeps between reports,
reports to the driver when it wakes instead; see
[Battery Shellys](#battery-shellys). A Gen1 Shelly keeps no connection open; see
[Gen1 Shellys](#gen1-shellys).

# <span style="color:#4594D1">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Included Drivers](#included-drivers)
  - [Shelly](#shelly)
  - [Shelly Light](#shelly-light)
  - [Shelly Shade](#shelly-shade)
  - [Shelly Thermostat](#shelly-thermostat)
  - [Shelly BLU](#shelly-blu)
- [Compatibility](#compatibility)
- [Installer Setup](#installer-setup)
  <!-- #ifdef DRIVERCENTRAL -->
  - [DriverCentral Cloud Setup](#drivercentral-cloud-setup)
  <!-- #endif -->
  - [Installing the Drivers](#installing-the-drivers)
  - [Adding a Shelly](#adding-a-shelly)
  - [Driver Properties](#driver-properties)
    - [Cloud Settings](#cloud-settings)
    - [Driver Settings](#driver-settings)
    - [Connection Settings](#connection-settings)
    - [Device Settings](#device-settings)
    - [BLU Settings](#blu-settings)
    - [Power Settings](#power-settings)
  - [Driver Actions](#driver-actions)
  - [Connections](#connections)
  - [Battery Shellys](#battery-shellys)
  - [Virtual Components](#virtual-components)
  - [Gen1 Shellys](#gen1-shellys)
  - [BLU Devices](#blu-devices)
  - [Radiator Valves](#radiator-valves)
- [Programming](#programming)
  - [Events](#events)
  - [Conditionals](#conditionals)
  - [Variables](#variables)
  - [Commands](#commands)

<!-- #ifdef DRIVERCENTRAL -->

- [Developer Information](#developer-information)

<!-- #endif -->

- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#4594D1">System Requirements</span>

- Control4 OS 3.3+

> [!IMPORTANT]
> Update the controller to a supported OS before adding the driver.

# <span style="color:#4594D1">Included Drivers</span>

## Shelly

One Shelly device on the local network, Gen1 to Gen4. Add one per Shelly.

**Key features:**

- Relays, inputs and buttons as Control4 connections, with events and variables
- Power, energy and three-phase metering
- Temperature, humidity, flood, door/window, motion, gas and presence readings
- Battery Shellys that sleep between reports
- Firmware checks and updates, device modes and restarts from Composer
- Adds and binds a Shelly Light, Shelly Shade, Shelly Thermostat or Shelly BLU
  for each light, cover, radiator valve or BLU device

## Shelly Light

One light of a Shelly: a dimmer, a color or tunable white light, or one channel
of a multi-channel controller.

**Key features:**

- On, off and level, with ramps
- Full color and tunable white where the light has them
- Power and energy variables on a light that meters
- Calibration from Composer or programming, on a dimmer that learns its load

## Shelly Shade

One cover of a Shelly, or its slats.

**Key features:**

- Open, close, stop and set a level
- Slat tilt as its own shade
- Calibration from Composer or programming

## Shelly Thermostat

One radiator valve: a BLU TRV on a BLU Gateway Gen3, or a Gen1 Shelly TRV.

**Key features:**

- Room temperature and heat setpoint, in Celsius or Fahrenheit
- Valve position and battery as variables
- Boost from programming

## Shelly BLU

One Shelly BLU (Bluetooth) device that a Shelly hosts.

**Key features:**

- Button presses as events
- Readings such as temperature, humidity, illuminance, contact and motion
- One driver per device, however many Shellys hear it

Each companion driver has its own documentation in Composer Pro.

# <span style="color:#4594D1">Compatibility</span>

| Shellys                                                                              | Supported |
| ------------------------------------------------------------------------------------ | --------- |
| Gen2, Gen3 and Gen4 relays, plugs, dimmers, lights, covers, meters and sensors       | ✅        |
| Gen2 and later battery sensors                                                       | ✅        |
| Virtual components on Gen2 Pro, Gen3 and Gen4                                        | ✅        |
| Gen1 Shelly 1, 1PM, 1L, 2, 2.5, 4Pro, Plug, Plug E, Plug S, Plug US, i3, Uni and Air | ✅        |
| Gen1 Dimmer, Dimmer 2, RGBW, RGBW2, Bulb, Duo, Duo RGBW and Vintage                  | ✅        |
| Gen1 EM and 3EM                                                                      | ✅        |
| Gen1 H&T, Flood, Door/Window, Door/Window 2, Smoke, Button1, Motion, Sense and Gas   | ✅        |
| Gen1 TRV                                                                             | ✅        |
| BLU devices, through a Shelly that can host them                                     | ✅        |
| BLU TRV, through a BLU Gateway Gen3                                                  | ✅        |
| The Gen1 Sense's IR blaster                                                          | ❌        |
| The Wall Display's thermostat                                                        | ❌        |

# <span style="color:#4594D1">Installer Setup</span>

<!-- #ifdef DRIVERCENTRAL -->

## DriverCentral Cloud Setup

> If you already have the
> [DriverCentral Cloud driver](https://drivercentral.io/platforms/control4-drivers/utility/drivercentral-cloud-driver/)
> installed in your project you can continue to
> [Installing the Drivers](#installing-the-drivers).

This driver suite relies on the DriverCentral Cloud driver to manage licensing
and automatic updates. If you are new to using DriverCentral you can refer to
their [Cloud Driver](https://help.drivercentral.io/407519-Cloud-Driver)
documentation for setting it up.

<!-- #endif -->

## Installing the Drivers

<!-- #ifdef DRIVERCENTRAL -->

1. Download the latest `control4-shelly.zip` from
   [DriverCentral](https://drivercentral.io/platforms/control4-drivers/utility/shelly-local).

1. Extract and install the `.c4z` driver files: `shelly.c4z`,
   `shelly_light.c4z`, `shelly_shade.c4z`, `shelly_thermostat.c4z` and
   `shelly_blu.c4z`.

1. Use the "Search" tab in Composer Pro to find the Shelly driver and add it to
   your project.

1. Select the newly added driver in the "System Design" tab. `Cloud Status`
   shows the license state: `License Activated` with a license, otherwise
   `Trial Running` and the trial time left. Without an active license or trial
   the driver stops talking to its Shelly, and `Driver Status` says so, until a
   license is active.

1. You can refresh license status by selecting the "DriverCentral Cloud" driver
   in the "System Design" tab and perform the "Check Drivers" action.

   <img alt="Check Drivers" src="./images/check-drivers.png" width="300"/>

<!-- #else -->

1. Download the latest `control4-shelly.zip` from
   [GitHub](https://github.com/finitelabs/control4-shelly/releases/latest).

1. Extract and install the `.c4z` driver files: `shelly.c4z`,
   `shelly_light.c4z`, `shelly_shade.c4z`, `shelly_thermostat.c4z` and
   `shelly_blu.c4z`.

1. Use the "Search" tab in Composer Pro to find the Shelly driver and add it to
   your project.

<!-- #endif -->

Install the Shelly Light, Shelly Shade, Shelly Thermostat and Shelly BLU drivers
too, even if you add none yourself: the Shelly driver adds them when its Shelly
has lights, covers, radiator valves or BLU devices.

## Adding a Shelly

1. Add each Shelly to the Wi-Fi network with the Shelly app.
1. Give each Shelly a fixed IP address, with a DHCP reservation in the router.
1. Add the driver to the project and pick the Shelly in **Device**. For a Shelly
   the search can't see, enter its address in **IP Address** instead.
1. If the Shelly has a password, enter it in **Password**.

**Driver Status** reads `Connected` once the driver reaches the device.

To add the rest of the house's Shellys at once, run **Find and Add Shellys** on
that driver. It adds a driver for each Shelly not yet in the project, named from
the device, in the same room, and points each one at its device. Enter
**Password** on each new driver whose Shelly has one.

A Shelly with lights (a dimmer, or a color or tunable white controller) gets a
**Shelly Light** driver for each light, added and bound in the same room. See
[Set Up Connected Devices](#set-up-connected-devices).

A Shelly with a cover (a 2PM in its cover mode, for one) gets a **Shelly Shade**
driver for the cover the same way, and a second one for its slats when slat
control is on and the cover is calibrated. See
[Set Up Connected Devices](#set-up-connected-devices).

A BLU Gateway Gen3 with BLU TRVs, or a Gen1 Shelly TRV, gets a **Shelly
Thermostat** driver for each valve the same way. See
[Radiator Valves](#radiator-valves).

The driver finds its Shelly again when the router gives it a new IP address. A
reservation still keeps another device from taking the Shelly's address.

> [!CAUTION]
> Deleting the driver from a project also deletes its bindings and programming.

## Driver Properties

### Cloud Settings

<!-- #ifdef DRIVERCENTRAL -->

#### Cloud Status (read-only)

Displays the DriverCentral cloud license status. To refresh it, select the
"DriverCentral Cloud" driver in the "System Design" tab and perform the "Check
Drivers" action.

<img alt="Check Drivers" src="./images/check-drivers.png" width="300"/>

<!-- #endif -->

#### Automatic Updates \[ Off | **_On_** \]

Enables or disables automatic driver updates. Default is `On`. Changing it on
any Shelly driver changes it on all the drivers of the suite, so they update
together.

<!-- #ifndef DRIVERCENTRAL -->

#### Update Channel \[ **_Production_** | Prerelease \]

Selects which release channel automatic updates pull from. Default is
`Production`.

<!-- #endif -->

### Driver Settings

#### Driver Status (read-only)

Displays the state of the driver and its connection to the device:

- `Connected`: the driver has a live connection.
- `Connecting`: the driver is opening the connection.
- `Not configured: pick a Shelly in Device or enter its IP Address`: **IP
  Address** is blank.
- `Password Required`: the device has a password and **Password** is blank.
- `Password Incorrect`: the device refused **Password**. The driver waits for a
  new password before it tries again.
- `Too many failed logins, retrying in 60 seconds`: the device is refusing
  logins for a while after several wrong passwords.
- `Offline, retrying in N seconds`: the device didn't answer. The wait grows up
  to 5 minutes between tries.
- `Sleeping`: a battery Shelly is asleep. The driver keeps its last readings and
  waits for it to report; see [Battery Shellys](#battery-shellys).
- `This Gen1 Shelly (SHSPOT-1) isn't supported`: a Gen1 model this version of
  the driver doesn't connect to answers at **IP Address**.
- `A different Shelly (02:00:00:00:C0:DE) answers at this address`: another
  Shelly took the address. The driver stops talking to it and looks for its own
  device on the network.
- `No free port for the webhooks (tried N-M)`: a battery Shelly's driver
  couldn't listen on **Webhook Port** or the next few ports.

<!-- #ifdef DRIVERCENTRAL -->

- `No active license`: the driver has no DriverCentral license, so it doesn't
  connect.

<!-- #endif -->

When the Shelly has changed settings it applies only after a restart,
`Connected` and `Sleeping` gain `: restart needed ('Restart Device' to apply)`
(on a battery Shelly, `restart the Shelly`), and the driver logs it once. It
goes away once the Shelly has restarted.

#### Driver Version (read-only)

Displays the current version of the driver. To read it from Composer's Lua tab:

```lua
print(Properties["Driver Version"])
```

The Lua tab prints the build date it was stamped with:

```
20261014
```

<!-- #ifdef DRIVERCENTRAL -->

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug \]

Sets the logging level. Default is `3 - Info`. While a Support Code has
Composer's Lua tab open, it also offers `5 - Trace` and `6 - Ultra`.

> [!TIP]
> To capture a log for a support request:
>
> 1. Set **Log Level** to `4 - Debug`.
> 1. Set **Log Mode** to `Print`.
> 1. Send the output from Composer's Lua tab as described under
>    [Support](#support).

<!-- #else -->

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug | 5 - Trace | 6 - Ultra \]

Sets the logging level. Default is `3 - Info`.

> [!TIP]
> To capture a log for a support request:
>
> 1. Set **Log Level** to `5 - Trace`.
> 1. Set **Log Mode** to `Print`.
> 1. Send the output from Composer's Lua tab as described under
>    [Support](#support).

<!-- #endif -->

#### Log Mode \[ **_Off_** | Print | Log | Print and Log \]

Sets the logging mode. Default is `Off`.

> [!WARNING]
> `Log` and `Print and Log` write to the controller's log files. Set it back to
> `Off` when you are done.

<!-- #ifdef DRIVERCENTRAL -->

#### Support Code

Leave it blank unless Finite Labs support gives you a code: for an hour, it
opens Composer's Lua tab to this driver and adds `5 - Trace` and `6 - Ultra` to
Log Level.

#### Cloud Monitoring \[ Disabled | **_Enabled_** \]

When Enabled, the driver sends Finite Labs a short report once an hour, and a
report of each error it hits, at most 10 a minute, so problems in the driver can
be found and fixed. Set it to Disabled to send nothing.

A report holds the controller's MAC address and OS version, the driver's name,
version, device ID and DriverCentral license status, how much memory the driver
uses, and the sizes of its largest internal tables. An error report also holds
the error message and where in the driver it happened. Before a message is sent,
anything in it that looks like a password, token, key, network address or email
address is removed.

<!-- #endif -->

### Connection Settings

#### Device

Lists the Shellys found on the network as `Name (address)`, with the name set on
the device, or its id when it has none. Picking one sets **IP Address** and
makes it this driver's device. The list is filled when the driver starts with
**IP Address** blank, each time **Find and Add Shellys** runs, and each time the
driver looks for its device while the device is offline. A Shelly that another
Shelly driver in the project is already set up for is left out of the list.

Pick `Refresh List` to search again and list what's found, without adding
anything. The list shows `Searching...` until the search is done, and the Lua
tab says how many Shellys it found. A battery Shelly answers only while it is
awake, so press its button just before.

Gen1 relays, dimmers, plugs, inputs, meters, RGBW2s, bulbs and sensors are
listed like any other Shelly; see [Gen1 Shellys](#gen1-shellys). Other Gen1
models are listed with `Gen1 not yet supported`. This version of the driver
doesn't connect to them, so picking one changes nothing.

#### IP Address

The Shelly's IP address on the local network, set by **Device** or typed in. A
typed address is for whichever Shelly answers there: the driver takes that
device's MAC address when it connects.

When the device stops answering, the driver looks for it on the network and
moves **IP Address** to the address it answers at now.

A typed address also makes the driver try an unencrypted connection first again;
see **Encrypted Connection**.

#### Username

Shows only for a Gen1 Shelly. The login name set with its password: `admin`
unless it was changed on the device's web page.

#### Password

The device's password, if one is set in the Shelly app or the device's web page.
Leave it blank for a device without one.

#### Webhook Port

Shows only for a battery Shelly. The port on the controller that the device
reports to. The driver picks one; change it only if another service on the
controller uses that port. The device takes the new port the next time it wakes.
If the port is taken, the driver picks a free one nearby and shows it here.
Until the device's reports move there at its next wake, the driver keeps trying
the old port every 15 seconds, since the device still calls it. This covers a
port held for a moment after a driver update.

#### Encrypted Connection (read-only)

Displays `Yes` when the driver is connected to the device over an encrypted
connection, and `No` otherwise. The driver picks this on its own: a Shelly that
came with firmware 2.0 or later takes only encrypted connections, and there is
nothing to set.

#### Signal Strength (read-only)

Displays the device's Wi-Fi signal in dBm, updated as the device reports it.

### Device Settings

#### Device Specific Actions

Pick an action for this Shelly. The list holds only what this device can do, and
goes back to `(Select)` once an action starts. It hides when the device has
none.

- 'Update Firmware': shows while the Shelly offers newer firmware. Checks for
  new firmware, then has the Shelly install the newest on **Firmware Channel**.
  The Shelly restarts once the update is in, and the driver reconnects and shows
  the new version in **Firmware**. The Lua tab and **Firmware Update** show its
  progress. A Gen1 Shelly that can't download the firmware stops without
  restarting; **Firmware Update** then shows
  `Update failed: the Shelly couldn't download it`, and 'Update Firmware' can be
  picked again. The driver never updates a Shelly unless this is picked.
- 'Restart Device': shows once the driver has reached its Shelly, unless the
  Shelly sleeps. Restarts the Shelly. The driver reconnects once it is back.
- 'Gen1: Use This Controller for Updates': shows only for a Gen1 Shelly. Makes
  this controller the device's CoIoT peer, so it reports changes at once. Pick
  'Restart Device' afterwards; the device takes the peer only when it restarts.
  A battery Shelly is set at its next wake and restarted then; see
  [Gen1 Battery Shellys](#gen1-battery-shellys). The device then stops
  multicasting CoIoT, so other systems reading it, such as home automation hubs,
  lose its pushed changes. See [Gen1 Shellys](#gen1-shellys).
- 'Detach Buttons from Lights': shows while a light's own buttons control it on
  the device, as on a Gen2 or later dimmer. Sets each such light's input to
  Detached, so its buttons only report presses for Control4 to act on. While the
  controller is offline, those buttons don't control the light.
- 'Reattach Buttons to Lights': shows while a light that 'Detach Buttons from
  Lights' detached is still detached. Gives each such light back the input mode
  it had.

'Update Firmware' and 'Restart Device' can also be run from programming, as can
**Refresh Device**; see [Commands](#commands).

#### Model (read-only)

Displays the device's model and generation, as the device reports it.

#### MAC Address (read-only)

Displays the device's hardware address.

#### Firmware (read-only)

Displays the device's installed firmware version, such as `1.3.3` or
`2.2.2-beta1`. A pre-release build's tag (as in `1.2.2-i4g3prod0`) is left off.

#### Firmware Update (read-only)

Displays newer firmware the Shelly offers on the channel **Firmware Channel**
picks, such as `1.7.0 available` or `Beta 1.8.0-beta1 available`, or
`Up to date`. The Shelly checks for new firmware once a day on its own, and the
driver reads the result each time it syncs. While an update runs it shows its
progress, then `Restarting to finish the update`, and a failed update shows the
Shelly's reason until the next check or update.

#### Firmware Channel \[ **_Stable_** | Beta \]

The firmware 'Update Firmware' in **Device Specific Actions** installs. `Beta`
takes a beta when the Shelly offers one newer than its stable firmware, and
stable otherwise.

#### Device Mode

Shows only on a Shelly with more than one mode, such as a 2PM, which runs as two
switches or as one cover, a 3EM, which meters three phases or three single
circuits, or a Gen1 RGBW2, which runs as one color light or four dimmed ones.
Lists the modes the Shelly has, at the one it runs in. Picking another puts the
Shelly in it: the Shelly restarts, and the driver reads it again and sets up its
connections for the new mode, removing the ones the mode no longer has and
adding Shelly Lights and Shelly Shades for the new ones (see
[Set Up Connected Devices](#set-up-connected-devices)).

The list names each mode by what it does:

| Mode                        | What the Shelly runs as                                                                          |
| --------------------------- | ------------------------------------------------------------------------------------------------ |
| `Switches`                  | Its outputs as separate switches                                                                 |
| `Cover`                     | One cover                                                                                        |
| `Three-Phase Meter`         | One meter across three phases                                                                    |
| `Three Single-Phase Meters` | Three meters, one per circuit                                                                    |
| `Dimmed Lights`             | Each output as its own dimmed light                                                              |
| `RGB Light`                 | One color light                                                                                  |
| `RGBW Light`                | One color light with a white channel                                                             |
| `Color Light`               | One color light with a white channel (Gen1)                                                      |
| `White`                     | On a Gen1 RGBW or RGBW2, four dimmed lights; on a Gen1 Bulb or Duo RGBW, one tunable white light |
| `RGB + Tunable White`       | One color light and one tunable white light                                                      |
| `Two Tunable White Lights`  | Two tunable white lights                                                                         |
| `RGB + Two Dimmed Lights`   | One color light and two dimmed lights                                                            |

A mode the driver doesn't know yet shows under the Shelly's own name for it.

> [!WARNING]
> A mode change deletes the Shelly's webhooks and schedules, including any made
> in the Shelly app. A connection the new mode doesn't have is removed with its
> bindings; a change back to a mode that has it brings the connection back with
> its bindings, while the device at the other end is still there and not bound
> to something else meanwhile.

#### Zigbee (read-only)

Shows only on a Shelly that can run Zigbee, such as a Gen4. Displays `On`, with
its network state when the Shelly gives one, or `Off`. While it is on, the
Shelly hosts no BLU devices; see [BLU Devices](#blu-devices).

#### CoIoT Peer (read-only)

Shows only for a Gen1 Shelly. Where it sends CoIoT changes: `multicast` when no
peer is set, which is how it comes, or the peer's address. After 'Gen1: Use This
Controller for Updates' it shows the new peer followed by `, after a restart`
until the driver reads the device again; see [Gen1 Shellys](#gen1-shellys).

### BLU Settings

Shows only on a Shelly that can host BLU devices.

#### BLU Device

Shows only on a Shelly that can host BLU devices. It lists the BLU devices the
Shelly has, each marked [X], then those the last scan found that it doesn't have
yet, each marked [ ]. Pick a [ ] device to add it to the Shelly, or an [X]
device to remove it; see [BLU Devices](#blu-devices).

Pick ' -- Scan' to have the Shelly look for BLU devices for 30 seconds. While it
looks, the list shows ' -- Scanning...', ' -- Stop Scan', which ends the scan
early and lists what it found, and ' -- Abort Scan', which ends it and lists
nothing new.

#### BLU Key

Shows with **BLU Device**. For a BLU device that encrypts its reports, its key
from the Shelly app, typed before picking the device in **BLU Device**. The
driver clears it as soon as a device is picked, whether the add works or not,
and never writes it to the log.

### Power Settings

Shows only while an output meters power.

#### Output N In Use Level / Output N Idle Level \[ 0 - 4000, default: **_0_** \]

The power in watts above which output N counts as in use, and below which it
counts as idle, for its In Use and Idle events. They show only for an output
that meters power, for outputs 1 to 4. Both at 0, the default, turn the events
off. One left at 0 takes the other's value, and an Idle level above the In Use
level is taken as the In Use level. Between the two levels an output stays as it
was, so a load that hovers near one level doesn't fire the events over and over.

## Driver Actions

### Find and Add Shellys

Searches the network and adds a driver, in this driver's room, for each
supported Shelly, Gen1 to Gen4, that the project doesn't have yet. Gen1 models
the driver doesn't connect to are left out. A Shelly counts as in the project
when a Shelly driver shows its MAC address or has its IP address. Each new
driver is named from the device, or from its model and the end of its MAC
address, and gets the device's IP address. The drivers are added one at a time,
a few seconds apart; the Lua tab shows how many were added.

A Gen1 Shelly answers only a search asked from the network's mDNS port, which
one Shelly driver at a time can use. If two drivers search at the same moment, a
Gen1 Shelly may be missing from one of them; run the action again.

Nothing is ever added unless this action is run.

### Refresh Device

Reads the device's full status again, or reconnects if the driver is not
connected.

### Set Up Connected Devices

Gives each part of the Shelly its own driver, bound to its connection: a Shelly
Light for each light, a Shelly Shade for each cover, a Shelly BLU for each BLU
device and a Shelly Thermostat for each radiator valve. It sets up the lights,
then the shades, the BLU devices and the thermostats, for whichever of them the
Shelly has. The Lua tab shows what it did, or that the Shelly has nothing to set
up.

The driver does this on its own when it first learns the Shelly's parts, and
again when they change, such as after a new device mode in the Shelly app,
switching a 2PM to its cover mode, calibrating a cover, adding a BLU device or
pairing a BLU TRV with a BLU Gateway. Run it by hand after unbinding or deleting
one of those drivers.

- **Lights, shades and thermostats:** a connection already bound is left alone.
  One bound to nothing gets, in order: the driver it was bound to before, one of
  the same kind in this room bound to nothing, or a new one, added in this room
  and named after this driver and the part. A Shelly with one light, shade or
  valve gives its driver this driver's name. A cover gets a second Shelly Shade
  on its Shade Tilt connection when it has slat control on and is calibrated.
- **BLU devices:** a device the project already has a Shelly BLU for, as when
  another Shelly hosts it too, keeps that one, and it is bound to this driver's
  BLU connection if no Shelly driver is bound to it. A new Shelly BLU is added
  in this room, named after the device.

A driver whose part is gone stays in the project, unbound.

<!-- #ifndef DRIVERCENTRAL -->

### Update Drivers

Checks for and installs the latest versions of all the suite's drivers from the
configured Update Channel.

<!-- #endif -->

<!-- #ifdef DRIVERCENTRAL -->

### Diagnostics Snapshot

Prints a report in the Lua output, and sends it to Finite Labs only while Cloud
Monitoring is Enabled.

<!-- #endif -->

## Connections

The driver adds a connection for each output and input the Shelly has, once it
first reaches the device, and keeps them in step with the device: renaming an
output or input in the Shelly app renames its connection, and one the device no
longer has is removed. Bindings stay in place through a rename, and come back
with a connection the device has again, as after a device mode or input type
change and back. Each is named from the device's name for it, or by its number,
from 1, when it has none.

### Output N (provider, dynamic)

A relay connection.

A relay connection for each output. A relay driver bound to it can turn the
output on or off, toggle it, or pulse it; the pulse uses the device's own timer,
so the output turns back off even if the controller restarts meanwhile. The
connection shows a change at once and puts it back if the Shelly refuses it.
While the Shelly is offline a command is not sent, and the connection keeps
showing the output's last known state.

An output whose input is set to Detached in the Shelly app is still a relay
here.

### Input N (provider, dynamic)

A contact sensor connection.

A contact sensor connection for each input set to Switch in the Shelly app,
Closed while the input is on.

### Input N Button (provider, dynamic)

A button link connection.

A button link for each input set to Button in the Shelly app. Bind it to a
keypad button's link, or to anything that takes one, and a press acts as a press
of that button: a tap as a tap, a long press as a hold until release.

> [!TIP]
> On a Gen2 or later dimmer whose buttons are linked to its own light in
> Control4, pick 'Detach Buttons from Lights' in
> [Device Specific Actions](#device-specific-actions). Otherwise the dimmer dims
> the light itself while a button is held and Control4 ramps it too, so a hold
> doesn't dim smoothly.

Changing an input's type in the Shelly app swaps its connection for the new
type's. Count and analog inputs get no connection; their readings go to
variables and events instead (see Programming).

### Light N (provider, dynamic)

A Shelly Light connection.

A connection for each light, which a Shelly Light driver binds to (see
[Set Up Connected Devices](#set-up-connected-devices)). A dimmer channel, a
color channel, a color channel with white, and a tunable white channel are each
one light. On a device in its color plus tunable white mode, the color and white
channels are one light: picking a color lights the color channels, picking a
white lights the white channels.

On a color channel with white, Control4 drives the color channels only: picking
a color turns the white channel off. A light lit by its white channel alone,
from the Shelly app, shows as white in Control4.

The Shelly Light is a Control4 light with brightness, color and color
temperature as the light has them, ramps, presets, Dim-To-Warm, scenes and
button links, and its own documentation covers it.

### Shade N / Shade N Tilt (provider, dynamic)

A Shelly Shade connection.

A Shade connection for each cover, and a Shade Tilt connection for each cover
with slat control on that is calibrated, which a Shelly Shade driver binds to
(see [Set Up Connected Devices](#set-up-connected-devices)). Each is named from
the device's name for the cover, or Shade 1, Shade 2 and so on when it has none.
The Shelly Shade on a Shade connection raises and lowers the cover; the one on a
Shade Tilt connection turns its slats. Turning slat control off, or a cover
losing its calibration, removes the Shade Tilt connection, since an uncalibrated
cover can't turn its slats.

The Shelly Shade is a Control4 blind, and its own documentation covers it.

### Thermostat N (provider, dynamic)

A Shelly Thermostat connection.

A connection for each radiator valve, named as the Shelly app names the valve,
or Thermostat 1, Thermostat 2 and so on when it has none, which a Shelly
Thermostat driver binds to (see
[Set Up Connected Devices](#set-up-connected-devices)). The Shelly Thermostat is
a Control4 thermostat, and its own documentation covers it.

### BLU device (provider, dynamic)

A Shelly BLU connection.

A connection for each BLU device the Shelly hosts, named as the Shelly app names
the device, or BLU 1, BLU 2 and so on when it has none, which a Shelly BLU
driver binds to (see [Set Up Connected Devices](#set-up-connected-devices)). It
gives the Shelly BLU the device's address. A device on several Shellys is bound
on one of them, which only sets the Shelly BLU up: every one of them reports to
it without a binding.

### Temperature / Humidity (provider, dynamic)

A temperature and humidity values connection.

A temperature connection for each temperature sensor and a humidity connection
for each humidity sensor, for a thermostat or anything else that takes a
temperature or humidity reading. The device's own sensor is plain Temperature or
Humidity, and add-on sensors are Temperature 2, Temperature 3 and so on. A
connection tells its reading when it is bound, when it is asked, and when the
reading changes by 0.1 or more. While a sensor can't read, such as an unplugged
add-on, its variables are removed and its connection tells nothing until it
reads again.

### Flood (provider, dynamic)

A contact sensor connection.

A contact sensor connection for each flood sensor, Opened while it detects water
and Closed while it is dry. A second flood sensor is Flood 2.

### Smoke (provider, dynamic)

A contact sensor connection.

A contact sensor connection for a Plus Smoke or Gen1 Smoke, Opened while it
detects smoke and Closed once it no longer does. A second sensor's connection is
Smoke 2.

### Door/Window (provider, dynamic)

A contact sensor connection.

A contact sensor connection for a Gen1 Door/Window or Door/Window 2, Opened
while the door or window is open and Closed while it is shut.

### Motion (provider, dynamic)

A contact sensor connection.

A contact sensor connection for a Gen1 Motion or Sense, Opened while it detects
motion and Closed once it no longer does.

### Gas (provider, dynamic)

A contact sensor connection.

A contact sensor connection for a Gen1 Gas, Opened while it reports a mild or
heavy gas leak and Closed otherwise. A passed self-test reads as Closed.

### Zone N (provider, dynamic)

A contact sensor connection.

A contact sensor connection for each presence zone, numbered from 1, Opened
while someone is in the zone and Closed while it is empty.

## BLU Devices

A Gen2 Pro, Gen3 or Gen4 Shelly on its standard firmware can host Shelly BLU
devices: buttons, door and window sensors, motion sensors and H&T sensors. A
Gen2 Plus Shelly, the original BLU Gateway and a Gen4 Shelly in Zigbee mode
can't. For a Gen4, **Zigbee** shows which it is, and ' -- Scan' in **BLU
Device** says when Zigbee is in the way.

Hosting BLU devices needs the Shelly's Bluetooth on. When it is off, a scan or
an add, from **BLU Device** or a Shelly BLU's `Add to Shellys in Range`, turns
it on first, and the Lua tab says so. A Shelly on older firmware applies it only
once restarted: the Lua tab and **Driver Status** then say so; pick
`Restart Device` in **Device Specific Actions**, then scan or add again. If the
Shelly won't turn it on, the Lua tab says to turn it on in the Shelly app.

To add one, put it in its pairing mode, pick ' -- Scan' in **BLU Device**, then
pick it, marked [ ], once the scan is done. To remove one from the Shelly, pick
it, marked [X]. In pairing mode a device keeps sending for a minute, which a
single press may not do long enough for the scan to hear it. On most BLU
devices, holding the button for 10 seconds starts it; the device's own guide has
the steps. For a device that encrypts its reports, type its key in **BLU Key**
first. Devices added in the Shelly app show up the same way.

The Shelly reports a reading, such as motion, light, temperature or humidity,
only once it has a sensor for it. Current Shelly firmware makes those itself
once the device sends the reading, and the Shelly app makes them when it adds a
device. For a device added here, the driver also has the Shelly make any that
are missing, which older firmware needs. Either way, a reading shows after the
device first sends it.

Each BLU device gets a **Shelly BLU** driver of its own, which has its button
links, sensor connections, events and variables; the Shelly BLU documentation
covers them. The driver adds it on its own (see
[Set Up Connected Devices](#set-up-connected-devices)) and binds it to the
device's [BLU connection](#blu-device-shelly-blu). A device added to more than
one Shelly, so each can hear it from where it sits, still has one Shelly BLU:
every Shelly that hosts the device reports to it, and a press that several of
them hear is acted on once. Its **Heard By** lists those Shellys, and its
`Add to Shellys in Range` action has every Shelly look for the device and add
it. Removing a device from a Shelly, or the Shelly's driver, leaves its Shelly
BLU in the project; it shows offline once no Shelly has the device.

A BLU button can also be linked straight to the Shelly's outputs in the Shelly
app. The Shelly acts on those links itself, and the driver leaves them alone:
the Lua tab says how many there are, since they can work against programming on
the same outputs.

## Radiator Valves

A BLU TRV paired with a BLU Gateway Gen3, and a Gen1 Shelly TRV, each get a
**Shelly Thermostat** driver (see
[Set Up Connected Devices](#set-up-connected-devices)). It shows the room
temperature the valve reads and the target it heats to, takes a new target from
Navigator or programming, and has the valve's position and battery as variables.
A BLU TRV is not also given a Shelly BLU.

A new target can take up to a minute to reach a BLU TRV, which the gateway
passes it to over Bluetooth. The Shelly Thermostat shows the new target at once
and holds it until the valve reports it. A Gen1 TRV saving power can miss a
target; the driver keeps it and sends it again the next time the valve answers.

A valve only heats, so Heat is its one mode, and it has no Off: the lowest
target it takes is 4 °C. The Wall Display's thermostat is not supported.

## Battery Shellys

A battery Shelly, such as the H&T Gen3 or the Flood Gen4, sleeps between reports
and can't keep a connection open. The driver tells one apart the first time it
connects, then:

- shows `Sleeping` in **Driver Status** while the device sleeps, without
  retrying, and keeps showing its last readings;
- listens on **Webhook Port** for the device's reports;
- while the device is awake, sets one webhook on it for each reading and alarm
  it reports, each pointing at the controller and carrying a key the driver
  makes for itself. Their names start with `c4-` and the driver's device ID. The
  driver adds, changes or removes only webhooks with both that name and its key,
  never one set in the Shelly app or by another controller, and stays within the
  device's 10 webhooks;
- when a webhook with its key arrives, updates the readings, fires the events,
  and connects to read the device's full status while it is still awake. The
  driver refuses a report without its key.

To add a battery Shelly, pick it in **Device** or type its **IP Address**, then
wake it: press its button. For 10 minutes after the address is set, until it
first answers, the driver asks the device every second and connects the moment
it is awake. If the 10 minutes pass first, pick **Refresh Device**, then wake it
again. Press the button again after changing **Webhook Port** or the device's
profile, or wait for its next report, so the driver can set its webhooks. The
driver keeps listening on the old port until it has moved them.

A report with the driver's key from a new address means the device moved: the
driver sets **IP Address** to it and connects there. An **IP Address** that
holds a host name is kept. If the controller's address changes, the device's
webhooks still point at the old one: press the device's button, then **Refresh
Device** while it is awake, so the driver can point them at the new one.

The Plus Smoke is a battery Shelly too. Its alarm and the alarm clearing each
come as a webhook. **Mute Smoke Alarm** reaches it only while it is awake, such
as while it sounds.

## Virtual Components

A Gen2 Pro, Gen3 or Gen4 Shelly can hold virtual components, made in the Shelly
app or by a script. The driver reads them when it connects, and again whenever
the device says one was added or removed:

- a boolean, number, text or enum component gets a variable named `Virtual` and
  its name as written, with each run of other characters as one space, such as
  `Virtual Gate status` for "Gate status". One with no name is `Virtual` and its
  type and ID, such as `Virtual Text 201`. Of two names that come out the same,
  the lower ID keeps it and the other ends in its ID;
- setting that variable from programming sets the component on the Shelly. A
  value the Shelly refuses, a number that isn't one, or a text that isn't one of
  an enum's options puts the variable back. Setting an enum's variable to empty
  clears its value. Until the driver has read the Shelly after a restart, a
  value set from programming is logged and put back;
- each fires `{Name} Changed` when its value changes, from any source;
- a button component fires `{Name} Pressed`, `Double Pressed`, `Triple Pressed`
  and `Long Pressed`, and **Press Virtual Button** presses it;
- a group only arranges the others in the Shelly app, so it gets nothing.

Renaming a component gives it a variable of the new name in place of the old
one; its events keep their place in programming. A name another component
already has stays with that one. A battery Shelly isn't asked for virtual
components.

## Gen1 Shellys

The driver connects to these Gen1 models: Shelly 1, Shelly 1PM, Shelly 1L,
Shelly 2 and 2.5 (in relay or roller mode), 4Pro, Dimmer, Dimmer 2, Plug, Plug
E, Plug S, Plug US, i3, Uni, Air, EM, 3EM, RGBW and RGBW2 (in color or white
mode), Bulb, Duo, Duo RGBW, Vintage, Sense, Gas and TRV, and the battery sensors
H&T, Flood, Door/Window, Door/Window 2, Smoke, Button1 and Motion (see
[Gen1 Battery Shellys](#gen1-battery-shellys)). Each gets the same connections,
variables and events as a Gen2 device with the same outputs, inputs, cover or
light. Pick one in **Device** or type its **IP Address**; the driver asks the
device which generation it is, and asks again if a device of the other
generation later answers at that address. If its login name isn't `admin`, enter
it in **Username**.

A Gen1 Shelly keeps no connection open, so the driver hears of changes in three
ways, and reads the device again on each:

- **CoIoT.** A Gen1 Shelly sends a short message on every change. With no peer
  set, which is how it comes, it multicasts these messages, and other systems
  such as home automation hubs may read them. The driver never changes that on
  its own, nor a peer that points at another host. To have the device send to
  this controller instead, pick 'Gen1: Use This Controller for Updates' in
  **Device Specific Actions**, then 'Restart Device' once: the device takes a
  new peer only when it restarts. The device then stops multicasting, so other
  systems reading it lose its pushed changes. If the driver's own port changes
  later, it moves its peer to the new port. **CoIoT Peer** shows where the
  device sends.
- **Action URLs.** When no CoIoT message arrives within 2 minutes of connecting,
  the driver puts its own URL in each of the device's button and output actions
  that has none, pointing at the controller and carrying the driver's key. When
  the controller's address or port changes, the driver updates its own URLs. An
  action with any other URL in it, set by an installer or another system, is
  left as it is. Firmware older than 1.8.0 has no action URLs. The driver's URLs
  stay on the device after the driver is removed; to clear them, open the
  device's web page, go to **Actions**, and empty each URL that points at the
  controller.
- **Reading the device** every 30 seconds, and every second while a cover moves.

A Gen1 input's presses are read from the device's count of them, so a single,
double, triple and long press each fire their event once the device reports the
press. Holding a button fires Long Pressed on release, not while held. An i3's
Button inputs also fire Short Then Long Pressed and Long Then Short Pressed.

A Gen1 device with outputs reports its own temperature, which isn't the room's,
so it gets no Temperature connection. Some models add their own parts:

- **1L:** its two inputs follow the kinds set for them on its relay.
- **Shelly 2:** its one meter measures both relays together, so its power and
  energy show on Output 1.
- **4Pro:** its four relays are Outputs 1 to 4, each with its own power and
  energy. Its inputs aren't read: its status doesn't give them.
- **Air:** its relay is Output 1, with power and energy, and its temperature
  probe gets a Temperature connection, as an add-on probe does.
- **Uni:** its analog input's voltage goes to `Analog 1 Voltage`. Its add-on
  temperature probes and humidity sensor get Temperature and Humidity
  connections, as Gen2 add-on sensors do; one that can't read shows no reading.
  An input set to Detached reads as a switch input.
- **EM:** its one relay is Output 1, and each of its two channels gives the
  `Channel {N}` variables, with reactive power. A channel without a clamp, or
  one the device says doesn't read, has no readings, and keeps its energy
  totals. Toggle turns its relay on or off from the state the driver last saw.
- **3EM:** its one relay is Output 1, and its three clamps read as one
  three-phase meter: the `Meter Phase {P}` power, voltage, current, power factor
  and energy variables, and `Meter Total Power` and the total energy. A phase
  the device says doesn't read has no readings, and keeps its energy. Toggle
  works as on the EM.
- **Sense:** a Motion connection, Motion Detected and Motion Cleared,
  Temperature, Humidity, `Illuminance` and `Battery`. It stays on Wi-Fi and has
  no action URLs, so the driver hears of a change by CoIoT, or when it next
  reads the device. Its IR blaster isn't supported.
- **Gas:** a Gas connection, the `Gas` variables and the gas events, and
  commands to open and close its valve, start its self-test and mute or unmute
  its alarm. Its alarm actions get the driver's URL like the output actions.

Gen1 lights get a Shelly Light each, as a Gen2 light does (see
[Set Up Connected Devices](#set-up-connected-devices)):

- **RGBW2 in color mode:** one color light. Its level is the device's gain.
- **RGBW2 in white mode:** four dimmed lights, one per channel.
- **Duo:** a tunable white from 2700 K to 6500 K.
- **RGBW:** as the RGBW2: one color light in color mode, and four dimmed lights
  in white mode.
- **Duo RGBW and Bulb:** a color light in color mode, and a tunable white from
  3000 K to 6500 K in white mode.
- **Dimmer and Vintage:** a dimmed light.

On a color light, setting a color turns its white channel off. If the device's
mode is changed in the Shelly app, the driver reads its settings again and swaps
its Shelly Lights to match.

**Device Mode** switches the RGBW, RGBW2, Bulb and Duo RGBW between color and
white. Gen1 lights fade for at most 5 seconds; a longer fade is cut to 5
seconds. The RGBW, the Bulb and the first Vintage take no fade, so they change
at once. A light effect started in the Shelly app isn't shown.

**Encrypted Connection** stays `No`: Gen1 Shellys have none.

### Gen1 Battery Shellys

The H&T, Flood, Door/Window, Door/Window 2, Smoke and Button1 sleep between
reports, so the driver can read them only while they are awake. They get:

- **H&T:** Temperature and Humidity connections and variables.
- **Flood:** a Flood connection, Flood Detected and Flood Cleared, and
  Temperature.
- **Door/Window 2:** a Door/Window connection, Door/Window Opened and
  Door/Window Closed, Temperature, and `Illuminance`.
- **Door/Window:** the same as the Door/Window 2, without Temperature.
- **Smoke:** a Smoke connection, Smoke Detected and Smoke Cleared, and
  Temperature. It calls the driver only when it detects smoke and when the smoke
  clears, so its Temperature and `Battery` update only then. It has no mute, so
  **Mute Smoke Alarm** doesn't reach it.
- **Button1:** an Input 1 Button link and the Input 1 press events: single,
  double, triple and long.

Each shows `Battery` and fires Battery Low as a Gen2 battery Shelly does (see
[Battery Shellys](#battery-shellys)), but these update only when the driver
reads the device while it is awake: an action URL call carries no battery level.
Each shows `Sleeping` in **Driver Status** while asleep, keeping its last
readings across restarts.

To add one, pick it in **Device** or type its **IP Address**, then wake it:
press its button (on a Door/Window, open or close it; on the H&T, open the case
and press the button inside). The driver catches it awake as a Gen2 battery
Shelly is caught (see [Battery Shellys](#battery-shellys)), reads it, listens on
**Webhook Port**, and points each of its report and sensor actions that has no
other URL at the controller: `report_url` on the H&T, Flood and both
Door/Windows, `open_url` and `close_url` on both Door/Windows,
`flood_detected_url` and `flood_gone_url` on the Flood, `fire_detected_url` and
`fire_gone_url` on the Smoke, and the four push actions on the Button1. Each URL
carries the driver's key and names its action. An action with a URL set by an
installer or another system is left as it is, and a report without the driver's
key is refused.

When the device wakes and calls one of these URLs, the driver takes the readings
the call carries, fires its events, and reads the device while it may still be
awake. A Button1 press told by its action fires once, not again when the read
counts it. A call with the driver's key from a new address moves **IP Address**
there, unless it holds a host name. If the controller's address or **Webhook
Port** changes, wake the device again so the driver can move its URLs.

The driver never sets the CoIoT peer of a battery Shelly unless 'Gen1: Use This
Controller for Updates' runs. Picked while the device sleeps, **CoIoT Peer**
shows the peer `at its next wake`; at that wake the driver sets it and restarts
the device, which takes it as it starts again. From then on the device sends a
CoIoT message to this controller each time it wakes, and the driver reads it
then, as well as on its action URLs. If the device refuses the restart, **CoIoT
Peer** says `after a restart`: take its battery out and put it back.

The Motion stays on Wi-Fi, so it connects like a powered Gen1 Shelly: a Motion
connection, Motion Detected and Motion Cleared, `Illuminance` and `Battery`,
and, when no CoIoT message reaches the controller, its `motion_on` and
`motion_off` actions pointed at it, as with a powered Gen1 Shelly's actions.

Not shown yet: the Door/Windows' tilt and vibration, the Motion's tamper and
vibration alarms, and the Motion 2's temperature.

# <span style="color:#4594D1">Programming</span>

## Events

<div style="font-size: small">

| Event                                             | Description                                                                                                                                                                    |
| ------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Connected                                         | Fires when the driver connects to the Shelly, at start, after every reconnect and after a Gen1 Shelly restarts, including each time a battery Shelly wakes.                    |
| Lost Connection                                   | Fires when the driver loses its connection to the Shelly. A battery Shelly going to sleep doesn't fire it.                                                                     |
| Firmware Update Available                         | Fires when the Shelly offers firmware newer than it runs, on **Firmware Channel**, that it didn't offer before. An offer already there when the driver starts doesn't fire it. |
| Output `{N}` On / Off                             | Fires when the Shelly reports that the output turned on or off, from any source. A refused command fires neither.                                                              |
| Input `{N}` Pressed / Released                    | Fires when a Button input goes down, and when it comes up.                                                                                                                     |
| Input `{N}` Double / Triple / Long Pressed        | Fires for two or three quick presses of a Button input, and once it has been held. A double press also fires Pressed and Released for each press.                              |
| Output `{N}` In Use / Idle                        | Fires when a metering output's power rises above its In Use Level, and when it falls below its Idle Level.                                                                     |
| Flood Detected / Flood Cleared                    | Fires when a flood sensor detects water, and when it is dry again.                                                                                                             |
| Door/Window Opened / Door/Window Closed           | Fires when a Gen1 Door/Window or Door/Window 2 opens, and when it closes.                                                                                                      |
| Motion Detected / Motion Cleared                  | Fires when a Gen1 Motion or Sense detects motion, and when it no longer does.                                                                                                  |
| Zone `{N}` Occupied / Zone `{N}` Vacant           | Fires when someone enters an empty presence zone, and when the last one leaves.                                                                                                |
| Illumination Dark / Twilight / Bright             | Fires when a light sensor that reports a light level, such as a Presence Gen4's, reaches that level.                                                                           |
| Input `{N}` Short Then Long Pressed               | Fires when a Gen1 i3 Button input is pressed, then held.                                                                                                                       |
| Input `{N}` Long Then Short Pressed               | Fires when a Gen1 i3 Button input is held, then pressed.                                                                                                                       |
| Gas Detected / Gas Cleared                        | Fires when a Gen1 Gas reports a mild or heavy leak, and when it reports none again.                                                                                            |
| Gas Heavy Leak                                    | Fires when a Gen1 Gas reports a heavy leak.                                                                                                                                    |
| Gas Self-Test Passed / Gas Sensor Fault           | Fires when a Gen1 Gas's self-test completes, and when its sensor reports a fault.                                                                                              |
| Smoke Detected / Smoke Cleared                    | Fires when a Plus Smoke or Gen1 Smoke detects smoke, and when it no longer does.                                                                                               |
| Input `{N}` Count Changed                         | Fires when an input set to Count counts more pulses. A reset of its count fires nothing.                                                                                       |
| Input `{N}` Changed                               | Fires when an input set to Analog reads a new level.                                                                                                                           |
| `{Name}` Changed                                  | Fires when a virtual boolean, number, text or enum component's value changes.                                                                                                  |
| `{Name}` Pressed / Double / Triple / Long Pressed | Fires when a virtual button component is pressed, from the Shelly app, a script or **Press Virtual Button**.                                                                   |
| Battery Low                                       | Fires when the battery falls to 20% or below. It fires again only after the battery has been back above 25%.                                                                   |

</div>

> **Note:** `{N}` is the output, input or zone number, from 1. Events are named
> the way their connections are, and keep their place in programming through a
> rename. A sensor's change reported while the driver restarts still fires its
> event; the first state of a sensor the driver has never heard fires nothing.
> An event with programming on it is kept when the Shelly drops its component,
> as after a device mode change, so the programming comes back with it.

## Conditionals

<div style="font-size: small">

| Conditional | Description                                                                     |
| ----------- | ------------------------------------------------------------------------------- |
| Connected   | Tests whether the driver is connected to its Shelly: Connected or Disconnected. |

</div>

## Variables

<div style="font-size: small">

| Variable                                                       | Type                      | Description                                                                                    |
| -------------------------------------------------------------- | ------------------------- | ---------------------------------------------------------------------------------------------- |
| `Output {N} State`                                             | Boolean                   | Whether output N is on.                                                                        |
| `Output {N} Power` / `Voltage` / `Current`                     | Number                    | Watts to 0.1 W, volts and amps, for an output that meters power.                               |
| `Output {N} Energy` / `Returned Energy`                        | Number                    | Energy used, and returned to the grid where measured, in kWh.                                  |
| `Output {N} In Use`                                            | Boolean                   | Whether output N is in use by its levels; absent while both levels are 0.                      |
| `Counter {N}`                                                  | Number                    | The total count of an input set to Count.                                                      |
| `Input {N} Percent`                                            | Number                    | The reading of an input set to Analog, in percent.                                             |
| `Counter {N} Value` / `Input {N} Value`                        | Number                    | A Count or Analog input's reading in the unit set in the Shelly app, where its scaling is set. |
| `Counter {N} Frequency`                                        | Number                    | The pulse rate of an input set to Count, in Hz.                                                |
| `Smoke Muted`                                                  | Boolean                   | Whether a Plus Smoke's alarm is muted. A second sensor's is `Smoke 2 Muted`.                   |
| `Virtual {Name}`                                               | Boolean, Number or String | A virtual component's value; set it to set the component (see Virtual Components).             |
| `Temperature C` / `Temperature F`                              | Number                    | The temperature to 0.1°. A second sensor's are `Temperature 2 C` and `Temperature 2 F`.        |
| `Humidity`                                                     | Number                    | Relative humidity to 0.1%. A second sensor's is `Humidity 2`.                                  |
| `Illuminance`                                                  | Number                    | The light level in lux.                                                                        |
| `Illumination`                                                 | String                    | Dark, Twilight or Bright. A second sensor's is `Illumination 2`.                               |
| `Zone {N} Objects`                                             | Number                    | The number of people in presence zone N.                                                       |
| `Battery`                                                      | Number                    | The battery's charge in percent.                                                               |
| `Signal`                                                       | Number                    | The Wi-Fi signal in dBm.                                                                       |
| `Meter Phase {P} Power` / `Apparent Power`                     | Number                    | Active power in W and apparent power in VA of phase P, to 0.1.                                 |
| `Meter Phase {P} Voltage` / `Current`                          | Number                    | Volts to 0.1 V and amps to 0.001 A of phase P.                                                 |
| `Meter Phase {P} Power Factor` / `Frequency`                   | Number                    | Power factor to 0.01 and frequency to 0.1 Hz of phase P.                                       |
| `Meter Phase {P} Energy` / `Returned Energy`                   | Number                    | Energy phase P has used and returned, in kWh.                                                  |
| `Meter Total Power` / `Apparent Power` / `Current`             | Number                    | The three phases together.                                                                     |
| `Meter Neutral Current`                                        | Number                    | The current on the neutral, for a meter that measures it.                                      |
| `Meter Total Energy` / `Returned Energy`                       | Number                    | Energy all three phases have used and returned, in kWh.                                        |
| `Channel {N} Power` / `Apparent Power` / `Voltage` / `Current` | Number                    | A single-circuit meter's channel N, rounded as for a phase.                                    |
| `Channel {N} Power Factor` / `Frequency`                       | Number                    | Power factor and frequency of channel N.                                                       |
| `Channel {N} Energy` / `Returned Energy`                       | Number                    | Energy channel N has used and returned, in kWh.                                                |
| `Channel {N} Reactive Power`                                   | Number                    | Reactive power of channel N to 0.1, in the unit a Gen1 EM reports (its docs say W).            |
| `Analog {N} Voltage`                                           | Number                    | An analog input's voltage to 0.01 V, such as a Gen1 Uni's.                                     |
| `Gas Alarm`                                                    | String                    | A Gen1 Gas's alarm: none, mild, heavy, test or unknown.                                        |
| `Gas Concentration`                                            | Number                    | The gas concentration in ppm, while the device says it is valid.                               |
| `Gas Sensor` / `Gas Self Test`                                 | String                    | The gas sensor's state (warmup, normal, fault) and its self-test's.                            |
| `Gas Valve`                                                    | String                    | The gas valve's state, such as opened, closed or not_connected.                                |

</div>

> **Note:** `{N}` is the output, input, zone or channel number, from 1, and
> `{P}` is phase A, B or C. A second three-phase meter's variables start
> `Meter 2`. Each variable changes only when its rounded value does, and one the
> device no longer reports is removed.

## Commands

<div style="font-size: small">

| Command                                          | Parameters      | Description                                                         |
| ------------------------------------------------ | --------------- | ------------------------------------------------------------------- |
| Turn Output On / Turn Output Off / Toggle Output | Output          | Switches an output, by its number from 1.                           |
| Turn Output On For                               | Output, Seconds | Turns an output on, then off again after the seconds given.         |
| Refresh Device                                   |                 | Reads the device again, or reconnects.                              |
| Update Firmware                                  |                 | Installs the newest firmware on **Firmware Channel**.               |
| Restart Device                                   |                 | Restarts the Shelly.                                                |
| Open Gas Valve / Close Gas Valve                 |                 | Opens or closes a Gen1 Gas's valve.                                 |
| Start Gas Self Test                              |                 | Starts a Gen1 Gas's sensor self-test.                               |
| Mute Gas Alarm / Unmute Gas Alarm                |                 | Mutes or unmutes a Gen1 Gas's sounding alarm.                       |
| Mute Smoke Alarm                                 |                 | Mutes a Plus Smoke's alarm while it sounds.                         |
| Press Virtual Button                             | Button, Press   | Presses a virtual button component: Single, Double, Triple or Long. |

</div>

<!-- #ifdef DRIVERCENTRAL -->

# <span style="color:#4594D1">Developer Information</span>

Copyright © 2026 Finite Labs LLC

All information contained herein is, and remains the property of Finite Labs LLC
and its suppliers, if any. The intellectual and technical concepts contained
herein are proprietary to Finite Labs LLC and its suppliers and may be covered
by U.S. and Foreign Patents, patents in process, and are protected by trade
secret or copyright law. Dissemination of this information or reproduction of
this material is strictly forbidden unless prior written permission is obtained
from Finite Labs LLC. For the latest information, please visit
https://drivercentral.io/platforms/control4-drivers/utility/shelly-local

<!-- #endif -->

# <span style="color:#4594D1">Support</span>

<!-- #ifdef DRIVERCENTRAL -->

If you have any questions or issues, you can contact us at
[%%SUPPORT_EMAIL%%](mailto:__SUPPORT_EMAIL__) or call/text us at
[%%SUPPORT_PHONE%%](tel:__SUPPORT_PHONE__).

<!-- #else -->

If you have any questions or issues, you can file an issue on GitHub:

https://github.com/finitelabs/control4-shelly/issues/new

> Include the driver version and the controller's OS version in the issue.

<a href="https://www.buymeacoffee.com/derek.miller" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" style="height: 60px !important;width: 217px !important;" ></a>

<!-- #endif -->

<!-- #embed-changelog -->
