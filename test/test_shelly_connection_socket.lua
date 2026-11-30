-- Tests for the WebSocket the connection opens to a Shelly, plain or encrypted.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_shelly_connection_socket.lua

local T = require("testlib")
require("c4_shim")

T.section("the WebSocket the connection opens")
do
  local opened = {}
  package.loaded["drivers-common-public.module.websocket"] = {
    new = function(_, url, headers, wssOptions)
      opened[#opened + 1] = { url = url, headers = headers, wssOptions = wssOptions }
      return nil
    end,
  }
  package.loaded["shelly.connection"] = nil
  local Connection = require("shelly.connection")
  local conn = Connection:new({ src = "c4-test", timerPrefix = "Tls", onStatus = function() end })
  conn:configure("192.0.2.10", "")
  T.eq("plain", opened[1] and opened[1].url, "ws://192.0.2.10/rpc")
  T.eq("with no TLS options", opened[1] and opened[1].wssOptions, nil)
  conn:configure("192.0.2.10", "", 443)
  T.eq("encrypted", opened[2] and opened[2].url, "wss://192.0.2.10/rpc")
  T.eq(
    "without checking the certificate Shelly's own CA signed",
    opened[2] and opened[2].wssOptions and opened[2].wssOptions.VERIFY_MODE,
    "none"
  )
  conn:stop()
  package.loaded["drivers-common-public.module.websocket"] = nil
end

T.finish()
