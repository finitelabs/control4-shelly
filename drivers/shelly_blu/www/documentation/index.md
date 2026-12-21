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

A Control4 driver for one Shelly BLU button or sensor, used with the **Shelly**
driver. It gives the device its own events, variables and connections.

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
- The **Shelly** driver, connected to a Gen2 Pro, Gen3 or Gen4 Shelly that hosts
  the BLU device and runs its standard firmware

# <span style="color:#4594D1">Features</span>

- Button presses, including double, triple and long presses, as events
- A button link for each button, for a light or another load
- Motion and door or window sensors as contact sensors
- Temperature, humidity, illuminance and battery readings
- One driver per device, however many Shellys hear it, with each Shelly's signal
  in [Heard By](#heard-by-read-only)
- [Add to Shellys in Range](#device-specific-actions) adds the device to every
  Shelly in range
- Devices that encrypt their reports, with the device's key typed once in
  [BLU Key](#blu-key)

# <span style="color:#4594D1">Compatibility</span>

Works with the BLU buttons and sensors below, on a Shelly that can host them.

<div style="font-size: small">

| BLU devices                      | Supported | Notes                                                       |
| -------------------------------- | --------- | ----------------------------------------------------------- |
| Buttons                          | ✅        |                                                             |
| Door and window sensors          | ✅        |                                                             |
| Motion sensors                   | ✅        |                                                             |
| Temperature and humidity sensors | ✅        |                                                             |
| Sensors of other kinds           | ❌        | Only the readings under [Variables](#variables) show        |
| BLU TRV                          | ❌        | On a BLU Gateway Gen3 it is a **Shelly Thermostat** instead |

</div>

# <span style="color:#4594D1">Installer Setup</span>

## Adding the Driver

1. Add the **Shelly** driver for a Shelly that can host BLU devices and connect
   it (see that driver's documentation), then add the device with that driver's
   **BLU Device** property or in the Shelly app.
1. The Shelly driver adds one **Shelly BLU** for the device and binds it. If one
   is missing, run the Shelly driver's **Set Up Connected Devices** action.
1. To add one by hand, add a **Shelly BLU** and bind its
   [Shelly](#shelly-consumer) connection. If Composer's Search tab doesn't list
   it, install `shelly_blu.c4z` from the same download as the Shelly driver
   first.
1. For a device that encrypts its reports, type its key in [BLU Key](#blu-key).
   [Driver Status](#driver-status-read-only) asks for it until then.
1. For a device in range of more than one Shelly, pick `Add to Shellys in Range`
   in [Device Specific Actions](#device-specific-actions) to add it to all of
   them at once.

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

| Status                                                                 | Meaning                                                                                                                                   |
| ---------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `Online`                                                               | A Shelly that hosts the device can be reached.                                                                                            |
| `Offline: no Shelly has the device`                                    | No Shelly that hosts the device can be reached, or no Shelly hosts it any more.                                                           |
| `Encrypted: enter the device's key in BLU Key`                         | A Shelly hosts the device but can't read its reports. Type the device's key in [BLU Key](#blu-key).                                       |
| `Key entered: waiting for the device's next report`                    | Press a button on the device, or open and close it.                                                                                       |
| `Key entered: press the device; if this stays, the key is still wrong` | Press a button on the device, or open and close it. If this stays, read the key from the device again and type it in [BLU Key](#blu-key). |
| `Wrong key: BLU Key doesn't match the device`                          | Read the key from the device again and type it in [BLU Key](#blu-key).                                                                    |
| `BLU Key must be 32 hex characters`                                    | What was typed in [BLU Key](#blu-key) isn't a key. The key held before is kept.                                                           |
| `Looking for the device on every Shelly`                               | `Add to Shellys in Range` is running; see [Device Specific Actions](#device-specific-actions).                                            |
| `Another Shelly BLU (name) is this device; remove this one`            | The named Shelly BLU already has this device, so this one acts on nothing. Delete this one.                                               |
| `Not set up: bind it to a BLU device's connection on a Shelly driver`  | The driver has no device yet. Bind its [Shelly](#shelly-consumer) connection.                                                             |

</div>

<!-- #ifdef DRIVERCENTRAL -->

When the Shelly driver that has the device has no active license, Driver Status
reads `Offline: the Shelly driver that has the device has no active license`;
see [Cloud Status](#cloud-status-read-only).

<!-- #endif -->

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

#### Bluetooth Address (read-only)

Displays the BLU device's Bluetooth address.

#### BLU Key

Sets the key of a device that encrypts its reports. Leave it empty for any other
device.

The key is 32 hex characters. Read it from the device with the Shelly BLE Debug
app.

1. Install the Shelly BLE Debug app, from
   [Google Play](https://play.google.com/store/apps/details?id=cloud.shelly.bledebug)
   or the
   [App Store](https://apps.apple.com/us/app/shelly-ble-debug/id6449539118). The
   Shelly app doesn't show the key.
1. Put the device in its pairing mode and connect to it in the app.
1. Copy the encryption key from the app's Info tab, and paste it in this
   property.

The device makes a new key each time its security is turned on, so read it again
after that. The 6-digit code that turns security on is not the key.

Type the key once, and every Shelly that hosts the device, now or later, gets
it. Emptying the property makes every Shelly forget it.

#### Device Specific Actions

Runs an action on the device, then goes back to `(Select)`.

- `Add to Shellys in Range`: has every Shelly in the project look for the device
  and add it when it hears it. Put the device in its pairing mode while they
  look, which on most means holding its button for 10 seconds.
  [Heard By](#heard-by-read-only) then lists each Shelly that has it. A device
  whose security is on isn't found, so run it before turning security on.

Update a BLU device's firmware in the Shelly app.

#### Heard By (read-only)

Lists every Shelly that hosts the device, by its driver's name, with the signal
each last heard. The strongest signal is first. The battery and readings are the
latest that any of them heard.

#### Signal (read-only)

Displays the signal from the device's most recent report, in dBm, as heard by
the Shelly that received it.

## Connections

### Shelly (consumer)

A `SHELLY_BLU` connection. Bind it to a BLU device's connection on the
**Shelly** driver. [Bluetooth Address](#bluetooth-address-read-only) then shows
which device it is.

### Button / Button N (consumer, dynamic)

A `BUTTON_LINK` connection for each button the device reports, numbered from 1
when it has more than one. Bind it to a light's or another load's button link,
so the BLU button works it as a keypad button would. A short press sends a tap
on the link. A long press sends a press and a release together, so it can't dim
a light. Every other kind of press only fires its [event](#events).

### Motion / Door/Window (provider, dynamic)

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
| Door/Window Opened / Door/Window Closed                                                                                                        | Fires when a door or window sensor opens or closes.                                            |
| Motion Detected / Motion Cleared                                                                                                               | Fires when a motion sensor sees motion, and when it no longer does.                            |
| Battery Low                                                                                                                                    | Fires when the battery falls to 20% or below, and again only after it has been back above 25%. |

</div>

> **Note:** A device with more than one button numbers them from 1 in its
> events, as in Button 1 Pressed. A second sensor of a kind is numbered 2, as in
> Door/Window 2 Opened.

## Variables

<div style="font-size: small">

| Variable                      | Type   | Description                                                                      |
| ----------------------------- | ------ | -------------------------------------------------------------------------------- |
| Battery                       | NUMBER | The device's battery in percent.                                                 |
| Signal                        | NUMBER | The signal of the device's most recent report, in dBm.                           |
| Temperature C / Temperature F | NUMBER | The device's temperature. A second reading is numbered, as in `Temperature 2 C`. |
| Humidity                      | NUMBER | The device's relative humidity.                                                  |
| Illuminance                   | NUMBER | The light level in lux.                                                          |
| Rotation                      | NUMBER | The device's tilt in degrees.                                                    |
| Motion Detected               | BOOL   | Whether a motion sensor sees motion now. A second one's is `Motion 2 Detected`.  |
| Door/Window Open              | BOOL   | Whether a door or window sensor is open. A second one's is `Door/Window 2 Open`. |
| Address                       | STRING | The device's Bluetooth address.                                                  |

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

If you have any questions or issues integrating this driver with Control4, you
can file an issue on GitHub:

https://github.com/finitelabs/control4-shelly/issues/new

<a href="https://www.buymeacoffee.com/derek.miller" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" style="height: 60px !important;width: 217px !important;" ></a>

<!-- #endif -->

<!-- #embed-changelog -->
