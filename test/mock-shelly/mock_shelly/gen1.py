"""One Gen1 device: /shelly, /status, /settings, /relay, /roller, /light, /color, /white, /ota,
/settings/actions and /reboot, with HTTP Basic auth and modes.

From https://shelly-api-docs.shelly.cloud/gen1/: /shelly never needs auth; when auth is on,
everything else does. A device with modes (the 2.5's relay and roller, the RGBW2's color and
white) changes mode with /settings?mode=, which reboots it. Its CoIoT peer takes effect at the
next restart; once set, each status change is sent there as a CoIoT datagram.

A profile may say a device has no CoIoT settings (coiot: false, as the Plug), that its relay takes only
some turns (relay_turns, as the 3EM's on and off), that its lights take no fade (no_transition) or answer
only at /light (light_routes_only, as the first RGBW).

A device whose /settings has calibrated, as the Dimmer 2's does, learns its load when asked with
/settings?calibrate=1. A run lasts 125 seconds. /status shows calib_running 1 from a second after the request,
with calib_progress 0 until ten seconds in and then rising from 50 to 93. As the run ends, calibrated is true,
calib_progress 100 and calib_running 0 in one step, and the light is off at brightness 10. calibrate=0 forgets
the calibration, calibrate_cancel=1 stops a run, and a run on a calibrated device forgets what was learned as it
starts; those three are the mock's own reading of the parameters, not behaviour taken from a device.

A roller travels end to end in the profile's cover_travel_s seconds (at once at 0), as the 2.5 does: sent to a
level it gives that level as current_pos from the start, opened or closed it goes on giving its last position,
and where it turns or stops it gives where that was. last_direction is the last finished move's.

A battery device (the H&T, Flood, Door/Window, Smoke and Button1) sleeps and answers nothing while it does. It
wakes on a change, calls the URLs of each enabled action the change stands for, then sleeps again. Its
report_url call carries its readings after a ? of its own, added to the URL it was given even when that
URL has a query already.
"""

import base64
import copy
import json
import re
import time
from urllib.parse import quote, unquote_plus

from .components import deep_merge


