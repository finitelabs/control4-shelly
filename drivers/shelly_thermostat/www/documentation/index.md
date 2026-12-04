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

# <span style="color:#4594D1">Shelly Thermostat</span>

<img alt="Shelly Thermostat" src="./images/header.png" width="240"/>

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
- [Installer Setup](#installer-setup)
  - [Driver Properties](#driver-properties)
    <!-- #ifdef DRIVERCENTRAL -->
    - [Cloud Settings](#cloud-settings)
    <!-- #endif -->
    - [Driver Settings](#driver-settings)
    - [Device Settings](#device-settings)
  <!-- #ifdef DRIVERCENTRAL -->
  - [Driver Actions](#driver-actions)
  <!-- #endif -->
  - [Connections](#connections)
- [Programming](#programming)
  - [Variables](#variables)
  - [Commands](#commands)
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
  Device Status
- Start and stop a boost from programming

# <span style="color:#4594D1">Installer Setup</span>

Install this driver on the controller with the **Shelly** driver. The Shelly
driver adds a Shelly Thermostat for each of its device's radiator valves and
binds it, once it first reaches the device; the **Set Up Connected Devices**
action on the Shelly driver does the same on demand. To set one up by hand, add
this driver and bind its **Shelly** connection to a **Thermostat N** connection
of the Shelly driver.

**Driver Status** reads `Waiting for thermostat` until the Shelly driver first
tells it the valve, then `Connected`. While the Shelly can't be reached the
thermostat shows offline in Navigator.

A valve only heats, so the thermostat's one mode is Heat and it has no Off: the
lowest target a valve takes is 4 °C. A BLU TRV takes targets up to 30 °C, a Gen1
TRV up to 31 °C. A new target shows at once and is held while the valve takes
it, which for a BLU TRV can be up to a minute; if the valve hasn't reported it
after 90 seconds, or refuses it, the thermostat shows the valve's own target
again.

A Gen1 TRV saves power, and can miss a target sent while it does. The Shelly
driver then keeps the target and sends it again the next time the valve answers,
at its next poll or report. Until the valve reports it as its own, the
thermostat shows the new target and **Device Status** reads
`Target waiting for the valve`. A newer target replaces one still waiting.

A BLU TRV reports through its gateway. If the gateway hasn't heard from the
valve for 30 minutes, **Device Status** reads `not heard`, until it does again.

## Driver Properties

<!-- #ifdef DRIVERCENTRAL -->

### Cloud Settings

#### Cloud Status (read-only)

Displays the DriverCentral cloud license status. To refresh it, select the
"DriverCentral Cloud" driver in the "System Design" tab and perform the "Check
Drivers" action.

<img alt="Check Drivers" src="./images/check-drivers.png" width="300"/>

#### Automatic Updates \[ Off | **_On_** \]

Enables or disables automatic driver updates via DriverCentral. Changing it on
any item of this driver changes it on all of them.

<!-- #endif -->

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

### Device Settings

#### Device Status (read-only)

`OK`, or what the valve says is wrong, such as `not calibrated`, `not mounted`
or `battery low`. Calibrate a valve in the Shelly app.
`Target waiting for the valve` while a Gen1 TRV has yet to take a new target,
and `not heard` while a BLU TRV's gateway hasn't heard from it for 30 minutes.

<!-- #ifdef DRIVERCENTRAL -->

## Driver Actions

### Diagnostics Snapshot

Prints a report in the Lua output, and sends it to Finite Labs only while Cloud
Monitoring is Enabled.

<!-- #endif -->

## Connections

### Shelly (consumer)

Binds to a **Thermostat N** connection of the Shelly driver. Each Shelly
Thermostat binds to one.

### Thermostat (provider)

The valve's Control4 thermostat connection.

### Temperature (provider)

The room temperature the valve reads, for another driver that takes a
temperature.

# <span style="color:#4594D1">Programming</span>

The thermostat's events, conditionals and commands are Control4's own for a
thermostat, with these as well.

## Variables

| Variable         | Type   | Description                                                                                  |
| ---------------- | ------ | -------------------------------------------------------------------------------------------- |
| `Connected`      | BOOL   | True while the Shelly driver reaches the valve                                               |
| `Valve Position` | NUMBER | How far the valve is open, 0 to 100; -1 while unknown, such as on a valve not yet calibrated |
| `Battery Level`  | NUMBER | The valve's battery, 0 to 100                                                                |
| `Boost Active`   | BOOL   | Whether a boost is running; a Gen1 TRV only, as the driver doesn't read a BLU TRV's boost    |

## Commands

### Start Boost

Opens the valve fully for **Minutes**, or for the valve's own boost time when
**Minutes** is 0.

### Stop Boost

Ends a boost.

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
