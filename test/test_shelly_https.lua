-- Tests for src/shelly/https.lua: the host and port of the HTTPS URL an encrypted-only Shelly
-- redirects to.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_https.lua

local T = require("testlib")

local Https = require("shelly.https")

local function both(url)
  local host, port = Https.parse(url)
  return tostring(host) .. " " .. tostring(port)
end

T.section("an https URL")
T.eq("with a port and a path", both("https://192.0.2.10:8443/rpc"), "192.0.2.10 8443")
T.eq("with no port: 443", both("https://192.0.2.10/rpc"), "192.0.2.10 443")
T.eq("with a port and no path", both("https://192.0.2.10:8443"), "192.0.2.10 8443")
T.eq("with neither", both("https://192.0.2.10"), "192.0.2.10 443")
T.eq("with a query and no path", both("https://192.0.2.10:8443?x=1"), "192.0.2.10 8443")
T.eq("in capitals", both("HTTPS://Shelly-Kitchen.local:9443/"), "shelly-kitchen.local 9443")
T.eq("an IPv6 host", both("https://[fe80::1]:8443/rpc"), "fe80::1 8443")
T.eq("an IPv6 host with no port", both("https://[fe80::1]/rpc"), "fe80::1 443")

T.section("not an https URL")
T.eq("http", both("http://192.0.2.10/rpc"), "nil nil")
T.eq("a relative Location", both("/rpc"), "nil nil")
T.eq("a port out of range", both("https://192.0.2.10:70000/"), "nil nil")
T.eq("nothing", both(nil), "nil nil")

T.finish()
