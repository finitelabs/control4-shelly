"""BLU devices through a Shelly host: discovery, adding and deleting, known objects, a device
that encrypts its reports with and without its key, and a Shelly that can't host them."""

from mock_shelly.device import INVALID_ARGUMENT, KEY_ERROR, NO_HANDLER, WRONG_KEY_ERROR

# The i4-gen3 profile's device that encrypts its reports, and its made-up key.
ENCRYPTED = "02:00:00:00:b0:04"
ITS_KEY = "0f1e2d3c4b5a69788796a5b4c3d2e1f0"


async def events_of(r, count):
    out = []
    while len(out) < count:
        note = await r.note()
        if note["method"] == "NotifyEvent":
            out.extend(note["params"]["events"])
    return out


async def test_discovery_reports_devices_not_yet_added(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    reply = await r.call("BTHome.StartDeviceDiscovery", {"duration": 30})
    assert reply["result"] is None
    found = await events_of(r, 3)
    assert [e["event"] for e in found] == [
        "device_discovered",
        "device_discovered",
        "discovery_done",
    ]
    assert all(e["component"] == "bthome" for e in found)
    assert [e["device"]["addr"] for e in found[:2]] == ["02:00:00:00:b0:03", "02:00:00:00:b0:04"]
    assert found[0]["device"]["local_name"] == "SBMO-003Z"
    assert found[1]["device"]["encrypted"] is True
    assert found[2]["device_count"] == 2


async def test_add_device_creates_a_component_and_says_config_changed(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    reply = await r.call(
        "BTHome.AddDevice",
        {"config": {"addr": "02:00:00:00:B0:04", "name": "Cellar", "key": ITS_KEY}},
    )
    assert reply["result"] == {"added": "bthomedevice:202"}
    (changed,) = await events_of(r, 1)
    assert changed["component"] == "sys" and changed["event"] == "config_changed"
    cfg = (await r.call("Shelly.GetConfig"))["result"]["bthomedevice:202"]
    assert cfg["addr"] == ENCRYPTED and cfg["name"] == "Cellar"
    assert "key" not in cfg
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["rssi"] == -74
    assert status["key"] is True and "errors" not in status


async def test_a_device_that_does_not_encrypt_has_no_key_and_no_error(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 200}))["result"]
    assert status["key"] is False and "errors" not in status
    assert status["battery"] == 100


