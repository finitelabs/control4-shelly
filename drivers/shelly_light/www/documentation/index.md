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

# <span style="color:#4594D1">Shelly Light</span>

<img alt="Shelly Light" src="./images/header.png" width="240"/>

______________________________________________________________________

# <span style="color:#4594D1">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4 or Shelly.

A Control4 light for one light of a Shelly: a dimmer channel, a color channel, a
color channel with white, or a tunable white channel. The **Shelly** driver owns
the connection to the device; this driver binds to it and shows the light in
Navigator, keypads and programming like any other Control4 light.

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

- On, off and level, with ramps the light runs itself
- Full color and tunable white on a light that has them
- Keypad button links with LEDs that follow the light
- Power and energy variables on a Shelly that meters its lights
- Calibration from Composer or programming, on a dimmer that learns its load

# <span style="color:#4594D1">Installer Setup</span>

Install this driver on the controller with the **Shelly** driver. The Shelly
driver adds a Shelly Light for each of its device's lights and binds it, once it
first reaches the device; the **Set Up Connected Devices** action on the Shelly
driver does the same on demand. To set one up by hand, add this driver and bind
its **Shelly** connection to a **Light N** connection of the Shelly driver.

**Driver Status** reads `Connected` once the Shelly driver has told the light
where it is. While the Shelly can't be reached the light shows offline in
Navigator and keeps its last level.

A dimmer that learns its load, such as a Gen4 Dimmer, needs calibrating once
before it dims smoothly. Until it is, **Driver Status** reads
`Not calibrated: pick Calibrate in Device Specific Actions`; see
[Device Settings](#device-settings).

The light offers what its channel has: brightness on every light, the color
wheel on a color light, and color temperature on a tunable white light. A light
on a device in its color plus tunable white mode has both. On a color channel
with white, the light drives the color channels only: picking a color turns the
white channel off, and a light lit by its white channel alone shows as white.
Presets, Dim-To-Warm, ramp rates, scenes and button colors are set on the light
in Composer's Lighting tab as for any Control4 light; the Shelly runs each fade
itself. A Gen2 or later Shelly's shortest fade is half a second, so a rate under
500 ms, such as the default Click Rate Up of 250 ms, fades over half a second. A
Gen1 light takes any rate, and changes at once on a rate of 0.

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

Displays the current status of the driver: `Connected`, `Disconnected`,
`Calibrating`, or `Not calibrated: pick Calibrate in Device Specific Actions` on
a dimmer that has not learned its load.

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

Shows only on a dimmer whose Shelly can learn its load, such as a Gen4 Dimmer.

#### Device Specific Actions

Pick an action for this light; it goes back to `(Select)` once the action
starts.

- 'Calibrate': has the dimmer learn its load. The light dims through its range,
  and **Calibrated** reads `Yes` once it is done. It can also be run from
  programming with the **Calibrate** command.

> [!NOTE]
> The light turns on and changes level by itself while it calibrates.

#### Calibrated (read-only)

`Yes` once the dimmer has learned its load, `Calibrating` while it learns, and
`No` until it is calibrated.

<!-- #ifdef DRIVERCENTRAL -->

## Driver Actions

### Diagnostics Snapshot

Prints a report in the Lua output, and sends it to Finite Labs only while Cloud
Monitoring is Enabled.

<!-- #endif -->

## Connections

### Shelly (consumer)

Binds to a **Light N** connection of the Shelly driver. Each Shelly Light binds
to one light.

### Light (provider)

The light's Control4 light connection.

### On Button Link / Toggle Button Link / Off Button Link (provider)

Bind these to keypad buttons to turn the light on, toggle it, or turn it off,
with the button's LEDs following the light.

# <span style="color:#4594D1">Programming</span>

The light's events and conditionals are Control4's own for a light. Its commands
are a light's, plus **Calibrate** on a dimmer that learns its load, which does
what 'Calibrate' in [Device Specific Actions](#device-specific-actions) does.

## Variables

<div style="font-size: small">

| Variable | Type   | Description                                                               |
| -------- | ------ | ------------------------------------------------------------------------- |
| `Power`  | Number | The light's power in watts, on a Shelly that meters its lights.           |
| `Energy` | Number | The energy the light has used in kWh, on a Shelly that meters its lights. |

</div>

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
