import json
import re

from conftest import load_profile
from mock_shelly.__main__ import PROFILES, main
from mock_shelly.device import Device
from mock_shelly.gen1 import Gen1Device
from mock_shelly.server import Instance

MADE_UP_MAC = re.compile(r"^02[0-9A-F]{10}$")
TEST_NET = re.compile(r"^192\.0\.2\.\d+$")


def all_profiles():
    return sorted(p.stem for p in PROFILES.glob("*.json"))


def test_every_profile_builds_with_made_up_addresses():
    seen = set()
    for name in all_profiles():
        prof = load_profile(name)
        dev = Gen1Device(prof) if prof["gen"] == 1 else Device(prof)
        assert MADE_UP_MAC.match(dev.mac), name
        assert TEST_NET.match(dev.ip), name
        assert dev.mac not in seen
        seen.add(dev.mac)
        if prof["gen"] != 1:
            for profile in prof.get("profiles") or [None]:
                if profile:
                    dev.reboot(profile=profile)
                assert dev.status_all() and dev.config_all()


def test_instances_config_names_every_profile():
    with open(PROFILES.parent / "instances" / "all.json", encoding="utf-8") as f:
        cfg = json.load(f)
    assert sorted({i["profile"] for i in cfg["instances"]}) == all_profiles()
    ports = [i["port"] for i in cfg["instances"]]
    assert len(set(ports)) == len(ports)
    macs = [
        {**load_profile(i["profile"]), **i.get("overrides", {})}["mac"] for i in cfg["instances"]
    ]
    assert len(set(macs)) == len(macs)


def test_battery_devices_get_ten_webhooks():
    assert Instance(load_profile("flood-s-gen4")).device.webhook_limit == 10
    assert Instance(load_profile("2pm-gen4")).device.webhook_limit == 20


def test_list(capsys):
    assert main(["--list"]) == 0
    out = capsys.readouterr().out
    assert "S4SN-0U61X" in out and "SHRGBW2" in out
