local agent = require("agent")
local function response(stop, content)
  return { role = "assistant", content = content or {}, stopReason = stop or "stop" }
end
local function user(text)
  return { role = "user", content = text }
end
local calls, turn = 0, 0
local original = { name = "echo", id = "echo1", type = "toolCall", arguments = { raw = "yes" } }
local tool = {
  name = "echo",
  parameters = { type = "object", required = { "text" }, properties = { text = { type = "string" } } },
  prepareArguments = function(a)
    return { text = a.raw }
  end,
  execute = function(id, a, signal, update)
    assert(a.text == "changed")
    calls = calls + 1
    update({ content = {} })
    return { content = {}, structuredContent = { flag = true }, isError = true }
  end,
}
local config = {
  tools = { tool },
  context = { messages = {} },
  assistantMessage = response("toolUse", { original }),
  beforeToolCall = function(info)
    assert(info.args.text == "yes")
    info.args.text = "changed"
  end,
  afterToolCall = function(info)
    assert(info.isError)
    return { content = { { type = "text", text = "done" } }, terminate = true, isError = false }
  end,
}
local updated = false
config.onUpdate = function()
  updated = true
end
local result = agent.runToolCall(original, config)
assert(result.durationMs >= 0 and not result.isError and result.result.terminate and updated)
assert(not result.result.structuredContent and calls == 1)
config.signal = { aborted = true }
assert(agent.runToolCall(original, config).isError and calls == 1)
config.signal = nil
config.streamFn = function()
  return config.assistantMessage
end
local first = agent.runAgentLoop({ user("go") }, { messages = {}, tools = { tool } }, config)
assert(#first == 4 and first[4].role == "toolResult" and not first[4].isError)
assert(calls == 2)
local pending = {}
local function stream(model, ctx)
  turn = turn + 1
  if turn == 1 then
    assert(model == "one" and ctx.messages[1].content == "first")
  else
    assert(model == "two" and ctx.messages[3].content == "prepared" and ctx.messages[4].content == "queued")
  end
  return response()
end
local final = agent.runAgentLoop({ user("first") }, { messages = {} }, {
  model = "one",
  streamFn = stream,
  prepareNextTurn = function()
    pending = { user("queued") }
    return { model = "two", messages = { user("prepared") } }
  end,
  getSteeringMessages = function()
    local q = pending
    pending = {}
    return q
  end,
  finishTurn = function()
    return { action = turn == 1 and "continue" or "end" }
  end,
})
assert(turn == 2 and #final == 5)
local app = agent.new({
  initialState = { systemPrompt = "system" },
  streamFn = function()
    return response()
  end,
})
app:prompt("hello")
app:steer(user("a"))
app:steer(user("b"))
app:followUp(user("c"))
assert(#app:peekQueuedMessages() == 1)
local out = app:continue()
assert(#out == 6 and out[1].content == "a" and out[3].content == "b" and out[5].content == "c")
app:reset()
assert(#app.state.messages == 1 and app.state.messages[1].content == "system")
print("core hooks and queue tests ok")
local events = agent.agentLoop({ user("go") }, { messages = {}, tools = { tool } }, config)
local log = {}
for e in events do
  log[#log + 1] = e.type
end
assert(log[1] == "agent_start" and log[#log] == "agent_end")
assert(table.concat(log, " "):find("tool_execution_start tool_execution_update tool_execution_end"))
assert(#events:result() == 4)
local continuation = agent.agentLoopContinue({ messages = { user("hello") } }, {
  streamFn = function()
    return response()
  end,
})
assert(#continuation:result() == 1)
assert(not pcall(app.continue, app))
local failing = agent.new({
  streamFn = function()
    error("offline", 0)
  end,
})
local trace = {}
failing:subscribe(function(e)
  assert(failing.state.isStreaming)
  assert(not pcall(failing.reset, failing))
  assert(not pcall(failing.continue, failing))
  trace[#trace + 1] = e.type
end)
local failure = failing:prompt("hello")[1]
assert(failure.stopReason == "error" and failure.errorMessage == "offline")
assert(table.concat(trace, " "):match("message_start message_end turn_end agent_end$"))
assert(not failing.state.isStreaming and failing.state.messages[2] == failure)
local broken = agent.new()
local count = 0
broken:subscribe(function()
  count = count + 1
  error("listener failed")
end)
assert(not pcall(broken.prompt, broken, "test") and count == 1 and not broken.state.isStreaming)
