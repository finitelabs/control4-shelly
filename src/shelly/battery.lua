-- Keeps a battery Shelly reporting while it sleeps: tells the connection to
-- show Sleeping instead of retrying, listens for the device's webhooks, sets
-- them while the device is awake, and feeds what they bring into the same
-- status and event path the WebSocket uses.

local log = require("lib.logging")
local persist = require("lib.persist")
local Listener = require("shelly.listener")
local Wake = require("shelly.wake")

--- Persist key for whether the device runs on batteries.
local BATTERY_KEY = "ShellyBattery"

--- Persist key for the listener's port.
local PORT_KEY = "ShellyWebhookPort"

--- The property that shows and sets the port.
local PORT_PROPERTY = "Webhook Port"

--- Ports tried from the one wanted, when it is taken.
local PORT_TRIES = 5

--- Connection Status when no port could be opened.
local LISTEN_FAILED = "No free port for the webhooks (tried %d-%d)"

--- @class ShellyBattery
--- @field connection ShellyConnection
--- @field owner integer The driver's device id, which names its webhooks.
--- @field battery boolean Whether the device runs on batteries.
--- @field pending boolean Whether the webhooks wait to be set at the next wake.
--- @field requests integer Counts the times they were asked to be set, so a run that began before the last ask runs again.
--- @field busy boolean Whether setting them is under way.
--- @field failure string|nil What Connection Status shows while no port could be opened.
--- @field listener ShellyListener
--- @field opts table { connection, owner, controllerAddress: fun(): string, deviceAddress: fun(): string }
local Battery = {}
Battery.__index = Battery

Battery.PORT_PROPERTY = PORT_PROPERTY
Battery.PORT_TRIES = PORT_TRIES

--- @param opts table { connection: ShellyConnection, owner: integer, controllerAddress: fun(): string, deviceAddress: fun(): string }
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
    allowed = function(address)
      return instance:allowed(address)
    end,
    onRequest = function(path, params)
      return instance:request(path, params)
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

--- @return string base The listener's URL, as http://192.0.2.1:41234.
function Battery:base()
  return string.format("http://%s:%d", tostring(self.opts.controllerAddress()), self:port())
end

--- Listen on a port, or the next free one after it, and show the one used. A port other than the one asked for
--- becomes the driver's, and the webhooks move to it at the next wake.
--- @private
--- @param first integer
--- @return boolean ok
function Battery:_listen(first)
  local last = math.min(first + PORT_TRIES - 1, 65535)
  for port = first, last do
    if self.listener:start(port) then
      self.failure = nil
      if port ~= tonumber(persist:get(PORT_KEY)) then
        log:warn("Port %d is taken; the webhooks use port %d", first, port)
        persist:set(PORT_KEY, port)
        self:_request()
      end
      UpdateProperty(PORT_PROPERTY, tostring(port))
      return true
    end
  end
  self.failure = string.format(LISTEN_FAILED, first, last)
  log:warn("Could not listen for the Shelly's webhooks on ports %d-%d", first, last)
  if not self.connection:isConnected() then
    UpdateProperty("Connection Status", self.failure)
  end
  return false
end

--- @private
function Battery:_apply(battery)
  self.battery = battery
  self.connection:setSleepy(battery)
  SetPropertyVisible(PORT_PROPERTY, battery)
  if battery then
    UpdateProperty(PORT_PROPERTY, tostring(self:port()))
    if self.listener.port ~= self:port() then
      self:_listen(self:port())
    end
  else
    self.failure = nil
    self.listener:stop()
  end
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
    else
      self:setUp()
    end
  end
  conn
    :call("Webhook.List")
    :next(function(list)
      local plan = Wake.plan(list and list.hooks, Wake.wanted(conn.status, self.owner, self:base()), self.owner)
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

--- Whether a request comes from the device.
--- @param address string
--- @return boolean allowed
function Battery:allowed(address)
  if address == "" then
    return false
  end
  local wifi = self.connection.status and self.connection.status.wifi
  return address == self.opts.deviceAddress() or (type(wifi) == "table" and address == wifi.sta_ip)
end

--- A webhook arrived from the device.
--- @param path string
--- @param params table<string, string>
--- @return boolean handled Whether the path is the driver's.
function Battery:request(path, params)
  if path ~= Wake.PATH then
    return false
  end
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
  if port == tonumber(persist:get(PORT_KEY)) and (self.listener.port == port or not self.battery) then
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
  if status == "ONLINE" or not self.battery or port ~= self.listener.port then
    return
  end
  log:warn("Stopped listening on port %d for the Shelly's webhooks: %s", port, tostring(status))
  self.listener:stop()
  if self:_listen(port + 1) then
    self:setUp()
  end
end

--- Stop listening.
function Battery:stop()
  self.listener:stop()
end

return Battery
