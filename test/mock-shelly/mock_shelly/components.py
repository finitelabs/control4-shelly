"""Default config and status per Gen2+ component type.

The shapes follow the component pages under
https://shelly-api-docs.shelly.cloud/gen2/ComponentsAndServices/. A profile entry only lists
what differs from these defaults; deep_merge applies it.
"""

import copy


def deep_merge(base, over):
    out = copy.deepcopy(base)
    for k, v in (over or {}).items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = deep_merge(out[k], v)
        else:
            out[k] = copy.deepcopy(v)
    return out


def _energy():
    return {"total": 0.0, "by_minute": [0.0, 0.0, 0.0], "minute_ts": 0}


def _metering():
    return {
        "apower": 0.0,
        "voltage": 120.0,
        "current": 0.0,
        "aenergy": _energy(),
        "temperature": {"tC": 35.0, "tF": 95.0},
    }


def _switch(i):
    config = {
        "id": i,
        "name": None,
        "in_mode": "follow",
        "initial_state": "match_input",
        "auto_on": False,
        "auto_on_delay": 60.0,
        "auto_off": False,
        "auto_off_delay": 60.0,
    }
    status = {"id": i, "source": "init", "output": False, **_metering()}
    return config, status


def _cover(i):
    config = {
        "id": i,
        "name": None,
        "in_mode": "dual",
        "initial_state": "stopped",
        "invert_directions": False,
        "swap_inputs": False,
        "maxtime_open": 60.0,
        "maxtime_close": 60.0,
        "slat": {"enable": False, "open_time": 1.5, "close_time": 1.5, "step": 20},
    }
    status = {
        "id": i,
        "source": "init",
        "state": "stopped",
        "current_pos": 0,
        "target_pos": None,
        "pos_control": True,
        "last_direction": None,
        **_metering(),
    }
    return config, status


def _light(i):
    config = {
        "id": i,
        "name": None,
        "initial_state": "restore_last",
        "auto_on": False,
        "auto_off": False,
        "transition_duration": 0.5,
        "min_brightness_on_toggle": 3,
        "night_mode": {"enable": False, "brightness": 50},
    }
    status = {"id": i, "source": "init", "output": False, "brightness": 100, **_metering()}
    return config, status


def _rgb(i):
    config, status = _light(i)
    status["rgb"] = [255, 255, 255]
    return config, status


def _rgbw(i):
    config, status = _rgb(i)
    status["white"] = 0
    return config, status


def _cct(i):
    config, status = _light(i)
    config["ct_range"] = [2700, 6500]
    status["ct"] = 4000
    return config, status


def _rgbcct(i):
    """A color and a white in one component, the one it shows in mode. No such device was read."""
    config, status = _cct(i)
    status["rgb"] = [255, 255, 255]
    status["mode"] = "cct"
    return config, status


def _input(i):
    config = {"id": i, "name": None, "type": "switch", "enable": True, "invert": False}
    return config, {"id": i, "state": False}


def _em(i):
    status = {"id": i}
    for p in ("a", "b", "c"):
        status.update(
            {
                f"{p}_current": 0.0,
                f"{p}_voltage": 120.0,
                f"{p}_act_power": 0.0,
                f"{p}_aprt_power": 0.0,
                f"{p}_pf": 1.0,
                f"{p}_freq": 60.0,
            }
        )
    status.update(
        {
            "n_current": None,
            "total_current": 0.0,
            "total_act_power": 0.0,
            "total_aprt_power": 0.0,
        }
    )
    return {"id": i, "name": None}, status


def _emdata(i):
    status = {"id": i}
    for p in ("a", "b", "c"):
        status[f"{p}_total_act_energy"] = 0.0
        status[f"{p}_total_act_ret_energy"] = 0.0
    status.update({"total_act": 0.0, "total_act_ret": 0.0})
    return {"id": i}, status


def _em1(i):
    status = {
        "id": i,
        "current": 0.0,
        "voltage": 120.0,
        "act_power": 0.0,
        "aprt_power": 0.0,
        "pf": 1.0,
        "freq": 60.0,
    }
    return {"id": i, "name": None}, status


def _em1data(i):
    return {"id": i}, {"id": i, "total_act_energy": 0.0, "total_act_ret_energy": 0.0}


def _pm1(i):
    status = {
        "id": i,
        "voltage": 120.0,
        "current": 0.0,
        "apower": 0.0,
        "freq": 60.0,
        "aenergy": _energy(),
        "ret_aenergy": _energy(),
    }
    return {"id": i, "name": None}, status


def _temperature(i):
    return {"id": i, "name": None, "report_thr_C": 0.5}, {"id": i, "tC": 21.0, "tF": 69.8}


def _humidity(i):
    return {"id": i, "name": None, "report_thr": 5.0}, {"id": i, "rh": 45.0}


