"""HTTP and WebSocket front end for one mock device, plus the control API.

Gen2+ framing follows https://shelly-api-docs.shelly.cloud/gen2/General/RPCProtocol and
General/RPCChannels: a request is {id, src, method, params, auth?}; the reply is
{id, src, dst, result} or {id, src, dst, error: {code, message}}. A WebSocket client gets
notifications only after it sends a request with a src. HTTP takes a full frame by POST to
/rpc, or GET or POST to /rpc/<Method>.

The control API lives under /_mock/, a path Shelly never serves, and plays the world outside
the API: a sensor reading, a button press, a battery device waking, a profile change from the
app, a password set elsewhere.
"""

import asyncio
import json
import logging
import re
import socket
import ssl

from aiohttp import ClientSession, ClientTimeout, WSMsgType, web

from .auth import AuthError, www_authenticate
from .device import INVALID_ARGUMENT, UNAUTHENTICATED, UNAVAILABLE, Device, RpcError
from .gen1 import Gen1Device

log = logging.getLogger("mock_shelly")

ACTIONS = {
    "status": "{key, status} merges a status change (Gen1: {status})",
    "event": "{key, event, data?} emits a NotifyEvent and fires matching webhooks",
    "blu": "{key, event?, idx?, status?} a BLU device's next packet: its packet_id, then any press",
    "full_status": "{} sends NotifyFullStatus to subscribed clients",
    "sleep": "{} puts a battery device to sleep: it drops and refuses connections",
    "wake": "{status?, events?, awake_ms?} wakes it, reports, then sleeps again"
    " (Gen1: {status?, actions?, press?}: calls each action's URLs, report_url when none is named)",
    "act": "{actions, status?} a Gen1 device that stays awake, as a Motion, calls these actions' URLs",
    "profile": "{name} changes the Gen2+ profile, as the app would, with a reboot",
    "mode": "{mode} changes the Gen1 mode, with a reboot",
    "password": "{password} sets the device password; null turns auth off",
    "enhanced_security": "{} turns enhanced security on, as some units leave the factory",
    "expire_nonces": "{} ages every digest nonce past its hour",
    "reboot": "{} reboots the device",
    "updates": "{stable?: {version}, beta?: {version}} sets the firmware the update server offers"
    " (Gen1: {version, beta?}, full firmware ids, seen 2 s after /ota/check)",
    "press": "{input, event} a Gen1 press on an input: S, L, SS or SSS, or on an i3 SL or LS",
    "ota_error": "{msg} makes the next update fail with this message; null clears it",
    "refuse": "{match} a Gen1 device refuses, with a 400, every request whose path and query match"
    " this regex; null clears it",
    "busy": "{method, code?, message?, times?} a Gen2+ method's next calls, 1 unless times is given,"
    " answer this error (-114, Resource unavailable); times 0 clears it",
    "drop": "{} closes every WebSocket client",
    "add_component": "{key, spec?} adds a dynamic component, as the app or a script does",
    "remove_component": "{key} removes a dynamic component",
}


# How often a traveling cover reports where it is.
MOTION_TICK_S = 0.1


def dumps(obj):
    return json.dumps(obj, separators=(",", ":"))


_CA = None


def throwaway_ca():
    """One throwaway CA per process for the TLS listener (trustme)."""
    global _CA
    if _CA is None:
        import trustme

        _CA = trustme.CA()
    return _CA


class Client:
    def __init__(self, ws):
        self.ws = ws
        self.src = None
        self.subscribed = False


