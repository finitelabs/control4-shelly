-- Keeps a battery Shelly reporting while it sleeps: tells the connection to
-- show Sleeping instead of retrying, listens for the device's webhooks, sets
-- them while the device is awake, and feeds what they bring into the same
-- status and event path the WebSocket uses.
--
-- Every webhook carries the driver's key, a random one kept across restarts,
-- and a report without it is refused. One with it is the device's wherever it
-- comes from, so a device that moved to a new address is followed there.

require("drivers-common-public.global.timer")

local log = require("lib.logging")
local persist = require("lib.persist")
local Connection = require("shelly.connection")
local Listener = require("shelly.listener")
local Wake = require("shelly.wake")

--- Persist key for whether the device runs on batteries.
local BATTERY_KEY = "ShellyBattery"

--- Persist key for the listener's port.
local PORT_KEY = "ShellyWebhookPort"

--- Persist key for the ports the device's webhooks may still call, until they are moved.
local OLD_PORTS_KEY = "ShellyWebhookOldPorts"

--- Persist key for the driver's webhook key.
local KEY_KEY = "ShellyWebhookSecret"
-- Where the key was kept unencrypted, read once and moved.
local PLAIN_KEY_KEY = "ShellyWebhookKey"

--- The property that shows and sets the port.
local PORT_PROPERTY = "Webhook Port"

--- Ports tried from the one wanted, when it is taken.
local PORT_TRIES = 5

--- At start, a port the device's webhooks call that is taken is tried again this often, and for this long, before the
--- driver moves to the next free one: after a driver update the controller holds the port a while for the driver it
--- replaced.
local WAIT_S = 5
local WAIT_LIMIT_S = 60
local WAIT_TIMER = "ShellyWebhookPortWait"

--- Driver Status while waiting for that port.
local WAITING = "Waiting for port %d for the webhooks"

--- Driver Status when no port could be opened.
local LISTEN_FAILED = "No free port for the webhooks (tried %d-%d)"

--- @class ShellyBattery
--- @field connection ShellyConnection
--- @field owner integer The driver's device id, which names its webhooks.
--- @field battery boolean Whether the device runs on batteries.
--- @field pending boolean Whether the webhooks wait to be set at the next wake.
--- @field requests integer Counts the times they were asked to be set, so a run that began before the last ask runs again.
--- @field busy boolean Whether setting them is under way.
--- @field failure string|nil What Driver Status shows while no port could be opened.
--- @field waitUntil number|nil When waiting for the port at start ends, in ms; nil when not waiting.
--- @field listener ShellyListener
--- @field serving boolean Whether the listener stays open for a device that doesn't sleep.
--- @field opts table { connection, owner, controllerAddress: fun(): string, deviceAddress: fun(): string, follow: fun(address: string), onFailure: fun(text: string), onOther?: fun(path: string, params: table, address: string): boolean }
local Battery = {}
Battery.__index = Battery

--- @param opts table { connection: ShellyConnection, owner: integer, controllerAddress: fun(): string, deviceAddress: fun(): string, follow: fun(address: string) }
--- @return ShellyBattery battery
function Battery:new(opts)
  local instance = setmetatable({
    opts = opts,
    connection = opts.connection,
    owner = opts.owner,
    battery = false,
    pending = false,
    requests = 0,
    busy = false,
  }, self)
  instance.listener = Listener:new({
    decodeQuery = Wake.decodeQuery,
    allowed = function(params)
      return instance:allowed(params)
    end,
    onRequest = function(path, params, address)
      return instance:request(path, params, address)
    end,
  })
  return instance
end

--- The port the driver picked for this driver, unless one was set.
--- @return integer port
function Battery:port()
  local port = tonumber(persist:get(PORT_KEY))
  if not port then
    port = 40000 + (tonumber(self.owner) or 0) % 10000
    persist:set(PORT_KEY, port)
  end
  return port
end

