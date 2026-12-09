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
device itself show up at once. A battery Shelly sleeps between reports and
updates the driver each time it wakes; see [Battery Shellys](#battery-shellys).
A Gen1 Shelly keeps no connection open; see [Gen1 Shellys](#gen1-shellys).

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
    - [Adding Other Shellys](#adding-other-shellys)
    - [Lights, Covers and Valves](#lights-covers-and-valves)
    - [Waking a Battery Shelly](#waking-a-battery-shelly)
    - [Adding a Gen1 Shelly](#adding-a-gen1-shelly)
    - [Adding a BLU Device](#adding-a-blu-device)
  - [Driver Setup](#driver-setup)
    - [Driver Properties](#driver-properties)
      - [Cloud Settings](#cloud-settings)
      - [Driver Settings](#driver-settings)
      - [Connection Settings](#connection-settings)
      - [Device Settings](#device-settings)
      - [BLU Settings](#blu-settings)
      - [Power Settings](#power-settings)
    - [Driver Actions](#driver-actions)
  - [Connections](#connections)
- [How It Works](#how-it-works)
  - [BLU Devices](#blu-devices)
  - [Radiator Valves](#radiator-valves)
  - [Battery Shellys](#battery-shellys)
    - [Gen1 Battery Shellys](#gen1-battery-shellys)
  - [Virtual Components](#virtual-components)
  - [Gen1 Shellys](#gen1-shellys)
- [Programming](#programming)
  - [Events](#events)
  - [Conditionals](#conditionals)
  - [Variables](#variables)
  - [Commands](#commands)
- [Troubleshooting](#troubleshooting)

<!-- #ifdef DRIVERCENTRAL -->

- [Developer Information](#developer-information)

<!-- #endif -->

- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#4594D1">System Requirements</span>

- Control4 OS 3.3+
- Shellys on the controller's local network, where the driver can find them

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

1. Select the newly added driver in the "System Design" tab.
   [Cloud Status](#cloud-status-read-only) shows the license state:
   `License Activated` with a license, otherwise `Trial Running` and the trial
   time left. Without an active license or trial the driver doesn't connect to
   its Shelly, and [Driver Status](#driver-status-read-only) shows
   `No active license`.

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

Install all five drivers; the Shelly driver adds the others as needed.

## Adding a Shelly

1. Add each Shelly to the Wi-Fi network with the Shelly app.
1. Give each Shelly a fixed IP address, with a DHCP reservation in the router.
1. Add the Shelly driver to the project and pick the Shelly in
   [Device](#device). For a Shelly the search can't see, type its address in
   [IP Address](#ip-address) instead.
1. If the Shelly has a password, enter it in [Password](#password).

[Driver Status](#driver-status-read-only) reads `Connected` once the driver
reaches the device. If it shows anything else, see
[Troubleshooting](#troubleshooting).

> [!CAUTION]
> Deleting the driver from a project also deletes its bindings and programming.

### Adding Other Shellys

Run [Find and Add Shellys](#find-and-add-shellys) on the first driver to add a
driver for each other Shelly on the network, in the same room. Enter
[Password](#password) on each new driver whose Shelly has one.

### Lights, Covers and Valves

The Shelly driver adds and binds a companion driver, in this driver's room, for
each part of the Shelly that needs one:

- each light (a dimmer, color or tunable white channel) gets a
  [**Shelly Light**](#shelly-light);
- each cover gets a [**Shelly Shade**](#shelly-shade), and a second one for its
  slats when slat control is on and the cover is calibrated;
- each radiator valve gets a [**Shelly Thermostat**](#shelly-thermostat); see
  [Radiator Valves](#radiator-valves);
- each BLU device gets a [**Shelly BLU**](#shelly-blu); see
  [BLU Devices](#blu-devices).

To redo this by hand, run [Set Up Connected Devices](#set-up-connected-devices).

### Waking a Battery Shelly

Pick the Shelly in [Device](#device) or type its [IP Address](#ip-address), then
press its button to wake it. The driver connects as soon as it is awake. On a
Gen1 Door/Window, open or close it instead; on a Gen1 H&T, open the case and
press the button inside. See [Battery Shellys](#battery-shellys).

### Adding a Gen1 Shelly

Add a Gen1 Shelly as any other. If its login name isn't `admin`, enter it in
[Username](#username). To have it report changes at once, see
[Gen1 Shellys](#gen1-shellys).

### Adding a BLU Device

1. Put the BLU device in its pairing mode. On most, hold the button for 10
   seconds; the device's own guide has the steps.
1. For a device that encrypts its reports, type its key from the Shelly app in
   [BLU Key](#blu-key).
1. Pick `-- Scan` in [BLU Device](#blu-device). The scan runs for 30 seconds.
   `-- Stop Scan` ends it early and lists what it found, and `-- Abort Scan`
   ends it without listing anything new.
1. Pick the device, marked `[ ]`, once the scan is done.

BLU devices already added in the Shelly app also get a
[**Shelly BLU**](#shelly-blu), and show in [BLU Device](#blu-device) marked
`[X]`. See [BLU Devices](#blu-devices).

## Driver Setup

### Driver Properties

#### Cloud Settings

<!-- #ifdef DRIVERCENTRAL -->

##### Cloud Status (read-only)

Displays the DriverCentral cloud license status. To refresh it, select the
"DriverCentral Cloud" driver in the "System Design" tab and perform the "Check
Drivers" action.

<img alt="Check Drivers" src="./images/check-drivers.png" width="300"/>

<!-- #endif -->

##### Automatic Updates \[ Off | **_On_** \]

Enables or disables automatic driver updates. Default is `On`. Changing it on
any Shelly driver changes it on all the drivers of the suite, so they update
together.

<!-- #ifndef DRIVERCENTRAL -->

##### Update Channel \[ **_Production_** | Prerelease \]

Selects which release channel automatic updates pull from. Default is
`Production`.

<!-- #endif -->

#### Driver Settings

##### Driver Status (read-only)

Displays the state of the driver and its connection to the device. For any
status but `Connected`, `Connecting` or `Initializing`, see
[Troubleshooting](#troubleshooting).

<div style="font-size: small">

| Status                                                            | Meaning                                                                |
| ----------------------------------------------------------------- | ---------------------------------------------------------------------- |
| `Initializing`                                                    | The driver is starting.                                                |
| `Connecting`                                                      | The driver is opening the connection.                                  |
| `Connected`                                                       | The driver has a live connection.                                      |
| `Sleeping`                                                        | A [battery Shelly](#battery-shellys) is asleep.                        |
| `Connected: restart needed ('Restart Device' to apply)`           | The Shelly has changed settings it applies only after a restart.       |
| `Not configured: pick a Shelly in Device or enter its IP Address` | [IP Address](#ip-address) is blank.                                    |
| `Password Required`                                               | The device has a password and [Password](#password) is blank.          |
| `Password Incorrect`                                              | The device refused [Password](#password).                              |
| `Too many failed logins, retrying in 60 seconds`                  | The device refuses logins for a while after several wrong ones.        |
| `Offline, retrying in N seconds`                                  | The device didn't answer.                                              |
| `A different Shelly (02:00:00:00:C0:DE) answers at this address`  | Another Shelly took the address.                                       |
| `This Gen1 Shelly (SHSPOT-1) isn't supported`                     | The Shelly at [IP Address](#ip-address) is an unsupported Gen1.        |
| `No free port for the webhooks (tried N-M)`                       | A battery Shelly's driver couldn't open [Webhook Port](#webhook-port). |

</div>

<!-- #ifdef DRIVERCENTRAL -->

`No active license` means the driver has no DriverCentral license, so it doesn't
connect.

<!-- #endif -->

##### Driver Version (read-only)

Displays the current version of the driver. To read it from Composer's Lua tab:

```lua
print(Properties["Driver Version"])
```

The Lua tab prints the build date it was stamped with:

```
20261014
```

<!-- #ifdef DRIVERCENTRAL -->

##### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug \]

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

##### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug | 5 - Trace | 6 - Ultra \]

Sets the logging level. Default is `3 - Info`.

> [!TIP]
> To capture a log for a support request:
>
> 1. Set **Log Level** to `5 - Trace`.
> 1. Set **Log Mode** to `Print`.
> 1. Send the output from Composer's Lua tab as described under
>    [Support](#support).

<!-- #endif -->

##### Log Mode \[ **_Off_** | Print | Log | Print and Log \]

Sets the logging mode. Default is `Off`.

> [!WARNING]
> `Log` and `Print and Log` write to the controller's log files. Set it back to
> `Off` when you are done.

<!-- #ifdef DRIVERCENTRAL -->

##### Support Code

Leave it blank unless Finite Labs support gives you a code: for an hour, it
opens Composer's Lua tab to this driver and adds `5 - Trace` and `6 - Ultra` to
Log Level.

##### Cloud Monitoring \[ Disabled | **_Enabled_** \]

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

#### Connection Settings

##### Device

Lists the Shellys found on the network, leaving out those already in the
project. Picking one sets [IP Address](#ip-address), and `-- Refresh List`
searches again. A Gen1 model the driver doesn't support shows
`Gen1 not yet supported`.

##### IP Address

Sets the Shelly's address, filled in by [Device](#device) or typed for a Shelly
the search can't see. The driver follows the Shelly if the router moves it.

##### Username

Shown only when [Model](#model-read-only) is a Gen1 Shelly. Sets the login name
that goes with [Password](#password). It is `admin` unless it was changed on the
device's web page.

##### Password

Sets the device's password, if one is set in the Shelly app or the device's web
page. Leave it blank for a device without one.

##### Webhook Port

Shown only when the Shelly is a [battery Shelly](#battery-shellys). Sets the
controller port the device reports to; change it only if another service on the
controller uses it. If the port is taken, the driver picks a free one nearby and
shows it here.

##### Encrypted Connection (read-only)

Displays `Yes` when the driver's connection to the device is encrypted, and `No`
otherwise. The driver chooses this itself; there is nothing to set.

##### Signal Strength (read-only)

Displays the device's Wi-Fi signal in dBm.

#### Device Settings

##### Device Specific Actions

Lists the actions this Shelly can take now. Picking one runs it, and the list
goes back to `(Select)`; it hides when the Shelly has none.

<div style="font-size: small">

| Action                                  | Shown when                                         | What it does                                                                                                                                                                                      |
| --------------------------------------- | -------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Update Firmware`                       | The Shelly offers newer firmware                   | Installs the newest firmware on [Firmware Channel](#firmware-channel--stable--beta-); [Firmware Update](#firmware-update-read-only) shows progress. The driver never updates firmware on its own. |
| `Restart Device`                        | The driver has reached a Shelly that doesn't sleep | Restarts the Shelly.                                                                                                                                                                              |
| `Gen1: Use This Controller for Updates` | The Shelly is a Gen1                               | Has the Shelly send its changes to this controller; see [Gen1 Shellys](#gen1-shellys).                                                                                                            |

</div>

`Update Firmware`, `Restart Device` and [Refresh Device](#refresh-device) are
also [Commands](#commands).

##### Model (read-only)

Displays the device's model and generation, as the device reports it.

##### MAC Address (read-only)

Displays the device's hardware address.

##### Firmware (read-only)

Displays the device's installed firmware version, such as `1.3.3` or
`2.2.2-beta1`.

##### Firmware Update (read-only)

Displays newer firmware the Shelly offers on
[Firmware Channel](#firmware-channel--stable--beta-), such as `1.7.0 available`,
or `Up to date`. While an update runs it shows its progress, and a failed update
shows the Shelly's reason.

##### Firmware Channel \[ **_Stable_** | Beta \]

Selects which firmware `Update Firmware` in
[Device Specific Actions](#device-specific-actions) installs. `Beta` installs a
beta when the Shelly offers one newer than its stable firmware.

##### Device Mode

Shown only when the Shelly has more than one mode. Lists the modes in the table
below. Picking another mode restarts the Shelly in that mode, and the driver
sets up its [Connections](#connections) and companion drivers to match.

<div style="font-size: small">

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

</div>

A mode the driver doesn't know yet shows under the Shelly's own name for it.

> [!WARNING]
> A mode change deletes the Shelly's webhooks and schedules, including any made
> in the Shelly app. Connections the new mode doesn't have are removed with
> their bindings.

##### Zigbee (read-only)

Shown only when the Shelly can run Zigbee. Displays `On`, with its network state
when the Shelly gives one, or `Off`. While it is on, the Shelly hosts no
[BLU devices](#blu-devices).

##### CoIoT Peer (read-only)

Shown only when [Model](#model-read-only) is a Gen1 Shelly. Displays the address
the Shelly sends its changes to, or `multicast` while it announces them to the
whole network, as it does by default. See [Gen1 Shellys](#gen1-shellys).

#### BLU Settings

##### BLU Device

Shown only when the Shelly can host [BLU devices](#blu-devices). Lists the BLU
devices the Shelly hosts, marked `[X]`, then those the last scan found, marked
`[ ]`. Pick `-- Scan` to search, a `[ ]` device to add it, or an `[X]` device to
remove it; see [Adding a BLU Device](#adding-a-blu-device).

##### BLU Key

Shown only with [BLU Device](#blu-device). Sets the key of a BLU device that
encrypts its reports, typed before the device is picked. The driver clears it
once a device is picked and never logs it.

#### Power Settings

##### Output N In Use Level / Output N Idle Level \[ 0 - 4000, default: **_0_** \]

Shown only when output N, 1 to 4, meters power. Sets the watts above which the
output is in use, and below which it is idle, for its
[In Use and Idle events](#events):

- both at 0, the default, turns the events off;
- one at 0 takes the other's value;
- between the two levels, nothing fires.

### Driver Actions

#### Find and Add Shellys

Adds a driver for each supported Shelly on the network that isn't in the project
yet. Each new driver goes in this driver's room and is named after its Shelly.
If one is missing, run it again. See
[Adding Other Shellys](#adding-other-shellys).

#### Refresh Device

Reads the device's full status again, or reconnects if the driver is not
connected.

#### Set Up Connected Devices

Adds and binds a [**Shelly Light**](#shelly-light),
[**Shelly Shade**](#shelly-shade), [**Shelly BLU**](#shelly-blu) or
[**Shelly Thermostat**](#shelly-thermostat) for each part of the Shelly that has
none. The driver runs this itself when parts appear; run it by hand after
unbinding or deleting one. See
[Lights, Covers and Valves](#lights-covers-and-valves).

<!-- #ifdef DRIVERCENTRAL -->

#### Diagnostics Snapshot

Prints a report in the Lua output, and sends it to Finite Labs only while
[Cloud Monitoring](#cloud-monitoring--disabled--enabled-) is `Enabled`.

<!-- #endif -->

<!-- #ifndef DRIVERCENTRAL -->

#### Update Drivers

Checks for and installs the latest versions of all the suite's drivers from
[Update Channel](#update-channel--production--prerelease-).

<!-- #endif -->

## Connections

The driver adds a connection for each part of the Shelly when it first reaches
the device. Each takes the part's name from the device, or its number from 1. A
connection is renamed with its part and keeps its bindings, and it is removed
when the part is gone. Count and Analog inputs get no connection; their readings
are [Variables](#variables).

### Output N (provider, dynamic)

A relay for each output: bind a relay driver to turn the output on or off,
toggle or pulse it, and see its last state while the Shelly is offline.

### Input N (provider, dynamic)

A contact sensor for each input set to Switch in the Shelly app, Closed while
the input is on; bind it to anything that takes a contact sensor.

### Input N Button (provider, dynamic)

A button link for each input set to Button in the Shelly app. Bind it to a
keypad button's link, so pressing or holding the input works like pressing or
holding that keypad button.

> [!TIP]
> On a Gen2 or later dimmer, if an input's button link controls the dimmer's own
> light, set that input to Detached in the Shelly app. Otherwise the dimmer dims
> the light itself while the button is held and Control4 ramps it too, so a hold
> doesn't dim smoothly.

### Light N (provider, dynamic)

A light for each dimmer, color or tunable white channel, which a
[**Shelly Light**](#shelly-light) binds to.

### Shade N / Shade N Tilt (provider, dynamic)

A cover, and its slats once slat control is on and the cover is calibrated,
which a [**Shelly Shade**](#shelly-shade) binds to.

### Thermostat N (provider, dynamic)

A radiator valve, which a [**Shelly Thermostat**](#shelly-thermostat) binds to;
see [Radiator Valves](#radiator-valves).

### BLU device (provider, dynamic)

A BLU device the Shelly hosts, which a [**Shelly BLU**](#shelly-blu) binds to;
see [BLU Devices](#blu-devices).

### Temperature / Humidity (provider, dynamic)

A temperature or humidity reading for each sensor. The device's own sensor is
Temperature, and add-on sensors are Temperature 2, Temperature 3 and so on. Bind
it to a thermostat or anything that takes the reading.

### Flood (provider, dynamic)

A contact sensor for each flood sensor, Opened while it detects water; bind it
to anything that takes a contact sensor.

### Smoke (provider, dynamic)

A contact sensor for a Plus Smoke or Gen1 Smoke, Opened while it detects smoke;
bind it to anything that takes a contact sensor.

### Door/Window (provider, dynamic)

A contact sensor for a Gen1 Door/Window or Door/Window 2, Opened while the door
or window is open; bind it to anything that takes a contact sensor.

### Motion (provider, dynamic)

A contact sensor for a Gen1 Motion or Sense, Opened while it detects motion;
bind it to anything that takes a contact sensor.

### Gas (provider, dynamic)

A contact sensor for a Gen1 Gas, Opened while it reports a mild or heavy leak;
bind it to anything that takes a contact sensor.

### Zone N (provider, dynamic)

A contact sensor for each presence zone, Opened while someone is in the zone;
bind it to anything that takes a contact sensor.

# <span style="color:#4594D1">How It Works</span>

## BLU Devices

A Gen2 Pro, Gen3 or Gen4 Shelly on its standard firmware can host Shelly BLU
devices: buttons, door and window sensors, motion sensors and H&T sensors. A
Gen2 Plus Shelly, the original BLU Gateway and a Gen4 Shelly with
[Zigbee](#zigbee-read-only) on can't. To add one, see
[Adding a BLU Device](#adding-a-blu-device).

Each BLU device gets one [**Shelly BLU**](#shelly-blu), however many Shellys
host it. Add a device to more than one Shelly so each can hear it from where it
sits. They all report to the same Shelly BLU, and a press heard by several
Shellys acts only once. Removing a device from a Shelly leaves its Shelly BLU in
the project.

Hosting BLU devices needs the Shelly's Bluetooth on. Scanning for or adding a
device turns it on. A reading shows after the device first sends it.

A BLU button linked to the Shelly's outputs in the Shelly app acts on them
directly, and can work against programming on the same outputs.

## Radiator Valves

A BLU TRV paired with a BLU Gateway Gen3, and a Gen1 Shelly TRV, each get a
[**Shelly Thermostat**](#shelly-thermostat) and no Shelly BLU. A new setpoint
can take up to a minute to reach a BLU TRV. The Shelly Thermostat's own
documentation covers the rest.

## Battery Shellys

A battery Shelly, such as the H&T Gen3 or the Flood Gen4, sleeps between reports
and can't keep a connection open. While it sleeps,
[Driver Status](#driver-status-read-only) shows `Sleeping` and the driver keeps
its last readings. Each time it wakes it reports to the controller on
[Webhook Port](#webhook-port), and the driver updates the readings, fires the
events and reads the device.

The driver sets its own webhooks on the device and never touches others. The
Plus Smoke is a battery Shelly too, so [Mute Smoke Alarm](#commands) reaches it
only while it is awake, which it is while its alarm sounds.

### Gen1 Battery Shellys

These Gen1 Shellys sleep between reports. Each also shows `Battery`, fires
Battery Low, and shows `Sleeping` while asleep.

<div style="font-size: small">

| Model         | What it gets                                                                           |
| ------------- | -------------------------------------------------------------------------------------- |
| H&T           | Temperature and Humidity connections and variables                                     |
| Flood         | A Flood connection, Flood Detected and Flood Cleared, and Temperature                  |
| Door/Window 2 | A Door/Window connection, Door/Window Opened and Closed, Temperature and `Illuminance` |
| Door/Window   | The same as the Door/Window 2, without Temperature                                     |
| Smoke         | A Smoke connection, Smoke Detected and Smoke Cleared, and Temperature; it has no mute  |
| Button1       | An Input 1 Button link and the Input 1 press events                                    |

</div>

When one wakes, the driver reads it and sets each empty action URL on the device
to the controller, so each later wake reports to the driver. Its battery level
updates only when the driver reads it awake. A Gen1 Smoke wakes and reports only
when smoke starts and when it clears.

If you pick `Gen1: Use This Controller for Updates` in
[Device Specific Actions](#device-specific-actions) while the device sleeps, the
driver points the device at this controller and restarts it at its next wake.
Until then [CoIoT Peer](#coiot-peer-read-only) shows `at its next wake`.

The Gen1 Motion stays on Wi-Fi, so it works as a powered Gen1 Shelly; see
[Gen1 Shellys](#gen1-shellys).

## Virtual Components

A Gen2 Pro, Gen3 or Gen4 Shelly can hold virtual components, made in the Shelly
app or by a script. The driver reads them when it connects and when one is added
or removed. A battery Shelly isn't asked for them.

<div style="font-size: small">

| Component                     | Variable                                                   | Events                                                                                          |
| ----------------------------- | ---------------------------------------------------------- | ----------------------------------------------------------------------------------------------- |
| Boolean, number, text or enum | `Virtual {Name}`; setting it changes the component's value | `{Name} Changed`, from any source                                                               |
| Button                        | None                                                       | `{Name} Pressed`, Double, Triple and Long Pressed; [Press Virtual Button](#commands) presses it |
| Group                         | None                                                       | None                                                                                            |

</div>

`{Name}` is the component's name as set in the Shelly app, or its type and ID
when it has none, as in `Text 201`. Its variable is `Virtual ` plus that name,
with each run of characters other than letters and numbers as one space, as in
`Virtual Gate status` or `Virtual Text 201`. If the Shelly refuses a value, the
variable goes back to the component's current value. Renaming a component
renames its variable, and its events keep their place in programming.

## Gen1 Shellys

The driver supports the Gen1 models in [Compatibility](#compatibility). Each
gets the same connections, variables and events as a Gen2 Shelly with the same
parts, except that a Gen1 Shelly with outputs gets no Temperature connection,
since its own temperature isn't the room's. A Gen1 Shelly keeps no connection
open, so the driver hears of changes in three ways:

- **Change announcements:** by default the Shelly announces each change on the
  local network. To have it send changes only to this controller, pick
  `Gen1: Use This Controller for Updates` in
  [Device Specific Actions](#device-specific-actions), then `Restart Device`.
  The Shelly then stops announcing changes, so other systems reading it lose
  them. [CoIoT Peer](#coiot-peer-read-only) shows where it sends.
- **Action URLs:** when no announcement reaches the controller, the driver
  points each of the Shelly's button and output actions that has no URL at the
  controller. They stay after the driver is removed. To clear them, open the
  device's web page, go to **Actions**, and empty each URL that points at the
  controller.
- **Reading the device** regularly, and more often while a cover moves.

A Gen1 input's presses fire their events once the device reports them, and a
held button fires Long Pressed on release. An i3's Button inputs also fire Short
Then Long Pressed and Long Then Short Pressed.

<div style="font-size: small">

| Model           | What it gets                                                                                      | Notes                                                                 |
| --------------- | ------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| 1L              | Two inputs                                                                                        | Each input is Switch or Button as set for its relay in the Shelly app |
| Shelly 2        | Power and energy for both relays on Output 1                                                      | It has one meter                                                      |
| 4Pro            | Outputs 1 to 4, each with power and energy                                                        |                                                                       |
| Air             | Output 1 with power and energy, and a Temperature connection for its probe                        |                                                                       |
| Uni             | `Analog 1 Voltage`, and Temperature and Humidity connections for add-on sensors                   | A Detached input reads as a switch                                    |
| EM              | Output 1, and the `Channel {N}` variables with reactive power                                     | Toggle works from the state the driver last saw                       |
| 3EM             | Output 1, and the `Meter Phase {P}` and `Meter Total` variables                                   | Toggle works as on the EM                                             |
| Sense           | A Motion connection, Motion Detected and Cleared, Temperature, Humidity, `Illuminance`, `Battery` | Changes come by announcement or the next read                         |
| Gas             | A Gas connection, the `Gas` variables and events, and valve, self-test and alarm commands         |                                                                       |
| Motion          | A Motion connection, Motion Detected and Cleared, `Illuminance` and `Battery`                     |                                                                       |
| RGBW2, RGBW     | One color light in color mode, four dimmed lights in white mode                                   | The RGBW changes at once, with no fade                                |
| Duo             | A tunable white light, 2700 K to 6500 K                                                           |                                                                       |
| Duo RGBW, Bulb  | A color light in color mode, a tunable white light, 3000 K to 6500 K, in white mode               | The Bulb changes at once, with no fade                                |
| Dimmer, Vintage | A dimmed light                                                                                    | The first Vintage changes at once, with no fade                       |

</div>

Each Gen1 light gets a [**Shelly Light**](#shelly-light).
[Device Mode](#device-mode) switches the RGBW, RGBW2, Bulb and Duo RGBW between
color and white. Other Gen1 lights fade for at most 5 seconds.
[Encrypted Connection](#encrypted-connection-read-only) stays `No`, since Gen1
Shellys have none.

# <span style="color:#4594D1">Programming</span>

## Events

<div style="font-size: small">

| Event                                             | Description                                                                                                                                                                       |
| ------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Connected                                         | Fires each time the driver connects to the Shelly, at start, after a reconnect, after a Gen1 Shelly restarts, and each time a battery Shelly wakes.                               |
| Lost Connection                                   | Fires when the driver loses its connection to the Shelly. A battery Shelly going to sleep doesn't fire it.                                                                        |
| Firmware Update Available                         | Fires when the Shelly first offers a new firmware version on [Firmware Channel](#firmware-channel--stable--beta-). An offer already there when the driver starts doesn't fire it. |
| Output `{N}` On / Off                             | Fires when the Shelly reports that the output turned on or off, from any source. A refused command fires neither.                                                                 |
| Input `{N}` Pressed / Released                    | Fires when a Button input goes down, and when it comes up.                                                                                                                        |
| Input `{N}` Double / Triple / Long Pressed        | Fires for two or three quick presses of a Button input, and once it has been held. A double press also fires Pressed and Released for each press.                                 |
| Output `{N}` In Use / Idle                        | Fires when a metering output's power rises above its In Use Level, and when it falls below its Idle Level; see [Power Settings](#power-settings).                                 |
| Flood Detected / Flood Cleared                    | Fires when a flood sensor detects water, and when it is dry again.                                                                                                                |
| Door/Window Opened / Door/Window Closed           | Fires when a Gen1 Door/Window or Door/Window 2 opens, and when it closes.                                                                                                         |
| Motion Detected / Motion Cleared                  | Fires when a Gen1 Motion or Sense detects motion, and when it no longer does.                                                                                                     |
| Zone `{N}` Occupied / Zone `{N}` Vacant           | Fires when someone enters an empty presence zone, and when the last one leaves.                                                                                                   |
| Illumination Dark / Twilight / Bright             | Fires when a light sensor's reading changes to Dark, Twilight or Bright, one event for each.                                                                                      |
| Input `{N}` Short Then Long Pressed               | Fires when a Gen1 i3 Button input is pressed, then held.                                                                                                                          |
| Input `{N}` Long Then Short Pressed               | Fires when a Gen1 i3 Button input is held, then pressed.                                                                                                                          |
| Gas Detected / Gas Cleared                        | Fires when a Gen1 Gas reports a mild or heavy leak, and when it reports none again.                                                                                               |
| Gas Heavy Leak                                    | Fires when a Gen1 Gas reports a heavy leak.                                                                                                                                       |
| Gas Self-Test Passed / Gas Sensor Fault           | Fires when a Gen1 Gas's self-test completes, and when its sensor reports a fault.                                                                                                 |
| Smoke Detected / Smoke Cleared                    | Fires when a Plus Smoke or Gen1 Smoke detects smoke, and when it no longer does.                                                                                                  |
| Input `{N}` Count Changed                         | Fires when an input set to Count counts more pulses. A reset of its count fires nothing.                                                                                          |
| Input `{N}` Changed                               | Fires when an input set to Analog reads a new level.                                                                                                                              |
| `{Name}` Changed                                  | Fires when a virtual boolean, number, text or enum component's value changes; see [Virtual Components](#virtual-components).                                                      |
| `{Name}` Pressed / Double / Triple / Long Pressed | Fires when a virtual button component is pressed, from the Shelly app, a script or [Press Virtual Button](#commands).                                                             |
| Battery Low                                       | Fires when the battery falls to 20% or below. It fires again only after the battery has been back above 25%.                                                                      |

</div>

> **Note:** `{N}` is the output, input or zone number, from 1. An output, input
> or sensor with a name set in the Shelly app uses that name in its events in
> place of `Output {N}`, `Input {N}`, `Zone {N}` and the like. Variables always
> use the number. Events keep their place in programming through a rename, and
> through a device mode change and back.

## Conditionals

<div style="font-size: small">

| Conditional              | Description                                                                     |
| ------------------------ | ------------------------------------------------------------------------------- |
| Shelly connection status | Tests whether the driver is connected to its Shelly: Connected or Disconnected. |

</div>

## Variables

<div style="font-size: small">

| Variable                                                       | Type                      | Description                                                                                                              |
| -------------------------------------------------------------- | ------------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| `Output {N} State`                                             | Boolean                   | Whether output N is on.                                                                                                  |
| `Output {N} Power` / `Voltage` / `Current`                     | Number                    | Watts to 0.1 W, volts and amps, for an output that meters power.                                                         |
| `Output {N} Energy` / `Returned Energy`                        | Number                    | Energy used, and returned to the grid where measured, in kWh.                                                            |
| `Output {N} In Use`                                            | Boolean                   | Whether output N is in use by its [levels](#power-settings); absent while both levels are 0.                             |
| `Counter {N}`                                                  | Number                    | The total count of an input set to Count.                                                                                |
| `Input {N} Percent`                                            | Number                    | The reading of an input set to Analog, in percent.                                                                       |
| `Counter {N} Value` / `Input {N} Value`                        | Number                    | A Count or Analog input's reading, in the unit set in the Shelly app. Present only when the input has scaling set there. |
| `Counter {N} Frequency`                                        | Number                    | The pulse rate of an input set to Count, in Hz.                                                                          |
| `Smoke Muted`                                                  | Boolean                   | Whether a Plus Smoke's alarm is muted. A second sensor's is `Smoke 2 Muted`.                                             |
| `Virtual {Name}`                                               | Boolean, Number or String | A virtual component's value; setting it changes the component's value. See [Virtual Components](#virtual-components).    |
| `Temperature C` / `Temperature F`                              | Number                    | The temperature to 0.1°. A second sensor's are `Temperature 2 C` and `Temperature 2 F`.                                  |
| `Humidity`                                                     | Number                    | Relative humidity to 0.1%. A second sensor's is `Humidity 2`.                                                            |
| `Illuminance`                                                  | Number                    | The light level in lux.                                                                                                  |
| `Illumination`                                                 | String                    | Dark, Twilight or Bright. A second sensor's is `Illumination 2`.                                                         |
| `Zone {N} Objects`                                             | Number                    | The number of people in presence zone N.                                                                                 |
| `Battery`                                                      | Number                    | The battery's charge in percent.                                                                                         |
| `Signal`                                                       | Number                    | The Wi-Fi signal in dBm.                                                                                                 |
| `Meter Phase {P} Power` / `Apparent Power`                     | Number                    | Active power in W and apparent power in VA of phase P, to 0.1.                                                           |
| `Meter Phase {P} Reactive Power`                               | Number                    | Reactive power of phase P to 0.1, on a meter that reports it.                                                            |
| `Meter Phase {P} Voltage` / `Current`                          | Number                    | Volts to 0.1 V and amps to 0.001 A of phase P.                                                                           |
| `Meter Phase {P} Power Factor` / `Frequency`                   | Number                    | Power factor to 0.01 and frequency to 0.1 Hz of phase P.                                                                 |
| `Meter Phase {P} Energy` / `Returned Energy`                   | Number                    | Energy phase P has used and returned, in kWh.                                                                            |
| `Meter Total Power` / `Apparent Power` / `Current`             | Number                    | The three phases together.                                                                                               |
| `Meter Neutral Current`                                        | Number                    | The current on the neutral, for a meter that measures it.                                                                |
| `Meter Total Energy` / `Returned Energy`                       | Number                    | Energy all three phases have used and returned, in kWh.                                                                  |
| `Channel {N} Power` / `Apparent Power` / `Voltage` / `Current` | Number                    | A single-circuit meter's channel N, rounded as for a phase.                                                              |
| `Channel {N} Power Factor` / `Frequency`                       | Number                    | Power factor and frequency of channel N.                                                                                 |
| `Channel {N} Energy` / `Returned Energy`                       | Number                    | Energy channel N has used and returned, in kWh.                                                                          |
| `Channel {N} Reactive Power`                                   | Number                    | Reactive power of channel N to 0.1, on a meter that reports it.                                                          |
| `Analog {N} Voltage`                                           | Number                    | An analog input's voltage to 0.01 V, such as a Gen1 Uni's.                                                               |
| `Gas Alarm`                                                    | String                    | A Gen1 Gas's alarm: none, mild, heavy, test or unknown.                                                                  |
| `Gas Concentration`                                            | Number                    | The gas concentration in ppm, while the device says it is valid.                                                         |
| `Gas Sensor` / `Gas Self Test`                                 | String                    | The gas sensor's state (warmup, normal or fault) and the result of its self-test.                                        |
| `Gas Valve`                                                    | String                    | The gas valve's state, such as opened, closed or not_connected.                                                          |

</div>

> **Note:** `{N}` is the output, input, zone or channel number, from 1, and
> `{P}` is phase A, B or C. A second three-phase meter's variables start
> `Meter 2`. Each variable changes only when its rounded value does, and one the
> device no longer reports is removed.

## Commands

<div style="font-size: small">

| Command                                          | Parameters      | Description                                                                           |
| ------------------------------------------------ | --------------- | ------------------------------------------------------------------------------------- |
| Turn Output On / Turn Output Off / Toggle Output | Output          | Switches an output, by its number from 1.                                             |
| Turn Output On For                               | Output, Seconds | Turns an output on, then off again after the seconds given.                           |
| Refresh Device                                   |                 | Reads the device again, or reconnects.                                                |
| Update Firmware                                  |                 | Installs the newest firmware on [Firmware Channel](#firmware-channel--stable--beta-). |
| Restart Device                                   |                 | Restarts the Shelly.                                                                  |
| Open Gas Valve / Close Gas Valve                 |                 | Opens or closes a Gen1 Gas's valve.                                                   |
| Start Gas Self Test                              |                 | Starts a Gen1 Gas's sensor self-test.                                                 |
| Mute Gas Alarm / Unmute Gas Alarm                |                 | Mutes or unmutes a Gen1 Gas's sounding alarm.                                         |
| Mute Smoke Alarm                                 |                 | Mutes a Plus Smoke's alarm while it sounds.                                           |
| Press Virtual Button                             | Button, Press   | Presses a virtual button component: Single, Double, Triple or Long.                   |

</div>

# <span style="color:#4594D1">Troubleshooting</span>

**`Not configured: pick a Shelly in Device or enter its IP Address`**: Pick the
Shelly in [Device](#device) or type its [IP Address](#ip-address).

**`Password Required`**: Enter the Shelly's password in [Password](#password).

**`Password Incorrect`**: Enter the right password in [Password](#password). The
driver waits for a new one before it tries again.

**`Too many failed logins, retrying in 60 seconds`**: Check
[Password](#password); the driver tries again once the Shelly takes logins.

**`Offline, retrying in N seconds`**: Check that the Shelly has power and is on
the controller's local network. The driver keeps trying, and finds the Shelly at
a new address.

**`Sleeping`**: A battery Shelly is asleep. To read it now, press its button.

**`Connected: restart needed ('Restart Device' to apply)`**: Pick
`Restart Device` in [Device Specific Actions](#device-specific-actions). On a
battery Shelly the status says `restart the Shelly`. Take its battery out and
put it back.

**`A different Shelly (02:00:00:00:C0:DE) answers at this address`**: Another
Shelly took this one's address, and the driver is looking for its own. Give each
Shelly a DHCP reservation in the router.

**`This Gen1 Shelly (SHSPOT-1) isn't supported`**: The driver doesn't connect to
this Gen1 model; see [Compatibility](#compatibility).

**`No free port for the webhooks (tried N-M)`**: Set
[Webhook Port](#webhook-port) to a port nothing else on the controller uses,
then wake the Shelly.

<!-- #ifdef DRIVERCENTRAL -->

**`No active license`**: Activate a license or trial; see
[Installing the Drivers](#installing-the-drivers).

<!-- #endif -->

**A Shelly is missing from [Device](#device) or
[Find and Add Shellys](#find-and-add-shellys)**: Check that it is on the
controller's local network, wake a battery Shelly by pressing its button, then
search again.

**A battery Shelly never connects**: Run [Refresh Device](#refresh-device), then
press its button again.

**A battery Shelly stops reporting after the controller's address changed**:
Press the Shelly's button, then run [Refresh Device](#refresh-device) while it
is awake.

**[CoIoT Peer](#coiot-peer-read-only) ends in `after a restart`**: Pick
`Restart Device` in [Device Specific Actions](#device-specific-actions). Restart
a battery Shelly by taking its battery out and putting it back.

**[Firmware Update](#firmware-update-read-only) shows
`Update failed: the Shelly couldn't download it`**: Pick `Update Firmware` in
[Device Specific Actions](#device-specific-actions) again.

**A BLU device doesn't show after a scan**: Check that
[Zigbee](#zigbee-read-only) is `Off`, put the device in pairing mode just before
the scan, and scan again. If [Driver Status](#driver-status-read-only) says a
restart is needed to turn Bluetooth on, pick `Restart Device` first.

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
