import aiohttp

from conftest import wait_up
from mock_shelly.device import FAILED_PRECONDITION, INVALID_ARGUMENT, NO_HANDLER, NOT_FOUND


async def events_until(r, last):
    """The Sys events up to and including `last`, skipping status changes."""
    names = []
    while True:
        note = await r.note()
        if note["method"] != "NotifyEvent":
            continue
        for ev in note["params"]["events"]:
            names.append(ev)
            if ev["event"] == last:
                return names


async def test_nothing_offered(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    assert (await r.call("Shelly.CheckForUpdate"))["result"] == {}
    sys = (await r.call("Shelly.GetStatus"))["result"]["sys"]
    assert sys["available_updates"] == {}
    reply = await r.call("Shelly.Update", {"stage": "stable"})
    assert reply["error"]["code"] == NOT_FOUND


async def test_an_offer_shows_in_status_and_check(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    # A call subscribes the connection to notifications.
    assert (await r.call("Shelly.CheckForUpdate"))["result"] == {}
    await client.post("/_mock/updates", json={"stable": {"version": "2.3.0"}})
    note = await r.note()
    assert note["params"]["sys"] == {"available_updates": {"stable": {"version": "2.3.0"}}}
    check = (await r.call("Shelly.CheckForUpdate"))["result"]
    assert check["stable"]["version"] == "2.3.0" and check["stable"]["build_id"]
    await client.post("/_mock/updates", json={"beta": {"version": "2.4.0-beta1"}})
    note = await r.note()
    assert note["params"]["sys"]["available_updates"] == {
        "stable": None,
        "beta": {"version": "2.4.0-beta1"},
    }


async def test_update_reports_progress_and_restarts_on_the_new_firmware(mock, rpc):
    inst, client = await mock(
        updates={"stable": {"version": "2.3.0"}, "beta": {"version": "2.4.0-beta1"}}
    )
    r = await rpc(client)
    assert (await r.call("Shelly.Update", {"stage": "stable"}))["result"] is None
    busy = await r.call("Shelly.Update", {"stage": "stable"})
    assert busy["error"]["code"] == FAILED_PRECONDITION
    events = await events_until(r, "ota_success")
    assert [e["event"] for e in events] == ["ota_begin"] + ["ota_progress"] * 4 + ["ota_success"]
    assert events[-2]["progress_percent"] == 100
    assert events[-1]["msg"] == "Update applied, rebooting"
    msg = await r.ws.receive(timeout=1)
    assert msg.type in (aiohttp.WSMsgType.CLOSE, aiohttp.WSMsgType.CLOSED)
    await wait_up(inst)
    r = await rpc(client)
    info = (await r.call("Shelly.GetDeviceInfo"))["result"]
    assert info["ver"] == "2.3.0" and "2.3.0" in info["fw_id"]
    sys = (await r.call("Shelly.GetStatus"))["result"]["sys"]
    assert sys["available_updates"] == {"beta": {"version": "2.4.0-beta1"}}


async def test_update_to_beta(mock, rpc):
    inst, client = await mock(
        updates={"stable": {"version": "2.3.0"}, "beta": {"version": "2.4.0-beta1"}}
    )
    r = await rpc(client)
    await r.call("Shelly.Update", {"stage": "beta"})
    await events_until(r, "ota_success")
    await wait_up(inst)
    r = await rpc(client)
    assert (await r.call("Shelly.GetDeviceInfo"))["result"]["ver"] == "2.4.0-beta1"


async def test_failed_update_keeps_the_firmware_and_stays_up(mock, rpc):
    inst, client = await mock(updates={"stable": {"version": "2.3.0"}})
    r = await rpc(client)
    await client.post("/_mock/ota_error", json={"msg": "Unexpected end of data"})
    await r.call("Shelly.Update")
    events = await events_until(r, "ota_error")
    assert events[-1]["msg"] == "Unexpected end of data"
    assert not inst.down
    assert (await r.call("Shelly.GetDeviceInfo"))["result"]["ver"] == "2.2.1"
    await client.post("/_mock/ota_error", json={"msg": None})
    assert (await r.call("Shelly.Update"))["result"] is None


async def test_update_takes_stage_or_url(mock, rpc):
    inst, client = await mock(updates={"stable": {"version": "2.3.0"}})
    r = await rpc(client)
    reply = await r.call("Shelly.Update", {"stage": "stable", "url": "http://192.0.2.1/fw.zip"})
    assert reply["error"]["code"] == INVALID_ARGUMENT


async def test_identify(mock, rpc):
    inst, client = await mock()
    r = await rpc(client)
    assert (await r.call("Shelly.Identify"))["error"]["code"] == NO_HANDLER
    inst, client = await mock(identify=True)
    r = await rpc(client)
    assert (await r.call("Shelly.Identify"))["result"] is None
    assert inst.device.identified == 1
