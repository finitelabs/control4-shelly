import asyncio
import base64
from urllib.parse import quote

import aiohttp
import pytest
from aiohttp import web
from yarl import URL

from conftest import wait_up


async def test_shelly_status_settings(mock):
    inst, client = await mock("gen1-25")
    shelly = await (await client.get("/shelly")).json()
    assert shelly["type"] == "SHSW-25"
    assert shelly["auth"] is False
    assert shelly["num_outputs"] == 2
    status = await (await client.get("/status")).json()
    assert len(status["relays"]) == 2 and len(status["meters"]) == 2
    assert status["wifi_sta"]["ip"] == "192.0.2.21"
    settings = await (await client.get("/settings")).json()
    assert settings["mode"] == "relay" and "alt_modes" not in settings
    assert settings["device"]["hostname"] == "shellyswitch25-02000000B001"


async def test_mode_change_reboots_into_the_new_mode(mock):
    inst, client = await mock("gen1-25")
    resp = await client.get("/settings?mode=roller")
    assert resp.status == 200
    assert (await resp.json())["mode"] == "roller"
    await wait_up(inst)
    status = await (await client.get("/status")).json()
    assert "rollers" in status and "relays" not in status
    shelly = await (await client.get("/shelly")).json()
    assert shelly["num_rollers"] == 1
    assert (await client.get("/settings?mode=disco")).status == 400


async def test_rgbw2_white_mode_has_four_channels(mock):
    inst, client = await mock("gen1-rgbw2")
    status = await (await client.get("/status")).json()
    assert status["lights"][0]["mode"] == "color"
    await client.post("/_mock/mode", json={"mode": "white"})
    await wait_up(inst)
    status = await (await client.get("/status")).json()
    assert [light["mode"] for light in status["lights"]] == ["white"] * 4


async def test_basic_auth_spares_only_shelly(mock):
    inst, client = await mock("gen1-dimmer2", password="pw")
    assert (await (await client.get("/shelly")).json())["auth"] is True
    resp = await client.get("/status")
    assert resp.status == 401
    assert resp.headers["WWW-Authenticate"].startswith("Basic")
    good = "Basic " + base64.b64encode(b"admin:pw").decode()
    resp = await client.get("/status", headers={"Authorization": good})
    assert (await resp.json())["lights"][0]["brightness"] == 50


async def test_door_window_sleeps_and_wakes_with_new_state(mock):
    inst, client = await mock("gen1-dw2")
    await client.post("/_mock/sleep")
    with pytest.raises(aiohttp.ClientError):
        await client.get("/status")
    body = {"status": {"sensor": {"state": "open"}, "act_reasons": ["sensor"]}, "awake_ms": 200}
    await client.post("/_mock/wake", json=body)
    await asyncio.sleep(0.02)
    status = await (await client.get("/status")).json()
    assert status["sensor"]["state"] == "open"
    assert status["act_reasons"] == ["sensor"]


async def test_relay_turn_toggle_and_timer(mock):
    inst, client = await mock("gen1-25", password="pw")
    good = {"Authorization": "Basic " + base64.b64encode(b"admin:pw").decode()}
    assert (await client.get("/relay/0?turn=on")).status == 401
    relay = await (await client.get("/relay/0?turn=on", headers=good)).json()
    assert relay["ison"] is True and relay["has_timer"] is False
    relay = await (await client.get("/relay/1?turn=on&timer=30", headers=good)).json()
    assert relay["has_timer"] is True and relay["timer_duration"] == 30
    await client.get("/relay/0?turn=toggle", headers=good)
    status = await (await client.get("/status", headers=good)).json()
    assert [r["ison"] for r in status["relays"]] == [False, True]
    assert (await client.get("/relay/0", headers=good)).status == 200
    assert (await client.get("/relay/5?turn=on", headers=good)).status == 400
    assert (await client.get("/relay/0?turn=up", headers=good)).status == 400


async def test_reboot_endpoint(mock):
    inst, client = await mock("gen1-25")
    await client.get("/relay/0?turn=on")
    assert await (await client.get("/reboot")).json() == {"ok": True}
    await wait_up(inst)
    status = await (await client.get("/status")).json()
    assert status["relays"][0]["ison"] is True


