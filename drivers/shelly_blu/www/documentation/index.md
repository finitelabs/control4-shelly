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

# <span style="color:#4594D1">Shelly BLU</span>

<img alt="Shelly BLU" src="./images/header.png" width="240"/>

______________________________________________________________________

# <span style="color:#4594D1">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4 or Shelly.

One Shelly BLU device, such as a BLU Button, BLU Door/Window, BLU Motion or BLU
H&T, reported by the Shellys that host it. It has the device's button links,
contact sensor, temperature and humidity connections, its events and its
variables. A device added to several Shellys, so each hears it from where it
sits, has one Shelly BLU: every one of those Shellys reports to it, and a press
that several of them hear is acted on once.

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
  - [Events](#events)
  - [Variables](#variables)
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
- One driver per device, however many Shellys hear it, with the Shellys that
  hear it and their signal
- One action adds the device to every Shelly in range

# <span style="color:#4594D1">Installer Setup</span>

Install this driver on the controller with the **Shelly** driver. Add the BLU
device to a Shelly with the Shelly driver's **BLU Device** property, or in the
Shelly app; the Shelly driver then adds a Shelly BLU for the device and binds
it, unless the project has one for the device already. The **Set Up Connected
Devices** action on the Shelly driver does the same on demand. To set one up by
hand, add this driver and bind its **Shelly** connection to the device's
connection on the Shelly driver.

The Shelly BLU knows its device by its Bluetooth address, which the Shelly
driver it is bound to gives it. The binding only sets it up: every Shelly that
hosts the device reports to it, bound or not, and unbound it keeps its address.
**Heard By** lists those Shellys.

For a device that more than one Shelly is in range of, pick
`Add to Shellys in Range` in **Device Specific Actions**: every Shelly looks for
the device for 30 seconds and adds it if it hears it. Press a button on the
device, or open and close it, while they look, so it keeps sending. The Lua tab
says what each Shelly did. A device that encrypts its reports is not added this
way: add it on each Shelly in the Shelly driver's **BLU Device**, with its key.

**Driver Status** reads `Online` while a Shelly that hosts the device can be
reached, and `Offline: no Shelly has the device` once none can, as after the
device is removed from every Shelly or those Shellys' drivers are removed. A
second Shelly BLU for a device that has one already, as setting it up on two
Shellys at once can add, says so in **Driver Status** within a minute and acts
on nothing: remove it. If the first one is removed instead, the second takes
over.

A Shelly BLU never changes device. Bound to another device's connection on a
Shelly driver, it lets that connection go and stays its own device's; the Shelly
driver then sets that device up with a Shelly BLU of its own.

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

#### Bluetooth Address (read-only)

The BLU device's address, given by the Shelly driver this one is bound to.

#### Device Specific Actions

`Add to Shellys in Range` has every Shelly in the project look for the device
for 30 seconds and add it when it hears it, so each one reports it. **Driver
Status** reads `Looking for the device on every Shelly` until each one answers,
and the Lua tab says what each did.

#### Heard By (read-only)

Every Shelly that has the device, by its driver's name, strongest signal first,
each with the signal it last heard the device at.

#### Signal (read-only)

The signal the last Shelly heard the device at, in dBm.

<!-- #ifdef DRIVERCENTRAL -->

## Driver Actions

### Diagnostics Snapshot

Prints a report in the Lua output, and sends it to Finite Labs only while Cloud
Monitoring is Enabled.

<!-- #endif -->

## Connections

### Shelly (consumer)

Binds to a BLU device's connection on the Shelly driver, which gives this driver
the device's address. Each Shelly BLU binds to one.

### Button / Button N (provider, dynamic)

A button link connection for each button the device reports, numbered from 1
when it has more than one. A press sends a tap on the link, and a long press a
press and release, since a BLU button reports a press only once it ends.

### Motion / Window (provider, dynamic)

A contact sensor for a BLU motion sensor, Opened while it sees motion, and for a
BLU door or window sensor, Opened while open.

### Temperature / Humidity (provider, dynamic)

A temperature or humidity connection for each such reading the device gives.

# <span style="color:#4594D1">Programming</span>

## Events

<div style="font-size: small">

| Event                                                                                                | Description                                                                                    |
| ---------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| Pressed / Double Pressed / Triple Pressed / Long Pressed / Long Double Pressed / Long Triple Pressed | Fires for each kind of press a button reports, once per press however many Shellys heard it.   |
| Rotated Left / Rotated Right                                                                         | Fires when a button with a wheel is turned. Each appears once it is first turned.              |
| Opened / Closed                                                                                      | Fires when a door or window sensor opens or closes.                                            |
| Motion Detected / Motion Cleared                                                                     | Fires when a motion sensor sees motion, and when it no longer does.                            |
| Battery Low                                                                                          | Fires when the battery falls to 20% or below, and again only after it has been back above 25%. |

</div>

> **Note:** A device with more than one button names each event after its
> button, as in Button 2 Pressed.

## Variables

<div style="font-size: small">

| Variable                          | Type   | Description                                                                      |
| --------------------------------- | ------ | -------------------------------------------------------------------------------- |
| `Battery`                         | Number | The device's battery in percent.                                                 |
| `Signal`                          | Number | The signal the last Shelly heard it at, in dBm.                                  |
| `Temperature C` / `Temperature F` | Number | The device's temperature. A second reading is numbered, as in `Temperature 2 C`. |
| `Humidity`                        | Number | The device's relative humidity.                                                  |
| `Illuminance`                     | Number | The light level in lux.                                                          |
| `Rotation`                        | Number | The device's tilt in degrees.                                                    |
| `Address`                         | String | The device's Bluetooth address.                                                  |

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
