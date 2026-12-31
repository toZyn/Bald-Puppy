-- Additional wire formats share the same streaming block accumulator.
local json = require("cjson.safe")
local anthropic = {
  base = "https://api.anthropic.com/v1",
  path = "/messages",
  auth = "x-api-key: ",
  headers = "anthropic-version: 2023-06-01\n",
  api = "anthropic-messages",
}
local responses = { base = "https://api.openai.com/v1", path = "/responses", api = "openai-responses" }
local function blocks(m)
  if type(m.content) == "string" then
    return { { type = "text", text = m.content } }
  end
  return m.content
end
local function text(m)
  local parts = {}
  for _, b in ipairs(blocks(m)) do
    if b.type == "text" then
      parts[#parts + 1] = b.text
    end
  end
  return table.concat(parts, "\n")
end
local function instructions(ctx)
  local list = {}
  for _, m in ipairs(ctx.messages) do
    if m.role == "system" and text(m) ~= "" then
      list[#list + 1] = text(m)
    end
  end
  if #list > 0 then
    return table.concat(list, "\n\n")
  end
end

function anthropic.request(model, ctx)
  local body = { model = model, system = instructions(ctx), max_tokens = 4096, stream = true, messages = {} }
  for _, t in ipairs(ctx.tools or {}) do
    body.tools = body.tools or {}
    body.tools[#body.tools + 1] = { name = t.name, description = t.description, input_schema = t.parameters }
  end
  local function add(role, part)
    local last = body.messages[#body.messages]
    if not last or last.role ~= role then
      last = { role = role, content = {} }
      body.messages[#body.messages + 1] = last
    end
    last.content[#last.content + 1] = part
  end
  for _, m in ipairs(ctx.messages) do
    if m.role == "toolResult" then
      local result = { { type = "text", text = text(m) } }
      for _, b in ipairs(blocks(m)) do
        if b.type == "image" then
          result[#result + 1] =
            { type = "image", source = { type = "base64", media_type = b.mimeType, data = b.data } }
        end
      end
      add(
        "user",
        {
          type = "tool_result",
          tool_use_id = m.toolCallId,
          is_error = m.isError,
          content = #result == 1 and text(m) or result,
        }
      )
    elseif m.role ~= "system" then
      for _, b in ipairs(blocks(m)) do
        if b.type == "text" and b.text ~= "" then
          add(m.role, { type = "text", text = b.text })
        elseif b.type == "thinking" and b.thinkingSignature then
          add(m.role, { type = "thinking", thinking = b.thinking, signature = b.thinkingSignature })
        elseif b.type == "toolCall" then
          add(m.role, { type = "tool_use", id = b.id, name = b.name, input = b.arguments })
        elseif b.type == "image" then
          add(
            m.role,
            { type = "image", source = { type = "base64", media_type = b.mimeType, data = b.data } }
          )
        end
      end
    end
  end
  return body
end

function responses.request(model, ctx)
  local input = {}
  local body =
    { model = model, instructions = instructions(ctx), input = input, stream = true, store = false }
  for _, t in ipairs(ctx.tools or {}) do
    body.tools = body.tools or {}
    body.tools[#body.tools + 1] = {
      type = "function",
      name = t.name,
      description = t.description,
      parameters = t.parameters,
      strict = false,
    }
  end
  for _, m in ipairs(ctx.messages) do
    if m.role == "toolResult" then
      local result = { { type = "input_text", text = text(m) } }
      for _, b in ipairs(blocks(m)) do
        if b.type == "image" then
          result[#result + 1] =
            { type = "input_image", image_url = "data:" .. b.mimeType .. ";base64," .. b.data }
        end
      end
      input[#input + 1] =
        { type = "function_call_output", call_id = m.toolCallId, output = #result == 1 and text(m) or result }
    elseif m.role ~= "system" then
      for _, b in ipairs(blocks(m)) do
        if b.type == "text" then
          input[#input + 1] = { role = m.role, content = b.text }
        elseif b.type == "image" and m.role == "user" then
          input[#input + 1] = {
            role = "user",
            content = { { type = "input_image", image_url = "data:" .. b.mimeType .. ";base64," .. b.data } },
          }
        elseif b.type == "toolCall" then
          input[#input + 1] = {
            type = "function_call",
            call_id = b.id,
            name = b.name,
            arguments = assert(json.encode(b.arguments)),
          }
        end
      end
    end
  end
  return body
end

local function event(delta, reason, usage)
  local packet = { choices = { { delta = delta or {}, finish_reason = reason } } }
  if usage then
    packet.usage = {
      prompt_tokens = usage.input_tokens,
      completion_tokens = usage.output_tokens,
      cached_tokens = usage.input_tokens_details and usage.input_tokens_details.cached_tokens,
      cache_read = usage.cache_read_input_tokens,
      cache_write = usage.cache_creation_input_tokens,
    }
  end
  return packet
end
local function tool(index, id, name, args)
  return event({
    tool_calls = { { index = index, id = id, ["function"] = { name = name, arguments = args } } },
  })
end
function anthropic.packet(p, state)
  local t = p.type
  if t == "message_start" then
    return event(nil, nil, p.message.usage)
  end
  if t == "content_block_start" and p.content_block.type == "tool_use" then
    local b = p.content_block
    state[p.index] = true
    return tool(p.index, b.id, b.name, "")
  end
  if t == "content_block_delta" then
    if p.delta.type == "thinking_delta" then
      return event({ reasoning_content = p.delta.thinking })
    end
    if p.delta.type == "signature_delta" then
      return event({ signature = p.delta.signature })
    end
    if p.delta.type == "text_delta" then
      return event({ content = p.delta.text })
    end
    if p.delta.type == "input_json_delta" then
      if p.delta.partial_json ~= "" then
        state[p.index] = false
      end
      return tool(p.index, nil, nil, p.delta.partial_json)
    end
  end
  if t == "content_block_stop" and state[p.index] then
    return tool(p.index, nil, nil, "{}")
  end
  if t == "message_delta" then
    local reason = p.delta.stop_reason
    return event(
      nil,
      ({ end_turn = "stop", stop_sequence = "stop", tool_use = "tool_calls", max_tokens = "length" })[reason]
        or reason,
      p.usage
    )
  end
  return {}
end
function responses.packet(p, state)
  local t = p.type
  if t == "response.reasoning_summary_text.delta" then
    return event({ reasoning_content = p.delta })
  end
  if t == "response.output_text.delta" then
    return event({ content = p.delta })
  end
  if t == "response.output_item.added" and p.item.type == "function_call" then
    state[p.output_index] = true
    return tool(p.output_index, p.item.call_id, p.item.name, "")
  end
  if t == "response.function_call_arguments.delta" then
    state[p.output_index] = false
    return tool(p.output_index, nil, nil, p.delta)
  end
  if t == "response.function_call_arguments.done" and state[p.output_index] then
    return tool(p.output_index, nil, nil, p.arguments)
  end
  if t == "response.completed" then
    return event(nil, "stop", p.response.usage)
  end
  if t == "response.incomplete" then
    return event(nil, "length", p.response.usage)
  end
  if t == "response.failed" then
    error(p.response.error.message)
  end
  return {}
end
return {
  anthropic = anthropic,
  google = require("gemini"),
  ["openai-responses"] = responses,
  openai = { base = "https://api.openai.com/v1", path = "/chat/completions", api = "openai-completions" },
  ollama = { base = "http://127.0.0.1:11434", path = "/api/chat", api = "ollama" },
}
