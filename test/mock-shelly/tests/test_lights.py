from mock_shelly.device import INVALID_ARGUMENT


async def test_a_dimmer_level_over_a_time_is_reported(mock, rpc):
    inst, client = await mock("dimmer-gen4-us")
    r = await rpc(client)
    reply = await r.call(
        "Light.Set", {"id": 0, "on": True, "brightness": 25, "transition_duration": 1.5}
    )
    assert reply["result"] is None
    note = await r.note()
    assert note["params"]["light:0"] == {"output": True, "brightness": 25, "source": "WS_in"}


async def test_a_time_below_zero_is_refused(mock, rpc):
    inst, client = await mock("dimmer-gen4-us")
    r = await rpc(client)
    reply = await r.call("Light.Set", {"id": 0, "on": True, "transition_duration": -1})
    assert reply["error"]["code"] == INVALID_ARGUMENT


async def test_rgbw_takes_a_color_and_its_white(mock, rpc):
    inst, client = await mock("plus-rgbw-pm")
    r = await rpc(client)
    status = (await r.call("Shelly.GetStatus"))["result"]
    assert status["rgbw:0"]["white"] == 0 and "apower" in status["rgbw:0"]
    await r.call("RGBW.Set", {"id": 0, "on": True, "rgb": [10, 20, 30], "white": 0})
    note = await r.note()
    assert note["params"]["rgbw:0"] == {"output": True, "rgb": [10, 20, 30], "source": "WS_in"}
    reply = await r.call("RGBW.Set", {"id": 0, "white": 300})
    assert reply["error"]["code"] == INVALID_ARGUMENT


async def test_rgbcct_lights_one_part_at_a_time(mock, rpc):
    inst, client = await mock("pro-rgbww-pm")
    r = await rpc(client)
    await r.call("CCT.Set", {"id": 0, "on": True, "ct": 3000})
    await r.note()
    await r.call("RGB.Set", {"id": 0, "on": True, "rgb": [0, 255, 0]})
    await r.call("CCT.Set", {"id": 0, "on": False})
    first, second = await r.note(), await r.note()
    assert first["params"]["rgb:0"] == {"output": True, "rgb": [0, 255, 0], "source": "WS_in"}
    assert second["params"]["cct:0"] == {"output": False}


async def test_one_component_shows_a_color_or_a_white(mock, rpc):
    inst, client = await mock("rgbcct-bulb-gen3")
    r = await rpc(client)
    await r.call("RGBCCT.Set", {"id": 0, "on": True, "rgb": [0, 0, 255]})
    note = await r.note()
    assert note["params"]["rgbcct:0"] == {
        "output": True,
        "rgb": [0, 0, 255],
        "mode": "rgb",
        "source": "WS_in",
    }
    await r.call("RGBCCT.Set", {"id": 0, "ct": 3000})
    status = (await r.call("Shelly.GetStatus"))["result"]["rgbcct:0"]
    assert (status["mode"], status["ct"], status["rgb"]) == ("cct", 3000, [0, 0, 255])
    reply = await r.call("RGBCCT.Set", {"id": 0, "ct": 3000, "rgb": [0, 0, 255]})
    assert reply["error"]["code"] == INVALID_ARGUMENT
