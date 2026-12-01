import asyncio
import hashlib
import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from mock_shelly.__main__ import load_profile  # noqa: E402
from mock_shelly.server import Instance  # noqa: E402


class FakeClock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now

    def advance(self, seconds):
        self.now += seconds


WALL = 1795000000.0


@pytest.fixture
def clock():
    return FakeClock()


@pytest.fixture
def mock(aiohttp_client, clock):
    """An instance on the aiohttp test server, with a fake clock and short reboots."""

    async def make(name="2pm-gen4", **overrides):
        profile = load_profile(name)
        profile.update(overrides)
        inst = Instance(
            profile, clock=clock, wall=lambda: WALL, reboot_ms=20, awake_ms=50, ota_ms=5
        )
        client = await aiohttp_client(inst.app)
        return inst, client

    return make


def sha256(text):
    return hashlib.sha256(text.encode()).hexdigest()


def digest_auth(challenge, password, nc, cnonce="c0ffee01"):
    """The client side, written from the Authentication page with plain hashlib."""
    realm, nonce = challenge["realm"], challenge["nonce"]
    ha1 = sha256(f"admin:{realm}:{password}")
    ha2 = sha256("dummy_method:dummy_uri")
    return {
        "realm": realm,
        "username": "admin",
        "nonce": nonce,
        "cnonce": cnonce,
        "nc": nc,
        "response": sha256(f"{ha1}:{nonce}:{nc}:{cnonce}:auth:{ha2}"),
        "algorithm": "SHA-256",
    }


class Rpc:
    """A WebSocket RPC client that keeps notifications apart from replies."""

    def __init__(self, ws, src="c4-test"):
        self.ws, self.src = ws, src
        self.next_id = 1
        self.notes = []

    async def call(self, method, params=None, auth=None, src=True):
        frame = {"id": self.next_id, "method": method}
        self.next_id += 1
        if src:
            frame["src"] = self.src
        if params is not None:
            frame["params"] = params
        if auth is not None:
            frame["auth"] = auth
        await self.ws.send_str(json.dumps(frame))
        while True:
            msg = json.loads((await self.ws.receive(timeout=1.0)).data)
            if "method" in msg:
                self.notes.append(msg)
                continue
            assert msg["id"] == frame["id"]
            return msg

    async def note(self, timeout=1.0):
        if self.notes:
            return self.notes.pop(0)
        return json.loads((await self.ws.receive(timeout=timeout)).data)

    async def nothing(self, timeout=0.05):
        if self.notes:
            raise AssertionError(f"unexpected {self.notes[0]}")
        try:
            msg = await self.ws.receive(timeout=timeout)
        except asyncio.TimeoutError:
            return True
        raise AssertionError(f"unexpected message {msg}")


@pytest.fixture
def rpc():
    async def make(client, src="c4-test"):
        return Rpc(await client.ws_connect("/rpc"), src)

    return make


async def wait_up(inst, timeout=1.0):
    for _ in range(int(timeout / 0.01)):
        await asyncio.sleep(0.01)
        if not inst.down and not inst.tasks:
            return
    raise AssertionError("instance did not come back")
