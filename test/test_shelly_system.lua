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
T.eq("nor once withdrawn and offered again", #announced, 1)

T.section("an offer across a restart of the Shelly")
system = fresh()
local function offering(uptime, available)
  return { sys = { uptime = uptime, available_updates = available } }
end
system:sync({ ver = "1.6.0" }, {}, offering(900, {}), true)
system:changed(
  "sys",
  { uptime = 950, available_updates = { stable = { version = "1.7.0" }, beta = { version = "1.8.0-beta1" } } }
)
T.eq("told once", announced, { "1.7.0" })
-- A Shelly that just started offers nothing until it has checked for firmware itself.
system:sync({ ver = "1.6.0" }, {}, offering(26, {}), true)
T.eq("none shows while it offers none", shown[System.FIRMWARE_UPDATE], System.UP_TO_DATE)
system:changed("sys", { uptime = 200, available_updates = { stable = { version = "1.7.0" } } })
T.eq("the same version after it isn't told again", #announced, 1)
T.eq("though it shows", shown[System.FIRMWARE_UPDATE], "1.7.0 available")
system:sync({ ver = "1.6.0" }, {}, offering(26, {}), true)
system:setChannel("Beta")
system:setChannel("Stable")
system:changed("sys", { uptime = 200, available_updates = { stable = { version = "1.7.0" } } })
T.eq("nor when Firmware Channel was picked while it offered none", #announced, 1)
system:changed("sys", { uptime = 300, available_updates = { stable = { version = "1.7.1" } } })
T.eq("a newer one is", announced, { "1.7.0", "1.7.1" })

T.section("an offer across a driver restart that comes with the Shelly's own, as after a power cut")
do
  local before = fresh()
  before:sync({ ver = "1.6.0" }, {}, offering(900, {}), true)
  before:changed("sys", { uptime = 950, available_updates = { stable = { version = "1.7.0" } } })
  T.eq("told once", announced, { "1.7.0" })
  ShimPersistLand()
  local after = fresh()
  after:restore()
  after:sync({ ver = "1.6.0" }, {}, offering(26, {}), true)
  after:changed("sys", { uptime = 200, available_updates = { stable = { version = "1.7.0" } } })
  T.eq("the same version once the Shelly has checked isn't told again", announced, {})
  after:changed("sys", { uptime = 300, available_updates = { stable = { version = "1.8.0" } } })
  T.eq("a newer one is", announced, { "1.8.0" })
  after:forget()
  ShimPersistLand()
  local other = fresh()
  other:restore()
  other:sync({ ver = "1.6.0" }, {}, offering(26, {}), true)
  other:changed("sys", { uptime = 200, available_updates = { stable = { version = "1.8.0" } } })
  T.eq("another Shelly's offer of it is, once the driver was pointed at that one", announced, { "1.8.0" })
end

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

T.section("a restart the device asks for after an update")
do
  local realTime = os.time
  local now = realTime()
  os.time = function()
    return now
  end
  local function reboots()
    local n = 0
    for _, c in ipairs(calls) do
      n = n + (c.method == "Shelly.Reboot" and 1 or 0)
    end
    return n
  end
  local function updated(sleeps, needed)
    CancelTimer(System.RESTART_TIMER)
    calls = {}
    local u = System:new(call, function() end, sleeps and function()
      return true
    end)
    u:sync({ ver = "1.6.0" }, {}, { sys = { uptime = 900 } }, true)
    u:_beginUpdate("1.7.0")
    u:sync({ ver = "1.7.0" }, {}, { sys = { uptime = 5, restart_required = needed } }, true)
    return u
  end
  local function waits()
    return Timer[System.RESTART_TIMER] ~= nil
  end

  local u = updated(false, true)
  T.eq("isn't given before the reads are done", reboots(), 0)
  ShimFireTimers(System.RESTART_TIMER)
  T.eq("then once", reboots(), 1)
  u:sync({ ver = "1.7.0" }, {}, { sys = { uptime = 4, restart_required = true } }, true)
  T.eq("not again if it still asks", waits(), false)

  u = updated(false, false)
  T.eq("none when it doesn't ask", waits(), false)
  now = now + System.RESTART_WINDOW_S
  u:changed("sys", { restart_required = true })
  T.eq("one it asks for a little later is given", waits(), true)
  u:changed("sys", { restart_required = false })
  ShimFireTimers(System.RESTART_TIMER)
  T.eq("but not once it stops asking", reboots(), 0)

  u = updated(false, false)
  now = now + System.RESTART_WINDOW_S + 1
  u:changed("sys", { restart_required = true })
  T.eq("one asked for long after is a person's to give", waits(), false)

  updated(true, true)
  T.eq("a device that sleeps isn't restarted", waits(), false)

  u = updated(false, true)
  u:_beginUpdate("1.8.0")
  ShimFireTimers(System.RESTART_TIMER)
  T.eq("nor one that is updating again", reboots(), 0)
  u:forget()

  u = updated(false, true)
  u:forget()
  T.eq("nor once the driver is pointed at another", waits(), false)

  calls = {}
  u = System:new(call, function() end)
  u:sync({ ver = "1.6.0" }, {}, { sys = { uptime = 900 } }, true)
  u:sync({ ver = "1.7.0" }, {}, { sys = { uptime = 5, restart_required = true } }, true)
  T.eq("nor after an update started elsewhere", waits(), false)
  os.time = realTime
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
  m:setMode("Cover")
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

T.section("a mode change the Shelly never confirms")
do
  local sent = {}
  local refuse = nil
  local m = System:new(function(method, params)
    if method == "Shelly.SetProfile" then
      sent[#sent + 1] = params.name
      if refuse then
        return deferred.new():reject(refuse)
      end
      return deferred.new():resolve({})
    end
    return deferred.new():resolve({ profiles = { switch = {}, cover = {} } })
  end, function() end)
  m:sync({ ver = "1.6.0", profile = "switch" }, {}, {}, true)
  m:setMode("Cover")
  T.truthy("is waited on for a while", Timer[System.MODE_TIMER])
  -- The Shelly took the call and never restarted: later reads show the mode it had, with no reconnect.
  m:sync({ ver = "1.6.0", profile = "switch" }, {}, {}, false)
  m:setMode("Cover")
  T.eq("a second pick meanwhile is not sent", #sent, 1)
  ShimFireTimers(System.MODE_TIMER)
  T.eq("then given up", m.changingTo, nil)
  T.eq("with Device Mode back on the Shelly's mode", shown[System.DEVICE_MODE], "Switches")
  m:setMode("Cover")
  T.eq("so a later pick is sent", #sent, 2)
  m:sync({ ver = "1.6.0", profile = "cover" }, {}, {}, true)
  T.eq("a change the reconnect confirms", m.changingTo, nil)
  T.falsy("is waited on no longer", Timer[System.MODE_TIMER])
  refuse = { code = -103, message = "busy" }
  m:setMode("Switches")
  T.eq("nor is one the Shelly refuses", m.changingTo, nil)
  T.falsy("whose wait ends with it", Timer[System.MODE_TIMER])
end

T.section("a mode change under way as the driver is pointed at another Shelly")
do
  local pending, sent = {}, {}
  local m = System:new(function(method)
    sent[#sent + 1] = method
    local d = deferred.new()
    pending[method] = d
    return d
  end, function() end)
  local function take(mode)
    m:sync({ ver = "1.6.0", profile = mode }, {}, {}, true)
  end
  take("switch")
  pending["Shelly.ListProfiles"]:resolve({ profiles = { switch = {}, cover = {} } })
  m:setMode("Cover")
  local late = pending["Shelly.SetProfile"]
  m:forget()
  T.eq("there is no mode until that one is read", m:modeLabel(), "")
  shown[System.DEVICE_MODE] = nil
  late:reject({ code = -1, message = "refused" })
  T.eq("the last one's late answer shows nothing", shown[System.DEVICE_MODE], nil)
  take("switch")
  pending["Shelly.ListProfiles"]:resolve({ profiles = { switch = {}, cover = {} } })
  local before = #sent
  m:setMode("Cover")
  T.eq("and the new one takes a mode at once", sent[before + 1], "Shelly.SetProfile")
  m:forget()
end

T.section("modes")
system = fresh()
calls = {}
system:sync({ ver = "1.6.0" }, {}, {}, true)
T.eq("a Shelly with one mode lists none", #calls, 0)
T.eq("and changes none", system:setMode("Cover"), nil)
system:sync({ ver = "1.6.0", profile = "switch" }, {}, {}, true)
calls = {}
T.eq("its own mode is no change", system:setMode("Switches"), nil)
T.eq("and sends nothing", #calls, 0)

T.section("a mode list the device can't give")
do
  local asked, refuse, listed = 0, false, nil
  local updatePropertyList = C4.UpdatePropertyList
  function C4:UpdatePropertyList(_, list)
    listed = list
  end
  local m = System:new(function()
    asked = asked + 1
    if refuse then
      return deferred.new():reject({ code = 429, message = "busy" })
    end
    return deferred.new():resolve({ profiles = { switch = {}, cover = {} } })
  end, function() end)
  m:sync({ ver = "1.6.0", profile = "switch" }, {}, {}, true)
  refuse = true
  m:sync({ ver = "1.6.0", profile = "cover" }, {}, {}, true)
  T.eq("leaves the one it gave before", listed, "Cover,Switches")
  T.eq("at the mode it's in now", shown[System.DEVICE_MODE], "Cover")
  T.eq("whose others can still be picked", m:modeOf("Switches"), "switch")
  m:sync({ ver = "1.6.0", profile = "triphase" }, {}, {}, true)
  T.eq("a mode that list doesn't have shows alone", listed, "Three-Phase Meter")
  T.eq("as the mode it's in", shown[System.DEVICE_MODE], "Three-Phase Meter")
  asked = 0
  m:sync({ ver = "1.6.0", profile = "triphase" }, {}, {}, false)
  T.eq("and the next read asks for the list again", asked, 1)
  C4.UpdatePropertyList = updatePropertyList
end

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
T.eq("the device's own name for it is no label", pro:modeOf("rgbcct"), nil)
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

T.finish()