async def test_basic_auth_rejects_a_wrong_password_or_user(mock):
    inst, client = await mock("gen1-dimmer2", password="pw")
    for cred in (b"admin:nope", b"root:pw", b"admin:"):
        header = {"Authorization": "Basic " + base64.b64encode(cred).decode()}
        assert (await client.get("/status", headers=header)).status == 401


ROLLER = ("state", "current_pos", "last_direction")


async def roller(client, query=""):
    """Ask the roller to move, if anything, and read it from /status."""
    if query:
        assert (await client.get(f"/roller/0?{query}")).status == 200
    status = await (await client.get("/status")).json()
    return tuple(status["rollers"][0][key] for key in ROLLER)


async def test_roller_gives_the_level_it_is_sent_to_as_its_position(mock, clock):
    inst, client = await mock("gen1-25")
    await client.get("/settings?mode=roller")
    await wait_up(inst)
    assert await roller(client, "go=to_pos&roller_pos=50") == ("open", 50, "stop")
    clock.advance(4.7)
    assert await roller(client) == ("open", 50, "stop")
    clock.advance(0.1)
    assert await roller(client) == ("stop", 50, "open")
    assert await roller(client, "go=to_pos&roller_pos=20") == ("close", 20, "open")
    clock.advance(3)
    assert await roller(client) == ("stop", 20, "close")
    await roller(client, "go=to_pos&roller_pos=80")
    clock.advance(3)
    assert await roller(client, "go=to_pos&roller_pos=30") == ("close", 30, "open")
    clock.advance(3)
    assert await roller(client) == ("stop", 30, "close")


async def test_roller_opened_or_closed_gives_its_position_where_it_turns_or_stops(mock, clock):
    inst, client = await mock("gen1-25")
    await client.get("/settings?mode=roller")
    await wait_up(inst)
    assert await roller(client, "go=open") == ("open", 0, "stop")
    clock.advance(4.5)
    assert await roller(client) == ("open", 0, "stop")
    assert await roller(client, "go=close") == ("close", 47, "open")
    clock.advance(4.5)
    assert await roller(client) == ("stop", 0, "close")
    await roller(client, "go=open")
    clock.advance(4.5)
    assert await roller(client, "go=stop") == ("stop", 47, "open")


async def test_roller_goes_to_position_and_calibrates(mock):
    inst, client = await mock("gen1-25", cover_travel_s=0)
    await client.get("/settings?mode=roller")
    await wait_up(inst)
    roller = await (await client.get("/roller/0?go=to_pos&roller_pos=40")).json()
    assert roller["current_pos"] == 40 and roller["last_direction"] == "open"
    roller = await (await client.get("/roller/0?go=close")).json()
    assert roller["current_pos"] == 0 and roller["state"] == "stop"
    assert (await client.get("/roller/0?go=dance")).status == 400
    inst.device.status_extra["rollers"][0]["positioning"] = False
    assert (await client.get("/roller/0?go=to_pos&roller_pos=10")).status == 400
    assert (await client.get("/roller/0/calibrate")).status == 200
    status = await (await client.get("/status")).json()
    assert status["rollers"][0]["positioning"] is True


async def test_dimmer_light_brightness_and_transition(mock):
    inst, client = await mock("gen1-dimmer2")
    light = await (await client.get("/light/0?turn=on&brightness=150&transition=800")).json()
    assert light["ison"] is True and light["brightness"] == 100 and light["transition"] == 800
    assert (await client.get("/light/0?turn=up")).status == 400
    assert (await client.get("/light/0?turn=on&transition=5001")).status == 400
    assert (await client.get("/light/3?turn=on")).status == 400


CALIBRATION = ("calibrated", "calib_progress", "calib_status", "calib_running")


async def calibration(client):
    status = await (await client.get("/status")).json()
    return tuple(status.get(key) for key in CALIBRATION)


async def test_dimmer2_learns_its_load(mock, clock):
    inst, client = await mock("gen1-dimmer2")
    await client.get("/light/0?turn=on&brightness=70")
    assert await calibration(client) == (False, 0, 0, 0)
    assert (await (await client.get("/settings")).json())["calibrated"] is False
    settings = await (await client.get("/settings?calibrate=1")).json()
    assert settings["calibrated"] is False
    # The request is answered before /status shows the run.
    assert await calibration(client) == (False, 0, 0, 0)
    clock.advance(1)
    assert await calibration(client) == (False, 0, 0, 1)
    clock.advance(8)
    assert await calibration(client) == (False, 0, 0, 1)
    clock.advance(1)
    assert await calibration(client) == (False, 50, 0, 1)
    clock.advance(60)
    assert await calibration(client) == (False, 72, 0, 1)
    clock.advance(54)
    assert await calibration(client) == (False, 93, 0, 1)
    light = (await (await client.get("/status")).json())["lights"][0]
    assert light["ison"] is True and light["brightness"] == 70
    clock.advance(1)
    assert await calibration(client) == (True, 100, 0, 0)
    light = (await (await client.get("/status")).json())["lights"][0]
    assert light["ison"] is False and light["brightness"] == 10
    assert (await (await client.get("/settings")).json())["calibrated"] is True
    clock.advance(600)
    assert await calibration(client) == (True, 100, 0, 0)


