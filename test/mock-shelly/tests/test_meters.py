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


def test_every_meter_kind_has_a_builder():
    assert {"em", "emdata", "em1", "em1data"} <= set(components.TYPES)
