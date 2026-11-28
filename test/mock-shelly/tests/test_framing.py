import json

from mock_shelly.device import NO_HANDLER, NOT_FOUND


async def test_reply_echoes_id_and_addresses_the_caller(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    reply = await r.call("Shelly.GetDeviceInfo")
    assert reply["id"] == 1
    assert reply["src"] == "shelly2pmg4-02000000a001"
    assert reply["dst"] == "c4-test"
    info = reply["result"]
    assert info["gen"] == 4
    assert info["mac"] == "02000000A001"
    assert info["profile"] == "switch"
    assert info["auth_en"] is False
    assert info["auth_domain"] is None


async def test_reply_without_src_has_no_dst(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    reply = await r.call("Shelly.GetDeviceInfo", src=False)
    assert "dst" not in reply
    assert reply["result"]["id"] == inst.device.id


async def test_unknown_method_is_404(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    reply = await r.call("Nope.Nothing")
    assert reply["error"] == {"code": NO_HANDLER, "message": "No handler for Nope.Nothing"}


async def test_unknown_component_id_is_not_found(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    reply = await r.call("Switch.Set", {"id": 7, "on": True})
    assert reply["error"]["code"] == NOT_FOUND


async def test_bad_frame_gets_an_error(mock):
    inst, client = await mock()
    ws = await client.ws_connect("/rpc")
    await ws.send_str("not json")
    reply = json.loads((await ws.receive(timeout=1)).data)
    assert "error" in reply


async def test_get_components_includes_only_what_is_asked(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    bare = (await r.call("Shelly.GetComponents"))["result"]
    assert {"key": "switch:0"} in bare["components"]
    assert bare["total"] == len(bare["components"])
    full = (await r.call("Shelly.GetComponents", {"include": ["status", "config"]}))["result"]
    sw = next(c for c in full["components"] if c["key"] == "switch:1")
    assert sw["status"]["output"] is False
    assert sw["config"]["id"] == 1
    some = (await r.call("Shelly.GetComponents", {"keys": ["input:0"]}))["result"]
    assert [c["key"] for c in some["components"]] == ["input:0"]


async def test_status_and_config_cover_every_component(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    config = (await r.call("Shelly.GetConfig"))["result"]
    assert set(status) == set(config)
    assert {"sys", "wifi", "switch:0", "switch:1", "input:0", "input:1"} <= set(status)
    assert status["switch:0"]["apower"] == 0.0
    sw = (await r.call("Switch.GetStatus", {"id": 1}))["result"]
    assert sw == status["switch:1"]


async def test_http_method_paths(mock):
    inst, client = await mock()
    resp = await client.get("/rpc/Switch.Set?id=0&on=true")
    assert resp.status == 200
    assert await resp.json() == {"was_on": False}
    resp = await client.post(
        "/rpc", json={"id": 9, "method": "Switch.GetStatus", "params": {"id": 0}}
    )
    frame = await resp.json()
    assert frame["id"] == 9 and frame["result"]["output"] is True
    resp = await client.post("/rpc/Switch.Toggle", json={"id": 0})
    assert await resp.json() == {"was_on": True}
    resp = await client.get("/shelly")
    assert (await resp.json())["id"] == inst.device.id


async def test_http_unknown_method_is_404(mock):
    inst, client = await mock("presence-gen4")
    resp = await client.get("/rpc/Shelly.ListProfiles")
    assert resp.status == 404


async def test_presence_gen4_has_the_probed_components(mock, rpc):
    inst, client = await mock("presence-gen4")
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    assert status["presencezone:200"] == {"id": 200, "value": False, "num_objects": 0}
    assert status["illuminance:0"]["illumination"] == "dark"
    config = (await r.call("Shelly.GetConfig"))["result"]
    assert config["presence"]["main_zone"] == "presencezone:200"
    assert not any(k.startswith("bthome") for k in status)
    info = (await r.call("Shelly.GetDeviceInfo"))["result"]
    assert info["app"] == "PresenceG4ZB" and "profile" not in info
