-- Several Shelly drivers at once on one project, with the Shelly BLU drivers they add, each the real driver in a Lua VM
-- of its own. They share the project's items and connections, read each other's variables and send each other commands.
--
-- As measured on a controller on 4.3.0 (2026-12-16): C4:SendToDevice runs the other driver's handler, and what that one
-- sends back, before it returns; and while C4:AddDevice adds an item, no other driver runs and none sees the item.

local T = require("testlib")

--- How much time passes between one driver's turn and its next.
local STEP_MS = 20
--- The Shelly BLU's connection to its Shelly driver.
local BLU_FILE, BLU_BINDING = "shelly_blu.c4z", 5001

--- A driver that runs in the project.
--- @class ProjectDriver
--- @field G table The globals of its Lua VM.
--- @field step fun(ms: number) Lets time pass for it.
--- @field clock table Its virtual clock.
--- @field net table|nil A Shelly driver's network, as S.start gives it.
--- @field run DriverRun Ends it and loads it again, as S.driver gives it.

local Project = {}
Project.__index = Project

local GLOBALS = {
  "assert",
  "bit",
  "collectgarbage",
  "coroutine",
  "debug",
  "error",
  "gcinfo",
  "getfenv",
  "getmetatable",
  "io",
  "ipairs",
  "jit",
  "math",
  "newproxy",
  "next",
  "pairs",
  "pcall",
  "rawequal",
  "rawget",
  "rawset",
  "select",
  "setfenv",
  "setmetatable",
  "string",
  "table",
  "tonumber",
  "tostring",
  "type",
  "unpack",
  "xpcall",
}

--- A Lua VM as good as new: the language's own globals, its own modules, and this suite's harness, whose results count
--- here.
--- @param now fun(): integer The time, in seconds.
--- @return table G Its globals.
local function newVm(now)
  local G = { arg = {}, _VERSION = _VERSION }
  G._G = G
  for _, name in ipairs(GLOBALS) do
    G[name] = _G[name]
  end
  G.os = setmetatable({}, { __index = os })
  local realTime = os.time
  G.os.time = function(t)
    return t and realTime(t) or now()
  end
  G.print = function() end
  local function within(chunk, err)
    return chunk and setfenv(chunk, G), err
  end
  function G.loadstring(text, name)
    return within(loadstring(text, name))
  end
  function G.load(text, name)
    return within(load(text, name))
  end
  function G.loadfile(path)
    return within(loadfile(path))
  end
  function G.dofile(path)
    return assert(G.loadfile(path))()
  end
  local loaded = { _G = G, os = G.os }
  for _, name in ipairs({ "bit", "coroutine", "debug", "io", "jit", "math", "string", "table" }) do
    loaded[name] = _G[name]
  end
  G.package = { loaded = loaded, preload = {}, path = package.path, cpath = package.cpath }
  function G.require(name)
    if loaded[name] ~= nil then
      return loaded[name]
    end
    -- What the test runner put in a module's place stays there.
    local preload = G.package.preload[name] or package.preload[name]
    local chunk = preload
    for template in (preload and "" or G.package.path):gmatch("[^;]+") do
      chunk = chunk or G.loadfile((template:gsub("?", (name:gsub("%.", "/")))))
    end
    if not chunk then
      return require(name)
    end
    local module = chunk(name)
    if module ~= nil then
      loaded[name] = module
    elseif loaded[name] == nil then
      loaded[name] = true
    end
    return loaded[name]
  end
  G.require("c4_shim")
  local harness = G.require("testlib")
  for name, fn in pairs(T) do
    if name ~= "unload" and name ~= "capture" then
      harness[name] = fn
    end
  end
  return G
end

--- An empty project.
--- @return table project
function Project.new()
  local project = setmetatable({}, Project)
  project.now = 0
  project.started = os.time()
  --- @type table<integer, table> As ShimSetDevices takes them.
  project.devices = {}
  --- @type table<integer, ProjectDriver>
  project.drivers = {}
  project.connections = {}
  project.queue = {}
  project.nextId = 9000
  --- How long a message over a connection takes, so there is a time in which a new Shelly BLU doesn't know its device.
  project.messageMs = 100
  --- The build every driver runs, as S.driver takes it.
  project.build = "oss"
  --- Whether the controller adds the item a driver asks for, nil when it never answers; the test may put its own here.
  --- @type fun(from: integer, file: string): boolean|nil
  project.adds = function()
    return true
  end
  return project
end

