"""One Gen1 device: /shelly, /status, /settings, /relay and /reboot, with HTTP Basic auth and
modes.

From https://shelly-api-docs.shelly.cloud/gen1/: /shelly never needs auth; when auth is on,
everything else does. A device with modes (the 2.5's relay and roller, the RGBW2's color and
white) changes mode with /settings?mode=, which reboots it.
"""

import base64
import copy
import time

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
        self.boot_at = clock()
        self.reboot_requests = []
        self.status_extra = {}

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
        out = {
            "wifi_sta": {"connected": True, "ssid": "mock", "ip": self.ip, "rssi": -55},
            "cloud": {"enabled": False, "connected": False},
            "mqtt": {"connected": False},
            "time": time.strftime("%H:%M", time.localtime(self.wall())),
            "unixtime": int(self.wall()),
            "has_update": False,
            "mac": self.mac,
            "uptime": int(self.clock() - self.boot_at),
        }
        out.update(deep_merge(self._part("status"), self.status_extra))
        return out

    def settings(self):
        out = {
            "device": {"type": self.type, "mac": self.mac, "hostname": self.hostname},
            "name": self.name,
            "fw": self.fw,
            "login": {"enabled": self.auth_enabled, "unprotected": False, "username": "admin"},
            "coiot": {"enabled": True, "update_period": 15, "peer": ""},
        }
        if self.modes:
            out["mode"] = self.mode
            out["alt_modes"] = [m for m in self.modes if m != self.mode]
        out.update(self._part("settings"))
        return out

    def apply_settings(self, query):
        """GET /settings?...; a mode change reboots the device. Returns an error or None."""
        if "mode" in query:
            mode = query["mode"]
            if not self.modes or mode not in self.modes:
                return f"Invalid mode '{mode}'"
            if mode != self.mode:
                self.reboot_requests.append({"mode": mode})
        if "name" in query:
            self.name = query["name"]
        return None

    def relay(self, idx, query):
        """GET /relay/<id>?turn=on|off|toggle&timer=<s>. Returns (relay, error)."""
        relays = copy.deepcopy(self.status().get("relays") or [])
        if not 0 <= idx < len(relays):
            return None, f"Bad relay index {idx}"
        relay = relays[idx]
        turn = query.get("turn")
        if turn is not None:
            if turn not in ("on", "off", "toggle"):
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
        return relay, None

    def reboot(self, mode=None):
        if mode is not None:
            self.mode = mode
            self.status_extra = {}
        self.boot_at = self.clock()

    def set_status(self, patch):
        self.status_extra = deep_merge(self.status_extra, patch)
