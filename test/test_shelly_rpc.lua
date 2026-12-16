-- Tests for src/shelly/digest.lua and src/shelly/rpc.lua: the 2.x digest
-- answer, request framing, challenge retries and notifications.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_rpc.lua

local T = require("testlib")
require("c4_shim")

local JSON = require("JSON")
local Digest = require("shelly.digest")
local RpcClient = require("shelly.rpc")

-- Computed with Python's hashlib from the Authentication page's formulas; the
-- mock's test_auth.py checks itself against the same numbers.
local VECTOR = {
  realm = "shellyplus1-02000000c0de",
  password = "mock-password",
  nonce = "bW9jay1ub25jZS0wMDAx",
  cnonce = "0a1b2c3d",
  ha1 = "83e7dcc65160b684ddf5fa63936c2dd1c76122c4cee5a7fb2bdbcbda553a9302",
  response = "aa9ab6a33f13b4bbcce7a17cbdb4466c0713ac9ba4f498cd8af0d43e6d507e65",
}

T.section("digest")
local answer = Digest.answer({ realm = VECTOR.realm, nonce = VECTOR.nonce }, VECTOR.password, 1, VECTOR.cnonce)
if C4.SHIM_HAS_CRYPTO then
  T.eq("ha1", Digest.sha256("admin:" .. VECTOR.realm .. ":" .. VECTOR.password), VECTOR.ha1)
  T.eq("response", answer.response, VECTOR.response)
else
  print("  skip no crypto backend on this host, C4:Hash did not run")
end
T.eq("nc is eight hex digits", answer.nc, "00000001")
T.eq("nc 26 in hex", Digest.answer({ realm = "r", nonce = "n" }, "p", 26, "c").nc, "0000001a")
T.eq("username", answer.username, "admin")
T.eq("algorithm", answer.algorithm, "SHA-256")
T.truthy("cnonce is eight hex digits", Digest.newCnonce():match("^%x%x%x%x%x%x%x%x$"))

