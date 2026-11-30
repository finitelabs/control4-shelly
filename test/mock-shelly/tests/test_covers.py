"""A cover on the 2PM's cover profile: travel over time, a stop part way, no position until it
is calibrated, and slats."""

from conftest import wait_up

from mock_shelly.device import FAILED_PRECONDITION


async def cover(mock, rpc, **overrides):
    inst, client = await mock(**overrides)
    await client.post("/_mock/profile", json={"name": "cover"})
    await wait_up(inst)
    r = await rpc(client)
    await r.call("Shelly.GetDeviceInfo")
    return inst, client, r


async def moved(inst, clock, seconds):
    """Advance the clock and let the device report where its covers are."""
    clock.advance(seconds)
    inst.device.tick()
    await inst.flush()


async def test_a_cover_travels_over_time(mock, rpc, clock):
    inst, client, r = await cover(mock, rpc, cover_travel_s=10)
    await r.call("Cover.Open", {"id": 0})
    first = (await r.note())["params"]["cover:0"]
    assert first["state"] == "opening" and first["target_pos"] == 100
    await moved(inst, clock, 4)
    assert (await r.note())["params"]["cover:0"] == {"current_pos": 40}
    await moved(inst, clock, 3)
    assert (await r.note())["params"]["cover:0"] == {"current_pos": 70}
    await moved(inst, clock, 5)
    assert (await r.note())["params"]["cover:0"] == {
        "state": "open",
        "current_pos": 100,
        "target_pos": None,
    }
    assert inst.device.runs == {}


async def test_a_stop_leaves_it_part_way(mock, rpc, clock):
    inst, client, r = await cover(mock, rpc, cover_travel_s=10)
    await r.call("Cover.GoToPosition", {"id": 0, "pos": 80})
    await r.note()
    await moved(inst, clock, 2.5)
    assert (await r.note())["params"]["cover:0"] == {"current_pos": 25}
    await r.call("Cover.Stop", {"id": 0})
    stop = (await r.note())["params"]["cover:0"]
    assert stop["state"] == "stopped" and stop["target_pos"] is None
    assert inst.device.components["cover:0"]["status"]["current_pos"] == 25
    await moved(inst, clock, 10)
    await r.nothing()


async def test_the_ticker_reports_travel_on_its_own(mock, rpc, clock):
    inst, client, r = await cover(mock, rpc, cover_travel_s=1)
    await r.call("Cover.Open", {"id": 0})
    await r.note()
    clock.advance(1)
    last = (await r.note())["params"]["cover:0"]
    assert last["state"] == "open"


async def test_with_no_position_it_reports_only_its_ends(mock, rpc, clock):
    inst, client, r = await cover(mock, rpc, cover_travel_s=10)
    await client.post(
        "/_mock/status",
        json={"key": "cover:0", "status": {"pos_control": False, "current_pos": None}},
    )
    await r.note()
    lost = await r.call("Cover.GoToPosition", {"id": 0, "pos": 50})
    assert lost["error"]["code"] == FAILED_PRECONDITION
    await r.call("Cover.Open", {"id": 0})
    first = (await r.note())["params"]["cover:0"]
    assert first["state"] == "opening" and first.get("target_pos") is None
    await moved(inst, clock, 5)
    await r.nothing()
    await moved(inst, clock, 5)
    assert (await r.note())["params"]["cover:0"] == {"state": "open"}
    assert "current_pos" not in inst.device.components["cover:0"]["status"]


async def test_calibration_gives_it_a_position(mock, rpc, clock):
    inst, client, r = await cover(mock, rpc, cover_travel_s=10)
    await client.post(
        "/_mock/status",
        json={"key": "cover:0", "status": {"pos_control": False, "current_pos": None}},
    )
    await r.note()
    await r.call("Cover.Calibrate", {"id": 0})
    assert (await r.note())["params"]["cover:0"]["state"] == "calibrating"
    await moved(inst, clock, 10)
    await r.nothing()
    await moved(inst, clock, 10)
    done = (await r.note())["params"]["cover:0"]
    assert done == {"state": "stopped", "pos_control": True, "current_pos": 0}
    assert (await r.call("Cover.GoToPosition", {"id": 0, "pos": 30}))["result"] is None


async def test_slats(mock, rpc, clock):
    inst, client, r = await cover(mock, rpc, cover_travel_s=0)
    off = await r.call("Cover.GoToPosition", {"id": 0, "slat_pos": 50})
    assert off["error"]["code"] == FAILED_PRECONDITION
    await r.call("Cover.SetConfig", {"id": 0, "config": {"slat": {"enable": True}}})
    assert (await r.note())["params"]["cover:0"] == {"slat_pos": 0}
    await r.note()
    assert (await r.call("Cover.GoToPosition", {"id": 0, "slat_pos": 60}))["result"] is None
    assert (await r.note())["params"]["cover:0"] == {"slat_pos": 60}
    await r.call("Cover.Open", {"id": 0})
    notes = [(await r.note())["params"]["cover:0"] for _ in range(3)]
    assert notes[1] == {"slat_pos": 100}
    await r.call("Cover.SetConfig", {"id": 0, "config": {"slat": {"enable": False}}})
    assert (await r.note())["params"]["cover:0"] == {"slat_pos": None}


async def test_slats_need_a_calibrated_cover(mock, rpc, clock):
    inst, client, r = await cover(mock, rpc, cover_travel_s=0)
    await r.call("Cover.SetConfig", {"id": 0, "config": {"slat": {"enable": True}}})
    await client.post(
        "/_mock/status",
        json={"key": "cover:0", "status": {"pos_control": False, "current_pos": None}},
    )
    refused = await r.call("Cover.GoToPosition", {"id": 0, "slat_pos": 50})
    assert refused["error"]["code"] == FAILED_PRECONDITION


async def test_a_cover_instance_runs_in_its_own_profile(mock, rpc):
    inst, client = await mock(profile="cover", mac="02000000A00F")
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    assert "cover:0" in status and "switch:0" not in status
    assert (await r.call("Cover.GetStatus", {"id": 0}))["result"]["pos_control"] is True
