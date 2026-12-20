-- What the Shelly suites share. S.driver runs a driver as Director does, through a driver update and a Director
-- restart. S.start gives a network of fake Shellys with a fresh controller and Shelly driver on it, for a test that
-- plays more than one Shelly or lets one sleep and wake: each answers only while awake, keeps the webhooks or action
-- URLs the driver gives it, and calls them itself.

local T = require("testlib")
local freshController = require("fresh_controller")

local S = {}

--- A driver in a test, in the Lua VM Director gave it.
--- @class DriverRun
--- @field init fun() Director loads the driver's file and calls its OnDriverInit. Raises what either raises.
--- @field start fun() The same, then its OnDriverLateInit.
--- @field stop fun(how: DriverStop) The driver ends, and a new Lua VM waits for init or start.

--- Why a driver ends, which says what Director has for the next one. Both lose everything in the Lua VM but what the
--- driver saved, as C4:Persist* keeps it.
---
--- "update": a driver update. Director tells the driver, and keeps its variables, events, bindings and their
--- connections.
--- "restart": a Director restart, as by a power cut: nothing tells the driver. Its variables, events and dynamic
--- bindings go. The connections stay in the project, and Director tells the next one's bind handlers of them between
--- OnDriverInit and OnDriverLateInit.
--- @alias DriverStop "update"|"restart"

--- Both, for a case that is the same through either.
--- @type DriverStop[]
S.STOPS = { "update", "restart" }

--- A driver to run, with a virtual clock already made where the test uses one.
--- @param folder string Its folder in drivers/.
--- @param fakes? fun() Puts the test's own in place of what the driver's modules do. Called now, and in each new Lua
--- VM.
--- @param build? string "oss", the default, or "drivercentral".
--- @return DriverRun
function S.driver(folder, fakes, build)
  assert(not package.loaded["lib.utils"], "S.driver comes before anything that loads the driver's modules")
  fakes = fakes or function() end
  local F = require("c4_fixtures")
  local path = F.repoRoot() .. "/drivers/" .. folder .. "/driver.lua"
  -- A virtual clock's, which the next Lua VM is to have too.
  local onTimerError, onRejection = ON_TIMER_ERROR, ON_UNHANDLED_REJECTION
  local directorStarts = false
  local driver = {}

  --- Director tells the bind handlers of the connections it has for the bindings the driver made again.
  local function tellBound()
    local me, made = C4:GetDeviceID(), {}
    for _, binding in ipairs(C4:GetBindingsByDevice(me).bindings) do
      made[binding.bindingid] = true
    end
    for _, c in ipairs(TableDeepCopy(ShimConnections())) do
      if c.provider == me and made[c.providerBinding] then
        OnBindingChanged(c.providerBinding, c.class, true, c.consumer, c.consumerBinding)
      elseif c.consumer == me and made[c.consumerBinding] then
        OnBindingChanged(c.consumerBinding, c.class, true, c.provider, c.providerBinding)
      end
    end
  end

  function driver.init()
    F.dofileBuild(path, build or "oss")
    OnDriverInit()
    if directorStarts then
      directorStarts = false
      tellBound()
    end
  end

  function driver.start()
    driver.init()
    ShimLateInit()
  end

  function driver.stop(how)
    if how == "update" then
      if OnDriverDestroyed then
        OnDriverDestroyed()
      end
      ShimUpdateDriver()
    else
      assert(how == "restart", how)
      directorStarts = true
      ShimRestartDirector()
      ShimResetEvents()
      local made = ShimDynamicBindings()
      for id in pairs(made) do
        made[id] = nil
      end
    end
    ShimResetServers()
    KillAllTimers()
    freshController(true)
    ON_TIMER_ERROR, ON_UNHANDLED_REJECTION = onTimerError, onRejection
    fakes()
  end

  fakes()
  return driver
end

