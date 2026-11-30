import json
import ssl

import aiohttp

from conftest import Rpc, digest_auth, load_profile, wait_up
from mock_shelly.device import INVALID_ARGUMENT
from mock_shelly.server import Instance, throwaway_ca


async def test_enhanced_security_can_only_be_turned_on(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    cfg = (await r.call("Sys.GetConfig"))["result"]
    assert cfg["device"]["enhanced_security"] is False
    on = {"config": {"device": {"enhanced_security": True}}}
    assert (await r.call("Sys.SetConfig", on))["result"] == {"restart_required": True}
    assert (await r.call("Sys.GetStatus"))["result"]["restart_required"] is True
    off = {"config": {"device": {"enhanced_security": False}}}
    assert (await r.call("Sys.SetConfig", off))["error"]["code"] == INVALID_ARGUMENT
    assert (await client.get("/shelly", allow_redirects=False)).status == 200

    await r.call("Shelly.Reboot")
    await wait_up(inst)
    resp = await client.get("/rpc/Shelly.GetStatus", allow_redirects=False)
    assert resp.status == 301
    assert resp.headers["Location"].startswith("https://")
    assert resp.headers["Location"].endswith("/rpc/Shelly.GetStatus")


async def test_factory_unit_redirects_and_is_read_only(mock):
    inst, client = await mock(enhanced_security=True)
    resp = await client.get("/shelly", allow_redirects=False)
    assert resp.status == 301
    inst.device.enhanced_security = False  # look past the redirect at the RPC layer
    resp = await client.post(
        "/rpc",
        json={
            "id": 1,
            "method": "Sys.SetConfig",
            "params": {"config": {"device": {"enhanced_security": False}}},
        },
    )
    assert (await resp.json())["error"]["code"] == INVALID_ARGUMENT


async def test_the_control_turns_it_on(mock):
    inst, client = await mock()
    await client.post("/_mock/enhanced_security")
    assert (await client.get("/shelly", allow_redirects=False)).status == 301
    assert (await client.get("/_mock/state")).status == 200


async def test_tls_listener_serves_rpc_and_websocket():
    inst = Instance(load_profile("2pm-gen4"), "127.0.0.1", 0, tls_port=0, reboot_ms=20)
    inst.device.turn_on_enhanced_security()
    await inst.start()
    try:
        ctx = ssl.create_default_context()
        throwaway_ca().configure_trust(ctx)
        base = f"https://127.0.0.1:{inst.tls_port}"
        async with aiohttp.ClientSession() as s:
            plain = await s.get(f"http://127.0.0.1:{inst.port}/shelly", allow_redirects=False)
            assert plain.headers["Location"] == f"https://127.0.0.1:{inst.tls_port}/shelly"
            resp = await s.get(f"{base}/shelly", ssl=ctx)
            assert (await resp.json())["id"] == inst.device.id
            ws = await s.ws_connect(f"wss://127.0.0.1:{inst.tls_port}/rpc", ssl=ctx)
            await ws.send_json({"id": 1, "src": "t", "method": "Sys.GetConfig"})
            reply = await ws.receive_json(timeout=1)
            assert reply["result"]["device"]["enhanced_security"] is True
            await ws.close()
            ca = await (await s.get(f"http://127.0.0.1:{inst.port}/_mock/ca.pem")).text()
            assert "BEGIN CERTIFICATE" in ca
    finally:
        await inst.stop()


async def test_a_plain_websocket_upgrade_is_redirected(mock):
    inst, client = await mock(enhanced_security=True)
    resp = await client.get(
        "/rpc",
        headers={
            "Upgrade": "websocket",
            "Connection": "Upgrade",
            "Sec-WebSocket-Version": "13",
            "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==",
        },
        allow_redirects=False,
    )
    assert resp.status == 301
    assert resp.headers["Location"].startswith("https://")
    assert resp.headers["Location"].endswith("/rpc")


async def test_digest_auth_over_wss():
    inst = Instance(load_profile("2pm-gen4"), "127.0.0.1", 0, tls_port=0, reboot_ms=20)
    inst.device.turn_on_enhanced_security()
    inst.device.set_password("pw")
    await inst.start()
    try:
        ctx = ssl.create_default_context()
        throwaway_ca().configure_trust(ctx)
        async with aiohttp.ClientSession() as s:
            ws = await s.ws_connect(f"wss://127.0.0.1:{inst.tls_port}/rpc", ssl=ctx)
            r = Rpc(ws)
            refused = await r.call("Shelly.GetStatus")
            assert refused["error"]["code"] == 401
            ch = json.loads(refused["error"]["message"])
            ok = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000001"))
            assert "switch:0" in ok["result"]
            await ws.close()
    finally:
        await inst.stop()
