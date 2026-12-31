local json = require("cjson.safe")
local function rpc(commands)
  local cmd = "printf '%s\\n'"
  for _, row in ipairs(commands) do
    cmd = cmd .. " '" .. assert(json.encode(row)) .. "'"
  end
  local pipe = assert(io.popen(cmd .. " | luajit pi.lua --model test --no-session --mode rpc"))
  local replies = {}
  for line in pipe:lines() do
    local item = assert(json.decode(line))
    assert(item.type == "response")
    replies[item.id] = item
  end
  pipe:close()
  return replies
end
local replies = rpc({
  { type = "get_state", id = 1 },
  { type = "get_entries", id = 2 },
  { type = "get_tree", id = 3 },
  { type = "set_model", id = 4, provider = "ollama", modelId = "other" },
  { type = "new_session", id = 5 },
  { type = "get_state", id = 6 },
  { type = "invalid", id = 7 },
})
assert(replies[1].data.model.id == "test")
assert(replies[2].data.entries[1].id == replies[3].data.tree[1].entry.id)
assert(replies[4].success and replies[5].success and replies[6].data.model.id == "other")
assert(replies[1].data.sessionId ~= replies[6].data.sessionId and not replies[7].success)
print("RPC CLI ok")
