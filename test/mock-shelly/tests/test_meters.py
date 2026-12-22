from conftest import wait_up
from mock_shelly import components

FIELDS = ("current", "voltage", "act_power", "aprt_power", "pf", "freq")


async def test_triphase_meter_fields(mock, rpc):
    inst, client = await mock("3em-gen3")
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    em = status["em:0"]
    for phase in "abc":
        assert {f"{phase}_{f}" for f in FIELDS} <= set(em)
    assert {"n_current", "total_current", "total_act_power", "total_aprt_power"} <= set(em)
    assert em["n_current"] is None
    data = status["emdata:0"]
    for phase in "abc":
        assert {f"{phase}_total_act_energy", f"{phase}_total_act_ret_energy"} <= set(data)
    assert {"total_act", "total_act_ret"} <= set(data)


async def test_monophase_channel_fields(mock, rpc):
    inst, client = await mock("3em-gen3")
    await client.post("/_mock/profile", json={"name": "monophase"})
    await wait_up(inst)
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    for i in range(3):
        assert set(FIELDS) <= set(status[f"em1:{i}"])
        assert {"total_act_energy", "total_act_ret_energy"} <= set(status[f"em1data:{i}"])


async def test_a_reading_the_meter_cannot_take_goes_out_as_null(mock, rpc):
    inst, client = await mock("3em-gen3")
    r = await rpc(client)
    await r.call("Shelly.GetDeviceInfo")
    await client.post(
        "/_mock/status", json={"key": "em:0", "status": {"a_pf": None, "total_act_power": 12.5}}
    )
    note = await r.note()
    assert note["params"]["em:0"] == {"a_pf": None, "total_act_power": 12.5}


async def test_a_meter_with_no_output_gives_its_energy_beside_its_power(mock, rpc):
    inst, client = await mock("pm-mini-gen3")
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    assert "switch:0" not in status
    pm = status["pm1:0"]
    assert {"apower", "voltage", "current", "freq"} <= set(pm)
    assert "total" in pm["aenergy"] and "total" in pm["ret_aenergy"]


async def test_a_meters_energy_is_reset_by_name(mock, rpc):
    inst, client = await mock("pm-mini-gen3")
    r = await rpc(client)
    totals = {"aenergy": {"total": 12.5}, "ret_aenergy": {"total": 3.0}}
    await client.post("/_mock/status", json={"key": "pm1:0", "status": totals})
    await r.call("PM1.ResetCounters", {"id": 0, "type": ["aenergy"]})
    pm = (await r.call("Shelly.GetStatus"))["result"]["pm1:0"]
    assert (pm["aenergy"]["total"], pm["ret_aenergy"]["total"]) == (0.0, 3.0)


def test_every_meter_kind_has_a_builder():
    assert {"em", "emdata", "em1", "em1data", "pm1"} <= set(components.TYPES)
