"""Radiator valves: a BLU TRV through a BLU Gateway Gen3's BluTrv component, and a Gen1 Shelly TRV over HTTP."""

from mock_shelly.device import INVALID_ARGUMENT, NO_HANDLER


async def test_gateway_shows_the_trv_and_its_bthome_device(mock, rpc):
    inst, client = await mock("blu-gateway-g3")
    r = await rpc(client)
    status = (await r.call("BluTrv.GetStatus", {"id": 200}))["result"]
    assert status["target_C"] == 21.0 and status["current_C"] == 24.7 and status["pos"] == 0
    assert status["errors"] == [] and status["battery"] == 100
    config = (await r.call("Shelly.GetConfig"))["result"]
    assert config["blutrv:200"]["trv"] == "bthomedevice:200"
    assert config["bthomedevice:200"]["addr"] == config["blutrv:200"]["addr"]
    methods = (await r.call("Shelly.ListMethods"))["result"]["methods"]
    assert "BluTrv.Call" in methods and "BluTrv.GetStatus" in methods


async def test_set_target_through_the_gateway_reports_it(mock, rpc):
    inst, client = await mock("blu-gateway-g3")
    r = await rpc(client)
    reply = await r.call(
        "BluTrv.Call",
        {"id": 200, "method": "TRV.SetTarget", "params": {"id": 0, "target_C": 22.5}},
    )
    assert reply["result"] is None
    note = await r.note()
    assert note["params"]["bthomesensor:200"]["value"] == 22.5
    note = await r.note()
    assert note["method"] == "NotifyStatus"
    assert note["params"]["blutrv:200"] == {"target_C": 22.5}
    assert inst.device.trv_calls[-1] == {
        "key": "blutrv:200",
        "method": "TRV.SetTarget",
        "params": {"id": 0, "target_C": 22.5},
    }


async def test_a_new_room_temperature_comes_on_the_trvs_sensor_alone(mock, rpc):
    inst, client = await mock("blu-gateway-g3")
    r = await rpc(client)
    await r.call("Shelly.GetDeviceInfo")
    change = {"key": "blutrv:200", "status": {"current_C": 24.2}}
    assert (await client.post("/_mock/status", json=change)).status == 200
    note = await r.note()
    assert note["params"]["bthomesensor:201"]["value"] == 24.2
    assert await r.nothing()
    status = (await r.call("BluTrv.GetStatus", {"id": 200}))["result"]
    assert status["current_C"] == 24.7
    change = {"key": "blutrv:200", "status": {"rsv": 52}}
    assert (await client.post("/_mock/status", json=change)).status == 200
    await r.note()
    status = (await r.call("BluTrv.GetStatus", {"id": 200}))["result"]
    assert status["current_C"] == 24.2
    change = {"key": "blutrv:200", "status": {"current_C": 24.0, "rsv": 53}}
    assert (await client.post("/_mock/status", json=change)).status == 200
    note = await r.note()
    assert note["params"]["bthomesensor:201"]["value"] == 24.0
    note = await r.note()
    assert note["params"]["blutrv:200"] == {"rsv": 53}
    assert await r.nothing()
    status = (await r.call("BluTrv.GetStatus", {"id": 200}))["result"]
    assert status["current_C"] == 24.0


async def test_set_target_out_of_range_is_refused(mock, rpc):
    inst, client = await mock("blu-gateway-g3")
    r = await rpc(client)
    reply = await r.call(
        "BluTrv.Call", {"id": 200, "method": "TRV.SetTarget", "params": {"id": 0, "target_C": 31}}
    )
    assert reply["error"]["code"] == INVALID_ARGUMENT