--- The driver's key, which its webhooks carry; made once and kept.
--- @return string key 32 hex digits.
function Battery:key()
  local key = persist:get(KEY_KEY, nil, true)
  if type(key) == "string" and key:match("^%x+$") then
    return key
  end
  -- A key kept before it was encrypted is the one the device's webhooks already carry.
  key = persist:get(PLAIN_KEY_KEY)
  if type(key) == "string" and key:match("^%x+$") then
    persist:set(KEY_KEY, key, true)
    persist:delete(PLAIN_KEY_KEY)
    return key
  end
  -- Every driver's Lua starts from the same random seed, so seed from what differs between them and over time
  local source = table.concat({
    tostring(C4:UUID("Random")),
    tostring(os.time()),
    tostring(os.clock()),
    tostring(C4:GetTime()),
    tostring(self.owner),
  }, "|")
  local seed = 0
  for i = 1, #source do
    seed = (seed * 31 + source:byte(i)) % 2147483647
  end
  math.randomseed(seed)
  local digits = {}
  for i = 1, 32 do
    digits[i] = string.format("%x", math.random(0, 15))
  end
  key = table.concat(digits)
  persist:set(KEY_KEY, key, true)
  return key
end

--- @return integer[] ports The ports the device's webhooks may still call, besides the driver's.
function Battery:oldPorts()
  local ports = persist:get(OLD_PORTS_KEY, {})
  return type(ports) == "table" and ports or {}
end

--- @private
--- @param ports integer[]
function Battery:_setOldPorts(ports)
  if #ports == 0 then
    persist:delete(OLD_PORTS_KEY)
  else
    persist:set(OLD_PORTS_KEY, ports)
  end
end

--- @return string base The listener's URL, as http://192.0.2.1:41234.
function Battery:base()
  return string.format("http://%s:%d", tostring(self.opts.controllerAddress()), self:port())
end

