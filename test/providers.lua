local json = require("cjson.safe")
local adapters = require("adapters")
local provider = require("provider")
local tools = require("tools")
local function stream(api, rows)
  local index = 0
  return provider.parse(function()
    index = index + 1
    if rows[index] then
      return "data: " .. assert(json.encode(rows[index]))
    end
  end, "test", api, function() end, {})
end
local anthropic = stream("anthropic", {
  { type = "message_start", message = { usage = { input_tokens = 30 } } },
  { type = "content_block_start", index = 0, content_block = { type = "tool_use", id = "a", name = "read" } },
  { type = "content_block_delta", index = 0, delta = { type = "input_json_delta", partial_json = '{"path":' } },
  { type = "content_block_delta", index = 0, delta = { type = "input_json_delta", partial_json = '"readme"}' } },
  { type = "content_block_stop", index = 0 },
  { type = "message_delta", delta = { stop_reason = "tool_use" }, usage = { output_tokens = 5 } },
  { type = "message_stop" },
})
local responses = stream("openai-responses", {
  { type = "response.output_item.added", output_index = 0, item = {
    type = "function_call",
    name = "read",
    call_id = "a",
  } },
  { type = "response.function_call_arguments.delta", output_index = 0, delta = '{"path":"readme"}' },
  { type = "response.completed", response = { usage = { input_tokens = 30, output_tokens = 5 } } },
})
for _, m in ipairs({ anthropic, responses }) do
  assert(m.stopReason == "toolUse" and m.content[1].arguments.path == "readme")
  assert(m.usage.totalTokens == 35)
  local ctx = {
    messages = {
      { role = "system", content = "system" },
      { role = "user", content = "read" },
      m,
      { role = "toolResult", toolCallId = "a", content = { { type = "text", text = "ok" } } },
    },
    tools = { tools.read },
  }
  local body = adapters[m.provider].request("m", ctx)
  if m.provider == "anthropic" then
    assert(body.messages[3].content[1].tool_use_id == "a" and body.system == "system")
  else
    assert(body.input[3].call_id == "a" and body.instructions == "system")
  end
end
print("provider fixtures ok")
