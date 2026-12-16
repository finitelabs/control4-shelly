-- Tests for drivers/shelly/driver.lua with a sleeping Gen1 device across driver updates and Director restarts: the
-- device sleeps through them and keeps calling the port, and sending CoIoT to the port, it was last given.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_wake_restart.lua

local T = require("testlib")

require("c4_shim")
local S = require("shelly_fixtures")

do
  local F = require("c4_fixtures")
  local deferred = require("deferred")

  -- Every HTTP request, answered by the test as the device.
  local requests = {}
  local function answer(pattern, body, code)
    for _, r in ipairs(requests) do
      if not r.done and r.url:find(pattern) then
        r.done = true
        if code then
          r.d:reject({ code = code, error = "HTTP " .. code })
        else
          r.d:resolve({ code = 200, body = body })
        end
        return r
      end
    end
    error("no request for " .. pattern)
  end
  local function waiting(pattern)
    for _, r in ipairs(requests) do
      if not r.done and r.url:find(pattern) then
        return r
      end
    end
  end
  --- Answer every waiting request as the device does while awake, until none is left.
  local function serve(answers)
    local again = true
    while again do
      again = false
      for _, r in ipairs(requests) do
        if not r.done then
          for _, a in ipairs(answers) do
            if r.url:find(a[1]) then
              r.done = true
              r.d:resolve({ code = 200, body = a[2] })
              again = true
              break
            end
          end
        end
      end
    end
  end

  local FakeSocket = {}
  FakeSocket.__index = FakeSocket
  for _, name in ipairs({
    "SetEstablishedFunction",
    "SetProcessMessageFunction",
    "SetOfflineFunction",
    "SetClosedByRemoteFunction",
  }) do
    FakeSocket[name] = function() end
  end
  function FakeSocket:Start() end
  function FakeSocket:Send() end
  function FakeSocket:delete(onComplete)
    if onComplete then
      onComplete()
    end
  end

  -- A controller's servers. A port the driver it replaces still holds can't be opened; a request or a datagram
  -- reaches only an open one. A controller that confirms tells, later, each server that listens; a silent port is
  -- one it takes without ever listening on it or saying so.
  local listening, udpOpen, sent = {}, {}, {}
  local taken, silent, confirming, told, destroyed = {}, {}, false, {}, {}
  function C4:CreateServer(port, _, udp)
    if taken[port] then
      return false, "Address already in use"
    end
    if udp then
      udpOpen[port] = true
    elseif not silent[port] then
      listening[port] = true
      if confirming then
        told[#told + 1] = port
      end
    end
    return true
  end
  function C4:DestroyServer(port)
    destroyed[port] = (destroyed[port] or 0) + 1
    listening[port] = nil
    udpOpen[port] = nil
  end
  --- What the controller says of the servers opened since it last did.
  local function tell()
    local ports = told
    told = {}
    for _, port in ipairs(ports) do
      OnServerStatusChanged(port, "ONLINE")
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

  local driver = S.driver("shelly", function()
    -- The controller closes what the driver before had open, and nothing answers what it had asked.
    listening, udpOpen, told, requests = {}, {}, {}, {}
    package.loaded["lib.http"] = {
      get = function(_, url, headers)
        local d = deferred.new()
        requests[#requests + 1] = { url = url, headers = headers, d = d }
        return d
      end,
    }
    package.loaded["drivers-common-public.module.websocket"] = {
      new = function(_, url)
        return setmetatable({ url = url }, FakeSocket)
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
  Properties["IP Address"] = "192.0.2.40"
  Properties["Log Level"] = "6 - Ultra"
  Properties["Log Mode"] = "Print"

  local KEY = "0123456789abcdef0123456789abcdef"
  require("lib.persist"):set("ShellyWebhookSecret", KEY, true)
  -- So the driver reads it from storage.
  driver.stop("restart")

  local COIOT_PORT = 45000 + C4:GetDeviceID() % 1000
  local SHELLY = { type = "SHHT-1", mac = "02000000B010", auth = false, fw = "20230913-112003/v1.14.0-gcb84623" }
  local SETTINGS = {
    device = { hostname = "shellyht-02000000B010", sleep_mode = true },
    sensors = { temperature_threshold = 1, temperature_unit = "C", humidity_threshold = 5 },
    sleep_mode = { period = 12, unit = "h" },
    coiot = { enabled = true, peer = "192.0.2.1:" .. COIOT_PORT },
  }
  local STATUS = {
    is_valid = true,
    tmp = { value = 22, units = "C", tC = 22, tF = 71.6, is_valid = true },
    hum = { value = 57, is_valid = true },
    bat = { value = 71, voltage = 2.73 },
    act_reasons = { "sensor" },
    wifi_sta = { ip = "192.0.2.40", rssi = -60 },
    uptime = 3,
    mac = "02000000B010",
  }
  local ACTIONS = { actions = { report_url = { { index = 0, enabled = false, urls = {} } } } }
  local AWAKE = {
    { "/shelly$", SHELLY },
    { "/settings$", SETTINGS },
    { "/status$", STATUS },
    { "/settings/actions$", ACTIONS },
    { "/settings/actions%?", {} },
  }

  --- The device sleeps: whatever the driver asks it goes unanswered.
  local function asleep()
    for _, r in ipairs(requests) do
      if not r.done then
        r.done = true
        r.d:reject({ code = 0, error = "timeout" })
      end
    end
  end

  --- A call of the driver's action URL on a port, as the device makes it; nil when nothing listens there.
  local nextHandle = 100
  local function call(port, temp)
    if not listening[port] then
      return nil
    end
    nextHandle = nextHandle + 1
    local query = "m=02000000b010&k=" .. KEY .. "&u=C&a=report_url?hum=55&temp=" .. temp .. "&id=shellyht-02000000b010"
    OnServerDataIn(nextHandle, "GET /gen1?" .. query .. " HTTP/1.1\r\nHost: 192.0.2.1\r\n\r\n", "192.0.2.40", "4000")
    return sent[nextHandle] and sent[nextHandle]:match("^HTTP/1.1 (%d+)")
  end

  --- A CoIoT datagram from the device to a port; false when nothing listens there.
  local serial = 0
  local function datagram(port)
    if not udpOpen[port] then
      return false
    end
    serial = serial + 1
    OnServerDataIn(
      1,
      "\80\30\0" .. string.char(serial) .. '\255{"G":[[0,3101,' .. serial .. "]]}",
      "192.0.2.40",
      "5683",
      "shelly-coiot"
    )
    return true
  end

  --- The driver ends and starts again; the device sleeps through it.
  --- @param how DriverStop
  --- @param dropLoadTimers boolean|nil Whether the controller never runs a timer set while the driver loads.
  local function restart(how, dropLoadTimers)
    driver.stop(how)
    T.truthy(
      "loads again",
      T.capture(function()
        driver.init()
        if dropLoadTimers then
          CancelTimer("ShellyWebhookPortRetry")
        end
        ShimLateInit()
      end)
    )
    asleep()
    tell()
  end

  local ok, err = T.capture(driver.start)

  T.section("a sleeping sensor set up while awake")
  T.truthy("loads and starts", ok, err)
  serve(AWAKE)
  T.eq("connected while awake", Properties["Driver Status"], "Connected")
  local P = tonumber(Properties["Webhook Port"])
  T.truthy("listens on its port, which its report action is given", listening[P])
  ShimFireTimers("ShellyGen1Poll")
  asleep()
  T.eq("then sleeps", Properties["Driver Status"], "Sleeping")

  for _, how in ipairs(S.STOPS) do
    T.section(how .. " with the port still held, on a controller that runs no timer set while the driver loads")
    taken[P] = true
    restart(how, true)
    T.falsy("the port the device calls can't be opened yet", listening[P])
    T.truthy("the next one is, meanwhile", listening[P + 1])
    T.eq("a call from the device reaches nothing", call(P, "18.00"), nil)
    T.truthy("once started, the driver is to try the device's port again", Timer["ShellyWebhookPortRetry"] ~= nil)
    ShimFireTimers("ShellyWebhookPortRetry")
    T.falsy("a try while it is still held takes nothing", listening[P])
    taken[P] = nil
    ShimFireTimers("ShellyWebhookPortRetry")
    T.truthy("it listens there once the port is free", listening[P])
    T.eq("and it is the driver's port again", Properties["Webhook Port"], tostring(P))
    T.falsy("the port used meanwhile, which the device never called, is closed", listening[P + 1])
    T.eq("and isn't kept for the next driver to find held", #require("lib.persist"):get("ShellyWebhookOldPorts", {}), 0)
    T.eq("the device's next call is answered", call(P, "18.00"), "200")
    T.eq("and read", Variables["Temperature C"], "18")
    asleep()
  end

  T.section("a second update before the device's port was taken back")
  do
    taken[P] = true
    restart("update")
    T.truthy("on the next port meanwhile", listening[P + 1])
    -- Held now by the driver just replaced, as the device's own still is.
    taken[P + 1] = true
    restart("update")
    T.truthy("and on the one after", listening[P + 2])
    T.falsy("the device's port still held", listening[P])
    taken[P], taken[P + 1] = nil, nil
    ShimFireTimers("ShellyWebhookPortRetry")
    T.truthy("the port the device calls is listened on once free", listening[P])
    T.eq("and is the driver's again, not the one it listened on in between", Properties["Webhook Port"], tostring(P))
    T.eq("the device's next call is answered", call(P, "17.00"), "200")
    T.eq("and read", Variables["Temperature C"], "17")
    asleep()
    restart("update")
    T.truthy("an update that finds it free listens there at once", listening[P])
    T.eq("with nothing to take back", require("lib.persist"):get("ShellyWebhookCalledPort"), nil)
  end

  for _, how in ipairs(S.STOPS) do
    T.section("a wake told by CoIoT alone, after a driver " .. how)
    restart(how)
    T.truthy("the driver listens for the device's CoIoT before it has reached it", udpOpen[COIOT_PORT])
    local before = #requests
    T.truthy("a datagram from the device arrives", datagram(COIOT_PORT))
    T.truthy("and has the driver read it while it is awake", #requests > before)
    serve(AWAKE)
    T.eq("which it does", Properties["Driver Status"], "Connected")
    T.eq("its reading read", Variables["Temperature C"], "22")
    ShimFireTimers("ShellyGen1Poll")
    asleep()
    T.eq("asleep again", Properties["Driver Status"], "Sleeping")
  end

  T.section("an update that finds the CoIoT port still held")
  do
    taken[COIOT_PORT] = true
    restart("update")
    T.falsy("the port the device sends to can't be opened yet", udpOpen[COIOT_PORT])
    T.falsy("so its datagram reaches nothing", datagram(COIOT_PORT))
    ShimFireTimers("ShellyCoiotPortRetry")
    T.falsy("a try while it is still held takes nothing", udpOpen[COIOT_PORT])
    taken[COIOT_PORT] = nil
    ShimFireTimers("ShellyCoiotPortRetry")
    T.truthy("it listens there once the port is free", udpOpen[COIOT_PORT])
    T.truthy("and the device's next datagram arrives", datagram(COIOT_PORT))
    serve(AWAKE)
    T.eq("so the driver reads it", Properties["Driver Status"], "Connected")
    ShimFireTimers("ShellyGen1Poll")
    asleep()
  end

  T.section("a port the controller takes without ever listening on it")
  do
    confirming = true
    restart("update")
    T.truthy("a controller that says its servers listen", listening[P])
    local closes = destroyed[P] or 0
    ShimFireTimers("ShellyWebhookPortRetry")
    T.eq("a port it said listens is left alone", destroyed[P] or 0, closes)
    T.eq("and nothing is left to try", Timer["ShellyWebhookPortRetry"], nil)

    silent[P] = true
    restart("update")
    T.falsy("the device's port isn't really open", listening[P])
    T.eq("though the driver takes it as its own", Properties["Webhook Port"], tostring(P))
    ShimFireTimers("ShellyWebhookPortRetry")
    silent[P] = nil
    ShimFireTimers("ShellyWebhookPortRetry")
    tell()
    T.truthy("never told it listens, the driver opens it again", listening[P])
    T.eq("still its own", Properties["Webhook Port"], tostring(P))
    T.eq("the device's next call is answered", call(P, "16.00"), "200")
    ShimFireTimers("ShellyWebhookPortRetry")
    T.eq("and nothing is left to try", Timer["ShellyWebhookPortRetry"], nil)
    asleep()

    silent[P] = true
    restart("update")
    ShimFireTimers("ShellyWebhookPortRetry")
    ShimFireTimers("ShellyWebhookPortRetry")
    local reopened = destroyed[P]
    ShimFireTimers("ShellyWebhookPortRetry")
    ShimFireTimers("ShellyWebhookPortRetry")
    T.eq("a port that stays silent is opened again once, not over and over", destroyed[P], reopened)
    silent[P] = nil
  end
  T.section("no port free at an update: an older port the device still calls doesn't become the driver's own")
  do
    restart("update")
    OPC.Webhook_Port(tostring(P + 20))
    tell()
    T.truthy("the installer's port opens", listening[P + 20])
    T.truthy("and the one the sleeping device still calls stays open", listening[P])
    for port = P + 20, P + 24 do
      taken[port] = true
    end
    taken[P] = true
    restart("update")
    T.falsy("nothing can be opened", next(listening))
    taken[P] = nil
    ShimFireTimers("ShellyWebhookPortRetry")
    tell()
    T.truthy("the port the device calls is listened on once free", listening[P])
    T.eq("the driver's own port stays the installer's", Properties["Webhook Port"], tostring(P + 20))
    for port = P + 20, P + 24 do
      taken[port] = nil
    end
    ShimFireTimers("ShellyWebhookPortRetry")
    tell()
    T.truthy("which it listens on once that is free", listening[P + 20])
    T.eq("the device's call on its old port is still answered", call(P, "15.00"), "200")
  end

  T.section("no port free at an update, with the device's port still to take back")
  do
    OPC.Webhook_Port(tostring(P))
    tell()
    restart("update")
    T.eq("the driver's port is the one the device calls", Properties["Webhook Port"], tostring(P))
    taken[P] = true
    restart("update")
    T.truthy("on the next port meanwhile", listening[P + 1])
    T.eq("with the device's port kept to take back", require("lib.persist"):get("ShellyWebhookCalledPort"), P)
    -- The ports it would move to, and the installer's earlier one, which it still listens on for the device.
    for port = P + 1, P + 6 do
      taken[port] = true
    end
    taken[P + 20] = true
    restart("update")
    T.falsy("nothing can be opened", next(listening))
    T.eq(
      "starting changes no port: the device's is still the one to take back",
      require("lib.persist"):get("ShellyWebhookCalledPort"),
      P
    )
    for port = P, P + 20 do
      taken[port] = nil
    end
    ShimFireTimers("ShellyWebhookPortRetry")
    tell()
    T.truthy("which is listened on once free", listening[P])
    T.eq("and is the driver's port again", Properties["Webhook Port"], tostring(P))
  end

  T.section("Last Heard, for a device that only calls and sends CoIoT")
  do
    -- The controller's clock, which the test moves.
    local realTime = os.time
    local now = 1797000000
    os.time = function(t)
      if t then
        return realTime(t)
      end
      return now
    end
    local function shown()
      return os.date("%Y-%m-%d %H:%M", now)
    end
    restart("update")
    local before = Properties["Last Heard"]
    T.eq("a call from the device is answered", call(P, "14.00"), "200")
    T.eq("and Last Heard shows when", Properties["Last Heard"], shown())
    T.neq("which it didn't before", Properties["Last Heard"], before)
    asleep()
    local called = shown()
    now = now + 2 * 3600
    T.eq("it stays while the device sleeps", Properties["Last Heard"], called)
    T.truthy("a datagram from the device arrives", datagram(COIOT_PORT))
    T.eq("and Last Heard moves to it", Properties["Last Heard"], shown())
    asleep()
    local sentAt = shown()
    now = now + 2 * 3600
    OnServerDataIn(1, '\80\30\0\200\255{"G":[[0,3101,200]]}', "192.0.2.41", "5683", "shelly-coiot")
    T.eq("another device's datagram is not this one's", Properties["Last Heard"], sentAt)
    OnServerDataIn(1, "not coap", "192.0.2.40", "5683", "shelly-coiot")
    T.eq("nor is what isn't CoIoT", Properties["Last Heard"], sentAt)
    for _, how in ipairs(S.STOPS) do
      -- What the next driver shows is then its own, not what the property kept.
      Properties["Last Heard"] = ""
      restart(how)
      T.eq("the driver after a " .. how .. " shows it", Properties["Last Heard"], sentAt)
    end
    os.time = realTime
  end
end

T.finish()