--- What Director has of the driver: the name under each id, which is what programming and the project's connections go
--- by. A connection is to be back by the end of OnDriverInit, or Director drops those it consumes.
--- @return { variables: table<integer, string>, events: table<integer, string>, connections: table<integer, string> }
function S.declared()
  local out = { variables = {}, events = {}, connections = {} }
  for id, variable in pairs(C4:GetDeviceVariables(C4:GetDeviceID())) do
    out.variables[tonumber(id)] = variable.name
  end
  for id, event in pairs(ShimEvents()) do
    out.events[id] = event.name
  end
  for id, binding in pairs(ShimDynamicBindings()) do
    out.connections[id] = binding.name
  end
  return out
end

--- Run a function while pairs() gives every table with text keys backwards, so nothing comes out in order by chance.
--- @param fn fun()
function S.backwards(fn)
  local forwards = pairs
  function pairs(t)
    local keys = {}
    for k in forwards(t) do
      if type(k) ~= "string" then
        return forwards(t)
      end
      keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b)
      return a > b
    end)
    local i = 0
    return function()
      i = i + 1
      if keys[i] ~= nil then
        return keys[i], t[keys[i]]
      end
    end
  end
  local ok, err = pcall(fn)
  pairs = forwards
  assert(ok, err)
end

--- For a suite that makes one of the driver's objects again rather than the driver: lib.persist forgets what it has
--- read and written, so the new object reads what was saved, as it does in a new Lua VM.
function S.freshPersist()
  local persist = require("lib.persist")
  persist:flush()
  ShimPersistLand()
  persist._persist = {}
end

local CONTROLLER = "192.0.2.1"

local realPrint, realTime = print, os.time

--- How much of the driver's clock passes between two looks at what it asked the network.
local STEP_MS = 100

--- @class FakeShelly
--- @field ip string
--- @field awake boolean
--- @field info table|nil A Gen2 or later Shelly's Shelly.GetDeviceInfo.
--- @field config table|nil
--- @field status table
--- @field hooks table[]|nil Its webhooks.
--- @field shelly table|nil A Gen1 Shelly's /shelly.
--- @field settings table|nil Its /settings.
--- @field actions table|nil Its /settings/actions' actions.
--- @field calls string[] The methods, or the paths and queries, it was asked, in order.
--- @field sleepsAt string|nil A pattern: asked a call or path like it, the Shelly falls asleep instead of answering.
--- @field sleepsAfter integer|nil How many such it answers first.
--- @field refuses string|nil A pattern: a path like it gets an error from a Gen1 Shelly.
--- @field ignores string|nil A pattern: an action set by a path like it stays as it is, though the answer is no error.
--- @field encrypted boolean|nil It takes only encrypted connections: each plain one is redirected to HTTPS.
--- @field onAsked (fun(target: string))|nil Called as a Gen1 Shelly is asked a path, before it answers.

--- A Gen2 or later Shelly.
--- @param fields table { ip, info, config, status }
--- @return FakeShelly
function S.gen2(fields)
  fields.hooks, fields.calls, fields.nextHook, fields.awake = fields.hooks or {}, {}, 1, fields.awake == true
  return fields
end

--- A Gen1 Shelly.
--- @param fields table { ip, shelly, settings, status, actions }
--- @return FakeShelly
function S.gen1(fields)
  fields.calls, fields.awake = {}, fields.awake == true
  fields.actions = fields.actions or {}
  return fields
end

--- An H&T Gen3, which sleeps.
--- @param ip string
--- @param mac string
--- @param tC number
--- @return FakeShelly
function S.ht(ip, mac, tC)
  return S.gen2({
    ip = ip,
    info = { id = "shellyhtg3-" .. mac:lower(), mac = mac, gen = 3, app = "HTG3", ver = "1.6.0" },
    config = { ["temperature:0"] = { id = 0 }, ["devicepower:0"] = { id = 0 }, sys = {} },
    status = {
      ["temperature:0"] = { id = 0, tC = tC, tF = tC * 1.8 + 32 },
      ["devicepower:0"] = { id = 0, battery = { V = 3.0, percent = 90 }, external = { present = false } },
      wifi = { rssi = -58, sta_ip = ip },
      sys = { uptime = 3 },
    },
  })
end