--- Listen on a port, or the next free one after it, and show the one used. A port other than the one asked for
--- becomes the driver's, and the webhooks move to it at the next wake. The port listened on before stays open until
--- they have moved, since a sleeping device still calls it; when no new port opens, it stays the driver's.
--- @private
--- @param first integer
--- @param wait? boolean At start, wait for the first port a while if it is taken instead of moving.
--- @return boolean ok
function Battery:_listen(first, wait)
  local previous = self.listener.port
  if wait and previous == 0 and not self.listener:start(first) then
    self:_wait(first)
    return false
  end
  local waited = self.waitUntil ~= nil
  if waited then
    self.waitUntil = nil
    CancelTimer(WAIT_TIMER)
  end
  local last = math.min(first + PORT_TRIES - 1, 65535)
  for port = first, last do
    if self.listener:start(port) then
      self.failure = nil
      if port ~= first then
        log:warn("Port %d is taken; the webhooks use port %d", first, port)
      end
      local old = {}
      for _, p in ipairs(self:oldPorts()) do
        if p ~= port and p ~= previous then
          old[#old + 1] = p
        end
      end
      if previous ~= 0 and previous ~= port then
        old[#old + 1] = previous
        self:_request()
      end
      self:_setOldPorts(old)
      if port ~= tonumber(persist:get(PORT_KEY)) then
        persist:set(PORT_KEY, port)
        self:_request()
      end
      UpdateProperty(PORT_PROPERTY, tostring(port))
      if waited and self.battery and not self.connection:isConnected() then
        self.opts.onFailure(Connection.STATUS.SLEEPING)
      end
      return true
    end
  end
  if previous ~= 0 then
    log:warn("Could not listen on ports %d-%d; the webhooks keep port %d", first, last, previous)
    persist:set(PORT_KEY, previous)
    UpdateProperty(PORT_PROPERTY, tostring(previous))
    return false
  end
  self.failure = string.format(LISTEN_FAILED, first, last)
  log:warn("Could not listen for the Shelly's webhooks on ports %d-%d", first, last)
  if not self.connection:isConnected() then
    self.opts.onFailure(self.failure)
  end
  return false
end

--- @private
--- Try the port again every WAIT_S until WAIT_LIMIT_S after it was first found taken, then move to the next free one.
--- @param port integer
function Battery:_wait(port)
  if not self.waitUntil then
    self.waitUntil = C4:GetTime() + WAIT_LIMIT_S * 1000
    log:info("Port %d is taken; trying it again for up to %d s", port, WAIT_LIMIT_S)
  end
  self.failure = string.format(WAITING, port)
  if not self.connection:isConnected() then
    self.opts.onFailure(self.failure)
  end
  SetTimer(WAIT_TIMER, WAIT_S * ONE_SECOND, function()
    if not (self.battery or self.serving) or self.listener.port ~= 0 then
      self.waitUntil = nil
      return
    end
    if self:_listen(port, C4:GetTime() < self.waitUntil) then
      self:setUp()
    end
  end)
end

--- @private
function Battery:_apply(battery)
  self.battery = battery
  self.connection:setSleepy(battery)
  SetPropertyVisible(PORT_PROPERTY, battery)
  if battery then
    UpdateProperty(PORT_PROPERTY, tostring(self:port()))
    if self.listener.port ~= self:port() and not self.waitUntil then
      self:_listen(self:port(), true)
    end
    for _, port in ipairs(self:oldPorts()) do
      self.listener:open(port)
    end
  else
    self.failure = nil
    if not self.serving then
      self.listener:stop()
    end
    self:_setOldPorts({})
  end
end

--- Keep the listener open for a device that doesn't sleep, as for a Gen1 device's action URLs.
--- @param on boolean
--- @return boolean open Whether the listener is open.
function Battery:serve(on)
  self.serving = on == true
  if self.serving and self.listener.port == 0 and not self.waitUntil then
    self:_listen(self:port(), true)
  elseif not self.serving and not self.battery then
    self.listener:stop()
  end
  return self.listener.port ~= 0
end

--- @private
function Battery:_request()
  self.pending = true
  self.requests = self.requests + 1
end

--- Pick up what the driver knew before a restart.
function Battery:restore()
  self:_apply(persist:get(BATTERY_KEY, false) == true)
end

--- The device synced: tell whether it sleeps, and set its webhooks while it is awake.
--- @param conn ShellyConnection
--- @param connected boolean Whether this is a fresh connection.
function Battery:synced(conn, connected)
  local battery = Wake.isBattery(conn.info, conn.config, conn.status)
  if battery ~= self.battery then
    log:info(battery and "The Shelly runs on batteries" or "The Shelly no longer sleeps")
    persist:set(BATTERY_KEY, battery)
    self:_apply(battery)
  end
  if battery and connected then
    self:_request()
  end
  self:setUp()
end

--- A setting changed on the device, such as its profile, which clears its webhooks.
--- @param event table The NotifyEvent event.
function Battery:event(event)
  if self.battery and event.event == "config_changed" then
    self:_request()
  end
end

--- Set the driver's webhooks on the device, if they wait and the device is awake.
function Battery:setUp()
  if not (self.battery and self.pending) or self.busy or not self.connection:isConnected() then
    return
  end
  self.busy = true
  local asked = self.requests
  local conn = self.connection
  local function done(ok)
    self.busy = false
    if not ok then
      return
    end
    if self.requests == asked then
      self.pending = false
      for _, port in ipairs(self:oldPorts()) do
        if port ~= self.listener.port then
          self.listener:close(port)
        end
      end
      self:_setOldPorts({})
    else
      self:setUp()
    end
  end
  local own = conn.setUpReports and conn:setUpReports()
  if own then
    own:next(function()
      done(true)
    end, function(err)
      log:warn("Could not set the Shelly's action URLs, trying at its next wake: %s", tostring(err and err.message))
      done(false)
    end)
    return
  end
  conn
    :call("Webhook.List")
    :next(function(list)
      local key = self:key()
      local wanted = Wake.wanted(conn.status, self.owner, self:base(), key)
      local plan = Wake.plan(list and list.hooks, wanted, self.owner, key)
      for _, want in ipairs(plan.skipped) do
        log:warn("No room on the Shelly for the webhook %s", want.name)
      end
      local steps = {}
      for _, id in ipairs(plan.delete) do
        steps[#steps + 1] = { "Webhook.Delete", { id = id } }
      end
      for _, change in ipairs(plan.update) do
        local want = change.want
        steps[#steps + 1] = {
          "Webhook.Update",
          { id = change.id, cid = want.cid, event = want.event, enable = true, urls = { want.url } },
        }
      end
      for _, want in ipairs(plan.create) do
        steps[#steps + 1] = {
          "Webhook.Create",
          { cid = want.cid, event = want.event, name = want.name, enable = true, urls = { want.url } },
        }
      end
      local function step(i)
        if i > #steps then
          log:debug("The Shelly's webhooks are set")
          return done(true)
        end
        return conn:call(steps[i][1], steps[i][2]):next(function()
          return step(i + 1)
        end)
      end
      return step(1)
    end)
    :next(nil, function(err)
      log:warn("Could not set the Shelly's webhooks, trying at its next wake: %s", tostring(err and err.message))
      done(false)
    end)
end

--- Whether a request carries the driver's key, so comes from a webhook it set.
--- @param params table<string, string>
--- @return boolean allowed
function Battery:allowed(params)
  return type(params) == "table" and params.k == self:key()
end

--- A call with the driver's key from an address other than the device's IP address follows the device there; a
--- device given by host name is left to its name.
--- @param address string Where the call came from.
function Battery:follow(address)
  local current = self.opts.deviceAddress()
  local byAddress = current == "" or current:match("^%d+%.%d+%.%d+%.%d+$")
  if address ~= "" and address ~= current and byAddress then
    log:info("The Shelly reports from %s now; following it", address)
    self.opts.follow(address)
  end
end

--- A webhook arrived from the device, which follows it to a new address.
--- @param path string
--- @param params table<string, string>
--- @param address string Where it came from.
--- @return boolean handled Whether the path is the driver's.
function Battery:request(path, params, address)
  if path ~= Wake.PATH then
    return self.opts.onOther ~= nil and self.opts.onOther(path, params, address) == true
  end
  self:follow(address)
  local report = Wake.parse(params)
  if not report then
    log:debug("Ignored a webhook the driver doesn't read: %s.%s", tostring(params.c), tostring(params.e))
    return true
  end
  log:debug("Webhook %s %s", report.key, report.event.event)
  if report.patch then
    self.connection:apply("NotifyStatus", { [report.key] = report.patch })
  end
  self.connection:apply("NotifyEvent", { events = { report.event } })
  self.connection:wake()
  return true
end

--- The installer set the port.
--- @param value string
function Battery:setPort(value)
  local port = math.floor(tonumber(value) or 0)
  if port < 1024 or port > 65535 then
    if self.battery then
      UpdateProperty(PORT_PROPERTY, tostring(self:port()))
    end
    return
  end
  if port == tonumber(persist:get(PORT_KEY)) and (self.listener.port == port or not self.battery or self.waitUntil) then
    return
  end
  persist:set(PORT_KEY, port)
  if self.battery then
    self:_listen(port)
    self:_request()
    self:setUp()
  end
end

--- The controller says how a server the driver opened stands. One that stops listening moves to the next free port.
--- @param port integer
--- @param status string ONLINE, or why not.
function Battery:serverStatus(port, status)
  if status == "ONLINE" or not self.battery or not self.listener.ports[port] then
    return
  end
  log:warn("Stopped listening on port %d for the Shelly's webhooks: %s", port, tostring(status))
  local current = port == self.listener.port
  self.listener:close(port)
  if not current then
    local old = {}
    for _, p in ipairs(self:oldPorts()) do
      if p ~= port then
        old[#old + 1] = p
      end
    end
    self:_setOldPorts(old)
  elseif self:_listen(port + 1) then
    self:setUp()
  end
end

--- Stop listening.
function Battery:stop()
  CancelTimer(WAIT_TIMER)
  self.waitUntil = nil
  self.listener:stop()
end

return Battery
