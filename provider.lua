local clock = require("clock")
local json = require("cjson.safe")
local spawn = require("process")
local adapters = require("adapters")
local M = {}
local function quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end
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
  for _, m in ipairs(ctx.messages) do
    local item = { role = m.role, content = text(m) }
    if m.role == "toolResult" then
      item.role = "tool"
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
  return body
end

local function parse(lines, model, provider, update, signal)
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
  local reason, problem
  local function event(kind, i, delta)
    update({
      type = kind,
      partial = msg,
      contentIndex = i - 1,
      delta = delta,
      content = kind == "text_end" and msg.content[i].text or nil,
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
      break
    end
    if data and data ~= "" then
      local packet, why = json.decode(data)
      if not packet then
        error(why)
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
      msg.usage.totalTokens = msg.usage.input + msg.usage.output
      local choice = packet.choices and packet.choices[1]
      local delta = packet.message or (choice and choice.delta) or {}
      local part = delta.content
      if type(part) == "string" and #part > 0 then
        if not indices.text then
          indices.text = #msg.content + 1
          msg.content[indices.text] = { type = "text", text = "" }
          event("text_start", indices.text)
        end
        local block = msg.content[indices.text]
        block.text = block.text .. part
        event("text_delta", indices.text, part)
      end
      if type(delta.tool_calls) == "table" then
        for j, tool in ipairs(delta.tool_calls) do
          local key = ollama and (#calls + 1) or ((tool.index or j - 1) + 1)
          local fn = tool["function"] or {}
          if not calls[key] then
            local block =
              { type = "toolCall", id = tool.id or ("call_" .. key), name = fn.name or "", arguments = {} }
            msg.content[#msg.content + 1] = block
            calls[key] = { block = block, raw = "", index = #msg.content }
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
          c.raw = c.raw .. fragment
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
  if indices.text then
    event("text_end", indices.text)
  end
  for _, call in pairs(calls) do
    local args = json.decode(call.raw)
    if type(args) ~= "table" or not call.raw:match("^%s*{") or call.block.name == "" then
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

function M.new(provider, base, key)
  local localApi = provider == "ollama"
  local adapter = assert(adapters[provider], "Unsupported provider")
  base = base or adapter.base
  assert(
    base:match("^https://") or base:match("^http://127%.0%.0%.1:") or base:match("^http://localhost:"),
    "Use HTTPS or loopback"
  )
  local url = base:gsub("/$", "") .. adapter.path
  return function(model, ctx, options, update, signal)
    local token = options.apiKey or key
    local payload = (adapter.request or M.request)(model, ctx, localApi)
    if options.onPayload then
      payload = options.onPayload(payload, model) or payload
    end
    local body = assert(json.encode(payload))
    local input, headers = os.tmpname(), os.tmpname()
    local pipe
    local ok, result = pcall(function()
      local file = assert(io.open(input, "wb"))
      assert(file:write(body))
      assert(file:close())
      file = assert(io.open(headers, "wb"))
      assert(file:write("Content-Type: application/json\n"))
      if adapter.headers then
        assert(file:write(adapter.headers))
      end
      if token then
        assert(not token:find("[\r\n]"), "Invalid header")
        assert(file:write(adapter.auth or "Authorization: Bearer ", token, "\n"))
      end
      assert(file:close())
      pipe = spawn(
        "exec curl -q -sSN --fail-with-body --connect-timeout 15 --max-time 600 "
          .. "--noproxy localhost,127.0.0.1 -H @"
          .. quote(headers)
          .. " --data-binary @"
          .. quote(input)
          .. " -- "
          .. quote(url),
        signal,
        false
      )
      return parse(pipe.line, model, provider, update, signal)
    end)
    if pipe then
      pipe.close(true)
    end
    os.remove(input)
    os.remove(headers)
    if not ok then
      return {
        role = "assistant",
        model = model,
        provider = provider,
        content = {},
        stopReason = "error",
        errorMessage = tostring(result),
        timestamp = clock(),
      }
    end
    return result
  end
end
M.parse = parse
return M
