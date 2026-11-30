"""A sleeping battery device the way the driver uses one: the WebSocket refused
while asleep, the driver's named webhooks set while awake, and a wake calling
them with the readings filled in."""

import asyncio

import aiohttp
import pytest
from aiohttp import web

from mock_shelly.device import RESOURCE_EXHAUSTED


@pytest.fixture
async def listener(aiohttp_server):
    """Stands in for the driver's listener on the controller."""
    got = []

    async def hook(request):
        got.append(request.path_qs)
        return web.Response(text="OK")

    app = web.Application()
    app.router.add_get("/shelly", hook)
    server = await aiohttp_server(app)
    return {"base": f"http://127.0.0.1:{server.port}", "got": got}


async def wait_asleep(inst):
    for _ in range(100):
        if inst.device.asleep:
            return
        await asyncio.sleep(0.01)
    raise AssertionError("the device stayed awake")


async def test_websocket_refused_while_asleep(mock, rpc):
    inst, client = await mock("ht-gen3")
    await client.post("/_mock/sleep")
    with pytest.raises(aiohttp.ClientError):
        await client.ws_connect("/rpc")
    await client.post("/_mock/wake", json={"awake_ms": 300})
    r = await rpc(client)
    assert (await r.call("Shelly.GetDeviceInfo"))["result"]["app"] == "HTG3"


async def test_driver_webhooks_fire_on_wake(mock, rpc, listener):
    inst, client = await mock("ht-gen3")
    r = await rpc(client)
    foreign = await r.call(
        "Webhook.Create", {"event": "humidity.change", "urls": ["http://x/theirs"]}
    )
    url = listener["base"] + "/shelly?c=temperature:0&e=change&tC=${ev.tC}&tF=${ev.tF}"
    mine = await r.call(
        "Webhook.Create",
        {
            "cid": 0,
            "event": "temperature.change",
            "name": "c4-321-temperature0-change",
            "urls": [url],
        },
    )
    hooks = (await r.call("Webhook.List"))["result"]["hooks"]
    assert [h["name"] for h in hooks] == [None, "c4-321-temperature0-change"]
    assert foreign["result"]["id"] != mine["result"]["id"]

    await client.post("/_mock/sleep")
    body = {
        "status": {"temperature:0": {"tC": 18.5, "tF": 65.3}},
        "events": [{"key": "temperature:0", "event": "change", "data": {"tC": 18.5, "tF": 65.3}}],
    }
    await client.post("/_mock/wake", json=body)
    await wait_asleep(inst)
    for _ in range(50):
        if listener["got"]:
            break
        await asyncio.sleep(0.01)
    assert listener["got"] == ["/shelly?c=temperature:0&e=change&tC=18.5&tF=65.3"]


async def test_driver_webhooks_within_battery_limits(mock, rpc):
    inst, client = await mock("ht-gen3")
    r = await rpc(client)
    for i in range(10):
        assert "result" in await r.call(
            "Webhook.Create",
            {"event": "temperature.change", "name": f"c4-1-{i}", "urls": [f"http://x/{i}"]},
        )
    full = await r.call("Webhook.Create", {"event": "temperature.change", "urls": ["http://x/10"]})
    assert full["error"]["code"] == RESOURCE_EXHAUSTED
    assert "error" in await r.call("Webhook.Update", {"id": 1, "urls": ["a", "b", "c"]})
    assert "result" in await r.call("Webhook.Delete", {"id": 1})
    assert "result" in await r.call(
        "Webhook.Create", {"event": "humidity.change", "urls": ["http://x/again"]}
    )
