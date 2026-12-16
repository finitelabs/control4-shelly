-- Tests for src/shelly/discovery.lua.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_discovery.lua

local T = require("testlib")

require("c4_shim")

-- Tests for src/shelly/discovery.lua's Discovery.getInfo: a found device's Shelly.GetDeviceInfo over
-- HTTP, and for a unit that accepts only encrypted connections, over HTTPS on the port it redirects to.
do
  -- urlDo otherwise builds it from driver.xml fields the shim does not model.
  USER_AGENT = "test"

  local Discovery = require("shelly.discovery")

  --- Each C4:url() transfer made, newest last.
  local transfers = {}

  --- Answer each C4:url() transfer from `answer(url)`: { code, headers, body }.
  local function serve(answer)
    C4.url = function()
      local t = { hooks = {} }
      transfers[#transfers + 1] = t
      function t:SetOptions(options)
        self.options = options
        return self
      end
      function t:OnHeaders(fn)
        self.hooks.headers = fn
        return self
      end
      function t:OnBodyChunk(fn)
        self.hooks.chunk = fn
        return self
      end
      function t:OnDone(fn)
        self.hooks.done = fn
        return self
      end
      function t:Get(url)
        self.url = url
        local r = answer(url)
        local response = { code = r.code, headers = r.headers or {} }
        if self.hooks.headers then
          self.hooks.headers(self, response)
        end
        if r.body and self.hooks.chunk then
          self.hooks.chunk(self, response, r.body)
        else
          response.body = r.body
        end
        self.hooks.done(self, { response }, r.fail or 0, nil)
        return self
      end
      return t
    end
  end

  local INFO = '{"id":"shelly2pmg4-02000000c0de","mac":"02000000C0DE","gen":4,"app":"S2PMG4","ver":"2.0.0"}'
  local JSON_HEADERS = { ["Content-Type"] = "application/json" }

  T.section("a unit that redirects to HTTPS")
  do
    transfers = {}
    serve(function(url)
      if url:match("^http://") then
        return { code = 301, headers = { Location = "https://192.0.2.20:18443/rpc/Shelly.GetDeviceInfo" } }
      end
      return { code = 200, headers = JSON_HEADERS, body = INFO }
    end)
    local device = { ip = "192.0.2.20", port = 80, gen = 2 }
    local info
    Discovery.getInfo(device):next(function(result)
      info = result
    end)
    T.eq("asks over HTTP first", transfers[1] and transfers[1].url, "http://192.0.2.20:80/rpc/Shelly.GetDeviceInfo")
    T.eq("follows the redirect", transfers[2] and transfers[2].url, "https://192.0.2.20:18443/rpc/Shelly.GetDeviceInfo")
    T.eq(
      "without checking the certificate",
      transfers[2] and transfers[2].options.ssl_verify_peer == false and transfers[2].options.ssl_verify_host == false,
      true
    )
    T.eq("reads its info", info and info.app, "S2PMG4")
    T.eq("and keeps the port it landed on", device.tlsPort, 18443)
  end

  T.section("a redirect with no path")
  do
    transfers = {}
    serve(function(url)
      if url:match("^http://") then
        return { code = 301, headers = { Location = "https://192.0.2.23:18443" } }
      end
      return { code = 200, headers = JSON_HEADERS, body = INFO }
    end)
    local device = { ip = "192.0.2.23", port = 80, gen = 2 }
    Discovery.getInfo(device)
    T.eq("keeps the port it names", device.tlsPort, 18443)
  end

  T.section("a redirect to another host")
  do
    transfers = {}
    serve(function(url)
      if url:match("^http://") then
        return { code = 301, headers = { Location = "https://203.0.113.9:18443/rpc/Shelly.GetDeviceInfo" } }
      end
      return { code = 200, headers = JSON_HEADERS, body = INFO }
    end)
    local device = { ip = "192.0.2.24", port = 80, gen = 2 }
    local info, failed
    Discovery.getInfo(device):next(function(result)
      info = result
    end, function(err)
      failed = err
    end)
    T.eq("gives no info", info, nil)
    T.truthy("but fails", failed)
    T.eq("and no TLS port", device.tlsPort, nil)
  end

  T.section("a unit answering on 443")
  do
    transfers = {}
    serve(function()
      return { code = 200, headers = JSON_HEADERS, body = INFO }
    end)
    local device = { ip = "192.0.2.21", port = 443, gen = 2 }
    Discovery.getInfo(device)
    T.eq("is asked over HTTPS", transfers[1] and transfers[1].url, "https://192.0.2.21:443/rpc/Shelly.GetDeviceInfo")
    T.eq("and kept on 443", device.tlsPort, 443)
  end

  T.section("a device on plain HTTP")
  do
    transfers = {}
    serve(function()
      return { code = 200, headers = JSON_HEADERS, body = INFO }
    end)
    local device = { ip = "192.0.2.22", port = 80, gen = 2 }
    local info
    Discovery.getInfo(device):next(function(result)
      info = result
    end)
    T.eq("is asked once", #transfers, 1)
    T.eq("over HTTP", transfers[1] and transfers[1].url, "http://192.0.2.22:80/rpc/Shelly.GetDeviceInfo")
    T.eq("and its info read", info and info.app, "S2PMG4")
    T.eq("with no TLS port", device.tlsPort, nil)
  end

  T.section("a device whose answer isn't JSON")
  do
    transfers = {}
    serve(function()
      return { code = 200, headers = { ["Content-Type"] = "text/html" }, body = "<html>not the device</html>" }
    end)
    local info, failed
    Discovery.getInfo({ ip = "192.0.2.23", port = 80, gen = 2 }):next(function(result)
      info = result
    end, function(err)
      failed = err
    end)
    T.eq("doesn't fail the search", failed, nil)
    T.eq("and gives no info", info, {})
  end
end

-- Tests for src/shelly/discovery.lua and src/shelly/mdns.lua: which mDNS answers are Shellys,
-- their generation, model and MAC, the name each Gen2 or later device gives over HTTP, and a
-- search's questions, timing and order.
do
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

  T.section("which device has a MAC")
  do
    local long, short = found[2], found[3]
    T.eq("its own", Discovery.matches(long, "02000000beef"), true)
    T.eq("another's", Discovery.matches(long, "0200000000ef"), false)
    T.eq("a short id, by the MAC's last 6 digits", Discovery.matches(short, "0200000a1b2c"), true)
    T.eq("another's", Discovery.matches(short, "0200000a1b2d"), false)
    T.eq("no MAC to compare", Discovery.matches(long, nil), nil)
    T.eq("fewer digits tell nothing", Discovery.matches({ id = "shelly1-1b2c", gen = 1 }, "0200000a1b2c"), nil)
    T.eq("nor does a later device's", Discovery.matches({ id = "shellyplus1-0a1b2c", gen = 2 }, "0200000a1b2c"), nil)
  end

  T.section("a Gen2 device seen only under HTTP keeps its generation")
  found = Discovery.devices({ answers[2] })
  T.eq("found", #found, 1)
  T.eq("Gen2 from TXT", found[1].gen, 2)

  T.section("a reflashed Shelly under HTTP is not a Gen1 Shelly")
  do
    local reflashed = "shelly-1-mini-gen3-433520"
    local heard = { { ip = "192.0.2.40", data = answer(HTTP, reflashed, reflashed, "192.0.2.40", {}) } }
    T.eq("a shelly- host name is left out", #Discovery.devices(heard), 0)
  end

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

  local Mdns = require("shelly.mdns")

  local function pointer(offset)
    return string.char(192 + math.floor(offset / 256), offset % 256)
  end

  local function rr(owner, rtype, data)
    return owner .. u16(rtype) .. u16(1) .. u32(120) .. u16(#data) .. data
  end

  -- A Gen2 device's answer as it compresses it: the question, then PTR, SRV and TXT in the answer
  -- section and each A record in the additional one, every name after the question's a pointer.
  -- An address given as { raw = bytes } is sent as those bytes.
  local function compressed(port, addresses, entries)
    local localAt = 12 + 8 + 5 -- "\5local" in the question's name
    local body = name("_SHELLY._tcp.local") .. u16(12) .. u16(1)
    local instanceAt = 12 + #body + 2 + 10
    body = body .. rr(pointer(12), 12, string.char(#PLUS) .. PLUS .. pointer(12))
    local hostAt = 12 + #body + 2 + 10 + 6
    -- The owner points at the instance name, itself a label and a pointer: two jumps.
    body = body
      .. rr(pointer(instanceAt), 33, u16(0) .. u16(0) .. u16(port) .. string.char(#PLUS) .. PLUS .. pointer(localAt))
    body = body .. rr(pointer(instanceAt), 16, txt(entries))
    local extra = {}
    for _, ip in ipairs(addresses) do
      extra[#extra + 1] = rr(pointer(hostAt), 1, type(ip) == "table" and ip.raw or ipv4(ip))
    end
    return u16(0) .. u16(0x8400) .. u16(1) .. u16(3) .. u16(0) .. u16(#extra) .. body .. table.concat(extra)
  end

  T.section("a compressed answer")
  do
    local msg = compressed(8080, { "192.0.2.60", "192.0.2.51" }, { "Gen=3", "app=Pro4PM" })
    local s = Mdns.services({ { data = msg, ip = "192.0.2.70" } }, SHELLY)
    T.eq("one instance", #s, 1)
    T.eq("its name, through the pointers", s[1] and s[1].name, PLUS)
    T.eq("its port from SRV", s[1] and s[1].port, 8080)
    T.eq("its host", s[1] and s[1].host, PLUS)
    T.eq("TXT keys read in lowercase", s[1] and s[1].txt.gen, "3")
    T.eq("the address from the additional section's A record", s[1] and s[1].ip, "192.0.2.60")
    s = Mdns.services({ { data = msg, ip = "192.0.2.51" } }, SHELLY)
    T.eq("of two addresses, the one that answered", s[1] and s[1].ip, "192.0.2.51")
    s = Mdns.services({ { data = compressed(0, {}, {}), ip = "192.0.2.70" } }, SHELLY)
    T.eq("SRV port 0: 80", s[1] and s[1].port, 80)
    T.eq("no A record: the sender's address", s[1] and s[1].ip, "192.0.2.70")
    s = Mdns.services({ { data = compressed(80, { { raw = "\192\0\2\61\0" } }, {}), ip = "192.0.2.70" } }, SHELLY)
    T.eq("an A record not 4 bytes long is not an address", s[1] and s[1].ip, "192.0.2.70")
  end

  T.section("malformed answers give nothing and never raise")
  do
    local msg = compressed(80, { "192.0.2.60" }, { "gen=2" })
    local raised = 0
    for n = 0, #msg - 1 do
      if not pcall(Mdns.services, { { data = msg:sub(1, n), ip = "192.0.2.70" } }, SHELLY) then
        raised = raised + 1
      end
    end
    T.eq("every cut-short answer read without an error", raised, 0)
    T.eq("cut inside the last record: the others read", #Mdns.records(msg:sub(1, #msg - 2)), 3)
    local loop = msg:sub(1, 12) .. "\192\12" .. msg:sub(15)
    T.eq("a pointer loop: nothing", #Mdns.services({ { data = loop, ip = "192.0.2.70" } }, SHELLY), 0)
    local query = msg:sub(1, 2) .. "\0\0" .. msg:sub(5)
    T.eq(
      "a query carrying answers is not an answer",
      #Mdns.services({ { data = query, ip = "192.0.2.70" } }, SHELLY),
      0
    )
    T.eq("another service is not this one", #Mdns.services({ { data = msg, ip = "192.0.2.70" } }, HTTP), 0)

    local one = u16(0) .. u16(0x8400) .. u16(0) .. u16(1) .. u16(0) .. u16(0)
    local reserved = one .. "\65" .. string.rep("a", 65) .. "\0" .. u16(12) .. u16(1) .. u32(120) .. u16(1) .. "\0"
    T.eq("a label length with the reserved bits: nothing", #Mdns.records(reserved), 0)
    local long = string.rep("\60" .. string.rep("a", 60), 5) .. "\0"
    T.eq(
      "a name over 255 bytes: nothing",
      #Mdns.records(one .. long .. u16(12) .. u16(1) .. u32(120) .. u16(1) .. "\0"),
      0
    )
    local other = rr(name(SHELLY), 12, name("a-long-instance-name." .. HTTP))
    T.eq(
      "a PTR to an instance of another service: nothing",
      #Mdns.services({ { data = one .. other, ip = "192.0.2.70" } }, SHELLY),
      0
    )

    local service = "\7_shelly\4_tcp\5local\0"
    local ptrs = {}
    for i = 1, 40 do
      local target = string.char(#tostring(i) + 1) .. "s" .. i .. service
      ptrs[i] = service .. "\0\12\0\1\0\0\0\10" .. string.char(0, #target) .. target
    end
    T.eq("40 records: 32 read", #Mdns.records("\0\0\132\0\0\0\0\40\0\0\0\0" .. table.concat(ptrs)), 32)
    local function asking(n)
      local q = "\0\12\0\1"
      local m = "\0\0\132\0\0" .. string.char(n) .. "\0\1\0\0\0\0" .. service .. q
      for _ = 2, n do
        m = m .. "\192\12" .. q
      end
      return m .. "\192\12\0\12\0\1\0\0\0\10\0\4\1s\192\12"
    end
    T.eq("32 questions, then the answer read", #Mdns.records(asking(32)), 1)
    T.eq("33 questions: nothing read", #Mdns.records(asking(33)), 0)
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
        return a.data, a.ip, a.port or 5353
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
  -- A search from a driver whose device websocket is connected leaves that connection alone.
  do
    local WebSocket = require("drivers-common-public.module.websocket")
    local ws = WebSocket:new("ws://192.0.2.10:80/rpc")
    local wsBinding
    for i = 6100, 6199 do
      if C4:GetBindingAddress(i) == "192.0.2.10" then
        wsBinding = i
      end
    end
    local createServer = C4.CreateServer
    C4.CreateServer = function()
      return true
    end
    T.truthy("the mDNS port opens", Discovery.openGroup())
    Discovery.closeGroup()
    C4.CreateServer = createServer
    T.truthy("the websocket took a connection", wsBinding ~= nil)
    T.eq("which still goes to its Shelly", C4:GetBindingAddress(wsBinding), "192.0.2.10")
    T.eq("and the mDNS group binding is freed", C4:GetBindingAddress(6300), "")
    ws:delete()
  end

  -- Asking from the mDNS port has its own section.
  Discovery.openGroup = function()
    return false
  end
  local asked = {}
  Discovery.getInfo = function(device)
    asked[#asked + 1] = device.ip
    if device.ip == "192.0.2.10" then
      return deferred.new():resolve({ name = "Porch Light", mac = "02000000C0DE", app = "Plus1PM", gen = 2 })
    end
    return deferred.new():reject("no answer")
  end

  T.section("a record's data is read only inside the record")
  do
    local service = "\7_shelly\4_tcp\5local\0"
    local instance = "\1x" .. service
    --- An answer of the given records, each {name, type, data}.
    local function answerOf(list)
      local out = { "\0\0\132\0\0\0\0" .. string.char(#list) .. "\0\0\0\0" }
      for _, r in ipairs(list) do
        out[#out + 1] = r[1] .. "\0" .. string.char(r[2]) .. "\0\1\0\0\0\10\0" .. string.char(#r[3]) .. r[3]
      end
      return table.concat(out)
    end
    local function services(data)
      return Mdns.services({ { data = data, ip = "192.0.2.60" } }, SHELLY)
    end
    local ptr = { service, 12, instance }
    local gen = "gen=2"

    local intoNext = answerOf({ { instance, 16, "\3a=1\20" .. gen }, { "\1h\5local\0", 1, "\192\0\2\61" } })
    local recs = Mdns.records(intoNext)
    T.eq("a TXT entry running into the next record: the entries before it kept", recs[1].txt.a, "1")
    T.eq("and it is dropped", recs[1].txt.gen, nil)
    T.eq("and the next record still read", recs[2] and recs[2].address, "192.0.2.61")
    local oneOver = answerOf({ { instance, 16, "\6" .. gen }, { "\1h\5local\0", 1, "\192\0\2\61" } })
    T.eq("an entry one byte longer than its record: dropped", Mdns.records(oneOver)[1].txt.gen, nil)

    local pastEnd = answerOf({ ptr, { instance, 16, "\40" .. gen } })
    T.eq("a TXT entry running past the message: dropped", Mdns.records(pastEnd)[2].txt.gen, nil)
    T.eq("and the device found without it", services(pastEnd)[1].txt.gen, nil)

    -- The A record's name is one 10-byte label: a 0-byte SRV would read its port from that
    -- label and its target from the "\4host\5local\0" inside it.
    local hostA = { "\10abcde\4host\5local\0", 1, "\192\0\2\62" }
    local shortSrv = answerOf({ ptr, { instance, 33, "" }, hostA })
    recs = Mdns.records(shortSrv)
    T.eq("an SRV shorter than its fields: no target", recs[2].target, nil)
    T.eq("and no port", recs[2].port, nil)
    T.eq("and the device found on port 80", services(shortSrv)[1].port, 80)

    local ptrPast = answerOf({ { service, 12, "\1x" }, { service, 16, "" } })
    T.eq("a PTR whose target runs into the next record: nothing", #services(ptrPast), 0)
    recs = Mdns.records(answerOf({ { service, 12, "\1x\5local" }, { "\0", 1, "\192\0\2\1" } }))
    T.eq("a PTR target one byte longer than its record: no target", recs[1].target, nil)
    T.eq("and the next record still read", recs[2] and recs[2].address, "192.0.2.1")

    local srvPast = answerOf({ ptr, { instance, 33, "\0\0\0\0\0\80\1h" }, { "\5local\0", 16, "" } })
    T.eq("an SRV whose target runs into the next record: no target", Mdns.records(srvPast)[2].target, nil)

    -- Byte 25, from 0, is the "local" label in the first record's name.
    local srv = Mdns.records(answerOf({ ptr, { instance, 33, "\0\0\0\0\31\144\1h\192\25" } }))[2]
    T.eq("an SRV target that points back into the message is read", srv.target and srv.target.key, "h.local")
    T.eq("with its port", srv.port, 8080)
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

  T.section("the log says why a device gave no info")
  do
    local getInfo = Discovery.getInfo
    local debug, log = {}, require("lib.logging")
    local logDebug = log.debug
    log.debug = function(_, text, ...)
      debug[#debug + 1] = string.format(text, ...)
    end
    -- As lib.http rejects, and as getInfo itself does.
    for _, why in ipairs({ { code = 0, error = "Timeout was reached" }, "redirected to another host" }) do
      Discovery.getInfo = function()
        return deferred.new():reject(why)
      end
      queued[1] = answers[1]
      Discovery.search()
      clock.run(2000)
      local want = "No device info from 192.0.2.10: " .. (type(why) == "table" and why.error or why)
      T.contains(want, table.concat(debug, "\n"), want)
    end
    log.debug = logDebug
    Discovery.getInfo = getInfo
  end

  T.section("only answers from the mDNS port count")
  asked = {}
  queued[1] = { ip = "192.0.2.80", port = 40000, data = answers[1].data }
  local fromPort
  Discovery.search({ names = false }):next(function(list)
    fromPort = list
  end)
  clock.run(2000)
  T.eq("an answer from another port is ignored", fromPort and #fromPort, 0)

  T.section("a question that can't be sent")
  local downClosed = false
  Discovery.openUdp = function()
    return {
      settimeout = function() end,
      setsockname = function() end,
      sendto = function()
        return nil, "network is down"
      end,
      close = function()
        downClosed = true
      end,
    }
  end
  local downErr
  Discovery.search():next(nil, function(e)
    downErr = e
  end)
  T.eq("rejects with the reason", downErr, "network is down")
  T.truthy("and closes the socket", downClosed)

  T.section("no UDP")
  Discovery.openUdp = function()
    return nil
  end
  local failed
  Discovery.search():next(nil, function(err)
    failed = err
  end)
  T.eq("rejects", failed, "UDP is not available")

  T.section("a Gen1 device's answer to the question from the mDNS port is taken")
  do
    Discovery.openUdp = function()
      return fakeUdp
    end
    local opened, closedGroup, groupSent = 0, 0, {}
    Discovery.openGroup = function()
      opened = opened + 1
      return true
    end
    Discovery.sendGroup = function(q)
      groupSent[#groupSent + 1] = q
    end
    Discovery.closeGroup = function()
      closedGroup = closedGroup + 1
    end
    sent, queued = {}, {}
    local gen1 = "shellyswitch25-02000000b025"
    local found
    Discovery.search({ names = false }):next(function(list)
      found = list
    end)
    T.eq("the mDNS port is opened for the search", opened, 1)
    T.eq("both questions asked from it", #groupSent, 2)
    T.contains("_http._tcp among them", groupSent[2], "\5_http\4_tcp\5local")
    Discovery.heard(answer(HTTP, gen1, gen1, "192.0.2.107", {}), "192.0.2.107", "5353")
    Discovery.heard(answer(HTTP, OLD_GEN1, OLD_GEN1, "192.0.2.21", {}), "192.0.2.21", "40000")
    clock.run(1000)
    T.eq("asked from it again after a second", #groupSent, 4)
    clock.run(1000)
    T.eq("closed when the search ends", closedGroup, 1)
    T.eq("the Gen1 device that answered there is found", found and #found, 1)
    T.eq("at its address", found and found[1] and found[1].ip, "192.0.2.107")
    T.eq("as Gen1", found and found[1] and found[1].gen, 1)
    Discovery.heard(answer(HTTP, OLD_GEN1, OLD_GEN1, "192.0.2.21", {}), "192.0.2.21", "5353")
    T.eq("an answer after the search is dropped", #found, 1)

    Discovery.openGroup = function()
      return false
    end
    closedGroup, groupSent, found = 0, {}, nil
    Discovery.search({ names = false }):next(function(list)
      found = list
    end)
    T.eq("another search holds the port: nothing asked from it", #groupSent, 0)
    clock.run(2000)
    T.truthy("and the search still answers", found)
    T.eq("and nothing to close", closedGroup, 0)
    T.eq("and says it had no turn there", Discovery.portTaken, true)

    Discovery.openGroup = function()
      return true
    end
    Discovery.search({ names = false })
    Discovery.serverStatus("5353", "ONLINE")
    Discovery.serverStatus(40001, "OFFLINE")
    clock.run(2000)
    T.eq("one with the port to itself doesn't", Discovery.portTaken, false)
    Discovery.serverStatus(5353, "OFFLINE")
    T.eq("nor once the port is let go after it", Discovery.portTaken, false)
    Discovery.search({ names = false })
    Discovery.serverStatus(5353, "OFFLINE")
    clock.run(2000)
    T.eq("a controller may refuse the port only after taking it", Discovery.portTaken, true)
  end

  clock.restore()
end

T.finish()
