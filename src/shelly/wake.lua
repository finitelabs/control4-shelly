-- What a battery Shelly needs that a powered one doesn't: telling one apart,
-- the webhooks that make it report to the controller while it sleeps, and
-- reading what a webhook brings back.
--
-- A battery Shelly holds no WebSocket while it sleeps. It wakes on a change
-- or on its wakeup period, and then calls each webhook set for the event. The
-- driver sets its webhooks while the device is awake, names each one with its
-- own prefix, and never edits or removes one without both that prefix and its
-- key, but for those a removed Shelly driver left, which would keep the device's
-- few places. Each webhook's URL carries the component and event, the event's
-- readings as ${ev.*} tokens the device fills in, the device's MAC, and last the
-- driver's key, which the listener asks of every report.

require("lib.utils")
require("drivers-common-public.global.url")

--- Apps that always run on batteries.
local BATTERY_APPS = { HTG3 = true, FloodSensorG4 = true }

--- Webhooks a battery Shelly keeps.
local BATTERY_HOOK_LIMIT = 10

--- The longest URL a webhook takes.
local URL_LIMIT = 300

--- The events each component type reports, and the readings each carries as
--- query name and ${ev.*} field. A status patch for the component follows from
--- the readings, or from `status` for an event that carries none. A `varies`
--- event is one only some models have: a webhook for one the device lacks is
--- refused, so it is asked for only where the device lists it.
local EVENTS = {
  temperature = { { event = "change", readings = { tC = "tC", tF = "tF" } } },
  humidity = { { event = "change", readings = { rh = "rh" } } },
  illuminance = { { event = "change", readings = { lux = "lux" } } },
  flood = {
    { event = "alarm", status = { alarm = true } },
    { event = "alarm_off", status = { alarm = false } },
    { event = "cable_unplugged", status = { errors = { "cable_unplugged" } }, varies = true },
  },
  smoke = {
    { event = "alarm", status = { alarm = true } },
    { event = "alarm_off", status = { alarm = false } },
  },
}

local Wake = {}

--- The path a webhook calls on the driver's listener.
Wake.PATH = "/shelly"

--- Whether a device runs on batteries and sleeps between reports.
--- @param info table|nil Shelly.GetDeviceInfo's result.
--- @param config table|nil Shelly.GetConfig's result.
--- @param status table|nil Shelly.GetStatus's result.
--- @return boolean battery
function Wake.isBattery(info, config, status)
  if type(info) == "table" and BATTERY_APPS[info.app] then
    return true
  end
  local sys = type(config) == "table" and config.sys or nil
  if
    type(sys) == "table" and (sys.wakeup_period ~= nil or (type(sys.sleep) == "table" and sys.sleep.wakeup_period))
  then
    return true
  end
  for key, value in pairs(type(status) == "table" and status or {}) do
    if key:match("^devicepower:%d+$") and type(value) == "table" then
      local external = type(value.external) == "table" and value.external.present
      if not external then
        return true
      end
    end
  end
  return false
end

--- The prefix of every webhook name one driver owns.
--- @param owner string|number The driver's device id.
--- @return string prefix
function Wake.prefix(owner)
  return "c4-" .. tostring(owner) .. "-"
end

--- Whether a URL carries a key as its k parameter.
--- @param url any
--- @param key string
--- @return boolean carries
function Wake.carries(url, key)
  local query = type(url) == "string" and url:match("%?(.*)$")
  return query ~= nil and ("&" .. query .. "&"):find("&k=" .. key .. "&", 1, true) ~= nil
end

--- @param url any
--- @return string|nil host What a URL calls, when it is in the form of a Shelly driver's: nil for any other.
--- @return string|nil path
--- @return string|nil key
local function driverUrl(url)
  local host, path, query = tostring(url):match("^http://([^/:?]+):%d+(/[^?]*)%?(.*)$")
  local key = query and ("&" .. query .. "&"):match("&k=(%x+)&")
  if key and #key == 32 then
    return host, path, key
  end
end

--- Whether a URL on a device is another Shelly driver's: it calls this controller on the same path as the driver's own,
--- with another key. It was left by one since removed unless another in the project is set up for the device.
--- @param url any
--- @param own string The driver's own URL for the same use.
--- @return boolean leftover
function Wake.leftover(url, own)
  local host, path, key = driverUrl(url)
  local ownHost, ownPath, ownKey = driverUrl(own)
  return key ~= nil and host == ownHost and path == ownPath and key ~= ownKey
