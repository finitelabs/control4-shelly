--- Hands a Gen1 Shelly its firmware from the controller, for a device that can't download an update from Shelly itself.
---
--- The driver downloads Shelly's official file for the model and writes it into the driver's own www folder, which
--- the controller's web server serves over plain http at /driver/<driver>/. The device is then pointed at that
--- address, and the file is removed once the update ends.

local log = require("lib.logging")
local http = require("lib.http")
local deferred = require("deferred")
local Gen1 = require("shelly.gen1")

require("drivers-common-public.global.lib")

local FirmwareHost = {}
FirmwareHost.__index = FirmwareHost

--- Shelly's list of the newest Gen1 firmware, keyed by the type /shelly gives.
FirmwareHost.INDEX_URL = "http://api.shelly.cloud/files/firmware"
--- A Gen1 firmware file is about 1 MiB.
FirmwareHost.MAX_BYTES = 8 * 1024 * 1024
FirmwareHost.TIMEOUT_S = 120

--- @param name string The file's name: one per driver instance, and the same each run so a run removes what an earlier one left.
--- @return table
function FirmwareHost:new(name)
  return setmetatable({ name = name }, FirmwareHost)
end

--- Whether the controller can hand this model its firmware: Shelly lists files for its Gen1 models.
--- @param model any The type /shelly gives.
--- @return boolean
function FirmwareHost:serves(model)
  return Gen1.supported(model)
end

--- @param version string|nil The file's version.
--- @param installed string|nil The device's.
--- @return boolean newer The file is newer than what the device runs.
function FirmwareHost:isNewer(version, installed)
  if type(version) ~= "string" then
    return false
  end
  return type(installed) ~= "string" or (version ~= installed and not Gen1.atLeast(installed, version))
end

--- Point the file API at the www folder the controller serves.
local function serving()
  C4:FileSetDir("C4Z", "www")
end

--- @return string url The address a device on the network reads the file from.
function FirmwareHost:url()
  local driver = C4:GetDriverFileName() or ""
  driver = driver:match("^(.*)%.c4z$") or driver
  return string.format("http://%s/driver/%s/%s", C4:GetControllerNetworkAddress(), driver, self.name)
end

--- @param body string
--- @return boolean written The file holds all of body.
function FirmwareHost:_write(body)
  return pcall(function()
    serving()
    if C4:FileExists(self.name) then
      C4:FileDelete(self.name)
    end
    local fh = C4:FileOpen(self.name)
    if fh == -1 then
      error("couldn't create the file")
    end
    local written = C4:FileWrite(fh, #body, body)
    local size = C4:FileGetSize(fh)
    C4:FileClose(fh)
    if written ~= #body or size ~= #body then
      error("the file holds " .. tostring(size) .. " of " .. #body .. " bytes")
    end
  end)
end

--- Download the newest firmware for a model and serve it from the controller.
--- @param model string|nil The type /shelly gives, as SHRGBW2.
--- @param stage string|nil "beta" for the beta file, else the stable one.
--- @param wanted function|nil Asked once the download ends; false leaves the file alone, as a newer update may be
--- reading it.
--- @return table promise Resolves with { url, version }, or nil when no longer wanted; rejects with a message.
function FirmwareHost:prepare(model, stage, wanted)
  if type(model) ~= "string" or model == "" then
    return deferred.new():reject("the Shelly's model isn't known")
  end
  return http
    :get(FirmwareHost.INDEX_URL)
    :next(function(response)
      local entry = Select(response.body, "data", model)
      local beta = stage == "beta"
      local url = Select(entry, beta and "beta_url" or "url")
      if type(url) ~= "string" or url == "" then
        return deferred.new():reject("Shelly lists no firmware for " .. model)
      end
      local version = Gen1.version(Select(entry, beta and "beta_ver" or "version"))
      log:info("Downloading firmware %s for %s to the controller", tostring(version), model)
      return http
        :get(url, nil, { maxBytes = FirmwareHost.MAX_BYTES, rawBody = true, timeout = FirmwareHost.TIMEOUT_S })
        :next(function(file)
          local body = file.body
          if type(body) ~= "string" or body == "" then
            return deferred.new():reject("the download was empty")
          end
          if wanted and not wanted() then
            return nil
          end
          local ok, err = self:_write(body)
          if not ok then
            self:remove()
            return deferred.new():reject("couldn't save it on the controller: " .. tostring(err))
          end
          log:info("Serving firmware %s (%d bytes) at %s", tostring(version), #body, self:url())
          return { url = self:url(), version = version }
        end)
    end)
    :next(nil, function(err)
      return deferred.new():reject(type(err) == "table" and tostring(err.error or err.message) or tostring(err))
    end)
end

--- Remove the file, if there is one.
function FirmwareHost:remove()
  pcall(function()
    serving()
    if C4:FileExists(self.name) then
      C4:FileDelete(self.name)
      log:info("Removed the firmware file from the controller")
    end
  end)
end

return FirmwareHost
