-- Gen2+ JSON-RPC 2.0 framing over any text transport. Matches replies to calls
-- by id, answers digest challenges, and hands notifications to a callback.
-- Once the device has sent a challenge, every request but an open one carries
-- an auth object with the next nc, as the device checks each request on its
-- own.

require("lib.utils")

local log = require("lib.logging")
local deferred = require("deferred")
local JSON = require("JSON")
local Digest = require("shelly.digest")

--- Stands in for a JSON null so a NotifyStatus delta can say a key went away.
local NULL = setmetatable({}, {
  __tostring = function()
    return "null"
  end,
})

--- The errors that are no refusal by the device: the connection dropped, the login or too many calls stopped the call,
--- it ran out of time, or the device couldn't just then.
local NOT_REFUSED = { [-1] = true, [401] = true, [429] = true, [-104] = true, [-114] = true }

--- @class RpcError
--- @field code integer The JSON-RPC error code, 401 for auth and 429 for backoff.
--- @field message string The device's message.

--- @class RpcCall A call waiting for its reply.
--- @field id integer Its request id.
--- @field method string
--- @field params table|nil
--- @field open boolean|nil Whether it goes without the login, until the device asks for it.
--- @field d Deferred The caller's answer.
--- @field answered integer|nil How many challenges it was sent again to answer.
--- @field staleRetried boolean|nil Whether it was sent again for a nonce gone stale.

--- @class ShellyNotifyEvent One event of a NotifyEvent. A Gen1 report and a webhook are turned into the same.
--- @field component string The key of the component it is of, as input:0, bthome or sys.
--- @field id integer|nil That component's id.
--- @field event string What happened, as btn_down, config_changed or ota_progress.
--- @field idx integer|nil Which of a BLU device's buttons.
--- @field packet_id integer|nil The packet id of a BLU device's report.
--- @field device BluDiscovered|nil The BLU device a scan heard.
--- @field progress_percent number|nil How far an update is.
--- @field msg string|nil Why an update failed.
--- @field restart_required boolean|nil Whether the setting that changed takes a restart.

--- @class RpcClient
--- @field src string The source id the device addresses its replies to.
--- @field nextId integer The id of the next request.
--- @field pending table<integer, RpcCall> Calls waiting for a reply, by id.
--- @field challenge ShellyDigestChallenge|nil The device's last digest challenge.
--- @field nc integer The nonce count used with the current challenge.
--- @field send fun(text: string) Sends one text frame to the device.
--- @field password fun(): string Returns the device password, or "" for none.
--- @field forgetful fun(): boolean|nil Whether the device may have refused the right password once.
--- @field onNotify fun(method: string, params: table)|nil Receives the device's notifications.
local RpcClient = {}
RpcClient.__index = RpcClient

RpcClient.NULL = NULL

--- Replace every NULL in a decoded value with nil.
--- @param value any The decoded value.
--- @return any value The value without NULL entries.
local function stripNulls(value)
  if value == NULL then
    return nil
  end
  if type(value) == "table" then
    for k, v in pairs(value) do
      value[k] = stripNulls(v)
    end
  end
  return value
end
RpcClient.stripNulls = stripNulls

--- Create a client. forgetful says whether the device may have refused the right password once, so a call answers a
--- second challenge before its login counts as refused.
--- @param opts table { src: string, send: fun(text: string), password: fun(): string, forgetful?: fun(): boolean, onNotify: fun(method: string, params: table) }
--- @return RpcClient client A new client.
function RpcClient:new(opts)
  local instance = setmetatable({}, self)
  instance.src = opts.src
  instance.send = opts.send
  instance.password = opts.password
  instance.forgetful = opts.forgetful
  instance.onNotify = opts.onNotify
  instance.nextId = 1
  instance.pending = {}
  instance.challenge = nil
  instance.nc = 0
  return instance
end

--- Forget the current challenge, so the next request goes without auth.
function RpcClient:resetAuth()
  self.challenge = nil
  self.nc = 0
