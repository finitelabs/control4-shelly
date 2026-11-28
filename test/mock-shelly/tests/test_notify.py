import asyncio

import aiohttp
import pytest
from aiohttp import web

from conftest import WALL
from mock_shelly.device import RESOURCE_EXHAUSTED, delta


def test_delta_sends_changes_and_nulls_removed_keys():
    old = {"output": False, "apower": 0.0, "aenergy": {"total": 1.0, "by_minute": [0, 0, 0]}}
    new = {"output": True, "apower": 0.0, "aenergy": {"total": 2.0, "by_minute": [0, 0, 0]}}
    assert delta(old, new) == {"output": True, "aenergy": {"total": 2.0}}
    assert delta({"a": 1, "b": 2}, {"a": 1}) == {"b": None}
    assert delta(new, new) == {}


async def test_notify_status_carries_only_the_change(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    reply = await r.call("Switch.Set", {"id": 0, "on": True})
    assert reply["result"] == {"was_on": False}
    note = await r.note()
    assert note["method"] == "NotifyStatus"
    assert note["src"] == inst.device.id and note["dst"] == "c4-test"
    assert note["params"] == {"ts": WALL, "switch:0": {"output": True, "source": "WS_in"}}


async def test_no_note_when_nothing_changes(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    await r.call("Switch.Set", {"id": 0, "on": True})
    await r.note()
    await r.call("Switch.Set", {"id": 0, "on": True})
    assert await r.nothing()


async def test_only_clients_that_sent_a_src_are_notified(mock, rpc):
    inst, client = await mock()
    quiet = await rpc(client)
    await quiet.call("Shelly.GetDeviceInfo", src=False)
    loud = await rpc(client, "other")
    await loud.call("Shelly.GetDeviceInfo")
    await client.post("/_mock/status", json={"key": "input:0", "status": {"state": True}})
    note = await loud.note()
    assert note["dst"] == "other"
    assert note["params"]["input:0"] == {"state": True}
    assert await quiet.nothing()


async def test_removed_status_key_is_sent_as_null(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    await r.call("Shelly.GetDeviceInfo")
    await client.post("/_mock/status", json={"key": "switch:0", "status": {"temperature": None}})
    note = await r.note()
    assert note["params"]["switch:0"] == {"temperature": None}


async def test_notify_event(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    await r.call("Shelly.GetDeviceInfo")
    await client.post("/_mock/event", json={"key": "input:0", "event": "single_push"})
    note = await r.note()
    assert note["method"] == "NotifyEvent"
    assert note["params"]["events"] == [
        {"component": "input:0", "id": 0, "event": "single_push", "ts": WALL}
    ]


async def test_notify_full_status(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    await r.call("Shelly.GetDeviceInfo")
    await client.post("/_mock/full_status")
    note = await r.note()
    assert note["method"] == "NotifyFullStatus"
    assert "switch:0" in note["params"] and "sys" in note["params"]


async def test_config_change_emits_config_changed(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    reply = await r.call("Switch.SetConfig", {"id": 0, "config": {"name": "Porch"}})
    assert reply["result"] == {"restart_required": False}
    note = await r.note()
    ev = note["params"]["events"][0]
    assert ev["component"] == "sys" and ev["event"] == "config_changed"
    cfg = (await r.call("Switch.GetConfig", {"id": 0}))["result"]
    assert cfg["name"] == "Porch"


@pytest.fixture
async def receiver(aiohttp_server):
    """An HTTP server that records webhook GETs and WebSocket frames."""
    got = {"hooks": [], "frames": []}

    async def hook(request):
        got["hooks"].append(request.path_qs)
        return web.Response(text="ok")

    async def ws(request):
        sock = web.WebSocketResponse()
        await sock.prepare(request)
        async for msg in sock:
            got["frames"].append(msg.json())
        return sock

    app = web.Application()
    app.router.add_get("/hook/{tail:.*}", hook)
    app.router.add_get("/ws", ws)
    server = await aiohttp_server(app)
    got["base"] = f"http://127.0.0.1:{server.port}"
    return got


async def test_webhook_fires_on_switch_on(mock, rpc, receiver):
    inst, client = await mock()
    r = await rpc(client)
    url = receiver["base"] + "/hook/on?id=${ev.id}"
    created = await r.call("Webhook.Create", {"cid": 1, "event": "switch.on", "urls": [url]})
    assert created["result"] == {"id": 1, "rev": 1}
    await r.call("Switch.Set", {"id": 0, "on": True})
    assert receiver["hooks"] == []
    await r.call("Switch.Set", {"id": 1, "on": True})
    for _ in range(50):
        if receiver["hooks"]:
            break
        await asyncio.sleep(0.01)
    assert receiver["hooks"] == ["/hook/on?id=1"]


async def test_webhook_limits(mock, rpc):
    inst, client = await mock("flood-s-gen4")
    r = await rpc(client)
    for i in range(10):
        reply = await r.call("Webhook.Create", {"event": "flood.alarm", "urls": [f"http://x/{i}"]})
        assert "result" in reply
    full = await r.call("Webhook.Create", {"event": "flood.alarm", "urls": ["http://x/10"]})
    assert full["error"]["code"] == RESOURCE_EXHAUSTED
    three = await r.call("Webhook.Update", {"id": 1, "urls": ["a", "b", "c"]})
    assert "error" in three
    hooks = (await r.call("Webhook.List"))["result"]
    assert len(hooks["hooks"]) == 10
    await r.call("Webhook.DeleteAll")
    assert (await r.call("Webhook.List"))["result"]["hooks"] == []


async def test_battery_device_sleeps_and_reports_on_wake(mock, rpc, receiver):
    inst, client = await mock("ht-gen3")
    r = await rpc(client)
    await r.call(
        "Webhook.Create",
        {"event": "temperature.change", "urls": [receiver["base"] + "/hook/t?c=${ev.tC}"]},
    )
    await r.call(
        "WS.SetConfig",
        {"config": {"enable": True, "server": receiver["base"].replace("http", "ws") + "/ws"}},
    )
    await client.post("/_mock/sleep")
    with pytest.raises(aiohttp.ClientError):
        await client.get("/shelly")

    body = {
        "status": {"temperature:0": {"tC": 23.5, "tF": 74.3}},
        "events": [{"key": "temperature:0", "event": "change", "data": {"tC": 23.5}}],
    }
    await client.post("/_mock/wake", json=body)
    await asyncio.sleep(0.02)
    assert (await client.get("/shelly")).status == 200
    for _ in range(50):
        await asyncio.sleep(0.01)
        if inst.device.asleep:
            break
    assert inst.device.asleep
    assert receiver["hooks"] == ["/hook/t?c=23.5"]
    methods = [f["method"] for f in receiver["frames"]]
    assert methods == ["NotifyFullStatus", "NotifyEvent", "NotifyEvent"]
    full = receiver["frames"][0]["params"]
    assert full["temperature:0"]["tC"] == 23.5
    assert receiver["frames"][-1]["params"]["events"][0]["event"] == "sleep"


async def test_nested_null_removes_the_nested_key(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    await r.call("Shelly.GetDeviceInfo")
    patch = {"temperature": {"tF": None}}
    await client.post("/_mock/status", json={"key": "switch:0", "status": patch})
    assert (await r.note())["params"]["switch:0"] == patch
    assert inst.device.components["switch:0"]["status"]["temperature"] == {"tC": 35.0}
