"""One Gen2+ device: its components, RPC methods, notifications, profiles and webhooks.

Transport-free: the server feeds it frames and carries what it emits. Behavior follows
https://shelly-api-docs.shelly.cloud/gen2/: the Shelly, Sys, Webhook, Switch, Cover, Light,
RGB, RGBW, CCT, Smoke, BTHome and BTHomeDevice pages, DynamicComponents/Virtual,
General/Notifications and General/SleepManagementForBatteryDevices.
"""

import copy
import re
import time
from pathlib import Path

from . import components
from .auth import Digest

ROOT = Path(__file__).resolve().parent.parent

# Error codes: -100 minus the matching gRPC status code.
INVALID_ARGUMENT = -103
NOT_FOUND = -105
RESOURCE_EXHAUSTED = -108
FAILED_PRECONDITION = -109
UNAVAILABLE = -114
NO_HANDLER = 404

# What a bthomedevice's status lists while the Shelly can't read the device's reports: with no key for them,
# and with one that doesn't fit.
KEY_ERROR = "key_missing_or_bad"
WRONG_KEY_ERROR = "decrypt_failed"

UNAUTHENTICATED = {"Shelly.GetDeviceInfo"}
SYSTEM = ("sys", "wifi", "cloud", "mqtt", "ws")
EV_TOKEN = re.compile(r"\$\{ev\.(\w+)\}")


def slats_on(cover):
    """Whether a cover has slat control on and knows its position, so reports slat_pos."""
    return bool(cover["config"]["slat"]["enable"] and cover["status"].get("pos_control"))


class RpcError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


FLOOD_ALARM_MODES = ("disabled", "normal", "intense", "rain")


def check_flood_config(cfg):
    """Refuse a flood setting the device doesn't take.

    The alarm_mode refusal is a Flood Gen4's own answer. A real unit's answer to a report_holdoff out of range
    hasn't been read, so that one is the mock's wording.
    """
    if "alarm_mode" in cfg and cfg["alarm_mode"] not in FLOOD_ALARM_MODES:
        raise RpcError(INVALID_ARGUMENT, "Invalid argument 'alarm_mode': not supported mode!")
    if "report_holdoff" in cfg:
        hold = cfg["report_holdoff"]
        if isinstance(hold, bool) or not isinstance(hold, (int, float)) or not 0 <= hold <= 60:
            raise RpcError(INVALID_ARGUMENT, "report_holdoff must be 0 to 60 seconds")


def delta(old, new):
    """What NotifyStatus carries: changed keys, with removed keys as null."""
    out = {}
    for k, v in new.items():
        if k not in old:
            out[k] = copy.deepcopy(v)
        elif isinstance(v, dict) and isinstance(old[k], dict):
            d = delta(old[k], v)
            if d:
                out[k] = d
        elif old[k] != v:
            out[k] = copy.deepcopy(v)
    for k in old:
        if k not in new:
            out[k] = None
    return out


def merge_status(base, patch):
    """deep_merge where null at any depth removes the key, as delta reports it."""
    out = copy.deepcopy(base)
    for k, v in patch.items():
        if v is None:
            out.pop(k, None)
        elif isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = merge_status(out[k], v)
        else:
            out[k] = copy.deepcopy(v)
    return out


