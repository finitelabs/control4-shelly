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

<img alt="Shelly Shade" src="./images/header.png" width="500"/>

______________________________________________________________________

# <span style="color:#4594D1">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4 or Shelly.

A Control4 blind for one cover of a Shelly. One Shelly Shade raises and lowers
the cover, and a second one turns its slats when the cover has slat control on
and is calibrated. The **Shelly** driver owns the connection to the device; this
driver binds to it and shows the shade in Navigator, keypads and programming
like any other Control4 blind.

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
  - [Commands](#commands)

<!-- #ifdef DRIVERCENTRAL -->

- [Developer Information](#developer-information)

<!-- #endif -->

- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#4594D1">System Requirements</span>

- Control4 OS 3.3+
- The **Shelly** driver, connected to the Shelly the cover is on

# <span style="color:#4594D1">Features</span>

- Open, close, stop and set a level
- Slat tilt as its own shade
- Calibration from Composer or programming
- [Reverse Direction](#reverse-direction--no--yes--level-only-) for a motor
  wired the other way

# <span style="color:#4594D1">Compatibility</span>

| Shellys                               | Supported |
| ------------------------------------- | --------- |
| Gen2, Gen3 and Gen4 covers            | ✅        |
| Gen1 Shelly 2 and 2.5 in `Cover` mode | ✅        |

# <span style="color:#4594D1">Installer Setup</span>

## Adding the Driver

1. Add the **Shelly** driver for the device and connect it (see that driver's
   documentation).
1. When the Shelly driver first reaches the device, it adds a **Shelly Shade**
   for each cover, plus one for its slats, and binds them. If one is missing,
   run the Shelly driver's **Set Up Connected Devices** action.
1. To add one by hand, use the "Search" tab to find "Shelly Shade" and add it to
   the room, then bind its [Shelly](#shelly-consumer) connection to a **Shade
   N** or **Shade N Tilt** connection of the Shelly driver.
1. Calibrate the cover in the Shelly app, or with `Calibrate` in
   [Device Specific Actions](#device-specific-actions), before using it.

## Behavior

| Situation                                                  | Result                                                                                  |
| ---------------------------------------------------------- | --------------------------------------------------------------------------------------- |
| Cover not calibrated                                       | Opens, closes and stops, but shows only open, closed or part way and can't take a level |
| Cover moved from Control4, the Shelly app or a wall switch | The shade shows it moving as the device reports it                                      |
| Level 0 and 100                                            | Closed and open, for the cover and for its slats                                        |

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

Displays the state of the shade:

<div style="font-size: small">

| Status         | Meaning                                                                                                      |
| -------------- | ------------------------------------------------------------------------------------------------------------ |
| `Connected`    | The **Shelly** driver reaches the cover.                                                                     |
| `Disconnected` | The **Shelly** driver can't reach the cover. It shows offline in Navigator, stopped where it was last heard. |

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

#### Calibrated (read-only)

Displays `Yes` once the cover has learned its travel, so it has a position, and
`No` until then, with the reason if the device stopped the last calibration. See
`Calibrate` in [Device Specific Actions](#device-specific-actions).

#### Device Specific Actions

Runs an action on the shade, then goes back to `(Select)`.

- `Calibrate`: has the cover learn its travel by running it to one end and back.
  Programming runs the same with the [Calibrate](#commands) command.

> [!WARNING]
> The cover moves end to end while it calibrates. Make sure nothing is in its
> way.

#### Reverse Direction \[ **_No_** | Yes | Level Only \]

Reverses the shade for a motor wired the other way round. Pick `Yes` if Open
closes the shade, or `Level Only` if it moves the right way but its level reads
backwards. If the Shelly app offers a direction setting for the cover, use that
instead.

## Connections

### Blind (provider)

The Control4 `BLIND` proxy connection, which Navigator, keypads and programming
use. On a **Shade N Tilt** connection it is a louver.

### Shelly (consumer)

A `SHELLY_SHADE` connection. Bind it to a **Shade N** or **Shade N Tilt**
connection of the **Shelly** driver, one per Shelly Shade.

# <span style="color:#4594D1">Programming</span>

The shade's events, conditionals, variables and commands are Control4's own for
a blind, with the command below as well.

## Commands

<div style="font-size: small">

| Command     | Parameters | Description                                                                                                                             |
| ----------- | ---------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `Calibrate` | None       | Has the cover learn its travel, as `Calibrate` in [Device Specific Actions](#device-specific-actions) does. The cover moves end to end. |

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