end

--- @class ShellyWakeHook A webhook the driver wants on a device.
--- @field name string The webhook's name, which starts with the driver's prefix.
--- @field cid integer The component's id.
--- @field event string The device's event, as temperature.change.
--- @field url string The URL the device calls.
--- @field onlyKept boolean|nil Whether it is kept up where the device has it and not added where it hasn't, as
---   whether the device reports its event isn't known.

--- @class ShellyWakeUpdate A webhook on the device to change.
--- @field id integer Its id on the device.
--- @field want ShellyWakeHook What it should be.

--- @class ShellyWakeReport What a webhook brought.
--- @field key string Its component's key.
--- @field patch table<string, any>|nil The component's status fields it tells, when it tells any.
--- @field event ShellyNotifyEvent

--- @class ShellyWakePlan What to change so a device has the wanted webhooks.
--- @field create ShellyWakeHook[] Webhooks to add.
--- @field update ShellyWakeUpdate[] Webhooks to change.
--- @field delete integer[] Ids of webhooks to remove.
--- @field skipped ShellyWakeHook[] Webhooks left out: the URL is too long, or the device keeps no more.

--- Whether the webhooks a device should have depend on which events it lists.
--- @param status table Shelly.GetStatus's result.
--- @return boolean needs
function Wake.needsSupported(status)
  for key in pairs(status) do
    for _, spec in ipairs(EVENTS[key:match("^(%a+):%d+$")] or {}) do
      if spec.varies then
        return true
      end
    end
  end
  return false
end

