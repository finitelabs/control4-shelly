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
Gateway Gen3, or a Gen1 Shelly TRV. The **Shelly** driver owns the connection to
the device; this driver binds to it and shows the valve in Navigator, keypads
and programming like any other Control4 thermostat.

# <span style="color:#4594D1">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Features](#features)
- [Compatibility](#compatibility)
- [Installer Setup](#installer-setup)
  - [Adding the Driver](#adding-the-driver)
  - [Behavior](#behavior)
  - [Driver Properties](#driver-properties)
    <!-- #ifdef DRIVERCENTRAL -->
    - [Cloud Settings](#cloud-settings)
    <!-- #endif -->
    - [Driver Settings](#driver-settings)
    - [Device Settings](#device-settings)
  - [Connections](#connections)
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
- Valve position and battery as variables, and what the valve says is wrong in
  [Device Status](#device-status-read-only)
- Start and stop a boost from [programming](#commands)

# <span style="color:#4594D1">Compatibility</span>

| Shellys                             | Supported |
| ----------------------------------- | --------- |
| Gen1 TRV                            | ✅        |
| BLU TRV, through a BLU Gateway Gen3 | ✅        |
| The Wall Display's thermostat       | ❌        |

# <span style="color:#4594D1">Installer Setup</span>

## Adding the Driver

1. Add the **Shelly** driver for the BLU Gateway Gen3 or Gen1 TRV and connect it
   (see that driver's documentation).
1. When the Shelly driver first reaches the device, it adds a **Shelly
   Thermostat** for each radiator valve on it and binds it. If one is missing,
   run the Shelly driver's **Set Up Connected Devices** action.
1. To add one by hand, use the "Search" tab to find "Shelly Thermostat" and add
   it to the room, then bind its [Shelly](#shelly-consumer) connection to a
   **Thermostat N** connection of the Shelly driver.

## Behavior

A valve only heats, so the thermostat's one mode is Heat and it has no Off. It
takes setpoints from 4 °C up to 30 °C on a BLU TRV and 31 °C on a Gen1 TRV. A
new setpoint shows at once and stays while the valve takes it. On a BLU TRV this
can take up to a minute. If the valve refuses the setpoint, or hasn't reported
it after 90 seconds, the thermostat shows the valve's own setpoint again.

A Gen1 TRV saving power can miss a setpoint. The **Shelly** driver keeps it and
sends it again the next time the valve answers, and
[Device Status](#device-status-read-only) reads `Target waiting for the valve`
until the valve takes it.

## Driver Properties

<!-- #ifdef DRIVERCENTRAL -->

### Cloud Settings

#### Cloud Status (read-only)

Displays the DriverCentral cloud license status. To refresh it, select the
"DriverCentral Cloud" driver in the "System Design" tab and perform the "Check
Drivers" action.

<img alt="Check Drivers" src="./images/check-drivers.png" width="300"/>

#### Automatic Updates \[ Off | **_On_** \]

Enables or disables automatic driver updates. Default is `On`. Changing it on
any Shelly driver changes it on all the drivers of the suite, so they update
together.

<!-- #endif -->

### Driver Settings

#### Driver Status (read-only)

Displays the state of the thermostat:

<div style="font-size: small">

| Status                   | Meaning                                                                     |
| ------------------------ | --------------------------------------------------------------------------- |
| `Waiting for thermostat` | The **Shelly** driver has not yet told the thermostat which valve it is.    |
| `Connected`              | The **Shelly** driver reaches the valve.                                    |
| `Disconnected`           | The **Shelly** driver can't reach the valve. It shows offline in Navigator. |

</div>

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

The Diagnostics Snapshot action prints a report in the Lua output, and sends it
only while Cloud Monitoring is Enabled.

<!-- #endif -->

### Device Settings

#### Device Status (read-only)

Displays `OK`, or what is wrong with the valve. Several show together, separated
by commas:

<div style="font-size: small">

| Status                                                    | Meaning                                                               |
| --------------------------------------------------------- | --------------------------------------------------------------------- |
| `OK`                                                      | Nothing is wrong.                                                     |
| `not calibrated`, `not mounted`, `battery low` and others | What the valve reports is wrong. Calibrate a valve in the Shelly app. |
| `Target waiting for the valve`                            | A Gen1 TRV has yet to take a new setpoint.                            |
| `not heard`                                               | The gateway of a BLU TRV hasn't heard from the valve for 30 minutes.  |

</div>

## Connections

### Thermostat (provider)

The Control4 `THERMOSTAT` proxy connection, which Navigator, keypads and
programming use.

### Shelly (consumer)

A `SHELLY_THERMOSTAT` connection. Bind it to a **Thermostat N** connection of
the **Shelly** driver, one per Shelly Thermostat.

### Temperature (provider)

A `TEMPERATURE_VALUE` connection with the room temperature the valve reads, for
another driver that takes a temperature.

# <span style="color:#4594D1">Programming</span>

The thermostat's events, conditionals and commands are Control4's own for a
thermostat, with the variables and commands below as well.

## Variables

<div style="font-size: small">

| Variable         | Type   | Description                                                                                      |
| ---------------- | ------ | ------------------------------------------------------------------------------------------------ |
| `Connected`      | BOOL   | True while the **Shelly** driver reaches the valve.                                              |
| `Valve Position` | NUMBER | How far the valve is open, 0 to 100, or -1 while unknown, such as on a valve not yet calibrated. |
| `Battery Level`  | NUMBER | The valve's battery, 0 to 100.                                                                   |
| `Boost Active`   | BOOL   | True while a boost runs. Gen1 TRV only.                                                          |

</div>

## Commands

<div style="font-size: small">

| Command       | Parameters                      | Description                                                                          |
| ------------- | ------------------------------- | ------------------------------------------------------------------------------------ |
| `Start Boost` | `Minutes`, 0 to 1000, default 0 | Opens the valve fully for `Minutes`, or for the valve's own boost time when it is 0. |
| `Stop Boost`  | None                            | Ends a boost.                                                                        |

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
