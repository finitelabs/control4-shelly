import asyncio
import base64

import aiohttp
import pytest

from conftest import wait_up


async def test_shelly_status_settings(mock):
    inst, client = await mock("gen1-25")
    shelly = await (await client.get("/shelly")).json()
    assert shelly["type"] == "SHSW-25"
    assert shelly["auth"] is False
    assert shelly["num_outputs"] == 2
    status = await (await client.get("/status")).json()
    assert len(status["relays"]) == 2 and len(status["meters"]) == 2
    assert status["wifi_sta"]["ip"] == "192.0.2.21"
    settings = await (await client.get("/settings")).json()
    assert settings["mode"] == "relay" and settings["alt_modes"] == ["roller"]
    assert settings["device"]["hostname"] == "shellyswitch25-02000000B001"


async def test_mode_change_reboots_into_the_new_mode(mock):
    inst, client = await mock("gen1-25")
    resp = await client.get("/settings?mode=roller")
    assert resp.status == 200
    await wait_up(inst)
    status = await (await client.get("/status")).json()
    assert "rollers" in status and "relays" not in status
    shelly = await (await client.get("/shelly")).json()
    assert shelly["num_rollers"] == 1
    assert (await client.get("/settings?mode=disco")).status == 400


async def test_rgbw2_white_mode_has_four_channels(mock):
    inst, client = await mock("gen1-rgbw2")
    status = await (await client.get("/status")).json()
    assert status["lights"][0]["mode"] == "color"
    await client.post("/_mock/mode", json={"mode": "white"})
    await wait_up(inst)
    status = await (await client.get("/status")).json()
    assert [light["mode"] for light in status["lights"]] == ["white"] * 4


async def test_basic_auth_spares_only_shelly(mock):
    inst, client = await mock("gen1-dimmer2", password="pw")
    assert (await (await client.get("/shelly")).json())["auth"] is True
    resp = await client.get("/status")
    assert resp.status == 401
    assert resp.headers["WWW-Authenticate"].startswith("Basic")
    good = "Basic " + base64.b64encode(b"admin:pw").decode()
    resp = await client.get("/status", headers={"Authorization": good})
    assert (await resp.json())["lights"][0]["brightness"] == 50


async def test_door_window_sleeps_and_wakes_with_new_state(mock):
    inst, client = await mock("gen1-dw2")
    await client.post("/_mock/sleep")
    with pytest.raises(aiohttp.ClientError):
        await client.get("/status")
    body = {"status": {"sensor": {"state": "open"}, "act_reasons": ["sensor"]}, "awake_ms": 200}
    await client.post("/_mock/wake", json=body)
    await asyncio.sleep(0.02)
    status = await (await client.get("/status")).json()
    assert status["sensor"]["state"] == "open"
    assert status["act_reasons"] == ["sensor"]


async def test_relay_turn_toggle_and_timer(mock):
    inst, client = await mock("gen1-25", password="pw")
    good = {"Authorization": "Basic " + base64.b64encode(b"admin:pw").decode()}
    assert (await client.get("/relay/0?turn=on")).status == 401
    relay = await (await client.get("/relay/0?turn=on", headers=good)).json()
    assert relay["ison"] is True and relay["has_timer"] is False
    relay = await (await client.get("/relay/1?turn=on&timer=30", headers=good)).json()
    assert relay["has_timer"] is True and relay["timer_duration"] == 30
    await client.get("/relay/0?turn=toggle", headers=good)
    status = await (await client.get("/status", headers=good)).json()
    assert [r["ison"] for r in status["relays"]] == [False, True]
    assert (await client.get("/relay/0", headers=good)).status == 200
    assert (await client.get("/relay/5?turn=on", headers=good)).status == 400
    assert (await client.get("/relay/0?turn=up", headers=good)).status == 400


async def test_reboot_endpoint(mock):
    inst, client = await mock("gen1-25")
    await client.get("/relay/0?turn=on")
    assert await (await client.get("/reboot")).json() == {"ok": True}
    await wait_up(inst)
    status = await (await client.get("/status")).json()
    assert status["relays"][0]["ison"] is True


async def test_basic_auth_rejects_a_wrong_password_or_user(mock):
    inst, client = await mock("gen1-dimmer2", password="pw")
    for cred in (b"admin:nope", b"root:pw", b"admin:"):
        header = {"Authorization": "Basic " + base64.b64encode(cred).decode()}
        assert (await client.get("/status", headers=header)).status == 401