--- Run something once some time has passed, before any driver's next turn.
--- @param ms number
--- @param fn function
function Project:after(ms, fn)
  self.queue[#self.queue + 1] = { at = self.now + ms, fn = fn }
end

--- Run what is due, and what that makes due at once, in the order it was asked for.
function Project:_due()
  local i = 1
  while self.queue[i] do
    if self.queue[i].at <= self.now then
      table.remove(self.queue, i).fn()
      i = 1
    else
      i = i + 1
    end
  end
end

--- Give a driver's shim the project's connections.
--- @param G table
function Project:_connect(G)
  local own = G.ShimConnections()
  for i = #own, 1, -1 do
    own[i] = nil
  end
  for i, connection in ipairs(self.connections) do
    own[i] = connection
  end
end

--- Take the connections from the driver that changed them, and give them to every other one.
--- @param G table
function Project:_changed(G)
  self.connections = { unpack(G.ShimConnections()) }
  for _, driver in pairs(self.drivers) do
    if driver.G ~= G then
      self:_connect(driver.G)
    end
  end
end

--- Put a driver on the project: its C4 calls reach the other items.
--- @param G table
--- @param id integer
function Project:_join(G, id)
  local project, C4 = self, G.C4
  G.ShimSetDevices(self.devices)
  self:_connect(G)
  -- The driver has the Navigators read the project again over a connection to Director.
  G.require("c4_fixtures").captureTcpClient()

  function C4:GetDeviceID()
    return id
  end
  function C4:RoomGetId()
    return project.devices[id].roomId
  end
  local variables = C4.GetDeviceVariables
  function C4:GetDeviceVariables(of)
    local other = project.drivers[tonumber(of)]
    if other and other.G ~= G then
      return other.G.C4:GetDeviceVariables(of)
    end
    return variables(self, of)
  end

  for _, name in ipairs({ "Unbind", "RemoveDynamicBinding" }) do
    local call = C4[name]
    C4[name] = function(...)
      call(...)
      project:_changed(G)
    end
  end
  local bind = C4.Bind
  function C4:Bind(...)
    local connections = G.ShimConnections()
    local last = connections[#connections]
    bind(self, ...)
    local made = connections[#connections]
    if made == last then
      return
    end
    project:_changed(G)
    -- Each end is told.
    project:after(project.messageMs, function()
      local provider, consumer = project.drivers[made.provider], project.drivers[made.consumer]
      if provider then
        provider.G.OnBindingChanged(made.providerBinding, made.class, true, made.consumer, made.consumerBinding)
      end
      if consumer then
        consumer.G.OnBindingChanged(made.consumerBinding, made.class, true, made.provider, made.providerBinding)
      end
    end)
  end

  function C4:SendToDevice(to, command, params)
    local other = project.drivers[tonumber(to)]
    if other then
      other.G.ExecuteCommand(command, other.G.TableDeepCopy(params))
    end
  end
  function C4:SendToProxy(binding, command, params)
    project:after(project.messageMs, function()
      for _, c in ipairs({ unpack(project.connections) }) do
        local to, toBinding
        if c.provider == id and c.providerBinding == binding then
          to, toBinding = project.drivers[c.consumer], c.consumerBinding
        elseif c.consumer == id and c.consumerBinding == binding then
          to, toBinding = project.drivers[c.provider], c.providerBinding
        end
        if to then
          to.G.ReceivedFromProxy(toBinding, command, to.G.TableDeepCopy(params))
        end
      end
    end)
  end

  function C4:AddDevice(file, room, name, callback)
    -- Done before any driver's next turn.
    project:after(0, function()
      local adds = project.adds(id, file)
      if adds == nil then
        return
      end
      local added = adds and project:_add(file, room, name) or 0
      -- A driver that ended isn't called back.
      if project.drivers[id] and project.drivers[id].G == G then
        callback(added, {
          Name = added == 0 and "error" or "devices",
          Value = "",
          Attributes = {},
          ChildNodes = added ~= 0 and { { Name = "proxy", Value = tostring(added + 1) } } or {},
        })
      end
    end)
  end
end

--- Add a Shelly BLU, whose driver starts.
--- @param file string
--- @param room integer
--- @param name string
--- @return integer id
function Project:_add(file, room, name)
  assert(file == BLU_FILE, file)
  local id = self.nextId
  self.nextId = id + 2
  self.devices[id] = { deviceName = name, driverFileName = file, roomId = room, proxies = { [id + 1] = true } }
  self.devices[id + 1] = { deviceName = name, driverFileName = "proxy.c4i", roomId = room }
  local G = newVm(function()
    return self:time()
  end)
  local F = G.require("c4_fixtures")
  local clock = F.virtualClock()
  self.drivers[id] = { G = G, clock = clock, step = clock.run }
  self:_join(G, id)
  local folder = "shelly_blu"
  local f = assert(io.open(F.repoRoot() .. "/drivers/" .. folder .. "/driver.xml"))
  local xml = f:read("*a")
  f:close()
  F.seedProperties(xml)
  F.answerConfig(xml)
  function G.C4:UpdateProperty(property, value)
    G.Properties[property] = value
  end
  self.drivers[id].run = G.require("shelly_fixtures").driver(folder, nil, self.build)
  self.drivers[id].run.start()
  return id
end

--- The time, in seconds.
--- @return integer
function Project:time()
  return self.started + math.floor(self.now / 1000)
end

--- Add a Shelly driver set to a Shelly, as Find and Add leaves it.
--- @param id integer
--- @param name string
--- @param device FakeShelly
--- @return table net As S.start gives it.
function Project:shelly(id, name, device)
  self.devices[id] = { deviceName = name, driverFileName = "shelly.c4z", roomId = 1 }
  local G = newVm(function()
    return self:time()
  end)
  local driver = { G = G }
  self.drivers[id] = driver
  driver.net = G.require("shelly_fixtures").start({ device }, {
    id = id,
    ip = device.ip,
    build = self.build,
    controller = function()
      self:_join(G, id)
    end,
  })
  driver.clock = driver.net.clock
  driver.run = driver.net.driver
  driver.step = function(ms)
    driver.net.run(ms / 1000)
  end
  return driver.net
end

--- Delete an item from the project, with its connections.
--- @param id integer
function Project:remove(id)
  local G = self.drivers[id].G
  if G.OnDriverDestroyed then
    G.OnDriverDestroyed()
  end
  self.drivers[id], self.devices[id] = nil, nil
  for i = #self.connections, 1, -1 do
    if self.connections[i].provider == id or self.connections[i].consumer == id then
      table.remove(self.connections, i)
    end
  end
  for _, other in pairs(self.drivers) do
    self:_connect(other.G)
  end
end

--- @return integer[] ids Every driver's item, in order.
function Project:_ids()
  local ids = {}
  for id in pairs(self.drivers) do
    ids[#ids + 1] = id
  end
  table.sort(ids)
  return ids
end

--- A Director restart, as by a power cut: every driver ends, and nothing on its way between them arrives. Director
--- then loads each driver in turn, and calls each one's OnDriverLateInit once all are loaded; the network answers after.
--- That order is the documented one, not measured.
function Project:restart()
  self.queue = {}
  local ids = self:_ids()
  for _, id in ipairs(ids) do
    self.drivers[id].run.stop("restart")
  end
  for _, id in ipairs(ids) do
    self.drivers[id].run.init()
  end
  for _, id in ipairs(ids) do
    self.drivers[id].G.ShimLateInit()
  end
end

--- Let time pass.
--- @param ms number
function Project:run(ms)
  local stop = self.now + ms
  while self.now < stop do
    self.now = self.now + STEP_MS
    self:_due()
    for _, id in ipairs(self:_ids()) do
      if self.drivers[id] then
        self.drivers[id].step(STEP_MS)
        self:_due()
      end
    end
  end
end

--- The Shelly BLU items, in the order they were added.
--- @return string[] items Each one's address, whether it is bound to a Shelly driver, and its Driver Status.
function Project:blus()
  local ids = {}
  for id, device in pairs(self.devices) do
    if device.driverFileName == BLU_FILE then
      ids[#ids + 1] = id
    end
  end
  table.sort(ids)
  local out = {}
  for i, id in ipairs(ids) do
    local G = self.drivers[id].G
    local bound = G.C4:GetBoundProviderDevice(id, BLU_BINDING) ~= 0
    out[i] = string.format(
      "%s %s: %s",
      G.Properties["Bluetooth Address"],
      bound and "bound" or "unbound",
      G.Properties["Driver Status"]
    )
  end
  return out
end

--- End it, failing on any error a timer or promise swallowed.
function Project:stop()
  local errors = {}
  for _, driver in pairs(self.drivers) do
    for _, err in ipairs(driver.clock.errors) do
      errors[#errors + 1] = err
    end
  end
  T.eq("with no error on the way", errors, {})
end

return Project