--- A Flood Gen4, which sleeps.
--- @param ip string
--- @param mac string
--- @return FakeShelly
function S.flood(ip, mac)
  return S.gen2({
    ip = ip,
    info = { id = "shellyfloodsg4-" .. mac:lower(), mac = mac, gen = 4, app = "FloodSensorG4", ver = "1.8.99" },
    config = {
      ["flood:0"] = { id = 0, alarm_mode = "normal", report_holdoff = 0 },
      ["devicepower:0"] = { id = 0 },
      sys = {},
    },
    status = {
      ["flood:0"] = { id = 0, alarm = false, mute = false },
      ["devicepower:0"] = { id = 0, battery = { V = 3.0, percent = 90 }, external = { present = false } },
      wifi = { rssi = -60, sta_ip = ip },
      sys = { uptime = 3 },
    },
  })
end

--- A powered Plus 1.
--- @param ip string
--- @param mac string
--- @return FakeShelly
function S.plus1(ip, mac)
  return S.gen2({
    ip = ip,
    awake = true,
    info = { id = "shellyplus1-" .. mac:lower(), mac = mac, gen = 2, app = "Plus1", ver = "1.4.4" },
    config = { ["switch:0"] = { id = 0 }, sys = {} },
    status = {
      ["switch:0"] = { id = 0, output = false },
      wifi = { rssi = -50, sta_ip = ip },
      sys = { uptime = 1000, restart_required = false, available_updates = {} },
    },
  })
end

local FW = "20230913-112003/v1.14.0-gcb84623"

--- A powered Gen1 Shelly 1.
--- @param ip string
--- @param mac string
--- @return FakeShelly
function S.shelly1(ip, mac)
  return S.gen1({
    ip = ip,
    awake = true,
    shelly = { type = "SHSW-1", mac = mac, auth = false, fw = FW },
    settings = {
      device = { hostname = "shelly1-" .. mac },
      relays = { { btn_type = "toggle" } },
      coiot = { enabled = true, peer = "" },
    },
    status = {
      relays = { { ison = false } },
      inputs = { { input = 0, event = "", event_cnt = 0 } },
      wifi_sta = { ip = ip, rssi = -50 },
      uptime = 1000,
      mac = mac,
    },
    actions = {
      out_on_url = { { index = 0, enabled = false, urls = {} } },
      out_off_url = { { index = 0, enabled = false, urls = {} } },
    },
  })
end

--- A Gen1 Flood, which sleeps.
--- @param ip string
--- @param mac string
--- @return FakeShelly
function S.gen1Flood(ip, mac)
  return S.gen1({
    ip = ip,
    shelly = { type = "SHWT-1", mac = mac, auth = false, fw = FW },
    settings = {
      device = { hostname = "shellyflood-" .. mac, sleep_mode = true },
      sensors = { temperature_threshold = 1, temperature_unit = "C" },
      sleep_mode = { period = 24, unit = "h" },
      coiot = { enabled = true, peer = "" },
    },
    status = {
      is_valid = true,
      flood = false,
      tmp = { value = 22, units = "C", tC = 22, tF = 71.6, is_valid = true },
      bat = { value = 71, voltage = 2.73 },
      wifi_sta = { ip = ip, rssi = -60 },
      uptime = 3,
      mac = mac,
    },
    actions = {
      report_url = { { index = 0, enabled = false, urls = {} } },
      flood_detected_url = { { index = 0, enabled = false, urls = {} } },
      flood_gone_url = { { index = 0, enabled = false, urls = {} } },
    },
  })
end

--- What a search of the network shows of a Shelly, for net.found.
--- @param device FakeShelly
--- @return ShellyFound
function S.found(device)
  local info = device.info or { mac = device.shelly.mac, gen = 1, id = device.settings.device.hostname }
  local mac = info.mac:lower()
  return { key = mac, id = info.id:lower(), mac = mac, ip = device.ip, port = 80, gen = info.gen, app = info.app }
end