async def test_dimmer2_settings_show_a_calibration_that_ended_unread(mock, clock):
    inst, client = await mock("gen1-dimmer2")
    await client.get("/settings?calibrate=1")
    clock.advance(125)
    assert (await (await client.get("/settings")).json())["calibrated"] is True
    assert await calibration(client) == (True, 100, 0, 0)


async def test_dimmer2_calibration_is_forgotten_and_stopped(mock, clock):
    inst, client = await mock("gen1-dimmer2")
    await client.get("/settings?calibrate=1")
    clock.advance(125)
    assert await calibration(client) == (True, 100, 0, 0)
    settings = await (await client.get("/settings?calibrate=0")).json()
    assert settings["calibrated"] is False
    assert await calibration(client) == (False, 0, 0, 0)
    await client.get("/settings?calibrate=1")
    clock.advance(30)
    assert await calibration(client) == (False, 57, 0, 1)
    await client.get("/settings?calibrate_cancel=1")
    assert await calibration(client) == (False, 0, 0, 0)
    clock.advance(600)
    assert await calibration(client) == (False, 0, 0, 0)
    assert (await (await client.get("/settings")).json())["calibrated"] is False
    # Nothing runs, so there is nothing to stop.
    assert (await client.get("/settings?calibrate_cancel=1")).status == 200
    assert await calibration(client) == (False, 0, 0, 0)


@pytest.mark.parametrize("profile", ["gen1-1pm", "gen1-dimmer"])
async def test_a_device_whose_settings_say_nothing_of_calibration_ignores_calibrate(
    mock, clock, profile
):
    inst, client = await mock(profile)
    response = await client.get("/settings?calibrate=1")
    assert response.status == 200
    assert "calibrated" not in await response.json()
    clock.advance(125)
    assert await calibration(client) == (None, None, None, None)
    assert "calibrated" not in await (await client.get("/settings")).json()


async def test_presses_count_on_inputs(mock):
    inst, client = await mock("gen1-1pm")
    await client.post("/_mock/press", json={"input": 0, "event": "L"})
    await client.post("/_mock/press", json={"input": 0, "event": "S"})
    status = await (await client.get("/status")).json()
    assert status["inputs"][0] == {"input": 0, "event": "S", "event_cnt": 2}


async def test_actions_are_set_by_name_and_index(mock):
    inst, client = await mock("gen1-plug-s")
    actions = (await (await client.get("/settings/actions")).json())["actions"]
    assert actions["out_on_url"] == [{"index": 0, "enabled": False, "urls": []}]
    url = "/settings/actions?index=0&name=out_on_url&enabled=true&urls[]=http%3A%2F%2F192.0.2.1%3A40001%2Fgen1%3Fk%3Dab"
    actions = (await (await client.get(URL(url, encoded=True))).json())["actions"]
    assert actions["out_on_url"][0] == {
        "index": 0,
        "enabled": True,
        "urls": ["http://192.0.2.1:40001/gen1?k=ab"],
    }
    assert (await client.get("/settings/actions?name=nope&index=0")).status == 400


async def test_an_encoded_name_is_not_the_name(mock):
    inst, client = await mock("gen1-plug-s")
    url = "/settings/actions?index=0&name=out_on_url&enabled=true&urls%5B%5D=http%3A%2F%2Fx"
    actions = (await (await client.get(URL(url, encoded=True))).json())["actions"]
    assert actions["out_on_url"][0]["urls"] == []


