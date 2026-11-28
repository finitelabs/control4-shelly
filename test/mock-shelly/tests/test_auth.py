import base64
import json

import pytest

from conftest import digest_auth, sha256, wait_up
from mock_shelly import auth

# Computed separately with Python's hashlib from the Authentication page's formulas.
VECTOR = {
    "realm": "shellyplus1-02000000c0de",
    "password": "mock-password",
    "nonce": "bW9jay1ub25jZS0wMDAx",
    "nc": "00000001",
    "cnonce": "0a1b2c3d",
    "ha1": "83e7dcc65160b684ddf5fa63936c2dd1c76122c4cee5a7fb2bdbcbda553a9302",
    "ha2": "6370ec69915103833b5222b368555393393f098bfbfbb59f47e0590af135f062",
    "response": "aa9ab6a33f13b4bbcce7a17cbdb4466c0713ac9ba4f498cd8af0d43e6d507e65",
}


def test_reference_vector():
    v = VECTOR
    assert auth.make_ha1(v["realm"], v["password"]) == v["ha1"]
    assert auth.RPC_HA2 == v["ha2"]
    assert auth.response(v["ha1"], v["nonce"], v["nc"], v["cnonce"]) == v["response"]


async def challenge_of(r, method="Shelly.GetStatus"):
    reply = await r.call(method)
    assert reply["error"]["code"] == 401
    return json.loads(reply["error"]["message"])


async def test_challenge_frame(mock, rpc):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    ch = await challenge_of(r)
    assert ch["auth_type"] == "digest"
    assert ch["algorithm"] == "SHA-256"
    assert ch["realm"] == inst.device.auth_domain == inst.device.id
    assert base64.b64decode(ch["nonce"])
    assert "nc" not in ch and "stale" not in ch


async def test_device_info_needs_no_auth(mock, rpc):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    info = (await r.call("Shelly.GetDeviceInfo"))["result"]
    assert info["auth_en"] is True
    assert info["auth_domain"] == inst.device.id


async def test_device_info_alone_does_not_subscribe(mock, rpc):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    await r.call("Shelly.GetDeviceInfo")
    await client.post("/_mock/status", json={"key": "input:0", "status": {"state": True}})
    assert await r.nothing()


async def test_realm_is_auth_domain_when_it_differs_from_id(mock, rpc):
    inst, client = await mock(password="pw", auth_domain="shellymock-02000000a0ff")
    r = await rpc(client)
    ch = await challenge_of(r)
    assert ch["realm"] == "shellymock-02000000a0ff" != inst.device.id
    ok = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000001"))
    assert "result" in ok


async def test_good_auth_passes_and_subscribes(mock, rpc):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    ch = await challenge_of(r)
    assert inst.clients[0].subscribed is False
    ok = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000001"))
    assert "switch:0" in ok["result"]
    assert inst.clients[0].subscribed is True
    again = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000002"))
    assert "result" in again


async def test_nc_must_increase_and_be_eight_hex_digits(mock, rpc):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    ch = await challenge_of(r)
    assert "result" in await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000005"))
    replay = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000005"))
    assert replay["error"]["code"] == 401
    as_int = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", 6))
    assert as_int["error"]["code"] == 401


async def test_wrong_password_is_401(mock, rpc):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    ch = await challenge_of(r)
    bad = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "nope", "00000001"))
    assert bad["error"]["code"] == 401


async def test_stale_after_an_hour(mock, rpc, clock):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    ch = await challenge_of(r)
    clock.advance(3601)
    reply = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000001"))
    stale = json.loads(reply["error"]["message"])
    assert stale["stale"] is True
    assert stale["nonce"] != ch["nonce"]
    ok = await r.call("Shelly.GetStatus", auth=digest_auth(stale, "pw", "00000001"))
    assert "result" in ok


async def test_stale_after_the_control_expires_nonces(mock, rpc):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    ch = await challenge_of(r)
    await client.post("/_mock/expire_nonces")
    reply = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000001"))
    assert json.loads(reply["error"]["message"])["stale"] is True


async def test_backoff_answers_429(mock, rpc, clock):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    ch = await challenge_of(r)
    for i in range(11):
        reply = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "bad", f"{i + 1:08x}"))
        assert reply["error"]["code"] == 401
        ch = json.loads(reply["error"]["message"])
    locked = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000001"))
    assert locked["error"]["code"] == 429
    clock.advance(11)
    ok = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000001"))
    assert "result" in ok


def http_digest_header(challenge, method, uri, password="pw"):
    fields = auth.parse_digest(challenge)
    ha1 = sha256(f"admin:{fields['realm']}:{password}")
    ha2 = sha256(f"{method}:{uri}")
    nc, cnonce = "00000001", "abcd1234"
    resp_hash = sha256(f"{ha1}:{fields['nonce']}:{nc}:{cnonce}:auth:{ha2}")
    return (
        f'Digest username="admin", realm="{fields["realm"]}", nonce="{fields["nonce"]}", '
        f'uri="{uri}", algorithm=SHA-256, response="{resp_hash}", qop=auth, nc={nc}, '
        f'cnonce="{cnonce}"'
    )


