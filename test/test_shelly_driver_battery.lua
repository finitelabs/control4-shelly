-- Tests for drivers/shelly/driver.lua with a battery Gen2+ Shelly that sleeps and reports by webhook.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_battery.lua

local T = require("testlib")

require("c4_shim")

-- Tests for drivers/shelly/driver.lua with a battery Shelly: Sleeping instead
-- of retrying, webhooks set while it is awake and queued while it sleeps, and
-- a webhook's readings reaching the same variables and connections the
-- WebSocket feeds.
do
  T.section("an H&T Gen3 loads, not yet known to sleep")
  local F = require("c4_fixtures")
  local JSON = require("JSON")

  require("shelly.discovery").openUdp = function()
    return nil
  end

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
  function FakeSocket:last()
    return self.sent[#self.sent]
  end
  function FakeSocket:reply(result)
    self.message(self, JSON:encode({ id = self:last().id, src = "dev", result = result }))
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

  -- A controller's servers by port: a port another service holds can't be opened, and a request reaches only an open one.
  local servers, sent, listening, taken = {}, {}, {}, {}
  function C4:CreateServer(port)
    if taken[port] or listening[port] then
      return false, "Address already in use"
    end
    servers[#servers + 1] = port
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
  local fired = {}
  function C4:FireEventByID(id)
    fired[#fired + 1] = id
  end
  function C4:UpdateProperty(name, value)
    Properties[name] = value
  end
  local hidden = {}
  function C4:SetPropertyAttribs(name, attrib)
    hidden[name] = attrib
  end

  local root = F.repoRoot()
  local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
  F.seedProperties(xml)
  F.answerConfig(xml)
  Properties["IP Address"] = "192.0.2.16"
  Properties["Log Level"] = "6 - Ultra"
  Properties["Log Mode"] = "Print"

  local INFO = { id = "shellyhtg3-02000000a006", mac = "02000000A006", gen = 3, app = "HTG3", ver = "1.6.0" }
  local CONFIG = {
    ["temperature:0"] = { id = 0 },
    ["humidity:0"] = { id = 0 },
    ["devicepower:0"] = { id = 0 },
    sys = { sleep = { wakeup_period = 7200 } },
  }
  local STATUS = {
    ["temperature:0"] = { id = 0, tC = 21.0, tF = 69.8 },
    ["humidity:0"] = { id = 0, rh = 45.0 },
    ["devicepower:0"] = { id = 0, battery = { V = 3.0, percent = 90 }, external = { present = false } },
    wifi = { rssi = -58, sta_ip = "192.0.2.16" },
  }

  --- Answer the connect sequence on the current socket.
  local function sync()
    local s = socket()
    s.established(s)
    s:reply(INFO)
    s:reply(CONFIG)
    s:reply(STATUS)
    return s
  end

  --- The port the device's webhooks call and the MAC and key they carry: those in the URLs the driver set last.
  local hookPort, hookMac, hookKey

  --- Answer the webhook calls on a socket from a list of hooks, the way a device does.
  local function answerHooks(s, hooks)
    local calls = {}
    local nextId = 100
    while s:last() and s:last().method and s:last().method:match("^Webhook%.") and not s:last().answered do
      local call = s:last()
      call.answered = true
      calls[#calls + 1] = call
      local url = call.params and call.params.urls and call.params.urls[1]
      hookPort = url and tonumber(url:match(":(%d+)/shelly")) or hookPort
      if url then
        hookMac, hookKey = url:match("[?&]m=(%x+)&k=(%x+)")
      end
      if call.method == "Webhook.List" then
        s:reply({ hooks = hooks, rev = 1 })
      elseif call.method == "Webhook.Create" then
        nextId = nextId + 1
        s:reply({ id = nextId, rev = 2 })
      else
        s:reply({ rev = 2 })
      end
    end
    return calls
  end

  local function methods(calls)
    local names = {}
    for _, call in ipairs(calls) do
      names[#names + 1] = call.method
    end
    return table.concat(names, ",")
  end

  --- A webhook from the device, on the port its webhooks call and with their MAC and key unless the query has a key; nil when
  --- nothing listens there.
  local nextHandle = 1000
  local function webhook(query, address, port)
    port = port or hookPort
    if not listening[port] then
      return nil
    end
    nextHandle = nextHandle + 1
    local handle = nextHandle
    if not query:find("k=", 1, true) then
      query = query .. "&m=" .. hookMac .. "&k=" .. hookKey
    end
    local request = "GET /shelly?" .. query .. " HTTP/1.1\r\nHost: 192.0.2.1\r\n\r\n"
    OnServerDataIn(handle, request, address or "192.0.2.16", tostring(port))
    return sent[handle] and sent[handle]:match("^HTTP/1.1 (%d+)")
  end

  local ok, err = T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
    OnDriverInit()
    ShimLateInit()
  end)
  T.truthy("loads and starts", ok, err)
  T.eq("the port is hidden for a device not known to sleep", hidden["Webhook Port"], 1)
  T.eq("no listener yet", #servers, 0)

  T.eq("Device Specific Actions hides until the driver has reached its Shelly", hidden["Device Specific Actions"], 1)

  T.section("first wake")
  local s = sync()
  local foreign =
    { id = 1, name = "garage", event = "temperature.change", cid = 0, enable = true, urls = { "http://x" } }
  local calls = answerHooks(s, { foreign })
  T.eq("listens on the driver's port", servers[1], 40000 + C4:GetDeviceID() % 10000)
  T.eq("shows the port", Properties["Webhook Port"], tostring(servers[1]))
  T.eq("and unhides it", hidden["Webhook Port"], 0)
  T.eq("lists, then creates its own", methods(calls), "Webhook.List,Webhook.Create,Webhook.Create")
  T.eq("never touches the foreign one", calls[2].params.id, nil)
  T.eq(
    "points at the controller",
    calls[3].params.urls[1],
    "http://192.0.2.1:"
      .. servers[1]
      .. "/shelly?c=temperature:0&e=change&tC=${ev.tC}&tF=${ev.tF}&m=02000000a006&k="
      .. hookKey
  )
  T.eq("with the driver's own key", #hookKey, 32)
  T.eq(
    "a sleeping Shelly has no Restart Device, so Device Specific Actions hides",
    hidden["Device Specific Actions"],
    1
  )
  T.eq("for its component", calls[3].params.cid, 0)
  T.eq("named with the driver's prefix", calls[3].params.name, "c4-" .. C4:GetDeviceID() .. "-temperature0-change")
  T.eq("temperature read", Variables["Temperature C"], "21")

  T.section("asleep")
  local lostBefore = #fired
  s.closedByRemote(s)
  T.eq("shows Sleeping", Properties["Driver Status"], "Sleeping")
  T.eq("no reconnect timer", Timer["ShellyReconnect"], nil)
  T.eq("keeps the last reading", Variables["Temperature C"], "21")
  T.eq("fires no Disconnected", #fired, lostBefore)

  T.section("a restart it waits for")
  webhook("c=humidity:0&e=change&rh=48")
  s = sync()
  answerHooks(s, {})
  local function notifyRestart(needed)
    s.message(
      s,
      JSON:encode({ src = "dev", method = "NotifyStatus", params = { sys = { restart_required = needed } } })
    )
  end
  notifyRestart(true)
  T.eq(
    "shows while awake, with how to restart a battery Shelly",
    Properties["Driver Status"],
    "Connected: restart needed (restart the Shelly to apply)"
  )
  s.closedByRemote(s)
  T.eq("and while asleep", Properties["Driver Status"], "Sleeping: restart needed (restart the Shelly to apply)")
  webhook("c=humidity:0&e=change&rh=49")
  s = sync()
  answerHooks(s, {})
  notifyRestart(false)
  T.eq("clears once the device stops asking", Properties["Driver Status"], "Connected")
  s.closedByRemote(s)
  T.eq("asleep without it", Properties["Driver Status"], "Sleeping")

  T.section("a webhook while asleep")
  local sockets0 = #sockets
  T.eq("answers the device", webhook("c=temperature:0&e=change&tC=19.5&tF=67.1"), "200")
  T.eq("the reading reaches its variable", Variables["Temperature C"], "19.5")
  T.eq("and wakes the connection", #sockets, sockets0 + 1)
  T.eq("refuses one without the driver's key", webhook("c=temperature:0&e=change&tC=5&k=" .. ("0"):rep(32)), "403")
  T.eq("which changes nothing", Variables["Temperature C"], "19.5")
  socket().offline(socket())
  T.eq("asleep again when the socket is gone", Properties["Driver Status"], "Sleeping")

  T.section("set again after a wake")
  webhook("c=humidity:0&e=change&rh=50")
  T.eq("humidity read", Variables["Humidity"], "50")
  s = sync()
  local hooks = {}
  for _, call in ipairs(calls) do
    if call.method == "Webhook.Create" then
      hooks[#hooks + 1] = {
        id = #hooks + 2,
        name = call.params.name,
        event = call.params.event,
        cid = call.params.cid,
        enable = true,
        urls = call.params.urls,
      }
    end
  end
  hooks[#hooks + 1] = foreign
  T.eq("already set: lists only", methods(answerHooks(s, hooks)), "Webhook.List")

  T.section("a refresh while awake")
  EC.Refresh_Device()
  T.eq("reads the settings", s:last().method, "Shelly.GetConfig")
  s:reply(CONFIG)
  T.eq("then the status", s:last().method, "Shelly.GetStatus")
  s:reply(STATUS)
  T.eq("and doesn't list the webhooks again", s:last().method, "Shelly.GetStatus")

  T.section("a port change while awake")
  OPC.Webhook_Port("41500")
  calls = answerHooks(s, hooks)
  T.eq("points its own at the new port at once", methods(calls), "Webhook.List,Webhook.Update,Webhook.Update")
  for _, hook in ipairs(hooks) do
    if hook.name and hook.name:find("^c4%-") then
      for _, call in ipairs(calls) do
        if call.params and call.params.id == hook.id then
          hook.urls = call.params.urls
        end
      end
    end
  end

  T.section("a port change while the webhooks are being set")
  do
    s.message(
      s,
      '{"src":"dev","method":"NotifyEvent","params":{"events":[{"component":"sys","event":"config_changed","cfg_rev":8}]}}'
    )
    s:reply(CONFIG)
    T.eq("lists the webhooks", s:last().method, "Webhook.List")
    s:reply({ hooks = { hooks[2], hooks[3] }, rev = 1 })
    T.eq("creates the missing one", s:last().method, "Webhook.Create")
    OPC.Webhook_Port("41600")
    T.eq("waits for the run under way", s:last().method, "Webhook.Create")
    s:reply({ id = hooks[1].id, rev = 2 })
    calls = answerHooks(s, hooks)
    T.eq("then sets them again for the new port", methods(calls), "Webhook.List,Webhook.Update,Webhook.Update")
    T.truthy("at the new port", calls[2].params.urls[1]:find(":41600/shelly", 1, true))
    for _, call in ipairs(calls) do
      for _, hook in ipairs(hooks) do
        if call.params and call.params.id == hook.id then
          hook.urls = call.params.urls
        end
      end
    end
  end

  T.section("a profile change")
  s.message(
    s,
    '{"src":"dev","method":"NotifyEvent","params":{"events":[{"component":"sys","event":"config_changed","cfg_rev":9}]}}'
  )
  T.eq("reads the settings again", s:last().method, "Shelly.GetConfig")
  s:reply(CONFIG)
  T.eq(
    "and sets the webhooks the profile cleared",
    methods(answerHooks(s, {})),
    "Webhook.List,Webhook.Create,Webhook.Create"
  )

  T.section("queued while asleep")
  s.closedByRemote(s)
  OPC.Webhook_Port("41000")
  T.eq("listens on the new port", servers[#servers], 41000)
  T.eq("nothing sent while asleep", s:last().method, "Webhook.Create")
  T.eq("the old port still answers the webhooks that call it", webhook("c=temperature:0&e=change&tC=18"), "200")
  T.eq("which wake the driver", Variables["Temperature C"], "18")
  s = sync()
  calls = answerHooks(s, hooks)
  T.eq("on the next wake, points its own at the new port", methods(calls), "Webhook.List,Webhook.Update,Webhook.Update")
  T.truthy("at the new port", calls[2].params.urls[1]:find(":41000/shelly", 1, true))
  T.eq("by its own id", calls[2].params.id, 2)
  T.falsy("then closes the old port", listening[41600])
  T.truthy("and keeps the new", listening[41000])

  T.section("after a restart")
  do
    s.closedByRemote(s)
    ShimResetEvents()
    ShimRestartDirector()
    listening = {}
    local before = #servers
    local restarted, restartErr = T.capture(function()
      F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
      OnDriverInit()
    end)
    T.truthy("loads again", restarted, restartErr)
    T.eq("listens before the device is reached", servers[before + 1], 41000)
    T.eq("still answers a webhook", webhook("c=temperature:0&e=change&tC=17"), "200")
    T.eq("whose reading reaches its variable before the device is reached", Variables["Temperature C"], "17")
  end

  T.section("after a restart that finds its port still held a moment")
  do
    ShimRestartDirector()
    listening = {}
    taken[41000] = true
    local restarted, restartErr = T.capture(function()
      F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
      OnDriverInit()
    end)
    T.truthy("loads again", restarted, restartErr)
    T.truthy("listens on the next port meanwhile", listening[41001])
    T.falsy("not yet on its own", listening[41000])
    ShimFireTimers("ShellyWebhookPortRetry")
    T.falsy("a try while it is still held takes nothing", listening[41000])
    taken[41000] = nil
    ShimFireTimers("ShellyWebhookPortRetry")
    T.truthy("listens on the port the device calls once it is free", listening[41000])
    T.eq("which answers its webhooks", webhook("c=temperature:0&e=change&tC=18", nil, 41000), "200")
    T.eq("and is the driver's again, so the device's webhooks needn't move", Properties["Webhook Port"], "41000")
  end

  T.section("a restart while the webhooks were partly moved to the port used meanwhile")
  do
    local function restart()
      ShimRestartDirector()
      listening = {}
      local restarted, restartErr = T.capture(function()
        F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
        OnDriverInit()
      end)
      T.truthy("loads again", restarted, restartErr)
    end
    taken[41000] = true
    restart()
    ShimLateInit()
    T.truthy("listens on the next port while its own is held", listening[41001])
    s = sync()
    T.eq("on a wake, lists the webhooks", s:last().method, "Webhook.List")
    s:reply({ hooks = hooks, rev = 1 })
    local moved = s:last()
    T.eq("and moves the first", moved.method, "Webhook.Update")
    T.truthy("to the port it listens on", moved.params.urls[1]:find(":41001/shelly", 1, true))
    local movedHook, urlsBefore
    for _, hook in ipairs(hooks) do
      if hook.id == moved.params.id then
        movedHook, urlsBefore = hook, hook.urls
        hook.urls = moved.params.urls
      end
    end
    T.truthy("one of its own", movedHook)
    s:reply({ rev = 2 })
    T.eq("the device sleeps before the next is moved", s:last().method, "Webhook.Update")
    s.closedByRemote(s)

    taken[41000] = nil
    restart()
    T.truthy("after a restart, listens on its own port, which the other webhook calls", listening[41000])
    T.eq("answering it", webhook("c=temperature:0&e=change&tC=19", nil, 41000), "200")
    T.eq("and still answers the webhook already moved", webhook("c=temperature:0&e=change&tC=20", nil, 41001), "200")

    ShimLateInit()
    s = sync()
    calls = answerHooks(s, hooks)
    local back
    for _, call in ipairs(calls) do
      if call.method == "Webhook.Update" and call.params.id == movedHook.id then
        back = call.params.urls[1]
      end
    end
    T.truthy("on the next wake, moves that one back to its own port", back and back:find(":41000/shelly", 1, true))
    movedHook.urls = urlsBefore
    T.falsy("then closes the port used meanwhile", listening[41001])
    s.closedByRemote(s)
    restart()
    T.truthy("and a later restart listens on its own port alone", listening[41000] and not listening[41001])
  end

  T.section("a port another service holds")
  do
    ShimLateInit()
    s = sync()
    answerHooks(s, hooks)
    s.closedByRemote(s)
    taken[42000] = true
    OPC.Webhook_Port("42000")
    T.eq("listens on the next free port", servers[#servers], 42001)
    T.eq("and shows it", Properties["Webhook Port"], "42001")
    T.eq("which the driver keeps", Properties["Driver Status"], "Sleeping")
    T.eq("a webhook on it is answered", webhook("c=temperature:0&e=change&tC=16", nil, 42001), "200")
    s = sync()
    calls = answerHooks(s, hooks)
    T.truthy("and the device's webhooks move to it", calls[2].params.urls[1]:find(":42001/shelly", 1, true))

    listening[42001] = nil
    OnServerStatusChanged(42001, "OFFLINE")
    T.eq("a port that stops listening moves to the next", servers[#servers], 42002)
    T.eq("shown", Properties["Webhook Port"], "42002")
    calls = answerHooks(s, hooks)
    T.truthy("and the webhooks follow at once", calls[2].params.urls[1]:find(":42002/shelly", 1, true))

    s.closedByRemote(s)
    for port = 43000, 43004 do
      taken[port] = true
    end
    OPC.Webhook_Port("43000")
    T.eq("with no free port asked for, the one in use stays", Properties["Webhook Port"], "42002")
    T.eq("and still answers", webhook("c=temperature:0&e=change&tC=15"), "200")
    socket().offline(socket())

    for port = 42003, 42007 do
      taken[port] = true
    end
    listening[42002] = nil
    OnServerStatusChanged(42002, "OFFLINE")
    local failure = "No free port for the webhooks (tried 42003-42007)"
    T.eq("no free port at all shows in Driver Status", Properties["Driver Status"], failure)
    T.eq("a webhook reaches nothing", webhook("c=temperature:0&e=change&tC=15"), nil)
    taken[43000] = nil
    OPC.Webhook_Port("43000")
    T.eq("a port freed again is used", servers[#servers], 43000)
    T.eq("and shown", Properties["Webhook Port"], "43000")
  end

  T.section("a port that goes offline is taken back once it is free")
  do
    for port = 43001, 43004 do
      taken[port] = nil
    end
    listening[43000] = nil
    taken[43000] = true
    OnServerStatusChanged(43000, "OFFLINE")
    T.eq("moves to the next meanwhile", Properties["Webhook Port"], "43001")
    taken[43000] = nil
    ShimFireTimers("ShellyWebhookPortRetry")
    T.eq("and back to the one the device calls once it opens", Properties["Webhook Port"], "43000")
    T.eq("which answers its webhooks", webhook("c=temperature:0&e=change&tC=14", nil, 43000), "200")
  end

  T.section("ports that fail one after another: the first, which the device calls, is the one taken back")
  do
    OPC.Webhook_Port("46000")
    listening[46000] = nil
    taken[46000] = true
    OnServerStatusChanged(46000, "OFFLINE")
    T.eq("on the next meanwhile", Properties["Webhook Port"], "46001")
    listening[46001] = nil
    taken[46001] = true
    OnServerStatusChanged(46001, "OFFLINE")
    T.eq("and the next", Properties["Webhook Port"], "46002")
    taken[46000] = nil
    ShimFireTimers("ShellyWebhookPortRetry")
    T.eq("the device's own is taken back", Properties["Webhook Port"], "46000")
    T.falsy("one tried in between isn't", listening[46001])
  end

  T.section("a port the installer picks wins over one waiting to be taken back")
  do
    listening[43000] = nil
    taken[43000] = true
    OnServerStatusChanged(43000, "OFFLINE")
    OPC.Webhook_Port("44000")
    taken[43000] = nil
    ShimFireTimers("ShellyWebhookPortRetry")
    T.eq("the installer's port stays", Properties["Webhook Port"], "44000")
  end

  T.section("a device at a new address")
  do
    local port = tonumber(Properties["Webhook Port"])
    local before = #sockets
    T.eq(
      "a webhook with the key from a new address is answered",
      webhook("c=temperature:0&e=change&tC=14", "192.0.2.40", port),
      "200"
    )
    T.eq("which the driver follows", Properties["IP Address"], "192.0.2.40")
    T.eq("and wakes there", socket().url, "ws://192.0.2.40/rpc")
    T.eq("once", #sockets, before + 1)
    T.eq("the reading reaches its variable", Variables["Temperature C"], "14")
    socket().offline(socket())

    Properties["IP Address"] = ""
    T.eq(
      "with no IP Address, one with the key is answered",
      webhook("c=temperature:0&e=change&tC=13", "192.0.2.41", port),
      "200"
    )
    T.eq("and sets it", Properties["IP Address"], "192.0.2.41")
    T.eq("its reading too", Variables["Temperature C"], "13")

    Properties["IP Address"] = "shelly-ht.local"
    local printed = {}
    local realPrint = print
    print = function(...)
      printed[#printed + 1] = table.concat({ ... }, " ")
    end
    local answered = webhook("c=temperature:0&e=change&tC=12", "192.0.2.42", port)
    print = realPrint
    T.eq("for a device given by host name, a report is answered", answered, "200")
    T.eq("and its reading read", Variables["Temperature C"], "12")
    T.eq("the host name stays", Properties["IP Address"], "shelly-ht.local")
    T.falsy("and no move is logged", table.concat(printed, "\n"):find("now; following it", 1, true))
  end
end

-- Tests for drivers/shelly/driver.lua with a Flood Gen4 across a restart: a webhook that arrives while the device
-- sleeps, before the driver reaches it, fires the flood events against the state kept from before the restart.
do
  require("fresh_controller")()
  T.section("a Flood Gen4 loads and sets its webhooks")
  local F = require("c4_fixtures")
  local JSON = require("JSON")

  require("shelly.discovery").openUdp = function()
    return nil
  end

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
  function FakeSocket:last()
    return self.sent[#self.sent]
  end
  function FakeSocket:reply(result)
    self.message(self, JSON:encode({ id = self:last().id, src = "dev", result = result }))
  end
  package.loaded["drivers-common-public.module.websocket"] = {
    new = function(_, url)
      local s = setmetatable({ url = url, sent = {} }, FakeSocket)
      sockets[#sockets + 1] = s
      return s
    end,
  }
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
  -- A dynamic event runs its programming only once the driver has declared it; those in driver.xml are below 10.
  local fired = {}
  function C4:FireEventByID(id)
    if id < 10 or ShimEvents()[id] then
      fired[#fired + 1] = id
    end
  end
  local proxied = {}
  function C4:SendToProxy(idBinding, command)
    proxied[#proxied + 1] = { id = idBinding, command = command }
  end

  local root = F.repoRoot()
  local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
  F.seedProperties(xml)
  F.answerConfig(xml)
  Properties["IP Address"] = "192.0.2.17"
  Properties["Log Level"] = "6 - Ultra"
  Properties["Log Mode"] = "Print"

  local INFO =
    { id = "shellyfloodsg4-02000000a007", mac = "02000000A007", gen = 4, app = "FloodSensorG4", ver = "1.8.99" }
  local CONFIG = { ["flood:0"] = { id = 0, alarm_mode = "normal" }, ["devicepower:0"] = { id = 0 }, sys = {} }
  local STATUS = {
    ["flood:0"] = { id = 0, alarm = false, mute = false },
    ["devicepower:0"] = { id = 0, battery = { V = 3.0, percent = 90 }, external = { present = false } },
    wifi = { rssi = -60, sta_ip = "192.0.2.17" },
  }

  --- The events the device lists; it refuses a webhook for any other.
  local supported = { ["flood.alarm"] = {}, ["flood.alarm_off"] = {} }
  local lists = true
  --- The webhooks it keeps from one wake to the next, by id, once it keeps any.
  local hooks
  local nextId = 0

  --- The port, MAC and key in the URLs of the webhooks the driver set.
  local hookPort, hookMac, hookKey

  --- Answer what the driver asks of the device's webhooks.
  --- @return string hooks Each call, with the event it is for.
  local function answerHooks()
    local s = socket()
    local calls = {}
    while s:last().method and s:last().method:match("^Webhook%.") and not s:last().answered do
      local call = s:last()
      call.answered = true
      local event, url = Select(call, "params", "event"), Select(call, "params", "urls", 1)
      calls[#calls + 1] = call.method:match("%a+$") .. (event and (" " .. event) or "")
      if url then
        hookPort = tonumber(url:match(":(%d+)/shelly"))
        hookMac, hookKey = url:match("[?&]m=(%x+)&k=(%x+)")
      end
      nextId = nextId + 1
      if event and not supported[event] or call.method == "Webhook.ListSupported" and not lists then
        s.message(s, JSON:encode({ id = call.id, src = "dev", error = { code = -103, message = "Refused" } }))
      elseif call.method == "Webhook.ListSupported" then
        s:reply({ types = supported })
      elseif call.method == "Webhook.List" then
        local list = {}
        for _, hook in pairs(hooks or {}) do
          list[#list + 1] = hook
        end
        s:reply({ hooks = list, rev = 1 })
      else
        if hooks then
          local id = call.params.id or nextId
          hooks[id] = call.method ~= "Webhook.Delete" and TableMerge(hooks[id] or { id = id }, call.params) or nil
        end
        s:reply({ id = nextId, rev = 2 })
      end
    end
    return table.concat(calls, ",")
  end

  --- @return string hooks What the driver asked of the device's webhooks at a wake.
  local function wake()
    local s = socket()
    s.established(s)
    s:reply(INFO)
    s:reply(CONFIG)
    s:reply(STATUS)
    return answerHooks()
  end

  local nextHandle = 0
  local function webhook(query)
    if not listening[hookPort] then
      return nil
    end
    nextHandle = nextHandle + 1
    local request = "GET /shelly?"
      .. query
      .. "&m="
      .. hookMac
      .. "&k="
      .. hookKey
      .. " HTTP/1.1\r\nHost: 192.0.2.1\r\n\r\n"
    OnServerDataIn(nextHandle, request, "192.0.2.17", tostring(hookPort))
    return sent[nextHandle] and sent[nextHandle]:match("^HTTP/1.1 (%d+)")
  end

  local function restart()
    socket().closedByRemote(socket())
    ShimResetEvents()
    ShimRestartDirector()
    listening = {}
    return T.capture(function()
      F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
      OnDriverInit()
    end)
  end

  local function eventId(name)
    return Select(require("lib.events"):getEvents(), "sensor", name, "eventId")
  end

  local ok, err = T.capture(function()
    F.dofileBuild(root .. "/drivers/shelly/driver.lua", "oss")
    OnDriverInit()
    ShimLateInit()
  end)
  T.truthy("loads and starts", ok, err)
  T.eq("sets a webhook for each event it lists", wake(), "ListSupported,List,Create flood.alarm,Create flood.alarm_off")
  T.eq("and shows no cable for one that can't say", Variables["Flood Cable Unplugged"], nil)

  T.section("a flood after a restart, dry before it")
  do
    local restarted, restartErr = restart()
    T.truthy("loads again", restarted, restartErr)
    local flood = require("lib.bindings"):getDynamicBinding("sensor", "flood:0")
    local before = #fired
    T.eq("answers the alarm before the driver has declared its events", webhook("c=flood:0&e=alarm"), "200")
    T.eq("opens the contact at once", proxied[#proxied].id == flood.bindingId and proxied[#proxied].command, "OPENED")
    T.eq("and shows it", Variables["Flood Detected"], "1")
    ShimLateInit()
    T.eq("fires Flood Detected once they are declared", fired[before + 1], eventId("flood:0:detected"))
    T.eq("once", #fired, before + 1)
    STATUS["flood:0"].alarm = true
    wake()
    T.eq("and not again at the wake that still reads it", table.concat(fired, ",", before + 2), "1")
    STATUS["flood:0"].alarm = false
  end

  T.section("cleared after another restart, wet before it")
  do
    local restarted, restartErr = restart()
    T.truthy("loads again", restarted, restartErr)
    local before = #fired
    T.eq("answers the alarm off", webhook("c=flood:0&e=alarm_off"), "200")
    webhook("c=flood:0&e=alarm")
    webhook("c=flood:0&e=alarm_off")
    ShimLateInit()
    local cleared, detected = eventId("flood:0:cleared"), eventId("flood:0:detected")
    T.eq(
      "fires each change it heard, in order",
      table.concat(fired, ",", before + 1),
      table.concat({ cleared, detected, cleared }, ",")
    )
    webhook("c=flood:0&e=alarm")
    T.eq("and one after that at once", fired[#fired], detected)
    webhook("c=flood:0&e=alarm_off")
  end

  T.section("a flood sensor with a cable")
  do
    supported["flood.cable_unplugged"] = {}
    T.eq(
      "sets a webhook for its cable too",
      wake(),
      "ListSupported,List,Create flood.alarm,Create flood.alarm_off,Create flood.cable_unplugged"
    )
    T.eq("and shows it plugged in", Variables["Flood Cable Unplugged"], "0")
    socket().closedByRemote(socket())
    T.eq("answers its report of the cable pulled while it sleeps", webhook("c=flood:0&e=cable_unplugged"), "200")
    T.eq("which shows", Variables["Flood Cable Unplugged"], "1")
    T.eq("and leaves Flood Detected", Variables["Flood Detected"], "0")
    STATUS["flood:0"].errors = { "cable_unplugged" }
    wake()
    T.eq("still out at that wake", Variables["Flood Cable Unplugged"], "1")
    socket().closedByRemote(socket())
    STATUS["flood:0"].errors = nil
    webhook("c=flood:0&e=alarm_off")
    T.eq("a report of the water alone doesn't clear it", Variables["Flood Cable Unplugged"], "1")
    wake()
    T.eq("a wake with it back does", Variables["Flood Cable Unplugged"], "0")
    socket().closedByRemote(socket())
    webhook("c=flood:0&e=alarm_off")
    lists = false
    T.eq(
      "a Shelly that refuses to list its events gets those every one has",
      wake(),
      "ListSupported,List,Create flood.alarm,Create flood.alarm_off"
    )
  end

  T.section("a flood sensor with a cable that refuses once to list its events")
  do
    --- @return string events The events of the webhooks the Shelly keeps that call a port.
    local function calling(port)
      local events = {}
      for _, hook in pairs(hooks) do
        if hook.urls[1]:find(":" .. port .. "/", 1, true) then
          events[#events + 1] = hook.event
        end
      end
      table.sort(events)
      return table.concat(events, ",")
    end
    local all = "flood.alarm,flood.alarm_off,flood.cable_unplugged"
    hooks, lists = {}, true
    wake()
    T.eq("has its three webhooks", calling(hookPort), all)
    lists = false
    T.eq("keeps them as they are at that wake", wake(), "ListSupported,List")
    T.eq("its cable's too", calling(hookPort), all)
    local moved = hookPort + 1
    OPC.Webhook_Port(tostring(moved))
    answerHooks()
    T.eq("and all three follow a new port", calling(moved), all)
  end

  T.section("a Gen1 Shelly at its address while it sleeps")
  do
    local http, persist = require("lib.http"), require("lib.persist")
    local get, asked = http.get, {}
    function C4:UpdateProperty(name, value)
      Properties[name] = value
    end
    function http.get(_, url)
      local d = require("deferred").new()
      asked[#asked + 1] = { url = url, d = d }
      return d
    end
    --- Answer every /shelly asked for, as the Gen1 Shelly, or as one that accepts only encrypted connections.
    local function answer(gen1)
      local waiting = asked
      asked = {}
      for _, r in ipairs(waiting) do
        T.eq("only who it is is asked", r.url, "http://192.0.2.17/shelly")
        if gen1 then
          r.d:resolve({ code = 200, body = { type = "SHSW-25", mac = "02000000B0FF", auth = false } })
        else
          r.d:reject({ code = 307, error = "HTTP 307" })
        end
      end
    end
    for _, port in ipairs({ false, 443 }) do
      local url = port and "wss://192.0.2.17/rpc" or "ws://192.0.2.17/rpc"
      for _, back in ipairs({
        {
          "a webhook",
          function()
            webhook("c=flood:0&e=alarm_off")
          end,
        },
        {
          "a webhook, once nobody answered a try of the address",
          function()
            ShimFireTimers("ShellyWrongDevice")
            answer(false)
            socket().offline(socket())
            T.eq("shown sleeping", Properties["Driver Status"], "Sleeping")
            webhook("c=flood:0&e=alarm_off")
          end,
        },
        {
          "Refresh Device",
          function()
            ExecuteCommand("Refresh_Device", {})
            answer(false)
          end,
        },
      }) do
        local name = string.format("%s over %s: ", back[1], url:match("^%a+"))
        restart()
        persist:set("ShellyTlsPort", port or nil)
        ShimLateInit()
        answer(true)
        T.eq(
          name .. "the Gen1 Shelly is named",
          Properties["Driver Status"],
          "A different Shelly (02:00:00:00:B0:FF) answers at this address"
        )
        T.truthy(name .. "and let go of", socket().deleted)
        back[2]()
        T.eq(name .. "the driver's own, back there, is connected to as before", socket().url, url)
        T.falsy(name .. "at once", socket().deleted)
        wake()
        T.eq(name .. "and read while it is awake", Properties["Driver Status"], "Connected")
      end
    end
    http.get = get
  end
end

T.finish()
