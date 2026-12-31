local agent = require("agent")
local expected = assert(io.open("test/events.txt"))
for _, reason in ipairs({ "stop", "error", "aborted", "length", "toolUse" }) do
  local events, requests, calls = {}, 0, 0
  local tool = {
    name = "echo",
    description = "echo",
    parameters = { type = "object", properties = {} },
    execute = function()
      calls = calls + 1
      return { content = {} }
    end,
  }
  local function stream()
    requests = requests + 1
    local stop = requests == 1 and reason or "stop"
    local blocks = {}
    if stop == "length" or stop == "toolUse" then
      blocks[1] = { type = "toolCall", id = "1", name = "echo", arguments = {} }
    end
    return { role = "assistant", stopReason = stop, content = blocks }
  end
  local function emit(e)
    events[#events + 1] = e.type
      .. (e.message and ":" .. e.message.role or "")
      .. (e.isError ~= nil and ":" .. tostring(e.isError) or "")
  end
  local ctx = { messages = {}, tools = { tool } }
  agent.runAgentLoop({ { role = "user", content = "hello", timestamp = 1 } }, ctx, {}, emit, nil, stream)
  local trace = reason .. " " .. table.concat(events, " ")
  assert(trace == expected:read("*l"), trace)
  assert(calls == (reason == "toolUse" and 1 or 0) and #ctx.messages == 0)
end
expected:close()
local n = 0
local a = agent.new({
  streamFn = function(_, ctx, options, update)
    n = n + 1
    local m = { role = "assistant", content = {}, stopReason = "stop" }
    update({ type = "start", partial = m })
    update({ type = "text_delta", delta = "ok", partial = m })
    return m
  end,
})
local updates = 0
local unsubscribe = a:subscribe(function(e)
  if e.type == "message_update" then
    updates = updates + 1
  end
end)
a:followUp({ role = "user", content = "more" })
a:prompt("hello")
assert(n == 2 and updates == 2 and #a.state.messages == 4 and not a:hasQueuedMessages())
unsubscribe()
a:steer({ role = "user", content = "again" })
a:continue()
assert(n == 3 and updates == 2 and not a.state.isStreaming)
assert(not pcall(a.continue, a) and not a.state.isStreaming)
print("ok")
