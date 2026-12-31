local M = {
  base = "https://generativelanguage.googleapis.com/v1beta",
  auth = "x-goog-api-key: ",
  api = "google-generative-ai",
}
function M.path(model)
  assert(model:match("^[%w._%-]+$"), "Invalid Gemini model")
  return "/models/" .. model .. ":streamGenerateContent?alt=sse"
end
local function parts(m)
  if type(m.content) == "string" then
    return { { text = m.content } }
  end
  local result = {}
  for _, b in ipairs(m.content) do
    local item
    if b.type == "text" then
      item = { text = b.text }
    elseif b.type == "image" then
      item = { inlineData = { mimeType = b.mimeType, data = b.data } }
    elseif b.type == "toolCall" then
      item = { functionCall = { name = b.name, args = b.arguments }, thoughtSignature = b.thoughtSignature }
    elseif b.type == "thinking" and b.thinkingSignature then
      item = { text = b.thinking, thought = true, thoughtSignature = b.thinkingSignature }
    end
    if item then
      result[#result + 1] = item
    end
  end
  return result
end
function M.request(_, ctx)
  local body = { contents = {} }
  local declarations = {}
  for _, t in ipairs(ctx.tools or {}) do
    declarations[#declarations + 1] =
      { name = t.name, description = t.description, parametersJsonSchema = t.parameters }
  end
  if #declarations > 0 then
    body.tools = { { functionDeclarations = declarations } }
  end
  for _, m in ipairs(ctx.messages) do
    local blocks = parts(m)
    if m.role == "system" then
      for _, b in ipairs(blocks) do
        if b.text and b.text ~= "" then
          body.systemInstruction = body.systemInstruction or { parts = {} }
          table.insert(body.systemInstruction.parts, b)
        end
      end
    else
      local role = m.role == "assistant" and "model" or "user"
      if m.role == "toolResult" then
        local texts = {}
        for _, b in ipairs(blocks) do
          if b.text then
            texts[#texts + 1] = b.text
          end
        end
        blocks = {
          {
            functionResponse = {
              name = m.toolName,
              response = { [m.isError and "error" or "result"] = table.concat(texts, "\n") },
            },
          },
        }
      end
      if #blocks > 0 then
        local last = body.contents[#body.contents]
        if not last or last.role ~= role then
          last = { role = role, parts = {} }
          table.insert(body.contents, last)
        end
        for _, b in ipairs(blocks) do
          table.insert(last.parts, b)
        end
      end
    end
  end
  return body
end
function M.packet(p, state)
  local choice = p.candidates and p.candidates[1]
  local u = p.usageMetadata or {}
  local packet = {
    usage = {
      prompt_tokens = u.promptTokenCount,
      completion_tokens = (u.candidatesTokenCount or 0) + (u.thoughtsTokenCount or 0),
      cached_tokens = u.cachedContentTokenCount,
    },
  }
  if not choice then
    if p.promptFeedback and p.promptFeedback.blockReason then
      error(p.promptFeedback.blockReason)
    end
    return packet
  end
  local delta = {}
  for _, b in ipairs(choice.content and choice.content.parts or {}) do
    if b.text then
      local field = b.thought and "reasoning_content" or "content"
      delta[field] = (delta[field] or "") .. b.text
      if b.thought then
        delta.signature = b.thoughtSignature
      end
    elseif b.functionCall then
      state.index = (state.index or 0) + 1
      delta.tool_calls = delta.tool_calls or {}
      table.insert(
        delta.tool_calls,
        {
          index = state.index - 1,
          id = b.functionCall.id,
          thoughtSignature = b.thoughtSignature,
          ["function"] = { name = b.functionCall.name, arguments = b.functionCall.args or {} },
        }
      )
    end
  end
  local why = choice.finishReason
  packet.choices =
    { { delta = delta, finish_reason = ({ STOP = "stop", MAX_TOKENS = "length" })[why] or why } }
  return packet
end
return M
