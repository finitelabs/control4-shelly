--- Finding the Shellys on the network by mDNS, and reading each Gen2 or later device's own name.
---
--- One UDP socket on a free port asks for _shelly._tcp and _http._tcp, twice in case a packet is
--- lost, and reads what comes back for two seconds without blocking. A Gen1 device answers only a
--- question asked from the mDNS port, so the same questions also go out through the controller's
--- own UDP server on 5353 and a multicast connection, while the search runs and only one driver's
--- search holds them; its answers come in through OnServerDataIn. Each Gen2 or later device
--- found is then asked for Shelly.GetDeviceInfo over HTTP, which needs no password, for the name
--- set on it, unless the caller needs only addresses and MACs. A search asked for while one runs
--- gets that one's answer.

local deferred = require("deferred")
local JSON = require("JSON")

local log = require("lib.logging")
--#ifdef DRIVERCENTRAL
local diagnostics = require("lib.diagnostics")
--#endif
local http = require("lib.http")
local Mdns = require("shelly.mdns")
local Https = require("shelly.https")

require("lib.utils")
require("drivers-common-public.global.timer")

--- Gen2 and later answer this service; every generation answers HTTP.
local SHELLY_SERVICE, HTTP_SERVICE = "_shelly._tcp.local", "_http._tcp.local"

--- How long answers are read, how often the socket is read, and when the questions are asked again.
local WINDOW_MS, READ_MS, REPEAT_MS = 2 * ONE_SECOND, ONE_SECOND / 5, ONE_SECOND

--- Answers kept from one search. Each device answers each question, and an mDNS reflector sends
--- the answers of every device behind it, so only the total is capped.
local MAX_ANSWERS = 512

--- Seconds each device has to answer Shelly.GetDeviceInfo.
local INFO_TIMEOUT_S = 3

local TIMER = "ShellyDiscovery"

--- @class ShellyFound
--- @field key string The MAC, or the lowercase device id when the id carries no MAC; one per device.
--- @field id string The device id, as shellyplus1pm-02000000c0de: the mDNS instance name.
--- @field mac string|nil 12 lowercase hex digits.
--- @field ip string The address it answered from.
--- @field port integer Its web port.
--- @field tlsPort integer|nil The port it takes encrypted connections on, for a unit that accepts only those.
--- @field gen integer Its generation: 1 for Gen1.
--- @field app string|nil The model's app name, as Plus1PM.
--- @field ver string|nil Its firmware version.
--- @field name string|nil The name set on the device, when it has one.

local Discovery = {}

--- Whether the last search had no turn on the mDNS port, as another driver's held it, so it asked no Gen1 device.
Discovery.portTaken = false

--- The identifier OnServerDataIn sees for the mDNS port's answers, and the connection asked from it.
Discovery.LISTENER = "shelly-mdns"
-- Outside 6100-6199, where the device websocket takes its connection.
local GROUP_BINDING = 6300

--- Opens the UDP socket a search asks from; a test puts its own in place.
--- @return table|nil udp A LuaSocket UDP object, or nil when UDP is not available.
function Discovery.openUdp()
  local ok, socket = pcall(require, "socket")
  return ok and type(socket) == "table" and socket.udp and socket.udp() or nil
end

--- Asks from the mDNS port through the controller: its UDP server on 5353 and a multicast connection to the group.
--- A test puts its own in place.
--- @return boolean opened False while another driver's search holds the port.
function Discovery.openGroup()
  local ok = C4:CreateServer(Mdns.PORT, "", true, Discovery.LISTENER)
  if not ok then
    return false
  end
  C4:CreateNetworkConnection(GROUP_BINDING, Mdns.ADDRESS, "MULTICAST")
  C4:NetConnect(GROUP_BINDING, Mdns.PORT, "MULTICAST")
  return true
end

--- Sends one question from the mDNS port; a test puts its own in place.
--- @param question string
function Discovery.sendGroup(question)
  SendToNetwork(GROUP_BINDING, Mdns.PORT, question)
end

--- Stops asking from the mDNS port; a test puts its own in place.
function Discovery.closeGroup()
  -- Each on its own: a port left open would keep every Shelly driver's search from asking there.
  pcall(C4.NetDisconnect, C4, GROUP_BINDING, Mdns.PORT)
  -- An empty host frees the binding; Director keeps refilling an address cleared any other way.
  pcall(C4.CreateNetworkConnection, C4, GROUP_BINDING, "")
  pcall(C4.DestroyServer, C4, Mdns.PORT)
end