--- The webhooks a device should have, one per component and event it reports.
--- @param status table Shelly.GetStatus's result.
--- @param owner string|number The driver's device id.
--- @param base string The listener's URL, as http://192.0.2.1:41234.
--- @param driverKey string The driver's key, which every report must carry.
--- @param mac string|nil The device's MAC, which tells its reports from those of a Shelly the driver had before.
--- @param supported? table<string, any> The events the device lists, as flood.alarm, for those that vary by model;
---   nil while its list isn't known.
--- @return ShellyWakeHook[] wanted In a fixed order.
function Wake.wanted(status, owner, base, driverKey, mac, supported)
  local keys = {}
  for key in pairs(type(status) == "table" and status or {}) do
    local kind = key:match("^(%a+):%d+$")
    if kind and EVENTS[kind] then
      keys[#keys + 1] = key
    end
  end
  table.sort(keys)
  local hooks = {}
  for _, key in ipairs(keys) do
    local kind, id = key:match("^(%a+):(%d+)$")
    for _, spec in ipairs(EVENTS[kind]) do
      local event = kind .. "." .. spec.event
      if not spec.varies or not supported or supported[event] ~= nil then
        local query = { "c=" .. kind .. ":" .. id, "e=" .. spec.event }
        local names = TableKeys(spec.readings)
        table.sort(names)
        for _, name in ipairs(names) do
          query[#query + 1] = name .. "=${ev." .. spec.readings[name] .. "}"
        end
        if mac then
          query[#query + 1] = "m=" .. mac
        end
        query[#query + 1] = "k=" .. driverKey
        hooks[#hooks + 1] = {
          name = Wake.prefix(owner) .. kind .. id .. "-" .. spec.event,
          cid = tonumber(id),
          event = event,
          url = base .. Wake.PATH .. "?" .. table.concat(query, "&"),
          onlyKept = spec.varies and not supported or nil,
        }
      end
    end
  end
  return hooks
end

--- Whether a webhook is the driver's: named with its prefix, and with a URL that carries its key.
--- @param hook table One of Webhook.List's hooks.
--- @param prefix string
--- @param key string
--- @return boolean
local function owned(hook, prefix, key)
  local name = type(hook.name) == "string" and hook.name or ""
  if name:sub(1, #prefix) ~= prefix then
    return false
  end
  for _, url in ipairs(type(hook.urls) == "table" and hook.urls or {}) do
    if Wake.carries(url, key) then
      return true
    end
  end
  return false
end

--- Whether a webhook was left by a Shelly driver since removed: named as one's, and every URL in it is one's.
--- @param hook table One of Webhook.List's hooks.
--- @param own string One of the driver's own URLs.
--- @return boolean
local function leftover(hook, own)
  local urls = type(hook.urls) == "table" and hook.urls or {}
  if #urls == 0 or not tostring(hook.name):match("^c4%-%d+%-") then
    return false
  end
  for _, url in ipairs(urls) do
    if not Wake.leftover(url, own) then
      return false
    end
  end
  return true
end

--- What to change so a device has the wanted webhooks, touching only the driver's own and those a removed one left.
--- @param hooks table[] Webhook.List's hooks.
--- @param wanted ShellyWakeHook[] Wake.wanted's result.
--- @param owner string|number The driver's device id.
--- @param key string The driver's key.
--- @param shared? boolean Whether another driver in the project is set up for the device, so none count as left.
--- @param limit? integer Webhooks the device keeps, BATTERY_HOOK_LIMIT when not given.
--- @return ShellyWakePlan plan
function Wake.plan(hooks, wanted, owner, key, shared, limit)
  limit = limit or BATTERY_HOOK_LIMIT
  local prefix = Wake.prefix(owner)
  local plan = { create = {}, update = {}, delete = {}, skipped = {} }
  local own, foreign = {}, 0
  for _, hook in ipairs(type(hooks) == "table" and hooks or {}) do
    local name = type(hook.name) == "string" and hook.name or ""
    if owned(hook, prefix, key) then
      own[name] = own[name] or {}
      table.insert(own[name], hook)
    elseif not shared and wanted[1] and leftover(hook, wanted[1].url) then
      plan.delete[#plan.delete + 1] = hook.id
    else
      foreign = foreign + 1
    end
  end
  local used = foreign
  for _, want in ipairs(wanted) do
    local found = own[want.name] and table.remove(own[want.name], 1)
    if #want.url > URL_LIMIT then
      plan.skipped[#plan.skipped + 1] = want
      if found then
        plan.delete[#plan.delete + 1] = found.id
      end
    elseif found then
      used = used + 1
      local urls = type(found.urls) == "table" and found.urls or {}
      if
        found.event ~= want.event
        or found.cid ~= want.cid
        or found.enable == false
        or #urls ~= 1
        or urls[1] ~= want.url
      then
        plan.update[#plan.update + 1] = { id = found.id, want = want }
      end
    elseif not want.onlyKept then
      plan.create[#plan.create + 1] = want
    end
  end
  for _, left in pairs(own) do
    for _, hook in ipairs(left) do
      plan.delete[#plan.delete + 1] = hook.id
    end
  end
  table.sort(plan.delete)
  local room = math.max(limit - used, 0)
  while #plan.create > room do
    table.insert(plan.skipped, table.remove(plan.create))
  end
  return plan
end

--- Decode a URL query string.
--- @param query string|nil Such as c=temperature%3A0&tC=21.5.
--- @return table<string, string> params
function Wake.decodeQuery(query)
  local params = {}
  for pair in tostring(query or ""):gmatch("[^&]+") do
    local name, value = pair:match("^([^=]*)=?(.*)$")
    if name and name ~= "" then
      params[URLDecode(name, true)] = URLDecode(value or "", true)
    end
  end
  return params
end

--- Read what a webhook brought: a status patch for its component and the event.
--- @param params table<string, string> The webhook's query.
--- @return ShellyWakeReport|nil report nil when the webhook isn't one of the driver's.
function Wake.parse(params)
  local key = type(params) == "table" and params.c or nil
  local kind, id = tostring(key or ""):match("^(%a+):(%d+)$")
  local name = params and params.e
  local spec
  for _, candidate in ipairs(kind and EVENTS[kind] or {}) do
    if candidate.event == name then
      spec = candidate
    end
  end
  if not spec then
    return nil
  end
  local patch = {}
  for field, value in pairs(spec.status or {}) do
    patch[field] = value
  end
  for query, field in pairs(spec.readings or {}) do
    local number = tofinite(params[query])
    if number then
      patch[field] = number
    end
  end
  return {
    key = key,
    patch = next(patch) and patch or nil,
    event = { component = key, id = tonumber(id), event = name },
  }
end

return Wake
