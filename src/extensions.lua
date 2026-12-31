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
  end
  local function fire(event)
    local result
    for _, fn in ipairs(handlers[event.type] or {}) do
      local change = fn(event, app)
      if change then
        if change.block or change.action == "handled" then
          return change
        end
        result = change
      end
    end
    return result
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
      return self:prompt(m)
    end
    if options and options.deliverAs == "followUp" then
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
        t.exposure ~= "model-only" and (
          enabled[t.name]
          or t.exposure == "codemode"
          or t.exposure == "deferred"
        )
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
      require("mcp").connect(self, name, cfg)
      servers[name] = true
    end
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
    for name, cfg in pairs(opts.resources.servers or {}) do
      app:registerMcpServer(name, cfg)
    end
    if not opts.customCommands["/mcp"] then
      app:registerCommand("mcp", function()
        local names = {}
        for name in pairs(servers) do
          names[#names + 1] = name
        end
        table.sort(names)
        return #names == 0 and "No MCP servers" or table.concat(names, ", ")
      end)
    end
  end
  app:subscribe(function(e)
    fire(e)
  end)
  local function start()
    install()
    local before, after = app.options.beforeToolCall, app.options.afterToolCall
    app.options.beforeToolCall = function(ctx, signal)
      local decision = before and before(ctx, signal)
      if decision and decision.block then
        return decision
      end
      return fire({ type = "tool_call", toolName = ctx.toolCall.name, toolCallId = ctx.toolCall.id, input = ctx.args })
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