async def test_ota_offers_and_updates_with_a_restart(mock, clock):
    inst, client = await mock("gen1-1pm")
    new = "20240101-000000/v1.14.1-gabcdef0"
    await client.post("/_mock/updates", json={"version": new})
    assert (await (await client.get("/ota")).json())["has_update"] is False
    await client.get("/ota/check")
    assert (await (await client.get("/ota")).json())["has_update"] is False
    clock.advance(2)
    ota = await (await client.get("/ota")).json()
    assert ota["has_update"] is True and ota["new_version"] == new
    status = await (await client.get("/status")).json()
    assert status["update"]["has_update"] is True
    await client.get("/ota?update=true")
    await wait_up(inst)
    shelly = await (await client.get("/shelly")).json()
    assert shelly["fw"] == new
    assert (await (await client.get("/ota")).json())["has_update"] is False


async def test_coiot_peer_takes_effect_on_restart_and_reports_changes(mock):
    received = []

    class Peer(asyncio.DatagramProtocol):
        def datagram_received(self, data, addr):
            received.append(data)

    loop = asyncio.get_running_loop()
    transport, _ = await loop.create_datagram_endpoint(Peer, local_addr=("127.0.0.1", 0))
    port = transport.get_extra_info("sockname")[1]
    try:
        inst, client = await mock("gen1-1pm")
        settings = await (await client.get(f"/settings?coiot_peer=127.0.0.1:{port}")).json()
        assert settings["coiot"]["peer"] == f"127.0.0.1:{port}"
        await client.get("/relay/0?turn=on")
        await asyncio.sleep(0.05)
        assert received == []
        await client.post("/_mock/reboot")
        await wait_up(inst)
        await client.get("/relay/0?turn=off")
        for _ in range(50):
            if received:
                break
            await asyncio.sleep(0.01)
        assert received and received[0][:2] == bytes([0x50, 0x1E])
        assert received[0][2] == 0xFF
        assert received[0].endswith(inst.device.coiot_payload())
    finally:
        transport.close()


async def test_coiot_packet_options_walk_to_the_payload(mock):
    inst, client = await mock("gen1-25")
    packet = inst.device.coiot_packet(0xFF07)
    assert packet[0] >> 6 == 1 and packet[0] & 0x0F == 0
    pos, number = 4, 0
    while packet[pos] != 0xFF:
        delta, length = packet[pos] >> 4, packet[pos] & 0x0F
        pos += 1
        if delta == 13:
            delta, pos = packet[pos] + 13, pos + 1
        elif delta == 14:
            delta, pos = int.from_bytes(packet[pos : pos + 2], "big") + 269, pos + 2
        if length == 13:
            length, pos = packet[pos] + 13, pos + 1
        number += delta
        if number == 3332:
            assert packet[pos : pos + length] == b"SHSW-25#02000000B001#2"
        pos += length
    assert number == 3420
    assert packet[pos + 1 :] == inst.device.coiot_payload()


async def test_rgbw2_color_takes_its_channels_and_gain(mock):
    inst, client = await mock("gen1-rgbw2")
    resp = await client.get(
        "/color/0?turn=on&red=10&green=20&blue=30&white=0&gain=55&transition=2000"
    )
    assert resp.status == 200
    light = (await (await client.get("/status")).json())["lights"][0]
    assert (light["ison"], light["red"], light["green"], light["blue"], light["gain"]) == (
        True,
        10,
        20,
        30,
        55,
    )
    for bad in ("red=256", "gain=101", "white=-1", "transition=5001"):
        assert (await client.get(f"/color/0?{bad}")).status == 400, bad
    assert (await client.get("/white/0?turn=on")).status == 400


async def test_rgbw2_white_sets_each_channel(mock):
    inst, client = await mock("gen1-rgbw2")
    await client.post("/_mock/mode", json={"mode": "white"})
    await wait_up(inst)
    assert (await client.get("/white/2?turn=on&brightness=40")).status == 200
    lights = (await (await client.get("/status")).json())["lights"]
    assert (lights[2]["ison"], lights[2]["brightness"]) == (True, 40)
    assert lights[0]["ison"] is False
    assert (await client.get("/color/0?red=1")).status == 400
    assert (await client.get("/white/0?red=1")).status == 400


async def test_duo_takes_a_white_in_its_range(mock):
    inst, client = await mock("gen1-duo")
    assert (await (await client.get("/shelly")).json())["type"] == "SHBDUO-1"
    assert (await client.get("/light/0?turn=on&brightness=30&temp=4000")).status == 200
    light = (await (await client.get("/status")).json())["lights"][0]
    assert (light["ison"], light["brightness"], light["temp"]) == (True, 30, 4000)
    assert (await client.get("/light/0?temp=2600")).status == 400
    assert (await client.get("/light/0?temp=6600")).status == 400
    assert (await client.get("/light/0?red=1")).status == 400


