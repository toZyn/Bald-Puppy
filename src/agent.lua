local clock = require("clock")
local validate = require("schema")
local M = {}
local defaultStream
function M.setDefaultStreamFn(fn)
  defaultStream = fn
end
local function copy(t)
  local out = {}
  for k, v in pairs(t or {}) do
    out[k] = v
  end
  return out
end

local function equal(a, b)
  if a == b then
    return true
  end
  if type(a) ~= "table" or type(b) ~= "table" then
    return false
  end
  for k, v in pairs(a) do
    if not equal(v, b[k]) then
      return false
    end
  end
  for k in pairs(b) do
    if a[k] == nil then
      return false
    end
  end
  return true
end

local function declare(ctx, pending)
  local current, wanted, added, removed = {}, {}, {}, {}
  local index
  for i, m in ipairs(pending) do
    if m.role == "system" then
      index = i
    end
  end
  local function replay(m)
    for _, name in ipairs(m.toolsRemoved or {}) do
      current[name] = nil
    end
    for _, t in ipairs(m.toolsAdded or {}) do
      current[t.name] = t
    end
  end
  for _, m in ipairs(ctx.messages) do
    replay(m)
  end
  for i, m in ipairs(pending) do
    if i ~= index then
      replay(m)
    end
  end
  for _, t in ipairs(ctx.tools or {}) do
    local d = { name = t.name, description = t.description, parameters = t.parameters }
    wanted[t.name] = true
    if not equal(current[t.name], d) then
      added[#added + 1] = d
    end
  end
  for name in pairs(current) do
    if not wanted[name] then
      removed[#removed + 1] = name
    end
  end
  table.sort(removed)
  if index or #added + #removed > 0 then
    local m = index and copy(pending[index]) or { role = "system", content = "", timestamp = clock() }
    m.toolsAdded = #added > 0 and added or nil
    m.toolsRemoved = #removed > 0 and removed or nil
    if index then
      pending[index] = m
    else
      table.insert(pending, 1, m)
    end
  end
  return pending
end

local function failure(reason, terminate)
  return { content = { { type = "text", text = tostring(reason) } }, details = {}, terminate = terminate },
    true
end

local function execute(ctx, cfg, msg, call, emit, signal, parallel)
  local function event(kind, fields)
    fields.type, fields.toolCallId, fields.toolName = kind, call.id, call.name
    emit(fields)
  end
  event("tool_execution_start", { args = call.arguments })
  local durationMs
  local function run()
    if msg.stopReason == "length" then
      return failure(
        ('Tool call "%s" was not executed: the response hit the output token limit, so its arguments may be truncated. Re-issue the tool call with complete arguments.'):format(
          call.name
        )
      )
    end
    if signal.aborted then
      return failure("Operation aborted")
    end
    local tool
    for _, t in ipairs(ctx.tools or {}) do
      if t.name == call.name then
        tool = t
        break
      end
    end
    if not tool then
      return failure(
        cfg.missingToolError and cfg.missingToolError(call) or "Tool " .. call.name .. " not found"
      )
    end
    local args = call.arguments
    if tool.prepareArguments then
      args = tool.prepareArguments(args)
    end
    if tool.parameters then
      validate(tool.parameters, args)
    end
    if tool.validate then
      args = tool.validate(args)
    end
    local info = { context = ctx, assistantMessage = msg, toolCall = call, args = args }
    local before = cfg.beforeToolCall and cfg.beforeToolCall(info, signal)
    if signal.aborted then
      return failure("Operation aborted")
    end
    if before and before.block then
      return failure(before.reason or "Tool execution was blocked", before.terminate)
    end
    if parallel then
      coroutine.yield()
    end
    if signal.aborted then
      return failure("Operation aborted")
    end
    local started = clock(1)
    local accepting = true
    local ok, result = pcall(tool.execute, call.id, args, signal, function(partial)
      if not accepting then
        return
      end
      event("tool_execution_update", { args = args, partialResult = partial })
    end)
    accepting = false
    durationMs = clock(1) - started
    if ok and type(result) ~= "table" then
      ok, result = false, "Invalid tool result"
    end
    if not ok then
      result = failure(result)
    end
    info.result, info.isError = result, not ok or result.isError == true
    local patch = cfg.afterToolCall and cfg.afterToolCall(info, signal)
    if patch then
      result = copy(result)
      if patch.content then
        result.structuredContent = nil
      end
      for k, v in pairs(patch) do
        if k == "isError" then
          info.isError = v
        else
          result[k] = v
        end
      end
    end
    return result, info.isError
  end
  local ok, result, err = pcall(run)
  if not ok then
    result, err = failure(result)
  end
  event("tool_execution_end", { result = result, isError = err, durationMs = durationMs })
  return {
    role = "toolResult",
    toolCallId = call.id,
    toolName = call.name,
    content = result.content or {},
    details = result.details,
    usage = result.usage,
    isError = err,
    durationMs = durationMs,
    timestamp = clock(),
  },
    result.terminate == true
end

function M.runToolCall(call, options)
  local ctx = copy(options.context)
  ctx.tools = options.tools
  local outcome
  execute(ctx, options, options.assistantMessage, call, function(e)
    if e.type == "tool_execution_update" and options.onUpdate then
      options.onUpdate(e.partialResult)
    end
    if e.type == "tool_execution_end" then
      outcome = { toolCall = call, result = e.result, isError = e.isError, durationMs = e.durationMs }
    end
  end, options.signal or {})
  return outcome
end

-- Prepare every call before running a parallel batch. Yielding tools share
-- the Lua VM. Result messages are always committed in transcript order.
local STREAM_EVENT = {}
local function batchTools(ctx, cfg, msg, emit, signal, publish)
  local calls, jobs, results = {}, {}, {}
  local parallel = cfg.toolExecution ~= "sequential" and msg.stopReason ~= "length"
  for _, call in ipairs(msg.content) do
    if call.type == "toolCall" then
      calls[#calls + 1] = call
      for _, tool in ipairs(ctx.tools or {}) do
        if tool.name == call.name and tool.executionMode == "sequential" then
          parallel = false
        end
      end
    end
  end
  local again = false
  local function step(i)
    local job = jobs[i]
    local ok, result, terminate = coroutine.resume(job)
    -- Forward iterator events across the nested tool coroutine. A plain
    -- yield instead hands execution to the next tool in this batch.
    while ok and result == STREAM_EVENT do
      coroutine.yield(STREAM_EVENT, terminate)
      ok, result, terminate = coroutine.resume(job)
    end
    if not ok then
      error(result, 0)
    end
    if coroutine.status(job) == "dead" then
      results[i] = result
      again = again or not terminate
      return true
    end
  end
  for i, call in ipairs(calls) do
    jobs[i] = coroutine.create(function()
      return execute(ctx, cfg, msg, call, emit, signal, parallel)
    end)
    if parallel then
      step(i)
    else
      while not step(i) do
        if cfg.idle then
          cfg.idle()
        end
      end
      publish(results[i])
    end
  end
  if parallel then
    local pending = true
    while pending do
      pending = false
      for i = 1, #jobs do
        if not results[i] and not step(i) then
          pending = true
        end
      end
      if pending and cfg.idle then
        cfg.idle()
      end
    end
    for _, result in ipairs(results) do
      publish(result)
    end
  end
  return results, again
end

local function loop(prompts, context, config, emit, signal, stream)
  local ctx, cfg, out = copy(context), copy(config), {}
  ctx.messages = copy(ctx.messages)
  signal = signal or {}
  emit = emit or function() end
  stream = assert(stream or cfg.streamFn or defaultStream, "streamFn required")
  local function append(m)
    ctx.messages[#ctx.messages + 1], out[#out + 1] = m, m
  end
  local function publish(m)
    emit({ type = "message_start", message = m })
    emit({ type = "message_end", message = m })
    append(m)
  end
  local function poll(fn)
    return fn and fn() or {}
  end
  local function prepare(update)
    update = update or {}
    ctx, cfg.model = update.context or ctx, update.model or cfg.model
    if update.thinkingLevel then
      cfg.reasoning = update.thinkingLevel
    end
    if cfg.reasoning == "off" then
      cfg.reasoning = nil
    end
    return copy(update.messages)
  end
  emit({ type = "agent_start" })
  emit({ type = "turn_start" })
  if prompts then
    for _, m in ipairs(declare(ctx, copy(prompts))) do
      publish(m)
    end
  end
  local pending, last = cfg.skipInitialSteeringPoll and {} or poll(cfg.getSteeringMessages)
  while true do
    local batch = {}
    if last then
      if cfg.prepareNextTurn then
        batch = prepare(cfg.prepareNextTurn(last))
      end
      if #pending == 0 then
        pending = poll(cfg.getSteeringMessages)
      end
      emit({ type = "turn_start" })
    end
    for _, m in ipairs(pending) do
      batch[#batch + 1] = m
    end
    for _, m in ipairs(declare(ctx, batch)) do
      publish(m)
    end
    if cfg.prepareRequest then
      prepare(
        cfg.prepareRequest(
          { context = ctx, model = cfg.model, thinkingLevel = cfg.reasoning or "off" },
          signal
        )
      )
    end
    local request = copy(ctx)
    request.messages = copy(ctx.messages)
    if cfg.transformContext then
      request.messages = cfg.transformContext(request.messages, signal)
    end
    if cfg.convertToLlm then
      request.messages = cfg.convertToLlm(request.messages)
    end
    local started = false
    local function update(e)
      if e.type == "start" then
        started = true
        emit({ type = "message_start", message = copy(e.partial) })
      elseif started then
        emit({ type = "message_update", message = copy(e.partial), assistantMessageEvent = e })
      end
    end
    local options = copy(cfg)
    options.signal = signal
    if cfg.getApiKey then
      options.apiKey = cfg.getApiKey(type(cfg.model) == "table" and cfg.model.provider or cfg.provider)
        or cfg.apiKey
    end
    local msg
    if signal.aborted then
      msg = { role = "assistant", content = {}, stopReason = "aborted", timestamp = clock() }
    else
      msg = stream(cfg.model, request, options, update, signal)
    end
    msg.thinkingLevel = cfg.reasoning or "off"
    if not started then
      emit({ type = "message_start", message = copy(msg) })
    end
    emit({ type = "message_end", message = msg })
    append(msg)
    local failed = msg.stopReason == "error" or msg.stopReason == "aborted"
    local results, again = {}, false
    if not failed then
      results, again = batchTools(ctx, cfg, msg, emit, signal, publish)
    end
    last = { context = ctx, message = msg, toolResults = results, newMessages = out }
    local decision = cfg.finishTurn and cfg.finishTurn(last, signal) or {}
    emit({ type = "turn_end", message = msg, toolResults = results })
    if failed or decision.action == "end" then
      break
    end
    pending = poll(cfg.getSteeringMessages)
    if not again and #pending == 0 then
      pending = poll(cfg.getFollowUpMessages)
      if #pending == 0 and decision.action ~= "continue" then
        break
      end
    end
  end
  emit({ type = "agent_end", messages = out })
  return out
end

M.runAgentLoop = loop
function M.runAgentLoopContinue(context, ...)
  local last = context.messages[#context.messages]
  if not last then
    error("Cannot continue: no messages in context", 2)
  end
  if last.role == "assistant" then
    error("Cannot continue from message role: assistant", 2)
  end
  return loop(nil, context, ...)
end

local function eventStream(prompts, context, config, signal, streamFn)
  local function emit(e)
    coroutine.yield(STREAM_EVENT, e)
  end
  local worker = coroutine.create(function()
    return loop(prompts, context, config, emit, signal, streamFn)
  end)
  local result
  local function nextEvent()
    while coroutine.status(worker) ~= "dead" do
      local ok, kind, event = coroutine.resume(worker)
      if not ok then
        error(kind, 0)
      end
      if kind == STREAM_EVENT then
        return event
      end
      if coroutine.status(worker) == "dead" then
        result = kind
      end
    end
  end
  return setmetatable({
    result = function()
      while nextEvent() do
      end
      return result
    end,
  }, { __call = nextEvent })
end
M.agentLoop = eventStream
function M.agentLoopContinue(context, config, signal, streamFn)
  local last = context.messages[#context.messages]
  if not last then
    error("Cannot continue: no messages in context", 2)
  end
  if last.role == "assistant" then
    error("Cannot continue from message role: assistant", 2)
  end
  return eventStream(nil, context, config, signal, streamFn)
end

local Agent = {}
Agent.__index = Agent
function M.new(options)
  options = options or {}
  local state = copy(options.initialState)
  state.messages, state.tools = copy(state.messages), copy(state.tools)
  if
    (not state.messages[1] or state.messages[1].role ~= "system")
    and (#state.tools > 0 or (state.systemPrompt or "") ~= "")
  then
    local initial = { role = "system", content = state.systemPrompt or "", timestamp = 0 }
    table.insert(state.messages, 1, declare({ tools = state.tools, messages = {} }, { initial })[1])
  end
  state.model = state.model or options.model
  state.thinkingLevel = state.thinkingLevel or options.reasoning or "off"
  state.isStreaming, state.pendingToolCalls = false, {}
  return setmetatable(
    { state = state, options = options, listeners = {}, steering = {}, followups = {} },
    Agent
  )
end

function Agent:subscribe(fn)
  self.listeners[#self.listeners + 1] = fn
  return function()
    for i, f in ipairs(self.listeners) do
      if f == fn then
        table.remove(self.listeners, i)
        break
      end
    end
  end
end
function Agent:abort()
  local signal = self.signal or self.compactSignal
  if signal then
    signal.aborted = true
  end
end
function Agent:steer(m)
  self.steering[#self.steering + 1] = m
end
function Agent:followUp(m)
  self.followups[#self.followups + 1] = m
end
function Agent:clearSteeringQueue()
  self.steering = {}
end
function Agent:clearFollowUpQueue()
  self.followups = {}
end
function Agent:clearAllQueues()
  self.steering, self.followups = {}, {}
end
function Agent:hasQueuedMessages()
  return #self.steering + #self.followups > 0
end
function Agent:peekQueuedMessages()
  local q, mode = self.steering, self.options.steeringMode
  if #q == 0 then
    q, mode = self.followups, self.options.followUpMode
  end
  if mode == "all" then
    return copy(q)
  end
  return { q[1] }
end

local function drain(queue, mode)
  if mode ~= "all" then
    return { table.remove(queue, 1) }
  end
  local list = copy(queue)
  for i = #queue, 1, -1 do
    queue[i] = nil
  end
  return list
end

function Agent:_run(prompts, skip)
  local s, cfg = self.state, copy(self.options)
  assert(not self.signal, "Agent is already processing a prompt")
  cfg.skipInitialSteeringPoll = skip
  cfg.model = s.model
  cfg.reasoning = s.thinkingLevel
  if cfg.reasoning == "off" then
    cfg.reasoning = nil
  end
  if cfg.prepareNextTurnWithContext then
    cfg.prepareNextTurn = function(last)
      return cfg.prepareNextTurnWithContext(last, self.signal)
    end
  elseif cfg.prepareNextTurn then
    cfg.prepareNextTurn = function()
      return self.options.prepareNextTurn(self.signal)
    end
  end
  if not cfg.convertToLlm then
    cfg.convertToLlm = function(messages)
      local out = {}
      for _, m in ipairs(messages) do
        if m.role == "custom" then
          out[#out + 1] = { role = "user", content = m.content, timestamp = m.timestamp }
        elseif m.role == "system" or m.role == "user" or m.role == "assistant" or m.role == "toolResult" then
          out[#out + 1] = m
        end
      end
      return out
    end
  end
  cfg.getSteeringMessages = function()
    return drain(self.steering, cfg.steeringMode)
  end
  cfg.getFollowUpMessages = function()
    return drain(self.followups, cfg.followUpMode)
  end
  self.signal = { aborted = false, poll = cfg.poll }
  s.isStreaming, s.errorMessage = true, nil
  local notifying = false
  local function emit(e)
    if e.type == "message_end" then
      s.messages[#s.messages + 1] = e.message
      s.streamingMessage = nil
    elseif e.type == "message_start" or e.type == "message_update" then
      s.streamingMessage = e.message
    elseif e.type == "tool_execution_start" then
      s.pendingToolCalls[e.toolCallId] = true
    elseif e.type == "tool_execution_end" then
      s.pendingToolCalls[e.toolCallId] = nil
    elseif e.type == "turn_end" then
      s.errorMessage = e.message.errorMessage
    end
    for _, fn in ipairs(copy(self.listeners)) do
      notifying = true
      fn(e, self.signal)
      notifying = false
    end
  end
  local context = { messages = s.messages, tools = s.tools }
  local ok, result = pcall(function()
    if prompts then
      return loop(prompts, context, cfg, emit, self.signal)
    end
    return M.runAgentLoopContinue(context, cfg, emit, self.signal)
  end)
  if not ok and not notifying then
    local model = type(s.model) == "table" and s.model or { id = s.model }
    local failure = {
      role = "assistant",
      content = { { type = "text", text = "" } },
      api = model.api,
      provider = model.provider,
      model = model.id,
      timestamp = clock(),
      stopReason = self.signal.aborted and "aborted" or "error",
      errorMessage = tostring(result),
      usage = {
        input = 0,
        output = 0,
        cacheRead = 0,
        cacheWrite = 0,
        totalTokens = 0,
        cost = { input = 0, output = 0, cacheRead = 0, cacheWrite = 0, total = 0 },
      },
    }
    ok, result = pcall(function()
      emit({ type = "message_start", message = failure })
      emit({ type = "message_end", message = failure })
      emit({ type = "turn_end", message = failure, toolResults = {} })
      emit({ type = "agent_end", messages = { failure } })
      return { failure }
    end)
  end
  self.signal, s.isStreaming, s.streamingMessage, s.pendingToolCalls = nil, false, nil, {}
  if not ok then
    s.errorMessage = tostring(result)
    error(result, 0)
  end
  return result
end

function Agent:prompt(input, images, continuation)
  if type(input) == "string" then
    local content = { { type = "text", text = input } }
    for _, image in ipairs(images or {}) do
      content[#content + 1] = image
    end
    input = { role = "user", content = content, timestamp = clock(), continuation = continuation and true or nil }
  end
  return self:_run(input.role and { input } or input)
end
function Agent:reset()
  assert(not self.signal, "Agent is already processing. Wait for completion before resetting.")
  local s = self.state
  local prompt
  for _, m in ipairs(s.messages) do
    if m.role == "system" and m.content ~= "" then
      prompt = m.content
    end
  end
  local initial = { role = "system", content = prompt or "", timestamp = 0 }
  s.messages = (prompt or #s.tools > 0) and declare({ messages = {}, tools = s.tools }, { initial }) or {}
  s.pendingToolCalls, s.streamingMessage, s.errorMessage = {}, nil, nil
  self:clearAllQueues()
end
function Agent:continue()
  assert(not self.signal, "Agent is already processing. Wait for completion before continuing.")
  local messages = self.state.messages
  local hasMessage = false
  for _, message in ipairs(messages) do
    if message.role ~= "system" then
      hasMessage = true
      break
    end
  end
  assert(hasMessage, "No messages to continue from")
  if messages[#messages] and messages[#messages].role == "assistant" then
    local queued = drain(self.steering, self.options.steeringMode)
    if #queued > 0 then
      return self:_run(queued, true)
    end
    queued = drain(self.followups, self.options.followUpMode)
    if #queued > 0 then
      return self:_run(queued)
    end
    error("Cannot continue from message role: assistant", 2)
  end
  return self:_run()
end
function M.streamProxy(...)
  return require("proxy").stream(...)
end
return M
