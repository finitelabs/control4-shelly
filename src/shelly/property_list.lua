--- Fills a DYNAMIC_LIST property in Composer together with the item it shows picked.
local PropertyList = {}

--- The idle item of a list whose items are picked to act: shown again after each pick, so the same item can be
--- picked twice.
PropertyList.SELECT = "(Select)"

--- Show a DYNAMIC_LIST's items with one of them picked.
---
--- Composer shows nothing picked after a list arrives without a value, while Director keeps the value it had, and
--- `UpdateProperty` sends no value that hasn't changed. So after a reload the list and its value go out together.
--- @param name string
--- @param items string[] The items, in order.
--- @param value string The item shown picked.
function PropertyList.show(name, items, value)
  local list = table.concat(items, ",")
  PropertyLists = PropertyLists or {}
  if PropertyLists[name] == list and Properties[name] == value then
    return
  end
  -- UpdateProperty checks a DYNAMIC_LIST's value against the list recorded here.
  PropertyLists[name] = list
  C4:UpdatePropertyList(name, list, value)
  UpdateProperty(name, value)
end

--- Forget what was last shown in a DYNAMIC_LIST, so the next `show` sends its list again whatever it holds.
--- @param name string
function PropertyList.forget(name)
  if PropertyLists then
    PropertyLists[name] = nil
  end
end

return PropertyList
