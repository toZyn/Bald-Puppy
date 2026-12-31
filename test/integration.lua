local agent = require("agent")
local tools = require("tools")
local provider = require("provider")
local session = require("session")
local json = require("cjson.safe")
local wire = require("wire")
local ffi = require("ffi")
local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -m 700 " .. dir) == 0)
local path = dir .. "/sample.txt"
local function call(name, args, err)
  local outcome = agent.runToolCall({ name = name, id = "a", arguments = args }, {
    tools = { tools[name] },
    context = { messages = {} },
    assistantMessage = { role = "assistant" },
  })
  local text = outcome.result.content[1].text
  assert(outcome.isError == (err or false), text)
  return text
end
call("write", { path = path, content = "one\ntwo\nthree\n" })
assert(
  call("read", { path = path, offset = 2, limit = 1 })
    == "two\n\n[2 more lines in file. Use offset=3 to continue.]"
)
call(
  "edit",
  { path = path, edits = { { oldText = "three", newText = "3" }, { oldText = "one", newText = "1" } } }
)
call(
  "edit",
  { path = path, edits = { { oldText = "two", newText = "2" }, { oldText = "wo", newText = "BAD" } } },
  true
)
call("edit", { path = path, edits = { { oldText = "\n", newText = "BAD" } } }, true)
call("write", { path = path }, true)
call("read", { path = path, limit = -1 }, true)
assert(call("read", { path = path }) == "1\ntwo\n3\n")
assert(call("ls", { path = dir }) == "sample.txt")
assert(call("find", { path = dir, pattern = "*.txt" }) == path)
assert(call("grep", { path = dir, pattern = "TWO", ignoreCase = true }):find(":2:two", 1, true))
assert(call("bash", { command = "printf hello" }) == "hello")
assert(call("bash", { command = "exit 7" }, true):match("code 7"))
local blocked = agent.runToolCall(
  { id = "b", name = "write", arguments = { path = path, content = "bad" } },
  {
    tools = { tools.write },
    assistantMessage = {},
    beforeToolCall = function()
      return { block = true }
    end,
  }
)
assert(blocked.isError and call("read", { path = path }) == "1\ntwo\n3\n")
local f = dir .. "/session.jsonl"
local s = session(f)
assert(not pcall(session, f))
s.save({ role = "user", content = "question" })
s.save({ role = "assistant", content = {} })
s.close()
s = session(f)
assert(#s.history == 2 and s.history[1].content == "question")
s.close()
assert(wire.encode({ content = {} }) == '{"content":[]}')
local function parse(rows, api)
  local i = 0
  return provider.parse(function()
    i = i + 1
    return rows[i]
  end, "m", api or "openai", function() end, {})
end
local function packet(delta, reason)
  return "data: " .. assert(json.encode({ choices = { { delta = delta, finish_reason = reason } } }))
end
local function fragment(name, args)
  return { tool_calls = { { id = "abc", index = 0, ["function"] = { name = name, arguments = args } } } }
end
local first = packet(fragment("read", '{"path":'))
local last = packet(fragment(nil, '"demo"}'), "tool_calls")
local msg = parse({ first, last, "data: [DONE]" })
assert(msg.stopReason == "toolUse" and msg.content[1].arguments.path == "demo")
assert(parse({ first }).stopReason == "error")
assert(parse({ first, packet({}, "length") }).stopReason == "length")
assert(parse({ first, packet({}, "tool_calls") }).stopReason == "error")
local ollama = parse({ json.encode({ message = fragment("read", { path = path }), done = true }) }, "ollama")
assert(ollama.content[1].arguments.path == path and ollama.stopReason == "toolUse")
local payload = provider.request(
  "m",
  { messages = { msg, { role = "toolResult", toolCallId = "abc", content = "ok" } }, tools = { tools.read } },
  false
)
assert(payload.messages[2].tool_call_id == "abc" and payload.messages[1].tool_calls[1].id == "abc")
local starts, ends, turns = {}, {}, 0
local function stream()
  turns = turns + 1
  if turns == 2 then
    return { role = "assistant", content = {}, stopReason = "stop" }
  end
  return {
    role = "assistant",
    stopReason = "toolUse",
    content = {
      { type = "toolCall", name = "bash", id = "slow", arguments = { command = "sleep 0.15; printf slow" } },
      { type = "toolCall", name = "bash", id = "fast", arguments = { command = "printf fast" } },
    },
  }
end
local out = agent.runAgentLoop(
  { { role = "user", content = "go" } },
  { messages = {}, tools = { tools.bash } },
  {
    streamFn = stream,
    idle = function()
      ffi.C.usleep(1000)
    end,
  },
  function(e)
    if e.type == "tool_execution_start" then
      starts[#starts + 1] = e.toolCallId
    end
    if e.type == "tool_execution_end" then
      ends[#ends + 1] = e.toolCallId
    end
  end
)
assert(
  starts[1] == "slow" and ends[1] == "fast" and out[4].toolCallId == "slow" and out[5].toolCallId == "fast"
)
local signal = {}
signal.poll = function()
  signal.aborted = true
end
local child = require("process")("sleep 10", signal, true)
assert(not child.chunk() and child.close() ~= 0)
os.remove(path)
os.remove(f)
assert(os.execute("rmdir " .. dir) == 0)
print("integration ok")
