-- Tests for drivers/shelly/driver.lua with a battery flood sensor: Flood Alarm Mode and Flood Hold Time show what the
-- Shelly has, a change goes to it while it is awake and waits for its next wake while it sleeps, and the Set Flood
-- Alarm Mode command does what the property does. The fake Shelly says its config changed after each change it
-- takes, as a Gen2 or later Shelly does, and the driver reads its config again then.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_flood_settings.lua

local T = require("testlib")

require("c4_local")

local F = require("c4_fixtures")
local S = require("shelly_fixtures")
local JSON = require("JSON")
local deferred = require("deferred")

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
local function socket()
  return sockets[#sockets]
end

-- The controller's servers by port; a request reaches only an open one.
local listening, sent = {}, {}
function C4:CreateServer(port)
  listening[port] = true
  return true
end
function C4:DestroyServer(port)
  if port then
    listening[port] = nil
  else
    listening = {}
  end
end
function C4:ServerSend(handle, data)
  sent[handle] = data
end
function C4:ServerCloseClient() end
function C4:GetControllerNetworkAddress()
  return "192.0.2.1"
end
function C4:FireEventByID() end
function C4:UpdateProperty(name, value)
  Properties[name] = value
end
local hidden, lists = {}, {}
function C4:SetPropertyAttribs(name, attrib)
  hidden[name] = attrib
end
function C4:UpdatePropertyList(name, list)
  lists[name] = list
end

local driver = S.driver("shelly", function()
  -- The controller closes what the driver before had open.
  listening = {}
  package.loaded["drivers-common-public.module.websocket"] = {
    new = function(_, url)
      local s = setmetatable({ url = url, sent = {} }, FakeSocket)
      sockets[#sockets + 1] = s
      return s
    end,
  }
  require("shelly.discovery").openUdp = function()
    return nil
  end
  -- Found on the network: another Flood Gen4, to pick from Device.
  require("shelly.discovery").search = function()
    return deferred.new():resolve({
      {
        key = "02000000a030",
        id = "shellyfloodsg4-02000000a030",
        mac = "02000000a030",
        ip = "192.0.2.30",
        port = 80,
        gen = 4,
        app = "FloodSensorG4",
      },
    })
  end
end)

local root = F.repoRoot()
local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
F.seedProperties(xml)
F.answerConfig(xml)
Properties["IP Address"] = "192.0.2.17"
Properties["Log Level"] = "6 - Ultra"
Properties["Log Mode"] = "Print"

local MODE, HOLD = "Flood Alarm Mode", "Flood Hold Time"

--- A Flood Gen4 as a real one answers: its flood sensor takes four alarm modes and refuses any other. One set
--- unavailable can't take a change just then.
local MODES = { disabled = true, normal = true, intense = true, rain = true }
local function floodDevice(mac, mode, hold)
  return {
    info = { id = "shellyfloodsg4-" .. mac:lower(), mac = mac, gen = 4, app = "FloodSensorG4", ver = "1.8.99" },
    config = {
      ["flood:0"] = { id = 0, alarm_mode = mode, report_holdoff = hold },
      ["devicepower:0"] = { id = 0 },
      sys = {},
    },
    status = {
      ["flood:0"] = { id = 0, alarm = false, mute = false },
      ["devicepower:0"] = { id = 0, battery = { V = 3.0, percent = 100 } },
      wifi = { rssi = -60 },
    },
  }
end
local relay = {
  info = { id = "shelly1pmg4-02000000a031", mac = "02000000A031", gen = 4, app = "S1PMG4", ver = "1.6.0" },
  config = { ["switch:0"] = { id = 0 }, sys = {} },
  status = { ["switch:0"] = { id = 0, output = false }, wifi = { rssi = -50 } },
}

--- The port, MAC and key in the URLs of the webhooks the driver set.
local hookPort, hookMac, hookKey

--- Answer every call the driver has sent on a socket and not had answered, as the device would, until it sends no
--- more.
local rev = 10
local function serve(s, device)
  local i, nextId = 1, 0
  while s.sent[i] do
    local call = s.sent[i]
    if call.method and not call.answered then
      call.answered = true
      local result, failure, changed
      if call.method == "Shelly.GetDeviceInfo" then
        result = device.info
      elseif call.method == "Shelly.GetConfig" then
        result = device.config
      elseif call.method == "Shelly.GetStatus" then
        result = device.status
      elseif call.method == "Flood.SetConfig" then
        local flood = device.config["flood:" .. tostring(call.params.id)]
        local change = call.params.config
        if device.unavailable then
          failure = { code = -114, message = "Unavailable" }
        elseif not flood then
          failure = { code = -105, message = "Argument 'id', value " .. tostring(call.params.id) .. " not found!" }
        elseif change.alarm_mode ~= nil and not MODES[change.alarm_mode] then
          failure = { code = -103, message = "Invalid argument 'alarm_mode': not supported mode!" }
        else
          for name, value in pairs(change) do
            flood[name] = value
          end
          for name, value in pairs(device.stores or {}) do
            flood[name] = value
          end
          result = { restart_required = false }
          changed = true
        end
      elseif call.method == "Webhook.List" then
        result = { hooks = {}, rev = 1 }
      elseif call.method:match("^Webhook%.") then
        local url = call.params and call.params.urls and call.params.urls[1]
        if url then
          hookPort = tonumber(url:match(":(%d+)/shelly"))
          hookMac, hookKey = url:match("[?&]m=(%x+)&k=(%x+)")
        end
        nextId = nextId + 1
        result = { id = nextId, rev = 2 }
      else
        failure = { code = 404, message = "No handler for " .. call.method }
      end
      s.message(s, JSON:encode({ id = call.id, src = "dev", result = result, error = failure }))
      if changed then
        rev = rev + 1
        local event = { component = "sys", event = "config_changed", restart_required = false, cfg_rev = rev }
        s.message(s, JSON:encode({ src = "dev", method = "NotifyEvent", params = { ts = rev, events = { event } } }))
      end
    end
    i = i + 1
  end
end

--- The device wakes on the newest socket and answers the driver until it has no more to ask.
local function wake(device)
  local s = socket()
  s.established(s)
  serve(s, device)
  return s
end

--- The device goes back to sleep.
local function sleep()
  socket().closedByRemote(socket())
end

local nextHandle = 0
--- The device reports water, which wakes it: the driver connects to it again.
local function alarm(device)
  nextHandle = nextHandle + 1
  local query = "c=flood:0&e=alarm&m=" .. hookMac .. "&k=" .. hookKey
  local request = "GET /shelly?" .. query .. " HTTP/1.1\r\nHost: 192.0.2.1\r\n\r\n"
  OnServerDataIn(nextHandle, request, "192.0.2.17", tostring(hookPort))
  return wake(device)
end

--- Every flood settings change sent to any device so far.
local function changes()
  local out = {}
  for _, s in ipairs(sockets) do
    for _, call in ipairs(s.sent) do
      if call.method == "Flood.SetConfig" then
        out[#out + 1] = call.params
      end
    end
  end
  return out
end

--- Set a property the way Composer does.
local function pick(name, value)
  Properties[name] = value
  OnPropertyChanged(name)
end

local flood = floodDevice("02000000A007", "rain", 0)

local ok, err = T.capture(driver.start)
T.truthy("loads and starts", ok, err)

T.section("before the driver has read its Shelly")
T.eq("Flood Alarm Mode is hidden", hidden[MODE], 1)
T.eq("and Flood Hold Time", hidden[HOLD], 1)

T.section("a Flood Gen4 wakes")
wake(flood)
T.truthy("the driver sets its webhooks", hookKey)
T.eq("Flood Alarm Mode shows", hidden[MODE], 0)
T.eq("with the Shelly's mode", Properties[MODE], "Rain")
T.eq("Flood Hold Time shows", hidden[HOLD], 0)
T.eq("with the Shelly's time", Properties[HOLD], "0")
T.eq("and the Shelly is sent no change", #changes(), 0)

T.section("a mode picked while it is awake")
pick(MODE, "Flood: Normal")
serve(socket(), flood)
T.eq("goes to the Shelly at once", flood.config["flood:0"].alarm_mode, "normal")
T.eq("in one call", #changes(), 1)
T.eq("and shows", Properties[MODE], "Flood: Normal")

T.section("a hold time typed while it is awake")
pick(HOLD, "12")
serve(socket(), flood)
T.eq("goes to the Shelly at the nearest step", flood.config["flood:0"].report_holdoff, 10)
T.eq("which shows", Properties[HOLD], "10")
T.eq("with the mode left alone", changes()[2].config, { report_holdoff = 10 })

T.section("a time the Shelly stores as another")
flood.stores = { report_holdoff = 15 }
pick(HOLD, "20")
serve(socket(), flood)
flood.stores = nil
T.eq("is sent as typed", changes()[3].config, { report_holdoff = 20 })
T.eq(
  "and the property shows what the Shelly stored, read again after it said its config changed",
  Properties[HOLD],
  "15"
)
pick(HOLD, "10")
serve(socket(), flood)
T.eq("the time goes back", flood.config["flood:0"].report_holdoff, 10)

T.section("changes made while it sleeps")
local WAITS = "Sleeping: flood settings wait for the next wake"
sleep()
T.eq("with nothing waiting it sleeps", Properties["Driver Status"], "Sleeping")
pick(MODE, "Flood: Intense")
T.eq("Driver Status says the change waits", Properties["Driver Status"], WAITS)
pick(HOLD, "30")
T.eq("send nothing", #changes(), 4)
T.eq("the mode picked shows", Properties[MODE], "Flood: Intense")
T.eq("and the time typed", Properties[HOLD], "30")
T.eq("while the Shelly keeps its own", flood.config["flood:0"].alarm_mode, "normal")

for _, how in ipairs(S.STOPS) do
  T.section("a driver " .. how .. " while they wait")
  driver.stop(how)
  T.truthy(
    "loads again",
    T.capture(function()
      driver.init()
      lists = {}
      ShimLateInit()
    end)
  )
  T.eq(
    "Flood Alarm Mode's list goes out again at late init",
    lists[MODE],
    "Flood: Intense,Flood: Normal,Flood: Economic,Rain"
  )
  T.eq(
    "and Device Specific Actions' list, without the flood modes Flood Alarm Mode offers",
    lists["Device Specific Actions"],
    "(Select)"
  )
  T.eq(
    "which Execute Action lists",
    table.concat(GetCommandParamList("Execute Action", "Action"), ","),
    "Set Flood Alarm Mode to Flood: Intense,Set Flood Alarm Mode to Flood: Normal,"
      .. "Set Flood Alarm Mode to Flood: Economic,Set Flood Alarm Mode to Rain"
  )
  T.eq("Flood Alarm Mode still shows", hidden[MODE], 0)
  T.eq("with the mode picked", Properties[MODE], "Flood: Intense")
  T.eq("and Flood Hold Time with the time typed", Properties[HOLD], "30")
  T.eq("and nothing is sent to a Shelly that sleeps", #changes(), 4)
  socket().offline(socket())
  T.eq("and Driver Status still says they wait", Properties["Driver Status"], WAITS)
end

T.section("its next wake")
alarm(flood)
T.eq("takes each in a call of its own", #changes(), 6)
T.eq("the mode first", changes()[5], { id = 0, config = { alarm_mode = "intense" } })
T.eq("then the time", changes()[6], { id = 0, config = { report_holdoff = 30 } })
T.eq("the Shelly has the mode", flood.config["flood:0"].alarm_mode, "intense")
T.eq("and the time", flood.config["flood:0"].report_holdoff, 30)
T.eq("the mode shows", Properties[MODE], "Flood: Intense")
T.eq("and the time", Properties[HOLD], "30")
T.eq("and nothing waits any more", Properties["Driver Status"], "Connected")
sleep()
T.eq("nor once it sleeps again", Properties["Driver Status"], "Sleeping")
alarm(flood)
T.eq("the wake after that is sent nothing", #changes(), 6)

T.section("a mode set in the Shelly app")
sleep()
flood.config["flood:0"].alarm_mode = "disabled"
flood.config["flood:0"].report_holdoff = 5
alarm(flood)
T.eq("shows at the Shelly's next wake", Properties[MODE], "Flood: Economic")
T.eq("as does its time", Properties[HOLD], "5")
T.eq("and is left as it is", #changes(), 6)

T.section("the Execute Action command")
T.eq(
  "lists a flood alarm mode action for each mode",
  table.concat(GetCommandParamList("Execute Action", "Action"), ","),
  "Set Flood Alarm Mode to Flood: Intense,Set Flood Alarm Mode to Flood: Normal,"
    .. "Set Flood Alarm Mode to Flood: Economic,Set Flood Alarm Mode to Rain"
)
sleep()
ExecuteCommand("Execute Action", { Action = "Set Flood Alarm Mode to Rain" })
T.eq("shows its mode while the Shelly sleeps", Properties[MODE], "Rain")
T.eq("sends nothing yet", #changes(), 6)
alarm(flood)
T.eq("and the Shelly takes it when it wakes", flood.config["flood:0"].alarm_mode, "rain")
ExecuteCommand("Execute Action", { Action = "Set Flood Alarm Mode to Flood: Normal" })
serve(socket(), flood)
T.eq("an awake Shelly takes it at once", flood.config["flood:0"].alarm_mode, "normal")
ExecuteCommand("Execute Action", { Action = "Set Flood Alarm Mode to Loud" })
serve(socket(), flood)
T.eq("an action that isn't one of the list is sent nowhere", #changes(), 8)
T.eq("and the property keeps the Shelly's mode", Properties[MODE], "Flood: Normal")

T.section("a mode the Shelly refuses")
do
  MODES.intense = nil
  pick(MODE, "Flood: Intense")
  serve(socket(), flood)
  MODES.intense = true
  T.eq("is asked for", changes()[9].config, { alarm_mode = "intense" })
  T.eq("shows the Shelly's mode again", Properties[MODE], "Flood: Normal")
  sleep()
  alarm(flood)
  T.eq("and isn't tried again at the next wake", #changes(), 9)
end

T.section("a mode the Shelly can't take just then")
do
  sleep()
  pick(MODE, "Flood: Economic")
  flood.unavailable = true
  alarm(flood)
  flood.unavailable = nil
  T.eq("is asked for at its wake", changes()[10].config, { alarm_mode = "disabled" })
  T.eq("still shows", Properties[MODE], "Flood: Economic")
  sleep()
  T.eq("and waits, as Driver Status says", Properties["Driver Status"], WAITS)
  alarm(flood)
  T.eq("the next wake sends it again", changes()[11], { id = 0, config = { alarm_mode = "disabled" } })
  T.eq("and the Shelly takes it", flood.config["flood:0"].alarm_mode, "disabled")
end

T.section("a change that waits is forgotten once another Shelly answers at a typed IP Address")
do
  sleep()
  pick(MODE, "Rain")
  T.eq("the pick waits", Properties[MODE], "Rain")
  T.eq("as Driver Status says", Properties["Driver Status"], WAITS)
  pick("IP Address", "192.0.2.18")
  T.eq("the driver connects there", socket().url, "ws://192.0.2.18/rpc")
  local other = floodDevice("02000000A008", "intense", 0)
  wake(other)
  T.eq("another Shelly there is sent nothing", #changes(), 11)
  T.eq("and has nothing to wait for", Properties["Driver Status"], "Connected")
  T.eq("and keeps its mode", other.config["flood:0"].alarm_mode, "intense")
  T.eq("which shows", Properties[MODE], "Flood: Intense")

  T.section("a Shelly picked in Device forgets one too")
  sleep()
  pick(MODE, "Rain")
  pick(HOLD, "20")
  pick("Device", " --  Refresh List")
  local item
  for name in (lists["Device"] or ""):gmatch("[^,]+") do
    if name:find("192.0.2.30", 1, true) then
      item = name
    end
  end
  T.truthy("another Flood is listed in Device", item)
  T.truthy(
    "the Shelly the driver leaves was heard from",
    tostring(Properties["Last Heard"]):match("^%d%d%d%d%-%d%d%-%d%d ")
  )
  pick("Device", item)
  T.eq("picking it connects there", socket().url, "ws://192.0.2.30/rpc")
  T.eq("to a Shelly never heard from", Properties["Last Heard"], "Never")
  local picked = floodDevice("02000000A030", "normal", 0)
  wake(picked)
  T.eq("and it is sent nothing", #changes(), 11)
  T.eq("so it keeps its mode", picked.config["flood:0"].alarm_mode, "normal")
  T.eq("which shows", Properties[MODE], "Flood: Normal")
  T.eq("with its time", Properties[HOLD], "0")
end

T.section("a Shelly with no flood sensor")
do
  pick("IP Address", "192.0.2.31")
  wake(relay)
  T.eq("hides Flood Alarm Mode", hidden[MODE], 1)
  T.eq("and Flood Hold Time", hidden[HOLD], 1)
  T.eq("lists no flood action", table.concat(GetCommandParamList("Execute Action", "Action"), ","), "Restart Device")
  local _, _, out = T.capture(function()
    ExecuteCommand("Execute Action", { Action = "Set Flood Alarm Mode to Rain" })
    serve(socket(), relay)
  end)
  T.eq("and a flood action programmed before sends it nothing", #changes(), 11)
  T.contains("but says why", out, "this Shelly has no flood alarm mode")
end

T.finish()
