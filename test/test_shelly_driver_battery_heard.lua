-- Tests for drivers/shelly/driver.lua with a battery Gen2+ Shelly: Last Heard, which says when the device last
-- reached the driver, and the Driver Status note for a device with no room for one of the driver's webhooks.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_battery_heard.lua

local T = require("testlib")

require("c4_shim")
local S = require("shelly_fixtures")

do
  T.section("an H&T Gen3 loads, not yet known to sleep")
  local F = require("c4_fixtures")
  local JSON = require("JSON")

  -- The controller's clock, which the test moves.
  local realTime = os.time
  local now = 1797000000
  os.time = function(t)
    if t then
      return realTime(t)
    end
    return now
  end
  local function pass(seconds)
    now = now + seconds
  end
  --- What Last Heard shows for the clock's time.
  local function shown()
    return os.date("%Y-%m-%d %H:%M", now)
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
  local function socket()
    return sockets[#sockets]
  end

  local sent, listening = {}, {}
  function C4:CreateServer(port)
    if listening[port] then
      return false, "Address already in use"
    end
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
  local hidden = {}
  function C4:SetPropertyAttribs(name, attrib)
    hidden[name] = attrib
  end

  local driver = S.driver("shelly", function()
    -- The controller closes what the driver before had open.
    listening = {}
    package.loaded["drivers-common-public.module.websocket"] = {
      new = function(_, url)
        local s = setmetatable({ url = url, sent = {}, buf = "" }, FakeSocket)
        sockets[#sockets + 1] = s
        return s
      end,
    }
    require("shelly.discovery").openUdp = function()
      return nil
    end
  end)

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

  --- Answer the connect sequence on the current socket, as the H&T unless told another device.
  local function sync(info, config, status)
    local s = socket()
    s.established(s)
    s:reply(info or INFO)
    s:reply(config or CONFIG)
    s:reply(status or STATUS)
    return s
  end

  --- The device's webhooks, which it keeps as the driver sets them; it has room for ten.
  local hooks, nextId = {}, 100
  local hookPort, hookMac, hookKey

  --- Answer the webhook calls on a socket the way a device does; one with no room left refuses a new webhook.
  local function answerHooks(s)
    local calls = {}
    while s:last() and s:last().method and s:last().method:match("^Webhook%.") and not s:last().answered do
      local call = s:last()
      call.answered = true
      calls[#calls + 1] = call.method
      local url = call.params and call.params.urls and call.params.urls[1]
      hookPort = url and tonumber(url:match(":(%d+)/shelly")) or hookPort
      if url then
        hookMac, hookKey = url:match("[?&]m=(%x+)&k=(%x+)")
      end
      if call.method == "Webhook.List" then
        s:reply({ hooks = hooks, rev = 1 })
      elseif call.method == "Webhook.Create" then
        nextId = nextId + 1
        hooks[#hooks + 1] = {
          id = nextId,
          name = call.params.name,
          event = call.params.event,
          cid = call.params.cid,
          enable = true,
          urls = call.params.urls,
        }
        s:reply({ id = nextId, rev = 2 })
      else
        s:reply({ rev = 2 })
      end
    end
    return table.concat(calls, ",")
  end

  --- Webhooks someone else set on the device.
  local function others(count)
    local list = {}
    for i = 1, count do
      list[i] =
        { id = i, name = "other-" .. i, event = "temperature.change", cid = 0, enable = true, urls = { "http://x" } }
    end
    return list
  end

  --- A webhook from the device, as the driver set it unless the query has a key.
  local nextHandle = 1000
  local function webhook(query, address)
    nextHandle = nextHandle + 1
    local handle = nextHandle
    if not query:find("k=", 1, true) then
      query = query .. "&m=" .. hookMac .. "&k=" .. hookKey
    end
    local request = "GET /shelly?" .. query .. " HTTP/1.1\r\nHost: 192.0.2.1\r\n\r\n"
    OnServerDataIn(handle, request, address or Properties["IP Address"], tostring(hookPort))
    return sent[handle] and sent[handle]:match("^HTTP/1.1 (%d+)")
  end

  --- The device wakes for a report, the driver reads it and sets its webhooks, and the device sleeps again.
  local function wake(info, config, status)
    webhook("c=humidity:0&e=change&rh=50")
    local s = sync(info, config, status)
    local calls = answerHooks(s)
    local awake = Properties["Driver Status"]
    s.closedByRemote(s)
    return calls, awake
  end

  --- The driver ends and starts again, with the device asleep.
  --- @param how DriverStop
  local function restart(how)
    driver.stop(how)
    T.truthy("loads again", T.capture(driver.start))
    socket().offline(socket())
  end

  local ok, err = T.capture(driver.start)
  T.truthy("loads and starts", ok, err)
  T.eq("Last Heard hides for a device not known to sleep", hidden["Last Heard"], 1)

  T.section("the connection opens at its first wake")
  local s = sync()
  T.eq("its webhooks all fit", answerHooks(s), "Webhook.List,Webhook.Create,Webhook.Create")
  T.eq("Last Heard shows for a battery Shelly", hidden["Last Heard"], 0)
  T.eq("with the time the connection opened", Properties["Last Heard"], shown())
  T.truthy(
    "as a date and a time to the minute",
    tostring(Properties["Last Heard"]):match("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d$")
  )
  T.eq("kept for a restart", require("lib.persist"):get("ShellyLastHeard"), now)
  T.eq("Driver Status has nothing to add", Properties["Driver Status"], "Connected")
  s.closedByRemote(s)
  T.eq("asleep", Properties["Driver Status"], "Sleeping")

  T.section("a webhook while it sleeps")
  local opened = shown()
  pass(3 * 3600)
  T.eq("time passes and Last Heard stays", Properties["Last Heard"], opened)
  T.eq("a webhook is answered", webhook("c=temperature:0&e=change&tC=19.5&tF=67.1"), "200")
  T.eq("and Last Heard moves to it", Properties["Last Heard"], shown())
  socket().offline(socket())
  local heard = shown()
  pass(3600)
  T.eq("one without the driver's key is refused", webhook("c=temperature:0&e=change&tC=5&k=" .. ("0"):rep(32)), "403")
  T.eq("and is not the device's", Properties["Last Heard"], heard)
  T.eq("one for an event the driver doesn't read is answered", webhook("c=sys:0&e=ota_begin"), "200")
  T.eq("and is the device's all the same", Properties["Last Heard"], shown())

  heard = shown()
  for _, how in ipairs(S.STOPS) do
    T.section("after a driver " .. how)
    pass(24 * 3600)
    -- What the next driver shows is then its own, not what the property kept.
    Properties["Last Heard"], hidden["Last Heard"] = "", nil
    restart(how)
    T.eq("Last Heard still shows", hidden["Last Heard"], 0)
    T.eq("the time from before it", Properties["Last Heard"], heard)
    T.eq("for a device that sleeps through it", Properties["Driver Status"], "Sleeping")
  end

  T.section("a device with room for only one of the driver's webhooks")
  do
    -- Someone cleared the driver's webhooks and set nine others.
    hooks = others(9)
    local calls, awake = wake()
    T.eq("one is set, and the other has no room", calls, "Webhook.List,Webhook.Create")
    T.eq("Driver Status says so while awake", awake, "Connected: no room on the Shelly for a webhook")
    T.eq("and while asleep", Properties["Driver Status"], "Sleeping: no room on the Shelly for a webhook")
    for _, how in ipairs(S.STOPS) do
      restart(how)
      T.eq(
        "and after a driver " .. how .. " the device sleeps through",
        Properties["Driver Status"],
        "Sleeping: no room on the Shelly for a webhook"
      )
    end
    calls, awake = wake()
    T.eq("the next wake finds the same", calls, "Webhook.List")
    T.eq("and says the same", awake, "Connected: no room on the Shelly for a webhook")
  end

  T.section("room made on the device")
  do
    table.remove(hooks, 1)
    local calls, awake = wake()
    T.eq("the next wake sets the one left out", calls, "Webhook.List,Webhook.Create")
    T.eq("and Driver Status drops the note", awake, "Connected")
    T.eq("asleep too", Properties["Driver Status"], "Sleeping")
    restart("restart")
    T.eq("and after a restart", Properties["Driver Status"], "Sleeping")
  end

  T.section("with a restart it waits for")
  do
    hooks = others(10)
    webhook("c=humidity:0&e=change&rh=51")
    s = sync()
    T.eq("a full device takes none of the driver's webhooks", answerHooks(s), "Webhook.List")
    s.message(s, JSON:encode({ src = "dev", method = "NotifyStatus", params = { sys = { restart_required = true } } }))
    s.closedByRemote(s)
    T.eq(
      "Driver Status says both",
      Properties["Driver Status"],
      "Sleeping: restart needed (restart the Shelly to apply); no room on the Shelly for a webhook"
    )
  end

  local OTHER = { id = "shellyplusht-02000000a099", mac = "02000000A099", gen = 2, app = "PlusHT", ver = "1.6.0" }
  local PLAIN = { ["temperature:0"] = { id = 0 }, ["humidity:0"] = { id = 0 }, ["devicepower:0"] = { id = 0 } }

  T.section("pointed at another Shelly")
  do
    local last = Properties["Last Heard"]
    pass(3600)
    Properties["IP Address"] = "192.0.2.99"
    OPC.IP_Address("192.0.2.99")
    socket().offline(socket())
    T.eq("which may be the same one until it answers, so Last Heard stays", Properties["Last Heard"], last)
    restart("restart")
    T.eq("through a restart too", Properties["Last Heard"], last)
    T.contains("with the note", Properties["Driver Status"], "no room")
    hooks = {}
    EC.Refresh_Device()
    s = sync(OTHER, PLAIN, STATUS)
    T.eq("the one that answers has room", answerHooks(s), "Webhook.List,Webhook.Create,Webhook.Create")
    T.eq("which Driver Status says", Properties["Driver Status"], "Connected")
    T.eq("and Last Heard is its own", Properties["Last Heard"], shown())
    s.closedByRemote(s)
  end

  T.section("a Shelly that sleeps only while on its battery")
  do
    local POWERED = {
      ["temperature:0"] = { id = 0, tC = 21.0, tF = 69.8 },
      ["humidity:0"] = { id = 0, rh = 45.0 },
      ["devicepower:0"] = { id = 0, battery = { V = 3.0, percent = 90 }, external = { present = true } },
      wifi = { rssi = -58, sta_ip = "192.0.2.99" },
    }
    pass(3600)
    hooks = others(10)
    local calls, awake = wake(OTHER, PLAIN, STATUS)
    T.eq("full, it takes none of the driver's webhooks", calls, "Webhook.List")
    T.eq("which Driver Status says", awake, "Connected: no room on the Shelly for a webhook")
    T.eq("and Last Heard follows", Properties["Last Heard"], shown())
    webhook("c=humidity:0&e=change&rh=52")
    s = sync(OTHER, PLAIN, POWERED)
    T.eq("on outside power it no longer sleeps, and needs no webhook", Properties["Driver Status"], "Connected")
    T.eq("so Last Heard hides", hidden["Last Heard"], 1)
    T.eq("and the note isn't kept", require("lib.persist"):get("ShellyWebhookNoRoom"), nil)
  end

  os.time = realTime
end

T.finish()
