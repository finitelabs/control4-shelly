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

Shelly makes Wi-Fi relays, plugs, dimmers, lights, cover controllers, energy
meters and sensors, and many Shellys also host Shelly BLU Bluetooth devices.
This driver brings a Shelly into Control4 over the local network, with no Shelly
cloud account: its outputs, inputs, meters and sensors become Control4
connections, variables, events and commands. The Shelly driver also adds and
binds companion drivers for its lights, covers, radiator valves and BLU devices.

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
  - [Driver Installation](#driver-installation)
  - [Adding a Shelly](#adding-a-shelly)
    - [Adding Other Shellys](#adding-other-shellys)
    - [Connected Device Setup](#connected-device-setup)
    - [Battery Shellys](#battery-shellys)
    - [Gen1 Shellys](#gen1-shellys)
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
- [Programming](#programming)
  - [Events](#events)
  - [Conditionals](#conditionals)
  - [Variables](#variables)
  - [Virtual Components](#virtual-components)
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

# <span style="color:#4594D1">Included Drivers</span>

## Shelly

One Shelly device on the local network, Gen1 to Gen4. Add one per Shelly.

**Key features:**

- Relays, inputs and buttons as Control4 connections, with events and variables
- Power, energy and three-phase metering
- Temperature, humidity, flood, door/window, motion, presence, smoke and gas
  readings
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
- Power and energy variables on a cover that meters
- Calibration from Composer or programming

## Shelly Thermostat

One radiator valve: a BLU TRV on a BLU Gateway Gen3, or a Gen1 Shelly TRV.

**Key features:**

- Room temperature and heat setpoint, in Celsius or Fahrenheit
- Valve position and battery as variables
- Boost from programming, and calibration from Composer or programming

## Shelly BLU

One Shelly BLU (Bluetooth) device that a Shelly hosts.

**Key features:**

- Button presses as events
- Readings such as temperature, humidity, illuminance, contact and motion
- One driver per device, however many Shellys hear it

Each companion driver has its own documentation in Composer Pro.

# <span style="color:#4594D1">Compatibility</span>

This driver works with the Gen2, Gen3 and Gen4 Shellys and the Gen1 Shellys
listed below.

<div style="font-size: small">

| Shellys                                                                              | Supported | Notes                                                                                |
| ------------------------------------------------------------------------------------ | --------- | ------------------------------------------------------------------------------------ |
| Gen2, Gen3 and Gen4 relays, plugs, dimmers, lights, covers, meters and sensors       | ✅        |                                                                                      |
| Gen2 and later battery sensors                                                       | ✅        | See [Battery Shellys](#battery-shellys)                                              |
| Virtual components on Gen2 Pro, Gen3 and Gen4                                        | ✅        | See [Virtual Components](#virtual-components)                                        |
| Gen1 Shelly 1, 1PM, 1L, 2, 2.5, 4Pro, Plug, Plug E, Plug S, Plug US, i3, Uni and Air | ✅        | The Shelly 2 has one meter, shown on Output 1                                        |
| Gen1 Dimmer, Dimmer 2, RGBW, RGBW2, Bulb, Duo, Duo RGBW and Vintage                  | ✅        |                                                                                      |
| Gen1 EM and 3EM                                                                      | ✅        | Toggle Output works from the state the driver last set or saw                        |
| Gen1 H&T, Flood, Door/Window, Door/Window 2, Smoke and Button1                       | ✅        | Firmware 1.8.0 or later; see [Battery Shellys](#battery-shellys)                     |
| Gen1 Motion, Motion 2, Sense and Gas                                                 | ✅        |                                                                                      |
| Gen1 TRV                                                                             | ✅        |                                                                                      |
| BLU buttons, and BLU door/window, motion, temperature and humidity sensors           | ✅        | Through a Shelly that can host them; see [Adding a BLU Device](#adding-a-blu-device) |
| BLU TRV, through a BLU Gateway Gen3                                                  | ✅        |                                                                                      |
| Cameras and circuit breakers                                                         | ❌        |                                                                                      |
| The Gen1 Sense's IR blaster                                                          | ❌        |                                                                                      |
| The Wall Display's thermostat                                                        | ❌        |                                                                                      |

</div>

# <span style="color:#4594D1">Installer Setup</span>

<!-- #ifdef DRIVERCENTRAL -->

## DriverCentral Cloud Setup

> If you already have the
> [DriverCentral Cloud driver](https://drivercentral.io/platforms/control4-drivers/utility/drivercentral-cloud-driver/)
> installed in your project you can continue to
> [Driver Installation](#driver-installation).

This driver relies on the DriverCentral Cloud driver to manage licensing and
automatic updates. If you are new to using DriverCentral you can refer to their
[Cloud Driver](https://help.drivercentral.io/407519-Cloud-Driver) documentation
for setting it up.

<!-- #endif -->

## Driver Installation

<!-- #ifdef DRIVERCENTRAL -->

1. Download the latest `control4-shelly.zip` from
   [DriverCentral](https://drivercentral.io/platforms/control4-drivers/utility/shelly-local).

1. Extract and
   [install](https://www.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/adding_drivers_manually.htm)
   `shelly.c4z`. The companion drivers come with it, and updating it updates
   them.

1. Use the "Search" tab to find the "Shelly" driver and add it to your project.

1. Select the newly added driver in the "System Design" tab. You will notice
   that the [Cloud Status](#cloud-status-read-only) reflects the license state.
   If you have purchased a license it will show `License Activated`, otherwise
   `Trial Running` and remaining trial duration.

1. You can refresh license status by selecting the "DriverCentral Cloud" driver
   in the "System Design" tab and perform the "Check Drivers" action.
   <br><img alt="Check Drivers" src="./images/check-drivers.png" width="300"/>

1. Continue to [Adding a Shelly](#adding-a-shelly).

<!-- #else -->

1. Download the latest `control4-shelly.zip` from
   [GitHub](https://github.com/finitelabs/control4-shelly/releases/latest).

1. Extract and
   [install](https://www.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/adding_drivers_manually.htm)
   `shelly.c4z`. The companion drivers come with it, and updating it updates
   them.

1. Use the "Search" tab to find the "Shelly" driver and add it to your project.

1. Continue to [Adding a Shelly](#adding-a-shelly).

<!-- #endif -->

## Adding a Shelly

1. Add each Shelly to the Wi-Fi network with the Shelly app.
1. Give each Shelly a fixed IP address, with a DHCP reservation in the router.
1. Add the Shelly driver to the project and pick the Shelly in
   [Device](#device). For a Shelly the search can't see, type its address in
   [IP Address](#ip-address) instead.
1. If the Shelly has a password, enter it in [Password](#password).

[Driver Status](#driver-status-read-only) reads `Connected` once the driver
reaches the device. If it shows anything else, its row in the Driver Status
table says what to do.

### Adding Other Shellys

Run [Find and Add Shellys](#find-and-add-shellys) on the first driver to add a
driver for each other Shelly it finds on the network, in the same room. Enter
[Password](#password) on each new driver whose Shelly has one.

### Connected Device Setup

The Shelly driver adds and binds a companion driver, in this driver's room, for
each light, cover, radiator valve and BLU device of the Shelly.

- Each light (a dimmer, color or tunable white channel) gets a
  [**Shelly Light**](#shelly-light).
- Each cover gets a [**Shelly Shade**](#shelly-shade), and a second one for its
  slats when slat control is on and the cover is calibrated.
- Each radiator valve gets a [**Shelly Thermostat**](#shelly-thermostat) and no
  **Shelly BLU**.
- Each BLU device gets a [**Shelly BLU**](#shelly-blu); see
  [Adding a BLU Device](#adding-a-blu-device).

A companion that is later deleted or unbound stays that way, even when the
Shelly gets another light, cover, radiator valve or BLU device, until
[Set Up Connected Devices](#set-up-connected-devices) is run or the driver is
used for [another Shelly](#ip-address). An unbound **Shelly BLU** is the
exception: it is bound again the next time the driver reads the Shelly, as at
[Refresh Device](#refresh-device) or a reconnect, not by Set Up Connected
Devices. A Shelly driver in the same room, this one included, can take an
unbound **Shelly Light**, **Shelly Shade** or **Shelly Thermostat** for a light,
cover or radiator valve that has none, so delete a companion that isn't wanted
rather than unbind it.

A connection that is removed and comes back, as when [Device Mode](#device-mode)
is changed and changed back or a BLU device is removed from the Shelly and added
again, gets its companion back, or a new one if that one was deleted.

### Battery Shellys

A battery Shelly sleeps between reports. To add one, pick it in
[Device](#device) or type its [IP Address](#ip-address), then wake it within 10
minutes. Most wake when their button is pressed, which on some models is inside
the case; one without a button wakes when its sensor is triggered. The driver
connects as soon as the Shelly is awake.

A Shelly that stays awake on USB power counts as a battery Shelly from when it
is unplugged.

While the Shelly sleeps, [Driver Status](#driver-status-read-only) shows
`Sleeping` and the driver keeps its last readings. When it wakes and reports to
the controller, on [Webhook Port](#webhook-port), the driver updates its
readings and fires its events. How often it reports depends on the model.

Some battery Shellys, such as smoke sensors, report only when their sensor is
triggered. Their battery level, and the [Battery Low event](#events), then
change only at such a report. To have a Gen1 one report each time it wakes, pick
`Gen1: Use This Controller for Updates` in
[Device Specific Actions](#device-specific-actions), run
[Refresh Device](#refresh-device), then wake the Shelly within 10 minutes;
[Gen1 Shellys](#gen1-shellys) says what else this changes.

[Last Heard](#last-heard-read-only) shows when the Shelly last reported. A time
long in the past, for a Shelly that should have reported since, means its
reports no longer reach the controller. That happens when the Shelly is reset to
factory settings, when its webhooks or actions are removed, and when the
controller's address changes. To set it up again, run
[Refresh Device](#refresh-device), then wake the Shelly within 10 minutes. One
that stays awake for only a few seconds may need waking again a minute later.
After a factory reset, first put the Shelly back on the Wi-Fi network, at the
same address.

### Gen1 Shellys

Add a Gen1 Shelly as any other. If its login name isn't `admin`, enter it in
[Username](#username).

By default a Gen1 Shelly announces its changes to the whole local network, and
some of them, such as a new brightness set in the Shelly app, can take up to 30
seconds to show in Control4. To have it send every change to this controller as
it happens, pick `Gen1: Use This Controller for Updates` in
[Device Specific Actions](#device-specific-actions), then `Restart Device`.
Other systems reading the Shelly then stop getting its changes, and
[CoIoT Peer](#coiot-peer-read-only) shows where it sends. A battery Gen1 Shelly
is set and restarted when it next reports; until then CoIoT Peer ends in
`at its next wake`.

So that a Gen1 Shelly's changes reach the controller, the driver may fill the
Shelly's empty action URLs with the controller's address. In an action of a
battery Shelly that holds another system's URLs it adds its own, and the others
stay. It can't where the action holds 5 URLs already or is switched off, and
[Driver Status](#driver-status-read-only) says so. The driver's URLs stay after
it is removed, and a Shelly driver added later for the same Shelly puts its own
in their place. To clear them, open the device's web page, go to **Actions**,
and empty each URL that points at the controller.

### Adding a BLU Device

A Gen2 Pro, Gen3 or Gen4 Shelly on its standard firmware can host Shelly BLU
devices: buttons and sensors. A Gen2 Plus Shelly, the original BLU Gateway and a
Gen4 Shelly with [Zigbee](#zigbee-read-only) on can't.

1. Put the BLU device in its pairing mode. On most, hold the button for 10
   seconds; the device's own guide has the steps.
1. Pick `-- Scan` in [BLU Device](#blu-device). The scan turns on the Shelly's
   Bluetooth if it is off and runs for 30 seconds. `-- Stop Scan` ends it early
   and lists what it found, and `-- Abort Scan` ends it without listing anything
   new.
1. Pick the device, marked `[ ]`, once the scan is done. Its readings show as
   the device sends them; the **Shelly BLU** driver's documentation lists those
   it can show.

A scan doesn't find a device whose security is on, which encrypts its reports.
Turn its security off in the Shelly app, add the device, then turn security back
on if it is wanted. From then on a Shelly can't read the device until it has the
device's key, so its **Shelly BLU** asks for the key in Driver Status. Type it
there once, in that driver's **BLU Key** property, and every Shelly that hosts
the device gets it.

A scan doesn't list a BLU TRV. Pair it with its BLU Gateway Gen3 in the Shelly
app, and it gets a [**Shelly Thermostat**](#shelly-thermostat) instead.

Each BLU device gets one **Shelly BLU**, however many Shellys host it. Add a
device to more than one Shelly so each can hear it from where it sits. They all
report to the same **Shelly BLU**, and a press heard by several Shellys acts
only once. A device whose **Shelly BLU** was deleted gets a new one when it is
added to a Shelly that didn't host it before. Removing a device from a Shelly
leaves its **Shelly BLU** in the project, which works again if the device is
added back. A device that replaces it gets a **Shelly BLU** of its own, so
delete the old one once its programming and connections are moved.
`Update Firmware` updates the Shelly only; for a BLU device's own firmware, see
the **Shelly BLU** driver's documentation.

A BLU button linked to the Shelly's outputs in the Shelly app acts on them
directly, and can work against programming on the same outputs.

## Driver Setup

### Driver Properties

#### Cloud Settings

<!-- #ifdef DRIVERCENTRAL -->

##### Cloud Status (read-only)

Displays the DriverCentral cloud license status. Without an active license,
[Driver Status](#driver-status-read-only) reads `No active license` and the
driver disconnects from the Shelly until a license is active again. The driver
stops once five minutes pass without a license, and connects again as soon as
one is active.

<!-- #endif -->

##### Automatic Updates \[ Off | **_On_** \]

<!-- #ifdef DRIVERCENTRAL -->

Enables or disables automatic driver updates via DriverCentral. Changing it on
any Shelly driver changes it on all of them.

<!-- #else -->

Enables or disables automatic driver updates from GitHub releases. Changing it
on any Shelly driver changes it on all of them.

##### Update Channel \[ **_Production_** | Prerelease \]

Sets the update channel for which releases are considered during automatic
updates from GitHub releases. Changing it on any Shelly driver changes it on all
of them.

<!-- #endif -->

#### Driver Settings

##### Driver Status (read-only)

Displays the current status of the driver. `Connected` and `Sleeping` can be
followed by one or more notes, as in
`Connected: restart needed ('Restart Device' to apply)`, with a semicolon
between two. The table gives each note a row of its own.

<div style="font-size: small">

| Status                                                            | Meaning                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| ----------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Initializing`                                                    | The driver is starting.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| `Connecting`                                                      | The driver is opening the connection.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| `Connected`                                                       | The driver has a live connection.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| `Sleeping`                                                        | A [battery Shelly](#battery-shellys) is asleep. To read it now, run [Refresh Device](#refresh-device), then wake it within 10 minutes.                                                                                                                                                                                                                                                                                                                                                                                                               |
| `restart needed ('Restart Device' to apply)`                      | The Shelly has changed settings it applies only after a restart. Pick `Restart Device` in [Device Specific Actions](#device-specific-actions). On a battery Shelly it reads `restart needed (restart the Shelly to apply)`: take its battery out and put it back.                                                                                                                                                                                                                                                                                    |
| `flood settings wait for the next wake`                           | A change to [Flood Alarm Mode](#flood-alarm-mode) or [Flood Hold Time](#flood-hold-time--0---60-default-0-) waits for a [battery Shelly](#battery-shellys), which takes it the next time it wakes.                                                                                                                                                                                                                                                                                                                                                   |
| `no room on the Shelly for a webhook`                             | A [battery Shelly](#battery-shellys) holds as many webhooks as it can, so the driver couldn't set all of its own. Some of the Shelly's changes, a temperature change or an alarm, say, then don't reach the driver as they happen; with [Log Mode](#log-mode--off--print--log--print-and-log-) on, the driver's log names each webhook left out. Remove a webhook the Shelly no longer needs (an action, in the Shelly app), run [Refresh Device](#refresh-device), then wake the Shelly within 10 minutes.                                          |
| `an action on the Shelly can't take the driver's URL`             | A Gen1 [battery Shelly](#battery-shellys) has an action that holds 5 URLs already, is switched off with another system's URL in it, or refuses the driver's. What that action reports, an alarm, say, then doesn't reach the driver; with [Log Mode](#log-mode--off--print--log--print-and-log-) on, the driver's log names the action and says why. On the device's web page, under **Actions**, remove a URL the Shelly no longer needs or switch the action on. Then run [Refresh Device](#refresh-device) and wake the Shelly within 10 minutes. |
| `Not configured: pick a Shelly in Device or enter its IP Address` | [IP Address](#ip-address) is blank. Pick the Shelly in [Device](#device) or type its [IP Address](#ip-address).                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `Password Required`                                               | The device has a password and [Password](#password) is blank. Enter the Shelly's password there.                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `Password Incorrect`                                              | The device refused [Password](#password). Enter the right one; the driver waits for a new one before it tries again.                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| `Username or Password Incorrect`                                  | A Gen1 device refused [Username](#username) or [Password](#password). Enter the right ones; the driver waits for a new one before it tries again.                                                                                                                                                                                                                                                                                                                                                                                                    |
| `Too many failed logins, retrying in 60 seconds`                  | The device refuses logins for a while after several wrong ones. Check [Password](#password); the driver tries again once the Shelly takes logins.                                                                                                                                                                                                                                                                                                                                                                                                    |
| `Offline, retrying in N seconds`                                  | The device didn't answer. Check that it has power and is on the controller's local network. The driver keeps trying, and finds the Shelly at a new address.                                                                                                                                                                                                                                                                                                                                                                                          |
| `A different Shelly (02:00:00:00:C0:DE) answers at this address`  | Another Shelly took the address. The driver looks for its own, and tries the address again every 5 minutes. Give each Shelly a DHCP reservation in the router.                                                                                                                                                                                                                                                                                                                                                                                       |
| `This Gen1 Shelly (SHSPOT-1) isn't supported`                     | The Shelly at [IP Address](#ip-address) is a Gen1 model the driver doesn't connect to; see [Compatibility](#compatibility).                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `No free port for the webhooks (tried N-M)`                       | A battery Shelly's driver couldn't open [Webhook Port](#webhook-port). It keeps trying, as a port may stay taken for a moment after a driver update. If the status stays, set Webhook Port to a port nothing else on the controller uses, run [Refresh Device](#refresh-device), then wake the Shelly within 10 minutes.                                                                                                                                                                                                                             |

</div>

##### Driver Version (read-only)

Displays the current version of the driver.

<!-- #ifdef DRIVERCENTRAL -->

##### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug \]

Sets the logging level. Default is `3 - Info`. While a Support Code has
Composer's Lua tab open, it also offers `5 - Trace` and `6 - Ultra`.

<!-- #else -->

##### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug | 5 - Trace | 6 - Ultra \]

Sets the logging level. Default is `3 - Info`.

<!-- #endif -->

##### Log Mode \[ **_Off_** | Print | Log | Print and Log \]

Sets the logging mode. Default is `Off`. It goes back to `Off` after 3 hours.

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

To use the driver for another Shelly, pick that one in [Device](#device) or type
its address. The driver then ignores what the last one still sends to the
controller. [Model](#model-read-only) and [Firmware](#firmware-read-only) are
blank until the new one answers, and so is [MAC Address](#mac-address-read-only)
when its address was typed. Once it answers, a connection both Shellys have,
such as Output 1, keeps its bindings and programming and shows the new one's
state. One that only the last Shelly had is removed. Each light, cover, radiator
valve and BLU device of the new Shelly that has no companion driver gets one, as
for a new Shelly. [Password](#password) stays as it was, so type the new one's
if it has another.

After typing a [battery Shelly](#battery-shellys)'s address, wake the Shelly
before changing a setting kept on it, such as
[Flood Alarm Mode](#flood-alarm-mode). The driver takes no such change until it
knows which Shelly it has.

##### Username

Shown only when [Model](#model-read-only) is a Gen1 Shelly. Sets the login name
that goes with [Password](#password). It is `admin` unless it was changed on the
device's web page.

##### Password

Sets the device's password, if one is set in the Shelly app or the device's web
page. Leave it blank for a device without one.

##### Webhook Port

Shown only when the Shelly is a [battery Shelly](#battery-shellys). Sets the
controller port the device reports to, from 1024 to 65535; change it only if
another service on the controller uses it. If the port is taken, the driver
picks a free one nearby and shows it here.

##### Last Heard (read-only)

Shown only when the Shelly is a [battery Shelly](#battery-shellys). Displays
when the Shelly last reached the driver, as a date and time on the controller's
clock, or `Never` if it hasn't yet.

##### Encrypted Connection (read-only)

Displays `Yes` when the driver's connection to the device is encrypted, and `No`
otherwise. The driver chooses this itself; there is nothing to set. A Gen1
Shelly has no encrypted connection, so it stays `No`.

##### Signal Strength (read-only)

Displays the device's Wi-Fi signal in dBm.

#### Device Settings

##### Device Specific Actions

Shown only when this Shelly has an action to take. Lists the actions it can take
now. Picking one runs it, and the list goes back to `(Select)`.

<div style="font-size: small">

| Action                                  | Shown when                                                                   | What it does                                                                                                                                                                                      |
| --------------------------------------- | ---------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Update Firmware`                       | The Shelly offers newer firmware                                             | Installs the newest firmware on [Firmware Channel](#firmware-channel--stable--beta-); [Firmware Update](#firmware-update-read-only) shows progress. The driver never updates firmware on its own. |
| `Restart Device`                        | The driver has reached a Shelly that doesn't sleep                           | Restarts the Shelly.                                                                                                                                                                              |
| `Gen1: Use This Controller for Updates` | The Shelly is a Gen1                                                         | Has the Shelly send its changes to this controller; see [Gen1 Shellys](#gen1-shellys).                                                                                                            |
| `Detach Buttons from Lights`            | A light's own buttons control it on the Shelly, as on a Gen2 or later dimmer | Sets those buttons' inputs to Detached, so the buttons only send their presses to Control4. While the controller is offline, they don't control the light.                                        |
| `Reattach Buttons to Lights`            | Buttons that `Detach Buttons from Lights` detached are still detached        | Gives those buttons back the input mode they had.                                                                                                                                                 |
| A gas or smoke sensor's actions         | The Shelly has a gas or smoke sensor                                         | As listed under [Commands](#commands).                                                                                                                                                            |

</div>

Each of these actions can also be programmed, with the
[Execute Action](#commands) command. `Update Firmware`, `Restart Device` and
[Refresh Device](#refresh-device) are also commands of their own.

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

| Mode                        | What the Shelly runs as                                                                       |
| --------------------------- | --------------------------------------------------------------------------------------------- |
| `Switches`                  | Its outputs as separate switches                                                              |
| `Cover`                     | One cover                                                                                     |
| `Three-Phase Meter`         | One meter across three phases                                                                 |
| `Three Single-Phase Meters` | Three meters, one per circuit                                                                 |
| `Dimmed Lights`             | Each output as its own dimmed light                                                           |
| `RGB Light`                 | One color light                                                                               |
| `RGBW Light`                | One color light with a white channel                                                          |
| `Color Light`               | One color light with a white channel (Gen1)                                                   |
| `White`                     | On a Gen1 light controller, four dimmed lights; on a Gen1 color bulb, one tunable white light |
| `RGB + Tunable White`       | One light with color and tunable white                                                        |
| `Two Tunable White Lights`  | Two tunable white lights                                                                      |
| `RGB + Two Dimmed Lights`   | One color light and two dimmed lights                                                         |

</div>

A mode the driver doesn't know yet shows under the Shelly's own name for it.

> [!WARNING]
> A mode change deletes the Shelly's webhooks and schedules, including any made
> in the Shelly app. Connections the new mode doesn't have are removed, and come
> back with their bindings if the mode is changed back. A companion driver the
> new mode has no use for stays in the project, offline, until then. Delete it
> if the mode won't be changed back.

##### Flood Alarm Mode

Shown only on a Gen2 or later Shelly with a flood sensor. Sets how the sensor
alarms, with the modes the Shelly app offers.

<div style="font-size: small">

| Mode              | What the Shelly does                                                    |
| ----------------- | ----------------------------------------------------------------------- |
| `Flood: Intense`  | Reports water and sounds its alarm often; the Shelly's button mutes it. |
| `Flood: Normal`   | Reports water and sounds its alarm; the Shelly's button mutes it.       |
| `Flood: Economic` | Reports water with no sound.                                            |
| `Rain`            | Reports when water appears and when it clears, with no sound.           |

</div>

A Shelly that sleeps takes a change to this or to
[Flood Hold Time](#flood-hold-time--0---60-default-0-) at its next wake; see
[Battery Shellys](#battery-shellys). Until then the property shows the change
and [Driver Status](#driver-status-read-only) says that it waits.

##### Flood Hold Time \[ 0 - 60, default: **_0_** \]

Shown only on a Gen2 or later Shelly with a flood sensor. The seconds water must
stay, or stay away, before the Shelly reports it. The Shelly takes steps of 5
seconds, so a typed value goes to the nearest step.

##### Zigbee (read-only)

Shown only when the Shelly can run Zigbee. Displays `On`, with its network state
when the Shelly gives one, or `Off`. While it is on, the Shelly hosts no BLU
devices; see [Adding a BLU Device](#adding-a-blu-device).

##### CoIoT Peer (read-only)

Shown only when [Model](#model-read-only) is a Gen1 Shelly. Displays the address
the Shelly sends its changes to, `multicast` while it announces them to the
whole network, as it does by default, or `Off` when CoIoT is turned off on the
Shelly. See [Gen1 Shellys](#gen1-shellys).

#### BLU Settings

##### BLU Device

Shown only when the Shelly can host BLU devices. Lists the BLU devices the
Shelly hosts, marked `[X]`, then those the last scan found, marked `[ ]`. Pick
`-- Scan` to search, a `[ ]` device to add it, or an `[X]` device to remove it;
see [Adding a BLU Device](#adding-a-blu-device).

#### Power Settings

##### Output N In Use Level / Output N Idle Level \[ 0 - 4000, default: **_0_** \]

Shown only when output N, 1 to 4, meters power. Sets the watts above which the
output is in use, and below which it is idle, for its
[In Use and Idle events](#events):

- both at 0, the default, turns the events off;
- one at 0 takes the other's value;
- an Idle level above the In Use level is taken as the In Use level;
- between the two levels, nothing fires.

### Driver Actions

#### Find and Add Shellys

Adds a driver for each supported Shelly it finds on the network that isn't in
the project yet; see [Adding Other Shellys](#adding-other-shellys). Each new
driver takes the name set in the Shelly app. A Gen1 Shelly, and any other with
no name there, is named for its model and the end of its MAC address, as
`Shelly 2PM Gen4 1A2B3C`.

Each new driver starts with this driver's update settings.

#### Refresh Device

Reads the device's settings and full status again, or reconnects if the driver
is not connected. After running it for a [battery Shelly](#battery-shellys) that
is asleep, wake the Shelly within 10 minutes.

#### Set Up Connected Devices

Adds a companion driver for each light, cover, radiator valve and BLU device
that has none, including one whose companion was deleted, and binds again an
unbound **Shelly Light**, **Shelly Shade** or **Shelly Thermostat**. See
[Connected Device Setup](#connected-device-setup).

<!-- #ifdef DRIVERCENTRAL -->

#### Diagnostics Snapshot

Prints a report in the Lua output, and sends it to Finite Labs only while Cloud
Monitoring is Enabled.

<!-- #endif -->

<!-- #ifndef DRIVERCENTRAL -->

#### Update Drivers

Trigger the driver to update from the latest release on GitHub, regardless of
the current version.

<!-- #endif -->

## Connections

A Shelly has the connections below for the outputs, inputs, lights, covers and
sensors it has. A connection uses the name set in the Shelly app, or its number
from 1. Inputs and outputs added to the Shelly, as with an add-on, are numbered
from 101. A new name in the Shelly app renames the connection and keeps its
bindings. Count and Analog inputs get no connection; their readings are
[Variables](#variables).

### Output N (provider, dynamic)

A `RELAY` connection for each output: bind a relay driver to turn the output on
or off, toggle or pulse it, and see its last state while the Shelly is offline.

### Input N (provider, dynamic)

A `CONTACT_SENSOR` connection for each input set to Switch in the Shelly app,
Closed while the input is on; bind it to anything that takes a contact sensor.

### Input N Button (consumer, dynamic)

A `BUTTON_LINK` connection for each input set to Button in the Shelly app. Bind
it to a light's or another load's button link, so pressing or holding the input
works like pressing or holding a keypad button bound there. On a Gen1 Shelly,
holding the input doesn't dim the light it is bound to, as the Shelly reports a
hold only once it is over.

> [!TIP]
> On a Gen2 or later dimmer, if an input's button link controls the dimmer's own
> light, pick `Detach Buttons from Lights` in
> [Device Specific Actions](#device-specific-actions). Otherwise the dimmer dims
> the light itself while the button is held and Control4 ramps it too, so a hold
> doesn't dim smoothly.

### Light N (provider, dynamic)

A `SHELLY_LIGHT` connection for each dimmer, color or tunable white channel,
which a [**Shelly Light**](#shelly-light) binds to.

### Shade N / Shade N Tilt (provider, dynamic)

A `SHELLY_SHADE` connection for a cover, and one for its slats once slat control
is on and the cover is calibrated, which a [**Shelly Shade**](#shelly-shade)
binds to.

### Thermostat N (provider, dynamic)

A `SHELLY_THERMOSTAT` connection for a radiator valve, which a
[**Shelly Thermostat**](#shelly-thermostat) binds to; see
[Connected Device Setup](#connected-device-setup).

### BLU N (provider, dynamic)

A `SHELLY_BLU` connection for a BLU device the Shelly hosts, which a
[**Shelly BLU**](#shelly-blu) binds to; see
[Adding a BLU Device](#adding-a-blu-device).

### Temperature / Humidity (provider, dynamic)

A `TEMPERATURE_VALUE` or `HUMIDITY_VALUE` connection for each sensor. The first
sensor is Temperature or Humidity, and the others are numbered, as Temperature
2\. Bind it to a thermostat or anything that takes the reading.

### Contact Sensors (provider, dynamic)

A contact sensor connection for each sensor in the table below; bind it to
anything that takes a contact sensor.

<div style="font-size: small">

| Connection  | Binding Class    | Sensor                  | Opened while                                           |
| ----------- | ---------------- | ----------------------- | ------------------------------------------------------ |
| Flood       | `CONTACT_SENSOR` | Each flood sensor       | It detects water                                       |
| Smoke       | `CONTACT_SENSOR` | A smoke sensor          | It detects smoke                                       |
| Door/Window | `CONTACT_SENSOR` | A door or window sensor | The door or window is open                             |
| Motion      | `CONTACT_SENSOR` | A motion sensor         | It detects motion                                      |
| Gas         | `CONTACT_SENSOR` | A gas sensor            | It reports a mild or heavy leak, until it reports none |
| Zone N      | `CONTACT_SENSOR` | Each presence zone      | Someone is in the zone                                 |

</div>

# <span style="color:#4594D1">Programming</span>

## Events

<div style="font-size: small">

| Event                                             | Description                                                                                                                                                                                                                                                                                                                                                                      |
| ------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Connected                                         | Fires each time the driver connects to the Shelly, at start, after a reconnect, after a Gen1 Shelly restarts, and each time a battery Shelly wakes to report.                                                                                                                                                                                                                    |
| Disconnected                                      | Fires when the driver loses its connection to the Shelly. A battery Shelly going to sleep doesn't fire it.                                                                                                                                                                                                                                                                       |
| Firmware Update Available                         | Fires when the Shelly first offers a new firmware version on [Firmware Channel](#firmware-channel--stable--beta-). An offer already there when the driver starts, or is pointed at another Shelly, doesn't fire it.                                                                                                                                                              |
| Output `{N}` On / Off                             | Fires when the Shelly reports that the output turned on or off, from any source. A refused command fires neither.                                                                                                                                                                                                                                                                |
| Input `{N}` Pressed / Released                    | Fires when a Button input goes down, and when it comes up. Released also fires when the driver loses its connection to the Shelly while the input is down.                                                                                                                                                                                                                       |
| Input `{N}` Double / Triple / Long Pressed        | Fires for two or three quick presses of a Button input, and once it has been held. On a Gen2 or later Shelly, a double press also fires Pressed and Released for each press. A Gen1 Shelly reports a press only once it is over: a double or triple press fires its own event alone, and a single press or a hold fires Pressed, Long Pressed for a hold, and Released together. |
| Output `{N}` In Use / Idle                        | Fires when a metering output's power rises above its In Use Level, and when it falls below its Idle Level; see [Power Settings](#power-settings).                                                                                                                                                                                                                                |
| Flood Detected / Flood Cleared                    | Fires when a flood sensor detects water, and when it is dry again.                                                                                                                                                                                                                                                                                                               |
| Door/Window Opened / Door/Window Closed           | Fires when a door or window sensor opens, and when it closes.                                                                                                                                                                                                                                                                                                                    |
| Motion Detected / Motion Cleared                  | Fires when a motion sensor detects motion, and when it no longer does.                                                                                                                                                                                                                                                                                                           |
| Zone `{N}` Occupied / Zone `{N}` Vacant           | Fires when someone enters an empty presence zone, and when the last one leaves.                                                                                                                                                                                                                                                                                                  |
| Illumination Dark / Twilight / Bright             | Fires when a light sensor's reading changes to Dark, Twilight or Bright, one event for each.                                                                                                                                                                                                                                                                                     |
| Input `{N}` Short Then Long Pressed               | Fires when a Gen1 i3 Button input is pressed, then held.                                                                                                                                                                                                                                                                                                                         |
| Input `{N}` Long Then Short Pressed               | Fires when a Gen1 i3 Button input is held, then pressed.                                                                                                                                                                                                                                                                                                                         |
| Gas Detected / Gas Cleared                        | Fires when a gas sensor reports a mild or heavy leak, and when it reports none again. A self-test during a leak fires neither.                                                                                                                                                                                                                                                   |
| Gas Heavy Leak                                    | Fires when a gas sensor reports a heavy leak.                                                                                                                                                                                                                                                                                                                                    |
| Gas Self-Test Passed / Gas Sensor Fault           | Fires when a gas sensor's self-test completes, and when it reports a fault.                                                                                                                                                                                                                                                                                                      |
| Smoke Detected / Smoke Cleared                    | Fires when a smoke sensor detects smoke, and when it no longer does.                                                                                                                                                                                                                                                                                                             |
| Input `{N}` Count Changed                         | Fires when an input set to Count counts more pulses. A reset of its count fires nothing.                                                                                                                                                                                                                                                                                         |
| Input `{N}` Changed                               | Fires when an input set to Analog reads a new level.                                                                                                                                                                                                                                                                                                                             |
| `{Name}` Changed                                  | Fires when a virtual boolean, number, text or enum component's value changes; see [Virtual Components](#virtual-components).                                                                                                                                                                                                                                                     |
| `{Name}` Pressed / Double / Triple / Long Pressed | Fires when a virtual button component is pressed, from the Shelly app, a script or [Press Virtual Button](#commands).                                                                                                                                                                                                                                                            |
| Battery Low                                       | Fires when the battery falls to 20% or below. It fires again only after the battery has been back above 25%. Some battery Shellys tell their battery level only when their sensor is triggered; see [Battery Shellys](#battery-shellys).                                                                                                                                         |

</div>

> **Note:** `{N}` is the output, input or zone [number](#connections). An
> output, input or sensor with a name set in the Shelly app uses that name in
> its events in place of `Output {N}`, `Input {N}`, `Zone {N}` and the like.
> Variables always use the number. Events keep their place in programming
> through a rename, and through a device mode change and back.

## Conditionals

<div style="font-size: small">

| Conditional              | Description                                                                                                                             |
| ------------------------ | --------------------------------------------------------------------------------------------------------------------------------------- |
| Shelly connection status | Tests whether the driver is connected to its Shelly: Connected or Disconnected. A battery Shelly tests as Disconnected while it sleeps. |

</div>

## Variables

A Shelly has the variables below for the readings it gives. A variable changes
only when its rounded value does. While a sensor or meter has no reading, its
variable keeps the last one; a variable is removed only when the Shelly no
longer has that sensor or meter. A light's power and energy are variables of its
[**Shelly Light**](#shelly-light), and a cover's of its
[**Shelly Shade**](#shelly-shade).

### Outputs and Inputs

<div style="font-size: small">

| Variable                                   | Type   | Description                                                                                                              |
| ------------------------------------------ | ------ | ------------------------------------------------------------------------------------------------------------------------ |
| `Output {N} State`                         | BOOL   | Whether output N is on.                                                                                                  |
| `Output {N} Power` / `Voltage` / `Current` | NUMBER | Watts to 0.1 W, volts and amps, for an output that meters power.                                                         |
| `Output {N} Energy` / `Returned Energy`    | NUMBER | Energy used, and returned to the grid where measured, in kWh.                                                            |
| `Output {N} In Use`                        | BOOL   | Whether output N is in use by its [levels](#power-settings); absent while both levels are 0.                             |
| `Counter {N}`                              | NUMBER | The total count of an input set to Count.                                                                                |
| `Counter {N} Frequency`                    | NUMBER | The pulse rate of an input set to Count, in Hz.                                                                          |
| `Input {N} Percent`                        | NUMBER | The reading of an input set to Analog, in percent.                                                                       |
| `Counter {N} Value` / `Input {N} Value`    | NUMBER | A Count or Analog input's reading, in the unit set in the Shelly app. Present only when the input has scaling set there. |
| `Analog {N} Voltage`                       | NUMBER | An analog input's voltage to 0.01 V.                                                                                     |
| `Analog {N} Value`                         | NUMBER | An analog input's reading, in the unit set in the Shelly app. Present only when the input has scaling set there.         |

</div>

### Sensors

<div style="font-size: small">

| Variable                          | Type   | Description                                                                                              |
| --------------------------------- | ------ | -------------------------------------------------------------------------------------------------------- |
| `Temperature C` / `Temperature F` | NUMBER | The temperature to 0.1°. A second sensor's are `Temperature 2 C` and `Temperature 2 F`.                  |
| `Humidity`                        | NUMBER | Relative humidity to 0.1%. A second sensor's is `Humidity 2`.                                            |
| `Illuminance`                     | NUMBER | The light level in lux. A second sensor's is `Illuminance 2`.                                            |
| `Illumination`                    | STRING | Dark, Twilight or Bright. A second sensor's is `Illumination 2`.                                         |
| `Zone {N} Objects`                | NUMBER | The number of people in presence zone N.                                                                 |
| `Flood Detected`                  | BOOL   | Whether a flood sensor detects water now. A second sensor's is `Flood 2 Detected`.                       |
| `Flood Cable Unplugged`           | BOOL   | Whether a flood sensor's cable is out, on one that can tell. A second's is `Flood 2 Cable Unplugged`.    |
| `Smoke Detected`                  | BOOL   | Whether a smoke sensor detects smoke now. A second sensor's is `Smoke 2 Detected`.                       |
| `Motion Detected`                 | BOOL   | Whether a motion sensor detects motion now. A second sensor's is `Motion 2 Detected`.                    |
| `Door/Window Open`                | BOOL   | Whether a door or window sensor is open. A second sensor's is `Door/Window 2 Open`.                      |
| `Smoke Muted`                     | BOOL   | Whether a smoke sensor's alarm is muted, on one that can be muted. A second sensor's is `Smoke 2 Muted`. |
| `Battery`                         | NUMBER | The battery's charge in percent.                                                                         |
| `Signal`                          | NUMBER | The Wi-Fi signal in dBm.                                                                                 |

</div>

A flood sensor on a cable can't detect water while the cable is unplugged. Its
connection and `Flood Detected` keep their last state, so only
`Flood Cable Unplugged` tells it from a dry one. Once the cable is back in, a
[battery Shelly](#battery-shellys) says so at its next wake.

### Meters

<div style="font-size: small">

| Variable                                                       | Type   | Description                                                     |
| -------------------------------------------------------------- | ------ | --------------------------------------------------------------- |
| `Meter Phase {P} Power` / `Apparent Power`                     | NUMBER | Active power in W and apparent power in VA of phase P, to 0.1.  |
| `Meter Phase {P} Reactive Power`                               | NUMBER | Reactive power of phase P to 0.1, on a meter that reports it.   |
| `Meter Phase {P} Voltage` / `Current`                          | NUMBER | Volts to 0.1 V and amps to 0.001 A of phase P.                  |
| `Meter Phase {P} Power Factor` / `Frequency`                   | NUMBER | Power factor to 0.01 and frequency to 0.1 Hz of phase P.        |
| `Meter Phase {P} Energy` / `Returned Energy`                   | NUMBER | Energy phase P has used and returned, in kWh.                   |
| `Meter Total Power` / `Apparent Power` / `Current`             | NUMBER | The three phases together.                                      |
| `Meter Neutral Current`                                        | NUMBER | The current on the neutral, for a meter that measures it.       |
| `Meter Total Energy` / `Returned Energy`                       | NUMBER | Energy all three phases have used and returned, in kWh.         |
| `Channel {N} Power` / `Apparent Power` / `Voltage` / `Current` | NUMBER | A single-circuit meter's channel N, rounded as for a phase.     |
| `Channel {N} Power Factor` / `Frequency`                       | NUMBER | Power factor and frequency of channel N.                        |
| `Channel {N} Energy` / `Returned Energy`                       | NUMBER | Energy channel N has used and returned, in kWh.                 |
| `Channel {N} Reactive Power`                                   | NUMBER | Reactive power of channel N to 0.1, on a meter that reports it. |

</div>

### Gas

<div style="font-size: small">

| Variable                       | Type   | Description                                                                       |
| ------------------------------ | ------ | --------------------------------------------------------------------------------- |
| `Gas Alarm`                    | STRING | A gas sensor's alarm: none, mild, heavy, test or unknown.                         |
| `Gas Concentration`            | NUMBER | The gas concentration in ppm.                                                     |
| `Gas Sensor` / `Gas Self Test` | STRING | The gas sensor's state (warmup, normal or fault) and the result of its self-test. |
| `Gas Valve`                    | STRING | The gas valve's state, such as opened, closed or not_connected.                   |

</div>

> **Note:** `{N}` is the output, input, zone or channel [number](#connections),
> but `Analog {N}` always counts from 1, and `{P}` is phase A, B or C. A second
> three-phase meter's variables start `Meter 2`. A virtual component's variable
> is under [Virtual Components](#virtual-components).

## Virtual Components

A Gen2 Pro, Gen3 or Gen4 Shelly can hold virtual components, made in the Shelly
app or by a script. Each shows in Control4 as in the table below, as soon as it
is made. A battery Shelly's virtual components aren't shown.

<div style="font-size: small">

| Component                     | Variable                                                                    | Events                                                                                          |
| ----------------------------- | --------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------- |
| Boolean, number, text or enum | `Virtual {Name}` (BOOL, NUMBER or STRING); setting it changes the component | `{Name} Changed`, from any source                                                               |
| Button                        | None                                                                        | `{Name} Pressed`, Double, Triple and Long Pressed; [Press Virtual Button](#commands) presses it |
| Group                         | None                                                                        | None                                                                                            |

</div>

`{Name}` is the component's name as set in the Shelly app, or its type and ID
when it has none, as in `Text 201`. Its variable is `Virtual ` plus that name,
with each run of characters other than numbers and the letters A to Z as one
space, as in `Virtual Gate status` or `Virtual Text 201`. A second component of
the same name has its ID on the end, as in `Virtual Pump 300`. If the Shelly
refuses a value, or doesn't confirm it within 5 seconds, the variable goes back
to the component's current value.

Renaming a component keeps its events in programming, but replaces its variable
with a new one. Programming that used the old variable, or
[Press Virtual Button](#commands) with a renamed button, has to be set again.

## Commands

<div style="font-size: small">

| Command                                          | Parameters      | Description                                                                           |
| ------------------------------------------------ | --------------- | ------------------------------------------------------------------------------------- |
| Turn Output On / Turn Output Off / Toggle Output | Output          | Switches one of this Shelly's outputs.                                                |
| Turn Output On For                               | Output, Seconds | Turns an output on, then off again after the seconds given.                           |
| Refresh Device                                   |                 | Reads the Shelly's settings and status again, or reconnects.                          |
| Update Firmware                                  |                 | Installs the newest firmware on [Firmware Channel](#firmware-channel--stable--beta-). |
| Restart Device                                   |                 | Restarts the Shelly.                                                                  |
| Execute Action                                   | Action          | Runs one of this Shelly's actions, listed below.                                      |
| Press Virtual Button                             | Button, Press   | Presses a virtual button component: Single, Double, Triple or Long.                   |

</div>

Output lists this Shelly's outputs as `Output N`, with the name set in the
Shelly app after it, such as `Output 2 (Pump)`. A command follows the number, so
it keeps working after the output is renamed.

Action lists only the actions this Shelly has: each one
[Device Specific Actions](#device-specific-actions) lists, and these:

- `Open Gas Valve` and `Close Gas Valve`, on a gas sensor with a valve.
- `Start Gas Self Test`, `Mute Gas Alarm` and `Unmute Gas Alarm`, on a gas
  sensor.
- `Mute Smoke Alarm`, on a smoke sensor. It mutes the alarm while it sounds, on
  one that can be muted.
- `Set Flood Alarm Mode to` each [Flood Alarm Mode](#flood-alarm-mode), on a
  flood sensor. These are only in Execute Action, since Flood Alarm Mode offers
  the same.

Action holds both `Detach Buttons from Lights` and `Reattach Buttons to Lights`
whenever this Shelly has lights whose buttons can be detached, so a detach and
the reattach after it can be programmed together.

On a Shelly with none, the list is empty. An action with nothing to do, or that
this Shelly no longer has, sends nothing, and the driver logs why.

# <span style="color:#4594D1">Troubleshooting</span>

For a [Driver Status](#driver-status-read-only) other than `Connected`, its row
in the Driver Status table says what to do.

**A Shelly is missing from [Device](#device) or
[Find and Add Shellys](#find-and-add-shellys)**: Check that it is on the
controller's local network, wake a battery Shelly (see
[Battery Shellys](#battery-shellys)), then search again. Some Gen1 Shellys don't
answer a search: add a Shelly driver and type the address in
[IP Address](#ip-address).

**A battery Shelly never connects, or stops reporting**: Run
[Refresh Device](#refresh-device), then wake it within 10 minutes. A factory
reset, webhooks or actions removed from the Shelly, and a new controller address
each stop its reports; see [Battery Shellys](#battery-shellys).

**[CoIoT Peer](#coiot-peer-read-only) ends in `after a restart`**: Pick
`Restart Device` in [Device Specific Actions](#device-specific-actions). Restart
a battery Shelly by taking its battery out and putting it back.

**A Shelly is `Connected`, but its light, cover, radiator valve or BLU device
has no driver**: Run [Set Up Connected Devices](#set-up-connected-devices). If
the Lua output names a `.c4z` file the driver could not put on the controller,
install that file from the download and run the action again.

**[Firmware Update](#firmware-update-read-only) shows
`Update failed: the Shelly couldn't download it`**: Pick `Update Firmware` in
[Device Specific Actions](#device-specific-actions) again. If it fails each
time, the Shelly can't fetch that firmware itself, which happens on some older
Gen1 firmware. The driver goes on working with the firmware the Shelly has.

**A BLU device doesn't show after a scan**: Put the device in pairing mode just
before the scan, and scan again. A device whose security is on doesn't show
until it is turned off; see [Adding a BLU Device](#adding-a-blu-device). If
[Driver Status](#driver-status-read-only) says a restart is needed, pick
`Restart Device` first.

<!-- #ifdef DRIVERCENTRAL -->

# <span style="color:#4594D1">Developer Information</span>

<p align="center">
<img alt="Finite Labs" src="./images/finite-labs-logo.png" width="400"/>
</p>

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

If you have any questions or issues integrating this driver with Control4 or
Shelly, you can contact us at [%%SUPPORT_EMAIL%%](mailto:__SUPPORT_EMAIL__) or
call/text us at [%%SUPPORT_PHONE%%](tel:__SUPPORT_PHONE__).

<!-- #else -->

If you have any questions or issues integrating this driver with Control4 or
Shelly, you can file an issue on GitHub:

https://github.com/finitelabs/control4-shelly/issues/new

<a href="https://www.buymeacoffee.com/derek.miller" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" style="height: 60px !important;width: 217px !important;" ></a>

<!-- #endif -->

<!-- #embed-changelog -->
