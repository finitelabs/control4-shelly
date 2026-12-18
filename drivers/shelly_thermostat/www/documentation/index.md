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

<img alt="Shelly Thermostat" src="./images/header.png" width="500"/>

______________________________________________________________________

# <span style="color:#4594D1">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4 or Shelly.

A Control4 thermostat for one Shelly radiator valve: a BLU TRV paired with a BLU
Gateway Gen3, or a Gen1 Shelly TRV. It works alongside the **Shelly** driver,
which connects to the device, and shows the valve in Navigator and programming
like any other Control4 thermostat.

# <span style="color:#4594D1">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Features](#features)
- [Compatibility](#compatibility)
- [Installer Setup](#installer-setup)
  - [Adding the Driver](#adding-the-driver)
  - [Driver Properties](#driver-properties)
    <!-- #ifdef DRIVERCENTRAL -->
    - [Cloud Settings](#cloud-settings)
    <!-- #endif -->
    - [Driver Settings](#driver-settings)
    - [Device Settings](#device-settings)
  - [Driver Actions](#driver-actions)
  - [Connections](#connections)
- [Setpoints](#setpoints)
- [Programming](#programming)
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
- The **Shelly** driver, connected to the BLU Gateway Gen3 the valve is paired
  with, or to the Gen1 Shelly TRV

# <span style="color:#4594D1">Features</span>

- The room temperature the valve reads, on the thermostat and on a Temperature
  connection
- The heat setpoint, in Celsius or Fahrenheit as Navigator shows it
- A room can use the valve as its thermostat
- Valve position and battery as variables, and what the valve says is wrong in
  [Device Status](#device-status-read-only)
- Start and stop a boost from [programming](#commands)
- Calibrate the valve from Composer or programming

# <span style="color:#4594D1">Compatibility</span>

Works with Shelly's radiator valves.

| Shellys                             | Supported |
| ----------------------------------- | --------- |
| Gen1 TRV                            | ✅        |
| BLU TRV, through a BLU Gateway Gen3 | ✅        |
| The Wall Display's thermostat       | ❌        |

# <span style="color:#4594D1">Installer Setup</span>

## Adding the Driver

1. Pair a BLU TRV with its BLU Gateway Gen3 in the Shelly app. The drivers don't
   pair valves.
1. Add the **Shelly** driver for the BLU Gateway Gen3 or Gen1 TRV and connect it
   (see that driver's documentation).
1. The Shelly driver adds a **Shelly Thermostat** for each radiator valve on the
   device and binds it. If one is missing, run the Shelly driver's **Set Up
   Connected Devices** action.
1. To add one by hand, use the "Search" tab to find "Shelly Thermostat" and add
   it to the room, then bind its [Shelly](#shelly-consumer) connection to the
   valve's connection on the Shelly driver, named for the valve or **Thermostat
   N**.

Control4 shows a new Shelly Thermostat in every room and makes it the thermostat
of each room that has none, whether the Shelly driver added it or you did. Once
it and the Shelly's other companions are in their rooms, run
[Show Only in This Room](#show-only-in-this-room) to keep it in its room.

## Driver Properties

<!-- #ifdef DRIVERCENTRAL -->

### Cloud Settings

#### Cloud Status (read-only)

Displays the DriverCentral cloud license status.

#### Automatic Updates \[ Off | **_On_** \]

Enables or disables automatic driver updates via DriverCentral. Changing it on
any Shelly driver changes it on all of them.

<!-- #endif -->

### Driver Settings

#### Driver Status (read-only)

Displays the current status of the driver.

<div style="font-size: small">

| Status                   | Meaning                                                                                                                                                      |
| ------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `Waiting for thermostat` | The thermostat hasn't heard from its valve yet. Check that its [Shelly](#shelly-consumer) connection is bound and that the **Shelly** driver is `Connected`. |
| `Connected`              | The **Shelly** driver reaches the valve, or the gateway of a BLU TRV.                                                                                        |
| `Disconnected`           | The **Shelly** driver can't reach the valve, or the gateway of a BLU TRV. The thermostat shows offline in Navigator.                                         |

</div>

#### Driver Version (read-only)

Displays the current version of the driver.

<!-- #ifdef DRIVERCENTRAL -->

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug \]

Sets the logging level. Default is `3 - Info`. While a Support Code has
Composer's Lua tab open, it also offers `5 - Trace` and `6 - Ultra`.

<!-- #else -->

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug | 5 - Trace | 6 - Ultra \]

Sets the logging level. Default is `3 - Info`.

<!-- #endif -->

#### Log Mode \[ **_Off_** | Print | Log | Print and Log \]

Sets the logging mode. Default is `Off`. It goes back to `Off` after 3 hours.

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

[Diagnostics Snapshot](#diagnostics-snapshot) sends its report only while this
is Enabled.

<!-- #endif -->

### Device Settings

#### Device Status (read-only)

Displays `OK`, or what is wrong with the valve. Several show together, separated
by commas:

<div style="font-size: small">

| Status                                     | Meaning                                                                                                                                            |
| ------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| `OK`                                       | Nothing is wrong.                                                                                                                                  |
| `not mounted`                              | The valve's head isn't locked onto its back plate. Turn it clockwise until it clicks; the valve then calibrates by itself.                         |
| `not calibrated`, `battery low` and others | What the valve reports is wrong. For `not calibrated` on a mounted valve, pick `Calibrate` in [Device Specific Actions](#device-specific-actions). |
| `Target waiting for the valve`             | A Gen1 TRV has yet to take a new setpoint.                                                                                                         |
| `not heard`                                | The gateway of a BLU TRV hasn't heard from the valve for 30 minutes.                                                                               |
| `gateway firmware too old`                 | The BLU Gateway Gen3's firmware doesn't give the valve's readings. Run `Update Firmware` on the **Shelly** driver.                                 |

</div>

#### Device Specific Actions

Runs an action on the valve, then goes back to `(Select)`.

- `Calibrate`: has the valve learn how far its pin travels, which it needs
  before it can heat. Mount the valve on the radiator first: `Calibrate` does
  nothing until then. [Device Status](#device-status-read-only) shows
  `not calibrated` until the valve reports it has calibrated; if it still does
  afterwards, run it again. Programming runs the same with the
  [Calibrate](#commands) command.

## Driver Actions

### Show Only in This Room

Shows the thermostat in the Navigators of the room it is in now and hides it in
every other room. It also disconnects the thermostat from every other room's
**Temperature** and **Temperature Control**, and connects it to this room's when
the room has no thermostat there, and prints what it did in the Lua output. Run
it again after moving the thermostat to another room, or after adding a room to
the project and moving that room's lights into it.

A room whose **Temperature** and **Temperature Control** another thermostat
already has is left as it is. With several Shelly Thermostats, run it on each,
then once more on any whose room it didn't connect.

A room it hides the thermostat in can also hide a light moved into that room
later. To fix that, select the room in Composer, open **Navigator**, pick
**Lights**, click **Modify...**, select the light and click `<< Show` in the new
room, and `Hide >>` in its old room if it still shows there.

<!-- #ifdef DRIVERCENTRAL -->

### Diagnostics Snapshot

Prints a report in the Lua output, and sends it to Finite Labs only while Cloud
Monitoring is Enabled.

<!-- #endif -->

## Connections

### Thermostat (provider)

The Control4 `THERMOSTAT` proxy connection, which Navigator and programming use.

### Shelly (consumer)

A `SHELLY_THERMOSTAT` connection. Bind it to the valve's connection on the
**Shelly** driver, named for the valve or **Thermostat N**, one per Shelly
Thermostat.

### Temperature (provider)

A `TEMPERATURE_VALUE` connection with the room temperature the valve reads, for
another driver that takes a temperature.

### Selection (provider)

Connects the thermostat to a room's **Temperature** and **Temperature Control**,
so the room uses it as its thermostat.

# <span style="color:#4594D1">Setpoints</span>

A valve only heats, so the thermostat's one mode is Heat and it has no Off. It
takes setpoints from 4 °C up to 30 °C on a BLU TRV and 31 °C on a Gen1 TRV. A
new setpoint shows at once and stays while the valve takes it. On a BLU TRV this
can take up to a minute. If the valve refuses the setpoint, or hasn't reported
it after 90 seconds, the thermostat shows the valve's own setpoint again.

A Gen1 TRV saving power can miss a setpoint. The **Shelly** driver keeps it and
sends it again the next time the valve answers, and
[Device Status](#device-status-read-only) reads `Target waiting for the valve`
until the valve takes it.

# <span style="color:#4594D1">Programming</span>

The thermostat's events, conditionals and commands are Control4's own for a
thermostat, with the variables and commands below as well.

## Variables

<div style="font-size: small">

| Variable         | Type   | Description                                                                                      |
| ---------------- | ------ | ------------------------------------------------------------------------------------------------ |
| `Connected`      | BOOL   | True while the **Shelly** driver reaches the valve, or the gateway of a BLU TRV.                 |
| `Valve Position` | NUMBER | How far the valve is open, 0 to 100, or -1 while unknown, such as on a valve not yet calibrated. |
| `Battery Level`  | NUMBER | The valve's battery, 0 to 100, or -1 until the valve first reports it.                           |
| `Boost Active`   | BOOL   | True while a boost runs, on a Gen1 TRV; False once a BLU TRV is bound in its place.              |

</div>

## Commands

<div style="font-size: small">

| Command       | Parameters                      | Description                                                                                                  |
| ------------- | ------------------------------- | ------------------------------------------------------------------------------------------------------------ |
| `Start Boost` | `Minutes`, 0 to 1000, default 0 | Opens the valve fully for `Minutes`, or for the valve's own boost time when it is 0.                         |
| `Stop Boost`  | None                            | Ends a boost. A BLU TRV's valve can take up to a minute to close after a boost ends, by itself or with this. |
| `Calibrate`   | None                            | Calibrates the valve; see [Device Specific Actions](#device-specific-actions).                               |

</div>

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
