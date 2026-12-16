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

<img alt="Shelly Light" src="./images/header.png" width="500"/>

______________________________________________________________________

# <span style="color:#4594D1">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4 or Shelly.

A Control4 light for one light of a Shelly: a dimmer, a tunable white light, or
a color light with or without white. It works alongside the **Shelly** driver,
which connects to the device, and shows the light in Navigator, keypads and
programming like any other Control4 light.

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
- The **Shelly** driver, connected to the Shelly the light is on

> [!NOTE]
> Dim-To-Warm, the on modes and stopping a ramp part way need OS 3.3.2 or later.
> Below it the light works without them.

# <span style="color:#4594D1">Features</span>

- On, off and level, with ramps
- Full color and tunable white on a light that has them
- Keypad button links with LEDs that follow the light
- Power and energy variables on a Shelly that meters its lights
- Calibration from Composer or programming, on a dimmer that learns its load

# <span style="color:#4594D1">Compatibility</span>

Works with the dimmers and lights of these Shellys.

<div style="font-size: small">

| Shellys                                                             | Supported | Notes                                                         |
| ------------------------------------------------------------------- | --------- | ------------------------------------------------------------- |
| Gen2, Gen3 and Gen4 dimmers and lights                              | ✅        |                                                               |
| Gen1 Dimmer, Dimmer 2, RGBW, RGBW2, Bulb, Duo, Duo RGBW and Vintage | ✅        | The RGBW, Bulb and first Vintage change at once, with no fade |

</div>

# <span style="color:#4594D1">Installer Setup</span>

## Adding the Driver

1. Add the **Shelly** driver for the device and connect it (see that driver's
   documentation).
1. The Shelly driver adds a **Shelly Light** for each light on the device and
   binds it. If one is missing, run the Shelly driver's **Set Up Connected
   Devices** action.
1. To add one by hand, install `shelly_light.c4z` from the Shelly driver's
   download, use the "Search" tab to find "Shelly Light" and add it to the room,
   then bind its [Shelly](#shelly-consumer) connection to a **Light N**
   connection of the Shelly driver.
1. If [Driver Status](#driver-status-read-only) reads
   `Not calibrated: pick Calibrate in Device Specific Actions`, pick `Calibrate`
   in [Device Specific Actions](#device-specific-actions).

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

| Status                                                      | Meaning                                                                                                       |
| ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `Connected`                                                 | The **Shelly** driver reaches the light.                                                                      |
| `Disconnected`                                              | The **Shelly** driver can't reach the light. It shows offline in Navigator and keeps its last level.          |
| `Calibrating`                                               | The dimmer is learning its load; see [Calibrated](#calibrated-read-only).                                     |
| `Not calibrated: pick Calibrate in Device Specific Actions` | The dimmer has not learned its load. Pick `Calibrate` in [Device Specific Actions](#device-specific-actions). |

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

The Diagnostics Snapshot action prints a report in the Lua output, and sends it
only while Cloud Monitoring is Enabled.

<!-- #endif -->

### Device Settings

Shows only on a dimmer whose Shelly can learn its load.

#### Device Specific Actions

Runs an action on the light, then goes back to `(Select)`.

- `Calibrate`: has the dimmer learn its load. The light turns on and dims
  through its range by itself while it calibrates, which can take about two
  minutes and can't be stopped from Control4 once it starts.
  [Calibrated](#calibrated-read-only) reads `Yes` once it is done. Programming
  runs the same with the [Calibrate](#commands) command.

#### Calibrated (read-only)

Displays `Yes` once the dimmer has learned its load, `Calibrating` while it
learns, and `No` until it is calibrated.

## Connections

### Light (provider)

The Control4 `LIGHT_V2` proxy connection, which Navigator, keypads and
programming use. Control4 shows the controls the light has:

| Light                    | Controls in Control4                                    |
| ------------------------ | ------------------------------------------------------- |
| Dimmer                   | On, off and dimming                                     |
| Color                    | On, off, dimming and the color wheel                    |
| Color with white         | On, off, dimming and the color wheel                    |
| Tunable white            | On, off, dimming and color temperature                  |
| Color with tunable white | On, off, dimming, the color wheel and color temperature |

On a color light with white, picking a color turns the white channel off, and a
light lit by its white channel alone shows as white. A Shelly in
`RGB + Tunable White` mode shows as one light, color with tunable white.

A Gen2 or later Shelly fades over at least half a second, so a shorter rate,
such as the default Click Rate Up of 250 ms, takes half a second. A Gen1 light
fades for at most 5 seconds, and some change at once with no fade; see
[Compatibility](#compatibility). A light that changes at once shows no ramp, and
can't be dimmed by holding a button: a hold takes it straight to full or off.

> **Note:** A new color or tunable white light's **Color On Mode** is
> Dim-To-Warm, so Control4 turns it on in its **On Color**, a warm white,
> whatever color it last had. To have it come back on in its last color, set
> **Color On Mode** to Previous in the light's properties.

### Shelly (consumer)

A `SHELLY_LIGHT` connection. Bind it to a **Light N** connection of the
**Shelly** driver, one light per Shelly Light.

### On Button Link / Toggle Button Link / Off Button Link (provider)

`BUTTON_LINK` connections. Bind these to keypad buttons to turn the light on,
toggle it, or turn it off, with the button's LEDs following the light.

# <span style="color:#4594D1">Programming</span>

The light's events, conditionals and commands are Control4's own for a light,
with the variables and command below as well.

## Variables

<div style="font-size: small">

| Variable    | Type   | Description                                                               |
| ----------- | ------ | ------------------------------------------------------------------------- |
| `Connected` | BOOL   | True while the **Shelly** driver reaches the light.                       |
| `Power`     | NUMBER | The light's power in watts, on a Shelly that meters its lights.           |
| `Energy`    | NUMBER | The energy the light has used in kWh, on a Shelly that meters its lights. |

</div>

Binding a light that isn't metered in place of one that is sets `Power` and
`Energy` to 0.

## Commands

<div style="font-size: small">

| Command     | Parameters | Description                                                                                                                                               |
| ----------- | ---------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Calibrate` | None       | Calibrates a dimmer that learns its load, as `Calibrate` in [Device Specific Actions](#device-specific-actions) does. Does nothing on a light that can't. |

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
