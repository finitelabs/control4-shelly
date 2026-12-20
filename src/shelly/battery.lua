-- Keeps a battery Shelly reporting while it sleeps: tells the connection to
-- show Sleeping instead of retrying, listens for the device's webhooks, sets
-- them while the device is awake, and feeds what they bring into the same
-- status and event path the WebSocket uses.
--
-- Every webhook carries the driver's key, a random one kept across restarts,
-- and a report without it is refused. It also names the device it was set on,
-- as a Shelly the driver was pointed at before keeps its webhooks and goes on
-- calling them. A report that names the driver's device is its own wherever it
-- comes from, so a device that moved to a new address is followed there.

require("lib.utils")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

local log = require("lib.logging")
local persist = require("lib.persist")
local Discovery = require("shelly.discovery")
local Listener = require("shelly.listener")
local Wake = require("shelly.wake")

--- Persist key for whether the device runs on batteries.
local BATTERY_PERSIST_KEY = "ShellyBattery"

--- Persist key for the listener's port; the driver's own one, for a device that doesn't sleep.
local PORT_PERSIST_KEY = "ShellyWebhookPort"

--- Persist key for the ports the device's webhooks may still call, until they are moved.
local OLD_PORTS_PERSIST_KEY = "ShellyWebhookOldPorts"

--- Persist key for the port to take back: the one the device's webhooks call while the driver listens on another.
local RECLAIM_PERSIST_KEY = "ShellyWebhookCalledPort"

--- Persist key for the port last put in the device's webhooks while they weren't all set yet.
local GIVEN_PERSIST_KEY = "ShellyWebhookGivenPort"

--- Persist key for whether this controller says when a server it opened listens.
local CONFIRMS_PERSIST_KEY = "ShellyServerConfirms"

--- Persist key for whether the device's webhooks were ever all set, so it calls the driver when it wakes.
local CALLS_PERSIST_KEY = "ShellyCallsDriver"

--- Persist key for the driver's webhook key.
local SECRET_PERSIST_KEY = "ShellyWebhookSecret"

--- Persist key for whether the device had no room for one of the driver's webhooks or action URLs when they were last
--- set.
local NO_ROOM_PERSIST_KEY = "ShellyWebhookNoRoom"

--- Persist key for when the device was last heard from, as os.time().
local LAST_HEARD_PERSIST_KEY = "ShellyLastHeard"

--- The property that shows and sets the port.
local PORT_PROPERTY = "Webhook Port"

--- The property that shows when the device was last heard from, and what it shows until then.
local LAST_HEARD_PROPERTY = "Last Heard"
local LAST_HEARD_FORMAT = "%Y-%m-%d %H:%M"
local NEVER_HEARD = "Never"

--- Ports tried from the one wanted, when it is taken.
local PORT_TRIES = 5

--- Seconds between tries to listen again on a port the device's webhooks still call: a driver that restarts, as for
--- an update, may find its own port still held for 15-20 s by the driver it replaces.
local RETRY_S = 15
local RETRY_TIMER = "ShellyWebhookPortRetry"

--- The longest between tries to move a powered device's URLs to the driver's own port: twice as long each time, as the
--- device may refuse them for good.
local MOVE_RETRY_CAP_S = 3600

--- Driver Status when no port could be opened.
local LISTEN_FAILED = "No free port for the webhooks (tried %d-%d)"

--- @class ShellyBatteryOpts
--- @field connection ShellyConnection
--- @field owner integer The driver's device id.
--- @field controllerAddress fun(): string The controller's address, which the webhooks call.
--- @field deviceAddress fun(): string The address the driver has for the device.
--- @field deviceMac fun(): string|nil The MAC of the driver's device, as 12 lowercase hex digits; nil until it is known.
--- @field shared fun(mac: string|nil): boolean Whether another driver in the project is set up for the device.
--- @field follow fun(address: string) Called when the device reports from another address.
--- @field onFailure fun() Called when failure changes.
--- @field onNoRoom fun() Called when whether the device had room for every webhook or action URL changes.
--- @field onSupported fun(events: table<string, any>) Called with the events the device lists, as flood.alarm, when it
---   was asked for them.
--- @field onUnknown fun(path: string, address: string) Called for a call that doesn't tell whether it is the device's.
--- @field otherPath? string The path of the calls the device makes that aren't a webhook's.
--- @field onOther? fun(params: table, address: string) Takes one of those calls.

