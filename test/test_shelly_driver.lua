-- Tests for drivers/shelly/driver.lua's wiring: it connects to the IP Address
-- at start, reports the connection in Driver Status, and keeps the password out of the log.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local JSON = require("JSON")

-- No UDP, so a search for Shellys never reaches the network; counted to see when one runs.
local udpOpened = 0
require("shelly.discovery").openUdp = function()
  udpOpened = udpOpened + 1
  return nil
end

-- A fake WebSocket in place of the module, so the test can answer as the device.
local sockets = {}
local FakeSocket = {}
FakeSocket.__index = FakeSocket
function FakeSocket:SetEstablishedFunction(f)
  self.established = f
end
function FakeSocket:SetProcessMessageFunction(f)
  self.message = f
end
function FakeSocket:SetOfflineFunction(f)
  self.offline = f
end
function FakeSocket:SetClosedByRemoteFunction(f)
  self.closedByRemote = f
end
function FakeSocket:Start() end
function FakeSocket:Send(text)
  self.sent[#self.sent + 1] = JSON:decode(text)
end
function FakeSocket:delete(onComplete)
  self.deleted = true
  if onComplete then
    onComplete()
  end
end
function FakeSocket:reply(result)
  local last = self.sent[#self.sent]
  self.message(self, JSON:encode({ id = last.id, src = "dev", result = result }))
end
package.loaded["drivers-common-public.module.websocket"] = {
  new = function(_, url)
    local s = setmetatable({ url = url, sent = {}, buf = "" }, FakeSocket)
    sockets[#sockets + 1] = s
    return s
  end,
}
local function socket()
  return sockets[#sockets]
end

local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.10"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local updates = {}
function C4:UpdateProperty(name, value)
  Properties[name] = value
  updates[#updates + 1] = { name = name, value = value }
end

local function lastValue(name)
  for i = #updates, 1, -1 do
    if updates[i].name == name then
      return updates[i].value
    end
  end
end

-- The OSS build's updater, faked: each call is counted with the repo it names.
local updaterCalls = {}
package.loaded["lib.github-updater"] = {
  updateAll = function(_, repo, filenames, prerelease, force)
    updaterCalls[#updaterCalls + 1] = { repo = repo, filenames = filenames, prerelease = prerelease, force = force }
    return require("deferred").new():resolve({})
  end,
}

-- Left set by the last run, as a device connection whose close timer died with it.
C4:CreateNetworkConnection(6100, "192.0.2.10")
C4:CreateNetworkConnection(6199, "192.0.2.11")

local ok, err, output = T.capture(function()
  F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
end)

T.section("start")
T.truthy("loads and starts", ok, err)
T.eq("connecting at start", lastValue("Driver Status"), "Connecting")
T.eq("opened a connection to the IP Address", socket() and socket().url, "ws://192.0.2.10/rpc")
T.eq("no search at start when IP Address is set", udpOpened, 0)

T.section("connected")
do
  local s = socket()
  s.established(s)
  s:reply({ id = "shellyplus1pm-02000000c0de", mac = "02000000C0DE", gen = 2, app = "Plus1PM", ver = "1.4.4" })
  s:reply({ sys = {} })
  s:reply({ ["switch:0"] = { output = false }, wifi = { rssi = -60 } })
  T.eq("connected", lastValue("Driver Status"), "Connected")
  T.eq("Connected event fired", fired[#fired], 1)
  T.eq("signal shown", lastValue("Signal Strength"), "-60 dBm")
  s.message(s, '{"src":"dev","method":"NotifyStatus","params":{"wifi":{"rssi":-71}}}')
  T.eq("signal follows a wifi delta", lastValue("Signal Strength"), "-71 dBm")
  local before = #s.sent
  ExecuteCommand("Refresh_Device", {})
  T.eq("Refresh Device reads the settings", #s.sent == before + 1 and s.sent[#s.sent].method, "Shelly.GetConfig")
  s:reply({ sys = {} })
  T.eq("then the status", #s.sent == before + 2 and s.sent[#s.sent].method, "Shelly.GetStatus")
  s.offline(s)
  T.eq("Disconnected event fired", fired[#fired], 2)
end

T.section("password")
local secret = "s3cret-pw"
local _, _, passwordOutput = T.capture(function()
  Properties["Password"] = secret
  OnPropertyChanged("Password")
end)
output = output .. passwordOutput
T.excludes("password never logged", output, secret)
T.contains("the change is traced masked", output, "OPC.Password('****')")
T.eq("a new password reconnects", lastValue("Driver Status"), "Connecting")

T.section("no address")
T.capture(function()
  Properties["IP Address"] = ""
  OnPropertyChanged("IP Address")
end)
T.eq("asks for a device", lastValue("Driver Status"), "Not configured: pick a Shelly in Device or enter its IP Address")

T.section("spaces around a typed address")
for _, typed in ipairs({ "192.0.2.12 ", " 192.0.2.12", "\t192.0.2.12 " }) do
  T.capture(function()
    Properties["IP Address"] = typed
    OnPropertyChanged("IP Address")
  end)
  T.eq(string.format("%q connects to the address itself", typed), socket().url, "ws://192.0.2.12/rpc")
end
do
  local opened = #sockets
  T.capture(function()
    Properties["IP Address"] = "  "
    OnPropertyChanged("IP Address")
  end)
  T.eq("nothing but spaces connects to nothing", #sockets, opened)
  T.contains("and asks for a device", lastValue("Driver Status"), "Not configured")
end

T.section("destroyed")
T.capture(function()
  Properties["IP Address"] = "192.0.2.10"
  OnPropertyChanged("IP Address")
end)
local live = socket()
live.established(live)
live:reply({ id = "shellyplus1pm-02000000c0de", mac = "02000000C0DE", gen = 2, app = "Plus1PM", ver = "1.4.4" })
live:reply({ sys = {} })
live:reply({})
T.eq("connected", lastValue("Driver Status"), "Connected")
local firedBefore = #fired
OnDriverDestroyed()
T.truthy("removing or updating the driver closes the socket", live.deleted)
T.eq("which fires no Disconnected, as the Shelly lost nothing", #fired, firedBefore)
T.falsy("and stops the reconnects", Timer["ShellyReconnect"] ~= nil)

T.section("updates in the OSS build")
ExecuteCommand("Update_Drivers", {})
T.eq(
  "Update Drivers updates the suite from its repo",
  updaterCalls[1] and updaterCalls[1].repo,
  "finitelabs/control4-shelly"
)
T.eq("forced", updaterCalls[1] and updaterCalls[1].force, true)
Properties["Automatic Updates"] = "On"
ShimFireTimers("UpdateCheck")
T.eq("and with Automatic Updates on, the check runs on its own", #updaterCalls, 2)
T.eq("unforced", updaterCalls[2] and updaterCalls[2].force, nil)

T.section("each companion's connection to the Shelly shows in Composer")
for d, class in pairs({
  shelly_light = "SHELLY_LIGHT",
  shelly_shade = "SHELLY_SHADE",
  shelly_blu = "SHELLY_BLU",
  shelly_thermostat = "SHELLY_THERMOSTAT",
}) do
  local dx = assert(io.open(root .. "/drivers/" .. d .. "/driver.xml")):read("*a")
  local shown
  for conn in dx:gmatch("<connection>(.-)</connection>") do
    if
      conn:find("<classname>" .. class .. "</classname>", 1, true) and conn:find("<consumer>True</consumer>", 1, true)
    then
      shown = conn:match("<hidden>(%a+)</hidden>")
    end
  end
  T.eq(d, shown, "False")
end

T.section("programmable device actions")
do
  local commands = xml:match("<commands>(.-)</commands>") or ""
  for _, name in ipairs({
    "Refresh Device",
    "Update Firmware",
    "Restart Device",
  }) do
    T.contains(name .. " can be programmed", commands, "<name>" .. name .. "</name>")
    T.eq("and runs the action's handler", type(EC[name:gsub(" ", "_")]), "function")
  end
  local shade = assert(io.open(root .. "/drivers/shelly_shade/driver.xml")):read("*a")
  T.contains("a Shelly Shade's Calibrate too", shade:match("<commands>(.-)</commands>") or "", "<name>Calibrate</name>")
  local thermostat = assert(io.open(root .. "/drivers/shelly_thermostat/driver.xml")):read("*a")
  for _, name in ipairs({ "Start Boost", "Stop Boost" }) do
    T.contains(
      "a Shelly Thermostat's " .. name,
      thermostat:match("<commands>(.-)</commands>") or "",
      "<name>" .. name .. "</name>"
    )
  end
end

T.section("a conditional for the connection")
do
  T.contains("in programming", xml, "<name>SHELLY_CONNECTED</name>")
  for id, state in ipairs({ "true_text", "false_text" }) do
    local event = xml:match("<event>%s*<id>" .. id .. "</id>%s*<name>(.-)</name>")
    T.eq("and the event for it has the same name", event, xml:match("<" .. state .. ">(.-)</" .. state .. ">"))
  end

  T.eq(
    "Disconnected while not connected",
    TC.SHELLY_CONNECTED("SHELLY_CONNECTED", { VALUE = "Disconnected", LOGIC = "EQUAL" }),
    true
  )
  T.eq("not Connected", TC.SHELLY_CONNECTED("SHELLY_CONNECTED", { VALUE = "Connected", LOGIC = "EQUAL" }), false)
  T.eq(
    "NOT_EQUAL turns it",
    TC.SHELLY_CONNECTED("SHELLY_CONNECTED", { VALUE = "Connected", LOGIC = "NOT_EQUAL" }),
    true
  )
end

T.section("device connection addresses at init")
T.eq("frees one left set by the last run", C4:GetBindingAddress(6100), "")
T.eq("through to 6199", C4:GetBindingAddress(6199), "")

T.section("Cloud Monitoring in every driver of the suite")
for _, d in ipairs({ "shelly", "shelly_light", "shelly_shade", "shelly_blu", "shelly_thermostat" }) do
  local dx = assert(io.open(root .. "/drivers/" .. d .. "/driver.xml")):read("*a")
  local dl = assert(io.open(root .. "/drivers/" .. d .. "/driver.lua")):read("*a")
  T.contains(d .. " offers Cloud Monitoring", dx, "<name>Cloud Monitoring</name>")
  T.contains(d .. " offers a Diagnostics Snapshot", dx, "<command>DiagnosticsSnapshot</command>")
  T.contains(d .. " reports its late init", dl, "diagnostics:wrapLateInit(OnDriverLateInit)")
end

T.finish()
