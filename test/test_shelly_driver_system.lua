-- Tests for drivers/shelly/driver.lua's device-wide actions.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_system.lua

local T = require("testlib")
local freshController = require("fresh_controller")
local S = require("shelly_fixtures")

require("c4_local")

-- Tests for drivers/shelly/driver.lua's device-wide actions: the firmware offered and its event, Update Firmware
-- through the device's restart, Restart Device, Device Mode and the
-- connections rebuilt after a mode change, and Zigbee turning BLU hosting off.
do
  T.section("a 2PM Gen4 loads")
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
  local function firedCount(id)
    local n = 0
    for _, f in ipairs(fired) do
      if f == id then
        n = n + 1
      end
    end
    return n
  end
  local attribs = {}
  function C4:SetPropertyAttribs(name, attrib)
    attribs[name] = attrib
  end
  local lists = {}
  -- What Composer shows picked as a list arrives: nothing, when it comes without a value.
  local picked = {}
  function C4:UpdatePropertyList(name, value, selected)
    lists[name] = value
    picked[name] = selected
  end
  function C4:UpdateProperty(name, value)
    Properties[name] = value
  end

  local root = F.repoRoot()
  local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
  F.seedProperties(xml)
  F.answerConfig(xml)
  Properties["IP Address"] = "192.0.2.10"
  Properties["Log Level"] = "6 - Ultra"
  Properties["Log Mode"] = "Print"

  local bindings = require("lib.bindings")
  local deferred = require("deferred")
  local companions = require("lib.companions")
  local Outputs = require("shelly.outputs")
  local Shades = require("shelly.shades")

  local setups = {}
  function companions:setup(needs, options)
    setups[#setups + 1] = { needs = needs, options = options }
    return deferred
      .new()
      :resolve({ kept = 0, rebound = 0, spares = 0, added = #needs, unwanted = 0, failed = 0, missing = {} })
  end
  function C4:GetDeviceDisplayName()
    return "Garage Shelly"
  end

  local printed = {}
  local realPrint = print
  print = function(...)
    printed[#printed + 1] = table.concat({ ... }, " ")
    realPrint(...)
  end
  local function said(text)
    for _, line in ipairs(printed) do
      if line:find(text, 1, true) then
        return true
      end
    end
    return false
  end

  local ok, err = T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
    OnDriverInit()
    ShimLateInit()
  end)
  T.truthy("loads and starts", ok, err)

  local s = socket()
  local function lastSent()
    return s.sent[#s.sent]
  end
  local function fail(code, message)
    s.message(s, JSON:encode({ id = lastSent().id, src = "dev", error = { code = code, message = message } }))
  end
  local function notify(method, params)
    s.message(s, JSON:encode({ src = "dev", method = method, params = params }))
  end
  local function otaEvent(event, extra)
    local e = { component = "sys", event = event, ts = 2 }
    for k, v in pairs(extra or {}) do
      e[k] = v
    end
    notify("NotifyEvent", { ts = 2, events = { e } })
  end

  local INFO = { id = "shelly2pmg4-02000000a001", mac = "02000000A001", gen = 4, app = "S2PMG4" }
  local function info(ver, profile)
    local i = { ver = ver, profile = profile }
    for k, v in pairs(INFO) do
      i[k] = v
    end
    return i
  end
  local SWITCH_CONFIG = {
    ["switch:0"] = { id = 0 },
    ["switch:1"] = { id = 1 },
    ["input:0"] = { id = 0, type = "switch" },
    ["input:1"] = { id = 1, type = "switch" },
    sys = {},
  }
  local COVER_CONFIG = {
    ["cover:0"] = { id = 0, name = "Garage Door", slat = { enable = false } },
    ["input:0"] = { id = 0, type = "switch" },
    ["input:1"] = { id = 1, type = "switch" },
    sys = {},
  }
  local PROFILES = { profiles = { switch = { components = {} }, cover = { components = {} } } }

  --- Answer a full read: device info, config, status, then the mode list when the device has modes.
  local function connect(ver, profile, config, status)
    s = socket()
    s.established(s)
    s:reply(info(ver, profile))
    s:reply(config)
    s:reply(status)
    if profile then
      local asked
      for _, sent in ipairs(s.sent) do
        if sent.method == "Shelly.ListProfiles" then
          asked = sent
        end
      end
      T.truthy("the modes are listed after a full read", asked)
      s.message(s, JSON:encode({ id = asked and asked.id, src = "dev", result = PROFILES }))
    end
  end

  --- Run one timer, leaving the rest, so a running update's timeout fires only when a test means it to.
  local function fire(name)
    local timer = Timer[name]
    local fn = TimerFunctions[timer]
    CancelTimer(name)
    fn(timer, 0)
  end

  --- The connection drops, from a restart or not: the socket closes, and the reconnect timer runs.
  local function restarted()
    s.closedByRemote(s)
    fire("ShellyReconnect")
  end

  T.section("firmware on connecting")
  connect("1.6.0", "switch", SWITCH_CONFIG, {
    ["switch:0"] = { id = 0, output = false },
    ["switch:1"] = { id = 1, output = false },
    sys = { available_updates = { stable = { version = "1.7.0" } } },
  })
  T.eq("Firmware shows the installed version", Properties["Firmware"], "1.6.0")
  T.eq("Firmware Update shows what's offered", Properties["Firmware Update"], "1.7.0 available")
  T.eq("an offer already there at start isn't announced", firedCount(3), 0)
  notify("NotifyStatus", { sys = { uptime = 50 } })
  T.eq("nor when the device reports again", firedCount(3), 0)

  T.section("Device Specific Actions")
  T.eq(
    "lists Update Firmware while firmware is offered",
    lists["Device Specific Actions"],
    "(Select),Update Firmware,Restart Device"
  )
  T.eq("and shows", attribs["Device Specific Actions"], 0)
  T.eq("arriving with its idle item picked", picked["Device Specific Actions"], "(Select)")
  T.eq("with no Gen1 action on a Gen4", lists["Device Specific Actions"]:find("Gen1", 1, true), nil)

  T.section("a new offer")
  notify("NotifyStatus", { sys = { available_updates = { stable = { version = "1.8.0" } } } })
  T.eq("is shown", Properties["Firmware Update"], "1.8.0 available")
  T.eq("and fires Firmware Update Available", firedCount(3), 1)
  notify("NotifyStatus", { sys = { uptime = 100 } })
  T.eq("once only", firedCount(3), 1)
  notify("NotifyStatus", { sys = { available_updates = { beta = { version = "1.9.0-beta1" } } } })
  T.eq("a beta isn't news on the stable channel", firedCount(3), 1)
  T.eq("which still offers stable", Properties["Firmware Update"], "1.8.0 available")
  Properties["Firmware Channel"] = "Beta"
  OnPropertyChanged("Firmware Channel")
  T.eq("on the beta channel, the beta shows", Properties["Firmware Update"], "Beta 1.9.0-beta1 available")
  T.eq("without an event for the channel change", firedCount(3), 1)
  notify("NotifyStatus", { sys = { uptime = 120 } })
  T.eq("or at the next report", firedCount(3), 1)
  Properties["Firmware Channel"] = "Stable"
  OnPropertyChanged("Firmware Channel")

  T.section("Update Firmware")
  ExecuteCommand("Update_Firmware", {})
  T.eq("checks first", lastSent().method, "Shelly.CheckForUpdate")
  s:reply({ stable = { version = "1.8.0", build_id = "x" }, beta = { version = "1.9.0-beta1", build_id = "y" } })
  T.eq("then updates", lastSent().method, "Shelly.Update")
  T.eq("on the stable channel", lastSent().params, { stage = "stable" })
  s:reply(nil)
  T.eq("showing where it goes", Properties["Firmware Update"], "Updating to 1.8.0")
  local sentBefore = #s.sent
  ExecuteCommand("Update_Firmware", {})
  T.eq("a second Update Firmware sends nothing while one runs", #s.sent, sentBefore)
  otaEvent("ota_begin", { msg = "Waiting for data" })
  otaEvent("ota_progress", { msg = "Waiting for data", progress_percent = 42 })
  T.eq("progress shows", Properties["Firmware Update"], "Updating: 42%")
  otaEvent("ota_success", { msg = "Update applied, rebooting" })
  T.eq("then the restart", Properties["Firmware Update"], "Restarting to finish the update")
  restarted()
  printed = {}
  connect("1.8.0", "switch", SWITCH_CONFIG, { sys = { available_updates = {} } })
  T.eq("the new version shows after the restart", Properties["Firmware"], "1.8.0")
  T.eq("and nothing newer is offered", Properties["Firmware Update"], "Up to date")
  T.truthy("the update is logged as done", said("The Shelly updated to 1.8.0"))

  T.section("an update that fails")
  ExecuteCommand("Update_Firmware", {})
  s:reply({ stable = { version = "1.8.1" } })
  s:reply(nil)
  otaEvent("ota_error", { msg = "Unexpected end of data" })
  T.eq("shows the device's reason", Properties["Firmware Update"], "Update failed: Unexpected end of data")
  ExecuteCommand("Update_Firmware", {})
  T.eq("and Update Firmware can run again", lastSent().method, "Shelly.CheckForUpdate")
  s:reply({ stable = { version = "1.8.1" } })
  fail(-109, "Update already in progress")
  T.eq("a refused update says why", Properties["Firmware Update"], "Update failed: Update already in progress")

  T.section("an update on the beta channel")
  Properties["Firmware Channel"] = "Beta"
  OnPropertyChanged("Firmware Channel")
  ExecuteCommand("Update_Firmware", {})
  s:reply({ stable = { version = "1.8.1" }, beta = { version = "1.9.0-beta1" } })
  T.eq("takes the beta", lastSent().params, { stage = "beta" })
  s:reply(nil)
  restarted()
  connect("1.8.0", "switch", SWITCH_CONFIG, { sys = { uptime = 500 } })
  T.eq("a reconnect without a restart keeps waiting", Properties["Firmware Update"], "Updating to 1.9.0-beta1")
  restarted()
  printed = {}
  connect("1.8.0", "switch", SWITCH_CONFIG, { sys = { uptime = 5 } })
  T.eq("an update that didn't take says so", Properties["Firmware Update"], "Update did not finish")
  T.truthy("and logs it", said("restarted on 1.8.0, not 1.9.0-beta1"))
  restarted()
  connect("1.8.0", "switch", SWITCH_CONFIG, { sys = {} })
  T.eq("which stays through a reconnect, until the next check", Properties["Firmware Update"], "Update did not finish")
  Properties["Firmware Channel"] = "Stable"
  OnPropertyChanged("Firmware Channel")

  T.section("an update that never reports back")
  ExecuteCommand("Update_Firmware", {})
  s:reply({ stable = { version = "1.8.1" } })
  s:reply(nil)
  restarted()
  connect("1.8.0", "switch", SWITCH_CONFIG, { sys = { uptime = 60 } })
  T.eq("waits through a reconnect", Properties["Firmware Update"], "Updating to 1.8.1")
  printed = {}
  fire("ShellyFirmwareUpdate")
  T.eq(
    "until the timeout, which says it couldn't confirm",
    Properties["Firmware Update"],
    "Couldn't confirm the update"
  )
  T.truthy("and logs it", said("Couldn't confirm the update to 1.8.1"))
  ExecuteCommand("Update_Firmware", {})
  T.eq("Update Firmware can run again", lastSent().method, "Shelly.CheckForUpdate")
  s:reply({})

  T.section("Restart Device")
  ExecuteCommand("Restart_Device", {})
  T.eq("Restart Device reboots the Shelly", lastSent().method, "Shelly.Reboot")
  s:reply(nil)

  T.section("Device Specific Actions, when nothing is offered")
  T.eq("Update Firmware leaves the list", lists["Device Specific Actions"], "(Select),Restart Device")
  OPC.Device_Specific_Actions("Restart Device")
  T.eq("picking Restart Device reboots the Shelly", lastSent().method, "Shelly.Reboot")
  T.eq("and the list goes back to its idle item", Properties["Device Specific Actions"], "(Select)")
  s:reply(nil)
  notify("NotifyStatus", { sys = { available_updates = { stable = { version = "1.9.0" } } } })
  T.eq(
    "a new offer brings Update Firmware back",
    lists["Device Specific Actions"],
    "(Select),Update Firmware,Restart Device"
  )
  OPC.Device_Specific_Actions("Update Firmware")
  T.eq("and picking it checks for the update", lastSent().method, "Shelly.CheckForUpdate")
  s:reply({})
  notify("NotifyStatus", { sys = { available_updates = {} } })

  T.section("Device Mode")
  T.eq("shown on a Shelly with modes", attribs["Device Mode"], 0)
  T.eq("listing them by label", lists["Device Mode"], "Cover,Switches")
  T.eq("at the mode it's in", Properties["Device Mode"], "Switches")
  T.eq("which the list arrives with", picked["Device Mode"], "Switches")

  T.section("Device Mode after a reload")
  -- A reload forgets the lists sent, while Director keeps the property's value.
  PropertyLists = nil
  picked["Device Mode"] = nil
  restarted()
  connect("1.6.0", "switch", SWITCH_CONFIG, { ["switch:0"] = { id = 0 }, ["switch:1"] = { id = 1 }, sys = {} })
  T.eq("the value is unchanged", Properties["Device Mode"], "Switches")
  T.eq("and still arrives with the list, so Composer shows it", picked["Device Mode"], "Switches")
  T.truthy("its outputs have relay connections", bindings:getDynamicBinding(Outputs.BINDINGS_NAMESPACE, "switch:0"))
  sentBefore = #s.sent
  Properties["Device Mode"] = "Switches"
  OnPropertyChanged("Device Mode")
  T.eq("picking the mode it's in sends nothing", #s.sent, sentBefore)
  Properties["Device Mode"] = "Cover"
  OnPropertyChanged("Device Mode")
  T.eq("picking another sets it", lastSent().method, "Shelly.SetProfile")
  T.eq("by the device's name for it", lastSent().params, { name = "cover" })
  s:reply({ profile_was = "switch" })
  restarted()
  local setupsBefore = #setups
  printed = {}
  connect(
    "1.8.0",
    "cover",
    COVER_CONFIG,
    { ["cover:0"] = { id = 0, state = "stopped", current_pos = 0, pos_control = true } }
  )
  T.eq("after the restart it shows the new mode", Properties["Device Mode"], "Cover")
  T.truthy("and logs it", said("The Shelly is now in Cover mode"))
  T.eq("the outputs' relay connections go", bindings:getDynamicBinding(Outputs.BINDINGS_NAMESPACE, "switch:0"), nil)
  T.eq("and the second's", bindings:getDynamicBinding(Outputs.BINDINGS_NAMESPACE, "switch:1"), nil)
  T.truthy("the cover gets a shade connection", bindings:getDynamicBinding(Shades.BINDINGS_NAMESPACE, "cover:0"))
  T.eq("and a Shelly Shade is set up for it", #setups, setupsBefore + 1)
  T.eq("from the Shelly Shade driver", setups[#setups].needs[1].file, "shelly_shade.c4z")

  T.section("a mode list the device can't give at a reconnect")
  restarted()
  s = socket()
  s.established(s)
  s:reply(info("1.8.0", "cover"))
  s:reply(COVER_CONFIG)
  s:reply({ ["cover:0"] = { id = 0, state = "stopped", current_pos = 0, pos_control = true } })
  for _, sent in ipairs(s.sent) do
    if sent.method == "Shelly.ListProfiles" then
      s.message(s, JSON:encode({ id = sent.id, src = "dev", error = { code = 429, message = "Too many requests" } }))
    end
  end
  T.eq("leaves the list it gave before", lists["Device Mode"], "Cover,Switches")
  T.eq("at the mode it's in", Properties["Device Mode"], "Cover")

  T.section("a mode change the device refuses")
  Properties["Device Mode"] = "Switches"
  OnPropertyChanged("Device Mode")
  printed = {}
  fail(-103, "Invalid profile")
  T.eq("goes back to the mode it's in", Properties["Device Mode"], "Cover")
  T.truthy("saying why", said("Could not change the Shelly to Switches mode: Invalid profile"))

  T.section("a Device Mode that is no label")
  sentBefore = #s.sent
  Properties["Device Mode"] = "switch"
  OnPropertyChanged("Device Mode")
  T.eq("the device's own name for a mode sends nothing", #s.sent, sentBefore)
  T.eq("and the list shows the mode it's in", Properties["Device Mode"], "Cover")
  Properties["Device Mode"] = "Not A Mode"
  OnPropertyChanged("Device Mode")
  T.eq("a value naming no mode sends nothing", #s.sent, sentBefore)
  T.eq("and shows the mode it's in", Properties["Device Mode"], "Cover")

  T.section("saved settings replayed at startup")
  local function sentSince(marks)
    local methods = {}
    for i, sock in ipairs(sockets) do
      for j = (marks[i] or 0) + 1, #sock.sent do
        methods[#methods + 1] = sock.sent[j].method
      end
    end
    return methods
  end
  local function noneOf(methods, unwanted)
    for _, m in ipairs(methods) do
      if unwanted[m] then
        return false
      end
    end
    return true
  end
  local marks = {}
  for i, sock in ipairs(sockets) do
    marks[i] = #sock.sent
  end
  Properties["Device Mode"] = "Switches"
  Properties["Firmware Channel"] = "Beta"
  gInitialized = false
  ShimLateInit()
  connect(
    "1.8.0",
    "cover",
    COVER_CONFIG,
    { ["cover:0"] = { id = 0, state = "stopped", current_pos = 0, pos_control = true } }
  )
  local replayed = sentSince(marks)
  T.truthy("the driver connects again", #replayed > 0)
  T.truthy(
    "a saved Device Mode or Firmware Channel sends no mode change or update",
    noneOf(replayed, { ["Shelly.SetProfile"] = true, ["Shelly.Update"] = true }),
    table.concat(replayed, ",")
  )
  T.eq("Device Mode shows the device's mode", Properties["Device Mode"], "Cover")
  Properties["Firmware Channel"] = "Stable"
  OnPropertyChanged("Firmware Channel")

  T.section("a Shelly with one mode")
  restarted()
  connect("1.8.0", nil, SWITCH_CONFIG, { sys = {} })
  T.eq("hides Device Mode", attribs["Device Mode"], 1)

  T.section("Zigbee")
  T.eq("hidden on a Shelly without it", attribs["Zigbee"], 1)
  restarted()
  local zigbeeConfig = { bthome = {}, zigbee = { enable = true }, sys = {} }
  connect("1.8.0", nil, zigbeeConfig, { zigbee = { network_state = "joined" } })
  T.eq("shown on one with it", attribs["Zigbee"], 0)
  T.eq("with its network state", Properties["Zigbee"], "On (joined)")
  T.eq("and BLU Device hidden while it runs", attribs["BLU Device"], 1)
  T.eq("and the BLU heading", attribs["BLU"], 1)
  sentBefore = #s.sent
  printed = {}
  OPC.BLU_Device(" --  Scan")
  T.eq("Scan sends nothing", #s.sent, sentBefore)
  T.truthy("and says why", said("turn Zigbee off in the Shelly app to add BLU devices"))
  restarted()
  connect("1.8.0", nil, { bthome = {}, zigbee = { enable = false }, sys = {} }, {})
  T.eq("off shows Off", Properties["Zigbee"], "Off")
  T.eq("and BLU Device comes back", attribs["BLU Device"], 0)
  T.eq("and the BLU heading", attribs["BLU"], 0)

  T.section("Firmware's version")
  restarted()
  connect("1.2.2-i4g3prod0", nil, SWITCH_CONFIG, { sys = {} })
  T.eq("drops a pre-release build's tag", Properties["Firmware"], "1.2.2")
  restarted()
  connect("1.7.99-g4prod3", nil, SWITCH_CONFIG, { sys = {} })
  T.eq("whatever the device names it", Properties["Firmware"], "1.7.99")
  restarted()
  connect("2.2.2-beta1", nil, SWITCH_CONFIG, { sys = {} })
  T.eq("keeps a beta's", Properties["Firmware"], "2.2.2-beta1")
  restarted()
  connect("1.8.0", nil, SWITCH_CONFIG, { sys = {} })
  T.eq("and shows a release as it is", Properties["Firmware"], "1.8.0")

  T.section("a restart the Shelly waits for")
  local RESTART_NEEDED = "Connected: restart needed ('Restart Device' to apply)"
  T.eq("Driver Status is Connected while none is", Properties["Driver Status"], "Connected")
  printed = {}
  notify("NotifyStatus", { sys = { restart_required = true } })
  T.eq("Driver Status says so when the device reports one", Properties["Driver Status"], RESTART_NEEDED)
  T.truthy("and it's logged", said("The Shelly needs a restart to apply changed settings"))
  printed = {}
  notify("NotifyStatus", { sys = { restart_required = true, uptime = 300 } })
  T.falsy("once", said("needs a restart"))
  notify("NotifyStatus", { sys = { restart_required = false } })
  T.eq("it clears when the device stops asking", Properties["Driver Status"], "Connected")
  otaEvent("config_changed", { restart_required = true, cfg_rev = 9 })
  T.eq("a settings change that needs one shows it too", Properties["Driver Status"], RESTART_NEEDED)
  s:reply(SWITCH_CONFIG)
  T.eq("and the settings read again don't clear it", Properties["Driver Status"], RESTART_NEEDED)
  restarted()
  connect("1.8.0", nil, SWITCH_CONFIG, { sys = { restart_required = false } })
  T.eq("a restart clears it", Properties["Driver Status"], "Connected")
  restarted()
  connect("1.8.0", nil, SWITCH_CONFIG, { sys = { restart_required = true } })
  T.eq("one already waiting at connect shows", Properties["Driver Status"], RESTART_NEEDED)
  restarted()
  connect("1.8.0", nil, SWITCH_CONFIG, { sys = {} })
  T.eq("a device that doesn't say keeps the last", Properties["Driver Status"], RESTART_NEEDED)
  notify("NotifyStatus", { sys = { restart_required = false } })
  T.eq("until it does", Properties["Driver Status"], "Connected")

  T.section("actions while not connected")
  s.closedByRemote(s)
  sentBefore = #s.sent
  printed = {}
  ExecuteCommand("Update_Firmware", {})
  ExecuteCommand("Restart_Device", {})
  T.eq("send nothing", #s.sent, sentBefore)
  T.truthy("and say so", said("Not updating: the Shelly isn't connected"))

  print = realPrint
end

-- Tests for drivers/shelly/driver.lua's connections across a configuration change and back: a 2PM's Device Mode
-- going switch, cover, switch, and an input's type going button, switch, button. Each connection that comes back
-- keeps its id and the links made to it in Composer.
do
  freshController()
  T.section("a 2PM Gen4 for the configuration changes loads")
  local F = require("c4_fixtures")
  local JSON = require("JSON")

  require("shelly.discovery").openUdp = function()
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
      local s = setmetatable({ url = url, sent = {} }, FakeSocket)
      sockets[#sockets + 1] = s
      return s
    end,
  }

  local root = F.repoRoot()
  local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
  F.seedProperties(xml)
  F.answerConfig(xml)
  Properties["IP Address"] = "192.0.2.10"

  function C4:SendToProxy() end

  local bindings = require("lib.bindings")
  local deferred = require("deferred")
  local companions = require("lib.companions")
  -- The Shelly Shade a cover asks for is added by the companion setup, which is not under test here.
  function companions:setup()
    return deferred
      .new()
      :resolve({ kept = 0, rebound = 0, spares = 0, added = 0, unwanted = 0, failed = 0, missing = {} })
  end

  local ME = tonumber(C4:GetDeviceID())
  -- What Composer links to: two lights driven by the relays, a contact sensor and a keypad button.
  local LIGHT1, LIGHT2, SENSOR, KEYPAD = 800, 801, 810, 820
  ShimSetDeviceBindings(LIGHT1, { { id = 1, type = "CONTROL", provider = false, name = "Relay", class = "RELAY" } })
  ShimSetDeviceBindings(LIGHT2, { { id = 1, type = "CONTROL", provider = false, name = "Relay", class = "RELAY" } })
  ShimSetDeviceBindings(SENSOR, {
    { id = 1, type = "CONTROL", provider = false, name = "Contact Sensor", class = "CONTACT_SENSOR" },
  })
  ShimSetDeviceBindings(KEYPAD, {
    { id = 300, type = "CONTROL", provider = true, name = "Button 1 Link", class = "BUTTON_LINK" },
  })

  local ok, err = T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
    OnDriverInit()
    ShimLateInit()
  end)
  T.truthy("loads and starts", ok, err)

  local switchMode = {
    ["switch:0"] = { id = 0, in_mode = "follow" },
    ["switch:1"] = { id = 1, in_mode = "follow" },
    ["input:0"] = { id = 0, type = "button" },
    ["input:1"] = { id = 1, type = "switch" },
    sys = {},
  }
  local coverMode = {
    ["cover:0"] = { id = 0, name = "Patio" },
    ["input:0"] = { id = 0, type = "button" },
    ["input:1"] = { id = 1, type = "switch" },
    sys = {},
  }

  local s = sockets[#sockets]
  s.established(s)
  s:reply({ id = "shelly2pmg4-02000000a00f", mac = "02000000A00F", gen = 4, app = "S2PMG4", ver = "1.6.0" })
  s:reply(switchMode)
  s:reply({
    ["switch:0"] = { id = 0, output = false },
    ["switch:1"] = { id = 1, output = false },
    ["input:0"] = { id = 0 },
    ["input:1"] = { id = 1, state = false },
  })

  --- The device reports a settings change; the driver reads them again and gets `config`.
  local function changeTo(config)
    s.message(
      s,
      '{"src":"dev","method":"NotifyEvent","params":{"ts":2,"events":[{"component":"sys","event":"config_changed","ts":2}]}}'
    )
    T.eq("the settings are read again", s.sent[#s.sent].method, "Shelly.GetConfig")
    s:reply(config)
  end

  --- Whether Composer's link from provider/pBinding to consumer/cBinding is there.
  local function linked(provider, pBinding, consumer, cBinding)
    for _, c in ipairs(ShimConnections()) do
      if
        c.provider == provider
        and c.providerBinding == pBinding
        and c.consumer == consumer
        and c.consumerBinding == cBinding
      then
        return true
      end
    end
    return false
  end

  local function idOf(namespace, key)
    return Select(bindings:getDynamicBinding(namespace, key), "bindingId")
  end

  T.section("the connections are made and linked in Composer")
  local relay0, relay1 = idOf("relay", "switch:0"), idOf("relay", "switch:1")
  local link, contact = idOf("button", "input:0"), idOf("contact", "input:1")
  T.truthy("a relay per output, a button link and a contact", relay0 and relay1 and link and contact)
  C4:Bind(ME, relay0, LIGHT1, 1, "RELAY")
  C4:Bind(ME, relay1, LIGHT2, 1, "RELAY")
  C4:Bind(ME, contact, SENSOR, 1, "CONTACT_SENSOR")
  C4:Bind(KEYPAD, 300, ME, link, "BUTTON_LINK")

  T.section("Device Mode goes to cover: the relays go")
  changeTo(coverMode)
  T.eq("output 1's relay is gone", idOf("relay", "switch:0"), nil)
  T.eq("output 2's relay is gone", idOf("relay", "switch:1"), nil)
  T.eq("and its light is unlinked", C4:GetBoundProviderDevice(LIGHT1, 1), 0)
  local shade = idOf("shade", "cover:0")
  T.truthy("a shade connection takes their place", shade)
  T.truthy("on an id of its own", shade ~= relay0 and shade ~= relay1, shade)

  T.section("Device Mode goes back to switch: the relays come back linked")
  changeTo(switchMode)
  T.eq("the shade connection is gone", idOf("shade", "cover:0"), nil)
  T.eq("output 1's relay keeps its id", idOf("relay", "switch:0"), relay0)
  T.eq("output 2's relay keeps its id", idOf("relay", "switch:1"), relay1)
  T.truthy("light 1 is linked to it again", linked(ME, relay0, LIGHT1, 1))
  T.truthy("light 2 is linked to it again", linked(ME, relay1, LIGHT2, 1))

  T.section("an input goes button, switch, button: its link comes back")
  switchMode["input:0"].type = "switch"
  changeTo(switchMode)
  T.eq("the button link is gone", idOf("button", "input:0"), nil)
  T.truthy("a contact takes its place", idOf("contact", "input:0"))
  -- What is kept of the link is in storage, so a restart before it comes back doesn't lose it.
  S.freshPersist()
  switchMode["input:0"].type = "button"
  changeTo(switchMode)
  T.eq("the button link keeps its id", idOf("button", "input:0"), link)
  T.truthy("the keypad button is linked to it again", linked(KEYPAD, 300, ME, link))

  T.section("an input goes switch, button, switch: its contact comes back")
  switchMode["input:1"].type = "button"
  changeTo(switchMode)
  T.eq("the contact is gone", idOf("contact", "input:1"), nil)
  T.eq("and the sensor unlinked", C4:GetBoundProviderDevice(SENSOR, 1), 0)
  switchMode["input:1"].type = "switch"
  changeTo(switchMode)
  T.eq("the contact keeps its id", idOf("contact", "input:1"), contact)
  T.truthy("the sensor is linked to it again", linked(ME, contact, SENSOR, 1))
end

T.finish()