async def test_vintage_dims_and_has_no_white(mock):
    inst, client = await mock("gen1-vintage")
    assert (await client.get("/light/0?turn=on&brightness=20")).status == 200
    assert (await (await client.get("/status")).json())["lights"][0]["brightness"] == 20
    assert (await client.get("/light/0?temp=3000")).status == 400


async def test_duo_rgbw_has_color_and_white_modes(mock):
    inst, client = await mock("gen1-duo-rgbw")
    settings = await (await client.get("/settings")).json()
    assert settings["mode"] == "color" and "alt_modes" not in settings
    assert (await client.get("/light/0?turn=on&red=5&green=6&blue=7&gain=50")).status == 200
    assert (await client.get("/light/0?temp=2900")).status == 400
    resp = await client.get("/settings?mode=white")
    assert (await resp.json())["mode"] == "white"
    await wait_up(inst)
    assert (await client.get("/light/0?turn=on&temp=5000&brightness=70")).status == 200
    light = (await (await client.get("/status")).json())["lights"][0]
    assert (light["mode"], light["temp"], light["brightness"]) == ("white", 5000, 70)
    assert (await client.get("/light/0?red=5")).status == 400


@pytest.fixture
async def receiver(aiohttp_server):
    """The driver's listener: every call the device makes, as path and query."""
    got = []

    async def hook(request):
        got.append(request.path_qs)
        return web.Response(text="OK")

    app = web.Application()
    app.router.add_get("/gen1", hook)
    server = await aiohttp_server(app)
    return {"base": f"http://127.0.0.1:{server.port}/gen1", "got": got}


async def set_action(client, name, url):
    query = f"index=0&name={name}&enabled=true&urls[]={quote(url, safe='')}"
    assert (await client.get(URL("/settings/actions?" + query, encoded=True))).status == 200


async def calls(receiver, n):
    for _ in range(100):
        if len(receiver["got"]) >= n:
            return receiver["got"]
        await asyncio.sleep(0.01)
    return receiver["got"]


async def test_ht_sleeps_and_reports_its_readings_on_waking(mock, receiver):
    inst, client = await mock("gen1-ht")
    settings = await (await client.get("/settings")).json()
    assert settings["device"]["sleep_mode"] is True
    assert settings["device"]["hostname"] == "shellyht-02000000B010"
    await set_action(client, "report_url", receiver["base"] + "?k=ab&u=C&a=report_url")
    await set_action(client, "temp_over_url", "http://192.0.2.9/theirs")
    await client.post("/_mock/sleep")
    for path in ("/status", "/settings"):
        with pytest.raises(aiohttp.ClientError):
            await client.get(path)
    body = {"status": {"tmp": {"tC": 19.5, "tF": 67.1}, "hum": {"value": 60}}, "awake_ms": 50}
    await client.post("/_mock/wake", json=body)
    assert await calls(receiver, 1) == [
        "/gen1?k=ab&u=C&a=report_url?hum=60&temp=19.50&id=shellyht-02000000B010"
    ]


async def test_report_readings_follow_the_unit_after_a_question_mark_of_their_own(mock, receiver):
    inst, client = await mock("gen1-flood", settings={"sensors": {"temperature_unit": "F"}})
    await set_action(client, "report_url", receiver["base"])
    await client.post("/_mock/wake", json={"status": {"flood": True}, "awake_ms": 20})
    await calls(receiver, 1)
    await set_action(client, "report_url", receiver["base"] + "?k=ab")
    await client.post("/_mock/wake", json={"awake_ms": 20})
    query = "temp=68.90&flood=1&batV=2.95&id=shellyflood-02000000B011"
    assert await calls(receiver, 2) == ["/gen1?" + query, "/gen1?k=ab?" + query]


async def test_named_actions_called_and_disabled_ones_not(mock, receiver):
    inst, client = await mock("gen1-dw2")
    await set_action(client, "open_url", receiver["base"] + "?a=open_url")
    body = {"status": {"sensor": {"state": "open"}}, "actions": ["open_url", "close_url"]}
    await client.post("/_mock/wake", json={**body, "awake_ms": 20})
    assert await calls(receiver, 2) == ["/gen1?a=open_url"]


