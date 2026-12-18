<p><img src="https://drivercentral.io/images/companies/61/Shelly/facts-strip-1200x68.png?1796603370249" alt="" width="1200" height="68" /></p>

## Overview

*This software is neither affiliated with nor endorsed by either Control4 or
Shelly.*

Bring Shelly relays, plugs, dimmers, lights, covers, energy meters, sensors and
radiator valves into Control4 as native Control4 devices. The driver connects to
each Shelly directly on the local network, with no cloud service, no Shelly
account and no extra hub, and works with every generation from the original Gen1
devices to the newest Gen4. Changes made at the wall switch, in the Shelly app
or by the device itself show up in Control4 too, and on Gen2 and later Shellys
they show up right away.

Run Find and Add Shellys once and the driver adds a Shelly driver for every
Shelly it finds on the network, each named from the device. Each one then sets
up the rest. It adds and binds a Control4 light for each dimmer, color or
tunable white channel, a shade for each cover, a thermostat for each radiator
valve, and a driver for each Shelly BLU Bluetooth device added to it.

## Features

- Fully local control of Gen1 to Gen4 Shellys, with no cloud service or hub, and
  an encrypted connection on Shellys that offer one
- Native Control4 lights with ramps, full color and tunable white, and keypad
  button links with LEDs that follow the light
- Native Control4 shades with slat tilt and calibration from Composer, and
  Control4 thermostats for Shelly radiator valves
- Relays, inputs and buttons as Control4 connections, with single, double,
  triple and long press events for Control4 programming
- Power and energy metering, three-phase meters included, with In Use and Idle
  events for each output
- Flood, door and window, motion, presence, smoke and gas sensors as
  connections, variables and events, and temperature and humidity as connections
  and variables
- Shelly BLU buttons and sensors heard through every Shelly in range that can
  host them, with one driver per device however many hear it
- Find and Add Shellys, firmware updates from Composer, and automatic driver
  updates for the whole suite

## Included drivers

### Shelly

Add one for each Shelly, or let Find and Add Shellys add them. It connects to
the device and adds and binds the drivers below for its lights, covers, valves
and BLU devices.

- Relays, inputs and buttons as Control4 connections, with events and variables
- Power, energy and three-phase metering
- Sensor readings, and battery Shellys that sleep between reports
- The device's virtual components as variables Control4 programming can set
- Firmware checks and updates, device modes and restarts from Composer, with
  update and restart commands for Control4 programming

### Shelly Light

A Control4 light for one dimmer, color or tunable white channel of a Shelly.

- On, off and level, with ramps the light runs itself. The Gen1 RGBW, Bulb and
  first Vintage change at once
- Full color and tunable white on a light that has them
- Keypad button links with LEDs that follow the light
- Power and energy variables on a Shelly that meters its lights
- Calibration from Composer or Control4 programming, on a dimmer that learns its
  load

### Shelly Shade

A Control4 shade for one cover of a Shelly, with a second Shelly Shade for its
slats.

- Open, close, stop and set a level
- Slat tilt as its own shade
- Power and energy variables on a Shelly that meters its covers
- Calibration from Composer or Control4 programming
- Reverse Direction for a motor wired the other way

### Shelly Thermostat

A Control4 thermostat for one radiator valve. It covers a BLU TRV on a BLU
Gateway Gen3 and the Gen1 Shelly TRV.

- The room temperature the valve reads, on the thermostat and on a Temperature
  connection
- The heat setpoint, in Celsius or Fahrenheit as Navigator shows it
- A room can use the valve as its thermostat
- Valve position and battery as variables
- Start and stop a boost from Control4 programming
- Calibration from Composer or Control4 programming

### Shelly BLU

One Shelly BLU Bluetooth button or sensor, heard through the Shellys around it.

- Single, double, triple and long presses as events, and a button link for each
  button
- Motion and door or window sensors as contact sensors
- Temperature, humidity, illuminance and battery readings
- One driver per device, however many Shellys hear it, with each Shelly's signal
- One action adds the device to every Shelly in range

## System requirements

- Control4 OS 3.3+
- Shelly devices on the controller's local network, each with a fixed IP address
  from a DHCP reservation
- For Shelly BLU devices, a Gen2 Pro, Gen3 or Gen4 Shelly with Zigbee off to
  host them. A Gen2 Plus Shelly and the original BLU Gateway can't

## Compatibility

The driver supports the Shellys below.

| Shellys                                                                                           | Supported |
| ------------------------------------------------------------------------------------------------- | --------- |
| Gen2, Gen3 and Gen4 relays, plugs, dimmers, lights, covers, meters and sensors                    | ✅        |
| Gen2 and later battery sensors, and the Plus Smoke                                                | ✅        |
| Virtual components on Gen2 Pro, Gen3 and Gen4                                                     | ✅        |
| Gen1 Shelly 1, 1PM, 1L, 2, 2.5, 4Pro, Plug, Plug E, Plug S, Plug US, i3, Uni and Air              | ✅        |
| Gen1 Dimmer, Dimmer 2, RGBW, RGBW2, Bulb, Duo, Duo RGBW and Vintage                               | ✅        |
| Gen1 EM and 3EM                                                                                   | ✅        |
| Gen1 H&T, Flood, Door/Window, Door/Window 2, Smoke, Button1, Motion, Motion 2, Sense, Gas and TRV | ✅        |
| Shelly BLU buttons, and BLU door and window, motion, temperature and humidity sensors             | ✅        |
| BLU TRV, through a BLU Gateway Gen3                                                               | ✅        |
| Cameras and circuit breakers                                                                      | ❌        |
| The Gen1 Sense's IR blaster                                                                       | ❌        |
| The Wall Display's thermostat                                                                     | ❌        |
