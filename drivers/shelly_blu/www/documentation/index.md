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

<img alt="Shelly BLU" src="./images/header.png" width="500"/>

______________________________________________________________________

# <span style="color:#4594D1">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4 or Shelly.

A Control4 driver for one Shelly BLU device, such as a BLU Button, BLU
Door/Window, BLU Motion or BLU H&T, reported by every Shelly that hosts it. The
**Shelly** driver owns the connection to each Shelly; this driver shows the
device in programming and on its connections.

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
  - [Events](#events)
  - [Variables](#variables)

<!-- #ifdef DRIVERCENTRAL -->

- [Developer Information](#developer-information)

<!-- #endif -->

- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#4594D1">System Requirements</span>

- Control4 OS 3.3+
- The **Shelly** driver, connected to a Shelly that hosts the BLU device: a Gen2
  Pro, Gen3 or Gen4 Shelly on its standard firmware

# <span style="color:#4594D1">Features</span>

- Button presses, including double, triple and long presses, as events and
  button links
- Motion and door or window sensors as contact sensors
- Temperature, humidity, illuminance and battery readings
- One driver per device, however many Shellys hear it, with each Shelly's signal
  in [Heard By](#heard-by-read-only)
- [Add to Shellys in Range](#device-specific-actions) adds the device to every
  Shelly in range

# <span style="color:#4594D1">Compatibility</span>

Works with BLU devices on a Shelly that can host them. The driver shows what
each device reports:

| BLU device                       | In Control4                                                                                                                                         |
| -------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
| BLU Button and other BLU buttons | A [Button](#button--button-n-provider-dynamic) connection and press [events](#events) for each button                                               |
| BLU Door/Window                  | A [Window](#motion--window-provider-dynamic) contact sensor, Opened and Closed events, and `Illuminance` and `Rotation` [variables](#variables)     |
| BLU Motion                       | A [Motion](#motion--window-provider-dynamic) contact sensor, Motion Detected and Motion Cleared events, and an `Illuminance` [variable](#variables) |
| BLU H&T                          | [Temperature and Humidity](#temperature--humidity-provider-dynamic) connections and their [variables](#variables)                                   |
| BLU TRV                          | Not this driver: a BLU TRV on a BLU Gateway Gen3 is a **Shelly Thermostat**                                                                         |

Every device also gives `Battery` and `Signal` [variables](#variables) and a
Battery Low event.

# <span style="color:#4594D1">Installer Setup</span>

## Adding the Driver

1. Add the BLU device to a Shelly with the **Shelly** driver's **BLU Device**
   property, or in the Shelly app.
1. When the Shelly driver finds the device, it adds one **Shelly BLU** for it
   and binds it. If one is missing, run the Shelly driver's **Set Up Connected
   Devices** action.
1. To add one by hand, use the "Search" tab to find "Shelly BLU" and add it to
   the room, then bind its [Shelly](#shelly-consumer) connection to the device's
   connection on the Shelly driver.
1. For a device in range of more than one Shelly, pick `Add to Shellys in Range`
   in [Device Specific Actions](#device-specific-actions) to add it to all of
   them at once. Every Shelly that hosts the device reports to this one driver,
   as [Heard By](#heard-by-read-only) lists.
1. If [Driver Status](#driver-status-read-only) names another Shelly BLU for the
   same device, delete this one.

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

Displays the state of the device:

<div style="font-size: small">

| Status                                                                | Meaning                                                                                        |
| --------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| `Online`                                                              | A Shelly that hosts the device can be reached.                                                 |
| `Offline: no Shelly has the device`                                   | No Shelly that hosts the device can be reached, or no Shelly hosts it any more.                |
| `Looking for the device on every Shelly`                              | `Add to Shellys in Range` is running; see [Device Specific Actions](#device-specific-actions). |
| `Another Shelly BLU (name) is this device; remove this one`           | The named Shelly BLU already has this device, so this one acts on nothing. Delete this one.    |
| `Not set up: bind it to a BLU device's connection on a Shelly driver` | The driver has no device yet. Bind its [Shelly](#shelly-consumer) connection.                  |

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

#### Bluetooth Address (read-only)

Displays the BLU device's address, given by the **Shelly** driver this one is
bound to.

#### Device Specific Actions

Runs an action on the device, then goes back to `(Select)`.

- `Add to Shellys in Range`: has every Shelly in the project look for the device
  for 30 seconds and add it when it hears it. Press a button on the device, or
  open and close it, while they look; the Lua tab says what each Shelly did. A
  device that encrypts its reports is not added this way: add it on each Shelly
  with the **Shelly** driver's **BLU Device** property and its key.

#### Heard By (read-only)

Lists every Shelly that hosts the device, by its driver's name, with the signal
each last heard. The strongest signal is first.

#### Signal (read-only)

Displays the signal from the device's most recent report, in dBm, as heard by
the Shelly that received it.

## Connections

### Shelly (consumer)

A `SHELLY_BLU` connection. Bind it to a BLU device's connection on the
**Shelly** driver, which gives this driver the device's
[Bluetooth Address](#bluetooth-address-read-only).

### Button / Button N (provider, dynamic)

A `BUTTON_LINK` connection for each button the device reports, numbered from 1
when it has more than one. A short press sends a tap on the link. A long press
sends a press and a release together, because a BLU button reports a press only
after it ends.

### Motion / Window (provider, dynamic)

A `CONTACT_SENSOR` connection for a BLU motion sensor, Opened while it sees
motion, and for a BLU door or window sensor, Opened while open.

### Temperature / Humidity (provider, dynamic)

A `TEMPERATURE_VALUE` or `HUMIDITY_VALUE` connection for each such reading the
device gives.

# <span style="color:#4594D1">Programming</span>

## Events

<div style="font-size: small">

| Event                                                                                                                                          | Description                                                                                    |
| ---------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| Button Pressed / Button Double Pressed / Button Triple Pressed / Button Long Pressed / Button Long Double Pressed / Button Long Triple Pressed | Fires for each kind of press a button reports, once per press however many Shellys heard it.   |
| Button Rotated Left / Button Rotated Right                                                                                                     | Fires when a button with a wheel is turned. Each appears once it is first turned.              |
| Opened / Closed                                                                                                                                | Fires when a door or window sensor opens or closes.                                            |
| Motion Detected / Motion Cleared                                                                                                               | Fires when a motion sensor sees motion, and when it no longer does.                            |
| Battery Low                                                                                                                                    | Fires when the battery falls to 20% or below, and again only after it has been back above 25%. |

</div>

> **Note:** A device with more than one button numbers each button in its
> events, as in Button 2 Pressed.

## Variables

<div style="font-size: small">

| Variable                          | Type   | Description                                                                      |
| --------------------------------- | ------ | -------------------------------------------------------------------------------- |
| `Battery`                         | NUMBER | The device's battery in percent.                                                 |
| `Signal`                          | NUMBER | The signal of the device's most recent report, in dBm.                           |
| `Temperature C` / `Temperature F` | NUMBER | The device's temperature. A second reading is numbered, as in `Temperature 2 C`. |
| `Humidity`                        | NUMBER | The device's relative humidity.                                                  |
| `Illuminance`                     | NUMBER | The light level in lux.                                                          |
| `Rotation`                        | NUMBER | The device's tilt in degrees.                                                    |
| `Address`                         | STRING | The device's Bluetooth address.                                                  |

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