async def test_button_wakes_on_a_press_and_calls_its_push_action(mock, receiver):
    inst, client = await mock("gen1-button1")
    await set_action(client, "double_shortpush_url", receiver["base"] + "?a=double_shortpush_url")
    await client.post("/_mock/sleep")
    await client.post("/_mock/wake", json={"press": "SS", "awake_ms": 200})
    assert await calls(receiver, 1) == ["/gen1?a=double_shortpush_url"]
    status = await (await client.get("/status")).json()
    assert status["inputs"][0] == {"input": 0, "event": "SS", "event_cnt": 1}


async def test_motion_stays_awake_and_acts_on_motion(mock, receiver):
    inst, client = await mock("gen1-motion")
    await set_action(client, "motion_on", receiver["base"] + "?a=motion_on")
    body = {"status": {"sensor": {"motion": True}}, "actions": ["motion_on"]}
    assert (await client.post("/_mock/act", json=body)).status == 200
    assert receiver["got"] == ["/gen1?a=motion_on"]
    status = await (await client.get("/status")).json()
    assert status["sensor"]["motion"] is True
    state = await (await client.get("/_mock/state")).json()
    assert state["webhook_log"][0]["status"] == 200


async def test_newer_firmware_lists_urls_as_objects(mock, receiver):
    inst, client = await mock("gen1-motion", url_objects=True)
    actions = (await (await client.get("/settings/actions")).json())["actions"]
    assert actions["motion_on"][0]["urls"] == []
    query = (
        "index=0&name=motion_on&enabled=true"
        f"&urls[0][url]={quote(receiver['base'] + '?a=motion_on', safe='')}&urls[0][int]=0800-2000"
    )
    actions = (await (await client.get(URL("/settings/actions?" + query, encoded=True))).json())[
        "actions"
    ]
    assert actions["motion_on"][0]["urls"] == [
        {"url": receiver["base"] + "?a=motion_on", "int": "0800-2000"}
    ]
    query = f"index=0&name=motion_off&enabled=true&urls[]={quote(receiver['base'], safe='')}"
    actions = (await (await client.get(URL("/settings/actions?" + query, encoded=True))).json())[
        "actions"
    ]
    assert actions["motion_off"][0]["urls"] == [], "a plain urls[] is not taken"
    body = {"status": {"sensor": {"motion": True}}, "actions": ["motion_on"]}
    assert (await client.post("/_mock/act", json=body)).status == 200
    assert receiver["got"] == ["/gen1?a=motion_on"]


async def test_object_urls_number_from_zero_without_gaps(mock):
    inst, client = await mock("gen1-motion", url_objects=True)
    for query in (
        "urls[1][url]=http%3A%2F%2Fx",
        "urls[0][url]=http%3A%2F%2Fx&urls[2][url]=http%3A%2F%2Fy",
    ):
        url = "/settings/actions?index=0&name=motion_on&enabled=true&" + query
        assert (await client.get(URL(url, encoded=True))).status == 400, query
    actions = (await (await client.get("/settings/actions")).json())["actions"]
    assert actions["motion_on"][0] == {"index": 0, "enabled": False, "urls": []}


async def test_i3_counts_a_short_then_long_press(mock):
    inst, client = await mock("gen1-i3")
    settings = await (await client.get("/settings")).json()
    assert [i["btn_type"] for i in settings["inputs"]] == ["momentary", "toggle", "momentary"]
    await client.post("/_mock/press", json={"input": 2, "event": "SL"})
    status = await (await client.get("/status")).json()
    assert status["inputs"][2] == {"input": 0, "event": "SL", "event_cnt": 1, "last_sequence": "SL"}
    assert "relays" not in status


async def test_1l_keeps_its_inputs_kinds_on_its_relay(mock):
    inst, client = await mock("gen1-1l")
    settings = await (await client.get("/settings")).json()
    relay = settings["relays"][0]
    assert (relay["btn1_type"], relay["btn2_type"]) == ("toggle", "momentary")
    status = await (await client.get("/status")).json()
    assert len(status["inputs"]) == 2 and status["tmp"]["is_valid"] is True
    assert (await (await client.get("/relay/0?turn=on")).json())["ison"] is True