async def test_boost_and_clear(mock, rpc):
    inst, client = await mock("blu-gateway-g3")
    r = await rpc(client)
    boost = {"id": 200, "method": "TRV.SetBoost", "params": {"id": 0, "duration": 900}}
    remote = (await r.call("BluTrv.GetRemoteStatus", {"id": 200}))["result"]
    assert "boost" not in remote["status"]["trv:0"]
    assert (await r.call("BluTrv.Call", boost))["result"] is None
    boosted = (await r.call("BluTrv.GetRemoteStatus", {"id": 200}))["result"]
    assert boosted["v"] > remote["v"]
    assert boosted["status"]["trv:0"]["boost"]["duration"] == 900
    clear = {"id": 200, "method": "TRV.ClearBoost", "params": {"id": 0}}
    assert (await r.call("BluTrv.Call", clear))["result"] is None
    remote = (await r.call("BluTrv.GetRemoteStatus", {"id": 200}))["result"]
    assert "boost" not in remote["status"]["trv:0"]
    calibrate = {"id": 200, "method": "TRV.Calibrate", "params": {"id": 0}}
    assert (await r.call("BluTrv.Call", calibrate))["result"] is None
    assert [c["method"] for c in inst.device.trv_calls] == [
        "TRV.SetBoost",
        "TRV.ClearBoost",
        "TRV.Calibrate",
    ]
    other = {"id": 200, "method": "TRV.Dance", "params": {"id": 0}}
    assert (await r.call("BluTrv.Call", other))["error"]["code"] == NO_HANDLER


async def test_a_device_without_a_trv_lists_no_blutrv_methods(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    methods = (await r.call("Shelly.ListMethods"))["result"]["methods"]
    assert not any(m.startswith("BluTrv") for m in methods)


async def test_gen1_trv_status_and_settings(mock):
    inst, client = await mock("gen1-trv")
    shelly = await (await client.get("/shelly")).json()
    assert shelly["type"] == "SHTRV-01"
    status = await (await client.get("/status")).json()
    thermostat = status["thermostats"][0]
    assert thermostat["target_t"]["value"] == 21.0 and thermostat["tmp"]["value"] == 19.4
    assert status["calibrated"] is True and status["bat"]["value"] == 87
    settings = await (await client.get("/settings")).json()
    assert settings["device"]["hostname"] == "shellytrv-02000000B030"
    assert settings["thermostats"][0]["boost_minutes"] == 30


async def test_gen1_trv_target(mock):
    inst, client = await mock("gen1-trv")
    out = await (await client.get("/settings/thermostats/0?target_t=22.5")).json()
    assert out["target_t"]["value"] == 22.5
    status = await (await client.get("/status")).json()
    assert status["thermostats"][0]["target_t"]["value"] == 22.5
    assert (await client.get("/settings/thermostats/0?target_t=35")).status == 400
    assert (await client.get("/settings/thermostats/1?target_t=20")).status == 400


async def test_gen1_trv_target_in_fahrenheit(mock):
    inst, client = await mock("gen1-trv")
    for part in (inst.device.profile["status"], inst.device.profile["settings"]):
        part["thermostats"][0]["target_t"].update(units="F", value=70.0)
    out = await (await client.get("/settings/thermostats/0?target_t=69.8")).json()
    assert out["target_t"] == {"enabled": True, "value": 69.8, "units": "F"}
    assert (await client.get("/settings/thermostats/0?target_t=21")).status == 400


async def test_gen1_trv_boost(mock):
    inst, client = await mock("gen1-trv")
    out = await (await client.get("/thermostats/0?boost_minutes=10")).json()
    assert out["boost_minutes"] == 10
    status = await (await client.get("/status")).json()
    assert status["thermostats"][0]["boost_minutes"] == 10
    out = await (await client.get("/thermostats/0?boost_minutes=0")).json()
    assert out["boost_minutes"] == 0
    assert (await client.get("/thermostats/0?boost_minutes=-1")).status == 400


async def test_gen1_trv_calibrate(mock):
    inst, client = await mock("gen1-trv")
    before = (await (await client.get("/status")).json())["calibrated"]
    assert (await client.get("/calibrate")).status == 200
    assert inst.device.trv_calibrations == 1
    assert (await (await client.get("/status")).json())["calibrated"] == before


async def test_gen1_calibrate_on_a_device_that_isnt_a_trv(mock):
    inst, client = await mock("gen1-dimmer")
    assert (await client.get("/calibrate")).status == 404