--- Start a fresh Shelly driver on a controller whose network has these Shellys.
--- @param devices FakeShelly[]
--- @param opts? table { id?: integer The driver's device id. ip?: string Its IP Address. controller?: fun() Called
--- before the driver loads, to change what the controller does. build?: string As S.driver takes it. }
--- @return table net
function S.start(devices, opts)
  opts = opts or {}
  freshController()
  local F = require("c4_fixtures")
  local JSON = require("JSON")
  local deferred = require("deferred")

  local net = { devices = devices, found = {}, fired = {}, proxied = {}, hidden = {}, lists = {}, printed = {} }
  -- The ports the driver listens on, those something else holds, and those whose holder the controller reports late.
  net.listening, net.held, net.heldLate = {}, {}, {}
  -- Those it listens for CoIoT on, and how many datagrams were sent.
  net.udp, net.datagrams = {}, 0
  local clock = F.virtualClock()
  net.clock = clock
  local started = realTime()
  os.time = function(t)
    return t and realTime(t) or started + math.floor(clock.now() / 1000)
  end

  local function search()
    local copy = {}
    for i, device in ipairs(net.found) do
      copy[i] = device
    end
    return deferred.new():resolve(copy)
  end

  local function at(host)
    for _, device in ipairs(net.devices) do
      if device.awake and device.ip == host then
        return device
      end
    end
  end

  -- The WebSockets, each open to the Shelly it reached.
  local sockets = {}
  local Socket = {}
  Socket.__index = Socket
  function Socket:SetEstablishedFunction(f)
    self.onEstablished = f
  end
  function Socket:SetProcessMessageFunction(f)
    self.onMessage = f
  end
  function Socket:SetOfflineFunction() end
  function Socket:parseHTTPPacket() end
  function Socket:SetClosedByRemoteFunction(f)
    self.onClosed = f
  end
  function Socket:Start()
    self.started = true
  end
  function Socket:Send(text)
    self.queue[#self.queue + 1] = JSON:decode(text)
  end
  function Socket:delete(onComplete)
    self.deleted = true
    if onComplete then
      onComplete()
    end
  end

  -- How many HTTP requests the driver sent, and those under way. One to an address where nothing is awake fails once its time is up.
  net.sent = 0
  local requests = {}

  -- The controller closes what the driver before had open, and nothing answers what it had asked.
  local driver = S.driver("shelly", function()
    sockets, requests, net.listening, net.udp = {}, {}, {}, {}
    package.loaded["drivers-common-public.module.websocket"] = {
      new = function(_, url)
        local s = setmetatable({ host = url:match("^wss?://([^/:]+)"), url = url, queue = {}, buf = "" }, Socket)
        sockets[#sockets + 1] = s
        return s
      end,
    }
    package.loaded["lib.http"] = {
      get = function(_, url, _, options)
        net.sent = net.sent + 1
        local d = deferred.new()
        local wait = (options and options.timeout or 10) * 1000
        local checked = not options or options.ssl_verify_peer ~= false
        requests[#requests + 1] = { url = url, d = d, expires = clock.now() + wait, checked = checked }
        return d
      end,
    }
    local Discovery = require("shelly.discovery")
    Discovery.search = search
    Discovery.openUdp = function()
      return nil
    end
  end, opts.build)
  -- For a test that ends and loads several drivers at once.
  net.driver = driver

  --- Answer a Gen2 or later Shelly's call.
  local function rpc(device, method, params)
    device.calls[#device.calls + 1] = method
    if device.answers and device.answers[method] then
      return device.answers[method](params)
    elseif method == "Shelly.GetDeviceInfo" then
      return device.info
    elseif method == "Shelly.GetConfig" then
      return device.config
    elseif method == "Shelly.GetStatus" then
      return device.status
    elseif method == "Webhook.List" then
      return { hooks = device.hooks, rev = 1 }
    elseif method == "Webhook.Create" then
      if #device.hooks >= 10 then
        return nil, { code = -108, message = "too many webhooks" }
      end
      device.nextHook = device.nextHook + 1
      params.id = device.nextHook
      device.hooks[#device.hooks + 1] = params
      return { id = params.id, rev = 2 }
    elseif method == "Webhook.Update" or method == "Webhook.Delete" then
      for i, hook in ipairs(device.hooks) do
        if hook.id == params.id then
          if method == "Webhook.Delete" then
            table.remove(device.hooks, i)
          else
            for name, value in pairs(params) do
              hook[name] = value
            end
          end
          return { rev = 2 }
        end
      end
      return nil, { code = -105, message = "not found" }
    elseif method == "Flood.SetConfig" then
      for name, value in pairs(params.config) do
        device.config["flood:" .. params.id][name] = value
      end
      return { restart_required = false }
    end
    return nil, { code = 404, message = "No handler for " .. method }
  end

  --- Answer a request to a Shelly's web server.
  local function web(device, target)
    local path, query = target:match("^([^?]*)%??(.*)$")
    if path == "/shelly" and device.info then
      return device.info
    elseif device.info then
      return nil
    end
    device.calls[#device.calls + 1] = target
    if device.onAsked then
      device.onAsked(target)
    end
    if device.refuses and target:find(device.refuses) then
      return nil
    elseif path == "/shelly" then
      return device.shelly
    elseif path == "/status" then
      return device.status
    elseif path == "/ota" then
      return device.ota or {}
    elseif path == "/settings" then
      local peer = URLDecode(query, true):match("coiot_peer=([^&]+)")
      device.settings.coiot.peer = peer or device.settings.coiot.peer
      return device.settings
    elseif path == "/settings/actions" then
      local name, index = query:match("name=([%w_]+)"), tonumber(query:match("index=(%d+)"))
      if name and not (device.ignores and target:find(device.ignores)) then
        for _, entry in ipairs(device.actions[name]) do
          if entry.index == index then
            entry.enabled, entry.urls = true, {}
            for url in query:gmatch("urls%[%]=([^&]*)") do
              entry.urls[#entry.urls + 1] = URLDecode(url, true)
            end
          end
        end
      end
      return { actions = device.actions }
    end
    local turn = path:match("^/relay/0$") and query:match("turn=(%a+)")
    if turn then
      device.status.relays[1].ison = turn == "on"
      return device.status.relays[1]
    end
    return {}
  end

  --- Whether a Shelly falls asleep at what it is asked.
  local function dozes(device, what)
    local dozed = device.sleepsAt ~= nil and what:find(device.sleepsAt) ~= nil
    if dozed and (device.sleepsAfter or 0) > 0 then
      device.sleepsAfter, dozed = device.sleepsAfter - 1, false
    end
    if dozed then
      device.awake, device.sleepsAt = false, nil
    end
    return dozed
  end

  --- Carry what the driver asked to the Shellys and back, until it asks nothing more.
  function net.pump()
    local busy = true
    while busy do
      busy = false
      for _, s in ipairs(sockets) do
        local device = not s.deleted and s.started and at(s.host)
        if device and device.encrypted and s.url:match("^ws:") then
          busy = true
          s.buf = "HTTP/1.1 307 Temporary Redirect\r\nLocation: https://"
            .. s.host
            .. "/rpc\r\nConnection: close\r\n\r\n"
          s:parseHTTPPacket()
          s.buf = ""
          s.onClosed(s)
        elseif device and device.info and not s.device then
          s.device, busy = device, true
          s.onEstablished(s)
        end
        while s.device and not s.deleted and s.queue[1] do
          local call = table.remove(s.queue, 1)
          if call.method and dozes(s.device, call.method) then
            s.onClosed(s)
          elseif call.method then
            local result, failure = rpc(s.device, call.method, call.params)
            s.onMessage(s, JSON:encode({ id = call.id, src = "dev", result = result, error = failure }))
            busy = true
          end
        end
      end
      for i = #sockets, 1, -1 do
        if sockets[i].deleted then
          table.remove(sockets, i)
        end
      end
      local asked = requests
      requests = {}
      for _, r in ipairs(asked) do
        local host, target = r.url:match("^http://([^/]+)(.*)$")
        local device = at(host)
        -- One the Shelly fell asleep at is lost, though it wakes again.
        r.lost = r.lost or (device and dozes(device, target))
        device = not r.lost and device or nil
        -- The controller follows an encrypted one's redirect to HTTPS itself, and refuses the Shelly's own certificate.
        local refused = device and device.encrypted and r.checked
        local body = device and not refused and web(device, target)
        if body then
          busy = true
          r.d:resolve({ code = 200, body = JSON:encode(body) })
        elseif device or clock.now() >= r.expires then
          busy = true
          local code = device and not refused and 404 or 0
          r.d:reject({ code = code, error = refused and "SSL" or device and "HTTP 404" or "timeout" })
        else
          requests[#requests + 1] = r
        end
      end
    end
  end

  --- Let time pass.
  --- @param seconds number
  function net.run(seconds)
    local stop = clock.now() + seconds * 1000
    net.pump()
    while clock.now() < stop do
      clock.run(math.min(STEP_MS, stop - clock.now()))
      net.pump()
    end
  end

  -- The controller's servers; a Shelly's call reaches only an open one.
  local handle = 0
  function C4:CreateServer(port, _, udp)
    if udp then
      net.udp[port] = true
      return true
    elseif net.held[port] then
      return false, "Address already in use"
    elseif net.heldLate[port] then
      clock.at(1, function()
        OnServerStatusChanged(port, "OFFLINE")
      end)
      return true
    end
    net.listening[port] = true
    return true
  end
  function C4:DestroyServer(port)
    net.listening[port], net.udp[port] = nil, nil
  end

  --- @return integer[] ports The ports the driver listens on, in order.
  function net.ports()
    local ports = {}
    for port in pairs(net.listening) do
      ports[#ports + 1] = port
    end
    table.sort(ports)
    return ports
  end

  --- The controller stops a server of the driver's, as when another service takes its port.
  --- @param port integer
  function net.offline(port)
    net.listening[port] = nil
    OnServerStatusChanged(port, "OFFLINE")
    net.pump()
  end
  function C4:ServerSend(client, data)
    net.answer = client == handle and data:match("^HTTP/1.1 (%d+)") or nil
  end
  function C4:ServerCloseClient() end
  function C4:GetControllerNetworkAddress()
    return CONTROLLER
  end
  function C4:GetDeviceID()
    return opts.id or 345
  end
  function C4:FireEventByID(id)
    net.fired[#net.fired + 1] = id
  end
  -- No event has programming, so the driver may drop one.
  function C4:GetCodeItems()
    return { codeitems = {} }
  end
  function C4:SendToProxy(id, command)
    net.proxied[#net.proxied + 1] = { id = id, command = command }
  end
  function C4:UpdateProperty(name, value)
    Properties[name] = value
  end
  function C4:SetPropertyAttribs(name, attrib)
    net.hidden[name] = attrib == 1
  end
  function C4:UpdatePropertyList(name, list)
    net.lists[name] = list
  end

  --- Call a URL from an address, as a Shelly does.
  --- @param from string
  --- @param url string
  --- @return string|nil code The driver's answer; nil when nothing listens there.
  function net.call(from, url)
    local host, port, target = url:match("^http://([^/:]+):(%d+)(/.*)$")
    if host ~= CONTROLLER or not net.listening[tonumber(port)] then
      return nil
    end
    handle, net.answer = handle + 1, nil
    OnServerDataIn(handle, "GET " .. target .. " HTTP/1.1\r\nHost: x\r\n\r\n", from, port)
    return net.answer
  end

  --- A Shelly calls each of its webhooks, or action URLs, for an event.
  --- @param device FakeShelly
  --- @param event string The webhook's event, as temperature.change, or the action's name.
  --- @param readings? table<string, any>|string The event's readings, or what a Gen1 Shelly adds to its URL.
  --- @return string|nil code The driver's last answer; nil when no call reached it.
  function net.report(device, event, readings)
    local code
    for _, hook in ipairs(device.hooks or {}) do
      if hook.event == event and hook.enable ~= false then
        for _, url in ipairs(hook.urls) do
          local filled = url:gsub("%${ev%.(%w+)}", function(name)
            return tostring((readings or {})[name])
          end)
          code = net.call(device.ip, filled) or code
        end
      end
    end
    for _, entry in ipairs(device.actions and device.actions[event] or {}) do
      for _, url in ipairs(entry.enabled and entry.urls or {}) do
        code = net.call(device.ip, url .. (readings and "?" .. readings or "")) or code
      end
    end
    return code
  end

  --- A Gen1 Shelly sends its CoIoT peer a datagram, as at each wake.
  --- @param device FakeShelly
  --- @return boolean heard Whether the driver listens there.
  function net.coiot(device)
    local port = tonumber(device.settings.coiot.peer:match(":(%d+)$"))
    if not (port and net.udp[port]) then
      return false
    end
    net.datagrams = net.datagrams + 1
    local payload = JSON:encode({ G = { { 0, 9103, net.datagrams } } })
    OnServerDataIn(0, "\80\30\0\0\255" .. payload, device.ip, "5683", "shelly-coiot")
    net.pump()
    return true
  end

  --- A Shelly wakes for a while, then sleeps again.
  --- @param device FakeShelly
  --- @param seconds? number 3 when not given.
  function net.wake(device, seconds)
    device.awake = true
    net.run(seconds or 3)
    net.sleep(device)
  end

  --- A Shelly goes to sleep, or loses power.
  --- @param device FakeShelly
  function net.sleep(device)
    device.awake = false
    for _, s in ipairs(sockets) do
      if s.device == device and not s.deleted then
        s.onClosed(s)
      end
    end
    net.pump()
  end

  --- A Gen2 or later Shelly sends a notification on its open connection.
  --- @param device FakeShelly
  --- @param method string
  --- @param params table
  function net.notify(device, method, params)
    for _, s in ipairs(sockets) do
      if s.device == device and not s.deleted then
        s.onMessage(s, JSON:encode({ src = "dev", method = method, params = params }))
      end
    end
  end

  --- Set a property as Composer does.
  --- @param name string
  --- @param value string
  function net.pick(name, value)
    Properties[name] = value
    OnPropertyChanged(name)
    net.pump()
  end

  --- Pick a Shelly in Device.
  --- @param device FakeShelly
  function net.pickDevice(device)
    net.found = { S.found(device) }
    net.pick("Device", " --  Refresh List")
    for item in (net.lists["Device"] or ""):gmatch("[^,]+") do
      if item:find("(" .. device.ip .. ")", 1, true) then
        net.pick("Device", item)
        return
      end
    end
    error("not listed in Device: " .. device.ip)
  end

  --- @param id integer
  --- @return integer count How often an event fired.
  function net.count(id)
    local count = 0
    for _, each in ipairs(net.fired) do
      count = count + (each == id and 1 or 0)
    end
    return count
  end

  --- @param namespace string
  --- @param key string
  --- @return integer|nil id An event the driver made.
  function net.event(namespace, key)
    return Select(require("lib.events"):getEvents(), namespace, key, "eventId")
  end

  --- The last command a connection was sent.
  --- @param namespace string
  --- @param key string
  --- @return string|nil command
  function net.told(namespace, key)
    local binding = require("lib.bindings"):getDynamicBinding(namespace, key)
    for i = #net.proxied, 1, -1 do
      if binding and net.proxied[i].id == binding.bindingId then
        return net.proxied[i].command
      end
    end
  end

  --- End the test of this network, failing on any error a timer or promise swallowed.
  function net.stop()
    print, os.time = realPrint, realTime
    T.eq("with no error on the way", clock.errors, {})
    clock.restore()
  end

  local root = F.repoRoot()
  local xml = assert(io.open(root .. "/drivers/shelly/driver.xml")):read("*a")
  F.seedProperties(xml)
  F.answerConfig(xml)
  Properties["IP Address"] = opts.ip or ""
  Properties["Automatic Updates"] = "Off"
  Properties["Log Level"] = "4 - Debug"
  Properties["Log Mode"] = "Print"
  ShimPersistLater(false)
  if opts.controller then
    opts.controller()
  end
  print = function(...)
    net.printed[#net.printed + 1] = table.concat({ ... }, " ")
  end
  local function load()
    T.truthy("the driver loads and starts", pcall(driver.start))
    net.pump()
  end

  --- The driver ends and loads again.
  --- @param how DriverStop
  --- @param meanwhile? fun() What happens before it loads again.
  function net.restart(how, meanwhile)
    driver.stop(how)
    if meanwhile then
      meanwhile()
    end
    load()
  end

  load()
  return net
end

return S
