-- HTTP for driver tests that fake no device over HTTP: each transfer starts and never answers, as to a device that
-- is not there. The shim has no C4:url() and answers no driver model, which a request's User-Agent names.

USER_AGENT = "Control4/test"

local Transfer = {}
Transfer.__index = Transfer
for _, name in ipairs({ "SetOptions", "OnHeaders", "OnBodyChunk", "OnDone", "Get", "Post", "Put", "Delete", "Custom" }) do
  Transfer[name] = function(self)
    return self
  end
end
function Transfer:Cancel() end

function C4:url()
  return setmetatable({}, Transfer)
end
