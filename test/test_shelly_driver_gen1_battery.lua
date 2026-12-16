-- Tests for drivers/shelly/driver.lua with a sleeping Gen1 device.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_driver_gen1_battery.lua

local T = require("testlib")

require("c4_shim")
local S = require("shelly_fixtures")

-- Tests for drivers/shelly/driver.lua with a Gen1 H&T, which sleeps: read while awake, its sensors' connections and
-- variables, the driver's URL set in its report action, Sleeping once it doesn't answer, a report call's readings
-- reaching the variables while it sleeps, and the same after a restart.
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
  local function settle()
    for _, r in ipairs(requests) do
      r.done = true
    end
  end

  local sockets = {}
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

  local listening, sent = {}, {}
  function C4:CreateServer(port, _, udp)
    if not udp then
      listening[port] = true
    end
    return true
  end
  function C4:DestroyServer(port)
    listening[port] = nil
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

  local driver = S.driver("shelly", function()
    -- The controller closes what the driver before had open, and nothing answers what it had asked.
    listening, requests = {}, {}
    package.loaded["lib.http"] = {
      get = function(_, url, headers)
        local d = deferred.new()
        requests[#requests + 1] = { url = url, headers = headers, d = d }
        return d
      end,
    }
    package.loaded["drivers-common-public.module.websocket"] = {
      new = function(_, url)
        local s = setmetatable({ url = url }, FakeSocket)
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
  Properties["IP Address"] = "192.0.2.40"
  Properties["Log Level"] = "6 - Ultra"
  Properties["Log Mode"] = "Print"

  local KEY = "0123456789abcdef0123456789abcdef"
  require("lib.persist"):set("ShellyWebhookSecret", KEY, true)
  -- So the driver reads it from storage.
  driver.stop("restart")

  local SHELLY = { type = "SHHT-1", mac = "02000000B010", auth = false, fw = "20230913-112003/v1.14.0-gcb84623" }
  local SETTINGS = {
    device = { hostname = "shellyht-02000000B010", sleep_mode = true },
    sensors = { temperature_threshold = 1, temperature_unit = "C", humidity_threshold = 5 },
    sleep_mode = { period = 12, unit = "h" },
    coiot = { enabled = true, peer = "" },
  }
  local STATUS = {
    is_valid = true,
    tmp = { value = 22, units = "C", tC = 22, tF = 71.6, is_valid = true },
    hum = { value = 57, is_valid = true },
    bat = { value = 71, voltage = 2.73 },
    act_reasons = { "button" },
    wifi_sta = { ip = "192.0.2.40", rssi = -60 },
    uptime = 3,
    mac = "02000000B010",
  }
  local ACTIONS = {
    actions = {
      report_url = { { index = 0, enabled = false, urls = {} } },
      temp_over_url = { { index = 0, enabled = false, urls = {} } },
    },
  }

  local function port()
    for p in pairs(listening) do
      return p
    end
  end

  --- A call of the driver's action URL, as the device makes it: its readings after a ? of its own.
  local nextHandle = 100
  local function call(query, from)
    nextHandle = nextHandle + 1
    local request = "GET /gen1?" .. query .. " HTTP/1.1\r\nHost: 192.0.2.1\r\n\r\n"
    OnServerDataIn(nextHandle, request, from or "192.0.2.40", "4000")
    return sent[nextHandle] and sent[nextHandle]:match("^HTTP/1.1 (%d+)")
  end

  local ok, err = T.capture(driver.start)

  T.section("an H&T woken to be added")
  T.truthy("loads and starts", ok, err)
  answer("/shelly$", SHELLY)
  answer("/shelly$", SHELLY)
  answer("/settings$", SETTINGS)
  answer("/status$", STATUS)
  T.eq("connected while awake", Properties["Driver Status"], "Connected")
  T.eq("model", Properties["Model"], "ShellyHT (Gen1)")
  T.truthy("a temperature connection", require("lib.bindings"):getDynamicBinding("measurement", "temperature:0"))
  T.truthy("and a humidity one", require("lib.bindings"):getDynamicBinding("measurement", "humidity:0"))
  T.eq("temperature read", Variables["Temperature C"], "22")
  T.eq("humidity read", Variables["Humidity"], "57")
  T.eq("battery read", Variables["Battery"], "71")
  T.truthy("listens for its calls", port())
  T.falsy("no Webhook calls for a Gen1 device", waiting("rpc"))
  answer("/settings/actions$", ACTIONS)
  local set = answer("/settings/actions%?", {})
  T.contains("its report action set", set.url, "name=report_url")
  T.contains(
    "to the driver's URL, naming the action",
    set.url,
    "urls[]=http%3A%2F%2F192.0.2.1%3A"
      .. port()
      .. "%2Fgen1%3Fm%3D02000000b010%26k%3D"
      .. KEY
      .. "%26u%3DC%26a%3Dreport_url"
  )
  T.falsy("an action the driver doesn't read left alone", waiting("temp_over"))

  T.section("asleep")
  local lost = #fired
  ShimFireTimers()
  answer("/status$", nil, 0)
  T.eq("one read it doesn't answer shows Sleeping", Properties["Driver Status"], "Sleeping")
  T.eq("which fires no Disconnected", #fired, lost)
  T.eq("keeps the last reading", Variables["Temperature C"], "22")

  T.section("its CoIoT peer, picked while it sleeps")
  OPC.Device_Specific_Actions("Gen1: Use This Controller for Updates")
  T.contains("waits for its next wake", tostring(Properties["CoIoT Peer"]), "at its next wake")
  T.eq("for this device only", Select(require("lib.persist"):get("ShellyGen1PendingPeer"), "mac"), "02000000B010")

  T.section("a report call while it sleeps")
  T.eq(
    "answered",
    call("m=02000000b010&k=" .. KEY .. "&u=C&a=report_url?hum=60&temp=19.50&id=shellyht-02000000b010"),
    "200"
  )
  T.eq("the temperature reaches its variable", Variables["Temperature C"], "19.5")
  T.eq("and the humidity", Variables["Humidity"], "60")
  T.eq(
    "and the device is read while it may still be awake, its status first",
    requests[#requests].url,
    "http://192.0.2.40/status"
  )
  answer("/status$", nil, 0)
  T.eq("already asleep", Properties["Driver Status"], "Sleeping")
  T.eq("a call without the driver's key refused", call("k=wrong&u=C&a=report_url?hum=1&temp=1.00"), "403")
  T.eq("and changes nothing", Variables["Temperature C"], "19.5")

  for i, how in ipairs(S.STOPS) do
    T.section("after a driver " .. how)
    driver.stop(how)
    T.truthy("loads again", T.capture(driver.init))
    T.truthy("listens before the device is reached", port())
    local temp = tostring(16 + i)
    local query = "m=02000000b010&k=" .. KEY .. "&u=C&a=report_url?hum=55&temp=" .. temp .. ".00&id=x"
    T.eq("a call is still taken", call(query), "200")
    T.eq("its reading reaches its variable before the device is reached", Variables["Temperature C"], temp)
    ShimLateInit()
    local first = waiting("/shelly$")
    if first then
      answer("/shelly$", nil, 0)
    end
    T.eq("a device known to sleep shows Sleeping, not Offline", Properties["Driver Status"], "Sleeping")
    require("lib.persist"):delete("ShellyGen1PendingPeer")
    OPC.Device_Specific_Actions("Gen1: Use This Controller for Updates")
    T.eq(
      "the CoIoT peer picked before its first wake since is for the MAC the driver saved",
      Select(require("lib.persist"):get("ShellyGen1PendingPeer"), "mac"),
      "02000000B010"
    )
    require("lib.persist"):delete("ShellyGen1PendingPeer")
  end

  T.section("a temperature sensor that fails")
  do
    local faulted = {}
    for k, v in pairs(STATUS) do
      faulted[k] = v
    end
    faulted.tmp = { units = "C", is_valid = false }
    faulted.hum = { value = 58, is_valid = true }
    T.eq("its call answered", call("m=02000000b010&k=" .. KEY .. "&u=C&a=report_url?hum=58&id=x"), "200")
    serve({
      { "/shelly$", SHELLY },
      { "/settings$", SETTINGS },
      { "/status$", faulted },
      { "/settings/actions$", ACTIONS },
    })
    T.eq("read while awake", Properties["Driver Status"], "Connected")
    T.truthy(
      "keeps its temperature connection",
      require("lib.bindings"):getDynamicBinding("measurement", "temperature:0")
    )
    T.eq("and its variable, as it last read", Variables["Temperature C"], "18")
    T.eq("the humidity still read", Variables["Humidity"], "58")
  end

  T.section("a later Shelly at its address while it sleeps")
  do
    local OTHER = { id = "shellyplus1-02000000c0de", gen = 2, app = "Plus1", mac = "02000000C0DE", ver = "1.4.4" }
    local AWAKE = {
      { "/shelly$", SHELLY },
      { "/settings$", SETTINGS },
      { "/status$", STATUS },
      { "/settings/actions", ACTIONS },
    }
    local function otherAnswers()
      local opened = #sockets
      answer("/shelly$", OTHER)
      answer("/shelly$", OTHER)
      T.eq("the other Shelly isn't connected to", #sockets, opened)
      T.falsy("nor asked anything more", waiting("/"))
    end
    for i, wakes in ipairs({
      {
        "an action's call",
        function()
          call("m=02000000b010&k=" .. KEY .. "&u=C&a=report_url?hum=40&temp=23.50&id=x")
          T.eq("its reading reaches its variable", Variables["Temperature C"], "23.5")
        end,
      },
      {
        "an action's call, once nobody answered a try of the address",
        function()
          ShimFireTimers("ShellyWrongDevice")
          answer("/shelly$", nil, 0)
          T.eq("shown sleeping", Properties["Driver Status"], "Sleeping")
          call("m=02000000b010&k=" .. KEY .. "&u=C&a=report_url?hum=40&temp=23.50&id=x")
          T.eq("its reading reaches its variable", Variables["Temperature C"], "23.5")
        end,
      },
      {
        "a CoIoT report",
        function()
          T.capture(function()
            OPC.Device_Specific_Actions("Gen1: Use This Controller for Updates")
          end)
          OnServerDataIn(1, '\80\30\0\0\255{"G":[[0,3103,60]]}', "192.0.2.99", "5683", "shelly-coiot")
          T.falsy("one from another address connects nothing", waiting("/"))
          OnServerDataIn(1, '\80\30\0\0\255{"G":[[0,3103,60]]}', "192.0.2.40", "5683", "shelly-coiot")
        end,
      },
      {
        "Refresh Device",
        function()
          ExecuteCommand("Refresh_Device", {})
        end,
      },
    }) do
      local name = wakes[1] .. ": "
      driver.stop("update")
      T.truthy(name .. "loads again", T.capture(driver.start))
      otherAnswers()
      T.eq(
        name .. "the other Shelly is named",
        Properties["Driver Status"],
        "A different Shelly (02:00:00:00:C0:DE) answers at this address"
      )
      T.eq(name .. "the driver's own keeps its generation", require("lib.persist"):get("ShellyGen"), 1)
      wakes[2]()
      serve(AWAKE)
      T.eq(name .. "the driver's own, back there, is read as it wakes", Properties["Driver Status"], "Connected")
      T.eq(name .. "in full", Variables["Temperature C"], "22")
      local actions = false
      for _, r in ipairs(requests) do
        actions = actions or r.url:find("/settings/actions$") ~= nil
      end
      T.truthy(name .. "and its actions are looked at while it is awake", actions)
      local opened = #sockets
      ShimFireTimers("ShellyGen1Poll")
      answer("/status$", nil, 0)
      T.eq(name .. "then it sleeps again", Properties["Driver Status"], "Sleeping")
      call("m=02000000b010&k=" .. KEY .. "&u=C&a=report_url?hum=41&temp=" .. (23 + i) .. ".00&id=x")
      serve(AWAKE)
      T.eq(name .. "and its next wake is read too", Properties["Driver Status"], "Connected")
      T.eq(name .. "with no connection tried as to a later one", #sockets, opened)
    end
  end

  T.section("a sleeping device that moved")
  do
    ShimFireTimers()
    settle()
    T.eq("a call with the wrong key moves nothing", call("k=wrong&u=C&a=report_url", "192.0.2.66"), "403")
    T.eq("still at its address", Properties["IP Address"], "192.0.2.40")
    local before = #requests
    T.eq(
      "a call with the driver's key from a new address",
      call("m=02000000b010&k=" .. KEY .. "&u=C&a=report_url?hum=50", "192.0.2.41"),
      "200"
    )
    T.eq("moves IP Address there", Properties["IP Address"], "192.0.2.41")
    local wakeRead = requests[#requests]
    T.truthy(
      "and the wake read goes there",
      #requests > before and wakeRead.url:find("//192.0.2.41/", 1, true),
      wakeRead.url
    )
    for i = before + 1, #requests do
      T.excludes("not to the old address", requests[i].url, "192.0.2.40")
    end
    settle()
  end
end

-- Tests for drivers/shelly/driver.lua with a Gen1 Smoke, which sleeps: read while awake, its smoke connection, the
-- driver's URL set in its fire actions, and a fire call while it sleeps opening the connection. Then with a Button1,
-- whose first call after a restart is a press.
do
  require("fresh_controller")()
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
  local function settle()
    for _, r in ipairs(requests) do
      r.done = true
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

  local listening, sent = {}, {}
  function C4:CreateServer(port, _, udp)
    if not udp then
      listening[port] = true
    end
    return true
  end
  function C4:DestroyServer(port)
    listening[port] = nil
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

  local proxied = {}
  function C4:SendToProxy(id, command)
    proxied[#proxied + 1] = { id = id, command = command }
  end

  local driver = S.driver("shelly", function()
    -- The controller closes what the driver before had open, and nothing answers what it had asked.
    listening, requests = {}, {}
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
  Properties["IP Address"] = "192.0.2.62"
  Properties["Log Level"] = "6 - Ultra"
  Properties["Log Mode"] = "Print"

  local KEY = "0123456789abcdef0123456789abcdef"
  require("lib.persist"):set("ShellyWebhookSecret", KEY, true)
  -- So the driver reads it from storage.
  driver.stop("restart")

  local SHELLY = { type = "SHSM-01", mac = "02000000B032", auth = false, fw = "20230913-112003/v1.14.0-gcb84623" }
  local SETTINGS = {
    device = { hostname = "shellysmoke-02000000B032", sleep_mode = true },
    sensors = { temperature_threshold = 1, temperature_unit = "C" },
    sleep_mode = { period = 12, unit = "h" },
    coiot = { enabled = true, peer = "" },
  }
  local STATUS = {
    is_valid = true,
    smoke = false,
    tmp = { value = 22, units = "C", tC = 22, tF = 71.6, is_valid = true },
    bat = { value = 71, voltage = 2.73 },
    act_reasons = { "button" },
    wifi_sta = { ip = "192.0.2.62", rssi = -60 },
    uptime = 3,
    mac = "02000000B032",
  }
  local ACTIONS = {
    actions = {
      fire_detected_url = { { index = 0, enabled = false, urls = {} } },
      fire_gone_url = { { index = 0, enabled = false, urls = {} } },
    },
  }

  local function port()
    for p in pairs(listening) do
      return p
    end
  end

  local nextHandle = 100
  local function call(query, from)
    nextHandle = nextHandle + 1
    local request = "GET /gen1?" .. query .. " HTTP/1.1\r\nHost: 192.0.2.1\r\n\r\n"
    OnServerDataIn(nextHandle, request, from or "192.0.2.62", "4000")
    return sent[nextHandle] and sent[nextHandle]:match("^HTTP/1.1 (%d+)")
  end

  local function proxiedTo(id)
    local out = {}
    for _, p in ipairs(proxied) do
      if p.id == id then
        out[#out + 1] = p.command
      end
    end
    return table.concat(out, ",")
  end

  local ok, err = T.capture(driver.start)

  T.section("a Smoke woken to be added")
  T.truthy("loads and starts", ok, err)
  answer("/shelly$", SHELLY)
  answer("/shelly$", SHELLY)
  answer("/settings$", SETTINGS)
  answer("/status$", STATUS)
  T.eq("connected while awake", Properties["Driver Status"], "Connected")
  T.eq("model", Properties["Model"], "ShellySmoke (Gen1)")
  local smoke = require("lib.bindings"):getDynamicBinding("sensor", "smoke:0")
  T.truthy("a smoke connection", smoke)
  T.truthy("and a temperature one", require("lib.bindings"):getDynamicBinding("measurement", "temperature:0"))
  T.eq("battery read", Variables["Battery"], "71")
  T.eq("no muted state, which it doesn't have", Variables["Smoke Muted"], nil)
  answer("/settings/actions$", ACTIONS)
  local named = {}
  for _ = 1, 2 do
    local set = answer("/settings/actions%?", {})
    named[#named + 1] = set.url:match("name=([%w_]+)")
  end
  table.sort(named)
  T.eq("both fire actions set", named, { "fire_detected_url", "fire_gone_url" })

  T.section("smoke while it sleeps")
  ShimFireTimers()
  answer("/status$", nil, 0)
  T.eq("Sleeping", Properties["Driver Status"], "Sleeping")
  proxied = {}
  T.eq("its fire call answered", call("m=02000000b032&k=" .. KEY .. "&u=C&a=fire_detected_url"), "200")
  T.contains("the connection opens", proxiedTo(smoke.bindingId), "OPENED")
  proxied = {}
  T.eq("its clear call answered", call("m=02000000b032&k=" .. KEY .. "&u=C&a=fire_gone_url"), "200")
  T.contains("and closes", proxiedTo(smoke.bindingId), "CLOSED")

  T.section("a Button1")
  do
    local ADDRESS = "192.0.2.63"
    local shelly = { type = "SHBTN-2", mac = "02000000B033", auth = false, fw = SHELLY.fw }
    local settings = {
      device = { hostname = "shellybutton1-02000000B033", sleep_mode = true },
      sleep_mode = { period = 12, unit = "h" },
      inputs = { { name = "Door" } },
      coiot = { enabled = true, peer = "" },
    }
    local status = {
      inputs = { { input = 0, event = "S", event_cnt = 11 } },
      bat = { value = 71, voltage = 4.1 },
      wifi_sta = { ip = ADDRESS, rssi = -60 },
      uptime = 3,
      mac = shelly.mac,
    }
    local answers = {
      { "/shelly$", shelly },
      { "/settings$", settings },
      { "/status$", status },
      { "/settings/actions", { actions = {} } },
    }
    settle()
    Properties["IP Address"] = ADDRESS
    OPC.IP_Address(ADDRESS)
    serve(answers)
    local link = require("lib.bindings"):getDynamicBinding("button", "input:0")
    T.truthy("set up with its button link", link)
    local function names()
      local out = {}
      for id, event in pairs(ShimEvents()) do
        out[id] = event.name
      end
      return out
    end
    local declared = names()

    for _, how in ipairs(S.STOPS) do
      T.section("its first press after a driver " .. how)
      driver.stop(how)
      local kept = names()
      T.truthy("loads again", T.capture(driver.init))
      T.eq("declares no event before its time", names(), kept)
      ShimLateInit()
      T.eq("then the same ones", names(), declared)
      for _, r in ipairs(requests) do
        if not r.done then
          r.done = true
          r.d:reject({ code = 0, error = "asleep" })
        end
      end
      proxied, fired = {}, {}
      T.eq("its press answered", call("m=02000000b033&k=" .. KEY .. "&a=shortpush_url", ADDRESS), "200")
      T.eq("sends a tap on its link", proxiedTo(link.bindingId), "DO_PUSH,DO_CLICK")
      T.eq("and fires its events", { declared[fired[1]], declared[fired[2]] }, { "Door Pressed", "Door Released" })
      status.inputs[1].event_cnt = status.inputs[1].event_cnt + 1
      serve(answers)
      T.eq("read while awake", Properties["Driver Status"], "Connected")
      T.eq("which doesn't tell the press again", proxiedTo(link.bindingId), "DO_PUSH,DO_CLICK")
      T.eq("nor rename its events", names(), declared)
    end
  end
end

T.section("firmware updated while the driver knows the device")
do
  local a = S.gen1Flood("192.0.2.41", "02000000B011")
  local NEW = a.shelly.fw
  local OLD = "20210429-105003/v1.10.4-g3f94cd7"
  a.shelly.fw = OLD
  a.status.update = { status = "pending", has_update = true, new_version = NEW, old_version = OLD }
  local net = S.start({ a }, { ip = a.ip })
  --- A wake the device tells, and the paths the driver asks in it.
  local function wake()
    net.run(60)
    a.calls, a.awake = {}, true
    net.report(a, "report_url", "temp=20.00&flood=0")
    net.run(5)
    net.sleep(a)
    return table.concat(a.calls, " ")
  end
  net.wake(a, 5)
  T.eq("the one it had", Properties["Firmware"], "1.10.4")
  T.eq("and the one offered", Properties["Firmware Update"], "1.14.0 available")
  T.excludes("a wake before it is updated reads only its status", wake(), "/shelly")
  a.shelly.fw = NEW
  a.status.update = { status = "idle", has_update = false, new_version = NEW, old_version = NEW }
  local asked = wake()
  T.eq("its next wake shows the new one", Properties["Firmware"], "1.14.0")
  T.contains("and reads the rest too", asked, "/shelly /settings")
  T.eq("with no update left", Properties["Firmware Update"], "Up to date")
  T.excludes("and the one after reads only its status again", wake(), "/shelly")

  a.shelly.fw = OLD
  a.status.update = { status = "idle", has_update = false, new_version = OLD, old_version = OLD }
  a.status.bat.value, a.sleepsAt = 12, "^/shelly$"
  wake()
  net.run(60)
  T.eq("a wake that ends before the rest is read keeps what it told", Variables["Battery"], "12")
  T.eq("with the version", Properties["Firmware"], "1.10.4")
  net.stop()
end

T.section("firmware too old for action URLs, updated")
do
  local a = S.gen1Flood("192.0.2.41", "02000000B011")
  local NEW = a.shelly.fw
  local OLD = "20200320-123338/v1.7.0-g8e2a9d2"
  a.shelly.fw = OLD
  a.status.update = { status = "pending", has_update = true, new_version = NEW, old_version = OLD }
  a.settings.coiot.peer = "192.0.2.1:45345"
  local net = S.start({ a }, { ip = a.ip })
  net.wake(a, 5)
  net.run(60)
  T.eq("none is set before", a.actions.report_url[1].urls, {})
  a.shelly.fw = NEW
  a.status.update = { status = "idle", has_update = false, new_version = NEW, old_version = NEW }
  a.awake = true
  T.eq("its next wake is heard", net.coiot(a), true)
  net.run(3)
  net.sleep(a)
  for name, entries in pairs(a.actions) do
    T.contains("and sets its " .. name, tostring(entries[1].urls[1]), "http://192.0.2.1:")
  end
  net.stop()
end

T.section("a Smoke, which calls only for a fire, set to report at each wake")
do
  local a = S.gen1Flood("192.0.2.62", "02000000B032")
  a.shelly.type, a.status.flood, a.status.smoke = "SHSM-01", nil, false
  a.actions = {
    fire_detected_url = { { index = 0, enabled = false, urls = {} } },
    fire_gone_url = { { index = 0, enabled = false, urls = {} } },
  }
  local net = S.start({ a }, { ip = a.ip })
  net.wake(a, 5)
  net.run(60)
  T.eq("its battery as it was set up", Variables["Battery"], "71")
  local low = net.event("sensor", "battery:low")
  a.status.bat.value = 12
  net.wake(a, 5)
  net.run(60)
  T.eq("a wake with no fire isn't noticed", Variables["Battery"], "71")

  net.pick("Device Specific Actions", "Gen1: Use This Controller for Updates")
  net.run(60)
  ExecuteCommand("Refresh_Device", {})
  net.run(500)
  a.calls = {}
  net.wake(a, 3)
  T.eq("picked, then Refresh Device, then woken 8 minutes later", a.settings.coiot.peer, "192.0.2.1:45345")
  T.contains("it is restarted to use it", table.concat(a.calls, " "), "/reboot")
  T.eq("shown", Properties["CoIoT Peer"], "192.0.2.1:45345")
  T.eq("its battery read", { Variables["Battery"], net.count(low) }, { "12", 1 })
  net.run(12 * 3600)
  a.status.bat.value, a.awake = 9, true
  T.eq("each wake after that is heard", net.coiot(a), true)
  net.run(3)
  net.sleep(a)
  T.eq("and its battery read", Variables["Battery"], "9")
  net.stop()
end

T.finish()
