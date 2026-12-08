-- Tests for src/shelly/system.lua: which firmware Update Firmware would take, when an offer is news, update events
-- told apart from others, one update at a time, a restart told from a reconnect, a reply lost to a disconnect, and a mode change that isn't one.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_system.lua

local T = require("testlib")
require("c4_shim")
local deferred = require("deferred")

local System = require("shelly.system")

local shown = {}
function UpdateProperty(name, value)
  shown[name] = value
end
function SetPropertyVisible() end
function UpdatePropertyList() end

local calls = {}
local function call(method, params)
  calls[#calls + 1] = { method = method, params = params }
  return deferred.new():resolve({ profiles = {} })
end

local announced = {}
local function fresh()
  announced = {}
  return System:new(call, function(v)
    announced[#announced + 1] = v
  end)
end

T.section("what Update Firmware takes")
local system = fresh()
system:sync({ ver = "1.6.0" }, {}, { sys = { available_updates = { stable = { version = "1.6.0" } } } }, true)
T.eq("an offer of the installed version is no offer", system:offered(), nil)
T.eq("and shows up to date", shown[System.FIRMWARE_UPDATE], System.UP_TO_DATE)
system:changed("sys", { available_updates = { stable = { version = "1.7.0" }, beta = { version = "1.6.0" } } })
system:setChannel("Beta")
local v, stage = system:offered()
T.eq("on beta with no newer beta, stable", (v or "") .. " " .. (stage or ""), "1.7.0 stable")
system:changed("sys", { available_updates = { stable = { version = "" } } })
T.eq("an empty version is no offer", system:offered(), nil)

T.section("when an offer is news")
system = fresh()
system:sync({ ver = "1.6.0" }, {}, {}, true)
T.eq("none at start is taken in silence", #announced, 0)
system:changed("sys", { available_updates = { stable = { version = "1.7.0" } } })
T.eq("the first after it is told", announced, { "1.7.0" })
system:sync({ ver = "1.6.0" }, {}, { sys = { available_updates = { stable = { version = "1.7.0" } } } }, true)
T.eq("not again after a reconnect", #announced, 1)
system:changed("sys", { available_updates = {} })
system:changed("sys", { available_updates = { stable = { version = "1.7.0" } } })
T.eq("but again once withdrawn and offered again", #announced, 2)

T.section("events")
T.eq("another component's event isn't an update's", system:event({ component = "input:0", event = "ota_begin" }), false)
T.eq("nor another sys event", system:event({ component = "sys", event = "config_changed" }), false)
T.eq("a progress without a percent still shows", system:event({ component = "sys", event = "ota_progress" }), true)
T.eq("as updating", shown[System.FIRMWARE_UPDATE], "Updating")

T.section("a second Update Firmware while one starts")
do
  local pending = {}
  local sent = {}
  local updating = System:new(function(method, params)
    sent[#sent + 1] = method
    local d = deferred.new()
    pending[#pending + 1] = d
    return d
  end, function() end)
  updating:sync({ ver = "1.6.0" }, {}, {}, true)
  sent = {}
  updating:update()
  T.eq("the first checks for firmware", sent, { "Shelly.CheckForUpdate" })
  T.eq("a second before the check answers is refused", updating:update(), nil)
  T.eq("and sends nothing", #sent, 1)
  pending[#pending]:resolve({ stable = { version = "1.7.0" } })
  T.eq("the first then updates", sent[2], "Shelly.Update")
  T.eq("a third while it runs is refused too", updating:update(), nil)
  T.eq("and sends nothing either", #sent, 2)
end

T.section("telling a restart from a reconnect")
do
  local function updating(uptime)
    local u = System:new(function(method)
      return deferred.new():resolve(method == "Shelly.CheckForUpdate" and { stable = { version = "1.7.0" } } or nil)
    end, function() end)
    u:sync({ ver = "1.6.0" }, {}, { sys = { uptime = uptime } }, true)
    u:update()
    return u
  end
  local u = updating(100)
  u:changed("sys", { uptime = 160 })
  u:sync({ ver = "1.6.0" }, {}, { sys = { uptime = 170 } }, true)
  T.eq("a reconnect with uptime still rising keeps waiting", u.updatingTo, "1.7.0")
  T.eq("and isn't a failure", u.failed, false)
  u:sync({ ver = "1.6.0" }, {}, { sys = { uptime = 3 } }, true)
  T.eq(
    "a lower uptime on the old version is an update that didn't finish",
    shown[System.FIRMWARE_UPDATE],
    "Update did not finish"
  )
  T.eq("a failure", u.failed, true)

  u = updating(100)
  u:event({ component = "sys", event = "ota_success" })
  u:sync({ ver = "1.6.0" }, {}, { sys = {} }, true)
  T.eq("so is the old version after ota_success, with no uptime", u.failed, true)

  u = updating(100)
  u:sync({ ver = "1.6.0" }, {}, { sys = {} }, true)
  T.eq("with no uptime and no ota_success, it keeps waiting", u.updatingTo, "1.7.0")
  ShimFireTimers()
  T.eq("until the timeout gives up", u.updatingTo, nil)
  T.eq("saying it couldn't confirm", shown[System.FIRMWARE_UPDATE], "Couldn't confirm the update")
  T.eq("which isn't a failure", u.failed, false)

  u = updating(100)
  u:sync({ ver = "1.7.0" }, {}, { sys = { uptime = 4 } }, true)
  ShimFireTimers()
  T.eq("a finished update stops the timeout", shown[System.FIRMWARE_UPDATE], System.UP_TO_DATE)
end

T.section("a reply lost to a disconnect")
do
  local DROPPED = { code = -1, message = "disconnected" }
  local u = System:new(function(method)
    if method == "Shelly.Update" then
      return deferred.new():reject(DROPPED)
    end
    return deferred.new():resolve({ stable = { version = "1.7.0" } })
  end, function() end)
  u:sync({ ver = "1.6.0" }, {}, { sys = { uptime = 100 } }, true)
  u:update()
  T.eq("isn't an update refused", u.failed, false)
  T.eq("which is still waited on", u.updatingTo, "1.7.0")
  T.eq("and still shown", shown[System.FIRMWARE_UPDATE], "Updating to 1.7.0")
  u:sync({ ver = "1.7.0" }, {}, { sys = { uptime = 2 } }, true)
  T.eq("the reconnect decides", u.updatingTo, nil)
  T.eq("here, that it took", u.failed, false)
  ShimFireTimers()

  local m = System:new(function(method)
    if method == "Shelly.SetProfile" then
      return deferred.new():reject(DROPPED)
    end
    return deferred.new():resolve({ profiles = { switch = {}, cover = {} } })
  end, function() end)
  m:sync({ ver = "1.6.0", profile = "switch" }, {}, {}, true)
  m:setMode("cover")
  T.eq("nor a mode change refused", m.changingTo, "cover")
  m:sync({ ver = "1.6.0", profile = "cover" }, {}, {}, true)
  T.eq("which the reconnect settles", m.changingTo, nil)
  T.eq("in the new mode", m.mode, "cover")

  local refused = System:new(function(method)
    if method == "Shelly.Update" then
      return deferred.new():reject({ code = -1, message = "not connected" })
    end
    return deferred.new():resolve({ stable = { version = "1.7.0" } })
  end, function() end)
  refused:sync({ ver = "1.6.0" }, {}, {}, true)
  refused:update()
  T.eq("a call never sent still fails", refused.failed, true)
end

T.section("modes")
system = fresh()
calls = {}
system:sync({ ver = "1.6.0" }, {}, {}, true)
T.eq("a Shelly with one mode lists none", #calls, 0)
T.eq("and changes none", system:setMode("cover"), nil)
system:sync({ ver = "1.6.0", profile = "switch" }, {}, {}, true)
calls = {}
T.eq("its own mode is no change", system:setMode("switch"), nil)
T.eq("and sends nothing", #calls, 0)

T.section("mode labels")
T.eq("a Pro RGBWW's five lights", System.labelOf("light"), "Dimmed Lights")
T.eq("its color and tunable white", System.labelOf("rgbcct"), "RGB + Tunable White")
T.eq("its two tunable whites", System.labelOf("cctx2"), "Two Tunable White Lights")
T.eq("its color and two lights", System.labelOf("rgbx2light"), "RGB + Two Dimmed Lights")
T.eq("a 3EM's three phases", System.labelOf("triphase"), "Three-Phase Meter")
T.eq("a Gen1 RGBW2 in color", System.labelOf("color"), "Color Light")
T.eq("a Gen1 2.5 as a roller", System.labelOf("roller"), "Cover")
T.eq("a Gen1 RGBW2 or Color Bulb in white", System.labelOf("white"), "White")
T.eq("a mode with no label shows as the device names it", System.labelOf("dali"), "dali")
local pro = System:new(function()
  return deferred.new():resolve({ profiles = { light = {}, rgbcct = {}, cctx2 = {}, rgbx2light = {} } })
end, function() end)
pro:sync({ ver = "1.6.0", profile = "light" }, {}, {}, true)
T.eq("a label names its mode", pro:modeOf("Two Tunable White Lights"), "cctx2")
T.eq("as does the device's own name", pro:modeOf("rgbcct"), "rgbcct")
T.eq("a value naming no mode names none", pro:modeOf("Cover"), nil)

T.section("a Gen1 device that goes back to pending without restarting failed its update")
do
  local function gen1Updating(answer)
    local u = System:new(function(method)
      if method == "Shelly.CheckForUpdate" then
        return deferred.new():resolve({ stable = { version = "1.14.0" } })
      end
      return deferred.new():resolve(method == "Shelly.Update" and answer or nil)
    end, function() end)
    u:sync({ ver = "1.11.8" }, {}, { sys = { uptime = 500, update_state = "pending" } }, true)
    u:update()
    return u
  end
  local u = gen1Updating({ status = "updating" })
  T.eq("the device took the update", u.updatingTo, "1.14.0")
  u:changed("sys", { uptime = 503, update_state = "pending" })
  T.eq("back to pending with no restart: a failure", u.failed, true)
  T.eq("said so", shown[System.FIRMWARE_UPDATE], "Update failed: the Shelly couldn't download it")
  T.eq("and no longer waited on", u.updatingTo, nil)
  T.truthy("so it can be tried again", u:update())

  u = gen1Updating(nil)
  u:changed("sys", { uptime = 501, update_state = "pending" })
  T.eq("still pending before the device said updating: keeps waiting", u.updatingTo, "1.14.0")
  u:changed("sys", { uptime = 502, update_state = "updating" })
  u:changed("sys", { uptime = 520, update_state = "updating" })
  T.eq("updating keeps waiting", u.updatingTo, "1.14.0")
  u:changed("sys", { uptime = 523, update_state = "idle" })
  T.eq("then idle with no restart: a failure", u.failed, true)

  u = gen1Updating({ status = "updating" })
  u:changed("sys", { uptime = 520, update_state = "updating" })
  u:sync({ ver = "1.11.8" }, {}, { sys = { uptime = 2, update_state = "idle" } }, true)
  T.eq(
    "a restart on the old version is the restart's failure, not this one",
    shown[System.FIRMWARE_UPDATE],
    "Update did not finish"
  )
  u = gen1Updating({ status = "updating" })
  u:sync({ ver = "1.14.0" }, {}, { sys = { uptime = 3, update_state = "idle" } }, true)
  T.eq("restarted on the new version: done", u.failed, false)
  T.eq("and nothing shown as failed", u.updatingTo, nil)

  local realTime, now = os.time, 1000
  os.time = function()
    return now
  end
  u = gen1Updating({ status = "pending" })
  u:changed("sys", { uptime = 505, update_state = "pending" })
  T.eq("never seen updating: waits out its start", u.updatingTo, "1.14.0")
  now = now + System.GEN1_START_S
  u:changed("sys", { uptime = 525, update_state = "pending" })
  T.eq("still pending after it: a failure", u.failed, true)
  T.eq("said so too", shown[System.FIRMWARE_UPDATE], "Update failed: the Shelly couldn't download it")
  os.time = realTime

  u = gen1Updating({ status = "updating" })
  u:changed("sys", { uptime = 503, update_state = "pending" })
  u:sync({ ver = "1.14.0" }, {}, { sys = { uptime = 2, update_state = "idle" } }, true)
  T.eq("updated another way after failing: the failure is cleared", u.failed, false)
  T.eq("and no longer shown", shown[System.FIRMWARE_UPDATE] ~= "Update failed: the Shelly couldn't download it", true)
  u = gen1Updating({ status = "updating" })
  u:changed("sys", { uptime = 503, update_state = "pending" })
  u:sync({ ver = "1.11.8" }, {}, { sys = { uptime = 2, update_state = "pending" } }, true)
  T.eq("a restart on the same version keeps the failure", u.failed, true)

  local g2 = System:new(function(method)
    return deferred.new():resolve(method == "Shelly.CheckForUpdate" and { stable = { version = "1.7.0" } } or nil)
  end, function() end)
  g2:sync({ ver = "1.6.0" }, {}, { sys = { uptime = 100 } }, true)
  g2:update()
  g2:changed("sys", { uptime = 105 })
  T.eq("a Gen2 device, with no update state, keeps waiting", g2.updatingTo, "1.7.0")
end

T.section("a Gen1 device that can't download its update gets it from the controller")
do
  local function fakeHost(answer)
    local host = { prepared = {}, removed = 0 }
    function host:serves(model)
      return model == "SHRGBW2"
    end
    function host:prepare(model, stage, wanted)
      self.prepared[#self.prepared + 1] = model .. " " .. tostring(stage)
      self.wanted = wanted
      self.pending = deferred.new()
      if answer then
        self.pending:resolve(answer)
      end
      return self.pending
    end
    function host:remove()
      self.removed = self.removed + 1
    end
    host.isNewer = require("shelly.firmware_host").isNewer
    return host
  end
  local function relaying(host, model, update)
    local sent = {}
    local u = System:new(function(method, params)
      sent[#sent + 1] = { method = method, params = params }
      if method == "Shelly.CheckForUpdate" then
        return deferred.new():resolve({ stable = { version = "1.14.0" } })
      end
      if method == "Shelly.Update" and update then
        return update(params)
      end
      return deferred.new():resolve(method == "Shelly.Update" and { status = "updating" } or nil)
    end, function() end, nil, host)
    u:sync(
      { ver = "1.12.1", model = model or "SHRGBW2" },
      {},
      { sys = { uptime = 500, update_state = "pending" } },
      true
    )
    u:update()
    return u, sent
  end

  local host = fakeHost({ url = "http://10.0.0.1/driver/example/firmware-1.zip", version = "1.14.0" })
  local u, sent = relaying(host)
  u:changed("sys", { uptime = 503, update_state = "pending" })
  T.eq("the controller fetches the model's stable file", host.prepared, { "SHRGBW2 stable" })
  T.eq("and points the device at it", sent[#sent].params, { url = "http://10.0.0.1/driver/example/firmware-1.zip" })
  T.eq("still waiting on the same version", u.updatingTo, "1.14.0")
  T.eq("shown as coming from the controller", shown[System.FIRMWARE_UPDATE], "Updating to 1.14.0 from the controller")
  u:changed("sys", { uptime = 504, update_state = "updating" })
  u:sync({ ver = "1.14.0", model = "SHRGBW2" }, {}, { sys = { uptime = 3, update_state = "idle" } }, true)
  T.eq("restarted on the new version: done", u.updatingTo, nil)
  T.eq("and the file is removed", host.removed, 1)
  T.eq("not shown as failed", u.failed, false)

  host = fakeHost({ url = "http://10.0.0.1/driver/example/firmware-1.zip", version = "1.14.0" })
  u = relaying(host)
  u:changed("sys", { uptime = 504, update_state = "updating" })
  u:sync({ ver = "1.12.1", model = "SHRGBW2" }, {}, { sys = { uptime = 2, update_state = "idle" } }, true)
  T.eq("a restart on the old version also turns to the controller", #host.prepared, 1)
  u:changed("sys", { uptime = 5, update_state = "updating" })
  u:sync({ ver = "1.12.1", model = "SHRGBW2" }, {}, { sys = { uptime = 2, update_state = "idle" } }, true)
  T.eq("failing from the controller too is shown, with no second try", #host.prepared, 1)
  T.eq("as the restart's failure", shown[System.FIRMWARE_UPDATE], "Update did not finish")
  T.eq("and the file is removed", host.removed, 1)
  T.truthy("an Update Firmware after it starts again", u:update())

  host = fakeHost(nil)
  u = relaying(host)
  u:changed("sys", { uptime = 503, update_state = "pending" })
  T.eq("while the file downloads, it says so", shown[System.FIRMWARE_UPDATE], "Downloading 1.14.0 to the controller")
  host.pending:reject("HTTP GET request stopped")
  T.eq(
    "a failed download is shown",
    shown[System.FIRMWARE_UPDATE],
    "Update failed: the controller couldn't download it either"
  )
  T.eq("and ends the update", u.updatingTo, nil)

  host = fakeHost(nil)
  u = relaying(host)
  u:changed("sys", { uptime = 503, update_state = "pending" })
  u:sync({ ver = "1.14.0", model = "SHRGBW2" }, {}, { sys = { uptime = 2, update_state = "idle" } }, true)
  T.eq("a file that arrives after the update ended isn't wanted", host.wanted(), false)

  host = fakeHost({ url = "http://10.0.0.1/x.zip", version = "1.14.0" })
  u = relaying(host, "SHSW-1")
  u:changed("sys", { uptime = 503, update_state = "pending" })
  T.eq("a model the controller can't serve fails as before", #host.prepared, 0)
  T.eq("said so", shown[System.FIRMWARE_UPDATE], "Update failed: the Shelly couldn't download it")

  host = fakeHost({ url = "http://10.0.0.1/x.zip", version = "1.12.1" })
  u, sent = relaying(host)
  u:changed("sys", { uptime = 503, update_state = "pending" })
  T.eq("a file no newer than the installed firmware isn't sent", sent[#sent].params.url, nil)
  T.eq("said so", shown[System.FIRMWARE_UPDATE], "Update failed: Shelly's file isn't newer")
  T.eq("and removed", host.removed, 1)

  host = fakeHost({ url = "http://10.0.0.1/x.zip", version = "1.14.1" })
  u = relaying(host)
  u:changed("sys", { uptime = 503, update_state = "pending" })
  T.eq("a newer file than offered is waited for as its version", u.updatingTo, "1.14.1")

  host = fakeHost({ url = "http://10.0.0.1/x.zip", version = "1.14.0" })
  u = relaying(host, nil, function(params)
    if params.url then
      return deferred.new():reject({ code = 400, message = "bad url" })
    end
    return deferred.new():resolve({ status = "updating" })
  end)
  u:changed("sys", { uptime = 503, update_state = "pending" })
  T.eq("a device that refuses the address shows why", shown[System.FIRMWARE_UPDATE], "Update failed: bad url")
  T.eq("and the file is removed", host.removed, 1)

  local fire
  local realSetTimer = SetTimer
  SetTimer = function(_, _, fn)
    fire = fn
  end
  host = fakeHost({ url = "http://10.0.0.1/x.zip", version = "1.14.0" })
  u = relaying(host)
  u:changed("sys", { uptime = 503, update_state = "pending" })
  fire()
  SetTimer = realSetTimer
  T.eq("an update never confirmed removes the file", host.removed, 1)
  T.eq("and ends", u.updatingTo, nil)

  host = fakeHost(nil)
  u = relaying(host)
  u:changed("sys", { uptime = 503, update_state = "pending" })
  u:changed("sys", { uptime = 504, update_state = "updating" })
  u:changed("sys", { uptime = 505, update_state = "pending" })
  T.eq("readings before the device has the address don't end it", u.updatingTo, "1.14.0")
  T.eq("nor show a failure", u.failed, false)

  host = fakeHost(nil)
  u, sent = relaying(host)
  u:changed("sys", { uptime = 503, update_state = "pending" })
  local first, firstWanted = host.pending, host.wanted
  u:sync({ ver = "1.12.1", model = "SHRGBW2" }, {}, { sys = { uptime = 2, update_state = "idle" } }, true)
  u:update()
  u:changed("sys", { uptime = 5, update_state = "pending" })
  local count = #sent
  T.eq("an earlier hand-off is no longer wanted", firstWanted(), false)
  T.eq("the new one is", host.wanted(), true)
  first:resolve({ url = "http://10.0.0.1/old.zip", version = "1.14.0" })
  T.eq("an earlier hand-off's late download doesn't drive the new one", #sent, count)
  T.eq("nor removes its file", host.removed, 1)
  host.pending:resolve({ url = "http://10.0.0.1/new.zip", version = "1.14.0" })
  T.eq("the new one sends its own", sent[#sent].params.url, "http://10.0.0.1/new.zip")
end

T.finish()
