<!-- Copyright 2026 Finite Labs, LLC. All rights reserved. -->

# <span style="color:#4594D1">Shelly</span>

<img alt="Shelly" src="./images/header.png" width="240"/>

______________________________________________________________________

# <span style="color:#4594D1">Overview</span>

This driver connects Control4 to a Shelly device on the local network. It keeps
a live connection to the device, so changes made from the Shelly app or the
device itself show up at once. A battery Shelly, which sleeps between reports,
reports to the driver when it wakes instead; see
[Battery Shellys](#battery-shellys). A Gen1 Shelly keeps no connection open; see
[Gen1 Shellys](#gen1-shellys).

# <span style="color:#4594D1">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Installer Setup](#installer-setup)
  - [Driver Properties](#driver-properties)
    - [Driver Settings](#driver-settings)
    - [Device Settings](#device-settings)
  - [Driver Actions](#driver-actions)
  - [Connections](#connections)
  - [Battery Shellys](#battery-shellys)
  - [Gen1 Shellys](#gen1-shellys)
  - [BLU Devices](#blu-devices)
- [Programming](#programming)
  - [Events](#events)
  - [Variables](#variables)
  - [Commands](#commands)
- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#4594D1">System Requirements</span>

- Control4 OS 3.3+

> [!IMPORTANT]
> Update the controller to a supported OS before adding the driver.

# <span style="color:#4594D1">Installer Setup</span>

1. Add each Shelly to the Wi-Fi network with the Shelly app.
1. Give each Shelly a fixed IP address, with a DHCP reservation in the router.
1. Add the driver to the project and pick the Shelly in **Device**. For a Shelly
   the search can't see, enter its address in **IP Address** instead.
1. If the Shelly has a password, enter it in **Password**.

**Connection Status** reads `Connected` once the driver reaches the device.

To add the rest of the house's Shellys at once, run **Find and Add Shellys** on
that driver. It adds a driver for each Shelly not yet in the project, named from
the device, in the same room, and points each one at its device. Enter
**Password** on each new driver whose Shelly has one.

A Shelly with lights (a dimmer, or a color or tunable white controller) gets a
**Shelly Light** driver for each light, added and bound once the driver first
reaches the device, in the same room. Install the Shelly Light driver on the
controller first. See [Set Up Lights](#set-up-lights).

A Shelly with a cover (a 2PM in its cover mode, for one) gets a **Shelly Shade**
driver for the cover the same way, and a second one for its slats when slat
control is on and the cover is calibrated. Install the Shelly Shade driver on
the controller first. See [Set Up Shades](#set-up-shades).

The driver follows its Shelly by its MAC address, so a new IP address from the
router is picked up on its own. A reservation still keeps another device from
taking the Shelly's address.

> [!CAUTION]
> Deleting the driver from a project also deletes its bindings and programming.

## Driver Properties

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

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug | 5 - Trace | 6 - Ultra \]

Sets the logging level. Default is `3 - Info`.

> [!TIP]
> To capture a log for a support request:
>
> 1. Set **Log Level** to `5 - Trace`.
> 1. Set **Log Mode** to `Print`.
> 1. Send the output from Composer's Lua tab as described under
>    [Support](#support).

#### Log Mode \[ **_Off_** | Print | Log | Print and Log \]

Sets the logging mode. Default is `Off`.

> [!WARNING]
> `Log` and `Print and Log` write to the controller's log files. Set it back to
> `Off` when you are done.

### Device Settings

#### Device

Lists the Shellys found on the network as `Name (address)`, with the name set on
the device, or its id when it has none. Picking one sets **IP Address** and
makes it this driver's device. The list is filled when the driver starts with
**IP Address** blank, each time **Find and Add Shellys** runs, and each time the
driver looks for its device while the device is offline.

Gen1 relays, dimmers, plugs, RGBW2s, bulbs and battery sensors are listed like
any other Shelly; see [Gen1 Shellys](#gen1-shellys). Other Gen1 models are
listed with `Gen1 not yet supported`. This version of the driver doesn't connect
to them, so picking one changes nothing.

#### IP Address

The Shelly's IP address on the local network, set by **Device** or typed in. A
typed address is for whichever Shelly answers there: the driver takes that
device's MAC address when it connects.

When the device stops answering, the driver looks for it on the network, first
after 30 seconds and then twice as long each time up to every 10 minutes, and
moves **IP Address** to the address it answers at now.

A typed address also makes the driver try an unencrypted connection first again;
see **Encrypted Connection**.

#### Username

Shows only for a Gen1 Shelly. The login name set with its password: `admin`
unless it was changed on the device's web page.

#### Password

The device's password, if one is set in the Shelly app or the device's web page.
Leave it blank for a device without one.

#### BLU Device

Shows only on a Shelly that can host BLU devices. After **Add BLU Devices**,
lists the BLU devices the Shelly found and doesn't have yet. Pick one to add it
to the Shelly; see [BLU Devices](#blu-devices).

#### BLU Key

Shows with **BLU Device**. For a BLU device that encrypts its reports, its key
from the Shelly app, typed before picking the device in **BLU Device**. The
driver clears it as soon as a device is picked, whether the add works or not,
and never writes it to the log.

#### Webhook Port

Shows only for a battery Shelly. The port on the controller that the device's
webhooks call. The driver picks one for each Shelly driver; change it if another
service on the controller uses that port. The driver points its webhooks at the
new port the next time the device wakes. When the port is taken, the driver uses
the next free one of the four after it and shows that one here; when none is
free, **Connection Status** says so.

#### Connection Status (read-only)

Displays the state of the connection to the device:

- `Connected`: the driver has a live connection.
- `Connecting`: the driver is opening the connection.
- `Set the IP Address`: **IP Address** is blank.
- `Password Required`: the device has a password and **Password** is blank.
- `Password Incorrect`: the device refused **Password**. The driver waits for a
  new password before it tries again.
- `Too many failed logins, retrying in 60 seconds`: the device is refusing
  logins for a while after several wrong passwords.
- `Offline, retrying in N seconds`: the device didn't answer. The wait grows up
  to 5 minutes between tries.
- `Sleeping`: a battery Shelly is asleep. The driver keeps its last readings and
  waits for it to report; see [Battery Shellys](#battery-shellys).
- `This Gen1 Shelly (SHIX3-1) isn't supported`: a Gen1 model this version of the
  driver doesn't connect to answers at **IP Address**.
- `A different Shelly (02:00:00:00:C0:DE) answers at this address`: another
  Shelly took the address. The driver stops talking to it and looks for its own
  device on the network.

#### Model (read-only)

Displays the device's model and generation, as the device reports it.

#### Firmware (read-only)

Displays the device's installed firmware version.

#### Firmware Update (read-only)

Displays newer firmware the Shelly offers on the channel **Firmware Channel**
picks, such as `1.7.0 available` or `Beta 1.8.0-beta1 available`, or
`Up to date`. The Shelly checks for new firmware once a day on its own; **Check
for Firmware Update** checks now. While an update runs it shows its progress,
then `Restarting to finish the update`, and a failed update shows the Shelly's
reason until the next check or update.

#### Firmware Channel \[ **_Stable_** | Beta \]

The firmware **Update Firmware** installs. `Beta` takes a beta when the Shelly
offers one newer than its stable firmware, and stable otherwise.

#### CoIoT Peer (read-only)

Shows only for a Gen1 Shelly. Where it sends CoIoT changes: `multicast` when no
peer is set, which is how it comes, or the peer's address. After **Use This
Controller for CoIoT** it shows the new peer followed by `, after a restart`
until the driver reads the device again; see [Gen1 Shellys](#gen1-shellys).

#### Encrypted Connection (read-only)

Displays `Yes` when the driver is connected to the device over an encrypted
connection, and `No` otherwise.

A Shelly that came from the factory with firmware 2.0 or later accepts only
encrypted connections. The driver finds this out on its first connection and
connects over the encrypted one from then on, with nothing to set. It doesn't
check the device's certificate, which Shelly signs itself for each device.

If the device stops answering over the encrypted connection three times in a
row, the driver tries an unencrypted one once, so a device replaced at the same
address, or one that takes unencrypted connections again, is found without
retyping **IP Address**.

#### Signal Strength (read-only)

Displays the device's Wi-Fi signal in dBm, updated as the device reports it.

#### MAC Address (read-only)

Displays the device's hardware address.

#### Device Mode

Shows only on a Shelly with more than one mode, such as a 2PM, which runs as two
switches or as one cover, a 3EM, which meters three phases or three single
circuits, or a Gen1 RGBW2, which runs as one color light or four dimmed ones.
Lists the modes the Shelly has, at the one it runs in. Picking another puts the
Shelly in it: the Shelly restarts, and the driver reads it again and sets up its
connections for the new mode, removing the ones the mode no longer has and
adding Shelly Lights and Shelly Shades for the new ones (see
[Set Up Lights](#set-up-lights) and [Set Up Shades](#set-up-shades)).

> [!WARNING]
> A mode change deletes the Shelly's webhooks and schedules, including any made
> in the Shelly app. Bindings and programming on connections the new mode
> doesn't have are lost with them.

#### Zigbee (read-only)

Shows only on a Shelly that can run Zigbee, such as a Gen4. Displays `On`, with
its network state when the Shelly gives one, or `Off`. While it is on, the
Shelly hosts no BLU devices; see [BLU Devices](#blu-devices).

#### Output N In Use Level / Output N Idle Level

The power in watts above which output N counts as in use, and below which it
counts as idle, for its In Use and Idle events. They show only for an output
that meters power, for outputs 1 to 4. Both at 0, the default, turn the events
off. One left at 0 takes the other's value, and an Idle level above the In Use
level is taken as the In Use level. Between the two levels an output stays as it
was, so a load that hovers near one level doesn't fire the events over and over.

## Driver Actions

### Find and Add Shellys

Searches the network and adds a driver, in this driver's room, for each Gen2,
Gen3 or Gen4 Shelly the project doesn't have yet. A Shelly counts as in the
project when a Shelly driver shows its MAC address or has its IP address. Each
new driver is named from the device, or from its model and the end of its MAC
address, and gets the device's IP address. The drivers are added one at a time,
a few seconds apart; the Lua tab shows how many were added.

Nothing is ever added unless this action is run.

### Add BLU Devices

Has the Shelly look for BLU devices nearby for 30 seconds. Press each device's
button during that time so it sends a report. The Lua tab then says how many it
found, and **BLU Device** lists them. A Shelly that can't host BLU devices says
so instead.

### Refresh Device

Reads the device's full status again, or reconnects if the driver is not
connected.

### Set Up Lights

Gives each of the Shelly's lights a Shelly Light driver, bound to its Light
connection. A connection already bound is left alone. One bound to nothing gets,
in order: the Shelly Light it was bound to before, a Shelly Light in this room
bound to nothing, or a new one, added in this room and named after this driver
and the light. A Shelly with one light gives its Shelly Light this driver's
name.

The driver runs this on its own when it first learns the Shelly's lights, and
again when they change, such as after a new device mode in the Shelly app. Run
it by hand after unbinding or deleting a Shelly Light. The Lua tab shows what it
did. A Shelly Light whose light is gone stays in the project, unbound.

### Set Up Shades

Gives each of the Shelly's covers a Shelly Shade driver, bound to its Shade
connection, and a second one bound to its Shade Tilt connection when the cover
has slat control on and is calibrated. It picks each Shelly Shade the way
[Set Up Lights](#set-up-lights) picks a Shelly Light, and names it after this
driver and the shade; a Shelly with one shade gives it this driver's name.

The driver runs this on its own when it first learns the Shelly's covers, and
again when they change, such as after switching a 2PM to its cover mode or
turning slat control on in the Shelly app, or when a cover is calibrated. Only
one setup runs at a time: lights and shades that change together are set up one
after the other, and a setup asked for while another runs follows it. Run it by
hand after unbinding or deleting a Shelly Shade. A Shelly Shade whose cover is
gone stays in the project, unbound.

### Set Up BLU Devices

Gives each of the Shelly's BLU devices a Shelly BLU driver, unless the project
has one for the device already, as when another Shelly hosts it too: that one is
kept, and is bound to this driver's BLU connection if no Shelly driver is bound
to it. A new Shelly BLU is added in this room, named after the device.

The driver runs this on its own when it first learns the Shelly's BLU devices,
and again when they change, such as after **Add BLU Devices**. Run it by hand
after deleting a Shelly BLU.

### Calibrate

Has each of the Shelly's covers learn its travel: the motor runs the cover to
one end and back, and the cover has a position once it is done. A cover that has
never been calibrated opens, closes and stops, but can't be sent to a level. The
Shelly Shade's own **Calibrate** action calibrates just its cover.

> [!WARNING]
> The cover moves end to end while it calibrates. Make sure nothing is in its
> way.

### Check for Firmware Update

Has the Shelly ask for new firmware now, and shows what it finds in **Firmware
Update**.

### Update Firmware

Checks for new firmware, then has the Shelly install the newest on **Firmware
Channel**. The Shelly restarts once the update is in, and the driver reconnects
and shows the new version in **Firmware**. The Lua tab and **Firmware Update**
show its progress. Nothing happens when the Shelly offers nothing newer.

The driver never updates a Shelly unless this action is run.

### Restart Device

Restarts the Shelly. The driver reconnects once it is back.

### Use This Controller for CoIoT

For a Gen1 Shelly: makes this controller the device's CoIoT peer, so it reports
changes at once. Run **Restart Device** afterwards; the device takes the peer
only when it restarts. The device then stops multicasting CoIoT, so other
systems reading it, such as home automation hubs, lose its pushed changes. On
any other Shelly this action does nothing. See [Gen1 Shellys](#gen1-shellys).

## Connections

The driver adds a connection for each output and input the Shelly has, once it
first reaches the device, and keeps them in step with the device: renaming an
output or input in the Shelly app renames its connection, and one the device no
longer has is removed. Bindings stay in place through a rename. Each is named
from the device's name for it, or by its number, from 1, when it has none.

### Output N (relay)

A relay connection for each output. A relay driver bound to it can turn the
output on or off, toggle it, or pulse it; the pulse uses the device's own timer,
so the output turns back off even if the controller restarts meanwhile. The
connection shows a change at once and puts it back if the Shelly refuses it.
While the Shelly is offline a command is not sent, and the connection keeps
showing the output's last known state.

An output whose input is set to Detached in the Shelly app is still a relay
here.

### Input N (contact sensor)

A contact sensor connection for each input set to Switch in the Shelly app,
Closed while the input is on.

### Input N Button (button link)

A button link for each input set to Button in the Shelly app. Bind it to a
keypad button's link, or to anything that takes one, and a press acts as a press
of that button: a tap as a tap, a long press as a hold until release.

Changing an input's type in the Shelly app swaps its connection for the new
type's. Count and analog inputs get no connection; their readings go to
variables instead.

### Light N (Shelly Light)

A connection for each light, which a Shelly Light driver binds to (see
[Set Up Lights](#set-up-lights)). A dimmer channel, a color channel, a color
channel with white, and a tunable white channel are each one light. On a device
in its color plus tunable white mode, the color and white channels are one
light: picking a color lights the color channels, picking a white lights the
white channels.

On a color channel with white, Control4 drives the color channels only: picking
a color turns the white channel off. A light lit by its white channel alone,
from the Shelly app, shows as white in Control4.

The Shelly Light is a Control4 light with brightness, color and color
temperature as the light has them, ramps, presets, Dim-To-Warm, scenes and
button links, and its own documentation covers it.

### Shade N / Shade N Tilt (Shelly Shade)

A Shade connection for each cover, and a Shade Tilt connection for each cover
with slat control on that is calibrated, which a Shelly Shade driver binds to
(see [Set Up Shades](#set-up-shades)). Each is named from the device's name for
the cover, or Shade 1, Shade 2 and so on when it has none. The Shelly Shade on a
Shade connection raises and lowers the cover; the one on a Shade Tilt connection
turns its slats. Turning slat control off, or a cover losing its calibration,
removes the Shade Tilt connection, since an uncalibrated cover can't turn its
slats.

The Shelly Shade is a Control4 blind, and its own documentation covers it.

### BLU device (Shelly BLU)

A connection for each BLU device the Shelly hosts, named as the Shelly app names
the device, or BLU 1, BLU 2 and so on when it has none, which a Shelly BLU
driver binds to (see [Set Up BLU Devices](#set-up-blu-devices)). It gives the
Shelly BLU the device's address. A device on several Shellys is bound on one of
them; the others report to the same Shelly BLU without a binding.

### Temperature / Humidity (temperature and humidity values)

A temperature connection for each temperature sensor and a humidity connection
for each humidity sensor, for a thermostat or anything else that takes a
temperature or humidity reading. Each is numbered by its place on the device:
the device's own sensors count from 1, and add-on sensors count from 1 again
from the first add-on slot, taking the next free number when the device's own
already has it. Number 1 is plain Temperature or Humidity, and the others are
Temperature 2, Temperature 3 and so on, so an add-on never renames the device's
own. An add-on alone in its second slot is Temperature 2, and removing one
add-on can renumber another's variables; its connection stays the same. A
connection tells its reading when it is bound, when it is asked, and when the
reading changes by 0.1 or more. While a sensor can't read, such as an unplugged
add-on, it has no reading: its variables are removed and its connection tells
nothing until it reads again.

### Flood (contact sensor)

A contact sensor connection for each flood sensor, Opened while it detects water
and Closed while it is dry. A second flood sensor is Flood 2.

### Door/Window (contact sensor)

A contact sensor connection for a Gen1 Door/Window 2, Opened while the door or
window is open and Closed while it is shut.

### Motion (contact sensor)

A contact sensor connection for a Gen1 Motion, Opened while it detects motion
and Closed once it no longer does.

### Zone N (contact sensor)

A contact sensor connection for each presence zone, numbered from 1, Opened
while someone is in the zone and Closed while it is empty.

## BLU Devices

A Gen2 Pro, Gen3 or Gen4 Shelly on its standard firmware can host Shelly BLU
devices: buttons, door and window sensors, motion sensors and H&T sensors. A
Gen2 Plus Shelly, the original BLU Gateway and a Gen4 Shelly in Zigbee mode
can't. For a Gen4, **Zigbee** shows which it is, and **Add BLU Devices** says
when Zigbee is in the way.

To add one, run **Add BLU Devices**, press the device's button, then pick it in
**BLU Device**. For a device that encrypts its reports, type its key in **BLU
Key** first. Devices added in the Shelly app show up the same way.

Each BLU device gets a **Shelly BLU** driver of its own, which has its button
links, sensor connections, events and variables; the Shelly BLU documentation
covers them. The driver adds it on its own (see
[Set Up BLU Devices](#set-up-blu-devices)) and binds it to the device's
[BLU connection](#blu-device-shelly-blu). A device added to more than one
Shelly, so each can hear it from where it sits, still has one Shelly BLU: every
Shelly that hosts the device reports to it, and a press that several of them
hear is acted on once. Removing a device from a Shelly, or the Shelly's driver,
leaves its Shelly BLU in the project; it shows offline once no Shelly has the
device.

A BLU button can also be linked straight to the Shelly's outputs in the Shelly
app. The Shelly acts on those links itself, and the driver leaves them alone:
the Lua tab says how many there are, since they can work against programming on
the same outputs.

## Battery Shellys

A battery Shelly, such as the H&T Gen3 or the Flood Gen4, sleeps between reports
and can't keep a connection open. The driver tells one apart the first time it
connects, then:

- shows `Sleeping` in **Connection Status** while the device sleeps, without
  retrying, and keeps showing its last readings;
- listens on **Webhook Port** for the device's reports;
- while the device is awake, sets one webhook on it for each reading and alarm
  it reports, each pointing at the controller and carrying a key the driver
  makes for itself. Their names start with `c4-` and the driver's device ID. The
  driver adds, changes or removes only webhooks with both that name and its key,
  never one set in the Shelly app or by another controller, and stays within the
  device's 10 webhooks;
- when a webhook with its key arrives, updates the readings, fires the events,
  and connects to read the device's full status while it is still awake. The
  driver refuses a report without its key.

To add a battery Shelly, wake it first: press its button, then pick it in
**Device** or type its **IP Address** while it is awake. Press the button again
after changing **Webhook Port** or the device's profile, or wait for its next
report, so the driver can set its webhooks. The driver keeps listening on the
old port until it has moved them.

A report with the driver's key from a new address means the device moved: the
driver sets **IP Address** to it and connects there. An **IP Address** that
holds a host name is kept. If the controller's address changes, the device's
webhooks still point at the old one: press the device's button, then **Refresh
Device** while it is awake, so the driver can point them at the new one.

## Gen1 Shellys

The driver connects to these Gen1 models: Shelly 1, Shelly 1PM, Shelly 2.5 (in
relay or roller mode), Dimmer 2, Plug S, RGBW2 (in color or white mode), Duo,
Duo RGBW and Vintage, and the battery sensors H&T, Flood, Door/Window 2, Button1
and Motion (see [Gen1 Battery Shellys](#gen1-battery-shellys)). Each gets the
same connections, variables and events as a Gen2 device with the same outputs,
inputs, cover or light. Pick one in **Device** or type its **IP Address**; the
driver asks the device which generation it is, and asks again if a device of the
other generation later answers at that address. If its login name isn't `admin`,
enter it in **Username**.

A Gen1 Shelly keeps no connection open, so the driver hears of changes in three
ways, and reads the device again on each:

- **CoIoT.** A Gen1 Shelly sends a short message on every change. With no peer
  set, which is how it comes, it multicasts these messages, and other systems
  such as home automation hubs may read them. The driver never changes that on
  its own, nor a peer that points at another host. To have the device send to
  this controller instead, run **Use This Controller for CoIoT**, then **Restart
  Device** once: the device takes a new peer only when it restarts. The device
  then stops multicasting, so other systems reading it lose its pushed changes.
  If the driver's own port changes later, it moves its peer to the new port.
  **CoIoT Peer** shows where the device sends.
- **Action URLs.** When no CoIoT message arrives within 2 minutes of connecting,
  the driver puts its own URL in each of the device's button and output actions
  that has none, pointing at the controller and carrying the driver's key. When
  the controller's address or port changes, the driver updates its own URLs. An
  action with any other URL in it, set by an installer or another system, is
  left as it is. Firmware older than 1.8.0 has no action URLs. The driver's URLs
  stay on the device after the driver is removed; to clear them, open the
  device's web page, go to **Actions**, and empty each URL that points at the
  controller.
- **Reading the device** every 30 seconds, and every second while a cover moves.

A Gen1 input's presses are read from the device's count of them, so a single,
double, triple and long press each fire their event once the device reports the
press. Holding a button fires Long Pressed on release, not while held.

Gen1 lights get a Shelly Light each, as a Gen2 light does (see
[Set Up Lights](#set-up-lights)):

- **RGBW2 in color mode:** one color light. Its level is the device's gain.
- **RGBW2 in white mode:** four dimmed lights, one per channel.
- **Duo:** a tunable white from 2700 K to 6500 K.
- **Duo RGBW:** a color light in color mode, and a tunable white from 3000 K to
  6500 K in white mode.
- **Vintage:** a dimmed light.

On a color light, setting a color turns its white channel off. If the device's
mode is changed in the Shelly app, the driver reads its settings again and swaps
its Shelly Lights to match.

**Device Mode** switches the RGBW2 and the Duo RGBW between color and white.
Gen1 lights fade for at most 5 seconds; a longer fade is cut to 5 seconds. A
light effect started in the Shelly app isn't shown.

**Encrypted Connection** stays `No`: Gen1 Shellys have none.

### Gen1 Battery Shellys

The H&T, Flood, Door/Window 2 and Button1 sleep between reports, so the driver
can read them only while they are awake. They get:

- **H&T:** Temperature and Humidity connections and variables.
- **Flood:** a Flood connection, Flood Detected and Flood Cleared, and
  Temperature.
- **Door/Window 2:** a Door/Window connection, Door/Window Opened and
  Door/Window Closed, Temperature, and **ILLUMINANCE**.
- **Button1:** an Input 1 Button link and the Input 1 press events: single,
  double, triple and long.

Each shows **BATTERY** and fires Battery Low as a Gen2 battery Shelly does (see
[Battery Shellys](#battery-shellys)), but these update only when the driver
reads the device while it is awake: an action URL call carries no battery level.
Each shows `Sleeping` in **Connection Status** while asleep, keeping its last
readings across restarts.

To add one, wake it first: press its button (on the Door/Window 2, open or close
it; on the H&T, open the case and press the button inside), then pick it in
**Device** or type its **IP Address** while it is awake. The driver reads it,
listens on **Webhook Port**, and points each of its report and sensor actions
that has no other URL at the controller: **report_url** on the H&T, Flood and
Door/Window 2, **open_url** and **close_url** on the Door/Window 2,
**flood_detected_url** and **flood_gone_url** on the Flood, and the four push
actions on the Button1. Each URL carries the driver's key and names its action.
An action with a URL set by an installer or another system is left as it is, and
a report without the driver's key is refused.

When the device wakes and calls one of these URLs, the driver takes the readings
the call carries, fires its events, and reads the device while it may still be
awake. A Button1 press told by its action fires once, not again when the read
counts it. A call with the driver's key from a new address moves **IP Address**
there, unless it holds a host name. If the controller's address or **Webhook
Port** changes, wake the device again so the driver can move its URLs. The
driver never sets the CoIoT peer of a battery Shelly unless **Use This
Controller for CoIoT** runs.

The Motion stays on Wi-Fi, so it connects like a powered Gen1 Shelly: a Motion
connection, Motion Detected and Motion Cleared, **ILLUMINANCE** and **BATTERY**,
and, when no CoIoT message reaches the controller, its **motion_on** and
**motion_off** actions pointed at it, as with a powered Gen1 Shelly's actions.

Not shown yet: the Door/Window 2's tilt and vibration, the Motion's tamper and
vibration alarms, the Motion 2's temperature, and the first Door/Window
(SHDW-1).

# <span style="color:#4594D1">Programming</span>

## Events

### Connected

Fires when the driver connects to the Shelly, at start and after every
reconnect, including each time a battery Shelly wakes.

### Lost Connection

Fires when the driver loses its connection to the Shelly. A battery Shelly going
to sleep doesn't fire it.

### Firmware Update Available

Fires when the Shelly offers firmware newer than it runs, on the channel
**Firmware Channel** picks, that it didn't offer before. An offer the driver
finds when it starts doesn't fire it, and neither does changing **Firmware
Channel**. **Check for Firmware Update** and **Update Firmware** both ask the
Shelly for new firmware first, so either can fire it; with **Update Firmware**
it fires just before the update starts.

### Output N On / Output N Off

Fire when the Shelly reports that an output turned on or off, from any source. A
command the Shelly refuses, or one sent while it is offline, fires neither. The
state the driver reads when it connects is not a change, so it fires neither.

### Input N Pressed / Released / Double Pressed / Triple Pressed / Long Pressed

Fire for an input set to Button: Pressed when it goes down, Released when it
comes up, Double Pressed and Triple Pressed for two or three quick presses, and
Long Pressed once it has been held. A double press also fires Pressed and
Released for each press.

### Output N In Use / Output N Idle

Fire for an output that meters power: In Use when its power rises above Output N
In Use Level, Idle when it falls below Output N Idle Level. The first reading
after the driver connects only learns whether the output is in use, so it fires
neither. Changing either level decides again from the last reading, also without
firing either.

### Flood Detected / Flood Cleared

Fire when a flood sensor detects water, and when it is dry again.

### Door/Window Opened / Door/Window Closed

Fire when a Gen1 Door/Window 2 opens, and when it closes.

### Motion Detected / Motion Cleared

Fire when a Gen1 Motion detects motion, and when it no longer does.

### Zone N Occupied / Zone N Vacant

Fire when someone enters an empty presence zone, and when the last one leaves.

### Battery Low

Fires when the battery falls to 20% or below. It fires again only after the
battery has been back above 25%, so one that wavers around 20% fires once.

The sensor events fire for each change the driver sees, including one found when
it reconnects, the same as the contact connections' own Opened and Closed. The
driver keeps each sensor's last state across a restart, so a change reported
before it reaches the device again, such as a battery Shelly's alarm, fires as
usual. Only the first state of a sensor the driver has never heard is not a
change, so it fires nothing.

Output, input and sensor events are named the way their connections are, and
keep their place in programming through a rename.

## Variables

### OUTPUT_N_STATE (boolean)

Whether output N is on.

### OUTPUT_N_POWER / OUTPUT_N_VOLTAGE / OUTPUT_N_CURRENT (number)

The power in watts, to 0.1 W, the voltage in volts and the current in amps of
output N, for an output that meters power.

### OUTPUT_N_ENERGY / OUTPUT_N_RETURNED_ENERGY (number)

The energy output N has used, and on a device that measures it the energy
returned to the grid, in kWh, as the device counts them.

### OUTPUT_N_IN_USE (boolean)

Whether output N is in use, by its Output N In Use Level and Output N Idle
Level, for outputs 1 to 4. It changes with the In Use and Idle events, and is
absent while both levels are 0.

Each power variable changes only when its rounded value does. An output that
doesn't meter power has none of them, and one that stops metering loses them.

### COUNTER_N (number)

The total count of input N, for an input set to Count in the Shelly app.

### INPUT_N_PERCENT (number)

The reading of input N in percent, for an input set to Analog in the Shelly app.

### TEMPERATURE_C / TEMPERATURE_F (number)

The temperature in °C and °F, to 0.1°. A second sensor's are TEMPERATURE_2_C and
TEMPERATURE_2_F, and so on.

### HUMIDITY (number)

The relative humidity in percent, to 0.1%. A second sensor's is HUMIDITY_2.

### ILLUMINANCE (number)

The light level in lux, for a device that reports lux.

### ZONE_N_OBJECTS (number)

The number of people in presence zone N.

### BATTERY (number)

The battery's charge in percent, for a device with a battery.

### SIGNAL (number)

The Wi-Fi signal in dBm.

Each sensor variable changes only when its rounded value does, and one the
device no longer reports is removed.

### METER_PHASE_P_POWER / METER_PHASE_P_APPARENT_POWER (number)

On a three-phase meter, such as a Pro 3EM or a 3EM set to three-phase, the
active power in watts and the apparent power in VA of phase P (A, B or C), to
0.1.

### METER_PHASE_P_VOLTAGE / METER_PHASE_P_CURRENT (number)

The voltage in volts, to 0.1 V, and the current in amps, to 0.001 A, of phase P.

### METER_PHASE_P_POWER_FACTOR / METER_PHASE_P_FREQUENCY (number)

The power factor of phase P, to 0.01, and its frequency in Hz, to 0.1 Hz.

### METER_PHASE_P_ENERGY / METER_PHASE_P_RETURNED_ENERGY (number)

The energy phase P has used, and the energy it has returned to the grid, in kWh,
as the meter counts them.

### METER_TOTAL_POWER / METER_TOTAL_APPARENT_POWER / METER_TOTAL_CURRENT (number)

The three phases' power, apparent power and current together.

### METER_NEUTRAL_CURRENT (number)

The current on the neutral in amps, for a meter that measures it.

### METER_TOTAL_ENERGY / METER_TOTAL_RETURNED_ENERGY (number)

The energy all three phases have used and returned, in kWh.

A second three-phase meter's variables start METER_2\_ instead of METER\_.

### CHANNEL_N_POWER / CHANNEL_N_APPARENT_POWER / CHANNEL_N_VOLTAGE / CHANNEL_N_CURRENT (number)

On a single-circuit meter, such as a Pro EM, an EM Mini or a 3EM set to
monophase, the active power in watts, the apparent power in VA, the voltage in
volts and the current in amps of channel N, rounded as for a phase.

### CHANNEL_N_POWER_FACTOR / CHANNEL_N_FREQUENCY (number)

The power factor and frequency of channel N.

### CHANNEL_N_ENERGY / CHANNEL_N_RETURNED_ENERGY (number)

The energy channel N has used and returned, in kWh.

Each meter variable changes only when its rounded value does. One the meter
stops giving, as it does for a reading it can't take, is removed, and so are a
meter's variables when the device no longer has it, as after a change between
three-phase and monophase.

## Commands

### Turn Output On / Turn Output Off / Toggle Output

Switch an output, by its number from 1.

### Turn Output On For

Turns an output on, then off again after the seconds given. The Shelly keeps the
timer.

# <span style="color:#4594D1">Support</span>

If you have any questions or issues, you can file an issue on GitHub:

https://github.com/finitelabs/control4-shelly/issues/new

> Include the driver version and the controller's OS version in the issue.

# <span style="color:#4594D1">Changelog</span>

<!--
Template for a new release entry (copy below the heading, fill in, uncomment):

## v[Version] - YYYY-MM-DD

### Added
- Added

### Fixed
- Fixed

### Changed
- Changed

### Removed
- Removed
-->

## Unreleased

### Added

- Added a live connection to a Shelly Gen2, Gen3 or Gen4 device by its IP
  address, with the device's password when it has one.
- Added Connection Status, Model, Firmware, Encrypted Connection, Signal
  Strength and MAC Address properties.
- Added Connected and Lost Connection events.
- Added the Refresh Device action.
- Added the Device property, which lists the Shellys found on the network and
  sets IP Address to the one picked.
- Added the Find and Add Shellys action, which adds a driver for each Shelly not
  yet in the project, in the same room.
- Added following the Shelly by its MAC address when its IP address changes.
- Added a relay connection, On and Off events and an OUTPUT_N_STATE variable for
  each output.
- Added a contact sensor connection for each input set to Switch.
- Added a COUNTER_N variable for each input set to Count, and an INPUT_N_PERCENT
  variable for each input set to Analog.
- Added a button link connection and Pressed, Released, Double Pressed, Triple
  Pressed and Long Pressed events for each input set to Button.
- Added the Turn Output On, Turn Output Off, Toggle Output and Turn Output On
  For commands.
- Added OUTPUT_N_POWER, OUTPUT_N_VOLTAGE, OUTPUT_N_CURRENT, OUTPUT_N_ENERGY and
  OUTPUT_N_RETURNED_ENERGY variables for each output that meters power.
- Added the Output N In Use Level and Output N Idle Level properties, In Use and
  Idle events, and an OUTPUT_N_IN_USE variable for each output that meters
  power.
- Added variables for energy meters: per-phase and total power, apparent power,
  voltage, current, power factor, frequency and energy, used and returned, on a
  three-phase meter, and the same per channel on a single-circuit meter.
- Added reading the Shelly's settings again when they change, so connections
  follow renamed, added, removed and retyped outputs and inputs.
- Added the Shelly Shade driver, a Control4 blind for each Shelly cover and for
  its slats, with the Set Up Shades and Calibrate actions.
- Added encrypted connections to Shellys that accept only those, as units that
  ship with firmware 2.0 or later do. The driver finds this out on its own and
  remembers it.
- Added BLU devices through a Gen2 Pro, Gen3 or Gen4 Shelly: the Add BLU Devices
  action and the BLU Device and BLU Key properties to add one, and the Set Up
  BLU Devices action.
- Added the Shelly BLU driver, one per BLU device, which the Shelly driver adds
  and binds on its own: a button link and press events for each button, contact
  sensor connections for door, window and motion sensors, temperature and
  humidity connections, Battery Low, and variables for battery, signal, light
  level and rotation. Every Shelly that hosts the device reports to its one
  Shelly BLU, a press heard by several is acted on once, and Last Host shows
  which Shelly heard it last.
- Added firmware updates: the Firmware Update and Firmware Channel properties,
  the Check for Firmware Update and Update Firmware actions, and the Firmware
  Update Available event. The driver updates a Shelly only when Update Firmware
  runs.
- Added the Restart Device action.
- Added the Device Mode property, which puts a Shelly with modes, such as a 2PM
  or a 3EM, in another mode and sets up its connections for it.
- Added the Zigbee property for a Shelly that can run Zigbee, which hosts no BLU
  devices while it does.
- Added Gen1 Shellys: the Shelly 1, 1PM, 2.5 (relay and roller), Dimmer 2 and
  Plug S, with their outputs, inputs, buttons, roller and light, power metering,
  firmware updates, Restart Device and Device Mode. The driver tells a Gen1
  device apart on its own, hears of its changes through action URLs it sets only
  where none is set, or over CoIoT once this controller is the device's peer,
  and reads it again every 30 seconds. Find and Add Shellys adds them too. The
  action URLs stay on the device after the driver is removed.
- Added Gen1 lights: the RGBW2 in color and white modes, the Duo, the Duo RGBW
  and the Vintage, each with a Shelly Light, and Device Mode between color and
  white.
- Added Gen1 battery sensors: the H&T, Flood, Door/Window 2 and Button1, read
  when they wake and call the driver's action URLs, with Sleeping while they
  sleep, and the Motion. They get the same temperature, humidity, flood and
  battery connections, variables and events as a Gen2 sensor, a Door/Window
  connection and events for the Door/Window 2, a Motion connection and events
  for the Motion, and button presses for the Button1.
- Added the Username property, for a Gen1 Shelly whose login name was changed.
- Added the Use This Controller for CoIoT action and the CoIoT Peer property for
  a Gen1 Shelly. The driver never takes a device off CoIoT multicast on its own,
  as other systems may read it.
