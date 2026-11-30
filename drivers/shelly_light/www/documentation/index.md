<!-- Copyright 2026 Finite Labs, LLC. All rights reserved. -->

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

A Control4 light for one light of a Shelly: a dimmer channel, a color channel, a
color channel with white, or a tunable white channel. The **Shelly** driver owns
the connection to the device; this driver binds to it and shows the light in
Navigator, keypads and programming like any other Control4 light.

# <span style="color:#4594D1">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Installer Setup](#installer-setup)
  - [Driver Properties](#driver-properties)
    <!-- #ifdef DRIVERCENTRAL -->
    - [Cloud Settings](#cloud-settings)
    <!-- #endif -->
    - [Driver Settings](#driver-settings)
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

# <span style="color:#4594D1">Installer Setup</span>

Install this driver on the controller with the **Shelly** driver. The Shelly
driver adds a Shelly Light for each of its device's lights and binds it, once it
first reaches the device; the **Set Up Lights** action on the Shelly driver does
the same on demand. To set one up by hand, add this driver and bind its
**Shelly** connection to a **Light N** connection of the Shelly driver.

**Driver Status** reads `Connected` once the Shelly driver has told the light
where it is. While the Shelly can't be reached the light shows offline in
Navigator and keeps its last level.

The light offers what its channel has: brightness on every light, the color
wheel on a color light, and color temperature on a tunable white light. A light
on a device in its color plus tunable white mode has both. On a color channel
with white, the light drives the color channels only: picking a color turns the
white channel off, and a light lit by its white channel alone shows as white.
Presets, Dim-To-Warm, ramp rates, scenes and button colors are set on the light
in Composer's Lighting tab as for any Control4 light; the Shelly runs each fade
itself.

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

<!-- #endif -->

## Connections

### Shelly

Binds to a **Light N** connection of the Shelly driver. Each Shelly Light binds
to one light.

### Light

The light's Control4 light connection.

### On Button Link / Toggle Button Link / Off Button Link

Bind these to keypad buttons to turn the light on, toggle it, or turn it off,
with the button's LEDs following the light.

# <span style="color:#4594D1">Programming</span>

The light's events, conditionals and commands are Control4's own for a light.

## Variables

### POWER (number)

The light's power in watts, on a Shelly that meters its lights, as the device
reports it. It is absent on one that doesn't.

### ENERGY (number)

The energy the light has used in kWh, as the device counts it, on a Shelly that
meters its lights.

# <span style="color:#4594D1">Support</span>

<!-- #ifdef DRIVERCENTRAL -->

If you have any questions or issues, you can contact us at
[%%SUPPORT_EMAIL%%](mailto:__SUPPORT_EMAIL__) or call/text us at
[%%SUPPORT_PHONE%%](tel:__SUPPORT_PHONE__).

<!-- #else -->

If you have any questions or issues, you can file an issue on GitHub:

https://github.com/finitelabs/control4-shelly/issues/new

> Include the driver version and the controller's OS version in the issue.

<!-- #endif -->

<!-- #embed-changelog -->
