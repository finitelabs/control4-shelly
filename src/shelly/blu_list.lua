--- BLU Device, the picker of a Shelly's BLU devices. It lists each device the Shelly has, marked HOSTED_MARK, and each
--- one the last scan found that it doesn't, marked FOUND_MARK; picking one removes or adds it. Scan starts a scan,
--- which shows Scanning until it's done; Stop Scan ends it early and lists what it found, and Abort Scan ends it and
--- lists nothing new.

require("drivers-common-public.global.handlers")

local constants = require("constants")
local Blu = require("shelly.blu")
local PropertyList = require("shelly.property_list")

--- @class ShellyBluList
--- @field blu ShellyBlu The Shelly's BLU devices and its scans.
--- @field found table<string, BluFound> The BLU devices the last scan found, by the item BLU Device shows for each.
--- @field hosted table<string, BluHosted> The BLU devices the Shelly has, by the item BLU Device shows for each.
local BluList = {}
BluList.__index = BluList

--- The picker.
BluList.DEVICE = "BLU Device"

BluList.SCAN = " --  Scan"
BluList.SCANNING = " --  Scanning..."
BluList.STOP_SCAN = " --  Stop Scan"
BluList.ABORT_SCAN = " --  Abort Scan"

local HOSTED_MARK = "[X] "
local FOUND_MARK = "[  ] "

--- Create the picker of a Shelly's BLU devices; it lists nothing before show().
--- @param blu ShellyBlu
--- @return ShellyBluList list
function BluList:new(blu)
  return setmetatable({ blu = blu, found = {}, hosted = {} }, self)
end

--- Show BLU Device, and its group, only on a Shelly that can host BLU devices.
--- @param shown boolean
function BluList:showProperties(shown)
  C4:SetPropertyAttribs("BLU", shown and constants.SHOW_PROPERTY or constants.HIDE_PROPERTY)
  SetPropertyVisible(BluList.DEVICE, shown)
end

--- Show the Shelly's BLU devices and what the last scan found in BLU Device, unless a scan runs.
--- @param found BluFound[]
function BluList:show(found)
  if self.blu.scanning then
    return
  end
  self.found, self.hosted = {}, {}
  local hosted = {}
  for _, device in pairs(self.blu.devices) do
    hosted[#hosted + 1] = device
  end
  table.sort(hosted, function(a, b)
    return a.name == b.name and a.addr < b.addr or a.name < b.name
  end)
  local items = { PropertyList.SELECT, BluList.SCAN }
  for _, device in ipairs(hosted) do
    local item = HOSTED_MARK .. Blu.itemOf(device)
    self.hosted[item] = device
    items[#items + 1] = item
  end
  for _, device in ipairs(found) do
    local item = FOUND_MARK .. Blu.itemOf(device)
    if not self.found[item] then
      self.found[item] = device
      items[#items + 1] = item
    end
  end
  PropertyList.show(BluList.DEVICE, items, PropertyList.SELECT)
end

--- Show BLU Device as scanning, with its Stop Scan and Abort Scan options.
function BluList:showScanning()
  PropertyList.show(BluList.DEVICE, { BluList.SCANNING, BluList.STOP_SCAN, BluList.ABORT_SCAN }, BluList.SCANNING)
end

return BluList
