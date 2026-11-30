-- Tests for src/shelly/discovery.lua's Discovery.getInfo: a found device's Shelly.GetDeviceInfo over
-- HTTP, and for a unit that accepts only encrypted connections, over HTTPS on the port it redirects to.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_discovery_info.lua

local T = require("testlib")
require("c4_shim")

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

T.finish()