async def test_plug_us_meters_its_relay(mock):
    inst, client = await mock("gen1-plug-us")
    shelly = await (await client.get("/shelly")).json()
    assert shelly["type"] == "SHPLG-U1" and shelly["num_meters"] == 1
    settings = await (await client.get("/settings")).json()
    assert settings["device"]["hostname"] == "shellyplug-u1-02000000B021"


async def test_uni_reads_its_analog_input_and_add_on(mock):
    inst, client = await mock("gen1-uni")
    status = await (await client.get("/status")).json()
    assert len(status["relays"]) == 2 and status["adcs"] == [{"voltage": 11.31}]
    assert status["ext_temperature"]["0"]["tC"] == 24.5
    assert status["ext_temperature"]["1"]["tC"] == 999

    await client.post("/_mock/status", json={"status": {"adcs": [{"voltage": 4.2}]}})
    assert (await (await client.get("/status")).json())["adcs"][0]["voltage"] == 4.2


async def test_em_has_one_relay_and_two_channels(mock):
    inst, client = await mock("gen1-em")
    status = await (await client.get("/status")).json()
    assert len(status["relays"]) == 1 and len(status["emeters"]) == 2
    assert status["emeters"][0]["total"] == 125000.0
    assert status["emeters"][1]["is_valid"] is False
    assert (await client.get("/relay/1")).status == 400


async def test_gas_self_test_mute_and_valve(mock, clock):
    inst, client = await mock("gen1-gas")
    status = await (await client.get("/status")).json()
    assert status["gas_sensor"]["alarm_state"] == "none"
    assert (await client.get("/settings/valve/0?go=close")).status == 400
    await client.post("/_mock/status", json={"status": {"valves": [{"state": "opened"}]}})
    assert (await (await client.get("/settings/valve/0?go=close")).json())["state"] == "closed"
    assert (await client.get("/settings/valve/0?go=shut")).status == 400
    assert (await (await client.get("/self_test")).json()) == {"ok": True}
    status = await (await client.get("/status")).json()
    assert status["gas_sensor"]["alarm_state"] == "test"
    assert status["gas_sensor"]["self_test_state"] == "running"
    assert status["valves"][0]["state"] == "closed"
    clock.advance(3)
    sensor = (await (await client.get("/status")).json())["gas_sensor"]
    assert sensor["self_test_state"] == "completed" and sensor["alarm_state"] == "none"
    assert (await client.get("/mute")).status == 200 and inst.device.gas_muted is True
    assert (await client.get("/unmute")).status == 200 and inst.device.gas_muted is False


async def test_only_a_gas_has_a_self_test(mock):
    inst, client = await mock("gen1-plug-s")
    assert (await client.get("/self_test")).status == 404


@pytest.mark.parametrize(
    ("profile", "kind", "hostname"),
    [
        ("gen1-shelly2", "SHSW-21", "shellyswitch-02000000B031"),
        ("gen1-smoke", "SHSM-01", "shellysmoke-02000000B032"),
        ("gen1-4pro", "SHSW-44", "shelly4pro-02000000B033"),
        ("gen1-3em", "SHEM-3", "shellyem3-02000000B034"),
        ("gen1-plug", "SHPLG-1", "shellyplug-02000000B035"),
        ("gen1-plug-e", "SHPLG2-1", "shellyplug-e-02000000B036"),
        ("gen1-dimmer", "SHDM-1", "shellydimmer-02000000B037"),
        ("gen1-dw", "SHDW-1", "shellydw-02000000B038"),
        ("gen1-bulb", "SHBLB-1", "shellybulb-02000000B039"),
        ("gen1-rgbw", "SHRGBWW-01", "shellyrgbw-02000000B03A"),
        ("gen1-sense", "SHSEN-1", "shellysense-02000000B03B"),
        ("gen1-air", "SHAIR-1", "shellyair-02000000B03C"),
        ("gen1-vintage1", "SHBVIN-1", "shellyvintage-02000000B03D"),
    ],
)
async def test_older_models_say_what_they_are(mock, profile, kind, hostname):
    inst, client = await mock(profile)
    assert (await (await client.get("/shelly")).json())["type"] == kind
    assert (await (await client.get("/settings")).json())["device"]["hostname"] == hostname


async def test_shelly2_shares_one_meter_and_has_a_roller_mode(mock):
    inst, client = await mock("gen1-shelly2", cover_travel_s=0)
    status = await (await client.get("/status")).json()
    assert len(status["relays"]) == 2 and len(status["meters"]) == 1
    assert (await (await client.get("/shelly")).json())["num_meters"] == 1
    await client.get("/settings?mode=roller")
    await asyncio.sleep(0.05)
    roller = await (await client.get("/roller/0?go=to_pos&roller_pos=40")).json()
    assert roller["current_pos"] == 40


