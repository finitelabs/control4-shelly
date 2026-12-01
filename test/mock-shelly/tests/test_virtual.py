async def test_only_dynamic_components_when_asked(mock, rpc):
    inst, client = await mock("1pm-mini-gen3-virtual")
    r = await rpc(client)
    every = (await r.call("Shelly.GetComponents", {"include": ["config", "status"]}))["result"]
    assert "switch:0" in [c["key"] for c in every["components"]]
    dynamic = (
        await r.call(
            "Shelly.GetComponents", {"dynamic_only": True, "include": ["config", "status"]}
        )
    )["result"]
    keys = [c["key"] for c in dynamic["components"]]
    assert keys == [
        "boolean:200",
        "number:201",
        "text:202",
        "enum:203",
        "button:204",
        "group:205",
    ]
    by_key = {c["key"]: c for c in dynamic["components"]}
    assert by_key["number:201"]["config"]["name"] == "Setpoint"
    assert by_key["number:201"]["status"]["value"] == 21
    assert by_key["enum:203"]["config"]["options"] == ["away", "home", "night"]


async def test_each_value_sets_and_is_pushed(mock, rpc):
    inst, client = await mock("1pm-mini-gen3-virtual")
    r = await rpc(client)
    for method, key, value in (
        ("Boolean.Set", "boolean:200", True),
        ("Number.Set", "number:201", 25),
        ("Text.Set", "text:202", "hello"),
        ("Enum.Set", "enum:203", "night"),
    ):
        ident = int(key.split(":")[1])
        assert (await r.call(method, {"id": ident, "value": value}))["result"] is None
        note = await r.note()
        assert note["method"] == "NotifyStatus"
        assert note["params"][key]["value"] == value
        assert note["params"][key]["source"] == "WS_in"


async def test_values_out_of_bounds_are_refused(mock, rpc):
    inst, client = await mock("1pm-mini-gen3-virtual")
    r = await rpc(client)
    assert "error" in await r.call("Number.Set", {"id": 201, "value": 31})
    assert "error" in await r.call("Enum.Set", {"id": 203, "value": "party"})
    assert "error" in await r.call("Boolean.Set", {"id": 200, "value": "yes"})
    assert "error" in await r.call("Text.Set", {"id": 202})
    status = (await r.call("Shelly.GetStatus"))["result"]
    assert status["number:201"]["value"] == 21
    assert status["enum:203"]["value"] == "home"
    await r.nothing()


async def test_a_virtual_button_is_triggered(mock, rpc):
    inst, client = await mock("1pm-mini-gen3-virtual")
    r = await rpc(client)
    assert (await r.call("Button.Trigger", {"id": 204, "event": "double_push"}))["result"] is None
    note = await r.note()
    assert note["method"] == "NotifyEvent"
    event = note["params"]["events"][0]
    assert (event["component"], event["event"]) == ("button:204", "double_push")
    assert "error" in await r.call("Button.Trigger", {"id": 204, "event": "quadruple_push"})


async def test_components_added_and_removed_are_announced(mock, rpc):
    inst, client = await mock("1pm-mini-gen3-virtual")
    r = await rpc(client)
    await r.call("Shelly.GetDeviceInfo")
    resp = await client.post(
        "/_mock/add_component", json={"key": "number:206", "spec": {"config": {"name": "Level"}}}
    )
    assert resp.status == 200
    note = await r.note()
    event = note["params"]["events"][0]
    assert (event["component"], event["event"], event["target"]) == (
        "sys",
        "component_added",
        "number:206",
    )
    dynamic = (await r.call("Shelly.GetComponents", {"dynamic_only": True}))["result"]
    assert "number:206" in [c["key"] for c in dynamic["components"]]

    await client.post("/_mock/remove_component", json={"key": "number:206"})
    note = await r.note()
    event = note["params"]["events"][0]
    assert (event["event"], event["target"]) == ("component_removed", "number:206")
    resp = await client.post("/_mock/add_component", json={"key": "switch:1"})
    assert resp.status == 400