class Gen1Device:
    def __init__(self, profile, clock=time.monotonic, wall=time.time):
        self.profile = profile
        self.clock, self.wall = clock, wall
        self.gen = 1
        self.type = profile["type"]
        self.mac = profile["mac"].upper()
        self.fw = profile.get("fw", "20230913-112003/v1.14.0-gcb84623")
        self.ip = profile.get("ip", "192.0.2.20")
        self.name = profile.get("name")
        self.battery = bool(profile.get("battery"))
        self.modes = profile.get("modes")
        self.mode = profile.get("mode")
        self.credentials = None
        if profile.get("password") is not None:
            self.set_password(profile["password"])
        self.asleep = False
        self.gas_muted = False
        self.self_test_at = None
        # Whether the device learns its load, whether it has, and when a run of it started.
        self.calibrates = "calibrated" in (profile.get("settings") or {})
        self.calibrated = bool((profile.get("settings") or {}).get("calibrated"))
        self.calibrate_at = None
        # How many times a TRV was asked to calibrate.
        self.trv_calibrations = 0
        # A roller's travel time, and the move each is on, by index.
        self.travel_s = float(profile.get("cover_travel_s", 0))
        self.runs = {}
        self.boot_at = clock()
        self.reboot_requests = []
        self.next_mode = None
        self.status_extra = {}
        self.coiot_peer = profile.get("coiot_peer", "")
        # The peer the device sends to, which a restart takes from coiot_peer.
        self.coiot_live = self.coiot_peer
        self.actions = copy.deepcopy(profile.get("actions") or {})
        # Newer firmware lists each action URL as an object with its time window, and takes them back that way.
        self.url_objects = bool(profile.get("url_objects"))
        if self.url_objects:
            for entries in self.actions.values():
                for entry in entries:
                    entry["urls"] = [
                        u if isinstance(u, dict) else {"url": u, "int": "0000-0000"}
                        for u in entry.get("urls") or []
                    ]
        self.update = {
            "status": "idle",
            "has_update": False,
            "new_version": self.fw,
            "old_version": self.fw,
        }
        self.update_requests = []
        self.offered = None
        self.check_at = None
        self.listeners = []
        # The action URL calls the device made, in order, for the server to send.
        self.webhook_log = []

    @property
    def hostname(self):
        return f"{self.profile['hostname_prefix']}-{self.mac}"

    @property
    def auth_enabled(self):
        return self.credentials is not None

    def set_password(self, password, username="admin"):
        self.credentials = None if password is None else (username, password)

    def check_basic(self, header):
        if not self.auth_enabled:
            return True
        if not header or not header.startswith("Basic "):
            return False
        try:
            user, _, pw = base64.b64decode(header[6:]).decode().partition(":")
        except ValueError:
            return False
        return (user, pw) == self.credentials

    def _part(self, name):
        base = copy.deepcopy(self.profile.get(name, {}))
        if self.modes:
            base = deep_merge(base, self.modes[self.mode].get(name, {}))
        return base

    def shelly(self):
        out = {
            "type": self.type,
            "mac": self.mac,
            "auth": self.auth_enabled,
            "fw": self.fw,
            "longid": 1,
        }
        out.update(self._part("shelly"))
        return out

    def status(self):
        self._settle_check()
        self._settle_self_test()
        self._settle_calibration()
        self._settle_rollers()
        out = {
            "wifi_sta": {"connected": True, "ssid": "mock", "ip": self.ip, "rssi": -55},
            "cloud": {"enabled": False, "connected": False},
            "mqtt": {"connected": False},
            "time": time.strftime("%H:%M", time.gmtime(self.wall())),
            "unixtime": int(self.wall()),
            "has_update": self.update["has_update"],
            "update": dict(self.update),
            "mac": self.mac,
            "uptime": int(self.clock() - self.boot_at),
        }
        out.update(deep_merge(self._part("status"), self.status_extra))
        if self.calibrates:
            for key, value in self._calibration().items():
                if key in out:
                    out[key] = value
        return out

    def settings(self):
        out = {
            "device": {"type": self.type, "mac": self.mac, "hostname": self.hostname},
            "name": self.name,
            "fw": self.fw,
            "login": {"enabled": self.auth_enabled, "unprotected": False, "username": "admin"},
        }
        if self.profile.get("coiot", True):
            out["coiot"] = {"enabled": True, "update_period": 15, "peer": self.coiot_peer}
        if self.modes:
            # Only the mode it runs in: a real 2.5 lists no other.
            out["mode"] = self.next_mode or self.mode
        out = deep_merge(out, self._part("settings"))
        if self.calibrates:
            self._settle_calibration()
            out["calibrated"] = self.calibrated
        return out

    def apply_settings(self, query):
        """GET /settings?...; a mode change reboots the device. Returns an error or None."""
        if "mode" in query:
            mode = query["mode"]
            if not self.modes or mode not in self.modes:
                return f"Invalid mode '{mode}'"
            if mode != self.mode:
                self.reboot_requests.append({"mode": mode})
                # The answer already shows the new mode, ahead of the restart that applies it.
                self.next_mode = mode
        if "name" in query:
            self.name = query["name"]
        if "coiot_peer" in query:
            self.coiot_peer = query["coiot_peer"]
        if self.calibrates:
            self._settle_calibration()
            if query.get("calibrate") == "1":
                self.calibrated, self.calibrate_at = False, self.clock()
                self._changed()
            elif query.get("calibrate") == "0":
                self.calibrated, self.calibrate_at = False, None
                self._changed()
            if query.get("calibrate_cancel") == "1" and self.calibrate_at is not None:
                self.calibrate_at = None
                self._changed()
        return None

    # How long a dimmer takes to learn its load, how long after the request /status shows it running, how
    # long it shows no progress, and the progress it shows from then until it ends.
    CALIBRATE_S = 125.0
    CALIBRATE_START_S = 1.0
    CALIBRATE_QUIET_S = 10.0
    CALIBRATE_PROGRESS = (50, 93)
    # The level a calibration leaves the light at, off.
    CALIBRATED_BRIGHTNESS = 10

    def _calibration(self):
        """What /status says of the calibration, in each of these fields the profile's /status has."""
        if self.calibrate_at is None:
            progress = 100 if self.calibrated else 0
            return {
                "calibrated": self.calibrated,
                "calib_progress": progress,
                "calib_status": 0,
                "calib_running": 0,
            }
        since = self.clock() - self.calibrate_at
        shown = since - self.CALIBRATE_QUIET_S
        progress = 0
        if shown >= 0:
            first, last = self.CALIBRATE_PROGRESS
            span = self.CALIBRATE_S - self.CALIBRATE_QUIET_S
            progress = min(last, first + int(shown / span * (last - first + 1)))
        return {
            "calibrated": False,
            "calib_progress": progress,
            "calib_status": 0,
            "calib_running": 1 if since >= self.CALIBRATE_START_S else 0,
        }

    def _settle_calibration(self):
        if self.calibrate_at is None or self.clock() - self.calibrate_at < self.CALIBRATE_S:
            return
        self.calibrate_at = None
        self.calibrated = True
        lights = copy.deepcopy(
            deep_merge(self._part("status"), self.status_extra).get("lights") or []
        )
        if lights:
            lights[0].update(ison=False, brightness=self.CALIBRATED_BRIGHTNESS)
            self.status_extra["lights"] = lights

    def relay(self, idx, query):
        """GET /relay/<id>?turn=on|off|toggle&timer=<s>. Returns (relay, error)."""
        relays = copy.deepcopy(self.status().get("relays") or [])
        if not 0 <= idx < len(relays):
            return None, f"Bad relay index {idx}"
        relay = relays[idx]
        turn = query.get("turn")
        if turn is not None:
            if turn not in self.profile.get("relay_turns", ("on", "off", "toggle")):
                return None, f"Bad turn '{turn}'"
            relay["ison"] = not relay["ison"] if turn == "toggle" else turn == "on"
            relay["source"] = "http"
            timer = query.get("timer")
            if timer is not None:
                try:
                    seconds = float(timer)
                except ValueError:
                    return None, f"Bad timer '{timer}'"
                relay.update(
                    has_timer=seconds > 0,
                    timer_started=int(self.wall()),
                    timer_duration=seconds,
                    timer_remaining=seconds,
                )
            else:
                relay.update(has_timer=False, timer_started=0, timer_duration=0, timer_remaining=0)
            self.status_extra["relays"] = relays
            self._changed()
        return relay, None

    def coiot_payload(self):
        """The status part of a CoIoT report: each channel's state, as G triples."""
        status = self.status()
        g = []
        for i, relay in enumerate(status.get("relays") or []):
            g.append([i, 1101, int(relay.get("ison", False))])
        for i, roller in enumerate(status.get("rollers") or []):
            g.append([i, 1103, roller.get("current_pos", -1)])
        for i, light in enumerate(status.get("lights") or []):
            g.append([i, 1101, int(light.get("ison", False))])
            g.append([i, 5101, light.get("brightness", 0)])
        for i, inp in enumerate(status.get("inputs") or []):
            g.append([i, 2101, inp.get("input", 0)])
            g.append([i, 2103, inp.get("event_cnt", 0)])
        return json.dumps({"G": g}, separators=(",", ":")).encode()

    def coiot_packet(self, mid):
        """A CoAP NON with code 0.30, as a Gen1 device sends: options 3332 (its id), 3412 (validity) and
        3420 (serial), then 0xFF and the payload."""

        def option(delta, value):
            def nib(n):
                if n < 13:
                    return n, b""
                if n < 269:
                    return 13, bytes([n - 13])
                return 14, (n - 269).to_bytes(2, "big")

            d, dx = nib(delta)
            n, nx = nib(len(value))
            return bytes([(d << 4) | n]) + dx + nx + value

        ident = f"{self.type}#{self.mac}#2".encode()
        out = bytes([0x50, 0x1E]) + mid.to_bytes(2, "big")
        out += option(3332, ident)
        out += option(3412 - 3332, (38400).to_bytes(2, "big"))
        out += option(3420 - 3412, (mid & 0xFFFF).to_bytes(2, "big"))
        return out + b"\xff" + self.coiot_payload()

    def _changed(self):
        for listener in self.listeners:
            listener()

    def _channel(self, name, idx):
        items = copy.deepcopy(self.status().get(name) or [])
        if not 0 <= idx < len(items):
            return items, None
        return items, items[idx]

    def _rollers(self):
        return copy.deepcopy(
            deep_merge(self._part("status"), self.status_extra).get("rollers") or []
        )

    def _where(self, run):
        """How far a roller's move has got."""
        span = abs(run["to"] - run["from"])
        if self.travel_s > 0:
            span = min(span, (self.clock() - run["at"]) / self.travel_s * 100)
        return run["from"] + (span if run["to"] >= run["from"] else -span)

    def _settle_rollers(self):
        """Stop each roller whose move has had its time."""
        for idx, run in list(self.runs.items()):
            if self._where(run) == run["to"]:
                self._stop_roller(idx, run)

    def _stop_roller(self, idx, run):
        del self.runs[idx]
        rollers = self._rollers()
        if rollers[idx].get("positioning"):
            rollers[idx]["current_pos"] = round(self._where(run))
        rollers[idx].update(state="stop", power=0.0, last_direction=run["direction"])
        self.status_extra["rollers"] = rollers

    def roller(self, idx, query):
        """GET /roller/<id>?go=open|close|stop|to_pos&roller_pos=. Returns (roller, error)."""
        rollers, roller = self._channel("rollers", idx)
        if roller is None:
            return None, f"Bad roller index {idx}"
        go = query.get("go")
        if go is None:
            return roller, None
        if go not in ("open", "close", "stop", "to_pos"):
            return None, f"Bad go '{go}'"
        known = roller.get("positioning")
        if go == "to_pos" and not known:
            return None, "Roller is not calibrated"
        try:
            to = {"open": 100, "close": 0}.get(go) if go != "to_pos" else int(query["roller_pos"])
        except (KeyError, ValueError):
            return None, "Bad roller_pos"
        run, given = self.runs.get(idx), roller.get("current_pos")
        here = given if known else 100 - (to or 0)
        if run is not None:
            here = self._where(run)
            self._stop_roller(idx, run)
            rollers = self._rollers()
            roller = rollers[idx]
        roller.update(stop_reason="normal", source="http")
        if to is not None and to != here:
            direction = "open" if to > here else "close"
            if go == "to_pos":
                roller["current_pos"] = to
            elif run is not None and run["direction"] == direction:
                roller["current_pos"] = given
            roller.update(state=direction, power=90.0)
            self.runs[idx] = {"from": here, "to": to, "at": self.clock(), "direction": direction}
        self.status_extra["rollers"] = rollers
        self._settle_rollers()
        self._changed()
        return self._rollers()[idx], None

    def calibrate(self, idx):
        rollers, roller = self._channel("rollers", idx)
        if roller is None:
            return f"Bad roller index {idx}"
        self.runs.pop(idx, None)
        roller.update(calibrating=False, positioning=True, current_pos=0, state="stop")
        self.status_extra["rollers"] = rollers
        self._changed()
        return None

    # What each color and white parameter takes; a value outside is refused.
    LIGHT_RANGES = {
        "red": (0, 255),
        "green": (0, 255),
        "blue": (0, 255),
        "white": (0, 255),
        "gain": (0, 100),
    }

    def light(self, idx, query, route="light"):
        """GET /light/<id>, /color/<id> or /white/<id> with turn=on|off|toggle, brightness=, transition=, and in
        color red=, green=, blue=, white=, gain=, or temp= on a tunable white. /color and /white answer only in
        their own mode. Returns (light, error)."""
        lights, light = self._channel("lights", idx)
        if light is None:
            return None, f"Bad light index {idx}"
        if route != "light" and (
            self.profile.get("light_routes_only") or light.get("mode") != route
        ):
            return None, f"Not in {route} mode"
        if "transition" in query and self.profile.get("no_transition"):
            return None, "No transition on this light"
        turn = query.get("turn")
        if turn is not None:
            if turn not in ("on", "off", "toggle"):
                return None, f"Bad turn '{turn}'"
            light["ison"] = not light["ison"] if turn == "toggle" else turn == "on"
        if "brightness" in query:
            try:
                light["brightness"] = max(1, min(100, int(query["brightness"])))
            except ValueError:
                return None, "Bad brightness"
        for name, (lo, hi) in self.LIGHT_RANGES.items():
            if name not in query:
                continue
            if light.get("mode") != "color":
                return None, f"No {name} in white mode"
            try:
                value = int(query[name])
            except ValueError:
                return None, f"Bad {name}"
            if not lo <= value <= hi:
                return None, f"Bad {name}"
            light[name] = value
        if "temp" in query:
            temp_range = self.profile.get("temp_range")
            if temp_range is None or "temp" not in light:
                return None, "No temp on this light"
            try:
                temp = int(query["temp"])
            except ValueError:
                return None, "Bad temp"
            if not temp_range[0] <= temp <= temp_range[1]:
                return None, "Bad temp"
            light["temp"] = temp
        if "transition" in query:
            try:
                transition = int(query["transition"])
            except ValueError:
                return None, "Bad transition"
            if not 0 <= transition <= 5000:
                return None, "Bad transition"
            light["transition"] = transition
        light["source"] = "http"
        self.status_extra["lights"] = lights
        self._changed()
        return light, None

    def gas(self, command):
        """GET /self_test, /mute or /unmute on a Gas. A self-test runs, sounding the test alarm, for SELF_TEST_S, then
        completes and the alarm goes back to none. Returns ({"ok": true}, error)."""
        status = self.status()
        sensor = status.get("gas_sensor")
        if sensor is None:
            return None, "No gas sensor"
        if command == "self_test":
            self.status_extra["gas_sensor"] = dict(
                sensor, self_test_state="running", alarm_state="test"
            )
            self.self_test_at = self.clock()
            self._changed()
        elif command in ("mute", "unmute"):
            self.gas_muted = command == "mute"
        return {"ok": True}, None

    def _settle_self_test(self):
        if self.self_test_at is None or self.clock() - self.self_test_at < self.SELF_TEST_S:
            return
        self.self_test_at = None
        sensor = self.status_extra.get("gas_sensor", {})
        self.status_extra["gas_sensor"] = dict(
            sensor, self_test_state="completed", alarm_state="none"
        )

    def valve(self, idx, query):
        """GET /settings/valve/<id>?go=open|close on a Gas. Moves at once. Returns (valve, error)."""
        valves, valve = self._channel("valves", idx)
        if valve is None:
            return None, f"Bad valve index {idx}"
        go = query.get("go")
        if go is None:
            return valve, None
        if go not in ("open", "close"):
            return None, f"Bad go '{go}'"
        if valve.get("state") == "not_connected":
            return None, "Valve not connected"
        valve["state"] = "opened" if go == "open" else "closed"
        self.status_extra["valves"] = valves
        self._changed()
        return valve, None

    # The targets a TRV takes, by the unit it is set to.
    TRV_TARGET = {"C": (4.0, 31.0), "F": (39.2, 87.8)}

    def thermostat_settings(self, idx, query):
        """GET /settings/thermostats/<id>?target_t= on a TRV, in the unit it is set to, which no TRV was read for.
        Takes the target at once. Returns (settings, error)."""
        thermostats, thermostat = self._channel("thermostats", idx)
        if thermostat is None:
            return None, f"Bad thermostat index {idx}"
        settings = copy.deepcopy((self.settings().get("thermostats") or [{}])[idx])
        if "target_t" in query:
            try:
                target = float(query["target_t"])
            except ValueError:
                return None, f"Bad target_t '{query['target_t']}'"
            units = (thermostat.get("target_t") or {}).get("units", "C")
            lo, hi = self.TRV_TARGET[units]
            if not lo <= target <= hi:
                return None, f"target_t {target} is out of range"
            thermostat["target_t"] = dict(thermostat.get("target_t") or {}, value=target)
            settings["target_t"] = dict(settings.get("target_t") or {}, value=target)
            self.status_extra["thermostats"] = thermostats
            self._changed()
        return settings, None

    def thermostat(self, idx, query):
        """GET /thermostats/<id>?boost_minutes= on a TRV: starts a boost, or stops one with 0. Returns (thermostat,
        error)."""
        thermostats, thermostat = self._channel("thermostats", idx)
        if thermostat is None:
            return None, f"Bad thermostat index {idx}"
        if "boost_minutes" in query:
            try:
                minutes = int(query["boost_minutes"])
            except ValueError:
                return None, f"Bad boost_minutes '{query['boost_minutes']}'"
            if minutes < 0:
                return None, "boost_minutes must not be negative"
            thermostat["boost_minutes"] = minutes
            self.status_extra["thermostats"] = thermostats
            self._changed()
        return thermostat, None

    def trv_calibrate(self):
        """GET /calibrate on a TRV. Shelly documents no answer, so it answers an empty object; the request is kept,
        and the TRV stays as it was, as one not mounted on a radiator does. Returns (answer, error).
        """
        if not self.settings().get("thermostats"):
            return None, "Not a TRV"
        self.trv_calibrations += 1
        return {}, None

    def press(self, idx, event):
        """A press on input idx: S, L, SS, SSS, or on an i3 SL or LS, counted as the device counts them."""

        inputs = copy.deepcopy(self.status().get("inputs") or [])
        inputs[idx]["event"] = event
        inputs[idx]["event_cnt"] = inputs[idx].get("event_cnt", 0) + 1
        if "last_sequence" in inputs[idx]:
            inputs[idx]["last_sequence"] = event
        self.status_extra["inputs"] = inputs
        self._changed()

    # How long the device takes to look for firmware after /ota/check.
    CHECK_S = 2.0
    SELF_TEST_S = 3.0

    def offer(self, version, beta=None):
        """What the update server offers; the device sees it only once a check has had time to run."""
        self.offered = (version, beta)

    def ota_check(self):
        self.check_at = self.clock()

    def _settle_check(self):
        if self.offered is None or self.check_at is None:
            return
        if self.clock() - self.check_at < self.CHECK_S:
            return
        version, beta = self.offered
        self.offered, self.check_at = None, None
        self.update.update(has_update=version is not None, new_version=version or self.fw)
        if beta is not None:
            self.update["beta_version"] = beta

    def ota(self, query):
        self._settle_check()
        if query.get("update") == "true" and self.update["has_update"]:
            self.update_requests.append({"version": self.update["new_version"]})
        elif query.get("beta") == "true" and self.update.get("beta_version"):
            self.update_requests.append({"version": self.update["beta_version"]})
        return dict(self.update)

    def set_action(self, raw_query):
        """GET /settings/actions?index=&name=&enabled=&urls[]=. Returns an error or None.

        Names are matched on the raw query, as the device's web server does: only values are
        percent-decoded, so urls%5B%5D is not urls[]. A device with url_objects takes
        urls[N][url]= and urls[N][int]= instead.
        """
        pairs = []
        for part in raw_query.split("&"):
            if part:
                name, _, value = part.partition("=")
                pairs.append((name, unquote_plus(value)))
        query = {}
        for name, value in pairs:
            query.setdefault(name, []).append(value)
        name = (query.get("name") or [None])[0]
        if name not in self.actions:
            return f"Unknown action '{name}'"
        try:
            index = int((query.get("index") or ["0"])[0])
            entry = self.actions[name][index]
        except (ValueError, IndexError):
            return "Bad index"
        objects = {}
        if self.url_objects:
            for key, value in pairs:
                m = re.fullmatch(r"urls\[(\d+)\]\[(url|int)\]", key)
                if m:
                    url = objects.setdefault(int(m.group(1)), {"url": "", "int": "0000-0000"})
                    url[m.group(2)] = value
            if sorted(objects) != list(range(len(objects))):
                return "Bad urls"
        if "enabled" in query:
            entry["enabled"] = query["enabled"][0] == "true"
        if objects:
            entry["urls"] = [objects[i] for i in sorted(objects)]
        elif "urls[]" in query and not self.url_objects:
            entry["urls"] = list(query["urls[]"])
        return None

    def reboot(self, mode=None, version=None):
        if mode is not None:
            self.mode = mode
            self.status_extra = {}
        if version is not None:
            self.fw = version
            self.update.update(has_update=False, new_version=version, old_version=version)
        self.next_mode = None
        self.coiot_live = self.coiot_peer
        self.boot_at = self.clock()

    # The action each press kind calls.
    PUSH_ACTIONS = {
        "S": "shortpush_url",
        "SS": "double_shortpush_url",
        "SSS": "triple_shortpush_url",
        "L": "longpush_url",
    }

    def report_query(self):
        """The readings a report_url call carries, as each model's page shows them."""
        status = self.status()
        tmp = status.get("tmp") or {}
        unit = (self.settings().get("sensors") or {}).get("temperature_unit", "C")
        temp = tmp.get("tF") if unit == "F" else tmp.get("tC")
        pairs = []
        if self.type == "SHHT-1":
            pairs = [
                ("hum", f"{(status.get('hum') or {}).get('value', 0):g}"),
                ("temp", f"{temp:.2f}"),
            ]
        elif self.type == "SHWT-1":
            pairs = [
                ("temp", f"{temp:.2f}"),
                ("flood", "1" if status.get("flood") else "0"),
                ("batV", f"{(status.get('bat') or {}).get('voltage', 0):.2f}"),
            ]
        elif self.type in ("SHDW-1", "SHDW-2"):
            accel = status.get("accel") or {}
            pairs = [
                ("state", (status.get("sensor") or {}).get("state", "close")),
                ("lux", f"{(status.get('lux') or {}).get('value', 0):g}"),
            ]
            if self.type == "SHDW-2":
                pairs.append(("temp", f"{temp:.2f}"))
            pairs += [
                ("tilt", str(accel.get("tilt", 0))),
                ("vibration", str(accel.get("vibration", 0))),
            ]
        pairs.append(("id", self.hostname))
        return "&".join(f"{k}={quote(v, safe='.')}" for k, v in pairs)

    def act(self, names):
        """Call each enabled URL of each action named, the report URL with its readings."""
        for name in names:
            for entry in self.actions.get(name) or []:
                if not entry.get("enabled"):
                    continue
                for url in entry.get("urls") or []:
                    if isinstance(url, dict):
                        url = url.get("url")
                    if not url:
                        continue
                    if name == "report_url":
                        url += "?" + self.report_query()
                    self.webhook_log.append({"action": name, "url": url})

    def set_status(self, patch):
        self.status_extra = deep_merge(self.status_extra, patch)
        self._changed()
