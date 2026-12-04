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

# <span style="color:#4594D1">Shelly Shade</span>

<img alt="Shelly Shade" src="./images/header.png" width="240"/>

______________________________________________________________________

# <span style="color:#4594D1">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4 or Shelly.

A Control4 blind for one cover of a Shelly, such as a 2PM in its cover mode: one
Shelly Shade raises and lowers the cover, and a second one turns its slats when
the cover has slat control on and is calibrated. The **Shelly** driver owns the
connection to the device; this driver binds to it and shows the shade in
Navigator, keypads and programming like any other Control4 blind.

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
- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#4594D1">System Requirements</span>

- Control4 OS 3.3+
- The **Shelly** driver, connected to the Shelly the cover is on

# <span style="color:#4594D1">Features</span>

- Open, close, stop and set a level
- Slat tilt as a louver of its own
- Calibration from Composer
- Reverse Direction for a motor wired the other way

# <span style="color:#4594D1">Installer Setup</span>

Install this driver on the controller with the **Shelly** driver. The Shelly
driver adds a Shelly Shade for each of its device's covers and binds it, once it
first reaches the device, and a second one for the cover's slats when slat
control is on in the Shelly app and the cover is calibrated; the **Set Up
Connected Devices** action on the Shelly driver does the same on demand. To set
one up by hand, add this driver and bind its **Shelly** connection to a **Shade
N** or **Shade N Tilt** connection of the Shelly driver.

Calibrate the cover in the Shelly app, or with 'Calibrate' in
[Device Specific Actions](#device-specific-actions), before using it. A cover
that has not learned its travel opens, closes and stops, and shows only open,
closed or part way; once calibrated it shows its level and can be sent to any
level.

**Driver Status** reads `Connected` once the Shelly driver has told the shade
where it is. While the Shelly can't be reached the shade shows offline in
Navigator, stopped where it was last heard.

The shade shows the cover moving as the device reports it, whether it was moved
from Control4, the Shelly app or a wall switch. Level 0 is closed and 100 is
open, for the cover and for its slats.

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

#### Calibrated (read-only)

`Yes` once the cover has learned its travel, so it has a position; `No` until
then. See 'Calibrate' in [Device Specific Actions](#device-specific-actions).

If the device stopped the last calibration, this says why, for example
`No: calibration stopped (the motor's power draw looked wrong while closing; check the motor and its wiring)`,
and the reason is logged. A reason the driver doesn't know shows as the device
gives it. It reads plain `No` again once a new calibration starts.

#### Device Specific Actions

Pick an action for this shade; it goes back to `(Select)` once the action
starts.

- 'Calibrate': has the cover learn its travel. The motor runs it to one end and
  back, and the cover has a position once it is done.

> [!WARNING]
> The cover moves end to end while it calibrates. Make sure nothing is in its
> way.

#### Reverse Direction \[ **_No_** | Yes | Level Only \]

`Yes` if Open closes the shade, for a motor wired the other way round.
`Level Only` if the shade moves the right way but its level reads backwards. The
Shelly app's own direction setting is the better fix where it does the job; this
one is for a shade already set up and programmed.

<!-- #ifdef DRIVERCENTRAL -->

## Driver Actions

### Diagnostics Snapshot

Prints a report in the Lua output, and sends it to Finite Labs only while Cloud
Monitoring is Enabled.

<!-- #endif -->

## Connections

### Shelly (consumer)

Binds to a **Shade N** or **Shade N Tilt** connection of the Shelly driver. Each
Shelly Shade binds to one.

### Blind (provider)

The shade's Control4 blind connection. A Shelly Shade on a Shade Tilt connection
shows as a louver.

# <span style="color:#4594D1">Programming</span>

The shade's events, conditionals and variables are Control4's own for a blind.
Its commands are a blind's, plus **Calibrate**, which does what 'Calibrate' in
[Device Specific Actions](#device-specific-actions) does.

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
