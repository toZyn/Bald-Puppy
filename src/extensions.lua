local agent = require("agent")
local clock = require("clock")
local M = {}
function M.attach(app, opts, getSession)
  local handlers, registered = {}, {}
  local active = app.state.tools
  for _, t in ipairs(active) do
    registered[t.name] = t
  end
  function app:on(name, fn)
    assert(type(fn) == "function", "Expected event handler")
    handlers[name] = handlers[name] or {}
    table.insert(handlers[name], fn)
    return function()
      for i, handler in ipairs(handlers[name]) do
        if handler == fn then
          table.remove(handlers[name], i)
          break
        end
      end
    end
  end
  local function fire(event)
    local result
    local batch = {}
    for i, fn in ipairs(handlers[event.type] or {}) do
      batch[i] = fn
    end
    for _, fn in ipairs(batch) do
      local change = fn(event, app)
      if change then
        if change.cancel or change.block or change.action == "handled" then
          return change
        end
        if event.type == "before_provider_request" then
          event.payload = change.payload or change
        elseif event.type == "context" and change.messages then
          event.messages = change.messages
        elseif event.type == "before_agent_start" and change.systemPrompt then
          event.systemPrompt = change.systemPrompt
        elseif event.type == "input" and change.action == "transform" then
          event.text = change.text or event.text
          event.images = change.images or event.images
        end
        result = change
      end
    end
    return result
  end
  opts.renderers, opts.entries, opts.markdown = {}, {}, {}
  local renderers, pending = {}, {}
  function app:registerEntryRenderer(name, fn)
    assert(type(fn) == "function", "Expected entry renderer")
    opts.entries[name] = fn
  end
  function app:registerMarkdownTransformer(fn, options)
    local types = {}
    for _, name in ipairs(options and options.messageTypes or { "user", "assistant", "assistant-thinking" }) do
      types[name] = true
    end
    opts.markdown[#opts.markdown + 1] = { fn = fn, types = types }
  end
  function app:registerToolRenderer(fn)
    assert(type(fn) == "function", "Expected tool renderer")
    renderers[#renderers + 1] = fn
  end
  function opts.renderTool(name, method, ...)
    local function resolve(i)
      if i == 0 then
        return registered[name]
      end
      return renderers[i](name, function()
        return resolve(i - 1)
      end)
    end
    local renderer = resolve(#renderers)
    if renderer and renderer[method] then
      return renderer[method](...)
    end
  end
  function app:appendUsage(record)
    assert(type(record.usage) == "table", "Expected usage")
    for _, field in ipairs({ "input", "output", "cacheRead", "cacheWrite" }) do
      local n = record.usage[field] or 0
      assert(type(n) == "number" and n >= 0, "Invalid token count")
    end
    getSession().record({
      type = "usage",
      provider = record.provider,
      model = record.model,
      kind = record.kind,
      usage = record.usage,
      note = record.note,
    })
  end
  function app:registerPendingNamespace(namespace, ready)
    local key = assert(namespace.name, "Missing namespace name")
    assert(not pending[key] and type(ready) == "function", "Duplicate namespace or invalid loader")
    local item = { namespace = namespace }
    pending[key] = item
    function item.ready()
      if pending[key] ~= item then
        return
      end
      pending[key] = nil
      return ready()
    end
  end
  function app:getPendingNamespaces()
    local out = {}
    for _, item in pairs(pending) do
      out[#out + 1] = item
    end
    return out
  end
  function app:registerMessageRenderer(name, renderer)
    assert(type(renderer) == "function", "Expected a renderer")
    opts.renderers[name] = renderer
  end
  function app:sendMessage(message, options)
    assert(type(message.customType) == "string" and message.content, "Invalid custom message")
    local m = {
      role = "custom",
      customType = message.customType,
      content = message.content,
      display = message.display,
      details = message.details,
      timestamp = clock(),
    }
    if self.signal then
      if options and options.deliverAs == "followUp" then
        return self:followUp(m)
      end
      return self:steer(m)
    end
    if options and options.triggerTurn then
      return self:prompt(m)
    end
    getSession().save(m)
    table.insert(self.state.messages, m)
    if m.display and not opts.paint and opts.mode == "text" and type(m.content) == "string" then
      print(m.content)
    end
  end
  function app:exec(command, args, options)
    options = options or {}
    local quote = require("resources").quote
    local words = { quote(command) }
    for _, v in ipairs(args or {}) do
      words[#words + 1] = quote(v)
    end
    local file = os.tmpname()
    local prefix = options.cwd and "cd " .. quote(options.cwd) .. " && " or ""
    local script = prefix .. "exec " .. table.concat(words, " ") .. " 2>" .. quote(file)
    local timeout = options.timeout and assert(tonumber(options.timeout)) / 1000
    local success, result = pcall(require("bash").run, script, options.signal or self.signal, timeout)
    local stderr = require("resources").read(file)
    os.remove(file)
    if not success then
      error(result, 0)
    end
    local stdout = result.output
    if result.fullOutputPath then
      stdout = require("resources").read(result.fullOutputPath)
      os.remove(result.fullOutputPath)
    end
    return {
      stdout = stdout,
      stderr = stderr or "",
      code = result.exitCode,
      killed = result.cancelled or result.exitCode == 124,
    }
  end
  app.cwd = opts.resources and opts.resources.cwd or os.getenv("PWD")
  opts.statuses = {}
  app.ui = {
    notify = function(text)
      if opts.notify then
        opts.notify(text)
      else
        io.stderr:write(tostring(text), "\n")
      end
    end,
    setStatus = function(key, text)
      opts.statuses[key] = text
    end,
  }
  function app:shutdown()
    opts.shutdown = true
  end
  function app:reload()
    opts.reload = true
  end
  function app:hasPendingMessages()
    return self:hasQueuedMessages()
  end
  function app:getSystemPrompt()
    local m = self.state.messages[1]
    return m and m.role == "system" and m.content or ""
  end
  function app:compact(options)
    options = options or {}
    local ok, result = pcall(require("compact"), self, getSession(), options.customInstructions)
    if ok then
      if options.onComplete then
        options.onComplete(result)
      end
      return result
    end
    if options.onError then
      return options.onError(result)
    end
    error(result, 0)
  end
  local listeners = {}
  app.events = {}
  function app.events.on(name, handler)
    listeners[name] = listeners[name] or {}
    listeners[name][handler] = true
    return function()
      listeners[name][handler] = nil
    end
  end
  function app.events.emit(name, data)
    local batch = {}
    for handler in pairs(listeners[name] or {}) do
      batch[#batch + 1] = handler
    end
    for _, handler in ipairs(batch) do
      handler(data)
    end
  end
  function app:registerProvider(name, spec)
    if type(name) == "table" then
      spec = name
      name = spec.id
    end
    require("models").register(name, spec)
  end
  function app:registerVirtualModel(m)
    assert(type(m.route) == "function", "Expected model router")
    local key = "router:" .. m.provider .. "/" .. m.id
    require("models").setVirtual(m, function(request)
      request.state = getSession().latest(key)
      local result = m.route(request, self)
      if result.state ~= nil then
        self:appendEntry(key, result.state)
      end
      return result
    end)
  end
  function app:unregisterVirtualModel(provider, id)
    require("models").setVirtual({ provider = provider, id = id })
  end
  function app:unregisterProvider(name)
    require("models").unregister(name)
  end
  function app:getSettings()
    return opts.settings or {}
  end
  function app:getCommands()
    return opts.runtime.command({ type = "get_commands" }).commands
  end
  function app:appendEntry(name, data)
    assert(type(name) == "string" and name ~= "", "Missing entry type")
    getSession().record({ type = "custom", customType = name, data = data })
  end
  function app:setLabel(id, label)
    local session = getSession()
    assert(session.getEntry(id), "Unknown entry")
    session.record({ type = "label", targetId = id, label = label })
  end
  function app:isIdle()
    return not self.signal
  end
  function app:getContextUsage()
    local model = opts.runtime.model()
    local messages = self.state.messages
    for i = #messages, 1, -1 do
      local usage = messages[i].usage
      if usage and usage.totalTokens then
        return {
          tokens = usage.totalTokens,
          contextWindow = model.contextWindow,
          percent = model.contextWindow and 100 * usage.totalTokens / model.contextWindow,
        }
      end
    end
  end
  app.sessionManager = {}
  for method, field in pairs({
    getSessionId = "id",
    getSessionFile = "path",
    getSessionName = "name",
    getLeafId = "leafId",
    getEntries = "entries",
  }) do
    app.sessionManager[method] = function()
      return getSession()[field]
    end
  end
  function app.sessionManager:getEntry(id)
    return getSession().getEntry(id)
  end
  function app.sessionManager:getBranch(id)
    return getSession().branch(id)
  end
  function app.sessionManager:getTree()
    return getSession().tree()
  end
  function app.sessionManager:getLabel(id)
    return getSession().label(id)
  end
  app.modelRegistry = {
    getAll = function()
      return require("models").list()
    end,
    getAvailable = function()
      return opts.runtime.command({ type = "get_available_models" }).models
    end,
    find = function(_, name, id)
      return require("models").get(name, id)
    end,
  }
  app.model = opts.runtime and opts.runtime.model and opts.runtime.model()
  opts.shortcuts = {}
  function app:registerFlag(name, options)
    assert(not opts.flags[name], "Duplicate flag " .. name)
    assert(options.type == "boolean" or options.type == "string", "Invalid flag type")
    local value = opts.flagValues[name]
    if value == nil then
      value = options.default
    end
    if value == "true" and options.type == "boolean" then
      value = true
    end
    if value == "false" and options.type == "boolean" then
      value = false
    end
    assert(value == nil or type(value) == options.type, "Invalid flag --" .. name)
    opts.flags[name] = { value = value }
  end
  function app:getFlag(name)
    local flag = opts.flags[name]
    if flag then
      return flag.value
    end
  end
  function app:registerShortcut(key, options)
    local letter = key:lower():match("^ctrl%+([a-z])$")
    assert(letter and type(options.handler) == "function", "Expected ctrl+letter shortcut")
    opts.shortcuts[string.char(letter:byte() - 96)] = options.handler
  end
  function app:registerCommand(name, options)
    if type(options) == "function" then
      options = { handler = options }
    end
    assert(name:match("^[%w_-]+$") and type(options.handler) == "function", "Invalid command")
    opts.customCommands["/" .. name] = options.handler
    opts.descriptions["/" .. name] = options.description
    table.insert(opts.commands, "/" .. name)
  end
  function app:registerTool(tool)
    assert(
      type(tool.execute) == "function"
        and type(tool.name) == "string"
        and tool.parameters
        and tool.description,
      "Invalid tool"
    )
    assert(not registered[tool.name], "Duplicate tool " .. tool.name)
    local original = tool
    tool = {}
    for k, v in pairs(original) do
      tool[k] = v
    end
    local execute = tool.execute
    tool.execute = function(id, args, signal, update)
      return execute(id, args, signal, update, app)
    end
    registered[tool.name] = tool
    local active = tool.defaultActive ~= false
    if opts.explicitTools then
      active = opts.selected[tool.name]
    end
    if active then
      table.insert(self.state.tools, tool)
    end
  end
  function app:getActiveTools()
    local out = {}
    for _, t in ipairs(self.state.tools) do
      out[#out + 1] = t.name
    end
    return out
  end
  function app:getAllTools()
    local out = {}
    for _, t in pairs(registered) do
      out[#out + 1] = t
    end
    table.sort(out, function(a, b)
      return a.name < b.name
    end)
    return out
  end
  function app:setActiveTools(names)
    local list, seen = {}, {}
    for _, key in ipairs(names) do
      assert(not seen[key], "Duplicate tool")
      seen[key] = true
      list[#list + 1] = assert(registered[key], "Unknown tool " .. key)
    end
    for i = #self.state.tools, 1, -1 do
      self.state.tools[i] = nil
    end
    for _, t in ipairs(list) do
      self.state.tools[#self.state.tools + 1] = t
    end
  end
  function app:setSessionName(name)
    opts.runtime.command({ type = "set_session_name", name = name })
  end
  function app:getSessionName()
    return getSession().name
  end
  function app:setModel(m)
    return opts.runtime.command({ type = "set_model", provider = m.provider, modelId = m.id })
  end
  function app:setThinkingLevel(level)
    opts.runtime.command({ type = "set_thinking_level", level = level })
  end
  function app:getThinkingLevel()
    return self.state.thinkingLevel
  end
  function app:sendUserMessage(input, options)
    local m = {
      role = "user",
      timestamp = clock(),
      content = type(input) == "string" and { { type = "text", text = input } } or input,
    }
    if not self.state.isStreaming then
      if opts.prompt and type(input) == "string" then
        return opts.prompt(input)
      end
      return self:prompt(m)
    end
    assert(
      options and (options.deliverAs == "followUp" or options.deliverAs == "steer"),
      "Specify deliverAs while streaming"
    )
    if options.deliverAs == "followUp" then
      self:followUp(m)
    else
      self:steer(m)
    end
  end
  function app:getNestedTools()
    local tools, enabled = {}, {}
    for _, name in ipairs(self:getActiveTools()) do
      enabled[name] = true
    end
    for _, t in ipairs(self:getAllTools()) do
      if
        t.exposure ~= "model-only"
        and (enabled[t.name] or t.exposure == "codemode" or t.exposure == "deferred")
      then
        tools[#tools + 1] = t
      end
    end
    return tools
  end
  function app:executeTool(name, args)
    return agent.runToolCall({ id = "ext-" .. clock(), name = name, type = "toolCall", arguments = args }, {
      tools = self:getNestedTools(),
      signal = self.signal,
      context = self.state,
      assistantMessage = { role = "assistant", content = {}, stopReason = "toolUse" },
      beforeToolCall = self.options.beforeToolCall,
      afterToolCall = self.options.afterToolCall,
    })
  end
  local servers = {}
  function app:registerMcpServer(name, cfg)
    assert(not servers[name], "Duplicate MCP server")
    if cfg.enabled ~= false then
      local close, count = require("mcp").connect(self, name, cfg)
      servers[name] = { close = close, config = cfg, count = count }
    end
  end
  function app:getMcpServers()
    local list = {}
    for name, item in pairs(servers) do
      list[#list + 1] = { name = name, config = item.config }
    end
    return list
  end
  function app:unregisterMcpServer(name)
    local item = servers[name]
    if not item then
      return
    end
    item.close()
    servers[name] = nil
    local keep = {}
    for _, tool in ipairs(self.state.tools) do
      if tool.namespace ~= name then
        keep[#keep + 1] = tool.name
      end
    end
    for key, tool in pairs(registered) do
      if tool.namespace == name then
        registered[key] = nil
      end
    end
    self:setActiveTools(keep)
  end
  local function builtin(tool)
    if registered[tool.name] then
      return
    end
    tool.defaultActive = opts.selected and opts.selected[tool.name] or false
    app:registerTool(tool)
  end
  local function install()
    if not opts.customCommands["/llama"] then
      app:registerCommand("llama", {
        description = "List llama.cpp models",
        handler = function()
          local models = require("local_models").list(
            "llama.cpp",
            opts.provider == "llama.cpp" and opts["base-url"] or nil
          )
          opts.localModels = models
          local names = {}
          for _, model in ipairs(models) do
            names[#names + 1] = model.id
          end
          return table.concat(names, "\n")
        end,
      })
    end
    builtin(require("discovery").tool(app))
    builtin(require("codemode")(app, getSession))
    local failures = {}
    for name, cfg in pairs(opts.resources.servers or {}) do
      local ok, err = pcall(app.registerMcpServer, app, name, cfg)
      if not ok then
        failures[name] = tostring(err):match("^[^\n]+")
      end
    end
    if not opts.customCommands["/mcp"] then
      app:registerCommand("mcp", function()
        local names = {}
        for name in pairs(failures) do
          names[#names + 1] = name .. "  Unavailable · check configuration"
        end
        for name, server in pairs(servers) do
          names[#names + 1] = name .. "  Connected · " .. server.count .. " tools"
        end
        table.sort(names)
        return #names == 0 and "No MCP servers" or table.concat(names, "\n")
      end)
    end
  end
  app:subscribe(function(e)
    fire(e)
  end)
  local function start()
    install()
    app.options.onPayload = function(payload, model)
      local response = fire({ type = "before_provider_request", payload = payload, model = model })
      return response and (response.payload or response) or payload
    end
    app.options.onProviderStreamEvent = function(data, model)
      fire({ type = "provider_stream_event", data = data, model = model })
    end
    app.options.onResponse = function(response)
      opts.retrying = false
      fire({ type = "after_provider_response", status = response.status, headers = response.headers })
    end
    local before, after = app.options.beforeToolCall, app.options.afterToolCall
    app.options.beforeToolCall = function(ctx, signal)
      local decision = before and before(ctx, signal)
      if decision and decision.block then
        return decision
      end
      return fire({
        type = "tool_call",
        toolName = ctx.toolCall.name,
        toolCallId = ctx.toolCall.id,
        input = ctx.args,
      })
    end
    app.options.afterToolCall = function(ctx, signal)
      local patch = after and after(ctx, signal)
      local result = fire({
        type = "tool_result",
        toolName = ctx.toolCall.name,
        toolCallId = ctx.toolCall.id,
        input = ctx.args,
        content = patch and patch.content or ctx.result.content,
        details = ctx.result.details,
        isError = ctx.isError,
      })
      if not result then
        return patch
      end
      patch = patch or {}
      for k, v in pairs(result) do
        patch[k] = v
      end
      return patch
    end
    fire({ type = "session_start", reason = "startup" })
  end
  return { start = start, fire = fire }
end
return M