async def test_http_digest(mock):
    inst, client = await mock(password="pw")
    uri = "/rpc/Shelly.GetStatus"
    resp = await client.get(uri)
    assert resp.status == 401
    fields = auth.parse_digest(resp.headers["WWW-Authenticate"])
    assert fields["algorithm"] == "SHA-256" and fields["qop"] == "auth"
    header = http_digest_header(resp.headers["WWW-Authenticate"], "GET", uri)
    resp = await client.get(uri, headers={"Authorization": header})
    assert resp.status == 200
    assert (await client.get("/shelly")).status == 200


async def test_http_digest_on_post_rpc(mock):
    inst, client = await mock(password="pw")
    frame = {"id": 1, "method": "Shelly.GetStatus"}
    resp = await client.post("/rpc", json=frame)
    assert resp.status == 401
    header = http_digest_header(resp.headers["WWW-Authenticate"], "POST", "/rpc")
    resp = await client.post("/rpc", json=frame, headers={"Authorization": header})
    assert resp.status == 200
    body = await resp.json()
    assert "result" in body and "error" not in body


async def test_set_auth_and_the_password_control(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    ha1 = sha256(f"admin:{inst.device.auth_domain}:secret")
    params = {"user": "admin", "realm": inst.device.auth_domain, "ha1": ha1}
    assert (await r.call("Shelly.SetAuth", params))["result"] is None
    ch = await challenge_of(r)
    assert "result" in await r.call("Shelly.GetStatus", auth=digest_auth(ch, "secret", "00000001"))
    await client.post("/_mock/password", json={"password": None})
    assert "result" in await r.call("Shelly.GetStatus")


async def test_reboot_forgets_nonces_and_failures(mock, rpc):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    ch = await challenge_of(r)
    assert "result" in await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000001"))
    for nc in range(2, 13):
        await r.call("Shelly.GetStatus", auth=digest_auth(ch, "nope", f"{nc:08x}"))
    assert inst.device.auth.locked_until > 0
    await client.post("/_mock/reboot")
    await wait_up(inst)
    r = await rpc(client)
    old = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000020"))
    assert old["error"]["code"] == 401
    fresh = json.loads(old["error"]["message"])
    assert "result" in await r.call("Shelly.GetStatus", auth=digest_auth(fresh, "pw", "00000001"))


async def test_wrong_username_or_realm_is_401(mock, rpc):
    inst, client = await mock(password="pw")
    r = await rpc(client)
    ch = await challenge_of(r)
    bad_user = {**digest_auth(ch, "pw", "00000001"), "username": "root"}
    assert (await r.call("Shelly.GetStatus", auth=bad_user))["error"]["code"] == 401
    bad_realm = {**digest_auth(ch, "pw", "00000002"), "realm": "shellymock-02000000ffff"}
    assert (await r.call("Shelly.GetStatus", auth=bad_realm))["error"]["code"] == 401


def failing(d, nonce):
    with pytest.raises(auth.AuthError) as e:
        d.check_rpc(
            {
                "realm": d.realm,
                "username": "admin",
                "nonce": nonce,
                "nc": "00000001",
                "cnonce": "c",
                "response": "0" * 64,
            }
        )
    return e.value.code


def test_lockout_grows_to_five_minutes_after_40_failures(clock):
    d = auth.Digest("shellymock-02000000a0ff", clock)
    d.set_password("pw")
    nonce = d.new_nonce()
    for _ in range(41):
        assert failing(d, nonce) == 401
        # Each 401 carries a new challenge; drop those so the 32-nonce throttle stays out.
        d.nonces = {nonce: d.nonces[nonce]}
        clock.advance(11)
    clock.advance(-11)
    assert d.locked_until - clock() == 300.0
    clock.advance(11)
    with pytest.raises(auth.AuthError) as e:
        d.check_rpc(None)
    assert e.value.code == 429


def test_33rd_live_nonce_is_throttled(clock):
    d = auth.Digest("shellymock-02000000a0ff", clock)
    d.set_password("pw")
    for _ in range(auth.MAX_NONCES):
        d.new_nonce()
    with pytest.raises(auth.AuthError) as e:
        d.new_nonce()
    assert e.value.code == 429
    clock.advance(auth.FULL_THROTTLE + 0.1)
    d.new_nonce()
    assert len(d.nonces) == auth.MAX_NONCES


async def test_nonce_goes_stale_after_its_use_limit(mock, rpc, monkeypatch):
    monkeypatch.setattr(auth, "NONCE_MAX_USES", 2)
    inst, client = await mock(password="pw")
    r = await rpc(client)
    ch = await challenge_of(r)
    for nc in ("00000001", "00000002"):
        assert "result" in await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", nc))
    spent = await r.call("Shelly.GetStatus", auth=digest_auth(ch, "pw", "00000003"))
    assert json.loads(spent["error"]["message"])["stale"] is True
