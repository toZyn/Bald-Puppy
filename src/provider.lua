local clock = require("clock")
local json = require("cjson.safe")
local http = require("http")
local adapters = require("adapters")
local models = require("models")
local M = {}
local function text(m)
  if type(m.content) == "string" then
    return m.content
  end
  local out = {}
  for _, block in ipairs(m.content) do
    if block.type == "text" then
      out[#out + 1] = block.text
    end
  end
  return table.concat(out)
end

function M.request(model, ctx, ollama)
  local body = { model = model, messages = {}, stream = true }
  for _, tool in ipairs(ctx.tools or {}) do
    body.tools = body.tools or {}
    body.tools[#body.tools + 1] = {
      type = "function",
      ["function"] = {
        name = tool.name,
        description = tool.description,
        parameters = tool.parameters,
      },
    }
  end
  local pendingImages = {}
  local function flushImages()
    if #pendingImages > 0 then
      table.insert(body.messages, { role = "user", content = pendingImages })
      pendingImages = {}
    end
  end
  for _, m in ipairs(ctx.messages) do
    if m.role ~= "toolResult" then
      flushImages()
    end
    local item = { role = m.role, content = text(m) }
    if m.role == "user" and type(m.content) == "table" then
      local blocks = {}
      for _, b in ipairs(m.content) do
        if b.type == "image" then
          if ollama then
            item.images = item.images or {}
            table.insert(item.images, b.data)
          else
            blocks[#blocks + 1] =
              { type = "image_url", image_url = { url = "data:" .. b.mimeType .. ";base64," .. b.data } }
            item.content = blocks
          end
        elseif b.type == "text" then
          blocks[#blocks + 1] = { type = "text", text = b.text }
        end
      end
    end
    if m.role == "toolResult" then
      item.role = "tool"
      if type(m.content) == "table" then
        for _, b in ipairs(m.content) do
          if b.type == "image" then
            if ollama then
              item.images = item.images or {}
              table.insert(item.images, b.data)
            else
              table.insert(
                pendingImages,
                { type = "image_url", image_url = { url = "data:" .. b.mimeType .. ";base64," .. b.data } }
              )
            end
          end
        end
      end
      if ollama then
        item.tool_name = m.toolName
      else
        item.tool_call_id = m.toolCallId
      end
    elseif m.role == "assistant" then
      for _, block in ipairs(m.content) do
        if block.type == "toolCall" then
          item.tool_calls = item.tool_calls or {}
          local args = ollama and block.arguments or assert(json.encode(block.arguments))
          item.tool_calls[#item.tool_calls + 1] =
            { type = "function", id = block.id, ["function"] = { name = block.name, arguments = args } }
        end
      end
    end
    if m.role ~= "system" or item.content ~= "" then
      body.messages[#body.messages + 1] = item
    end
  end
  flushImages()
  return body
end

-- Check completed prose paragraphs once, independent of network chunk boundaries.
-- Repeated code and lists are legitimate, so do not apply this heuristic there.
local function repetitionGuard()
  local start, anchor, firstEnd, hits, fence = 1, nil, nil, 0, false
  return function(text, part)
    if not part:find("\n", 1, true) then
      return
    end
    while true do
      local stop = text:find("\n", start, true)
      if not stop then
        return
      end
      local line = text:sub(start, stop - 1)
      start = stop + 1
      if line:match("^%s*```") or line:match("^%s*~~~") then
        fence = not fence
      end
      if line:find("%S") then
        if fence or #line < 64 or #line > 1600 or line:match("^%s*[%d|#>%-]") then
          anchor, hits = nil, 0
        else
          local key = line:lower():gsub("%s+", " ")
          local prefix = key:sub(1, 20)
          local words, total, common = {}, 0, 0
          for token in key:gmatch("[%w_\128-\255]+") do
            if not words[token] then
              words[token] = true
              total = total + 1
              if anchor and anchor.words[token] then
                common = common + 1
              end
            end
          end
          if
            anchor
            and (
              anchor.key == key
              or (anchor.prefix == prefix and total >= 8 and common >= math.max(total, anchor.total) * 0.72)
            )
          then
            hits = hits + 1
            if hits >= 3 then
              return firstEnd
            end
          else
            anchor = { key = key, prefix = prefix, words = words, total = total }
            hits, firstEnd = 1, stop - 1
          end
        end
      end
    end
  end
end

local function parse(lines, model, provider, update, signal, onPacket)
  local ollama = provider == "ollama"
  local msg = { role = "assistant", model = model, provider = provider, content = {}, timestamp = clock() }
  local adapter, state = adapters[provider], {}
  msg.api = adapter.api
  msg.usage = {
    input = 0,
    output = 0,
    cacheRead = 0,
    cacheWrite = 0,
    totalTokens = 0,
    cost = { input = 0, output = 0, cacheRead = 0, cacheWrite = 0, total = 0 },
  }
  local calls, indices = {}, {}
  local repeated = repetitionGuard()
  local reason, problem
  local ended = {}
  local function event(kind, i, delta)
    update({
      type = kind,
      partial = msg,
      contentIndex = i - 1,
      delta = delta,
      content = kind == "text_end" and msg.content[i].text
        or kind == "thinking_end" and msg.content[i].thinking
        or nil,
      toolCall = kind == "toolcall_end" and msg.content[i] or nil,
    })
  end
  update({ type = "start", partial = msg })
  for line in lines do
    if signal.aborted then
      reason = "aborted"
      break
    end
    local data = ollama and line or line:match("^data:%s*(.*)")
    if not data and line:match("^%s*{") then
      local problem = json.decode(line)
      if problem and problem.error then
        error(type(problem.error) == "table" and problem.error.message or problem.error)
      end
    end
    if data == "[DONE]" then
      if not reason and indices.text and not next(calls) then
        reason = "stop"
      end
      break
    end
    if data and data ~= "" then
      local packet, why = json.decode(data)
      if not packet then
        error(why)
      end
      if onPacket then
        onPacket(packet, model)
      end
      if packet.error then
        error(type(packet.error) == "table" and packet.error.message or packet.error)
      end
      if adapter.packet then
        packet = adapter.packet(packet, state)
      end
      local usage = type(packet.usage) == "table" and packet.usage or {}
      msg.usage.input = packet.prompt_eval_count or usage.prompt_tokens or msg.usage.input
      msg.usage.output = packet.eval_count or usage.completion_tokens or msg.usage.output
      local cached = usage.cached_tokens
        or (usage.prompt_tokens_details and usage.prompt_tokens_details.cached_tokens)
      if type(cached) == "number" then
        msg.usage.input = math.max(0, msg.usage.input - cached)
        msg.usage.cacheRead = cached
      end
      msg.usage.cacheRead = usage.cache_read or msg.usage.cacheRead
      msg.usage.cacheWrite = usage.cache_write or msg.usage.cacheWrite
      msg.usage.totalTokens = msg.usage.input + msg.usage.output + msg.usage.cacheRead + msg.usage.cacheWrite
      local choice = packet.choices and packet.choices[1]
      local delta = packet.message or (choice and choice.delta) or {}
      local thought = delta.reasoning_content or delta.thinking or delta.reasoning
      if type(thought) == "string" and #thought > 0 then
        if not indices.thinking then
          indices.thinking = #msg.content + 1
          msg.content[indices.thinking] = { type = "thinking", thinking = "" }
          event("thinking_start", indices.thinking)
        end
        local block = msg.content[indices.thinking]
        block.thinking = block.thinking .. thought
        event("thinking_delta", indices.thinking, thought)
      end
      if delta.signature and indices.thinking then
        msg.content[indices.thinking].thinkingSignature = delta.signature
      end
      local part = delta.content
      if
        indices.thinking
        and not ended.thinking
        and ((type(part) == "string" and #part > 0) or type(delta.tool_calls) == "table")
      then
        event("thinking_end", indices.thinking)
        ended.thinking = true
      end
      if type(part) == "string" and #part > 0 then
        if not indices.text then
          indices.text = #msg.content + 1
          msg.content[indices.text] = { type = "text", text = "" }
          event("text_start", indices.text)
        end
        local block = msg.content[indices.text]
        local text = block.text .. part
        local cutoff = not next(calls) and repeated(text, part)
        if cutoff then
          block.text = text:sub(1, cutoff)
          problem = "Stopped repeated model output."
          reason = "error"
          break
        end
        block.text = text
        event("text_delta", indices.text, part)
      end
      if type(delta.tool_calls) == "table" then
        for j, tool in ipairs(delta.tool_calls) do
          local key = ollama and (#calls + 1) or ((tool.index or j - 1) + 1)
          local fn = tool["function"] or {}
          if not calls[key] then
            local block =
              { type = "toolCall", id = tool.id or ("call_" .. key), name = fn.name or "", arguments = {} }
            block.thoughtSignature = tool.thoughtSignature
            msg.content[#msg.content + 1] = block
            calls[key] = { block = block, raw = {}, index = #msg.content }
            event("toolcall_start", #msg.content)
          elseif fn.name then
            calls[key].block.name = calls[key].block.name .. fn.name
          end
          local c = calls[key]
          if tool.id then
            c.block.id = tool.id
          end
          local fragment = fn.arguments or ""
          if type(fragment) == "table" then
            fragment = assert(json.encode(fragment))
          end
          c.raw[#c.raw + 1] = fragment
          event("toolcall_delta", c.index, fragment)
        end
      end
      if packet.done then
        reason = packet.done_reason or "stop"
        break
      end
      if choice and type(choice.finish_reason) == "string" then
        reason = choice.finish_reason
      end
    end
  end
  if indices.thinking and not ended.thinking then
    event("thinking_end", indices.thinking)
  end
  if indices.text then
    event("text_end", indices.text)
  end
  for _, call in pairs(calls) do
    local raw = table.concat(call.raw)
    local args = json.decode(raw)
    if type(args) ~= "table" or not raw:match("^%s*{") or call.block.name == "" then
      problem = "Malformed tool call"
    else
      call.block.arguments = args
    end
    event("toolcall_end", call.index)
  end
  if signal.aborted then
    reason = "aborted"
  end
  if not reason then
    problem = "Incomplete model response"
  end
  if reason == "length" or reason == "aborted" then
    msg.stopReason = reason
  elseif problem or (reason ~= "stop" and reason ~= "tool_calls") then
    msg.stopReason = "error"
    msg.errorMessage = problem or reason
  else
    msg.stopReason = next(calls) and "toolUse" or "stop"
  end
  return msg
end

function M.new(provider, base, key, extraHeaders, source)
  local localApi = provider == "ollama"
  local adapter = assert(adapters[provider], "Unsupported provider")
  base = base or adapter.base
  assert(
    base:match("^https://") or base:match("^http://127%.0%.0%.1:") or base:match("^http://localhost:"),
    "Use HTTPS or loopback"
  )
  base = base:gsub("/$", "")
  return function(model, ctx, options, update, signal)
    local url = base .. (type(adapter.path) == "function" and adapter.path(model) or adapter.path)
    local token = options.apiKey or key
    local auth = adapter.auth or "Authorization: Bearer "
    if source == "azure" then
      auth = "api-key: "
      local version = os.getenv("AZURE_OPENAI_API_VERSION") or "v1"
      assert(version:match("^[%w.%-]+$"), "Invalid Azure API version")
      url = url .. "?api-version=" .. version
    elseif source == "cloudflare-ai-gateway" then
      auth = "cf-aig-authorization: Bearer "
    end
    local payload = (adapter.request or M.request)(model, ctx, localApi)
    if source == "azure" then
      for id, deployment in (os.getenv("AZURE_OPENAI_DEPLOYMENT_NAME_MAP") or ""):gmatch("([^,=]+)=([^,]+)") do
        if id:match("^%s*(.-)%s*$") == model then
          payload.model = deployment:match("^%s*(.-)%s*$")
        end
      end
    end
    if provider == "anthropic" and options.maxTokens then
      payload.max_tokens = options.maxTokens
    end
    if options.reasoning and options.reasoning ~= "off" then
      if provider == "openai-responses" then
        payload.reasoning = { effort = options.reasoning, summary = "auto" }
      elseif provider == "openai" then
        payload.reasoning_effort = options.reasoning
      elseif provider == "ollama" then
        payload.think = true
      end
    end
    if options.onPayload then
      payload = options.onPayload(payload, model) or payload
    end
    local body = assert(json.encode(payload))
    local headers = { "Content-Type: application/json" }
    for _, line in ipairs(extraHeaders or {}) do
      headers[#headers + 1] = line
    end
    if adapter.headers then
      for line in adapter.headers:gmatch("[^\r\n]+") do
        headers[#headers + 1] = line
      end
    end
    if token then
      headers[#headers + 1] = auth .. token
    end
    local ok, result = pcall(http, url, headers, body, signal, options, function(lines)
      return parse(lines, model, provider, update, signal, options.onProviderStreamEvent)
    end)
    if not ok then
      return {
        role = "assistant",
        model = model,
        provider = provider,
        content = {},
        stopReason = signal.aborted and "aborted" or "error",
        errorMessage = tostring(result),
        timestamp = clock(),
      }
    end
    return result
  end
end
function M.forProvider(name, custom)
  return function(model, ctx, options, update, signal)
    local route = models.virtual(name, model)
    if route then
      local previous
      for i = #ctx.messages, 1, -1 do
        local message = ctx.messages[i]
        if
          message.role == "assistant"
          and message.stopReason ~= "error"
          and message.stopReason ~= "aborted"
        then
          previous =
            { model = models.get(message.provider, message.model), thinkingLevel = message.thinkingLevel }
          break
        end
      end
      local tail = ctx.messages[#ctx.messages]
      local target = route.route({
        model = route.model,
        messages = ctx.messages,
        signal = signal,
        previous = previous,
        reason = options.compacting and "compaction"
          or tail and tail.role == "toolResult" and "tool"
          or "user",
        thinkingLevel = options.reasoning or "off",
      })
      local physical = assert(target.model, "Missing route destination")
      assert(not models.virtual(physical.provider, physical.id), "Virtual model recursion")
      assert(models.get(physical.provider, physical.id), "Unknown physical model")
      local nextOptions = {}
      for k, v in pairs(options) do
        nextOptions[k] = v
      end
      nextOptions.reasoning = target.thinkingLevel
      if nextOptions.reasoning == "off" then
        nextOptions.reasoning = nil
      end
      local response = M.forProvider(physical.provider)(physical.id, ctx, nextOptions, update, signal)
      response.thinkingLevel = target.thinkingLevel or "off"
      return response
    end
    local protocol, base, key, entry = models.resolve(name, model, custom)
    local handler = models.handler(name)
    local stream
    if handler then
      stream = function(_, context, params, notify, abort)
        params.apiKey = params.apiKey or key
        return handler(entry, context, params, notify, abort)
      end
    else
      stream = M.new(protocol, base, key, not custom and models.headers(name), name)
    end
    local function forward(e)
      e.partial.provider = name
      update(e)
    end
    if
      name == "kimi-coding"
      and not custom
      and not options.apiKey
      and not require("oauth").key(name)
      and not os.getenv("KIMI_API_KEY")
      and not os.getenv("PI_API_KEY")
    then
      assert(entry and entry.baseUrl == "https://api.kimi.com/coding/v1", "Unexpected OAuth destination")
      options.apiKey = require("oauth").access(name, signal)
    end
    if entry and entry.maxTokens and not options.maxTokens then
      options.maxTokens = math.min(entry.maxTokens, 32000)
    end
    local response = stream(model, ctx, options, forward, signal)
    response.provider = name
    models.price(entry, response.usage)
    return response
  end
end
M.parse = parse
return M
