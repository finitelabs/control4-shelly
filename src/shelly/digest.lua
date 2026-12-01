-- SHA-256 digest auth for Gen2+ JSON-RPC, in the 2.x firmware's form: the user
-- is always admin, the realm is the device's auth_domain, the nonce is base64
-- text and nc an 8-hex-digit string that must strictly increase. Over RPC the
-- method and URI are the fixed strings dummy_method and dummy_uri.
-- The formulas are Shelly's published Gen2+ authentication ones; test_shelly_rpc.lua checks them against a
-- vector computed independently from those formulas, and the mock device verifies the same way.

local Digest = {}

Digest.USER = "admin"

local RPC_A2 = "dummy_method:dummy_uri"

--- Hex SHA-256 of a string.
--- @param text string The text to hash.
--- @return string hex The lower-case hex digest.
function Digest.sha256(text)
  return string.lower(C4:Hash("SHA256", text, { return_encoding = "HEX" }) or "")
end

--- A random client nonce.
--- @return string cnonce Eight hex digits.
function Digest.newCnonce()
  return string.format("%04x%04x", math.random(0, 0xffff), math.random(0, 0xffff))
end

--- The auth object a request carries to answer a challenge.
--- @param challenge table The device's 401 challenge { realm, nonce, algorithm? }.
--- @param password string The device password.
--- @param nc integer The nonce count, starting at 1 for each new nonce.
--- @param cnonce string The client nonce.
--- @return table auth The request's auth object.
function Digest.answer(challenge, password, nc, cnonce)
  local ha1 = Digest.sha256(Digest.USER .. ":" .. challenge.realm .. ":" .. password)
  local ha2 = Digest.sha256(RPC_A2)
  local ncText = string.format("%08x", nc)
  return {
    realm = challenge.realm,
    username = Digest.USER,
    nonce = challenge.nonce,
    cnonce = cnonce,
    nc = ncText,
    algorithm = "SHA-256",
    response = Digest.sha256(table.concat({ ha1, challenge.nonce, ncText, cnonce, "auth", ha2 }, ":")),
  }
end

return Digest