async def test_an_encrypted_device_is_added_without_its_key_and_cannot_be_read(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    reply = await r.call("BTHome.AddDevice", {"config": {"addr": ENCRYPTED, "name": "Cellar"}})
    assert reply["result"] == {"added": "bthomedevice:202"}
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["rssi"] == -74
    assert status["key"] is False and "errors" not in status
    await client.post("/_mock/blu", json={"key": "bthomedevice:202"})
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["key"] is False and status["errors"] == [KEY_ERROR]
    assert "battery" not in status and "packet_id" not in status
    assert status["last_updated_ts"] > 0
    known = (await r.call("BTHomeDevice.GetKnownObjects", {"id": 202}))["result"]
    assert known == {"id": 202, "objects": []}


async def status_notes(r, key, count=1):
    out = []
    while len(out) < count:
        note = await r.note()
        if note["method"] == "NotifyStatus" and key in note["params"]:
            out.append(note["params"][key])
    return out


async def test_the_right_key_is_tried_on_the_next_report(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    await r.call("BTHome.AddDevice", {"config": {"addr": ENCRYPTED}})
    await client.post("/_mock/blu", json={"key": "bthomedevice:202"})
    (unread,) = await status_notes(r, "bthomedevice:202")
    assert unread["errors"] == [KEY_ERROR]
    reply = await r.call("BTHomeDevice.SetConfig", {"id": 202, "config": {"key": ITS_KEY.upper()}})
    assert reply["result"] == {"restart_required": False}
    (took,) = await status_notes(r, "bthomedevice:202")
    assert took == {"key": True}
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["key"] is True and status["errors"] == [KEY_ERROR]
    assert status["last_updated_ts"] == unread["last_updated_ts"]
    await client.post("/_mock/blu", json={"key": "bthomedevice:202", "status": {"rssi": -50}})
    (read,) = await status_notes(r, "bthomedevice:202")
    assert read == {
        "packet_id": 1,
        "last_updated_ts": unread["last_updated_ts"] + 1,
        "errors": None,
        "battery": 81,
        "rssi": -50,
    }
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert "errors" not in status and status["battery"] == 81
    known = (await r.call("BTHomeDevice.GetKnownObjects", {"id": 202}))["result"]
    assert known["objects"] == [{"obj_id": 69, "idx": 0, "component": None}]


async def test_a_key_the_shelly_took_is_in_no_config(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    await r.call("BTHome.AddDevice", {"config": {"addr": ENCRYPTED}})
    await r.call("BTHomeDevice.SetConfig", {"id": 202, "config": {"key": ITS_KEY}})
    cfg = (await r.call("BTHomeDevice.GetConfig", {"id": 202}))["result"]
    assert sorted(cfg) == ["addr", "id", "meta", "name"]
    listed = (
        await r.call(
            "Shelly.GetComponents",
            {"keys": ["bthomedevice:202"], "include": ["config", "status"]},
        )
    )["result"]["components"]
    (device,) = listed
    assert "key" not in device["config"] and device["status"]["key"] is True
    assert ITS_KEY not in str(await r.call("Shelly.GetConfig"))


async def test_a_wrong_key_fails_to_decrypt_at_the_next_report_and_says_no_more(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    await r.call("BTHome.AddDevice", {"config": {"addr": ENCRYPTED, "key": ITS_KEY}})
    await client.post("/_mock/blu", json={"key": "bthomedevice:202"})
    read = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert read["packet_id"] == 1 and "errors" not in read
    await r.call("BTHomeDevice.SetConfig", {"id": 202, "config": {"key": "00" * 16}})
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status == read
    await client.post("/_mock/blu", json={"key": "bthomedevice:202", "event": "single_push"})
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["key"] is True and status["errors"] == [WRONG_KEY_ERROR]
    assert "battery" not in status and "packet_id" not in status
    assert status["last_updated_ts"] == read["last_updated_ts"] + 1
    await client.post(
        "/_mock/blu",
        json={"key": "bthomedevice:202", "event": "single_push", "status": {"rssi": -40}},
    )
    after = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert after == status
    await r.call("BTHomeDevice.SetConfig", {"id": 202, "config": {"key": None}})
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["key"] is False and status["errors"] == [WRONG_KEY_ERROR]
    await client.post("/_mock/blu", json={"key": "bthomedevice:202"})
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["errors"] == [KEY_ERROR]
    await r.call("BTHomeDevice.SetConfig", {"id": 202, "config": {"name": "Cellar"}})
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["errors"] == [KEY_ERROR]
    await r.call("BTHomeDevice.SetConfig", {"id": 202, "config": {"key": ITS_KEY}})
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["key"] is True and status["errors"] == [KEY_ERROR]
    await client.post("/_mock/blu", json={"key": "bthomedevice:202"})
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert "errors" not in status and status["packet_id"] == 1


async def test_a_paired_shelly_says_it_has_no_key_with_one_given(mock, rpc):
    inst, client = await mock("i4-gen3")
    inst.device.profile["blu_nearby"] = [
        {**found, "paired": True} if found["addr"].lower() == ENCRYPTED else found
        for found in inst.device.profile["blu_nearby"]
    ]
    r = await rpc(client)
    await r.call("BTHome.AddDevice", {"config": {"addr": ENCRYPTED, "key": ITS_KEY}})
    await client.post("/_mock/blu", json={"key": "bthomedevice:202"})
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["key"] is False and status["paired"] is True and "errors" not in status
    await r.call("BTHomeDevice.SetConfig", {"id": 202, "config": {"key": "00" * 16}})
    await client.post("/_mock/blu", json={"key": "bthomedevice:202"})
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["key"] is False and status["errors"] == [WRONG_KEY_ERROR]


async def test_a_packet_the_shelly_cannot_read_names_no_packet_and_no_press(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    await r.call("BTHome.AddDevice", {"config": {"addr": ENCRYPTED}})
    await events_of(r, 1)
    await client.post(
        "/_mock/blu",
        json={"key": "bthomedevice:202", "event": "single_push", "status": {"rssi": -50}},
    )
    await client.post("/_mock/event", json={"key": "sys", "event": "marker"})
    after = await events_of(r, 1)
    assert [e["event"] for e in after] == ["marker"]
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["rssi"] == -50 and status["last_updated_ts"] > 0
    assert "packet_id" not in status and "battery" not in status
    await client.post("/_mock/blu", json={"key": "bthomedevice:202", "status": {"rssi": -40}})
    again = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert again == status
    await r.call("BTHomeDevice.SetConfig", {"id": 202, "config": {"key": ITS_KEY}})
    await client.post(
        "/_mock/blu", json={"key": "bthomedevice:202", "event": "single_push", "idx": 0}
    )
    events = []
    while not any(e["event"] == "single_push" for e in events):
        events.extend(await events_of(r, 1))
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 202}))["result"]
    assert status["packet_id"] == 1


async def test_add_device_refuses_one_it_has(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    reply = await r.call("BTHome.AddDevice", {"config": {"addr": "02:00:00:00:b0:01"}})
    assert reply["error"]["code"] == INVALID_ARGUMENT
    reply = await r.call("BTHome.AddDevice", {"config": {}})
    assert reply["error"]["code"] == INVALID_ARGUMENT


async def test_delete_device_takes_its_sensors(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    reply = await r.call("BTHome.DeleteDevice", {"id": 201})
    assert "error" not in reply
    keys = set((await r.call("Shelly.GetConfig"))["result"])
    assert "bthomedevice:201" not in keys
    assert "bthomesensor:201" not in keys and "bthomesensor:202" not in keys
    assert "bthomedevice:200" in keys and "bthomesensor:200" in keys


async def test_known_objects_list_sensors_and_what_has_none(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    reply = await r.call("BTHomeDevice.GetKnownObjects", {"id": 200})
    assert reply["result"] == {
        "id": 200,
        "objects": [
            {"obj_id": 1, "idx": 0, "component": "bthomesensor:200"},
            {"obj_id": 58, "idx": 0, "component": None},
        ],
    }


async def test_a_press_is_an_event_of_the_device(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    await r.call("Shelly.GetDeviceInfo")
    await client.post(
        "/_mock/event", json={"key": "bthomedevice:200", "event": "single_push", "data": {"idx": 0}}
    )
    (press,) = await events_of(r, 1)
    assert press["component"] == "bthomedevice:200" and press["id"] == 200
    assert press["event"] == "single_push" and press["idx"] == 0


async def test_each_packet_is_named_in_the_status_before_its_press(mock, rpc):
    inst, client = await mock("i4-gen3")
    r = await rpc(client)
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 200}))["result"]
    assert status["packet_id"] == 0
    await client.post(
        "/_mock/blu", json={"key": "bthomedevice:200", "event": "single_push", "idx": 0}
    )
    notes = []
    while len(notes) < 2:
        note = await r.note()
        if note["method"] in ("NotifyStatus", "NotifyEvent"):
            notes.append(note)
    assert notes[0]["method"] == "NotifyStatus"
    heard = notes[0]["params"]["bthomedevice:200"]
    assert heard == {"packet_id": 1, "last_updated_ts": heard["last_updated_ts"]}
    assert heard["last_updated_ts"] > 0
    (press,) = notes[1]["params"]["events"]
    assert press["event"] == "single_push" and "packet_id" not in press
    await client.post("/_mock/blu", json={"key": "bthomedevice:200", "status": {"rssi": -50}})
    status = (await r.call("BTHomeDevice.GetStatus", {"id": 200}))["result"]
    assert status["packet_id"] == 2 and status["rssi"] == -50


async def test_a_shelly_that_cant_host_has_no_handler(mock, rpc):
    inst, client = await mock("plus-uni")
    r = await rpc(client)
    for method in ("BTHome.StartDeviceDiscovery", "BTHome.AddDevice"):
        reply = await r.call(method, {"config": {"addr": "02:00:00:00:b0:04"}})
        assert reply["error"]["code"] == NO_HANDLER
    methods = (await r.call("Shelly.ListMethods"))["result"]["methods"]
    assert not any(m.startswith("BTHome") for m in methods)
