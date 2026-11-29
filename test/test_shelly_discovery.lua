-- Tests for src/shelly/discovery.lua and src/shelly/mdns.lua: which mDNS answers are Shellys,
-- their generation, model and MAC, the name each Gen2 or later device gives over HTTP, and a
-- search's questions, timing and order.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_discovery.lua

local T = require("testlib")
require("c4_shim")
local F = require("c4_fixtures")
local deferred = require("deferred")
local Discovery = require("shelly.discovery")

local function u16(n)
  return string.char(math.floor(n / 256) % 256, n % 256)
end

local function u32(n)
  return u16(math.floor(n / 65536)) .. u16(n % 65536)
end

local function name(dotted)
  local out = {}
  for label in dotted:gmatch("[^.]+") do
    out[#out + 1] = string.char(#label) .. label
  end
  return table.concat(out) .. "\0"
end

local function record(owner, rtype, data, ttl)
  return name(owner) .. u16(rtype) .. u16(1) .. u32(ttl or 120) .. u16(#data) .. data
end

local function txt(entries)
  local out = {}
  for _, e in ipairs(entries) do
    out[#out + 1] = string.char(#e) .. e
  end
  return table.concat(out)
end

local function ipv4(ip)
  local a, b, c, d = ip:match("(%d+)%.(%d+)%.(%d+)%.(%d+)")
  return string.char(tonumber(a), tonumber(b), tonumber(c), tonumber(d))
end

-- One device's answer to one question, as a Shelly sends it: PTR, SRV, TXT and A.
local function answer(service, instance, host, ip, entries)
  local full = instance .. "." .. service
  local records = {
    record(service, 12, name(full)),
    record(full, 33, u16(0) .. u16(0) .. u16(80) .. name(host .. ".local")),
    record(full, 16, txt(entries)),
    record(host .. ".local", 1, ipv4(ip)),
  }
  return u16(0) .. u16(0x8400) .. u16(0) .. u16(#records) .. u16(0) .. u16(0) .. table.concat(records)
end

local SHELLY, HTTP = "_shelly._tcp.local", "_http._tcp.local"
local PLUS = "shellyplus1pm-02000000c0de"
local GEN1 = "shelly1-02000000beef"
local OLD_GEN1 = "shelly1-0a1b2c"

local answers = {
  { ip = "192.0.2.10", data = answer(SHELLY, PLUS, PLUS, "192.0.2.10", { "gen=2", "app=Plus1PM", "ver=1.4.4" }) },
  { ip = "192.0.2.10", data = answer(HTTP, PLUS, PLUS, "192.0.2.10", { "gen=2", "app=Plus1PM", "ver=1.4.4" }) },
  { ip = "192.0.2.20", data = answer(HTTP, GEN1, GEN1, "192.0.2.20", {}) },
  { ip = "192.0.2.21", data = answer(HTTP, OLD_GEN1, OLD_GEN1, "192.0.2.21", {}) },
  { ip = "192.0.2.30", data = answer(HTTP, "Office Printer", "printer", "192.0.2.30", {}) },
}

T.section("which answers are Shellys")
local found = Discovery.devices(answers)
T.eq("three Shellys, the printer left out", #found, 3)
T.eq("the Gen2 device first, once though it answered both questions", found[1].id, PLUS)
T.eq("its generation from TXT", found[1].gen, 2)
T.eq("its model from TXT", found[1].app, "Plus1PM")
T.eq("its firmware from TXT", found[1].ver, "1.4.4")
T.eq("its MAC from its id", found[1].mac, "02000000c0de")
T.eq("keyed by MAC", found[1].key, "02000000c0de")
T.eq("a Shelly only under HTTP is Gen1", found[2].gen, 1)
T.eq("Gen1 MAC from its id", found[2].mac, "02000000beef")
T.eq("an id too short for a MAC has none", found[3].mac, nil)
T.eq("and is keyed by its id", found[3].key, OLD_GEN1)

T.section("a Gen2 device seen only under HTTP keeps its generation")
found = Discovery.devices({ answers[2] })
T.eq("found", #found, 1)
T.eq("Gen2 from TXT", found[1].gen, 2)

T.section("a withdrawn answer is not a device")
do
  local full = PLUS .. "." .. SHELLY
  local bye = u16(0) .. u16(0x8400) .. u16(0) .. u16(1) .. u16(0) .. u16(0) .. record(SHELLY, 12, name(full), 0)
  T.eq("ttl 0 lists nothing", #Discovery.devices({ { ip = "192.0.2.10", data = bye } }), 0)
end

T.section("a TXT entry longer than its record is not read past the record")
do
  local Mdns = require("shelly.mdns")
  local full = PLUS .. "." .. SHELLY
  local records = {
    record(full, 16, "\20gen=2"),
    record(SHELLY, 12, name(full)),
  }
  local msg = u16(0) .. u16(0x8400) .. u16(0) .. u16(#records) .. u16(0) .. u16(0) .. table.concat(records)
  local read = Mdns.records(msg)
  T.eq("both records read", #read, 2)
  T.eq("nothing taken from the next record", read[1].txt.gen, nil)
end

-- A search over a fake socket on a virtual clock.
local clock = F.virtualClock()
local sent, queued, closed = {}, {}, false
local fakeUdp = {
  settimeout = function() end,
  setsockname = function() end,
  sendto = function(_, data, ip, port)
    sent[#sent + 1] = { data = data, ip = ip, port = port }
    return #data
  end,
  receivefrom = function()
    local a = table.remove(queued, 1)
    if a then
      return a.data, a.ip, 5353
    end
    return nil, "timeout"
  end,
  close = function()
    closed = true
  end,
}
Discovery.openUdp = function()
  return fakeUdp
end
local asked = {}
Discovery.getInfo = function(device)
  asked[#asked + 1] = device.ip
  if device.ip == "192.0.2.10" then
    return deferred.new():resolve({ name = "Porch Light", mac = "02000000C0DE", app = "Plus1PM", gen = 2 })
  end
  return deferred.new():reject("no answer")
end

T.section("a search")
for _, a in ipairs(answers) do
  queued[#queued + 1] = a
end
local result
Discovery.search():next(function(list)
  result = list
end)
T.eq("asks both services at once", #sent, 2)
T.eq("to the mDNS group", sent[1].ip .. ":" .. sent[1].port, "224.0.0.251:5353")
T.contains("for _shelly._tcp", sent[1].data, "\7_shelly\4_tcp\5local")
T.contains("then _http._tcp", sent[2].data, "\5_http\4_tcp\5local")
local again
Discovery.search():next(function(list)
  again = list
end)
T.eq("a second search shares the first", #sent, 2)
clock.run(1000)
T.eq("asks again after a second", #sent, 4)
T.eq("no answer before the window ends", result, nil)
clock.run(1000)
T.truthy("socket closed", closed)
T.truthy("answered", result)
T.eq("only Gen2 or later devices are asked their name", asked, { "192.0.2.10" })
T.eq("the shared search gets the same answer", again, result)
T.eq("sorted by name: Porch Light first", result[1].name, "Porch Light")
T.eq("the name came from the device", result[1].id, PLUS)
T.eq("then by id", result[2].id, GEN1)
T.eq("and the last", result[3].id, OLD_GEN1)

T.section("a search for addresses and MACs only asks no names")
asked = {}
for _, a in ipairs(answers) do
  queued[#queued + 1] = a
end
local macsOnly
Discovery.search({ names = false }):next(function(list)
  macsOnly = list
end)
clock.run(2000)
T.eq("no device asked", asked, {})
T.eq("finds them all", macsOnly and #macsOnly, 3)
T.eq("the Gen2 device's MAC from its id", macsOnly and macsOnly[3].mac, "02000000c0de")

T.section("a shared search asks names once any caller wants them")
asked = {}
for _, a in ipairs(answers) do
  queued[#queued + 1] = a
end
local first, second
Discovery.search({ names = false }):next(function(list)
  first = list
end)
Discovery.search():next(function(list)
  second = list
end)
clock.run(2000)
T.eq("names asked", asked, { "192.0.2.10" })
T.eq("both callers get the names", first and first[1].name, "Porch Light")
T.eq("the same answer", second, first)

T.section("no UDP")
Discovery.openUdp = function()
  return nil
end
local failed
Discovery.search():next(nil, function(err)
  failed = err
end)
T.eq("rejects", failed, "UDP is not available")

clock.restore()
T.finish()