end

--- @private
function RpcClient:_sendFrame(call)
  local frame = { id = call.id, src = self.src, method = call.method, params = call.params }
  local password = self.password() or ""
  if self.challenge and password ~= "" and not call.open then
    self.nc = self.nc + 1
    frame.auth = Digest.answer(self.challenge, password, self.nc, Digest.newCnonce())
  end
  log:ultra("RpcClient: send %s (id %s)", call.method, call.id)
  self.send(JSON:encode(frame, nil, { null = NULL }))
end

--- Call a method on the device.
--- @param method string The method, such as Shelly.GetStatus.
--- @param params? table The method's params.
--- @param open? boolean Sent without the login, for a method that needs none, unless the device asks for it.
--- @return Deferred result Resolves with the result, rejects with an RpcError.
function RpcClient:call(method, params, open)
  local call = { id = self.nextId, method = method, params = params, open = open, d = deferred.new() }
  self.nextId = self.nextId + 1
  self.pending[call.id] = call
  self:_sendFrame(call)
  return call.d
end

--- @private
function RpcClient:_answerChallenge(call, err)
  local ok, challenge = pcall(JSON.decode, JSON, tostring(err.message))
  if not ok or type(challenge) ~= "table" or not challenge.nonce or not challenge.realm then
    return false
  end
  -- Calls answered with the same nonce share one nc sequence; the device rejects a repeated nc.
  if not self.challenge or self.challenge.nonce ~= challenge.nonce then
    self.nc = 0
  end
  self.challenge = challenge
  if (self.password() or "") == "" then
    return false
  end
  -- A stale nonce is the device's clock, not a wrong password, so it gets its own retry.
  if challenge.stale then
    if call.staleRetried then
      return false
    end
    call.staleRetried = true
  elseif (call.answered or 0) >= (self.forgetful and self.forgetful() and 2 or 1) then
    return false
  else
    call.answered = (call.answered or 0) + 1
  end
  call.open = false
  self:_sendFrame(call)
  return true
end

--- Handle one text message from the device.
--- @param text string The message.
function RpcClient:handleMessage(text)
  local ok, frame = pcall(JSON.decode, JSON, text, nil, { null = NULL })
  if not ok or type(frame) ~= "table" then
    log:warn("Ignoring a message from the device that is not JSON")
    return
  end
  if frame.id ~= nil and frame.id ~= NULL then
    local call = self.pending[frame.id]
    if not call then
      log:debug("Ignoring a reply to unknown request %s", frame.id)
      return
    end
    local err = stripNulls(frame.error)
    if type(err) == "table" then
      if err.code == 401 and self:_answerChallenge(call, err) then
        return
      end
      if err.code == 429 and (call.answered or 0) > 1 then
        -- The device refused this call's login and then began its lockout. Passed on as a lockout, a wrong password
        -- would be sent again after each one.
        err.code = 401
      end
      if err.code == 401 or err.code == 429 then
        -- Kept, it would make the next try send a refused login once more than it needs to, and the device counts each.
        self:resetAuth()
      end
      self.pending[frame.id] = nil
      call.d:reject({ code = tointeger(err.code) or 0, message = tostring(err.message or "") })
      return
    end
    self.pending[frame.id] = nil
    call.d:resolve(stripNulls(frame.result))
    return
  end
  if type(frame.method) == "string" and self.onNotify then
    self.onNotify(frame.method, type(frame.params) == "table" and frame.params or {})
  end
end

--- Reject every call still waiting for a reply.
--- @param reason string Why, such as "disconnected".
function RpcClient:failAll(reason)
  local pending = self.pending
  self.pending = {}
  for _, call in pairs(pending) do
    call.d:reject({ code = -1, message = reason })
  end
end

--- Whether an error is no refusal by the device, so the call is worth making again.
--- @param err any What the call was rejected with.
--- @return boolean notRefused
function RpcClient.notRefused(err)
  return NOT_REFUSED[Select(err, "code")] == true
end

return RpcClient
