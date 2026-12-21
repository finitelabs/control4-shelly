import asyncio

import aiohttp
import pytest

from conftest import wait_up
from mock_shelly.device import FAILED_PRECONDITION, INVALID_ARGUMENT, NO_HANDLER


async def test_list_profiles(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    profiles = (await r.call("Shelly.ListProfiles"))["result"]["profiles"]
    assert profiles == {
        "switch": {"components": [{"type": "switch", "count": 2}]},
        "cover": {"components": [{"type": "cover", "count": 1}]},
    }


async def test_no_profiles_is_404(mock, rpc):
    inst, client = await mock("presence-gen4")
    r = await rpc(client)
    assert (await r.call("Shelly.ListProfiles"))["error"]["code"] == NO_HANDLER


async def test_set_profile_reboots_and_drops_webhooks(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    await r.call("Webhook.Create", {"event": "switch.on", "urls": ["http://192.0.2.1/x"]})
    reply = await r.call("Shelly.SetProfile", {"name": "cover"})
    assert reply["result"] == {"profile_was": "switch"}
    msg = await r.ws.receive(timeout=1)
    assert msg.type in (aiohttp.WSMsgType.CLOSE, aiohttp.WSMsgType.CLOSED)
    await wait_up(inst)

    r = await rpc(client)
    info = (await r.call("Shelly.GetDeviceInfo"))["result"]
    assert info["profile"] == "cover"
    keys = [c["key"] for c in (await r.call("Shelly.GetComponents"))["result"]["components"]]
    assert "cover:0" in keys and "switch:0" not in keys
    assert (await r.call("Webhook.List"))["result"]["hooks"] == []


async def test_same_profile_keeps_everything(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    await r.call("Webhook.Create", {"event": "switch.on", "urls": ["http://192.0.2.1/x"]})
    reply = await r.call("Shelly.SetProfile", {"name": "switch"})
    assert reply["result"] == {"profile_was": "switch"}
    assert not inst.tasks
    assert len((await r.call("Webhook.List"))["result"]["hooks"]) == 1


async def test_bad_profile(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    assert (await r.call("Shelly.SetProfile", {"name": "x"}))["error"]["code"] == INVALID_ARGUMENT


async def test_profile_change_from_outside(mock, rpc):
    inst, client = await mock("3em-gen3")
    await client.post("/_mock/profile", json={"name": "monophase"})
    await wait_up(inst)
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    assert {"em1:0", "em1:1", "em1:2", "em1data:2"} <= set(status)
    assert "em:0" not in status and "emdata:0" not in status


async def test_rgbww_profiles(mock, rpc):
    inst, client = await mock("pro-rgbww-pm")
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    assert "rgb:0" in status and "cct:0" in status and "light:0" not in status
    assert status["rgb:0"]["rgb"] == [255, 255, 255]
    names = (await r.call("Shelly.ListProfiles"))["result"]["profiles"]
    assert set(names) == {"light", "rgbcct", "cctx2", "rgbx2light"}


async def test_cct_range(mock, rpc):
    inst, client = await mock("pro-rgbww-pm")
    r = await rpc(client)
    assert (await r.call("CCT.Set", {"id": 0, "on": True, "ct": 3000}))["result"] is None
    assert (await r.call("CCT.Set", {"id": 0, "ct": 9000}))["error"]["code"] == INVALID_ARGUMENT
    note = await r.note()
    assert note["params"]["cct:0"] == {"output": True, "ct": 3000, "source": "WS_in"}


async def test_cover_moves_and_needs_a_known_position(mock, rpc):
    inst, client = await mock(cover_travel_s=0)
    await client.post("/_mock/profile", json={"name": "cover"})
    await wait_up(inst)
    r = await rpc(client)
    await r.call("Cover.GoToPosition", {"id": 0, "pos": 40})
    first, second = await r.note(), await r.note()
    assert first["params"]["cover:0"]["state"] == "opening"
    assert second["params"]["cover:0"] == {
        "state": "stopped",
        "current_pos": 40,
        "target_pos": None,
    }
    await client.post("/_mock/status", json={"key": "cover:0", "status": {"current_pos": None}})
    lost = await r.call("Cover.GoToPosition", {"id": 0, "pos": 10})
    assert lost["error"]["code"] == FAILED_PRECONDITION


async def test_reboot_drops_connections(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    await r.call("Shelly.Reboot")
    assert inst.down
    with pytest.raises(aiohttp.ClientError):
        await client.get("/shelly")
    await wait_up(inst)
    assert (await client.get("/shelly")).status == 200


async def reboot(inst, r):
    await r.call("Shelly.Reboot")
    await wait_up(inst)


async def test_reboot_keeps_config_and_restores_last_state(mock, rpc):
    inst, client = await mock("dimmer-gen4-us")
    r = await rpc(client)
    await r.call("Light.SetConfig", {"id": 0, "config": {"name": "Porch"}})
    await r.call("Light.Set", {"id": 0, "on": True, "brightness": 40})
    await reboot(inst, r)
    r = await rpc(client)
    assert (await r.call("Light.GetConfig", {"id": 0}))["result"]["name"] == "Porch"
    st = (await r.call("Light.GetStatus", {"id": 0}))["result"]
    assert st["output"] is True and st["brightness"] == 40


async def test_reboot_follows_initial_state(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    await r.call("Switch.SetConfig", {"id": 0, "config": {"initial_state": "off"}})
    await r.call("Switch.Set", {"id": 0, "on": True})
    await r.call("Switch.Set", {"id": 1, "on": True})
    await reboot(inst, r)
    r = await rpc(client)
    assert (await r.call("Switch.GetStatus", {"id": 0}))["result"]["output"] is False
    # switch:1 keeps match_input, and input:1 is off.
    assert (await r.call("Switch.GetStatus", {"id": 1}))["result"]["output"] is False
    await client.post("/_mock/status", json={"key": "input:1", "status": {"state": True}})
    await reboot(inst, r)
    r = await rpc(client)
    assert (await r.call("Switch.GetStatus", {"id": 1}))["result"]["output"] is True


async def test_overlapping_reboots_stay_down_until_the_last(mock):
    inst, client = await mock()
    inst.reboot_ms = 40
    first = inst.spawn(inst.reboot({}))
    await asyncio.sleep(0.02)
    second = inst.spawn(inst.reboot({}))
    await first
    assert inst.down is True
    await second
    assert inst.down is False


async def test_a_gen4_on_zigbee_has_the_zigbee_component(mock, rpc):
    inst, client = await mock("2pm-gen4-zigbee")
    r = await rpc(client)
    config, status = {"enable": True}, {"network_state": "joined"}
    assert (await r.call("Zigbee.GetConfig"))["result"] == config
    assert (await r.call("Zigbee.GetStatus"))["result"] == status
    assert (await r.call("Shelly.GetConfig"))["result"]["zigbee"] == config
    assert (await r.call("Shelly.GetStatus"))["result"]["zigbee"] == status
    params = {"include": ["config", "status"], "keys": ["zigbee"]}
    found = (await r.call("Shelly.GetComponents", params))["result"]["components"]
    assert found == [{"key": "zigbee", "status": status, "config": config}]
    assert "Zigbee.GetStatus" in (await r.call("Shelly.ListMethods"))["result"]["methods"]
