-- Tests for src/shelly/firmware_host.lua: the model's file from Shelly's list, saved where the controller serves it,
-- its address, and its removal.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_firmware_host.lua

local T = require("testlib")
require("c4_shim")
local deferred = require("deferred")
local http = require("lib.http")

local FirmwareHost = require("shelly.firmware_host")

local INDEX = {
  isok = true,
  data = {
    SHRGBW2 = {
      url = "http://firmware.shelly.cloud/gen1/SHRGBW2.zip",
      version = "20230913-113156/v1.14.0-gcb84623",
      beta_url = "http://firmware.shelly.cloud/gen1/rc/SHRGBW2.zip",
      beta_ver = "20231107-163952/v1.14.1-rc1-g0617c15",
    },
  },
}
local FILE = "PK\3\4" .. string.rep("\0\255firmware", 50)

local asked, answers = {}, {}
http.get = function(_, url, _, options)
  asked[#asked + 1] = { url = url, options = options }
  local answer = answers[url]
  if answer == nil then
    return deferred.new():reject({ error = "HTTP GET request to " .. url .. " failed" })
  end
  return deferred.new():resolve({ code = 200, body = answer })
end

local function settle(promise)
  local result, failure
  promise:next(function(r)
    result = r
  end, function(e)
    failure = e
  end)
  return result, failure
end

local served = ShimFiles("C4Z/www")

T.section("serving the model's file")
do
  answers = { [FirmwareHost.INDEX_URL] = INDEX, [INDEX.data.SHRGBW2.url] = FILE }
  local host = FirmwareHost:new("firmware-88.zip")
  T.eq("serves a Gen1 model", host:serves("SHRGBW2"), true)
  T.eq("not a Gen2 one", host:serves("S3SW-001X16EU"), false)
  local file = settle(host:prepare("SHRGBW2", "stable"))
  T.eq(
    "the address is the driver's www folder on the controller",
    file.url,
    "http://10.0.0.1/driver/example/firmware-88.zip"
  )
  T.eq("with the version Shelly lists", file.version, "1.14.0")
  T.eq("the file holds every byte", served["firmware-88.zip"], FILE)
  T.eq("downloaded as it came, within a size limit", asked[#asked].options.rawBody, true)
  T.truthy("with a size limit", asked[#asked].options.maxBytes)

  answers[INDEX.data.SHRGBW2.beta_url] = "beta"
  file = settle(host:prepare("SHRGBW2", "beta"))
  T.eq("the beta stage takes the beta file", served["firmware-88.zip"], "beta")
  T.eq("and its version", file.version, "1.14.1-rc1")

  local stale = "stale"
  answers[INDEX.data.SHRGBW2.url] = stale
  file = settle(host:prepare("SHRGBW2", "stable", function()
    return false
  end))
  T.eq("a download no longer wanted gives nothing", file, nil)
  T.eq("and leaves the file a newer update serves", served["firmware-88.zip"], "beta")
  answers[INDEX.data.SHRGBW2.url] = FILE

  host:remove()
  T.eq("removed", served["firmware-88.zip"], nil)
  host:remove()
  T.eq("removing again is harmless", served["firmware-88.zip"], nil)
end

T.section("what can't be served")
do
  local host = FirmwareHost:new("firmware-89.zip")
  local _, err = settle(host:prepare(nil, "stable"))
  T.eq("an unknown model", err, "the Shelly's model isn't known")
  _, err = settle(host:prepare("SHSW-1", "stable"))
  T.eq("a model Shelly doesn't list", err, "Shelly lists no firmware for SHSW-1")
  answers = { [FirmwareHost.INDEX_URL] = INDEX }
  _, err = settle(host:prepare("SHRGBW2", "stable"))
  T.eq("a failed download says why", err, "HTTP GET request to " .. INDEX.data.SHRGBW2.url .. " failed")
  T.eq("and leaves no file", served["firmware-89.zip"], nil)
  answers[INDEX.data.SHRGBW2.url] = ""
  _, err = settle(host:prepare("SHRGBW2", "stable"))
  T.eq("an empty download", err, "the download was empty")
end

T.finish()
