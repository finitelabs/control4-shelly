async def test_an_ht_reports_temperature_humidity_and_battery(mock, rpc):
    inst, client = await mock("ht-gen3")
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    assert status["temperature:0"]["tC"] == 21.0 and status["temperature:0"]["tF"] == 69.8
    assert status["humidity:0"]["rh"] == 45.0
    assert status["devicepower:0"]["battery"]["percent"] == 100
    await client.post(
        "/_mock/status", json={"key": "temperature:0", "status": {"tC": 19.5, "tF": 67.1}}
    )
    note = await r.note()
    assert note["method"] == "NotifyStatus"
    assert note["params"]["temperature:0"] == {"tC": 19.5, "tF": 67.1}


async def test_a_flood_alarm_is_pushed(mock, rpc):
    inst, client = await mock("flood-s-gen4")
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    assert status["flood:0"]["alarm"] is False
    await client.post("/_mock/status", json={"key": "flood:0", "status": {"alarm": True}})
    note = await r.note()
    assert note["params"]["flood:0"] == {"alarm": True}


async def test_a_presence_zone_counts_people(mock, rpc):
    inst, client = await mock("presence-gen4")
    r = await rpc(client)
    config = (await r.call("Shelly.GetConfig"))["result"]
    assert config["presence"]["main_zone"] == "presencezone:200"
    await client.post(
        "/_mock/status",
        json={"key": "presencezone:200", "status": {"value": True, "num_objects": 2}},
    )
    note = await r.note()
    assert note["params"]["presencezone:200"] == {"value": True, "num_objects": 2}


async def test_plus_uni_add_on_sensors(mock, rpc):
    inst, client = await mock("plus-uni")
    r = await rpc(client)
    config = (await r.call("Shelly.GetConfig"))["result"]
    status = (await r.call("Shelly.GetStatus"))["result"]
    assert config["temperature:101"]["name"] == "Tank"
    assert status["temperature:100"]["tC"] == 18.5
    assert status["humidity:100"]["rh"] == 61.0


async def test_a_smoke_alarm_is_pushed_and_muted(mock, rpc):
    inst, client = await mock("plus-smoke")
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    assert status["smoke:0"] == {"id": 0, "alarm": False, "mute": False}
    await client.post("/_mock/status", json={"key": "smoke:0", "status": {"alarm": True}})
    note = await r.note()
    assert note["params"]["smoke:0"] == {"alarm": True}
    assert (await r.call("Smoke.Mute", {"id": 0}))["result"] is None
    note = await r.note()
    assert note["params"]["smoke:0"] == {"mute": True}
    assert "error" in await r.call("Smoke.Mute", {"id": 3})