--- @class ShellyBattery
--- @field connection ShellyConnection
--- @field owner integer The driver's device id, which names its webhooks.
--- @field battery boolean Whether the device runs on batteries.
--- @field pending boolean Whether the webhooks wait to be set at the next wake.
--- @field requests integer Counts the times they were asked to be set, so a run that began before the last ask runs again.
--- @field busy boolean Whether setting them is under way.
--- @field called boolean Whether a Gen1 device called one of its action URLs since that began.
--- @field calls boolean Whether the device's webhooks were ever all set, so its next wake is heard; kept across restarts.
--- @field failure string|nil What Driver Status shows while no port could be opened.
--- @field noRoom boolean Whether the device had no room for one of the driver's webhooks or action URLs when they were
---   last set; kept across restarts, as the device may sleep through several.
--- @field lastHeard integer|nil When the device was last heard from, as os.time(); kept across restarts.
--- @field reclaim integer|nil The port the device calls, taken back once free after the driver started without it; kept
---   across restarts, as the device may sleep through several.
--- @field reopened table<integer, boolean> Ports opened again because the controller never said they listen.
--- @field given integer|nil The port last put in the device's webhooks, or tried to be, since they were last all set;
---   kept across restarts, as some of them may call it.
--- @field listener ShellyListener
--- @field serving boolean Whether the listener stays open for a device that doesn't sleep.
--- @field moveWait integer|nil Seconds before the next try to move a powered device's URLs, once one was refused.
--- @field opts ShellyBatteryOpts What the driver gave it.
local Battery = {}
Battery.__index = Battery