--- Reads a device's Shelly.GetDeviceInfo; a test puts its own in place. A unit that accepts only encrypted
--- connections redirects to HTTPS, which is followed without checking its certificate, signed by Shelly's own CA;
--- the port it lands on is kept as the device's tlsPort. A redirect to another host gives nothing.
--- @param device ShellyFound The device to ask.
--- @return Deferred<table, any> info The result, rejected when the device did not answer.
function Discovery.getInfo(device)
  local scheme = device.port == 443 and "https" or "http"
  local url = string.format("%s://%s:%d/rpc/Shelly.GetDeviceInfo", scheme, device.ip, device.port)
  local options = { timeout = INFO_TIMEOUT_S, maxRedirects = 1, ssl_verify_peer = false, ssl_verify_host = false }
  return http:get(url, nil, options):next(function(response)
    local landed = tostring(response.url or url)
    -- A redirect to another host would answer for a different device.
    local host = landed:lower():match("^https?://%[?([^%]/:?#]+)")
    if host ~= device.ip:lower() then
      return deferred.new():reject("redirected to another host")
    end
    local _, port = Https.parse(landed)
    if port then
      device.tlsPort = port
    end
    local body = response.body
    if type(body) == "string" then
      local ok, decoded = pcall(JSON.decode, JSON, body)
      body = ok and decoded or nil
    end
    return type(body) == "table" and body or {}
  end)
end

--- The search under way: its socket, the deferred its callers wait on, and whether any caller
--- wants the devices' names.
--- @type { udp: table, done: Deferred, names: boolean, answers: table, group: boolean }|nil
local gSearch = nil

--- @param value any
--- @return string|nil mac 12 lowercase hex digits, or nil when value is not a MAC.
function Discovery.macOf(value)
  value = type(value) == "string" and value:lower():gsub("[:%-]", "") or nil
  if value and #value == 12 and not value:find("%X") then
    return value
  end
  return nil
end

--- Whether a found device is the one with this MAC. A Gen1 device may announce only the last 6 digits of its own.
--- @param device ShellyFound
--- @param mac string|nil 12 lowercase hex digits.
--- @return boolean|nil same nil when the two can't be compared.
function Discovery.matches(device, mac)
  if not mac then
    return nil
  end
  if device.mac then
    return device.mac == mac
  end
  local tail = device.gen == 1 and device.id:lower():match("%-(%x+)$") or ""
  if #tail ~= 6 then
    return nil
  end
  return mac:sub(-6) == tail
end

--- @param value string|nil
--- @return string|nil
local function nonEmpty(value)
  return not IsEmpty(value) and value or nil
end