class Device:
    def __init__(self, profile, clock=time.monotonic, wall=time.time):
        self.profile = profile
        self.clock, self.wall = clock, wall
        self.gen = profile["gen"]
        self.model = profile["model"]
        self.app = profile["app"]
        self.ver = profile.get("ver", "2.2.1")
        self.fw_id = profile.get("fw_id", f"20261113-000000/{self.ver}-0000000")
        self.mac = profile["mac"].upper()
        self.id = f"{profile['id_prefix']}-{self.mac.lower()}"
        self.auth_domain = profile.get("auth_domain", self.id)
        self.name = profile.get("name")
        self.battery = bool(profile.get("battery"))
        self.webhook_limit = 10 if self.battery else 20
        self.url_limit = 2 if self.battery else 5
        self.ip = profile.get("ip", "192.0.2.10")
        self.profiles = profile.get("profiles")
        self.active_profile = profile.get("profile")
        self.enhanced_security = bool(profile.get("enhanced_security"))
        self.factory_secure = self.enhanced_security
        self.pending_secure = None
        self.restart_required = False
        self.auth = Digest(self.auth_domain, clock)
        if profile.get("password") is not None:
            self.auth.set_password(profile["password"])
        self.webhooks = []
        self.webhook_rev = 0
        self.next_hook_id = 1
        self.cfg_rev = 1
        self.asleep = False
        self.boot_at = clock()
        self.listeners = []
        self.reboot_requests = []
        # Firmware the update server offers, by stage, and updates asked for, carried out by the server.
        self.updates = copy.deepcopy(profile.get("updates", {}))
        self.update_requests = []
        self.updating = False
        self.ota_error = None
        # The error a method's next calls answer with, by method, and how many calls still do.
        self.busy = {}
        self.webhook_log = []
        # The calls BluTrv.Call passed to a TRV, in order.
        self.trv_calls = []
        # The boost each TRV was last given, by component key.
        self.trv_boosts = {}
        # Each BLU device's key, by component key. A Shelly takes a key and never gives it back.
        self.bthome_keys = {}
        self.travel_s = float(profile.get("cover_travel_s", 0))
        self.runs = {}
        self.components = {}
        self.build_components()

    # ---- components --------------------------------------------------------------------------

    def component_specs(self):
        specs = dict(self.profile.get("components", {}))
        if self.profiles:
            specs.update(self.profiles[self.active_profile])
        return specs

    def build_components(self):
        comps = {}
        for key in SYSTEM:
            comps[key] = {"config": self.system_config(key), "status": {}}
        for key, spec in self.component_specs().items():
            comps[key] = components.make(key, spec)
            if key.startswith("cover:") and slats_on(comps[key]):
                comps[key]["status"].setdefault("slat_pos", 0)
        self.components = comps
        self.runs = {}

    def system_config(self, key):
        if key == "sys":
            return {
                "device": {
                    "name": self.name,
                    "mac": self.mac,
                    "fw_id": self.fw_id,
                    "discoverable": True,
                    "eco_mode": False,
                    **({"profile": self.active_profile} if self.profiles else {}),
                    "enhanced_security": self.enhanced_security,
                },
                "location": {"tz": "UTC", "lat": None, "lon": None},
                "rpc_udp": {"dst_addr": None, "listen_port": None},
                "cfg_rev": self.cfg_rev,
            }
        if key == "ws":
            return {"enable": False, "server": None, "ssl_ca": "ca.pem"}
        if key == "wifi":
            return {"sta": {"ssid": "mock", "enable": True, "ipv4mode": "dhcp"}}
        return {"enable": False}

    def system_status(self, key):
        if key == "sys":
            return {
                "mac": self.mac,
                "restart_required": self.restart_required,
                "uptime": int(self.clock() - self.boot_at),
                "unixtime": int(self.wall()),
                "cfg_rev": self.cfg_rev,
                "webhook_rev": self.webhook_rev,
                "available_updates": self.available_updates(),
            }
        if key == "wifi":
            return {"sta_ip": self.ip, "status": "got ip", "ssid": "mock", "rssi": -55}
        if key == "ws":
            return {"connected": False}
        return {"connected": False}

    def status_of(self, key):
        if key in SYSTEM:
            return self.system_status(key)
        return copy.deepcopy(self.components[key]["status"])

    def status_all(self):
        return {key: self.status_of(key) for key in self.components}

    def config_all(self):
        return {key: copy.deepcopy(c["config"]) for key, c in self.components.items()}

    # ---- notifications -----------------------------------------------------------------------

    def notify(self, method, params):
        params = {"ts": round(self.wall(), 2), **params}
        for fn in list(self.listeners):
            fn(method, params)

    def set_status(self, key, patch):
        """Merge a status change and send NotifyStatus with only what changed."""
        comp = self.components[key]
        old = comp["status"]
        new = merge_status(old, patch)
        comp["status"] = new
        d = delta(old, new)
        told = self._trv_told(key, old, d) if key.startswith("blutrv:") else d
        if told:
            self.notify("NotifyStatus", {key: told})
        return d

    def emit_event(self, key, event, data=None):
        kind, idx = components.split_key(key)
        ev = {"component": key, **({"id": idx} if idx is not None else {}), "event": event}
        ev.update(data or {})
        ev["ts"] = round(self.wall(), 2)
        self.notify("NotifyEvent", {"events": [ev]})
        self.fire_hooks(f"{kind}.{event}", idx, ev)

    def full_status(self):
        self.notify("NotifyFullStatus", self.status_all())

    # ---- webhooks ----------------------------------------------------------------------------

    def fire_hooks(self, event, cid, ev):
        for h in self.webhooks:
            if not h["enable"] or h["event"] != event:
                continue
            if cid is not None and h.get("cid", 0) != cid:
                continue
            for url in h["urls"]:
                url = EV_TOKEN.sub(lambda m: str(ev.get(m.group(1), "")), url)
                self.webhook_log.append({"hook": h["id"], "event": event, "url": url})

    # ---- RPC ---------------------------------------------------------------------------------

    def call(self, method, params, source="WS_in"):
        busy = self.busy.get(method)
        if busy and busy["times"] > 0:
            busy["times"] -= 1
            raise RpcError(busy["code"], busy["message"])
        params = params or {}
        if not isinstance(params, dict):
            raise RpcError(INVALID_ARGUMENT, "params must be an object")
        handler = self.METHODS.get(method)
        if handler is not None:
            return handler(self, params, source)
        prefix, _, verb = method.partition(".")
        if verb in ("GetStatus", "GetConfig", "SetConfig"):
            key = self.key_for(prefix.lower(), params)
            if key is not None:
                return self.generic(key, verb, params)
        raise RpcError(NO_HANDLER, f"No handler for {method}")

    def key_for(self, kind, params):
        if kind in self.components:
            return kind
        if not any(k.startswith(kind + ":") for k in self.components):
            return None
        key = f"{kind}:{params.get('id', 0)}"
        if key not in self.components:
            raise RpcError(NOT_FOUND, f"Argument 'id', value {params.get('id')} not found!")
        return key

    def generic(self, key, verb, params):
        if verb == "GetStatus":
            return self.status_of(key)
        if verb == "GetConfig":
            return copy.deepcopy(self.components[key]["config"])
        if key == "sys":
            return self.sys_set_config(params)
        cfg = params.get("config")
        if not isinstance(cfg, dict):
            raise RpcError(INVALID_ARGUMENT, "Missing required argument 'config'!")
        if key.startswith("flood:"):
            check_flood_config(cfg)
        if key.startswith("bthomedevice:") and "key" in cfg:
            cfg = dict(cfg)
            self.bthome_keys[key] = cfg.pop("key")
        self.components[key]["config"] = components.deep_merge(self.components[key]["config"], cfg)
        if key.startswith("bthomedevice:"):
            self._bthome_keyed(key)
        if key.startswith("cover:"):
            st = self.components[key]["status"]
            if slats_on(self.components[key]) and "slat_pos" not in st:
                self.set_status(key, {"slat_pos": 0})
            elif not self.components[key]["config"]["slat"]["enable"] and "slat_pos" in st:
                self.set_status(key, {"slat_pos": None})
        self.config_changed(key)
        return {"restart_required": False}

    def config_changed(self, key):
        self.cfg_rev += 1
        if "sys" in self.components:
            self.components["sys"]["config"]["cfg_rev"] = self.cfg_rev
        self.emit_event(
            "sys", "config_changed", {"cfg_rev": self.cfg_rev, "restart_required": False}
        )

    def need(self, params, kind):
        key = f"{kind}:{params.get('id', 0)}"
        if key not in self.components:
            raise RpcError(NOT_FOUND, f"Argument 'id', value {params.get('id')} not found!")
        return key

    # ---- Shelly ------------------------------------------------------------------------------

    def device_info(self, params=None, source=None):
        info = {
            "name": self.name,
            "id": self.id,
            "mac": self.mac,
            "slot": 0,
            "model": self.model,
            "gen": self.gen,
            "fw_id": self.fw_id,
            "ver": self.ver,
            "app": self.app,
            "auth_en": self.auth.enabled,
            "auth_domain": self.auth_domain if self.auth.enabled else None,
        }
        if self.profiles:
            info["profile"] = self.active_profile
        return info

    def get_components(self, params, source):
        include = params.get("include") or []
        keys = params.get("keys")
        offset = int(params.get("offset", 0))
        dynamic_only = params.get("dynamic_only") is True
        out = []
        for key in self.components:
            if keys is not None and key not in keys:
                continue
            if dynamic_only and not self.is_dynamic(key):
                continue
            item = {"key": key}
            if "status" in include:
                item["status"] = self.status_of(key)
            if "config" in include:
                item["config"] = copy.deepcopy(self.components[key]["config"])
            out.append(item)
        return {
            "components": out[offset:],
            "cfg_rev": self.cfg_rev,
            "offset": offset,
            "total": len(out),
        }

    def is_dynamic(self, key):
        kind, idx = components.split_key(key)
        return kind in components.DYNAMIC and idx is not None and idx >= 200

    def add_component(self, key, spec=None):
        """A dynamic component made in the app or by a script, as Sys reports one."""
        if not self.is_dynamic(key):
            raise RpcError(INVALID_ARGUMENT, f"{key} is not a dynamic component")
        self.components[key] = components.make(key, spec or {})
        self.cfg_rev += 1
        self.emit_event(
            "sys",
            "component_added",
            {"target": key, "restart_required": False, "cfg_rev": self.cfg_rev},
        )

    def remove_component(self, key):
        if not self.is_dynamic(key) or key not in self.components:
            raise RpcError(NOT_FOUND, f"Component {key} not found!")
        del self.components[key]
        self.cfg_rev += 1
        self.emit_event(
            "sys",
            "component_removed",
            {"target": key, "restart_required": False, "cfg_rev": self.cfg_rev},
        )

    def list_profiles(self, params, source):
        if not self.profiles:
            raise RpcError(NO_HANDLER, "No handler for Shelly.ListProfiles")
        out = {}
        for name, specs in self.profiles.items():
            counts = {}
            for key in specs:
                kind, _ = components.split_key(key)
                counts[kind] = counts.get(kind, 0) + 1
            out[name] = {"components": [{"type": t, "count": n} for t, n in counts.items()]}
        return {"profiles": out}

    def set_profile(self, params, source):
        if not self.profiles:
            raise RpcError(NO_HANDLER, "No handler for Shelly.SetProfile")
        name = params.get("name")
        if name not in self.profiles:
            raise RpcError(INVALID_ARGUMENT, f"Invalid profile '{name}'")
        was = self.active_profile
        if name != was:
            self.reboot_requests.append({"profile": name})
        return {"profile_was": was}

    # ---- firmware ----------------------------------------------------------------------------

    def available_updates(self):
        """What Sys status shows: each stage's version, without build_id."""
        return {stage: {"version": u["version"]} for stage, u in self.updates.items()}

    def offer(self, updates):
        """The update server offers new firmware: Sys status changes, a removed stage as null."""
        old = self.available_updates()
        self.updates = {
            stage: {"version": u["version"], "build_id": u.get("build_id", f"mock/{u['version']}")}
            for stage, u in (updates or {}).items()
        }
        d = delta(old, self.available_updates())
        if d:
            self.notify("NotifyStatus", {"sys": {"available_updates": d}})

    def check_for_update(self, params, source):
        return {
            stage: {"version": u["version"], "build_id": u.get("build_id", f"mock/{u['version']}")}
            for stage, u in self.updates.items()
        }

    def update_rpc(self, params, source):
        params = params or {}
        if "stage" in params and "url" in params:
            raise RpcError(INVALID_ARGUMENT, "Shelly.Update takes either stage or url")
        if self.updating:
            raise RpcError(FAILED_PRECONDITION, "Update already in progress")
        if "url" in params:
            version = str(params["url"]).rsplit("/", 1)[-1] or self.ver
        else:
            stage = params.get("stage", "stable")
            if stage not in self.updates:
                raise RpcError(NOT_FOUND, f"No {stage} update available")
            version = self.updates[stage]["version"]
        self.updating = True
        self.update_requests.append({"version": version})
        return None

    def installed(self, version):
        """The new firmware runs after the restart; the stages it met are no longer offered."""
        self.ver = version
        self.fw_id = f"20261113-000000/{version}-0000000"
        self.components["sys"]["config"]["device"]["fw_id"] = self.fw_id
        self.updates = {s: u for s, u in self.updates.items() if u["version"] != version}

    def reboot_rpc(self, params, source):
        self.reboot_requests.append({})
        return None

    def set_auth(self, params, source):
        if params.get("user", "admin") != "admin":
            raise RpcError(INVALID_ARGUMENT, "Invalid user")
        if params.get("realm") != self.auth_domain:
            raise RpcError(INVALID_ARGUMENT, "Invalid realm")
        self.auth.set_ha1(params.get("ha1"))
        return None

    def list_methods(self, params, source):
        names = set(self.METHODS)
        if "bthome" not in self.components:
            names = {n for n in names if not n.startswith("BTHome")}
        if not any(key.startswith("blutrv:") for key in self.components):
            names = {n for n in names if not n.startswith("BluTrv")}
        for key in self.components:
            kind, _ = components.split_key(key)
            prefix = (
                "Sys"
                if kind == "sys"
                else (
                    "BluTrv"
                    if kind == "blutrv"
                    else kind.upper() if kind in ("rgb", "cct", "rgbcct", "ws") else kind.title()
                )
            )
            names.update(f"{prefix}.{v}" for v in ("GetStatus", "GetConfig", "SetConfig"))
        return {"methods": sorted(names)}

    # ---- Sys ---------------------------------------------------------------------------------

    def sys_set_config(self, params):
        cfg = params.get("config")
        if not isinstance(cfg, dict):
            raise RpcError(INVALID_ARGUMENT, "Missing required argument 'config'!")
        dev = cfg.get("device") or {}
        restart = False
        if "enhanced_security" in dev:
            want = bool(dev.pop("enhanced_security"))
            on = self.enhanced_security or self.pending_secure
            if self.factory_secure or (on and not want):
                raise RpcError(INVALID_ARGUMENT, "enhanced_security can only be turned on")
            if want and not self.enhanced_security:
                self.pending_secure = True
                self.restart_required = True
                restart = True
        if "name" in dev:
            self.name = dev["name"]
        sys_cfg = self.components["sys"]["config"]
        self.components["sys"]["config"] = components.deep_merge(sys_cfg, cfg)
        self.components["sys"]["config"]["device"]["enhanced_security"] = (
            self.enhanced_security or bool(self.pending_secure)
        )
        self.config_changed("sys")
        return {"restart_required": restart}

    def set_password(self, password):
        self.auth.set_password(password)

    def turn_on_enhanced_security(self):
        """What a reboot after setting it does, or a unit that left the factory with it on."""
        self.enhanced_security = True
        self.pending_secure = None
        self.components["sys"]["config"]["device"]["enhanced_security"] = True

    # ---- reboot ------------------------------------------------------------------------------

    def reboot(self, profile=None, version=None):
        """Apply a reboot. Config survives it; a profile change rebuilds the components and
        drops every webhook (and schedule); an update's restart runs its firmware."""
        if version is not None:
            self.installed(version)
        if profile is not None and profile != self.active_profile:
            self.active_profile = profile
            self.webhooks = []
            self.webhook_rev += 1
            self.cfg_rev += 1
            saved = {k: c["config"] for k, c in self.components.items() if k in ("ws",)}
            self.build_components()
            for k, cfg in saved.items():
                self.components[k]["config"] = cfg
        else:
            self.power_on_outputs()
        if self.pending_secure:
            self.turn_on_enhanced_security()
        self.restart_required = False
        self.boot_at = self.clock()
        self.auth.reset()

    def power_on_outputs(self):
        """Set each output the way its initial_state says it comes up."""
        for key, comp in self.components.items():
            st = comp["status"]
            if "output" not in st:
                continue
            mode = comp["config"].get("initial_state")
            if mode in ("on", "off"):
                st["output"] = mode == "on"
            elif mode == "match_input":
                _, idx = components.split_key(key)
                state = self.components.get(f"input:{idx}", {}).get("status", {}).get("state")
                if isinstance(state, bool):
                    st["output"] = state
            st["source"] = "init"

    # ---- Webhook -----------------------------------------------------------------------------

    def _check_hook(self, params):
        urls = params.get("urls")
        if urls is not None:
            if not isinstance(urls, list) or len(urls) > self.url_limit:
                raise RpcError(INVALID_ARGUMENT, f"At most {self.url_limit} urls")
            if any(not isinstance(u, str) or len(u) > 300 for u in urls):
                raise RpcError(INVALID_ARGUMENT, "Each url is at most 300 characters")

    def webhook_create(self, params, source):
        if len(self.webhooks) >= self.webhook_limit:
            raise RpcError(RESOURCE_EXHAUSTED, "No free webhook slots")
        if not params.get("event") or not params.get("urls"):
            raise RpcError(INVALID_ARGUMENT, "event and urls are required")
        self._check_hook(params)
        hook = {
            "id": self.next_hook_id,
            "cid": params.get("cid", 0),
            "enable": params.get("enable", True),
            "event": params["event"],
            "name": params.get("name"),
            "urls": list(params["urls"]),
        }
        self.next_hook_id += 1
        self.webhooks.append(hook)
        self.webhook_rev += 1
        return {"id": hook["id"], "rev": self.webhook_rev}

    def webhook_update(self, params, source):
        hook = self._hook(params)
        self._check_hook(params)
        for k in ("cid", "enable", "event", "name", "urls"):
            if k in params:
                hook[k] = params[k]
        self.webhook_rev += 1
        return {"rev": self.webhook_rev}

    def _hook(self, params):
        for h in self.webhooks:
            if h["id"] == params.get("id"):
                return h
        raise RpcError(NOT_FOUND, f"Argument 'id', value {params.get('id')} not found!")

    def webhook_list(self, params, source):
        return {"hooks": copy.deepcopy(self.webhooks), "rev": self.webhook_rev}

    def webhook_delete(self, params, source):
        self.webhooks.remove(self._hook(params))
        self.webhook_rev += 1
        return {"rev": self.webhook_rev}

    def webhook_delete_all(self, params, source):
        self.webhooks = []
        self.webhook_rev += 1
        return {"rev": self.webhook_rev}

    # ---- outputs -----------------------------------------------------------------------------

    def _output(self, key, on, source, extra=None):
        st = self.components[key]["status"]
        was = st["output"]
        patch = {"output": on, "source": source, **(extra or {})}
        self.set_status(key, patch)
        if on != was:
            kind, idx = components.split_key(key)
            self.fire_hooks(f"{kind}.{'on' if on else 'off'}", idx, {"id": idx})
        return was

    def _timer(self, params):
        if "toggle_after" in params:
            return {
                "timer_started_at": round(self.wall(), 2),
                "timer_duration": params["toggle_after"],
            }
        return {}

    def switch_set(self, params, source):
        key = self.need(params, "switch")
        if not isinstance(params.get("on"), bool):
            raise RpcError(INVALID_ARGUMENT, "Missing required argument 'on'!")
        return {"was_on": self._output(key, params["on"], source, self._timer(params))}

    def switch_toggle(self, params, source):
        key = self.need(params, "switch")
        on = not self.components[key]["status"]["output"]
        return {"was_on": self._output(key, on, source)}

    def _light_like(self, kind, params, source):
        key = self.need(params, kind)
        st = self.components[key]["status"]
        cfg = self.components[key]["config"]
        extra = self._timer(params)
        if "brightness" in params:
            b = params["brightness"]
            if not isinstance(b, (int, float)) or not 0 <= b <= 100:
                raise RpcError(INVALID_ARGUMENT, "brightness must be 0 to 100")
            extra["brightness"] = b
        if "transition_duration" in params:
            td = params["transition_duration"]
            if not isinstance(td, (int, float)) or td < 0:
                raise RpcError(INVALID_ARGUMENT, "transition_duration must be 0 or more seconds")
        if kind == "rgbcct" and "rgb" in params and "ct" in params:
            raise RpcError(INVALID_ARGUMENT, "rgb or ct, not both")
        if kind in ("rgb", "rgbw", "rgbcct") and "rgb" in params:
            rgb = params["rgb"]
            if not (isinstance(rgb, list) and len(rgb) == 3 and all(0 <= c <= 255 for c in rgb)):
                raise RpcError(INVALID_ARGUMENT, "rgb must be [r, g, b], each 0 to 255")
            extra["rgb"] = rgb
        if kind == "rgbw" and "white" in params:
            white = params["white"]
            if not isinstance(white, (int, float)) or not 0 <= white <= 255:
                raise RpcError(INVALID_ARGUMENT, "white must be 0 to 255")
            extra["white"] = white
        if kind in ("cct", "rgbcct") and "ct" in params:
            lo, hi = cfg["ct_range"]
            if not lo <= params["ct"] <= hi:
                raise RpcError(INVALID_ARGUMENT, f"ct must be {lo} to {hi}")
            extra["ct"] = params["ct"]
        if kind == "rgbcct" and ("rgb" in params or "ct" in params):
            extra["mode"] = "rgb" if "rgb" in params else "cct"
        on = params.get("on", st["output"])
        if not extra and "on" not in params:
            raise RpcError(INVALID_ARGUMENT, "Nothing to set")
        self._output(key, on, source, extra)
        return None

    def _light_toggle(self, kind, params, source):
        key = self.need(params, kind)
        self._output(key, not self.components[key]["status"]["output"], source)
        return None

    # ---- cover -------------------------------------------------------------------------------
    # A cover travels end to end in travel_s seconds (instantly at 0), reporting its position as it
    # goes once tick() sees the clock move. One with pos_control off has no position: it reports
    # only that it is opening or closing, and open or closed at an end.

    def _cover_pos(self, key):
        """Where a cover is now: its run's progress, or its last reported position."""
        st = self.components[key]["status"]
        run = self.runs.get(key)
        if run is None or run["target"] is None:
            return st.get("current_pos")
        span = abs(run["target"] - run["from"])
        done = min(span, (self.clock() - run["at"]) / self.travel_s * 100)
        return run["from"] + (done if run["target"] >= run["from"] else -done)

    def _slats_follow(self, key, direction):
        if slats_on(self.components[key]):
            self.set_status(key, {"slat_pos": 100 if direction == "open" else 0})

    def _move(self, key, target, source):
        st = self.components[key]["status"]
        known = bool(st.get("pos_control"))
        cur = self._cover_pos(key) if known else None
        if cur is None:
            cur = 0 if target == 100 else 100
        direction = "open" if target >= cur else "close"
        self.set_status(
            key,
            {
                "state": "opening" if direction == "open" else "closing",
                "source": source,
                "target_pos": target if known else None,
                "last_direction": direction,
            },
        )
        self._slats_follow(key, direction)
        if self.travel_s <= 0:
            self._arrive(key, target)
            return
        self.runs[key] = {"from": cur, "target": target, "at": self.clock(), "kind": "move"}

    def _arrive(self, key, target):
        self.runs.pop(key, None)
        known = bool(self.components[key]["status"].get("pos_control"))
        final = "open" if target == 100 else "closed" if target == 0 else "stopped"
        patch = {"state": final, "target_pos": None}
        if known:
            patch["current_pos"] = target
        self.set_status(key, patch)
        kind, idx = components.split_key(key)
        self.fire_hooks(f"cover.{final}", idx, {"id": idx})

    def _calibrated(self, key):
        self.runs.pop(key, None)
        self.set_status(key, {"state": "stopped", "pos_control": True, "current_pos": 0})
        if self.components[key]["config"]["slat"]["enable"]:
            self.set_status(key, {"slat_pos": 0})

    def tick(self):
        """Move each traveling cover on to where the clock has it; whether anything changed."""
        changed = False
        for key, run in list(self.runs.items()):
            elapsed = self.clock() - run["at"]
            if run["kind"] == "calibrate":
                if elapsed >= 2 * self.travel_s:
                    self._calibrated(key)
                    changed = True
                continue
            pos = self._cover_pos(key)
            if pos == run["target"]:
                self._arrive(key, run["target"])
                changed = True
            elif self.components[key]["status"].get("pos_control"):
                changed = bool(self.set_status(key, {"current_pos": round(pos)})) or changed
        return changed

    def cover_open(self, params, source):
        self._move(self.need(params, "cover"), 100, source)
        return None

    def cover_close(self, params, source):
        self._move(self.need(params, "cover"), 0, source)
        return None

    def cover_stop(self, params, source):
        key = self.need(params, "cover")
        patch = {"state": "stopped", "source": source, "target_pos": None}
        if key in self.runs and self.runs[key]["kind"] == "move":
            if self.components[key]["status"].get("pos_control"):
                patch["current_pos"] = round(self._cover_pos(key))
            del self.runs[key]
        self.set_status(key, patch)
        return None

    def cover_goto(self, params, source):
        key = self.need(params, "cover")
        st = self.components[key]["status"]
        if not st.get("pos_control") or st.get("current_pos") is None:
            raise RpcError(FAILED_PRECONDITION, "Cover position is unknown; calibrate first")
        if "pos" in params:
            target = params["pos"]
        elif "rel" in params:
            target = max(0, min(100, round(self._cover_pos(key)) + params["rel"]))
        elif "slat_pos" not in params:
            raise RpcError(INVALID_ARGUMENT, "One of pos, rel or slat_pos is required")
        else:
            target = None
        if "slat_pos" in params:
            if not self.components[key]["config"]["slat"]["enable"]:
                raise RpcError(FAILED_PRECONDITION, "Slat control is off")
            if not 0 <= params["slat_pos"] <= 100:
                raise RpcError(INVALID_ARGUMENT, "slat_pos must be 0 to 100")
        if target is not None:
            if not 0 <= target <= 100:
                raise RpcError(INVALID_ARGUMENT, "pos must be 0 to 100")
            self._move(key, target, source)
        if "slat_pos" in params:
            self.set_status(key, {"slat_pos": params["slat_pos"]})
        return None

    def cover_calibrate(self, params, source):
        key = self.need(params, "cover")
        self.runs.pop(key, None)
        self.set_status(key, {"state": "calibrating", "source": source, "target_pos": None})
        if self.travel_s <= 0:
            self._calibrated(key)
        else:
            self.runs[key] = {"at": self.clock(), "target": None, "kind": "calibrate"}
        return None

    # ---- BTHome ------------------------------------------------------------------------------

    def _bthome_host(self):
        if "bthome" not in self.components:
            raise RpcError(NO_HANDLER, "No handler for BTHome")

    def _bthome_devices(self):
        return {key: c for key, c in self.components.items() if key.startswith("bthomedevice:")}

    def _nearby(self, addr):
        for found in self.profile.get("blu_nearby", []):
            if found["addr"].lower() == addr.lower():
                return found
        return None

    def _bthome_readable(self, key):
        """Whether the Shelly can read a device's reports: always for one that doesn't encrypt them, and for one
        that does only with the key its profile entry gives, in any case of hex."""
        cfg = self.components[key]["config"]
        nearby = self._nearby(cfg.get("addr") or "") or {}
        if not nearby.get("encrypted"):
            return True
        have, want = self.bthome_keys.get(key), nearby.get("key")
        return isinstance(have, str) and isinstance(want, str) and have.lower() == want.lower()

    def _bthome_unread(self, key):
        """What the status of a device the Shelly can't read says: its error, and no battery or packet id."""
        error = WRONG_KEY_ERROR if self.bthome_keys.get(key) else KEY_ERROR
        return {"errors": [error], "battery": None, "packet_id": None}

    def _bthome_keyed(self, key):
        """Make a device's status say whether the Shelly has a key for it.

        Seen on a 2PM Gen4 (2.2.1), for a BLU Button Tough that encrypts its reports. Added with no key:
        BTHome.AddDevice accepts it; once heard, its status has rssi and "key": false, lists "errors":
        ["key_missing_or_bad"], and has no battery and no packet_id; BTHomeDevice.GetKnownObjects lists no
        objects. Given a key with BTHomeDevice.SetConfig: config_changed and "key": true at once, and nothing
        else in its status changes until the device's next report (blu_report); with a made-up key on a silent
        device, nothing changed for 6 s. The key is in no config: BTHomeDevice.GetConfig and
        Shelly.GetComponents have addr, id, meta and name. A device that doesn't encrypt has "key": false and no
        errors. One the Shelly is paired with ("paired" in the profile's blu_nearby entry) has "key": false with a
        key given too, and lists decrypt_failed all the same. A real Shelly's NotifyStatus for a device also comes
        seconds after its status has the change; here it comes at once.

        Not seen on a device, and assumed here: that a key taken away shows as "key": false at once and as
        key_missing_or_bad at the next report.
        """
        nearby = self._nearby(self.components[key]["config"].get("addr") or "") or {}
        paired = nearby.get("paired") is True
        status = {"key": bool(self.bthome_keys.get(key)) and not paired}
        if paired:
            status["paired"] = True
        self.set_status(key, status)

    def _bthome_heard_now(self, key):
        """A time heard later than the one the device's status has."""
        had = self.components[key]["status"].get("last_updated_ts") or 0
        return max(int(self.wall()), had + 1)

    def bthome_discover(self, params, source):
        """Reports each nearby device not yet added, then discovery_done, at once."""
        self._bthome_host()
        have = {c["config"]["addr"].lower() for c in self._bthome_devices().values()}
        count = 0
        for found in self.profile.get("blu_nearby", []):
            if found["addr"].lower() in have:
                continue
            device = {
                k: found[k] for k in ("addr", "local_name", "rssi", "encrypted") if k in found
            }
            device.setdefault("encrypted", False)
            device["shelly_mfdata"] = found.get("shelly_mfdata")
            self.emit_event("bthome", "device_discovered", {"device": device})
            count += 1
        self.emit_event("bthome", "discovery_done", {"device_count": count})
        return None

    def bthome_add(self, params, source):
        """Adds a device, with or without a key: one that encrypts its reports is accepted without, and the
        Shelly then can't read it (_bthome_keyed)."""
        self._bthome_host()
        cfg = params.get("config")
        if not isinstance(cfg, dict) or not isinstance(cfg.get("addr"), str):
            raise RpcError(INVALID_ARGUMENT, "Missing required argument 'config.addr'!")
        addr = cfg["addr"].lower()
        if any(c["config"]["addr"].lower() == addr for c in self._bthome_devices().values()):
            raise RpcError(INVALID_ARGUMENT, f"Device {addr} already exists")
        idx = 200
        while f"bthomedevice:{idx}" in self.components:
            idx += 1
        key = f"bthomedevice:{idx}"
        self.components[key] = components.make(
            key,
            {
                "config": {"addr": addr, "name": cfg.get("name")},
                "status": {"rssi": (self._nearby(addr) or {}).get("rssi", -60), "packet_id": 0},
            },
        )
        self.bthome_keys[key] = cfg.get("key")
        self._bthome_keyed(key)
        self.config_changed(key)
        return {"added": key}

    def bthome_delete(self, params, source):
        self._bthome_host()
        key = self.need(params, "bthomedevice")
        addr = self.components[key]["config"]["addr"].lower()
        del self.components[key]
        self.bthome_keys.pop(key, None)
        for k in [k for k in self.components if k.startswith("bthomesensor:")]:
            if (self.components[k]["config"].get("addr") or "").lower() == addr:
                del self.components[k]
        self.config_changed(key)
        return None

    def blu_report(self, key, event=None, idx=0, **status):
        """A BLU device's next packet: its status names the packet first, then any press or turn it carries,
        which names none, as Shelly's pages show them. The first one the Shelly can't read brings the error
        ("decrypt_failed" with a key that doesn't fit), with no packet id, reading or press, and when it was
        heard; later ones bring nothing at all, not even a new time heard. The first one it reads after that
        takes the error away and brings the battery and packet id. All as seen on a device."""
        had = self.components[key]["status"]
        if not self._bthome_readable(key):
            unread = self._bthome_unread(key)
            if had.get("errors") == unread["errors"]:
                return None
            unread["last_updated_ts"] = self._bthome_heard_now(key)
            if "rssi" in status:
                unread["rssi"] = status["rssi"]
            self.set_status(key, unread)
            return None
        if had.get("errors"):
            nearby = self._nearby(self.components[key]["config"].get("addr") or "") or {}
            status = {"errors": None, "battery": nearby.get("battery", 100), **status}
        packet = ((had.get("packet_id") or 0) + 1) % 256
        self.set_status(
            key, {"packet_id": packet, "last_updated_ts": self._bthome_heard_now(key), **status}
        )
        if event:
            self.emit_event(key, event, {"idx": idx, "channel": 0})
        return packet

    # ---- BLU TRV ------------------------------------------------------------------------------

    # The targets TRV.SetTarget takes, in Celsius.
    TRV_TARGET = (4.0, 30.0)
    # The idx of the TRV's own BTHome temperature sensors, by the reading each has.
    TRV_SENSORS = {"target_C": 0, "current_C": 1}

    # A TRV's readings that come with a change of its state, which the gateway reads it for.
    TRV_STATE = {"target_C", "pos", "errors", "rsv"}

    def _trv_told(self, key, old, d):
        """Tell a TRV's changed temperatures on its own BTHome sensors, and return what its NotifyStatus carries.
        Seen on a BLU Gateway Gen3 (2.0.3) with a TRV on 1.5.2: a new target comes on its sensor and then in the
        TRV's status; a new room temperature comes on its sensor alone. BluTrv.GetStatus keeps the one from the TRV's
        last change of state, which a new rsv tells of.
        """
        addr = self.components[key]["config"]["addr"]
        sensors = {
            (c["config"]["addr"], c["config"]["idx"]): k
            for k, c in self.components.items()
            if k.startswith("bthomesensor:") and c["config"]["obj_id"] == 69
        }
        for reading, idx in self.TRV_SENSORS.items():
            sensor = sensors.get((addr, idx))
            if sensor and reading in d:
                heard = self._bthome_heard_now(sensor)
                self.set_status(sensor, {"value": d[reading], "last_updated_ts": heard})
        room = sensors.get((addr, self.TRV_SENSORS["current_C"]))
        if room:
            # The sensor holds the live one; the status takes it with the next change of state.
            live = self.components[room]["status"].get("value")
            changed = self.TRV_STATE & d.keys()
            self.components[key]["status"]["current_C"] = live if changed else old.get("current_C")
        return {k: v for k, v in d.items() if k != "current_C"}

    def blutrv_call(self, params, source):
        """BluTrv.Call: an RPC to the TRV through the gateway. TRV.SetTarget, TRV.SetBoost, TRV.ClearBoost and
        TRV.Calibrate answer null; the new target shows in the gateway's status as the TRV reports it, here at once.
        A calibration changes nothing here, as on a valve not mounted on a radiator."""
        key = self.need(params, "blutrv")
        method = params.get("method")
        if not isinstance(method, str):
            raise RpcError(INVALID_ARGUMENT, "Missing required argument 'method'!")
        inner = params.get("params") or {}
        if not isinstance(inner, dict):
            raise RpcError(INVALID_ARGUMENT, "params must be an object")
        self.trv_calls.append({"key": key, "method": method, "params": copy.deepcopy(inner)})
        if method == "TRV.SetTarget":
            target = inner.get("target_C")
            lo, hi = self.TRV_TARGET
            if not isinstance(target, (int, float)) or not lo <= target <= hi:
                raise RpcError(INVALID_ARGUMENT, f"target_C must be from {lo} to {hi}")
            self.set_status(key, {"target_C": float(target)})
            return None
        if method in ("TRV.SetBoost", "TRV.ClearBoost"):
            duration = inner.get("duration")
            if duration is not None and (not isinstance(duration, int) or duration <= 0):
                raise RpcError(INVALID_ARGUMENT, "duration must be a positive number of seconds")
            boost = {"started_at": int(self.wall()), "duration": duration or 1800}
            if method == "TRV.ClearBoost":
                boost = None
            self.trv_boosts[key] = boost
            rsv = self.components[key]["status"]["rsv"]
            self.set_status(key, {"pos": 100 if boost else 0, "rsv": rsv + 1})
            return None
        if method == "TRV.Calibrate":
            return None
        raise RpcError(NO_HANDLER, f"No handler for {method}")

    def blutrv_remote_status(self, params, source):
        """BluTrv.GetRemoteStatus: the gateway's copy of the TRV's own status. It has a boost while one runs, and keeps
        one that ran out until the TRV's next change of state, as seen on a BLU Gateway Gen3 (2.0.3).
        """
        key = self.need(params, "blutrv")
        status = self.components[key]["status"]
        trv = {"id": 0, "pos": status["pos"], "target_C": status["target_C"], "errors": []}
        if self.trv_boosts.get(key):
            trv["boost"] = dict(self.trv_boosts[key])
        return {"v": status["rsv"], "ts": int(self.wall()), "status": {"trv:0": trv}}

    # ---- Energy counters ---------------------------------------------------------------------

    def _reset_counters(self, kind, params):
        """ResetCounters: sets the energy totals to zero, only those `type` names where the component takes it."""
        key = self.need(params, kind)
        status = self.components[key]["status"]
        if kind in ("emdata", "em1data"):
            self.set_status(key, {k: 0.0 for k in status if k != "id"})
            return None
        types = params.get("type") or ["aenergy", "ret_aenergy"]
        fields = [t for t in types if t in status]
        old = {t: {"total": status[t]["total"]} for t in fields}
        self.set_status(key, {t: {"total": 0.0} for t in fields})
        return old

    # ---- Smoke and virtual components ---------------------------------------------------------

    def smoke_mute(self, params, source):
        key = self.need(params, "smoke")
        self.set_status(key, {"mute": True})
        return None

    def _virtual_set(self, kind, params, source):
        key = self.need(params, kind)
        if "value" not in params:
            raise RpcError(INVALID_ARGUMENT, "Missing required argument 'value'!")
        value = params["value"]
        config = self.components[key]["config"]
        if kind == "boolean" and not isinstance(value, bool):
            raise RpcError(INVALID_ARGUMENT, "value must be a boolean")
        if kind == "number":
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                raise RpcError(INVALID_ARGUMENT, "value must be a number")
            if not config["min"] <= value <= config["max"]:
                raise RpcError(INVALID_ARGUMENT, "value out of range")
        if kind == "text":
            if not isinstance(value, str):
                raise RpcError(INVALID_ARGUMENT, "value must be a string")
            if len(value) > config["max_len"]:
                raise RpcError(INVALID_ARGUMENT, "value too long")
        if kind == "enum" and value is not None and value not in config["options"]:
            raise RpcError(INVALID_ARGUMENT, "value must be one of the options")
        changed = self.set_status(
            key, {"value": value, "source": source, "last_update_ts": int(self.wall())}
        )
        if "value" in changed:
            self.fire_hooks(
                f"{kind}.change", self.components[key]["config"]["id"], {"value": value}
            )
        return None

    def button_trigger(self, params, source):
        key = self.need(params, "button")
        event = params.get("event")
        if event not in ("single_push", "double_push", "triple_push", "long_push"):
            raise RpcError(
                INVALID_ARGUMENT, "event must be single_push, double_push, triple_push or long_push"
            )
        self.emit_event(key, event)
        return None

    def bthome_known_objects(self, params, source):
        """The device's sensors, plus what the profile says it reports without one. None for a device the Shelly
        can't read, as seen on a device."""
        key = self.need(params, "bthomedevice")
        addr = self.components[key]["config"]["addr"].lower()
        if not self._bthome_readable(key):
            return {"id": params.get("id"), "objects": []}
        objects = []
        for k, c in self.components.items():
            cfg = c["config"]
            if k.startswith("bthomesensor:") and (cfg.get("addr") or "").lower() == addr:
                objects.append({"obj_id": cfg["obj_id"], "idx": cfg["idx"], "component": k})
        for obj in (self._nearby(addr) or {}).get("objects", []):
            if not any(o["obj_id"] == obj["obj_id"] and o["idx"] == obj["idx"] for o in objects):
                objects.append({"obj_id": obj["obj_id"], "idx": obj["idx"], "component": None})
        return {"id": params.get("id"), "objects": objects}

    METHODS = {
        "Shelly.GetDeviceInfo": device_info,
        "Shelly.GetStatus": lambda self, p, s: self.status_all(),
        "Shelly.GetConfig": lambda self, p, s: self.config_all(),
        "Shelly.GetComponents": get_components,
        "Shelly.ListMethods": list_methods,
        "Shelly.ListProfiles": list_profiles,
        "Shelly.SetProfile": set_profile,
        "Shelly.Reboot": reboot_rpc,
        "Shelly.CheckForUpdate": check_for_update,
        "Shelly.Update": update_rpc,
        "Shelly.SetAuth": set_auth,
        "Webhook.Create": webhook_create,
        "Webhook.Update": webhook_update,
        "Webhook.List": webhook_list,
        "Webhook.Delete": webhook_delete,
        "Webhook.DeleteAll": webhook_delete_all,
        "Switch.Set": switch_set,
        "Switch.Toggle": switch_toggle,
        "Light.Set": lambda self, p, s: self._light_like("light", p, s),
        "Light.Toggle": lambda self, p, s: self._light_toggle("light", p, s),
        "RGB.Set": lambda self, p, s: self._light_like("rgb", p, s),
        "RGB.Toggle": lambda self, p, s: self._light_toggle("rgb", p, s),
        "RGBW.Set": lambda self, p, s: self._light_like("rgbw", p, s),
        "RGBW.Toggle": lambda self, p, s: self._light_toggle("rgbw", p, s),
        "CCT.Set": lambda self, p, s: self._light_like("cct", p, s),
        "CCT.Toggle": lambda self, p, s: self._light_toggle("cct", p, s),
        "RGBCCT.Set": lambda self, p, s: self._light_like("rgbcct", p, s),
        "RGBCCT.Toggle": lambda self, p, s: self._light_toggle("rgbcct", p, s),
        "Cover.Open": cover_open,
        "Cover.Close": cover_close,
        "Cover.Stop": cover_stop,
        "Cover.GoToPosition": cover_goto,
        "Cover.Calibrate": cover_calibrate,
        "BTHome.StartDeviceDiscovery": bthome_discover,
        "BTHome.AddDevice": bthome_add,
        "BTHome.DeleteDevice": bthome_delete,
        "BTHomeDevice.GetKnownObjects": bthome_known_objects,
        "BluTrv.Call": blutrv_call,
        "BluTrv.GetRemoteStatus": blutrv_remote_status,
        "Switch.ResetCounters": lambda self, p, s: self._reset_counters("switch", p),
        "Cover.ResetCounters": lambda self, p, s: self._reset_counters("cover", p),
        "Light.ResetCounters": lambda self, p, s: self._reset_counters("light", p),
        "PM1.ResetCounters": lambda self, p, s: self._reset_counters("pm1", p),
        "EMData.ResetCounters": lambda self, p, s: self._reset_counters("emdata", p),
        "EM1Data.ResetCounters": lambda self, p, s: self._reset_counters("em1data", p),
        "Smoke.Mute": smoke_mute,
        "Boolean.Set": lambda self, p, s: self._virtual_set("boolean", p, s),
        "Number.Set": lambda self, p, s: self._virtual_set("number", p, s),
        "Text.Set": lambda self, p, s: self._virtual_set("text", p, s),
        "Enum.Set": lambda self, p, s: self._virtual_set("enum", p, s),
        "Button.Trigger": button_trigger,
    }