--- Create it as for a device that doesn't sleep; restore() and the first sync say whether it does.
--- @param opts ShellyBatteryOpts
--- @return ShellyBattery battery
function Battery:new(opts)
  local instance = setmetatable({
    opts = opts,
    connection = opts.connection,
    owner = opts.owner,
    battery = false,
    noRoom = false,
    calls = false,
    pending = false,
    requests = 0,
    busy = false,
    called = false,
    reopened = {},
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

--- The port a Shelly driver picks for itself.
--- @param id any The driver's device id.
--- @return integer port
local function portOf(id)
  return 40000 + (tonumber(id) or 0) % 10000
end

--- The port the driver picked for this driver, unless one was set.
--- @return integer port
function Battery:port()
  local port = tonumber(persist:get(PORT_PERSIST_KEY))
  if not port then
    port = portOf(self.owner)
    persist:set(PORT_PERSIST_KEY, port)
  end
  return port
end

--- The driver's key, which its webhooks carry; made once and kept.
--- @return string key 32 hex digits.
function Battery:key()
  local key = persist:get(SECRET_PERSIST_KEY, nil, true)
  if type(key) == "string" and key:match("^%x+$") then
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
  persist:set(SECRET_PERSIST_KEY, key, true)
  return key
end

--- The ports the device's webhooks may still call until they are all set. The driver's own is among them when it fell
--- back on one.
--- @return integer[] ports
function Battery:oldPorts()
  local ports = persist:get(OLD_PORTS_PERSIST_KEY, {})
  return type(ports) == "table" and ports or {}
end

--- @private
--- @param ports integer[]
function Battery:_setOldPorts(ports)
  if #ports == 0 then
    persist:delete(OLD_PORTS_PERSIST_KEY)
  else
    persist:set(OLD_PORTS_PERSIST_KEY, ports)
  end
end

--- @private
--- Hold the port to take back, or none, across restarts.
--- @param port integer|nil
function Battery:_setReclaim(port)
  if port == self.reclaim then
    return
  end
  self.reclaim = port
  if port then
    persist:set(RECLAIM_PERSIST_KEY, port)
  else
    persist:delete(RECLAIM_PERSIST_KEY)
  end
end

--- @private
--- Hold the port being put in the device's webhooks, or none, across restarts.
--- @param port integer|nil
function Battery:_setGiven(port)
  if port == self.given then
    return
  end
  self.given = port
  if port then
    persist:set(GIVEN_PERSIST_KEY, port)
  else
    persist:delete(GIVEN_PERSIST_KEY)
  end
end

--- @private
--- @param noRoom boolean
function Battery:_setNoRoom(noRoom)
  if noRoom == self.noRoom then
    return
  end
  self.noRoom = noRoom
  if noRoom then
    persist:set(NO_ROOM_PERSIST_KEY, true)
  else
    persist:delete(NO_ROOM_PERSIST_KEY)
  end
  self.opts.onNoRoom()
end

--- @private
--- @param failure string|nil What Driver Status shows while no port is open.
function Battery:_setFailure(failure)
  if failure ~= self.failure then
    self.failure = failure
    self.opts.onFailure()
  end
end

--- @private
--- @return string text What Last Heard shows.
function Battery:_lastHeardText()
  return self.lastHeard and os.date(LAST_HEARD_FORMAT, self.lastHeard) or NEVER_HEARD
end

--- The device was heard from: show when. The property shows minutes, so only the first report in a minute is kept.
function Battery:heard()
  if not self.battery then
    return
  end
  local was = self:_lastHeardText()
  self.lastHeard = os.time()
  local text = self:_lastHeardText()
  if text ~= was then
    persist:set(LAST_HEARD_PERSIST_KEY, self.lastHeard)
    UpdateProperty(LAST_HEARD_PROPERTY, text)
  end
end

--- The driver is pointed at another device, which may fit every webhook and was never heard from.
function Battery:forget()
  self:_setNoRoom(false)
  self.calls = false
  persist:delete(CALLS_PERSIST_KEY)
  self.lastHeard = nil
  persist:delete(LAST_HEARD_PERSIST_KEY)
  if self.battery then
    UpdateProperty(LAST_HEARD_PROPERTY, NEVER_HEARD)
  end
  self:_moveSoon()
end

--- @private
--- Try the move to the driver's own port again soon: a wait grown on another device's refusals, or on a connection
--- that has since dropped, doesn't hold for this one.
function Battery:_moveSoon()
  if self.moveWait then
    self.moveWait = nil
    if self.serving and not self.battery then
      self:_retryServe()
    end
  end
end

--- @private
--- Keep a port among those the device's webhooks may still call, once.
--- @param port integer
function Battery:_keepOld(port)
  local old = self:oldPorts()
  for _, p in ipairs(old) do
    if p == port then
      return
    end
  end
  old[#old + 1] = port
  self:_setOldPorts(old)
end

--- What the webhooks' URLs start with, as http://192.0.2.1:41234: the port listened on, or the one wanted while none is.
--- @return string base
function Battery:base()
  local port = self.listener.port ~= 0 and self.listener.port or self:port()
  return string.format("http://%s:%d", tostring(self.opts.controllerAddress()), port)
end

--- @private
--- The port to try after one that is taken. It passes over those the other Shelly drivers pick for themselves: a Shelly
--- may call one of them while its own driver waits for it to be free.
--- @param port integer
--- @return integer port
function Battery:_after(port)
  local others = {}
  local file = C4.GetDriverFileName and C4:GetDriverFileName()
  for id in pairs(file and C4:GetDevicesByC4iName(file) or {}) do
    others[portOf(id)] = tonumber(id) ~= tonumber(self.owner)
  end
  repeat
    port = port + 1
  until not others[port]
  return port
end

--- Listen on a port, or the next free one after it, and show the one used. A port other than the one asked for
--- becomes the driver's, and the webhooks move to it at the next wake. The port listened on before stays open until
--- they have moved, since a sleeping device still calls it; when no new port opens, it stays the driver's.
--- @private
--- @param first integer
--- @return boolean ok
function Battery:_listen(first)
  local previous = self.listener.port
  -- The port the device's webhooks call now, which a sleeping device keeps calling until they are moved.
  local calling = tonumber(persist:get(PORT_PERSIST_KEY))
  local port, last = first, first
  for _ = 1, PORT_TRIES do
    if port > 65535 then
      break
    end
    last = port
    if self.listener:start(port) then
      self:_setFailure(nil)
      if port ~= first then
        log:warn("Port %d is taken; the webhooks use port %d", first, port)
      end
      if previous ~= 0 and previous ~= port then
        self:_keepOld(previous)
        self:_request()
      elseif previous == 0 and calling == first and port ~= first and not self.reclaim then
        -- Taken back once free, so the device's reports needn't move. One already waited for is the port the device
        -- calls; this one is only where the driver listened meanwhile.
        self:_setReclaim(first)
        self:_keepOld(first)
        self:_retryOld()
      end
      if port ~= tonumber(persist:get(PORT_PERSIST_KEY)) then
        persist:set(PORT_PERSIST_KEY, port)
        self:_request()
      end
      UpdateProperty(PORT_PROPERTY, tostring(port))
      return true
    end
    port = self:_after(port)
  end
  if previous ~= 0 then
    log:warn("Could not listen on ports %d-%d; the webhooks keep port %d", first, last, previous)
    persist:set(PORT_PERSIST_KEY, previous)
    UpdateProperty(PORT_PROPERTY, tostring(previous))
    return false
  end
  log:warn("Could not listen for the Shelly's webhooks on ports %d-%d", first, last)
  if calling == first then
    -- One already waited for is the port the device calls.
    if not self.reclaim then
      self:_keepOld(first)
    end
    self:_retryOld()
  end
  self:_setFailure(string.format(LISTEN_FAILED, first, last))
  return false
end

--- @private
function Battery:_apply(battery)
  self.battery = battery
  self.connection:setSleepy(battery)
  SetPropertyVisible(PORT_PROPERTY, battery)
  SetPropertyVisible(LAST_HEARD_PROPERTY, battery)
  if battery then
    UpdateProperty(PORT_PROPERTY, tostring(self:port()))
    UpdateProperty(LAST_HEARD_PROPERTY, self:_lastHeardText())
    if self.reclaim and self.listener.port == 0 then
      -- A restart before the port the device calls was taken back: it comes first again. Webhooks already moved to
      -- the port used meanwhile still call that one.
      self:_keepOld(self.reclaim)
      if self.given and self.given ~= self.reclaim then
        self:_keepOld(self.given)
      end
      self:_reclaim(self.reclaim)
    end
    if self.listener.port ~= self:port() then
      self:_listen(self:port())
    end
    -- One still open from before the device slept closes with the old ones, once the webhooks are all set.
    for port in pairs(self.listener.ports) do
      if port ~= self.listener.port then
        self:_keepOld(port)
      end
    end
    for _, port in ipairs(self:oldPorts()) do
      if port ~= self.reclaim then
        self.listener:open(port)
      end
    end
    self:_retryOld()
  else
    self:_setFailure(nil)
    self:_setNoRoom(false)
    self:_setOldPorts({})
    self:_setReclaim(nil)
    self:_setGiven(nil)
    if self.serving then
      -- Closes a port still open for webhooks that hadn't moved, once the device's URLs call the one used now.
      self:_moveServed()
    else
      self.listener:stop()
    end
  end
end

--- @private
--- Listen for a device that doesn't sleep. Its URLs follow the port at once, so one other than the driver's own is only
--- for until that is free, and isn't kept.
--- @param first integer The first port to try.
function Battery:_serve(first)
  self.moveWait = nil
  local port = first
  for _ = 1, PORT_TRIES do
    if port > 65535 or self.listener:start(port) then
      break
    end
    port = self:_after(port)
  end
  local own, used = self:port(), self.listener.port
  if used ~= own then
    local meanwhile = used == 0 and "nor is another one near it free" or "listening on port " .. used .. " meanwhile"
    log:info("Port %d for the Shelly's action URLs is taken; %s", own, meanwhile)
    self:_retryServe()
  end
end

--- @private
--- Have a device that doesn't sleep call the port listened on now. The ports its URLs called before close once they
--- are all set.
function Battery:_moveServed()
  local port = self.listener.port
  if port == 0 then
    return
  end
  local set = self.connection:setUpReports()
  if not set then
    -- The connection used until a device's generation is known sets no URLs; a Gen1 one's move once it is.
    self:_retryServe()
    return
  end
  set:next(function()
    self.moveWait = nil
    if port == self.listener.port and port == self:port() then
      for other in pairs(self.listener.ports) do
        if other ~= port then
          self.listener:close(other)
        end
      end
    end
  end, function()
    local wait = RETRY_S
    if port == self:port() and self.connection:isConnected() then
      wait = self.moveWait or RETRY_S
      self.moveWait = math.min(wait * 2, MOVE_RETRY_CAP_S)
    end
    self:_retryServe(wait)
  end)
end

--- @private
--- Go back to the driver's own port a while from now, for a device that doesn't sleep. It is opened at one try and used
--- from the next: the controller may say only later that a port it took isn't open.
--- @param wait? integer In seconds; RETRY_S when not given.
function Battery:_retryServe(wait)
  SetTimer(RETRY_TIMER, (wait or RETRY_S) * ONE_SECOND, function()
    if self.battery or not self.serving then
      return
    end
    local own = self:port()
    if self.listener.port == 0 then
      self:_serve(own)
    elseif self.listener.port ~= own then
      if not self.listener.ports[own] then
        self.listener:open(own)
        self:_retryServe()
        return
      end
      self.listener:start(own)
    end
    self:_moveServed()
  end)
end

--- Keep the listener open for a device that doesn't sleep, as for a Gen1 device's action URLs.
--- @param on boolean
--- @return boolean open Whether the listener is open.
function Battery:serve(on)
  self.serving = on == true
  if self.serving and self.listener.port == 0 then
    if self.battery then
      self:_listen(self:port())
    else
      self:_serve(self:port())
    end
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
  self.reclaim = tonumber(persist:get(RECLAIM_PERSIST_KEY))
  self.given = tonumber(persist:get(GIVEN_PERSIST_KEY))
  self.noRoom = persist:get(NO_ROOM_PERSIST_KEY, false) == true
  self.calls = persist:get(CALLS_PERSIST_KEY, false) == true
  self.lastHeard = tonumber(persist:get(LAST_HEARD_PERSIST_KEY))
  self:_apply(persist:get(BATTERY_PERSIST_KEY, false) == true)
end

--- Look again, once the driver has started, for a port the device may call that isn't open: a timer set while the
--- driver loads may never run.
function Battery:watch()
  if self.battery then
    self:_retryOld()
  end
end

--- The device synced: tell whether it sleeps, note that it answered, and set its webhooks while it is awake.
--- @param conn ShellyConnection
--- @param connected boolean Whether this is a fresh connection.
function Battery:synced(conn, connected)
  local battery = Wake.isBattery(conn.info, conn.config, conn.status)
  local turned = battery ~= self.battery
  if turned then
    log:info(battery and "The Shelly runs on batteries" or "The Shelly no longer sleeps")
    persist:set(BATTERY_PERSIST_KEY, battery)
    self:_apply(battery)
  end
  self:heard()
  if connected then
    self:_moveSoon()
  end
  -- A device that had no room may have some now, which nothing it sends tells.
  if battery and (connected or turned or self.noRoom) then
    self:_request()
  end
  self:setUp()
end

--- A component's status changed. A device with its batteries as a backup says that it was unplugged before it sleeps.
--- @param key string
--- @return boolean turned Whether the device sleeps now and didn't, or the other way round.
function Battery:changed(key)
  local conn = self.connection
  if
    not key:match("^devicepower:%d+$")
    or not conn:isConnected()
    or Wake.isBattery(conn.info, conn.config, conn.status) == self.battery
  then
    return false
  end
  self:synced(conn, false)
  return true
end

--- A setting changed on the device, such as its profile, which clears its webhooks.
--- @param event ShellyNotifyEvent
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
  self.called = false
  self:_setGiven(self.listener.port)
  local asked = self.requests
  local conn = self.connection
  local function done(ok)
    self.busy = false
    -- With no port open yet, what was set calls nothing until one is.
    if not ok or self.listener.port == 0 then
      return
    end
    if self.requests == asked then
      self.pending = false
      if not self.calls then
        self.calls = true
        persist:set(CALLS_PERSIST_KEY, true)
      end
      self:_setGiven(nil)
      self:_setReclaim(nil)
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
    --- @param blocked boolean|nil nil when the device's actions weren't read.
    local function room(blocked)
      if blocked ~= nil then
        self:_setNoRoom(blocked)
      end
    end
    own:next(function(result)
      room(result.blocked)
      done(true)
    end, function(err)
      room(Select(err, "blocked"))
      log:warn("Could not set the Shelly's action URLs, trying at its next wake: %s", tostring(err and err.message))
      done(false)
      if self.called or self.requests ~= asked then
        -- A request the device slept through takes a while to fail, and it has woken again since.
        self:setUp()
      end
    end)
    return
  end
  --- @param supported table<string, any>|nil The events the device lists; nil when that isn't known.
  local function set(supported)
    return conn:call("Webhook.List"):next(function(list)
      local key = self:key()
      local mac = Discovery.macOf(Select(conn.info, "mac"))
      local wanted = Wake.wanted(conn.status, self.owner, self:base(), key, mac, supported)
      local plan = Wake.plan(list and list.hooks, wanted, self.owner, key, self.opts.shared(mac))
      for _, want in ipairs(plan.skipped) do
        log:warn("No room on the Shelly for the webhook %s", want.name)
      end
      self:_setNoRoom(#plan.skipped > 0)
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
  end
  local setting
  if Wake.needsSupported(conn.status) then
    setting = conn:call("Webhook.ListSupported"):next(function(answer)
      local supported = type(Select(answer, "types")) == "table" and answer.types or nil
      if supported then
        self.opts.onSupported(supported)
      end
      return set(supported)
    end, function(err)
      log:debug("Could not read which events the Shelly reports: %s", tostring(Select(err, "message")))
      return set(nil)
    end)
  else
    setting = set(nil)
  end
  setting:next(nil, function(err)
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

--- A call of the device's from an address other than its IP address follows it there; a device given by host name is
--- left to its name.
--- @param address string Where the call came from.
function Battery:follow(address)
  local current = self.opts.deviceAddress()
  local byAddress = current == "" or current:match("^%d+%.%d+%.%d+%.%d+$")
  if address ~= "" and address ~= current and byAddress then
    log:info("The Shelly reports from %s now; following it", address)
    self.opts.follow(address)
  end
end

--- A call with the driver's key arrived. One that names the driver's device says it was heard from, and follows it to
--- a new address. One that names another Shelly is from one the driver was pointed at before, and is ignored. While the
--- driver doesn't know its device yet, or for a call that names none, nothing the call says is taken: it only has the
--- driver read whichever Shelly it is pointed at.
--- @param path string
--- @param params table<string, string>
--- @param address string Where it came from.
--- @return boolean handled Whether the path is the driver's.
function Battery:request(path, params, address)
  if path ~= Wake.PATH and path ~= self.opts.otherPath then
    return false
  end
  local mac = self.opts.deviceMac()
  if IsEmpty(mac) or IsEmpty(params.m) then
    log:debug("A call from %s doesn't tell whether it is the driver's Shelly; reading the driver's", address)
    self.opts.onUnknown(path, address)
    return true
  end
  if params.m ~= mac then
    log:debug("Ignored a call from %s: it is from the Shelly %s, not the driver's", address, params.m)
    return true
  end
  self:heard()
  if path ~= Wake.PATH then
    self.opts.onOther(params, address)
    -- The device is awake, whether or not the connection noticed that it slept.
    self.called = true
    self:setUp()
    return true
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
  local port = toport(value)
  if not port or port < 1024 then
    if self.battery then
      UpdateProperty(PORT_PROPERTY, tostring(self:port()))
    end
    return
  end
  if port == tonumber(persist:get(PORT_PERSIST_KEY)) and (self.listener.port == port or not self.battery) then
    return
  end
  local called = tonumber(persist:get(PORT_PERSIST_KEY))
  if self.battery and self.listener.port == 0 and called and called ~= port then
    -- With no port open, as without a license, the one the device calls is known only from here.
    self:_keepOld(called)
  end
  persist:set(PORT_PERSIST_KEY, port)
  -- The installer's port wins over one the driver was waiting to take back.
  self:_setReclaim(nil)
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
  if status == "ONLINE" then
    if self.listener:confirm(port) and persist:get(CONFIRMS_PERSIST_KEY) ~= true then
      persist:set(CONFIRMS_PERSIST_KEY, true)
    end
    return
  end
  if not (self.battery or self.serving) or not self.listener.ports[port] then
    return
  end
  local current = port == self.listener.port
  self.listener:close(port)
  if not self.battery and not current then
    return
  end
  log:warn("Stopped listening on port %d for the Shelly's webhooks: %s", port, tostring(status))
  if not self.battery then
    self:_serve(self:_after(port))
    self:_moveServed()
    return
  end
  if current then
    -- The port the device calls: the first of a run of ports that failed one after another, not the ones tried since.
    local calling = self.reclaim or tonumber(persist:get(PORT_PERSIST_KEY))
    local moved = self:_listen(self:_after(port))
    if port == calling then
      self:_setReclaim(port)
    end
    if port == calling or port == self.given then
      -- Until its webhooks move, the device calls this port, so it is tried again. Some may have been moved to the one
      -- they were last given before the device slept.
      self:_keepOld(port)
    end
    if moved then
      self:setUp()
    end
  end
  self:_retryOld()
end

--- @private
--- Make the port the device calls the driver's again, once it is free. The one used meanwhile closes, unless the
--- device may call it, being one its webhooks had before or were being moved to: then it stays open until they are all
--- set again. A port kept though the device never called it would be held at the next restart, and push the driver
--- further from its own.
--- @param port integer
--- @return boolean ok
function Battery:_reclaim(port)
  local meanwhile = self.listener.port
  if not self.listener:start(port) then
    return false
  end
  self:_setReclaim(nil)
  local old, called = {}, self.given == meanwhile
  for _, p in ipairs(self:oldPorts()) do
    if p == meanwhile then
      called = true
    elseif p ~= port then
      old[#old + 1] = p
    end
  end
  if meanwhile ~= 0 and meanwhile ~= port then
    if called then
      old[#old + 1] = meanwhile
    else
      self.listener:close(meanwhile)
    end
  end
  self:_setOldPorts(old)
  persist:set(PORT_PERSIST_KEY, port)
  UpdateProperty(PORT_PROPERTY, tostring(port))
  self:_setFailure(nil)
  log:info("Port %d is free again; the webhooks keep it", port)
  self:_request()
  return true
end

--- @private
--- Close each port the controller never said listens, once, to be opened again at the next try: the driver took it as
--- open, and nothing else tells that it isn't. Only on a controller known to say so.
--- @return table<integer, boolean> closed The ports closed now.
function Battery:_closeUnsure()
  local closed = {}
  if persist:get(CONFIRMS_PERSIST_KEY) ~= true then
    return closed
  end
  for _, port in ipairs(self.listener:unconfirmed()) do
    if not self.reopened[port] then
      self.reopened[port] = true
      log:warn("The controller never said port %d listens; opening it again", port)
      self:_keepOld(port)
      self.listener:close(port)
      closed[port] = true
    end
  end
  return closed
end

--- @private
--- Whether a port is open that the controller has yet to say listens, and that wasn't opened again already.
--- @return boolean
function Battery:_unsure()
  if persist:get(CONFIRMS_PERSIST_KEY) ~= true then
    return false
  end
  for _, port in ipairs(self.listener:unconfirmed()) do
    if not self.reopened[port] then
      return true
    end
  end
  return false
end

--- @private
--- Listen again, a while from now, on each port the device's webhooks may still call that isn't open, and look
--- again at each the controller has yet to say listens.
function Battery:_retryOld()
  SetTimer(RETRY_TIMER, RETRY_S * ONE_SECOND, function()
    if not self.battery then
      return
    end
    local justClosed = self:_closeUnsure()
    local again = next(justClosed) ~= nil
    -- The driver's own port first: with none open, it is the one to become the driver's again.
    local ports, own = {}, self:port()
    for _, port in ipairs(self:oldPorts()) do
      table.insert(ports, port == own and 1 or #ports + 1, port)
    end
    for _, port in ipairs(ports) do
      if not self.listener.ports[port] and not justClosed[port] then
        local open
        if port == self.reclaim then
          open = self:_reclaim(port)
        elseif self.listener.port == 0 and port == own then
          open = self:_listen(port) and self.listener.port == port
        else
          open = self.listener:open(port)
        end
        again = again or not open
      end
    end
    if again or self:_unsure() then
      self:_retryOld()
    end
  end)
end

--- Stop listening.
function Battery:stop()
  -- Moving the URLs of a device that doesn't sleep may still fail after this, which would try the port again.
  self.serving = false
  CancelTimer(RETRY_TIMER)
  self.listener:stop()
end

return Battery
