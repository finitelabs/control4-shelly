"""SHA-256 digest auth in the 2.x firmware's form.

From https://shelly-api-docs.shelly.cloud/gen2/General/Authentication:
- The user is always "admin" and ha1 = SHA256("admin:<realm>:<password>"), where the realm is
  the device's auth_domain.
- Over the WebSocket the challenge is an error frame, code 401, whose message is a JSON
  object. The client answers with an "auth" object in the next request; there,
  ha2 = SHA256("dummy_method:dummy_uri").
- The nonce is base64 text and nc an 8-hex-digit string that must strictly increase.
- A nonce lasts an hour or 30,000 requests, then the device answers 401 with stale=true.
- Repeated failures are answered with 429: 10 s from the 11th failure, up to 5 minutes after
  the 40th. At most 32 nonces are tracked; when all are live the device throttles with 429.
"""

import base64
import hashlib
import os
import re
import time

USER = "admin"
NONCE_TTL = 3600.0
NONCE_MAX_USES = 30000
MAX_NONCES = 32
FULL_THROTTLE = 2.0
NC_RE = re.compile(r"^[0-9a-fA-F]{8}$")


def sha256(text):
    return hashlib.sha256(text.encode()).hexdigest()


def make_ha1(realm, password):
    return sha256(f"{USER}:{realm}:{password}")


RPC_HA2 = sha256("dummy_method:dummy_uri")


def response(ha1, nonce, nc, cnonce, ha2=RPC_HA2):
    return sha256(f"{ha1}:{nonce}:{nc}:{cnonce}:auth:{ha2}")


class AuthError(Exception):
    """code 401 carries a challenge; code 429 carries none."""

    def __init__(self, code, challenge=None):
        super().__init__(code)
        self.code = code
        self.challenge = challenge


class Digest:
    def __init__(self, realm, clock=time.monotonic):
        self.realm = realm
        self.clock = clock
        self.ha1 = None
        self.nonces = {}
        self.failures = 0
        self.locked_until = 0.0
        self.throttled_until = 0.0

    @property
    def enabled(self):
        return self.ha1 is not None

    def set_password(self, password):
        self.ha1 = None if password is None else make_ha1(self.realm, password)
        self.nonces.clear()

    def reset(self):
        """A reboot forgets every nonce and failure count."""
        self.nonces.clear()
        self.failures = 0
        self.locked_until = 0.0
        self.throttled_until = 0.0

    def set_ha1(self, ha1):
        self.ha1 = ha1
        self.nonces.clear()

    def expire_nonces(self):
        for n in self.nonces.values():
            n["created"] = -NONCE_TTL - 1

    # ---- nonces ------------------------------------------------------------------------------

    def _live(self, n):
        return self.clock() - n["created"] < NONCE_TTL and n["uses"] < NONCE_MAX_USES

    def new_nonce(self):
        now = self.clock()
        for k in [k for k, n in self.nonces.items() if not self._live(n)]:
            del self.nonces[k]
        if len(self.nonces) >= MAX_NONCES:
            if now < self.throttled_until:
                raise AuthError(429)
            if self.throttled_until == 0.0:
                self.throttled_until = now + FULL_THROTTLE
                raise AuthError(429)
            oldest = min(self.nonces, key=lambda k: self.nonces[k]["created"])
            del self.nonces[oldest]
            self.throttled_until = 0.0
        nonce = base64.b64encode(os.urandom(18)).decode()
        self.nonces[nonce] = {"created": now, "uses": 0, "nc": 0}
        return nonce

    def challenge(self, stale=False):
        ch = {
            "auth_type": "digest",
            "nonce": self.new_nonce(),
            "realm": self.realm,
            "algorithm": "SHA-256",
        }
        if stale:
            ch["stale"] = True
        return ch

    # ---- checks ------------------------------------------------------------------------------

    def _lockout(self):
        if self.failures > 40:
            return 300.0
        if self.failures > 10:
            return 10.0
        return 0.0

    def _verify(self, nonce, nc, cnonce, given, ha2, realm, username):
        now = self.clock()
        if now < self.locked_until:
            raise AuthError(429)
        if username != USER or realm != self.realm:
            raise AuthError(401, self.challenge())
        n = self.nonces.get(nonce)
        if n is None:
            raise AuthError(401, self.challenge())
        if not self._live(n):
            del self.nonces[nonce]
            raise AuthError(401, self.challenge(stale=True))
        if not isinstance(nc, str) or not NC_RE.match(nc) or int(nc, 16) <= n["nc"]:
            raise AuthError(401, self.challenge())
        if given != response(self.ha1, nonce, nc, cnonce, ha2):
            self.failures += 1
            self.locked_until = now + self._lockout()
            raise AuthError(401, self.challenge())
        n["nc"] = int(nc, 16)
        n["uses"] += 1
        self.failures = 0

    def check_rpc(self, auth):
        """Raises AuthError unless the frame's auth object is good."""
        if not self.enabled:
            return
        if not isinstance(auth, dict):
            if self.clock() < self.locked_until:
                raise AuthError(429)
            raise AuthError(401, self.challenge())
        self._verify(
            auth.get("nonce"),
            auth.get("nc"),
            auth.get("cnonce"),
            auth.get("response"),
            RPC_HA2,
            auth.get("realm"),
            auth.get("username"),
        )

    def check_http(self, method, header):
        """The same check for an HTTP Authorization header."""
        if not self.enabled:
            return
        fields = parse_digest(header)
        if fields is None:
            if self.clock() < self.locked_until:
                raise AuthError(429)
            raise AuthError(401, self.challenge())
        ha2 = sha256(f"{method}:{fields.get('uri', '')}")
        self._verify(
            fields.get("nonce"),
            fields.get("nc"),
            fields.get("cnonce"),
            fields.get("response"),
            ha2,
            fields.get("realm"),
            fields.get("username"),
        )


def www_authenticate(ch):
    out = f'Digest qop="auth", realm="{ch["realm"]}", nonce="{ch["nonce"]}", algorithm=SHA-256'
    if ch.get("stale"):
        out += ", stale=true"
    return out


def parse_digest(header):
    if not header or not header.startswith("Digest "):
        return None
    return {k: v1 or v2 for k, v1, v2 in re.findall(r'(\w+)=(?:"([^"]*)"|([^\s,]+))', header[7:])}