--- A client wired to a list of sent frames.
local function newClient(password, forgetful)
  local sent, notes = {}, {}
  local client = RpcClient:new({
    src = "c4-test",
    send = function(text)
      sent[#sent + 1] = JSON:decode(text)
    end,
    password = function()
      return password
    end,
    forgetful = forgetful and function()
      return true
    end,
    onNotify = function(method, params)
      notes[#notes + 1] = { method = method, params = params }
    end,
  })
  return client, sent, notes
end

--- Capture a deferred's outcome.
local function outcome(d)
  local out = {}
  d:next(function(v)
    out.ok = v
  end, function(e)
    out.err = e
  end)
  return out
end

local function challengeFrame(id, extra)
  local ch = { auth_type = "digest", nonce = "Tk9OQ0UtMQ==", realm = "shellyplus1-abc", algorithm = "SHA-256" }
  for k, v in pairs(extra or {}) do
    ch[k] = v
  end
  return JSON:encode({ id = id, src = "dev", error = { code = 401, message = JSON:encode(ch) } })
end

T.section("framing")
do
  local client, sent = newClient("")
  local out = outcome(client:call("Switch.Set", { id = 0, on = true }))
  T.eq("id", sent[1].id, 1)
  T.eq("src", sent[1].src, "c4-test")
  T.eq("method", sent[1].method, "Switch.Set")
  T.eq("params", sent[1].params.on, true)
  T.eq("no auth before a challenge", sent[1].auth, nil)
  client:handleMessage(JSON:encode({ id = 1, src = "dev", result = { was_on = false } }))
  T.eq("result", out.ok and out.ok.was_on, false)
  T.eq("next id", client.nextId, 2)
  client:handleMessage("not json")
  client:handleMessage(JSON:encode({ id = 99, result = {} }))
  T.eq("stray frames leave nothing pending", next(client.pending), nil)
end
do
  local texts = {}
  local client = RpcClient:new({
    src = "c4-test",
    send = function(text)
      texts[#texts + 1] = text
    end,
    password = function()
      return ""
    end,
  })
  client:call("Enum.Set", { id = 200, value = RpcClient.NULL })
  T.truthy("NULL goes as a JSON null", texts[1]:find('"value":null', 1, true))
end

T.section("challenge")
do
  local client, sent = newClient("pw")
  local out = outcome(client:call("Shelly.GetStatus"))
  client:handleMessage(challengeFrame(1))
  T.eq("resent once", #sent, 2)
  local auth = sent[2].auth
  T.truthy("resend carries auth", auth)
  T.eq("same id", sent[2].id, 1)
  T.eq("realm from the challenge", auth.realm, "shellyplus1-abc")
  T.eq("nc starts at 1", auth.nc, "00000001")
  local expect = Digest.answer({ realm = "shellyplus1-abc", nonce = "Tk9OQ0UtMQ==" }, "pw", 1, auth.cnonce)
  T.eq("response", auth.response, expect.response)
  client:handleMessage(JSON:encode({ id = 1, result = { ok = true } }))
  T.truthy("resolved after auth", out.ok and out.ok.ok)
  client:call("Shelly.GetConfig")
  T.eq("later calls carry the next nc", sent[3].auth.nc, "00000002")
  client:call("Shelly.GetDeviceInfo", nil, true)
  T.eq("but an open one goes without the login", sent[4].auth, nil)
  client:handleMessage(challengeFrame(3))
  T.eq("unless the device asks for it", sent[5].auth and sent[5].auth.nc, "00000003")
end

do
  local client, sent = newClient("wrong")
  local out = outcome(client:call("Shelly.GetStatus"))
  client:handleMessage(challengeFrame(1))
  client:handleMessage(challengeFrame(1))
  T.eq("a second 401 is not retried", #sent, 2)
  T.eq("rejected with 401", out.err and out.err.code, 401)
  client:call("Shelly.GetStatus")
  T.eq("and the next call waits to be asked for the login", sent[3].auth, nil)
end

-- A device that may have refused the right password once is asked a second time.
for _, last in ipairs({ 401, 429 }) do
  local client, sent = newClient("wrong", true)
  local out = outcome(client:call("Shelly.GetStatus"))
  client:handleMessage(challengeFrame(1))
  client:handleMessage(challengeFrame(1))
  T.eq("a forgetful device's second 401 is answered too", #sent, 3)
  client:handleMessage(
    last == 401 and challengeFrame(1)
      or JSON:encode({ id = 1, error = { code = 429, message = "Too many failed attempts" } })
  )
  T.eq("a third answer isn't, after a " .. last, #sent, 3)
  T.eq("which is the password's refusal, after a " .. last, out.err and out.err.code, 401)
  client:call("Shelly.GetStatus")
  T.eq("and the next call waits to be asked for the login, after a " .. last, sent[4].auth, nil)
end

do
  local client, sent = newClient("wrong")
  local out = outcome(client:call("Shelly.GetStatus"))
  client:handleMessage(challengeFrame(1))
  client:handleMessage(JSON:encode({ id = 1, error = { code = 429, message = "Too many failed attempts" } }))
  T.eq("a login that brings the lockout is rejected with it", out.err and out.err.code, 429)
  client:call("Shelly.GetStatus")
  T.eq("and the next call waits to be asked for the login too", sent[3].auth, nil)
end

do
  local client, sent = newClient("")
  local out = outcome(client:call("Shelly.GetStatus"))
  client:handleMessage(challengeFrame(1))
  T.eq("no password, no retry", #sent, 1)
  T.eq("no password rejects 401", out.err and out.err.code, 401)
end

do
  local client, sent = newClient("pw")
  local out = outcome(client:call("Shelly.GetStatus"))
  client:handleMessage(challengeFrame(1))
  client:handleMessage(challengeFrame(1, { stale = true, nonce = "Tk9OQ0UtMg==" }))
  T.eq("a stale nonce gets its own retry", #sent, 3)
  T.eq("stale retry uses the new nonce", sent[3].auth.nonce, "Tk9OQ0UtMg==")
  T.eq("stale retry restarts nc", sent[3].auth.nc, "00000001")
  T.eq("still pending", out.ok == nil and out.err == nil, true)
end

do
  local client, sent = newClient("pw")
  client:call("Shelly.GetStatus")
  client:call("Shelly.GetConfig")
  client:handleMessage(challengeFrame(1))
  client:handleMessage(challengeFrame(2))
  T.eq("both calls resent", #sent, 4)
  T.eq("first resend nc", sent[3].auth.nc, "00000001")
  T.eq("a second 401 with the same nonce keeps counting", sent[4].auth.nc, "00000002")
end

do
  local client = newClient("pw")
  local out = outcome(client:call("Shelly.GetStatus"))
  client:handleMessage(JSON:encode({ id = 1, error = { code = 429, message = "Too many failed attempts" } }))
  T.eq("429 rejects", out.err and out.err.code, 429)
end

do
  local client = newClient("pw")
  local out = outcome(client:call("Shelly.GetStatus"))
  client:failAll("disconnected")
  T.eq("failAll rejects with -1", out.err and out.err.code, -1)
  T.eq("failAll empties pending", next(client.pending), nil)
end

T.section("notifications")
do
  local client, _, notes = newClient("")
  client:handleMessage(
    '{"src":"dev","dst":"c4-test","method":"NotifyStatus","params":{"ts":1.5,"switch:0":{"output":true,"timer_started_at":null}}}'
  )
  T.eq("one notification", #notes, 1)
  T.eq("method", notes[1].method, "NotifyStatus")
  T.eq("value", notes[1].params["switch:0"].output, true)
  T.eq("null kept as NULL", notes[1].params["switch:0"].timer_started_at, RpcClient.NULL)
  local out = outcome(client:call("Shelly.GetStatus"))
  client:handleMessage('{"id":1,"result":{"sys":{"available_updates":null,"uptime":5}}}')
  T.eq("results drop nulls", out.ok.sys.available_updates, nil)
  T.eq("results keep values", out.ok.sys.uptime, 5)
end

T.finish()