--- The Shellys in a set of mDNS answers, one per device. A device found under _shelly._tcp is
--- Gen2 or later; one found only under _http._tcp is a Shelly when its id says so, and Gen1 unless
--- its TXT record gives a generation.
--- @param answers { data: string, ip: string }[] Each message and the address it came from.
--- @return ShellyFound[] found One per device, in the order heard.
function Discovery.devices(answers)
  local found, byKey = {}, {}
  local function take(service, generation)
    for _, s in ipairs(Mdns.services(answers, service)) do
      local id = s.name:lower()
      local suffix = id:match("%-(%x+)$")
      -- A Gen1 id runs straight on from "shelly" (shelly1-, shellyplug-s-); "shelly-" is a host name
      -- another firmware gave a reflashed unit.
      if generation == 2 or (id:match("^shelly%w") and suffix) then
        local mac = Discovery.macOf(suffix)
        local key = mac or id
        if not byKey[key] then
          local device = {
            key = key,
            id = s.name,
            mac = mac,
            ip = s.ip,
            port = s.port,
            gen = tointeger(s.txt.gen) or generation,
            app = nonEmpty(s.txt.app),
            ver = nonEmpty(s.txt.ver),
          }
          byKey[key] = device
          found[#found + 1] = device
        end
      end
    end
  end
  take(SHELLY_SERVICE, 2)
  take(HTTP_SERVICE, 1)
  return found
end

--- @param device ShellyFound
--- @return string
local function sortName(device)
  return (device.name or device.id):lower()
end

--- @param found ShellyFound[]
--- @return ShellyFound[]
local function sorted(found)
  table.sort(found, function(a, b)
    if sortName(a) ~= sortName(b) then
      return sortName(a) < sortName(b)
    end
    return a.ip < b.ip
  end)
  return found
end

--- Fill in each Gen2 or later device's name, MAC and model from its own answer. A device that
--- does not answer keeps what mDNS gave.
--- @param found ShellyFound[]
--- @return Deferred<ShellyFound[], nil> named Resolves once every device answered or failed.
local function named(found)
  local done, waiting = deferred.new(), 1
  local function settle()
    waiting = waiting - 1
    if waiting == 0 then
      done:resolve(found)
    end
  end
  for _, device in ipairs(found) do
    if device.gen >= 2 then
      waiting = waiting + 1
      local ok, asked = pcall(Discovery.getInfo, device)
      if ok and asked then
        asked:next(function(info)
          if type(info.name) == "string" and not IsEmpty(info.name) then
            device.name = info.name
          end
          device.mac = Discovery.macOf(info.mac) or device.mac
          device.app = type(info.app) == "string" and info.app or device.app
          device.ver = type(info.ver) == "string" and info.ver or device.ver
          settle()
        end, function(err)
          log:debug("No device info from %s: %s", device.ip, tostring(Select(err, "error") or err))
          settle()
        end)
      else
        if not ok then
          --#ifdef DRIVERCENTRAL
          diagnostics:captureError(tostring(asked), nil, "Shelly.Discovery.GetInfo")
          --#endif
        end
        settle()
      end
    end
  end
  settle()
  return done
end

--- @param search { udp: table, group: boolean }
local function close(search)
  pcall(search.udp.close, search.udp)
  if search.group then
    Discovery.closeGroup()
    search.group = false
  end
  CancelTimer(TIMER)
  if gSearch == search then
    gSearch = nil
  end
end

--- @param udp table
--- @param group boolean Also ask from the mDNS port.
--- @return boolean sent
--- @return any err
local function ask(udp, group)
  local sent, err = udp:sendto(Mdns.query(SHELLY_SERVICE), Mdns.ADDRESS, Mdns.PORT)
  if sent then
    sent, err = udp:sendto(Mdns.query(HTTP_SERVICE), Mdns.ADDRESS, Mdns.PORT)
  end
  if sent and group then
    Discovery.sendGroup(Mdns.query(SHELLY_SERVICE))
    Discovery.sendGroup(Mdns.query(HTTP_SERVICE))
  end
  return sent ~= nil, err
end

--- Whether data arrived on the mDNS port. A controller that passes no identifier gives the port, which no webhook
--- request comes from.
--- @param port any The port the controller gave.
--- @param identifier string|nil The listener's identifier, from a controller that passes one.
--- @return boolean
function Discovery.hears(port, identifier)
  if identifier ~= nil then
    return identifier == Discovery.LISTENER
  end
  return tonumber(port) == Mdns.PORT
end

--- An answer that came in on the mDNS port while a search runs.
--- @param data any
--- @param ip any
--- @param port any
function Discovery.heard(data, ip, port)
  local search = gSearch
  if
    search
    and search.group
    and type(data) == "string"
    and tonumber(port) == Mdns.PORT
    and #search.answers < MAX_ANSWERS
  then
    search.answers[#search.answers + 1] = { data = data, ip = tostring(ip) }
  end
end

--- Look for Shellys.
--- @param opts { names: boolean }|nil names false skips asking each device for its name.
--- @return Deferred<ShellyFound[], string> found The devices that answered, by name then address.
function Discovery.search(opts)
  local names = not (opts and opts.names == false)
  if gSearch then
    gSearch.names = gSearch.names or names
    return gSearch.done
  end
  local done = deferred.new()
  Discovery.portTaken = false
  local udp = Discovery.openUdp()
  if not udp then
    return done:reject("UDP is not available")
  end
  udp:settimeout(0)
  udp:setsockname("*", 0)
  local group = Discovery.openGroup()
  if not group then
    Discovery.portTaken = true
    log:debug("Another driver's search holds the mDNS port; a Gen1 Shelly may not answer this one")
  end
  local sent, err = ask(udp, group)
  if not sent then
    pcall(udp.close, udp)
    if group then
      Discovery.closeGroup()
    end
    return done:reject(tostring(err))
  end
  local answers, elapsed = {}, 0
  local search = { udp = udp, done = done, names = names, answers = answers, group = group }
  gSearch = search
  SetTimer(TIMER, READ_MS, function()
    while true do
      local data, ip, port = udp:receivefrom()
      if not data then
        break
      end
      if tonumber(port) == Mdns.PORT and #answers < MAX_ANSWERS then
        answers[#answers + 1] = { data = data, ip = ip }
      end
    end
    elapsed = elapsed + READ_MS
    if elapsed == REPEAT_MS then
      ask(udp, search.group)
    end
    if elapsed < WINDOW_MS then
      return
    end
    close(search)
    local ok, found = pcall(Discovery.devices, answers)
    if not ok then
      -- The reader never raises on what it reads, so this is a driver bug.
      --#ifdef DRIVERCENTRAL
      diagnostics:captureError(tostring(found), nil, "Shelly.Discovery")
      --#endif
      done:reject(tostring(found))
      return
    end
    log:debug("Found %d Shelly device(s) in %d answer(s)", #found, #answers)
    if not search.names then
      done:resolve(sorted(found))
      return
    end
    named(found):next(function(list)
      done:resolve(sorted(list))
    end)
  end, true)
  return done
end

--- The controller says how a server the driver opened stands, which may be how it refuses the mDNS port while another
--- driver's search holds it.
--- @param port any
--- @param status string ONLINE, or why not.
function Discovery.serverStatus(port, status)
  if gSearch and tonumber(port) == Mdns.PORT and status ~= "ONLINE" then
    Discovery.portTaken = true
  end
end

--- End a search under way; its callers get no answer.
function Discovery.stop()
  if gSearch then
    close(gSearch)
  end
end

return Discovery
