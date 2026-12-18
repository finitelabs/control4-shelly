<p><img src="https://drivercentral.io/images/companies/61/Shelly/facts-strip-1200x68.png?1796603370249" alt="" width="1200" height="68" /></p>

## Overview

*This software is neither affiliated with nor endorsed by either Control4 or
Shelly.*

Bring Shelly relays, plugs, dimmers, lights, covers, energy meters, sensors and
radiator valves into Control4 as native Control4 devices. The driver connects to
each Shelly directly on the local network, with no cloud service, no Shelly
account and no extra hub, and works with Gen1 to Gen4 Shellys. Changes made at
the wall switch, in the Shelly app or by the device itself show up in Control4
too, and on Gen2 and later Shellys they show up right away.

## Features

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
- Find and Add Shellys, and firmware updates from Composer

## Included drivers

### Shelly

Add one for each Shelly, or let Find and Add Shellys add them. It adds and binds
the drivers below for its lights, covers, valves and BLU devices.

### Shelly Light

A Control4 light for one dimmer, color or tunable white channel of a Shelly.

### Shelly Shade

A Control4 shade for one cover of a Shelly, with a second Shelly Shade for its
slats.

### Shelly Thermostat

A Control4 thermostat for one radiator valve, which a room can use as its
thermostat. It covers a BLU TRV on a BLU Gateway Gen3 and the Gen1 Shelly TRV.

### Shelly BLU

One Shelly BLU Bluetooth button or sensor, heard through the Shellys around it.

## System requirements

- Control4 OS 3.3+
- Shellys on the controller's local network
- For Shelly BLU devices, a Gen2 Pro, Gen3 or Gen4 Shelly with Zigbee off to
  host them. A Gen2 Plus Shelly and the original BLU Gateway can't

## Compatibility

This driver works with the Gen2, Gen3 and Gen4 Shellys and the Gen1 Shellys
listed below.

| Shellys                                                                                           | Supported |
| ------------------------------------------------------------------------------------------------- | --------- |
| Gen2, Gen3 and Gen4 relays, plugs, dimmers, lights, covers, meters and sensors                    | ✅        |
| Gen2 and later battery sensors                                                                    | ✅        |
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
