local json = require("cjson.safe")
local M = {}
-- Debian lua-cjson serializes empty Lua arrays as objects. Only correct
-- array fields of the Pi protocol, never arbitrary tool argument objects.
local arrays = {
  models = true,
  levels = true,
  commands = true,
  entries = true,
  children = true,
  tree = true,
  content = true,
  toolResults = true,
  messages = true,
  toolsAdded = true,
  toolsRemoved = true,
}
local function encode(value, key)
  if type(value) ~= "table" or key == "arguments" or key == "details" or key == "parameters" then
    return assert(json.encode(value))
  end
  local parts = {}
  if #value > 0 or (arrays[key] and next(value) == nil) then
    for i, v in ipairs(value) do
      parts[i] = encode(v)
    end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  for k, v in pairs(value) do
    parts[#parts + 1] = assert(json.encode(k)) .. ":" .. encode(v, k)
  end
  return "{" .. table.concat(parts, ",") .. "}"
end
M.encode = encode
function M.event(e)
  if e.type ~= "message_update" then
    return encode(e)
  end
  local delta = {}
  for k, v in pairs(e.assistantMessageEvent) do
    if k ~= "partial" then
      delta[k] = v
    end
  end
  if delta.type == "toolcall_start" then
    local call = e.message.content[delta.contentIndex + 1]
    delta.id, delta.toolName = call.id, call.name
  end
  return encode({ type = e.type, usage = e.message.usage, assistantMessageEvent = delta })
end
return M