async def test_4pro_has_four_metered_relays_and_no_inputs(mock):
    inst, client = await mock("gen1-4pro")
    status = await (await client.get("/status")).json()
    assert len(status["relays"]) == 4 and len(status["meters"]) == 4
    assert "inputs" not in status
    assert (await (await client.get("/relay/3?turn=on")).json())["ison"] is True


async def test_3em_has_three_phases_and_a_relay_without_toggle(mock):
    inst, client = await mock("gen1-3em")
    status = await (await client.get("/status")).json()
    assert len(status["emeters"]) == 3 and status["total_power"] == 300.5
    assert status["emeters"][0]["pf"] == 0.95 and status["emeters"][2]["is_valid"] is False
    assert (await client.get("/relay/0?turn=toggle")).status == 400
    assert (await (await client.get("/relay/0?turn=on")).json())["ison"] is True


async def test_plug_has_no_coiot_settings(mock):
    inst, client = await mock("gen1-plug")
    assert "coiot" not in await (await client.get("/settings")).json()
    inst, client = await mock("gen1-plug-e")
    assert "coiot" in await (await client.get("/settings")).json()


async def test_bulb_rgbw_and_first_vintage_take_no_fade(mock):
    for profile in ("gen1-bulb", "gen1-rgbw", "gen1-vintage1"):
        inst, client = await mock(profile)
        assert (await client.get("/light/0?turn=on&transition=500")).status == 400
        assert (await (await client.get("/light/0?turn=on")).json())["ison"] is True


async def test_first_rgbw_answers_only_at_light(mock):
    inst, client = await mock("gen1-rgbw")
    assert (await client.get("/color/0?turn=on")).status == 400
    light = await (await client.get("/light/0?red=10&gain=40")).json()
    assert (light["red"], light["gain"]) == (10, 40)


async def test_bulb_has_color_and_white_modes_in_its_range(mock):
    inst, client = await mock("gen1-bulb")
    settings = await (await client.get("/settings")).json()
    assert settings["mode"] == "color" and "alt_modes" not in settings
    await client.get("/settings?mode=white")
    await asyncio.sleep(0.05)
    assert (await (await client.get("/light/0?temp=4000")).json())["temp"] == 4000
    assert (await client.get("/light/0?temp=2700")).status == 400


async def test_sense_reports_motion_at_the_top_and_its_reading_in_its_unit(mock):
    inst, client = await mock("gen1-sense")
    status = await (await client.get("/status")).json()
    assert status["motion"] is False and status["tmp"] == {
        "value": 21.5,
        "is_valid": True,
        "units": "C",
    }
    assert "sleep_mode" not in (await (await client.get("/settings")).json())["device"]
    await client.post("/_mock/status", json={"status": {"motion": True}})
    assert (await (await client.get("/status")).json())["motion"] is True


async def test_smoke_sleeps_and_calls_its_fire_action(mock, receiver):
    inst, client = await mock("gen1-smoke")
    await set_action(client, "fire_detected_url", receiver["base"] + "?a=fire_detected_url")
    await client.post("/_mock/sleep")
    with pytest.raises(aiohttp.ClientError):
        await client.get("/status")
    body = {"status": {"smoke": True}, "actions": ["fire_detected_url"], "awake_ms": 200}
    await client.post("/_mock/wake", json=body)
    assert await calls(receiver, 1) == ["/gen1?a=fire_detected_url"]
    assert (await (await client.get("/status")).json())["smoke"] is True


async def test_first_door_window_reports_without_a_temperature(mock, receiver):
    inst, client = await mock("gen1-dw")
    await set_action(client, "report_url", receiver["base"])
    await client.post("/_mock/wake", json={"status": {"sensor": {"state": "open"}}, "awake_ms": 20})
    assert await calls(receiver, 1) == [
        "/gen1?state=open&lux=10&tilt=0&vibration=0&id=shellydw-02000000B038"
    ]


async def test_air_reads_its_probe(mock):
    inst, client = await mock("gen1-air")
    status = await (await client.get("/status")).json()
    assert status["ext_temperature"]["0"]["tC"] == 22.75 and len(status["inputs"]) == 1
