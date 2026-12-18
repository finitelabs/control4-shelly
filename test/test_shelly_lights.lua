-- Tests for src/shelly/lights.lua: a SHELLY_LIGHT connection per light, the light's state from its components'
-- statuses, the calls a Shelly Light's SET makes, and the Shelly Light each light needs.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_lights.lua

local T = require("testlib")
require("c4_shim")
local S = require("shelly_fixtures")

local bindings = require("lib.bindings")
local deferred = require("deferred")
local Lights = require("shelly.lights")

-- Composer binds only connections of the same type: 1 is CONTROL, 2 is PROXY.
local here = debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "./"
local function consumerType(path, class)
  local f = assert(io.open(here .. path, "r"))
  local xml = f:read("*a")
  f:close()
  for conn in xml:gmatch("<connection>(.-)</connection>") do
    if
      conn:find("<classname>" .. class .. "</classname>", 1, true) and conn:find("<consumer>True</consumer>", 1, true)
    then
      return ({ ["1"] = "CONTROL", ["2"] = "PROXY" })[conn:match("<type>(%d+)</type>")]
    end
  end
end

local proxied = {}
function C4:SendToProxy(idBinding, command, params)
  proxied[#proxied + 1] = { id = idBinding, command = command, params = params }
end
local function lastTo(id)
  for i = #proxied, 1, -1 do
    if proxied[i].id == id then
      return proxied[i]
    end
  end
end
local function stateTo(id)
  local last = lastTo(id)
  if not last or last.command ~= "UPDATE_STATE" then
    return nil, nil
  end
  return DeserializeSafe(last.params.light), DeserializeSafe(last.params.state)
end

local calls = {}
local refuse = false
local isConnected = true
local lights = Lights:new(function(method, params)
  calls[#calls + 1] = { method = method, params = params }
  if refuse then
    return deferred.new():reject({ code = -103, message = "refused" })
  end
  return deferred.new():resolve(nil)
end, function()
  return isConnected
end)

-- The shapes a Shelly gives: a light's metering fields, and its Kelvin range in config.
local function lightStatus(id, over)
  local status = { id = id, source = "init", output = false, brightness = 100, apower = 0.0, aenergy = { total = 0 } }
  for k, v in pairs(over or {}) do
    status[k] = v
  end
  return status
end

T.section("which lights a device has")
local found = Lights.found({
  ["light:1"] = { id = 1 },
  ["light:0"] = { id = 0, name = "Porch" },
  ["cct:0"] = { id = 0, ct_range = { 3000, 6000 } },
  ["cct:1"] = { id = 1 },
  ["switch:0"] = { id = 0 },
  sys = {},
})
T.eq("one per light component, numbered in kind order", #found, 4)
T.eq("a light the device names takes its name", found[1].name, "Porch")
T.eq("the others are Light N", found[2].name, "Light 2")
T.eq("dimmers before whites", found[3].key, "cct:0")
local joined = Lights.found({ ["rgb:0"] = { id = 0 }, ["cct:0"] = { id = 0, name = "Strip" } })
T.eq("color and white on one strip are one light", #joined, 1)
T.eq("keyed as the joined light", joined[1].key, "rgbcct:0")
T.eq("named from either part", joined[1].name, "Strip")
local bulb = Lights.found({ ["rgbcct:0"] = { id = 0, name = "Bulb" }, ["light:0"] = { id = 0 }, sys = {} })
T.eq("a component with color and whites is one light", #bulb, 2)
local last = bulb[#bulb]
T.eq("numbered after the dimmers", { last.key, last.kind, last.name }, { "native:0", "rgbcct", "Bulb" })
local mixed = Lights.found({ ["rgb:0"] = { id = 0 }, ["light:0"] = { id = 0 }, ["light:1"] = { id = 1 } })
T.eq("a color light beside dimmers is its own", #mixed, 3)
T.eq("numbered after them", mixed[3].key .. " " .. mixed[3].name, "rgb:0 Light 3")

T.section("sync")
local config = {
  ["light:0"] = { id = 0 },
  ["rgb:0"] = { id = 0 },
  ["cct:0"] = { id = 0, ct_range = { 3000, 6000 } },
  ["rgbw:0"] = { id = 0 },
  sys = {},
}
local status = {
  ["light:0"] = lightStatus(0, { output = true, brightness = 40, apower = 12.5, aenergy = { total = 1500 } }),
  ["rgb:0"] = lightStatus(0, { output = true, rgb = { 255, 0, 0 }, brightness = 80, apower = 3 }),
  ["cct:0"] = lightStatus(0, { ct = 4500, apower = 1 }),
  ["rgbw:0"] = lightStatus(0, { rgb = { 0, 0, 255 }, white = 100 }),
}
lights:sync(config, status)
local dimmer = bindings:getDynamicBinding("light", "light:0")
local strip = bindings:getDynamicBinding("light", "rgbcct:0")
local rgbw = bindings:getDynamicBinding("light", "rgbw:0")
T.truthy("a connection per light", dimmer and strip and rgbw)
T.eq("of class SHELLY_LIGHT", strip and strip.class, "SHELLY_LIGHT")
T.eq(
  "of the type the Shelly Light's connection takes",
  strip and strip.type,
  consumerType("../drivers/shelly_light/driver.xml", "SHELLY_LIGHT")
)
T.eq("none for the joined light's parts", bindings:getDynamicBinding("light", "rgb:0"), nil)
local info, state = stateTo(dimmer.bindingId)
T.truthy("each told its state on sync", info and state)
T.eq("a dimmer has no color", info.color or info.minK or false, false)
T.eq("its on and brightness", { state.on, state.brightness }, { true, 40 })
T.eq("its power and energy in kWh", { state.power, state.energy }, { 12.5, 1.5 })
T.eq("and no fade limit on a device without one", info.maxFadeMs, nil)
T.eq("a Gen2 or later device's shortest fade goes with it", info.minFadeMs, 500)
lights.minFadeMs = 0
lights:tell(lights.items["light:0"])
T.eq("none on a device that changes at once", (stateTo(dimmer.bindingId) or {}).minFadeMs, nil)
lights.minFadeMs = Lights.MIN_FADE_MS
lights.maxFadeMs = 5000
lights:tell(lights.items["light:0"])
local limited = stateTo(dimmer.bindingId)
T.eq("a Gen1 device's limit goes with it", limited and limited.maxFadeMs, 5000)
lights.maxFadeMs = nil
T.eq("a light fades", info.fades, true)
lights.fades = false
lights:tell(lights.items["light:0"])
T.eq("unless its device takes no fade time", (stateTo(dimmer.bindingId) or {}).fades, false)
lights.fades = true
info, state = stateTo(strip.bindingId)
T.eq("the strip shows color and whites", { info.color, info.minK, info.maxK }, { true, 3000, 6000 })
T.eq("lit in color, from its color part", { state.on, state.brightness, state.rgb and state.rgb[1] }, { true, 80, 255 })
T.eq("with no white while in color", state.ct, nil)
T.eq("its power both parts' sum", state.power, 4)
info, state = stateTo(rgbw.bindingId)
T.eq("an RGBW light shows its color", { info.color, state.rgb and state.rgb[3] }, { true, 255 })

T.section("reports")
lights:changed("cct:0", lightStatus(0, { output = true, ct = 5000, brightness = 60 }))
lights:changed("rgb:0", lightStatus(0, { output = false, rgb = { 255, 0, 0 } }))
_, state = stateTo(strip.bindingId)
T.eq("the strip lit in white shows its whites", { state.on, state.ct, state.brightness, state.rgb }, {
  true,
  5000,
  60,
  nil,
})
lights:changed(
  "light:0",
  lightStatus(0, { output = true, brightness = 10, transition = { target = { brightness = 90 } } })
)
_, state = stateTo(dimmer.bindingId)
T.eq("a change still running reports where it ends", state.brightness, 90)
lights:changed("light:0", lightStatus(0, { output = true, brightness = 90 }))
_, state = stateTo(dimmer.bindingId)
T.eq("and its end once it has", state.brightness, 90)
lights:changed("light:0", { id = 0, output = false, brightness = 90 })
_, state = stateTo(dimmer.bindingId)
T.eq("a reading the device stops giving goes", state.power, nil)
lights:changed("rgbw:0", lightStatus(0, { output = true, rgb = { 0, 0, 0 }, white = 255, brightness = 50 }))
_, state = stateTo(rgbw.bindingId)
T.eq("an RGBW light lit by its white alone shows white", { state.on, state.rgb }, { true, { 255, 255, 255 } })
lights:changed("rgbw:0", lightStatus(0, { output = true, rgb = { 0, 0, 0 }, white = 0 }))
_, state = stateTo(rgbw.bindingId)
T.eq("and black with its white off", state.rgb, { 0, 0, 0 })
local before = #proxied
lights:changed("switch:0", { output = true })
T.eq("another component tells no light", #proxied, before)

T.section("ENTITY_COMMAND")
local function setOn(binding, body)
  calls = {}
  RFP[binding.bindingId](binding.bindingId, "ENTITY_COMMAND", { body = SerializeSafe(body) })
  return calls
end
local sent = setOn(dimmer, { on = true, brightness = 49.6, seconds = 2 })
T.eq("a dimmer level goes as Light.Set", sent[1].method, "Light.Set")
T.eq("in whole percent, over its time", sent[1].params, { id = 0, on = true, brightness = 50, transition_duration = 2 })
sent = setOn(dimmer, { on = true, brightness = 0.2 })
T.eq(
  "never below 1 when on, and a 0 fade when there is no time, not the Shelly's own",
  sent[1].params,
  { id = 0, on = true, brightness = 1, transition_duration = 0 }
)
sent = setOn(dimmer, { on = false, brightness = 50 })
T.eq("an off keeps the level", sent[1].params, { id = 0, on = false, transition_duration = 0 })
sent = setOn(rgbw, { on = true, rgb = { 10, 20, 30 } })
T.eq("an RGBW color goes with its white off", sent[1].method .. " " .. tostring(sent[1].params.white), "RGBW.Set 0")
T.eq("the color as sent", sent[1].params.rgb, { 10, 20, 30 })
sent = setOn(strip, { on = true, ct = 9000, brightness = 70 })
T.eq("a white on the strip goes to its white part", sent[1].method, "CCT.Set")
T.eq("clamped to its range", sent[1].params.ct, 6000)
T.eq("the color part is already off, so only one call", #sent, 1)
lights:changed("cct:0", lightStatus(0, { output = true, ct = 6000, brightness = 70 }))
lights:changed("rgb:0", lightStatus(0, { output = false, rgb = { 255, 0, 0 }, brightness = 10 }))
sent = setOn(strip, { on = true, rgb = { 0, 255, 0 } })
T.eq("a color alone keeps the level the white showed", sent[1].params.brightness, 70)
T.eq("a color goes to the color part", sent[1].method, "RGB.Set")
T.eq(
  "and turns the white part off",
  sent[2] and (sent[2].method .. " " .. tostring(sent[2].params.on)),
  "CCT.Set false"
)
lights:changed("rgb:0", lightStatus(0, { output = true, rgb = { 0, 255, 0 } }))
lights:changed("cct:0", lightStatus(0, { output = false, ct = 6000 }))
sent = setOn(strip, { on = true, brightness = 30 })
T.eq("a level alone goes to the part lit", sent[1].method, "RGB.Set")
sent = setOn(strip, { on = false })
T.eq("an off turns off the part lit", sent[1].method .. " " .. tostring(sent[1].params.on), "RGB.Set false")
sent = setOn(dimmer, { brightness = 50 })
T.eq("a SET without on or off sends nothing", #sent, 0)

T.section("a level while a color fades")
local now = 1796671117557
ShimSetClock(function()
  return now
end)
setOn(strip, { on = true, rgb = { 255, 0, 0 }, seconds = 4 })
now = now + 10
sent = setOn(strip, { on = true, brightness = 40, seconds = 0.5 })
T.eq("names the color again", sent[1].params.rgb, { 255, 0, 0 })
now = now + 6000
sent = setOn(strip, { on = true, brightness = 50 })
T.eq("but not once that fade has ended", sent[1].params.rgb, nil)
setOn(strip, { on = true, ct = 4000, seconds = 0.5 })
now = now + 20
sent = setOn(strip, { on = true, brightness = 100, seconds = 0.5 })
T.eq("a white too", { sent[1].method, sent[1].params.ct }, { "CCT.Set", 4000 })
setOn(rgbw, { on = true, rgb = { 0, 0, 255 }, seconds = 0.5 })
sent = setOn(rgbw, { on = true, brightness = 100 })
T.eq("and on a light of one component", { sent[1].params.rgb, sent[1].params.white }, { { 0, 0, 255 }, 0 })
setOn(rgbw, { on = true, rgb = { 0, 255, 0 }, seconds = 2 })
sent = setOn(rgbw, { on = false })
T.eq("an off names no color", sent[1].params.rgb, nil)
setOn(rgbw, { on = true, rgb = { 0, 0, 255 }, seconds = 0.5 })
now = now + 1000
setOn(rgbw, { on = true, brightness = 80 })
now = now + 1000
sent = setOn(rgbw, { on = true, brightness = 90 })
T.eq("a level alone doesn't keep the color going", sent[1].params.rgb, nil)
refuse = true
setOn(rgbw, { on = true, rgb = { 255, 0, 255 }, seconds = 2 })
refuse = false
sent = setOn(rgbw, { on = true, brightness = 50 })
T.eq("nor does a color the Shelly refused", sent[1].params.rgb, nil)
ShimSetClock(nil)

T.section("refused and offline")
refuse = true
proxied = {}
setOn(dimmer, { on = true })
T.eq("a refused call tells the light where it still is", lastTo(dimmer.bindingId).command, "UPDATE_STATE")
refuse = false
isConnected = false
proxied = {}
sent = setOn(dimmer, { on = true })
T.eq("nothing is sent while the device is away", #sent, 0)
T.eq("and the light is told it can't be reached", lastTo(dimmer.bindingId).command, "UPDATE_DISCONNECT")
RFP[dimmer.bindingId](dimmer.bindingId, "REFRESH_STATE", {})
T.eq("a REFRESH while away says so too", lastTo(dimmer.bindingId).command, "UPDATE_DISCONNECT")
isConnected = true
RFP[dimmer.bindingId](dimmer.bindingId, "REFRESH_STATE", {})
T.eq("and is answered with the state once back", lastTo(dimmer.bindingId).command, "UPDATE_STATE")
proxied = {}
lights:lost()
T.eq("a lost connection tells every light", #proxied, 3)

T.section("Shelly Lights needed")
local needs = lights:needs("Kitchen")
T.eq("one per light", #needs, 3)
T.eq("the Shelly Light file, on its connection", { needs[1].file, needs[1].consumer, needs[1].class }, {
  "shelly_light.c4z",
  5002,
  "SHELLY_LIGHT",
})
T.eq("named after this driver and the light", needs[1].name, "Kitchen Light 1")
T.eq("by the light's key", needs[1].key, "light:0")
T.eq("the signature names each light", lights:signature(), "light:0,rgbcct:0,rgbw:0")

T.section("a profile change")
proxied = {}
local gone = lights:sync({ ["light:0"] = { id = 0 }, ["light:1"] = { id = 1 } }, {
  ["light:0"] = lightStatus(0),
  ["light:1"] = lightStatus(1),
})
T.eq("the lights that went are named for the setup", gone, { "rgbcct:0", "rgbw:0" })
T.eq("a light the device lost loses its connection", bindings:getDynamicBinding("light", "rgbcct:0"), nil)
T.eq("and its Shelly Light is told", lastTo(strip.bindingId).command, "UPDATE_DISCONNECT")
T.eq("the signature follows", lights:signature(), "light:0,light:1")
T.eq("a Shelly Light for each light now", #lights:needs("Porch"), 2)
T.eq(
  "a sync that loses none names none",
  lights:sync({ ["light:0"] = { id = 0 }, ["light:1"] = { id = 1 } }, {
    ["light:0"] = lightStatus(0),
    ["light:1"] = lightStatus(1),
  }),
  nil
)
local lone = Lights:new(function()
  return deferred.new():resolve({ methods = {} })
end)
lone:sync({ ["light:0"] = { id = 0 } }, { ["light:0"] = lightStatus(0) })
T.eq("one light alone is named as the driver", lone:needs("Porch")[1].name, "Porch")

T.section("calibration")
local asked, listed = {}, { "Light.Set", "Light.Calibrate" }
local dimmers = Lights:new(function(method, params)
  asked[#asked + 1] = { method = method, params = params }
  if method == "Shelly.ListMethods" then
    return deferred.new():resolve({ methods = listed })
  end
  return deferred.new():resolve(nil)
end)
local function methodsAsked()
  local n = 0
  for _, c in ipairs(asked) do
    n = n + (c.method == "Shelly.ListMethods" and 1 or 0)
  end
  return n
end
proxied = {}
dimmers:sync({ ["light:0"] = { id = 0 } }, { ["light:0"] = lightStatus(0) })
local dimBinding = bindings:getDynamicBinding("light", "light:0")
local info = stateTo(dimBinding.bindingId)
T.eq("a dimmer listing Light.Calibrate calibrates", info.calibrates, true)
T.eq("and is calibrated without the flag", info.calibrated, true)
T.eq("the methods are asked once", methodsAsked(), 1)
dimmers:sync({ ["light:0"] = { id = 0 } }, { ["light:0"] = lightStatus(0) })
T.eq("not again at the next sync", methodsAsked(), 1)
dimmers:changed("light:0", lightStatus(0, { flags = { "uncalibrated" } }))
info = stateTo(dimBinding.bindingId)
T.eq("the uncalibrated flag shows it not calibrated", info.calibrated, false)
dimmers:changed("light:0", lightStatus(0, { source = "calibration", calibration = { progress = 40 } }))
info = stateTo(dimBinding.bindingId)
T.eq("calibrating while the device reports progress", { info.calibrated, info.calibrating }, { false, true })
dimmers:changed("light:0", lightStatus(0, { source = "calibration" }))
info = stateTo(dimBinding.bindingId)
T.eq("a light last set by calibration is not calibrating", { info.calibrated, info.calibrating }, { true, false })
asked = {}
RFP[dimBinding.bindingId](dimBinding.bindingId, "CALIBRATE", {})
T.eq("CALIBRATE calls Light.Calibrate for the light", asked[1], { method = "Light.Calibrate", params = { id = 0 } })

dimmers:lost()
listed = { "Light.Set" }
asked = {}
dimmers:sync({ ["light:0"] = { id = 0 } }, { ["light:0"] = lightStatus(0) })
T.eq("a lost connection asks the methods again", methodsAsked(), 1)
info = stateTo(dimBinding.bindingId)
T.eq("a dimmer without Light.Calibrate does not calibrate", info.calibrates, false)
asked = {}
RFP[dimBinding.bindingId](dimBinding.bindingId, "CALIBRATE", {})
T.eq("and CALIBRATE calls nothing", #asked, 0)
dimmers:changed("light:0", lightStatus(0, { flags = { "uncalibrated" } }))
T.eq("but an uncalibrated flag shows it can", stateTo(dimBinding.bindingId).calibrates, true)

local colors = Lights:new(function(method)
  asked[#asked + 1] = { method = method }
  return deferred.new():resolve({ methods = { "Light.Calibrate" } })
end)
asked = {}
colors:sync({ ["rgb:0"] = { id = 0 } }, { ["rgb:0"] = lightStatus(0, { rgb = { 1, 2, 3 } }) })
T.eq("a device without a dimmer is not asked", #asked, 0)
local gen1 = Lights:new(function(method)
  asked[#asked + 1] = { method = method }
  return deferred.new():reject({ code = -32601, message = "a Gen1 Shelly has no " .. method })
end)
gen1:sync({ ["light:0"] = { id = 0 } }, { ["light:0"] = lightStatus(0) })
T.eq("a device without a method list does not calibrate", stateTo(dimBinding.bindingId).calibrates, false)
gen1:sync({ ["light:0"] = { id = 0 } }, { ["light:0"] = lightStatus(0) })
T.eq("and is asked only once", #asked, 1)

T.section("calibration ends")
local reads, finished = 0, false
local watcher = Lights:new(function(method)
  if method == "Shelly.ListMethods" then
    return deferred.new():resolve({ methods = { "Light.Calibrate" } })
  elseif method == "Light.GetStatus" then
    reads = reads + 1
    local extra = finished and { source = "calibration" } or { calibration = { progress = 60 } }
    return deferred.new():resolve(lightStatus(0, extra))
  end
  return deferred.new():resolve(nil)
end)
watcher:sync({ ["light:0"] = { id = 0 } }, { ["light:0"] = lightStatus(0) })
local merged = lightStatus(0, { source = "calibration", calibration = { progress = 40 } })
watcher:changed("light:0", merged)
T.eq("calibrating", stateTo(dimBinding.bindingId).calibrating, true)
ShimFireTimers("ShellyLightCalibration0")
T.eq("the status is read again while calibrating", reads, 1)
T.eq("and still shows calibrating", stateTo(dimBinding.bindingId).calibrating, true)
finished = true
merged.output = false
watcher:changed("light:0", merged)
T.eq(
  "a merged report that keeps the old progress still shows calibrating",
  stateTo(dimBinding.bindingId).calibrating,
  true
)
ShimFireTimers("ShellyLightCalibration0")
info = stateTo(dimBinding.bindingId)
T.eq("the next read ends it", { reads, info.calibrated, info.calibrating }, { 2, true, false })
ShimFireTimers("ShellyLightCalibration0")
T.eq("and stops reading", reads, 2)

finished = false
watcher:changed("light:0", lightStatus(0, { calibration = { progress = 10 } }))
watcher:lost()
ShimFireTimers("ShellyLightCalibration0")
T.eq("a lost connection stops reading", reads, 2)

T.section("method list answers")
local pending, listAsks = nil, 0
local late = Lights:new(function(method)
  if method == "Shelly.ListMethods" then
    listAsks = listAsks + 1
    pending = deferred.new()
    return pending
  end
  return deferred.new():resolve(nil)
end)
late:sync({ ["light:0"] = { id = 0 } }, { ["light:0"] = lightStatus(0) })
local first = pending
late:lost()
first:resolve({ methods = { "Light.Calibrate" } })
T.eq("an answer after a lost connection is dropped", late.methods, nil)
late:sync({ ["light:0"] = { id = 0 } }, { ["light:0"] = lightStatus(0) })
T.eq("and the list is asked again", listAsks, 2)
pending:reject({ code = -103, message = "timed out" })
T.eq("a failed ask leaves no list", late.methods, nil)
late:sync({ ["light:0"] = { id = 0 } }, { ["light:0"] = lightStatus(0) })
T.eq("so the next sync asks again", listAsks, 3)
pending:resolve({ methods = { "Light.Calibrate" } })
T.eq("and takes the answer", late.methods["Light.Calibrate"], true)

T.section("buttons detached from their lights")
do
  local persist = require("lib.persist")
  local dimmer = Lights:new(function(method, params)
    calls[#calls + 1] = { method = method, params = params }
    if refuse then
      return deferred.new():reject({ code = -103, message = "refused" })
    end
    return deferred.new():resolve(nil)
  end)
  local function synced(modes)
    local config, status = {}, {}
    for key, mode in pairs(modes) do
      config[key] = { id = tonumber(key:match("%d+$")), in_mode = mode }
      status[key] = { output = false, brightness = 50 }
    end
    dimmer:sync(config, status)
  end
  refuse = false
  synced({ ["light:0"] = "dim", ["light:1"] = "detached" })
  T.eq("a light its buttons dim is attached", dimmer:attached(), { { key = "light:0", mode = "dim" } })
  T.eq("nothing the driver detached yet", dimmer:detachedByDriver(), {})

  calls = {}
  dimmer:detach()
  T.eq("detaching sets that light's input mode", calls, {
    { method = "Light.SetConfig", params = { id = 0, config = { in_mode = "detached" } } },
  })
  S.freshPersist()
  T.eq("and keeps the mode it had", persist:get("ShellyLightInputModes"), { ["light:0"] = "dim" })
  synced({ ["light:0"] = "detached", ["light:1"] = "detached" })
  T.eq("once the device says so, nothing is attached", dimmer:attached(), {})
  T.eq(
    "and only the one the driver detached can go back",
    dimmer:detachedByDriver(),
    { { key = "light:0", mode = "dim" } }
  )

  calls = {}
  dimmer:reattach()
  T.eq("reattaching puts back the mode it had", calls, {
    { method = "Light.SetConfig", params = { id = 0, config = { in_mode = "dim" } } },
  })
  T.eq("and forgets it", persist:get("ShellyLightInputModes"), nil)

  synced({ ["light:0"] = "follow" })
  persist:set("ShellyLightInputModes", { ["light:0"] = "dim" })
  T.eq("a light set again in the Shelly app isn't put back", dimmer:detachedByDriver(), {})
  persist:set("ShellyLightInputModes", nil)

  refuse = true
  calls = {}
  dimmer:detach()
  T.eq("a refused detach is tried", #calls, 1)
  T.eq("and keeps nothing", persist:get("ShellyLightInputModes"), nil)
  refuse = false

  persist:set("ShellyLightInputModes", { ["light:0"] = "dim" })
  synced({ ["light:0"] = "follow" })
  T.eq(
    "a mode kept for a light set to another mode is forgotten at the next sync",
    persist:get("ShellyLightInputModes"),
    nil
  )
  synced({ ["light:0"] = "detached" })
  persist:set("ShellyLightInputModes", { ["light:0"] = "dim" })
  dimmer:forget()
  T.eq("forgetting the modes leaves nothing to reattach", dimmer:detachedByDriver(), {})

  dimmer:sync(
    { ["rgb:0"] = { id = 0, in_mode = "dim" }, ["cct:0"] = { id = 0, in_mode = "dim" } },
    { ["rgb:0"] = { output = false }, ["cct:0"] = { output = false } }
  )
  calls = {}
  dimmer:detach()
  T.eq("a light joined from color and white detaches both parts", calls, {
    { method = "CCT.SetConfig", params = { id = 0, config = { in_mode = "detached" } } },
    { method = "RGB.SetConfig", params = { id = 0, config = { in_mode = "detached" } } },
  })
  persist:set("ShellyLightInputModes", nil)

  synced({ ["rgbw:0"] = "detached" })
  T.eq("a light with no buttons of its own has nothing to detach", dimmer:attached(), {})
  dimmer:sync({ ["light:0"] = { id = 0 } }, { ["light:0"] = { output = false } })
  T.eq("nor one whose config has no input mode, as on a Gen1", dimmer:attached(), {})
end

-- Lights that answer as real ones do: a call that leaves the level out stops a level fade where it is, a call that
-- names it runs it on over that call's time, and a status during a fade says where it ends in `transition`.
T.section("a white picked while a level fades")
local clock = 1796671200000
ShimSetClock(function()
  return clock
end)
local lamps = {}
local function lampNew(key, kind, level, on)
  lamps[key] = {
    kind = kind,
    id = tonumber(key:match(":(%d+)$")),
    from = level,
    to = level,
    starts = clock,
    ends = clock,
    on = on,
  }
  return lamps[key]
end
local function lampLevel(lamp)
  if clock >= lamp.ends then
    return lamp.to
  end
  local to = lamp.on and lamp.to or 0
  return math.floor(lamp.from + (to - lamp.from) * (clock - lamp.starts) / (lamp.ends - lamp.starts) + 0.5)
end
-- A lamp's status now, as a Shelly gives it: part way through a fade it shows where it is and names its end, so one
-- fading to off is still on until it gets there.
local function lampStatus(lamp)
  local running = clock < lamp.ends
  local status =
    lightStatus(lamp.id, { output = lamp.on or running, brightness = lampLevel(lamp), ct = lamp.ct, rgb = lamp.rgb })
  if running then
    status.transition = { target = { output = lamp.on, brightness = lamp.on and lamp.to or 0 } }
  end
  return status
end
local KINDS = { ["Light.Set"] = "light", ["RGB.Set"] = "rgb", ["RGBW.Set"] = "rgbw", ["CCT.Set"] = "cct" }
local asked = {}
local refuseFade = false
local statusHeld
local fades
fades = Lights:new(function(method, params)
  asked[#asked + 1] = { method = method, params = params }
  if refuseFade then
    return deferred.new():reject({ code = -103, message = "refused" })
  end
  local key = KINDS[method] .. ":" .. params.id
  local lamp = lamps[key]
  local level = lampLevel(lamp)
  local lit = lamp.on or clock < lamp.ends
  lamp.on = params.on
  lamp.from, lamp.starts = level, clock
  lamp.ends = (lit or params.on) and clock + (params.transition_duration or 0) * 1000 or clock
  if params.on then
    -- An off keeps the level the light was set to, for its next on.
    lamp.to = params.brightness or level
  end
  lamp.ct, lamp.rgb = params.ct or lamp.ct, params.rgb or lamp.rgb
  -- Its answer, then its status with the change, as a Shelly sends them. The status is a moment behind the answer:
  -- held, it waits as it does when a second command leaves before it is back.
  local d = deferred.new():resolve(nil)
  if statusHeld then
    statusHeld[#statusHeld + 1] = { key = key, status = lampStatus(lamp) }
  else
    fades:changed(key, lampStatus(lamp))
  end
  return d
end, function()
  return true
end)
lampNew("cct:7", "cct", 5, true).ct = 4000
lampNew("rgb:8", "rgb", 5, true).rgb = { 255, 0, 0 }
lampNew("cct:8", "cct", 100, false).ct = 4000
lampNew("rgb:9", "rgb", 5, true).rgb = { 255, 0, 0 }
lampNew("rgbw:6", "rgbw", 5, true).rgb = { 255, 0, 0 }
local fadeConfig, fadeStatus = {}, {}
for key, lamp in pairs(lamps) do
  fadeConfig[key] = { id = lamp.id, ct_range = lamp.kind == "cct" and { 2700, 6500 } or nil }
  fadeStatus[key] = lampStatus(lamp)
end
fades:sync(fadeConfig, fadeStatus)
local function fadeSet(lightKey, body)
  local binding = bindings:getDynamicBinding("light", lightKey)
  asked = {}
  RFP[binding.bindingId](binding.bindingId, "ENTITY_COMMAND", { body = SerializeSafe(body) })
  return asked
end
-- Where a lamp is once every fade has run, as its status then says.
local function settledAt(key)
  clock = clock + 10000
  fades:changed(key, lampStatus(lamps[key]))
  return { lampLevel(lamps[key]), lamps[key].ct }
end
fadeSet("cct:7", { on = true, brightness = 60, seconds = 2 })
clock = clock + 100
asked = fadeSet("cct:7", { on = true, ct = 3000, seconds = 0.5 })
T.eq("the white's call names the level still fading", asked[1].params.brightness, 60)
T.eq("so the lamp ends at the level and the white asked", settledAt("cct:7"), { 60, 3000 })
fadeSet("cct:7", { on = true, brightness = 20, seconds = 2 })
clock = clock + 10
fadeSet("cct:7", { on = true, ct = 4500 })
T.eq("on the way down too", settledAt("cct:7"), { 20, 4500 })
asked = fadeSet("cct:7", { on = true, ct = 5000 })
T.eq("a white names no level once that fade has ended", asked[1].params.brightness, nil)
fadeSet("cct:7", { on = true, brightness = 80, seconds = 4 })
fadeSet("cct:7", { on = false })
asked = fadeSet("cct:7", { on = true })
T.eq("nor after an off, which ends the fade", asked[1].params.brightness, nil)
fadeSet("cct:7", { on = true, brightness = 70, seconds = 4 })
clock = clock + 10
asked = fadeSet("cct:7", { on = true, brightness = 30, seconds = 1 })
T.eq("a newer level is the one sent", asked[1].params.brightness, 30)
clock = clock + 10
asked = fadeSet("cct:7", { on = true, ct = 2700, seconds = 1 })
T.eq("and the one a white then names", asked[1].params.brightness, 30)
settledAt("cct:7")

T.section("a value named again runs over the later call's time")
fadeSet("cct:7", { on = true, brightness = 60, seconds = 0.5 })
clock = clock + 100
fadeSet("cct:7", { on = true, ct = 3200, seconds = 5 })
clock = clock + 1900
asked = fadeSet("cct:7", { on = true, ct = 3400, seconds = 1 })
T.eq("so a second white, past the level's own time, still names it", asked[1].params.brightness, 60)
T.eq("and the lamp gets there", settledAt("cct:7"), { 60, 3400 })
fadeSet("rgb:9", { on = true, rgb = { 0, 255, 0 }, seconds = 0.5 })
clock = clock + 100
fadeSet("rgb:9", { on = true, brightness = 40, seconds = 5 })
clock = clock + 1900
asked = fadeSet("rgb:9", { on = true, brightness = 50, seconds = 1 })
T.eq("a color named again is kept the same way", asked[1].params.rgb, { 0, 255, 0 })
settledAt("rgb:9")

T.section("a level named again on a color light")
fadeSet("rgb:9", { on = true, brightness = 60, seconds = 2 })
clock = clock + 100
asked = fadeSet("rgb:9", { on = true, rgb = { 0, 0, 255 }, seconds = 0.5 })
T.eq("a color's call names the level still fading", { asked[1].method, asked[1].params.brightness }, { "RGB.Set", 60 })
T.eq("so the light ends there", settledAt("rgb:9")[1], 60)
fadeSet("rgbw:6", { on = true, brightness = 60, seconds = 2 })
clock = clock + 100
asked = fadeSet("rgbw:6", { on = true, rgb = { 0, 0, 255 }, seconds = 0.5 })
T.eq(
  "and on an RGBW light, with its white off",
  { asked[1].method, asked[1].params.brightness, asked[1].params.white },
  { "RGBW.Set", 60, 0 }
)
T.eq("which ends there too", settledAt("rgbw:6")[1], 60)

T.section("a change from elsewhere ends what is kept")
fadeSet("cct:7", { on = true, brightness = 60, seconds = 5 })
clock = clock + 1000
fades:changed("cct:7", lampStatus(lamps["cct:7"]))
asked = fadeSet("cct:7", { on = true, ct = 3000, seconds = 5 })
T.eq("the light's own status part way through a fade keeps the level", asked[1].params.brightness, 60)
clock = clock + 1000
-- The Shelly app or a wall button sets 20: the fade ends and the status rests there.
lamps["cct:7"].from, lamps["cct:7"].to, lamps["cct:7"].ends = 20, 20, clock
fades:changed("cct:7", lampStatus(lamps["cct:7"]))
clock = clock + 1000
asked = fadeSet("cct:7", { on = true, ct = 3500 })
T.eq("a white after another hand's level leaves that level alone", asked[1].params.brightness, nil)
T.eq("so the lamp stays where that hand put it", settledAt("cct:7"), { 20, 3500 })
fadeSet("cct:7", { on = true, brightness = 60, seconds = 5 })
clock = clock + 1000
-- Another hand fades it to 30 over its own time: the status names 30 as where it now ends.
lamps["cct:7"].from, lamps["cct:7"].to = lampLevel(lamps["cct:7"]), 30
lamps["cct:7"].starts, lamps["cct:7"].ends = clock, clock + 3000
fades:changed("cct:7", lampStatus(lamps["cct:7"]))
asked = fadeSet("cct:7", { on = true, ct = 3600 })
T.eq("nor does one after another hand's fade", asked[1].params.brightness, nil)
settledAt("cct:7")
-- A status that shows the lamp as it was before the SET reached it says nothing about another hand.
local stale = lampStatus(lamps["cct:7"])
local quiet = fades.call
fades.call = function(method, params)
  asked[#asked + 1] = { method = method, params = params }
  return deferred.new():resolve(nil)
end
fadeSet("cct:7", { on = true, brightness = 90, seconds = 5 })
fades:changed("cct:7", stale)
asked = fadeSet("cct:7", { on = true, ct = 3700, seconds = 5 })
T.eq("a status from before the level reached the Shelly keeps it", asked[1].params.brightness, 90)
fades.call = quiet
fadeSet("cct:7", { on = true, brightness = 90 })
settledAt("cct:7")

T.section("a lost connection or a refusal ends what is kept")
fadeSet("cct:7", { on = true, brightness = 40, seconds = 5 })
fades:lost()
fades:sync(fadeConfig, { ["cct:7"] = lampStatus(lamps["cct:7"]) })
asked = fadeSet("cct:7", { on = true, ct = 3000 })
T.eq("a white after the Shelly was lost names no level", asked[1].params.brightness, nil)
settledAt("cct:7")
refuseFade = true
fadeSet("cct:7", { on = true, brightness = 75, seconds = 5 })
refuseFade = false
asked = fadeSet("cct:7", { on = true, ct = 3100 })
T.eq("nor one after a level the Shelly refused", asked[1].params.brightness, nil)

T.section("the level of a light with a color part and a white part")
-- The color part is lit at 5 and fading to 60 when a white is picked.
fades:sync(fadeConfig, { ["rgb:8"] = lampStatus(lamps["rgb:8"]), ["cct:8"] = lampStatus(lamps["cct:8"]) })
fadeSet("rgbcct:8", { on = true, rgb = { 255, 0, 0 }, brightness = 60, seconds = 5 })
clock = clock + 100
asked = fadeSet("rgbcct:8", { on = true, ct = 3000, seconds = 1 })
T.eq("a white takes the level the color part was fading to, not where it is", {
  asked[1].method,
  asked[1].params.brightness,
}, { "CCT.Set", 60 })
T.eq("and the color part goes dark", { asked[2].method, asked[2].params.on }, { "RGB.Set", false })
clock = clock + 100
asked = fadeSet("rgbcct:8", { on = true, rgb = { 0, 255, 0 }, seconds = 1 })
T.eq("a color back takes it on the same way", { asked[1].method, asked[1].params.brightness }, { "RGB.Set", 60 })
clock = clock + 10000
fades:changed("rgb:8", lampStatus(lamps["rgb:8"]))
fades:changed("cct:8", lampStatus(lamps["cct:8"]))
-- The part going dark keeps no level: once the lit part's own has ended, a switch back takes the level shown.
fadeSet("rgbcct:8", { on = true, brightness = 70, seconds = 5 })
clock = clock + 100
fadeSet("rgbcct:8", { on = true, ct = 3000, brightness = 30 })
clock = clock + 2000
fades:changed("rgb:8", lampStatus(lamps["rgb:8"]))
fades:changed("cct:8", lampStatus(lamps["cct:8"]))
asked = fadeSet("rgbcct:8", { on = true, rgb = { 0, 0, 255 } })
T.eq("a part that went dark brings no old level back", asked[1].params.brightness, 30)
clock = clock + 10000
fades:changed("rgb:8", lampStatus(lamps["rgb:8"]))
fades:changed("cct:8", lampStatus(lamps["cct:8"]))
-- Off, then on to 60 on the white part, and a white before the Shelly's status says the part is lit.
fadeSet("rgbcct:8", { on = false })
clock = clock + 10000
fades:changed("rgb:8", lampStatus(lamps["rgb:8"]))
fades:changed("cct:8", lampStatus(lamps["cct:8"]))
local held = fades.call
fades.call = function(method, params)
  asked[#asked + 1] = { method = method, params = params }
  return deferred.new():resolve(nil)
end
fadeSet("rgbcct:8", { on = true, ct = 3000, brightness = 60, seconds = 2 })
asked = fadeSet("rgbcct:8", { on = true, ct = 3500 })
T.eq("a white right after an on keeps the on's level, not the dark part's", asked[1].params.brightness, 60)
fades.call = held
fadeSet("rgbcct:8", { on = true, ct = 3000, brightness = 65, seconds = 5 })
clock = clock + 100
fadeSet("rgbcct:8", { on = false })
clock = clock + 100
asked = fadeSet("rgbcct:8", { on = true })
T.check("an off ends the lit part's fade too", asked[1].params.brightness ~= 65, asked[1].params.brightness)

T.section("a white picked while the white part still fades out")
local function bothReport()
  fades:changed("rgb:8", lampStatus(lamps["rgb:8"]))
  fades:changed("cct:8", lampStatus(lamps["cct:8"]))
end
fadeSet("rgbcct:8", { on = true, ct = 4000, brightness = 80 })
clock = clock + 10000
bothReport()
fadeSet("rgbcct:8", { on = true, rgb = { 0, 0, 255 }, brightness = 80, seconds = 5 })
clock = clock + 1000
bothReport()
fadeSet("rgbcct:8", { on = true, brightness = 20 })
clock = clock + 2500
bothReport()
T.eq("the white part is still on, on its way to off", fades.items["rgbcct:8"].status["cct:8"].output, true)
asked = fadeSet("rgbcct:8", { on = true, ct = 3000 })
T.eq("takes the level the light shows, not the white part's old one", {
  asked[1].method,
  asked[1].params.brightness,
}, { "CCT.Set", 20 })
clock = clock + 10000
bothReport()
-- Off over a while, and a color on the way there.
fadeSet("rgbcct:8", { on = false, seconds = 5 })
clock = clock + 2500
bothReport()
asked = fadeSet("rgbcct:8", { on = true, rgb = { 0, 255, 0 } })
T.eq("while a light on its way to off has no level to take", asked[1].params.brightness, nil)
clock = clock + 10000
bothReport()

T.section("an on and a color sent before the Shelly's status is back")
-- Each status the Shelly sent while held, in the order it sent them.
local function statusesArrive()
  local held = statusHeld or {}
  statusHeld = nil
  for _, each in ipairs(held) do
    fades:changed(each.key, each.status)
  end
end
local function partsLit()
  return { lamps["rgb:8"].on, lamps["cct:8"].on }
end
-- Dark, with the color part the one last lit.
fadeSet("rgbcct:8", { on = true, rgb = { 255, 216, 148 }, brightness = 40 })
fadeSet("rgbcct:8", { on = false })
clock = clock + 10000
fades:changed("rgb:8", lampStatus(lamps["rgb:8"]))
fades:changed("cct:8", lampStatus(lamps["cct:8"]))
T.eq("dark", partsLit(), { false, false })
statusHeld = {}
asked = fadeSet("rgbcct:8", { on = true, brightness = 60 })
T.eq("an on lights the part last lit", { #asked, asked[1].method, asked[1].params.on }, { 1, "RGB.Set", true })
asked = fadeSet("rgbcct:8", { on = true, ct = 3000 })
T.eq("a white right behind it lights the white part", { asked[1].method, asked[1].params.on }, { "CCT.Set", true })
T.eq("at the on's level", asked[1].params.brightness, 60)
T.eq(
  "and turns off the color part the on just lit",
  { #asked, asked[2] and asked[2].method, asked[2] and asked[2].params.on },
  { 2, "RGB.Set", false }
)
asked = fadeSet("rgbcct:8", { on = true, ct = 3200 })
T.eq("a part just turned off isn't turned off again", #asked, 1)
statusesArrive()
T.eq("so only the white part is lit", partsLit(), { false, true })
clock = clock + 10000
asked = fadeSet("rgbcct:8", { on = true, ct = 3400 })
T.eq("and a part that is off, and wasn't just lit, is sent no off", #asked, 1)
-- The mirror: dark with the white part last lit, an on, then a color right behind it.
fadeSet("rgbcct:8", { on = false })
clock = clock + 10000
fades:changed("cct:8", lampStatus(lamps["cct:8"]))
statusHeld = {}
asked = fadeSet("rgbcct:8", { on = true, brightness = 45 })
T.eq("an on lights the white part when it was last", { #asked, asked[1].method, asked[1].params.on }, {
  1,
  "CCT.Set",
  true,
})
asked = fadeSet("rgbcct:8", { on = true, rgb = { 0, 0, 255 } })
T.eq("a color right behind it lights the color part at the on's level", {
  asked[1].method,
  asked[1].params.on,
  asked[1].params.brightness,
}, { "RGB.Set", true, 45 })
T.eq(
  "and turns off the white part the on just lit",
  { #asked, asked[2] and asked[2].method, asked[2] and asked[2].params.on },
  { 2, "CCT.Set", false }
)
statusesArrive()
T.eq("so only the color part is lit", partsLit(), { true, false })
-- Another hand turns the color part off and lights the white at the Shelly: its status is what counts again.
clock = clock + 100
lamps["rgb:8"].on, lamps["cct:8"].on = false, true
fades:changed("rgb:8", lampStatus(lamps["rgb:8"]))
fades:changed("cct:8", lampStatus(lamps["cct:8"]))
asked = fadeSet("rgbcct:8", { on = true, rgb = { 0, 255, 0 } })
T.eq("a part another hand lit since is turned off too", { #asked, asked[2] and asked[2].method }, { 2, "CCT.Set" })
-- Lit in color; a status from before a white was picked arrives after it, as a power report does.
clock = clock + 10000
bothReport()
fadeSet("rgbcct:8", { on = true, rgb = { 0, 0, 255 }, brightness = 80 })
clock = clock + 10000
bothReport()
local earlier = lampStatus(lamps["rgb:8"])
statusHeld = {}
fadeSet("rgbcct:8", { on = true, ct = 3000 })
fades:changed("rgb:8", earlier)
local _, shown = stateTo(bindings:getDynamicBinding("light", "rgbcct:8").bindingId)
T.eq("is told as the Shelly gave it", { shown.ct, shown.rgb }, { nil, { 0, 0, 255 } })
asked = fadeSet("rgbcct:8", { on = true, brightness = 30 })
T.eq("but a level right after the white still goes to the white part", {
  #asked,
  asked[1].method,
  asked[1].params.on,
  asked[1].params.brightness,
}, { 1, "CCT.Set", true, 30 })
statusesArrive()
T.eq("which is the only one lit", partsLit(), { false, true })
-- Another hand lights the color part, which the next level follows.
clock = clock + 100
lamps["rgb:8"].on, lamps["cct:8"].on = true, false
bothReport()
asked = fadeSet("rgbcct:8", { on = true, brightness = 40 })
T.eq("a part another hand lit is the one a level then goes to", { #asked, asked[1].method }, { 1, "RGB.Set" })
-- A status that never comes back: once it has had its time, the last status is what counts.
clock = clock + 10000
fades:changed("rgb:8", lampStatus(lamps["rgb:8"]))
fades:changed("cct:8", lampStatus(lamps["cct:8"]))
fadeSet("rgbcct:8", { on = false })
clock = clock + 10000
fades:changed("rgb:8", lampStatus(lamps["rgb:8"]))
statusHeld = {}
fadeSet("rgbcct:8", { on = true, brightness = 50 })
statusHeld = nil
clock = clock + 10000
asked = fadeSet("rgbcct:8", { on = true, ct = 3000 })
T.eq("an on whose status never came stops counting after its time", #asked, 1)

T.section("a command that changes nothing, which the Shelly reports nothing for")
-- Another hand, as the Shelly app, turns a part on or off.
local function otherHand(key, on)
  lamps[key].on = on
  fades:changed(key, lampStatus(lamps[key]))
end
local answered = fades.call
fades.call = function(method, params)
  asked[#asked + 1] = { method = method, params = params }
  return deferred.new():resolve(nil)
end
-- Finds the light lit in white, or dark after it, as when the Shelly connects, then sends it what it already has.
local function sendAgain(body)
  clock = clock + 20000
  lamps["rgb:8"].on, lamps["cct:8"].on = false, true
  fades:lost()
  fades:sync(fadeConfig, { ["rgb:8"] = lampStatus(lamps["rgb:8"]), ["cct:8"] = lampStatus(lamps["cct:8"]) })
  otherHand("cct:8", body.on)
  fadeSet("rgbcct:8", body)
  clock = clock + 900
end
for _, case in ipairs({
  { name = "an off", body = { on = false, seconds = 10 } },
  { name = "the white it shows", body = { on = true, ct = 3000, brightness = 50, seconds = 10 } },
}) do
  local function colorLit()
    sendAgain(case.body)
    if case.body.on then
      otherHand("cct:8", false)
    end
    otherHand("rgb:8", true)
  end
  colorLit()
  asked = fadeSet("rgbcct:8", { on = true, brightness = 30 })
  T.eq("after " .. case.name .. ", a level goes to the color another hand lit", { #asked, asked[1].method }, {
    1,
    "RGB.Set",
  })
  colorLit()
  clock = clock + 20000
  asked = fadeSet("rgbcct:8", { on = true, brightness = 30 })
  T.eq("also much later", { #asked, asked[1].method }, { 1, "RGB.Set" })
  colorLit()
  clock = clock + 20000
  otherHand("rgb:8", false)
  asked = fadeSet("rgbcct:8", { on = true })
  T.eq("and once that hand turned it off, an on lights the color", { #asked, asked[1].method }, { 1, "RGB.Set" })
end
sendAgain({ on = false, seconds = 10 })
otherHand("cct:8", true)
asked = fadeSet("rgbcct:8", { on = true, rgb = { 0, 255, 0 } })
T.eq(
  "a color turns off the white another hand lit after an off",
  { #asked, asked[2] and asked[2].method, asked[2] and asked[2].params.on },
  { 2, "CCT.Set", false }
)
fades.call = answered
ShimSetClock(nil)

T.section("which part of a joined light was last lit, over a restart")
do
  local persist = require("lib.persist")
  local sentTo = {}
  local function build()
    return Lights:new(function(method, params)
      sentTo[#sentTo + 1] = { method = method, params = params }
      return deferred.new():resolve(nil)
    end)
  end
  local stripConfig = { ["rgb:3"] = { id = 3 }, ["cct:3"] = { id = 3, ct_range = { 2700, 6500 } } }
  local function stripStatus(colorOn, whiteOn)
    return {
      ["rgb:3"] = lightStatus(3, { output = colorOn, rgb = { 0, 0, 255 }, brightness = 60 }),
      ["cct:3"] = lightStatus(3, { output = whiteOn, ct = 4000, brightness = 60 }),
    }
  end
  local binding
  local function told()
    local _, at = stateTo(binding.bindingId)
    return at
  end
  local function on()
    sentTo = {}
    RFP[binding.bindingId](binding.bindingId, "ENTITY_COMMAND", { body = SerializeSafe({ on = true }) })
    return sentTo[1].method
  end

  local strips = build()
  strips:sync(stripConfig, stripStatus(true, false))
  binding = bindings:getDynamicBinding("light", "rgbcct:3")
  strips:changed("rgb:3", stripStatus(false, false)["rgb:3"])
  T.eq("off, it keeps the color it was lit in", { told().on, told().rgb, told().ct }, { false, { 0, 0, 255 }, nil })

  --- The driver starts again and reads the light, dark or lit.
  local function restart(status)
    S.freshPersist()
    strips = build()
    strips:restore()
    strips:sync(stripConfig, status)
  end
  restart(stripStatus(false, false))
  T.eq("and after a restart too", { told().on, told().rgb, told().ct }, { false, { 0, 0, 255 }, nil })
  T.eq("so an on that names no color lights that part", on(), "RGB.Set")

  local writes = 0
  local set = persist.set
  function persist:set(...)
    writes = writes + 1
    return set(self, ...)
  end
  for _ = 1, 3 do
    strips:changed("rgb:3", stripStatus(true, false)["rgb:3"])
  end
  T.eq("a report that changes nothing of it saves nothing", writes, 0)
  persist.set = set

  restart(stripStatus(false, true))
  strips:changed("cct:3", stripStatus(false, false)["cct:3"])
  restart(stripStatus(false, false))
  T.eq("its white is kept the same way", { told().ct, told().rgb }, { 4000, nil })

  restart(stripStatus(true, false))
  strips:forget()
  strips:sync(stripConfig, stripStatus(false, false))
  T.eq("another Shelly starts with neither", told().ct, 4000)
  restart(stripStatus(false, false))
  T.eq("also after a restart", told().ct, 4000)

  restart(stripStatus(true, false))
  strips:sync({}, {})
  restart(stripStatus(false, false))
  binding = bindings:getDynamicBinding("light", "rgbcct:3")
  T.eq("and so does a light the Shelly no longer had", told().ct, 4000)
end

T.section("a light that is one component with color and whites")
do
  local sentTo = {}
  local function build()
    return Lights:new(function(method, params)
      sentTo[#sentTo + 1] = { method = method, params = params }
      return deferred.new():resolve(nil)
    end)
  end
  local function bulbStatus(over)
    local full = { output = true, brightness = 60, rgb = { 255, 0, 0 }, ct = 3000, mode = "rgb" }
    for k, v in pairs(over or {}) do
      full[k] = v
    end
    return lightStatus(5, full)
  end
  local bulbs = build()
  bulbs:sync({ ["rgbcct:5"] = { id = 5, ct_range = { 2500, 6000 } } }, { ["rgbcct:5"] = bulbStatus() })
  local binding = bindings:getDynamicBinding("light", "native:5")
  T.truthy("has its light connection", binding)
  T.eq("and needs a Shelly Light", #bulbs:needs("Bulb"), 1)
  local told, at = stateTo(binding.bindingId)
  T.eq("shows color and its own whites", { told.color, told.minK, told.maxK }, { true, 2500, 6000 })
  T.eq("its color while it shows one, and no white", { at.rgb, at.ct }, { { 255, 0, 0 }, nil })
  bulbs:changed("rgbcct:5", bulbStatus({ mode = "cct" }))
  _, at = stateTo(binding.bindingId)
  T.eq("its white while it shows that, and no color", { at.rgb, at.ct }, { nil, 3000 })

  local function set(body)
    sentTo = {}
    RFP[binding.bindingId](binding.bindingId, "ENTITY_COMMAND", { body = SerializeSafe(body) })
    return sentTo
  end
  local went = set({ on = true, rgb = { 0, 0, 255 }, brightness = 40, seconds = 4 })
  T.eq("a color is one call", #went, 1)
  T.eq("of the component's own", went[1], {
    method = "RGBCCT.Set",
    params = { id = 5, on = true, brightness = 40, rgb = { 0, 0, 255 }, transition_duration = 4 },
  })
  went = set({ on = true, ct = 9000, seconds = 4 })
  T.eq("a white while the color still fades names no color", went[1].params.rgb, nil)
  T.eq("and is kept to its range", went[1].params.ct, 6000)
  went = set({ on = true, brightness = 80 })
  T.eq(
    "a level then names the white again, and not the color",
    { went[1].params.ct, went[1].params.rgb },
    { 6000, nil }
  )
  went = set({ on = true, rgb = { 0, 255, 0 }, seconds = 4 })
  T.eq("a color names no white", { went[1].params.ct, went[1].params.rgb }, { nil, { 0, 255, 0 } })

  -- Another hand, as the Shelly app, picks the other one while the one Control4 picked still fades.
  ShimSetClock(function()
    return clock
  end)
  clock = clock + 10000
  set({ on = true, ct = 4000, brightness = 60, seconds = 5 })
  bulbs:changed("rgbcct:5", bulbStatus({ mode = "cct", ct = 4000 }))
  clock = clock + 1500
  bulbs:changed("rgbcct:5", bulbStatus({ mode = "rgb", ct = 4000, rgb = { 0, 0, 255 } }))
  clock = clock + 1500
  went = set({ on = true, brightness = 30 })
  T.eq("a level leaves a color another hand picked after a white", { went[1].params.ct, went[1].params.brightness }, {
    nil,
    30,
  })
  clock = clock + 10000
  set({ on = true, rgb = { 255, 0, 0 }, seconds = 5 })
  bulbs:changed("rgbcct:5", bulbStatus({ mode = "rgb", rgb = { 255, 0, 0 } }))
  clock = clock + 1500
  bulbs:changed("rgbcct:5", bulbStatus({ mode = "cct", ct = 4000, rgb = { 255, 0, 0 } }))
  went = set({ on = true, brightness = 40 })
  T.eq("and a white picked after a color", went[1].params.rgb, nil)
  -- Reports on their way when a white is picked, from a light in color that keeps the same white from before.
  clock = clock + 10000
  bulbs:changed("rgbcct:5", bulbStatus({ mode = "rgb", ct = 4000 }))
  set({ on = true, ct = 4000, seconds = 5 })
  bulbs:changed("rgbcct:5", bulbStatus({ mode = "rgb", ct = 4000, apower = 4 }))
  bulbs:changed("rgbcct:5", bulbStatus({ mode = "rgb", ct = 4000, apower = 5 }))
  went = set({ on = true, brightness = 50 })
  T.eq("while reports from before a white was picked don't drop it", went[1].params.ct, 4000)
  ShimSetClock(nil)

  -- As after a restart, before the device is reached.
  S.freshPersist()
  bulbs = build()
  bulbs:restore()
  bulbs:changed("rgbcct:5", bulbStatus({ mode = "cct", ct = 4500 }))
  _, at = stateTo(binding.bindingId)
  T.eq("its kept connection still takes its status", at.ct, 4500)
end

T.finish()