def _devicepower(i):
    return {"id": i}, {
        "id": i,
        "battery": {"V": 3.0, "percent": 100},
        "external": {"present": False},
    }


def _flood(i):
    config = {"id": i, "name": None, "alarm_mode": "normal", "report_holdoff": 0}
    return config, {"id": i, "alarm": False, "mute": False}


def _smoke(i):
    return {"id": i, "name": None}, {"id": i, "alarm": False, "mute": False}


def _virtual(default):
    def make(i):
        config = {"id": i, "name": None, "meta": None, "persisted": False, "default_value": default}
        return config, {"value": default, "source": "init", "last_update_ts": 0}

    return make


def _number(i):
    config, status = _virtual(0)(i)
    config.update({"min": -999999999999999, "max": 999999999999999})
    return config, status


def _text(i):
    config, status = _virtual("")(i)
    config["max_len"] = 255
    return config, status


def _enum(i):
    config, status = _virtual(None)(i)
    config["options"] = []
    return config, status


def _button(i):
    return {"id": i, "name": None, "meta": None}, {}


def _group(i):
    return {"id": i, "name": None, "meta": None}, {"value": []}


def _voltmeter(i):
    config = {
        "id": i,
        "name": None,
        "report_thr": 0.1,
        "range": 0,
        "xvoltage": {"expr": None, "unit": None},
    }
    return config, {"id": i, "voltage": 0.0}


def _illuminance(i):
    config = {"id": i, "name": None, "dark_thr": 30, "bright_thr": 500}
    return config, {"id": i, "illumination": "dark"}


def _presence(i):
    return {"num_tracks": 1, "main_zone": "presencezone:200"}, {"live_track": False}


def _presencezone(i):
    config = {
        "id": i,
        "name": None,
        "enable": True,
        "presence_delay": 0,
        "absence_delay": 30,
    }
    return config, {"id": i, "value": False, "num_objects": 0}


def _bthomedevice(i):
    config = {"id": i, "addr": None, "name": None, "meta": None}
    status = {
        "id": i,
        "rssi": -60,
        "battery": 100,
        "packet_id": 0,
        "last_updated_ts": 0,
        "key": False,
    }
    return config, status


def _bthomesensor(i):
    config = {"id": i, "addr": None, "name": None, "obj_id": 0, "idx": 0}
    return config, {"id": i, "value": None, "last_updated_ts": 0}


def _blutrv(i):
    config = {
        "id": i,
        "addr": None,
        "name": None,
        "trv": None,
        "temp_sensors": [],
        "dw_sensors": [],
        "meta": None,
    }
    status = {
        "id": i,
        "target_C": 4.0,
        "current_C": None,
        "pos": 0,
        "errors": [],
        "rssi": -60,
        "battery": 100,
        "packet_id": 0,
        "last_updated_ts": 0,
        "key": False,
        "paired": True,
        "rpc": True,
        "rsv": -1,
        "fw_ver": None,
    }
    return config, status


def _plain(i):
    return {}, {}


TYPES = {
    "switch": _switch,
    "cover": _cover,
    "light": _light,
    "rgb": _rgb,
    "rgbw": _rgbw,
    "cct": _cct,
    "rgbcct": _rgbcct,
    "input": _input,
    "em": _em,
    "emdata": _emdata,
    "em1": _em1,
    "em1data": _em1data,
    "pm1": _pm1,
    "temperature": _temperature,
    "humidity": _humidity,
    "devicepower": _devicepower,
    "flood": _flood,
    "smoke": _smoke,
    "boolean": _virtual(False),
    "number": _number,
    "text": _text,
    "enum": _enum,
    "button": _button,
    "group": _group,
    "voltmeter": _voltmeter,
    "illuminance": _illuminance,
    "presence": _presence,
    "presencezone": _presencezone,
    "bthomedevice": _bthomedevice,
    "bthomesensor": _bthomesensor,
    "blutrv": _blutrv,
}

METERED = ("switch", "cover", "light", "rgb", "rgbw", "cct", "rgbcct")
# Dynamic components: made by the user, ids from 200 (DynamicComponents).
DYNAMIC = ("boolean", "number", "text", "enum", "button", "group")
METER_KEYS = ("apower", "voltage", "current", "aenergy", "temperature")


def split_key(key):
    kind, _, idx = key.partition(":")
    return kind, (int(idx) if idx else None)


def make(key, spec):
    """One component from its key and profile spec.

    spec holds optional "config" and "status" overrides, and "pm": false for an output that
    does not meter power.
    """
    kind, idx = split_key(key)
    config, status = TYPES.get(kind, _plain)(idx)
    if kind in METERED and spec.get("pm") is False:
        for k in METER_KEYS:
            status.pop(k, None)
    return {
        "config": deep_merge(config, spec.get("config")),
        "status": deep_merge(status, spec.get("status")),
    }
