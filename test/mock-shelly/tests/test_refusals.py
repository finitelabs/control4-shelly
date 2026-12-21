"""A device that refuses a request, or answers busy for a while."""

import base64
import json

import aiohttp
import pytest
from yarl import URL

from conftest import digest_auth
from mock_shelly.device import UNAVAILABLE

BUSY = {"code": UNAVAILABLE, "message": "Resource unavailable"}


def set_action(port, name="out_on_url"):
    """The request that points an action at a port, as the driver sends it."""
    query = f"index=0&name={name}&enabled=true&urls[]=http%3A%2F%2F192.0.2.1%3A{port}%2Fgen1"
    return URL(f"/settings/actions?{query}", encoded=True)


async def test_a_gen1_device_refuses_only_what_matches_until_cleared(mock):
    inst, client = await mock("gen1-plug-s")
    await client.post("/_mock/refuse", json={"match": "name=out_on_url.*40345"})
    before = await (await client.get("/settings/actions")).json()
    assert (await client.get(set_action(40345))).status == 400
    assert await (await client.get("/settings/actions")).json() == before
    assert (await client.get(set_action(40345, "out_off_url"))).status == 200
    assert (await client.get(set_action(40001))).status == 200
    for clear in ({}, {"match": None}):
        await client.post("/_mock/refuse", json={"match": "^/settings/actions"})
        assert (await client.get("/settings/actions")).status == 400
        assert (await client.get("/settings")).status == 200
        await client.post("/_mock/refuse", json=clear)
        assert (await client.get(set_action(40345))).status == 200
    assert inst.device.actions["out_on_url"][0]["urls"] == ["http://192.0.2.1:40345/gen1"]


async def test_a_refused_command_does_nothing(mock):
    inst, client = await mock("gen1-plug-s")
    await client.post("/_mock/refuse", json={"match": "turn="})
    assert (await client.get("/relay/0?turn=on")).status == 400
    assert (await (await client.get("/relay/0")).json())["ison"] is False


async def test_a_refusal_comes_after_the_login(mock):
    inst, client = await mock("gen1-plug-s", password="pw")
    await client.post("/_mock/refuse", json={"match": "^/s"})
    good = {"Authorization": "Basic " + base64.b64encode(b"admin:pw").decode()}
    assert (await client.get("/settings")).status == 401
    assert (await client.get("/settings", headers=good)).status == 400
    assert (await client.get("/shelly")).status == 400


async def test_refuse_and_busy_are_for_their_own_generation(mock):
    _, gen1 = await mock("gen1-plug-s")
    _, gen2 = await mock()
    assert (await gen1.post("/_mock/busy", json={"method": "Switch.Set"})).status == 404
    assert (await gen2.post("/_mock/refuse", json={"match": "x"})).status == 404
    assert (await gen1.post("/_mock/refuse", json={"match": "("})).status == 400
    assert (await gen2.post("/_mock/busy", json={})).status == 400


async def test_a_busy_method_changes_nothing_then_works(mock, rpc):
    inst, client = await mock("flood-s-gen4")
    r = await rpc(client)
    before = (await r.call("Shelly.GetConfig"))["result"]
    params = {"id": 0, "config": {"alarm_mode": "rain"}}
    await client.post("/_mock/busy", json={"method": "Flood.SetConfig"})
    assert (await r.call("Flood.SetConfig", params))["error"] == BUSY
    assert (await r.call("Shelly.GetConfig"))["result"] == before
    assert await r.nothing()
    assert "result" in await r.call("Flood.SetConfig", params)
    assert (await r.call("Flood.GetConfig", {"id": 0}))["result"]["alarm_mode"] == "rain"


async def test_busy_calls_are_counted_over_websocket_and_http_alike(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    body = {"method": "Switch.Set", "code": -108, "message": "Try later", "times": 3}
    error = {"code": -108, "message": "Try later"}
    params = {"id": 0, "on": True}
    await client.post("/_mock/busy", json=body)
    assert (await r.call("Switch.Set", params))["error"] == error
    assert "result" in await r.call("Switch.GetStatus", {"id": 0}), "another method still works"
    resp = await client.get("/rpc/Switch.Set?id=0&on=true")
    assert resp.status == 500 and await resp.json() == error
    frame = {"id": 1, "method": "Switch.Set", "params": params}
    assert (await (await client.post("/rpc", json=frame)).json())["error"] == error
    assert (await r.call("Switch.Set", params))["result"] == {"was_on": False}


async def test_busy_is_cleared_with_times_0(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    await client.post("/_mock/busy", json={"method": "Switch.Toggle", "times": 5})
    assert (await r.call("Switch.Toggle", {"id": 0}))["error"] == BUSY
    await client.post("/_mock/busy", json={"method": "Switch.Toggle", "times": 0})
    assert (await r.call("Switch.Toggle", {"id": 0}))["result"] == {"was_on": False}


async def test_a_call_that_fails_the_login_is_not_a_busy_one(mock, rpc):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    await client.post("/_mock/busy", json={"method": "Shelly.GetStatus"})
    assert (await client.get("/rpc/Shelly.GetStatus")).status == 401
    reply = await r.call("Shelly.GetStatus")
    assert reply["error"]["code"] == 401
    ch = json.loads(reply["error"]["message"])
    busy = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000001"))
    assert busy["error"] == BUSY
    assert "result" in await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000002"))


async def test_a_sleeping_device_answers_nothing_rather_than_busy(mock, rpc):
    inst, client = await mock("flood-s-gen4")
    await client.post("/_mock/busy", json={"method": "Flood.GetConfig"})
    await client.post("/_mock/sleep")
    with pytest.raises(aiohttp.ClientError):
        await client.get("/rpc/Flood.GetConfig?id=0")
    await client.post("/_mock/wake", json={"awake_ms": 300})
    r = await rpc(client)
    assert (await r.call("Flood.GetConfig", {"id": 0}))["error"] == BUSY
    assert "result" in await r.call("Flood.GetConfig", {"id": 0})