class Instance:
    """One device on one port, and on a TLS port when tls_port is set (Gen2+)."""

    def __init__(
        self,
        profile,
        host="0.0.0.0",
        port=80,
        tls_port=None,
        clock=None,
        wall=None,
        reboot_ms=3000,
        awake_ms=2000,
        ota_ms=1000,
    ):
        kwargs = {k: v for k, v in (("clock", clock), ("wall", wall)) if v is not None}
        self.gen1 = profile["gen"] == 1
        self.device = Gen1Device(profile, **kwargs) if self.gen1 else Device(profile, **kwargs)
        self.host, self.port, self.tls_port = host, port, tls_port
        self.reboot_ms, self.awake_ms = reboot_ms, awake_ms
        # Between an update's progress events.
        self.ota_ms = ota_ms
        self.clients = []
        self.outbox = []
        self.outbound = None
        self.session = None
        self.down = False
        self.rebooting = 0
        self.tasks = set()
        self.webhooks_sent = 0
        self.runner = None
        self.motion = None
        # What a Gen1 device refuses: a regex on the request's path and query.
        self.refuse = None
        if self.gen1:
            self.device.listeners.append(self._coiot)
            self.coiot_sent = 0
        else:
            self.device.listeners.append(self._queue)
        self.app = self.make_app()

    # ---- lifecycle ---------------------------------------------------------------------------

    def make_app(self):
        app = web.Application(middlewares=[self.gate])
        r = app.router
        r.add_route("GET", "/shelly", self.get_shelly)
        if self.gen1:
            r.add_route("GET", "/status", self.gen1_status)
            r.add_route("GET", "/settings", self.gen1_settings)
            r.add_route("GET", "/relay/{id:\\d+}", self.gen1_relay)
            r.add_route("GET", "/roller/{id:\\d+}", self.gen1_roller)
            r.add_route("GET", "/roller/{id:\\d+}/calibrate", self.gen1_calibrate)
            r.add_route("GET", "/light/{id:\\d+}", self.gen1_light)
            r.add_route("GET", "/color/{id:\\d+}", self.gen1_color)
            r.add_route("GET", "/white/{id:\\d+}", self.gen1_white)
            r.add_route("GET", "/ota", self.gen1_ota)
            r.add_route("GET", "/ota/check", self.gen1_ota_check)
            r.add_route("GET", "/settings/actions", self.gen1_actions)
            r.add_route("GET", "/reboot", self.gen1_reboot)
            r.add_route("GET", "/self_test", self.gen1_gas)
            r.add_route("GET", "/mute", self.gen1_gas)
            r.add_route("GET", "/unmute", self.gen1_gas)
            r.add_route("GET", "/settings/valve/{id:\\d+}", self.gen1_valve)
            r.add_route("GET", "/settings/thermostats/{id:\\d+}", self.gen1_thermostat_settings)
            r.add_route("GET", "/thermostats/{id:\\d+}", self.gen1_thermostat)
            r.add_route("GET", "/calibrate", self.gen1_trv_calibrate)
        else:
            r.add_route("GET", "/rpc", self.rpc_get)
            r.add_route("POST", "/rpc", self.rpc_post)
            r.add_route("*", "/rpc/{method}", self.rpc_method)
        r.add_route("GET", "/_mock", self.mock_help)
        r.add_route("GET", "/_mock/state", self.mock_state)
        r.add_route("GET", "/_mock/ca.pem", self.mock_ca)
        r.add_route("POST", "/_mock/{action}", self.mock_action)
        if not self.gen1:
            app.on_startup.append(self._start_motion)
            app.on_cleanup.append(self._stop_motion)
        return app

    async def _start_motion(self, app):
        self.motion = asyncio.create_task(self._move_covers())

    async def _stop_motion(self, app):
        if self.motion is not None:
            self.motion.cancel()
            self.motion = None

    async def _move_covers(self):
        """Report traveling covers as they move, while the device is up."""
        while True:
            await asyncio.sleep(MOTION_TICK_S)
            if not self.down and self.device.tick():
                await self.flush()

    async def start(self):
        self.runner = web.AppRunner(self.app, handle_signals=False)
        await self.runner.setup()
        site = web.TCPSite(self.runner, self.host, self.port, reuse_address=True)
        await site.start()
        if self.port == 0:
            self.port = site._server.sockets[0].getsockname()[1]
        if self.tls_port is not None and not self.gen1:
            ctx = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
            throwaway_ca().issue_cert(self.host, "localhost", "127.0.0.1").configure_cert(ctx)
            tls = web.TCPSite(
                self.runner, self.host, self.tls_port, ssl_context=ctx, reuse_address=True
            )
            await tls.start()
            if self.tls_port == 0:
                self.tls_port = tls._server.sockets[0].getsockname()[1]

    async def stop(self):
        for t in list(self.tasks):
            t.cancel()
        await self.drop_clients()
        if self.runner:
            await self.runner.cleanup()

    def spawn(self, coro):
        t = asyncio.create_task(coro)
        self.tasks.add(t)
        t.add_done_callback(self.tasks.discard)
        return t

    @web.middleware
    async def gate(self, request, handler):
        if request.path.startswith("/_mock"):
            return await handler(request)
        if self.down or self.device.asleep:
            request.transport.abort()
            raise web.HTTPServiceUnavailable()
        if getattr(self.device, "enhanced_security", False) and not request.secure:
            port = self.tls_port or 443
            host = request.url.host or self.host
            suffix = "" if port == 443 else f":{port}"
            raise web.HTTPMovedPermanently(f"https://{host}{suffix}{request.path_qs}")
        if self.refuse and self.refuse.search(request.raw_path):
            if request.path != "/shelly":
                self.basic_auth(request)
            raise web.HTTPBadRequest(text="Refused")
        return await handler(request)

    # ---- notifications -----------------------------------------------------------------------

    def _queue(self, method, params):
        self.outbox.append((method, params))

    async def flush(self):
        """Send what the device emitted, after the reply that caused it."""
        while self.outbox:
            method, params = self.outbox.pop(0)
            for c in list(self.clients):
                if c.subscribed and not c.ws.closed:
                    frame = {
                        "src": self.device.id,
                        "dst": c.src,
                        "method": method,
                        "params": params,
                    }
                    await c.ws.send_str(dumps(frame))
            if self.outbound is not None and not self.outbound.closed:
                frame = {"src": self.device.id, "method": method, "params": params}
                await self.outbound.send_str(dumps(frame))
        await self.send_webhooks()

    async def send_webhooks(self):
        log_ = getattr(self.device, "webhook_log", [])
        pending = log_[self.webhooks_sent :]
        self.webhooks_sent = len(log_)
        if not pending:
            return
        async with ClientSession(timeout=ClientTimeout(total=2)) as s:
            for item in pending:
                try:
                    async with s.get(item["url"]) as resp:
                        item["status"] = resp.status
                except Exception as e:  # an unreachable receiver is the receiver's problem
                    item["status"] = type(e).__name__

    async def drop_clients(self):
        for c in list(self.clients):
            await c.ws.close()
        self.clients.clear()

    # ---- RPC ---------------------------------------------------------------------------------

    def reply(self, frame, client_src, result=None, error=None):
        out = {"id": frame.get("id"), "src": self.device.id}
        if client_src is not None:
            out["dst"] = client_src
        if error is not None:
            out["error"] = error
        else:
            out["result"] = result
        return out

    def run_frame(self, frame, source, checked=False):
        """Returns (reply, authorized). checked: the HTTP Digest header already passed."""
        if not isinstance(frame, dict) or not isinstance(frame.get("method"), str):
            err = {"code": INVALID_ARGUMENT, "message": "Bad request frame"}
            return self.reply(frame if isinstance(frame, dict) else {}, None, error=err), False
        src = frame.get("src")
        method = frame["method"]
        # A call that skips auth must not subscribe the connection to notifications.
        authorized = method not in UNAUTHENTICATED or not self.device.auth.enabled
        if method not in UNAUTHENTICATED and not checked:
            try:
                self.device.auth.check_rpc(frame.get("auth"))
            except AuthError as e:
                if e.code == 401:
                    err = {"code": 401, "message": dumps(e.challenge)}
                else:
                    err = {"code": 429, "message": "Too many failed attempts"}
                return self.reply(frame, src, error=err), False
        try:
            result = self.device.call(method, frame.get("params"), source)
        except RpcError as e:
            return self.reply(frame, src, error={"code": e.code, "message": e.message}), authorized
        return self.reply(frame, src, result=result), authorized

    def after_call(self):
        while self.device.reboot_requests:
            self.spawn(self.reboot(self.device.reboot_requests.pop(0)))
        while getattr(self.device, "update_requests", None):
            version = self.device.update_requests.pop(0)["version"]
            if self.gen1:
                self.spawn(self.reboot({"version": version}))
            else:
                self.spawn(self.update(version))

    async def rpc_get(self, request):
        if request.headers.get("Upgrade", "").lower() == "websocket":
            return await self.websocket(request)
        raise web.HTTPBadRequest(text="POST a frame, or use /rpc/<Method>")

    async def websocket(self, request):
        ws = web.WebSocketResponse()
        await ws.prepare(request)
        client = Client(ws)
        self.clients.append(client)
        try:
            async for msg in ws:
                if msg.type != WSMsgType.TEXT:
                    continue
                try:
                    frame = json.loads(msg.data)
                except ValueError:
                    frame = None
                if isinstance(frame, dict) and isinstance(frame.get("src"), str):
                    client.src = frame["src"]
                reply, authorized = self.run_frame(frame, "WS_in")
                await ws.send_str(dumps(reply))
                if authorized and client.src is not None:
                    client.subscribed = True
                await self.flush()
                self.after_call()
        finally:
            if client in self.clients:
                self.clients.remove(client)
        return ws

    def http_auth(self, request):
        try:
            self.device.auth.check_http(request.method, request.headers.get("Authorization"))
        except AuthError as e:
            if e.code == 429:
                raise web.HTTPTooManyRequests()
            raise web.HTTPUnauthorized(headers={"WWW-Authenticate": www_authenticate(e.challenge)})

    async def rpc_post(self, request):
        try:
            frame = await request.json()
        except ValueError:
            raise web.HTTPBadRequest(text="Bad JSON")
        checked = False
        if isinstance(frame, dict) and frame.get("method") not in UNAUTHENTICATED:
            self.http_auth(request)
            frame = {k: v for k, v in frame.items() if k != "auth"}
            checked = True
        reply, _ = self.run_frame(frame, "HTTP_in", checked)
        await self.flush()
        self.after_call()
        return web.json_response(reply)

    async def rpc_method(self, request):
        method = request.match_info["method"]
        if method not in UNAUTHENTICATED:
            self.http_auth(request)
        if request.method == "POST" and request.can_read_body:
            try:
                params = await request.json()
            except ValueError:
                raise web.HTTPBadRequest(text="Bad JSON")
        else:
            params = {}
            for k, v in request.query.items():
                try:
                    params[k] = json.loads(v)
                except ValueError:
                    params[k] = v
        try:
            result = self.device.call(method, params, "HTTP_in")
        except RpcError as e:
            status = 404 if e.code == 404 else 500
            return web.json_response({"code": e.code, "message": e.message}, status=status)
        finally:
            await self.flush()
            self.after_call()
        return web.json_response(result)

    async def get_shelly(self, request):
        if self.gen1:
            return web.json_response(self.device.shelly())
        return web.json_response(self.device.device_info())

    # ---- Gen1 --------------------------------------------------------------------------------

    def basic_auth(self, request):
        if not self.device.check_basic(request.headers.get("Authorization")):
            raise web.HTTPUnauthorized(headers={"WWW-Authenticate": 'Basic realm="shelly"'})

    async def gen1_status(self, request):
        self.basic_auth(request)
        return web.json_response(self.device.status())

    async def gen1_settings(self, request):
        self.basic_auth(request)
        err = self.device.apply_settings(dict(request.query))
        if err:
            raise web.HTTPBadRequest(text=err)
        out = self.device.settings()
        self.after_call()
        return web.json_response(out)

    async def gen1_relay(self, request):
        self.basic_auth(request)
        relay, err = self.device.relay(int(request.match_info["id"]), request.query)
        if err:
            raise web.HTTPBadRequest(text=err)
        return web.json_response(relay)

    async def gen1_roller(self, request):
        self.basic_auth(request)
        roller, err = self.device.roller(int(request.match_info["id"]), request.query)
        if err:
            raise web.HTTPBadRequest(text=err)
        return web.json_response(roller)

    async def gen1_calibrate(self, request):
        self.basic_auth(request)
        err = self.device.calibrate(int(request.match_info["id"]))
        if err:
            raise web.HTTPBadRequest(text=err)
        return web.json_response({"ok": True})

    async def gen1_light(self, request, route="light"):
        self.basic_auth(request)
        light, err = self.device.light(int(request.match_info["id"]), request.query, route)
        if err:
            raise web.HTTPBadRequest(text=err)
        return web.json_response(light)

    async def gen1_color(self, request):
        return await self.gen1_light(request, "color")

    async def gen1_white(self, request):
        return await self.gen1_light(request, "white")

    async def gen1_ota(self, request):
        self.basic_auth(request)
        out = self.device.ota(request.query)
        self.after_call()
        return web.json_response(out)

    async def gen1_ota_check(self, request):
        self.basic_auth(request)
        self.device.ota_check()
        return web.json_response({"status": "ok"})

    async def gen1_actions(self, request):
        self.basic_auth(request)
        if "name" in request.query:
            err = self.device.set_action(request.raw_path.partition("?")[2])
            if err:
                raise web.HTTPBadRequest(text=err)
        return web.json_response({"actions": self.device.actions})

    def _coiot(self):
        """Send a CoIoT status datagram to the live peer, as the device does on a change."""
        peer = self.device.coiot_live
        if not peer:
            return
        host, _, port = peer.partition(":")
        # From 0xFF00, so the message id holds the byte that also marks the payload.
        mid = (0xFF00 + self.coiot_sent) % 65536
        self.coiot_sent += 1
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
                sock.sendto(self.device.coiot_packet(mid), (host, int(port or 5683)))
        except OSError as e:
            log.warning("coiot: %s", e)

    async def gen1_gas(self, request):
        self.basic_auth(request)
        out, err = self.device.gas(request.path.strip("/"))
        if err:
            raise web.HTTPNotFound(text=err)
        return web.json_response(out)

    async def gen1_valve(self, request):
        self.basic_auth(request)
        valve, err = self.device.valve(int(request.match_info["id"]), request.query)
        if err:
            raise web.HTTPBadRequest(text=err)
        return web.json_response(valve)

    async def gen1_thermostat_settings(self, request):
        self.basic_auth(request)
        out, err = self.device.thermostat_settings(int(request.match_info["id"]), request.query)
        if err:
            raise web.HTTPBadRequest(text=err)
        return web.json_response(out)

    async def gen1_thermostat(self, request):
        self.basic_auth(request)
        out, err = self.device.thermostat(int(request.match_info["id"]), request.query)
        if err:
            raise web.HTTPBadRequest(text=err)
        return web.json_response(out)

    async def gen1_trv_calibrate(self, request):
        self.basic_auth(request)
        out, err = self.device.trv_calibrate()
        if err:
            raise web.HTTPNotFound(text=err)
        return web.json_response(out)

    async def gen1_reboot(self, request):

        self.basic_auth(request)
        self.device.reboot_requests.append({})
        self.after_call()
        return web.json_response({"ok": True})

    # ---- reboot and sleep --------------------------------------------------------------------

    async def reboot(self, req):
        self.rebooting += 1
        self.down = True
        try:
            await self.drop_clients()
            await asyncio.sleep(self.reboot_ms / 1000)
            self.device.reboot(**req)
        finally:
            self.rebooting -= 1
            if not self.rebooting:
                self.down = False

    async def update(self, version):
        """Download, then restart on the new firmware, with the Sys events Shelly's pages show; or fail part way."""
        d = self.device
        try:
            d.emit_event("sys", "ota_begin", {"msg": "Waiting for data"})
            await self.flush()
            for percent in (25, 50, 75, 100):
                await asyncio.sleep(self.ota_ms / 1000)
                if d.ota_error and percent > 50:
                    d.emit_event("sys", "ota_error", {"msg": d.ota_error})
                    await self.flush()
                    return
                d.emit_event(
                    "sys", "ota_progress", {"msg": "Waiting for data", "progress_percent": percent}
                )
                await self.flush()
            d.emit_event("sys", "ota_success", {"msg": "Update applied, rebooting"})
            await self.flush()
        finally:
            d.updating = False
        d.reboot_requests.append({"version": version})
        self.after_call()

    async def go_to_sleep(self):
        if not self.gen1:
            self.device.emit_event("sys", "sleep")
            await self.flush()
        if self.outbound is not None:
            await self.outbound.close()
            self.outbound = None
        self.device.asleep = True
        await self.drop_clients()

    async def wake(self, body):
        """Wake, report on every outbound channel, wait for the window, then sleep."""
        d = self.device
        d.asleep = False
        if self.gen1:
            if body.get("status"):
                d.set_status(body["status"])
            names = list(body.get("actions") or [])
            if body.get("press"):
                d.press(0, body["press"])
                names.append(d.PUSH_ACTIONS[body["press"]])
            d.act(names or ["report_url"])
            await self.send_webhooks()
        else:
            ws_cfg = d.components["ws"]["config"]
            if ws_cfg.get("enable") and ws_cfg.get("server"):
                try:
                    self.session = ClientSession()
                    self.outbound = await self.session.ws_connect(ws_cfg["server"])
                except Exception as e:
                    log.warning("outbound ws: %s", e)
                    self.outbound = None
            for key, patch in (body.get("status") or {}).items():
                d.set_status(key, patch)
            self.outbox = [m for m in self.outbox if m[0] != "NotifyStatus"]
            d.full_status()
            for ev in body.get("events") or []:
                d.emit_event(ev["key"], ev["event"], ev.get("data"))
            await self.flush()
        await asyncio.sleep(body.get("awake_ms", self.awake_ms) / 1000)
        await self.go_to_sleep()
        if self.session is not None:
            await self.session.close()
            self.session = None

    # ---- control API -------------------------------------------------------------------------

    async def mock_help(self, request):
        return web.json_response({"actions": ACTIONS})

    async def mock_state(self, request):
        d = self.device
        out = {
            "gen": d.gen,
            "asleep": d.asleep,
            "down": self.down,
            "clients": [{"src": c.src, "subscribed": c.subscribed} for c in self.clients],
        }
        if self.gen1:
            out.update({"mode": d.mode, "auth": d.auth_enabled, "webhook_log": d.webhook_log})
        else:
            out.update(
                {
                    "profile": d.active_profile,
                    "auth": d.auth.enabled,
                    "enhanced_security": d.enhanced_security,
                    "webhooks": d.webhooks,
                    "webhook_log": d.webhook_log,
                }
            )
        return web.json_response(out)

    async def mock_ca(self, request):
        return web.Response(body=throwaway_ca().cert_pem.bytes(), content_type="text/plain")

    async def mock_action(self, request):
        action = request.match_info["action"]
        body = await request.json() if request.can_read_body else {}
        d = self.device
        try:
            if action == "status":
                if self.gen1:
                    d.set_status(body["status"])
                else:
                    d.set_status(body["key"], body["status"])
            elif action == "event" and not self.gen1:
                d.emit_event(body["key"], body["event"], body.get("data"))
            elif action == "blu" and not self.gen1:
                d.blu_report(
                    body["key"], body.get("event"), body.get("idx", 0), **(body.get("status") or {})
                )
            elif action == "full_status" and not self.gen1:
                d.full_status()
            elif action == "sleep":
                await self.go_to_sleep()
            elif action == "wake":
                self.spawn(self.wake(body))
            elif action == "profile" and not self.gen1:
                if body["name"] not in (d.profiles or {}):
                    raise web.HTTPBadRequest(text="unknown profile")
                self.spawn(self.reboot({"profile": body["name"]}))
            elif action == "mode" and self.gen1:
                if body["mode"] not in (d.modes or {}):
                    raise web.HTTPBadRequest(text="unknown mode")
                self.spawn(self.reboot({"mode": body["mode"]}))
            elif action == "password":
                d.set_password(body.get("password"))
            elif action == "enhanced_security" and not self.gen1:
                d.turn_on_enhanced_security()
                d.factory_secure = True
            elif action == "expire_nonces" and not self.gen1:
                d.auth.expire_nonces()
            elif action == "reboot":
                self.spawn(self.reboot({}))
            elif action == "updates" and not self.gen1:
                d.offer(body)
            elif action == "updates" and self.gen1:
                d.offer(body.get("version"), body.get("beta"))
            elif action == "act" and self.gen1:
                if body.get("status"):
                    d.set_status(body["status"])
                d.act(body["actions"])
                await self.send_webhooks()
            elif action == "press" and self.gen1:
                d.press(int(body.get("input", 0)), body.get("event", "S"))
            elif action == "ota_error" and not self.gen1:
                d.ota_error = body.get("msg")
            elif action == "refuse" and self.gen1:
                self.refuse = re.compile(body["match"]) if body.get("match") else None
            elif action == "busy" and not self.gen1:
                d.busy[body["method"]] = {
                    "code": body.get("code", UNAVAILABLE),
                    "message": body.get("message", "Resource unavailable"),
                    "times": body.get("times", 1),
                }
            elif action == "drop":
                await self.drop_clients()
            elif action == "add_component" and not self.gen1:
                d.add_component(body["key"], body.get("spec"))
            elif action == "remove_component" and not self.gen1:
                d.remove_component(body["key"])
            else:
                raise web.HTTPNotFound(text=f"no action {action} for this device")
        except KeyError as e:
            raise web.HTTPBadRequest(text=f"missing {e}")
        except re.error as e:
            raise web.HTTPBadRequest(text=f"bad regex: {e}")
        except RpcError as e:
            raise web.HTTPBadRequest(text=e.message)
        if not self.gen1:
            await self.flush()
        return web.json_response({"ok": True})
