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
local state = rpc({
  { type = "set_session_name", id = 1, name = "Demo" },
  { type = "set_auto_compaction", enabled = false, id = 2 },
  { type = "set_thinking_level", level = "medium", id = 3 },
  { type = "get_state", id = 4 },
  { type = "get_available_models", id = 5 },
  { type = "clone", id = 6 },
  { type = "get_state", id = 7 },
  { type = "get_session_stats", id = 8 },
  { type = "get_available_thinking_levels", id = 9 },
  { type = "set_auto_retry", id = 10, enabled = false },
})
assert(state[4].data.sessionName == "Demo" and not state[4].data.autoCompactionEnabled)
assert(state[4].data.thinkingLevel == "medium" and #state[5].data.models > 0)
assert(state[6].success and state[7].data.sessionId ~= state[4].data.sessionId)
assert(state[8].data.totalMessages == 1 and #state[9].data.levels > 0 and state[10].success)
