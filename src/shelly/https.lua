-- Where an HTTPS URL points: its host and port. A unit that accepts only encrypted connections
-- redirects to one, and the connection and discovery read it the same way.

local Https = {}

--- The host and port of an https URL, with or without a path; the port is 443 when it names none.
--- @param url string|nil
--- @return string|nil host Lowercase, without the brackets of an IPv6 address; nil when url isn't https.
--- @return integer|nil port
function Https.parse(url)
  if type(url) ~= "string" then
    return nil, nil
  end
  local authority = url:match("^%s*[Hh][Tt][Tt][Pp][Ss]://([^/?#%s]+)")
  if not authority then
    return nil, nil
  end
  authority = authority:gsub("^.*@", "")
  local host, port = authority:match("^%[([^%]]+)%]:?(%d*)$")
  if not host then
    host, port = authority:match("^([^:]+):?(%d*)$")
  end
  if not host then
    return nil, nil
  end
  port = tonumber(port) or 443
  if port < 1 or port > 65535 then
    return nil, nil
  end
  return host:lower(), math.floor(port)
end

return Https
