local root = arg[0]:match("^(.*[/])") or "./"
package.path = root .. "?.lua;" .. package.path:gsub("%.[/]%?%.lua;?", "")
package.cpath = package.cpath:gsub("%.[/]%?%.so;?", "")
local clock = require("clock")
local agent = require("agent")
local wire = require("wire")
local provider = require("provider")
local registry = require("tools")
local openSession = require("session")
local models = require("models")
local resources = require("resources")

local help = [[
Bald Puppy
bald-puppy [options] [prompt]
  -p, --print              Run one prompt
  --mode text|json|rpc     Text, JSONL events or RPC on stdin
  --provider NAME          Provider ID from --list-models, ollama or llama.cpp
  --model NAME             Model ID or PI_MODEL
  --list-models [SEARCH]   List chat models from the Pi catalog
  --thinking LEVEL         Select reasoning effort
  --no-retry               Disable transport retries
  --no-auto-compact        Disable automatic context summaries
  --login kimi-coding      Authorize this computer via device code
  --logout kimi-coding     Remove the saved device grant
  --base-url URL           Local or HTTPS API base
  --tools LIST             Comma-separated read,bash,edit,write,ls,find,grep,web_search,ask_user,load_skill,tool_search,codemode
  --no-tools               Disable tools
  --session FILE           Create or resume a JSONL session
  -c, --continue           Resume latest session for this directory
  --no-session             Use memory only
  --system-prompt TEXT     Set the initial instructions
  --append-system-prompt TEXT
  --trust-project          Load local .pi settings, prompts, skills and AGENTS.md
  --no-context-files       Ignore project and user context files
  --skill FILE             Add a Lua agent skill from SKILL.md
  --prompt-template FILE   Add a Markdown prompt
  --no-skills              Disable skill discovery
  --no-prompt-templates    Disable prompt discovery
  --no-extensions          Disable automatic Lua extension discovery
  -e, --extension FILE     Load a trusted Lua extension
  --max-turns N            Limit model requests per prompt
  -h, --help               Show this help
Enabled tools run with your account permissions, without confirmation.
]]
local defaults = {
  provider = os.getenv("PI_PROVIDER") or "ollama",
  model = os.getenv("PI_MODEL"),
  tools = "read,bash,edit,write,web_search",
  mode = "text",
  autoCompact = true,
}
local flags = {
  provider = true,
  model = true,
  tools = true,
  session = true,
  mode = true,
  thinking = true,
  ["base-url"] = true,
  ["system-prompt"] = true,
  ["append-system-prompt"] = true,
  ["max-turns"] = true,
}
local function main(previous)
  local opts = {}
  for k, v in pairs(defaults) do
    opts[k] = v
  end
  models.configure()
  local i, words, plugins = 1, {}, {}
  local images = {}
  opts.skillPaths, opts.promptPaths = {}, {}
  local explicit = {}
  opts.flagValues, opts.flags = {}, {}

  while i <= #arg do
    local a = arg[i]
    local key = a:match("^%-%-(.+)$")
    if a == "-h" or a == "--help" then
      print(help)
      return
    end
    if a == "--login" or a == "--logout" then
      local name = assert(arg[i + 1], "Expected provider name")
      if a == "--logout" then
        require("oauth").logout(name)
        print("Logged out")
      else
        require("oauth").login(name, function(url, code)
          io.stderr:write("Open ", url, " and enter ", code, " to authorize this computer.\n")
        end)
        print("Login complete")
      end
      return
    end
    if a == "--list-models" then
      local query = arg[i + 1]
      if query and query:sub(1, 1) == "-" then
        query = nil
      end
      print("provider\tmodel\tcontext\tmax-out\tthinking")
      for _, m in ipairs(models.list(query)) do
        print(m.provider, m.id, m.contextWindow, m.maxTokens, m.reasoning)
      end
      return
    elseif a == "--trust-project" then
      opts.trust = true
    elseif a == "--no-context-files" then
      opts.noContext = true
    elseif a == "--no-extensions" then
      opts.noExtensions = true
    elseif a == "--no-skills" then
      opts.noSkills = true
    elseif a == "--no-prompt-templates" then
      opts.noPrompts = true
    elseif a == "--prompt-template" or a == "--skill" then
      i = i + 1
      local paths = a == "--skill" and opts.skillPaths or opts.promptPaths
      paths[#paths + 1] = assert(arg[i], "Missing resource path")
    elseif a == "--no-retry" then
      opts.noRetry = true
    elseif a == "--no-auto-compact" then
      opts.autoCompact = false
    elseif a == "-p" or a == "--print" then
      opts.print = true
    elseif a == "--no-tools" then
      opts.tools = ""
      explicit.tools = true
    elseif a == "--no-session" then
      opts.session = false
    elseif a == "-c" or a == "--continue" then
      opts.resume = true
    elseif a == "-e" or a == "--extension" then
      i = i + 1
      plugins[#plugins + 1] = assert(arg[i], "Missing extension")
    elseif flags[key] then
      i = i + 1
      opts[key] = assert(arg[i], "Missing value for " .. a)
      explicit[key] = true
    elseif a == "--" then
      for j = i + 1, #arg do
        words[#words + 1] = arg[j]
      end
      break
    elseif a:sub(1, 1) == "@" and #a > 1 then
      local attachment = require("files").attachment(a:sub(2))
      if attachment.type == "image" then
        images[#images + 1] = attachment
      else
        words[#words + 1] = attachment.text
      end
    elseif key then
      local name, value = key:match("^([^=]+)=(.*)$")
      if not name then
        name = key
        if arg[i + 1] and arg[i + 1]:sub(1, 1) ~= "-" then
          i = i + 1
          value = arg[i]
        else
          value = true
        end
      end
      opts.flagValues[name] = value
    elseif a:sub(1, 1) == "-" then
      error("Unknown option " .. a)
    else
      words[#words + 1] = a
    end
    i = i + 1
  end
  if previous then
    words, images = {}, {}
  end
  if previous and previous.trustOverride ~= nil then
    opts.trust = previous.trustOverride
  else
    opts.trust = opts.trust or resources.trust()
  end
  local settings = resources.settings(opts.trust)
  settings.enabledModels = resources.preference("enabledModels") or settings.enabledModels
  if not explicit.provider and not os.getenv("PI_PROVIDER") then
    opts.provider = settings.defaultProvider or opts.provider
  end
  opts.model = opts.model or settings.defaultModel
  opts.thinking = opts.thinking or settings.defaultThinkingLevel
  opts.settings = settings
  local retry = settings.retry or {}
  local enabled = resources.preference("retry")
  if enabled ~= nil then
    retry.enabled = enabled
  end
  local compactPref = resources.preference("compaction")
  if compactPref ~= nil then
    settings.compaction = settings.compaction or {}
    settings.compaction.enabled = compactPref
  end
  if not explicit.tools and type(settings.defaultTools) == "table" then
    opts.tools = table.concat(settings.defaultTools, ",")
  end
  if settings.compaction and settings.compaction.enabled == false then
    opts.autoCompact = false
  end
  if retry.enabled == false then
    opts.noRetry = true
  end
  local interactive = not opts.print and opts.mode == "text"
  local fixed = explicit.provider or os.getenv("PI_PROVIDER") or settings.defaultProvider or opts["base-url"]
  if opts.model then
    local name, id = opts.model:match("^([^/]+)/(.+)$")
    if name and (not fixed or name == opts.provider) and models.known(name) then
      opts.provider, opts.model = name, id
    end
  elseif not fixed or (opts.provider ~= "ollama" and opts.provider ~= "llama.cpp") then
    local m = models.default(fixed and opts.provider or nil)
    if m then
      opts.provider, opts.model = m.provider, m.id
    end
  end
  if
    not opts.model
    and (interactive or not fixed or (opts.provider ~= "ollama" and opts.provider ~= "llama.cpp"))
  then
    opts.pendingModel = true
    opts.model = "Select model"
  elseif not opts.model and (opts.provider == "ollama" or opts.provider == "llama.cpp") then
    opts.localModels = require("local_models").list(opts.provider, opts["base-url"])
    opts.model = opts.localModels[1] and opts.localModels[1].id
  end
  assert(opts.model and opts.model ~= "", "Select a model with --model provider/id")
  assert(opts.mode == "text" or opts.mode == "json" or opts.mode == "rpc", "Invalid output mode")
  local max = tonumber(opts["max-turns"] or math.huge)
  assert(max and max >= 1 and (max == math.huge or max % 1 == 0), "Invalid turn limit")
  local res = resources.load(opts)
  local function contextual(name, description, properties, required, fn)
    registry[name] = {
      name = name,
      description = description,
      executionMode = "sequential",
      parameters = {
        type = "object",
        properties = properties,
        required = required,
        additionalProperties = false,
      },
      execute = function(_, a, signal)
        return { content = { { type = "text", text = fn(a, signal) } } }
      end,
    }
    if not explicit.tools and not settings.defaultTools then
      opts.tools = opts.tools .. "," .. name
    end
  end
  if interactive and require("terminal").available() then
    contextual(
      "ask_user",
      "Ask a question when you need a decision. Offer concise choices. The user can always type a custom answer.",
      {
        question = { type = "string", minLength = 1 },
        options = { type = "array", items = { type = "string", minLength = 1 }, maxItems = 12 },
      },
      { "question" },
      function(a, signal)
        opts.asked = true
        return assert(opts.ask, "No interactive terminal")(a, signal)
      end
    )
  else
    registry.ask_user = nil
  end
  if #res.skills > 0 then
    contextual(
      "load_skill",
      "Load instructions for a named skill from the skills catalog before using it.",
      { name = { type = "string" } },
      { "name" },
      function(a)
        local item = assert(res.commands["/skill:" .. a.name], "Unknown skill")
        return "Source: " .. item.path .. "\n" .. item.body
      end
    )
  else
    registry.load_skill = nil
  end
  local tools, seen = {}, {}
  for name in opts.tools:gmatch("[^,]+") do
    assert(not seen[name], "Duplicate tool " .. name)
    seen[name] = true
    if registry[name] then
      tools[#tools + 1] = registry[name]
    end
  end
  opts.selected = seen
  opts.explicitTools = explicit.tools
  if not explicit.tools and settings.codemode and settings.codemode.mode == "on" then
    seen.codemode = true
  end

  local stream = provider.forProvider(opts.provider, opts["base-url"])
  local session = previous or openSession(opts.session, opts.resume)
  opts.session = session.path or nil
  if previous and session.history[1] and session.history[1].role == "system" then
    session.history[1].content = resources.system(opts, tools, res)
  end
  local history = session.history
  if #history == 0 then
    history[1] = {
      role = "system",
      timestamp = clock(),
      content = resources.system(opts, tools, res),
    }
    session.save(history[1])
  end
  local ffi = require("ffi")
  local turns = 0
  local app
  app = agent.new({
    model = opts.model,
    streamFn = stream,
    maxRetries = opts.noRetry and 0 or retry.maxRetries or 3,
    baseDelayMs = retry.baseDelayMs,
    maxRetryDelayMs = retry.provider and retry.provider.maxRetryDelayMs,
    steeringMode = settings.steeringMode,
    followUpMode = settings.followUpMode,
    onRetry = function(attempt, delay, reason)
      opts.retrying = true
      if opts.mode == "text" then
        io.stderr:write(("Retry %d in %.1f s: %s\n"):format(attempt, delay / 1000, reason))
      else
        io.write(
          wire.encode({
            type = "auto_retry_start",
            attempt = attempt,
            maxAttempts = retry.maxRetries or 3,
            delayMs = delay,
            errorMessage = reason,
          }),
          "\n"
        )
        io.flush()
      end
    end,
    initialState = { messages = history, tools = tools },
    idle = function()
      ffi.C.usleep(2000)
    end,
    prepareRequest = function(request, signal)
      turns = turns + 1
      assert(turns <= max, "Turn limit reached")
      if turns > 1 and opts.autoCompact and not signal.aborted then
        local usage = app:getContextUsage()
        if usage and usage.contextWindow then
          local window = usage.contextWindow
          local extra = 0
          for i = #request.context.messages, 1, -1 do
            local m = request.context.messages[i]
            if m.role == "assistant" then
              break
            end
            extra = extra + #wire.encode(m)
          end
          if usage.tokens + extra / 3 >= window - math.min(16384, math.floor(window / 4)) then
            local result = require("compact")(app, session, nil, true)
            if result then
              request.context.messages = {}
              for i, m in ipairs(app.state.messages) do
                request.context.messages[i] = m
              end
              opts.extensions.fire({
                type = "session_compact",
                compactionEntry = session.entries[#session.entries],
              })
            end
          end
        end
      end
    end,
  })
  local function replace(nextSession)
    if #nextSession.history == 0 then
      nextSession.history[1] = history[1]
      nextSession.save(history[1])
    end
    local oldPath = session.path
    session.close()
    session = nextSession
    opts.session = session.path or nil
    history = session.history
    app:reset()
    app.state.messages = {}
    for i, m in ipairs(history) do
      app.state.messages[i] = m
    end
    local saved = session.lastModel()
    if saved and models.known(saved.provider) and not opts["base-url"] then
      opts.runtime.command({
        type = "set_model",
        provider = saved.provider,
        modelId = saved.modelId,
        restore = true,
      })
    end
    opts.extensions.fire({ type = "session_start", reason = "switch", previousSessionFile = oldPath })
  end
  local runtime = require("runtime").attach(app, opts, function()
    return session
  end, replace)
  opts.runtime = runtime

  local commands = require("commands")
  opts.commands, opts.customCommands, opts.descriptions, opts.resources =
    { unpack(commands.names) }, {}, {}, res
  for key in pairs(res.commands) do
    opts.commands[#opts.commands + 1] = key
  end
  local extensions = require("extensions").attach(app, opts, function()
    return session
  end)
  opts.extensions = extensions
  for _, path in ipairs(plugins) do
    table.insert(res.extensions, path)
  end
  local loaded = {}
  for _, path in ipairs(res.extensions) do
    if not loaded[path] then
      loaded[path] = true
      local init = assert(loadfile(path))()
      assert(type(init) == "function", "Expected extension initializer")
      init(app)
    end
  end
  for flag in pairs(opts.flagValues) do
    assert(opts.flags[flag], "Unknown option --" .. flag)
  end
  extensions.start()
  if opts.pendingModel then
    local chosen = models.default(fixed and opts.provider or nil)
    if chosen then
      runtime.command({ type = "set_model", provider = chosen.provider, modelId = chosen.id, restore = true })
    end
  end
  if not fixed and opts.model then
    local name, id = opts.model:match("^([^/]+)/(.+)$")
    if name and models.known(name) then
      runtime.command({ type = "set_model", provider = name, modelId = id, restore = true })
    end
  end
  if not opts.pendingModel then
    models.resolve(opts.provider, opts.model, opts["base-url"])
  end
  local available = {}
  for _, tool in ipairs(app:getAllTools()) do
    available[tool.name] = true
  end
  for name in pairs(seen) do
    assert(available[name], "Unknown tool " .. name)
  end
  app:subscribe(function(e)
    if e.type == "message_end" then
      session.save(e.message)
    end
    if opts.paint then
      opts.paint(e)
      return
    end
    if opts.mode ~= "text" then
      io.write(wire.event(e), "\n")
    elseif e.type == "message_update" and e.assistantMessageEvent.type == "text_delta" then
      io.write((e.assistantMessageEvent.delta:gsub("[%z\1-\8\11-\31\127]", "")))
    elseif e.type == "tool_execution_start" then
      io.stderr:write("[", e.toolName:gsub("%c", ""), "]\n")
    end
    io.flush()
  end)
  if
    not explicit.model
    and not explicit.provider
    and not opts["base-url"]
    and not os.getenv("PI_MODEL")
    and not os.getenv("PI_PROVIDER")
  then
    local saved = session.lastModel()
    if saved and models.known(saved.provider) then
      runtime.command({
        type = "set_model",
        provider = saved.provider,
        modelId = saved.modelId,
        restore = true,
      })
    end
  end
  if opts.thinking then
    runtime.command({ type = "set_thinking_level", level = opts.thinking })
  end
  local function prompt(input, images, answered)
    turns = 0
    local command, args = input:match("^(/[%w_%-]+)%s*(.*)$")
    if opts.customCommands[command] then
      local result = opts.customCommands[command](args, app)
      if result and opts.mode == "text" and not opts.paint then
        print(result)
      end
      return result
    end
    local change = extensions.fire({
      type = "input",
      text = input,
      images = images,
      source = opts.mode == "rpc" and "rpc" or "interactive",
    })
    if change and change.action == "handled" then
      if change.message and opts.mode == "text" and not opts.paint then
        print(change.message)
      end
      return change.message
    end
    if change and change.action == "transform" then
      input = change.text
      images = change.images or images
    end
    if opts.pendingModel then
      if fixed and (opts.provider == "ollama" or opts.provider == "llama.cpp") then
        local ok, list = pcall(require("local_models").list, opts.provider, opts["base-url"])
        if ok and list[1] then
          opts.localModels = list
          runtime.command({ type = "set_model", provider = opts.provider, modelId = list[1].id })
        end
      end
      if opts.pendingModel then
        error("No model selected. Use /login or /model provider/id.", 0)
      end
    end
    input = resources.transform(input, res)
    local first = app.state.messages[1]
    local before = extensions.fire({
      type = "before_agent_start",
      prompt = input,
      images = images,
      systemPrompt = first and first.content or "",
    })
    local transform = app.options.transformContext
    local ok, err = pcall(function()
      app.options.transformContext = function(messages, signal)
        if before and before.systemPrompt and messages[1] and messages[1].role == "system" then
          local replacement = {}
          for k, v in pairs(messages[1]) do
            replacement[k] = v
          end
          replacement.content = before.systemPrompt
          messages[1] = replacement
        end
        -- Only change the provider request. Preserve the cancelled turn on disk
        -- and keep any completed tool calls and their results in context.
        local previous, total = 0, #messages
        for i, m in ipairs(messages) do
          if m.role == "assistant" and m.stopReason == "aborted" then
            if previous > 0 and messages[previous].role == "user" then
              messages[previous] = nil
              previous = previous - 1
            else
              previous = previous + 1
              messages[previous] = {
                role = "assistant",
                timestamp = m.timestamp,
                stopReason = "stop",
                content = { { type = "text", text = "[Request cancelled after tool activity.]" } },
              }
            end
          else
            previous = previous + 1
            messages[previous] = m
          end
        end
        for i = total, previous + 1, -1 do
          messages[i] = nil
        end
        if transform then
          messages = transform(messages, signal)
        end
        local result = extensions.fire({ type = "context", messages = messages })
        return result and result.messages or messages
      end
      if opts.autoCompact then
        local window = runtime.model().contextWindow
        if window then
          local estimate = math.ceil(#input / 3)
          local users = 0
          for _, m in ipairs(app.state.messages) do
            if m.role == "user" then
              users = users + 1
            end
            if m.usage and (m.usage.totalTokens or 0) > 0 then
              estimate = m.usage.totalTokens + math.ceil(#input / 3)
            else
              estimate = estimate + math.ceil(#wire.encode(m) / 3)
            end
          end
          if users >= 2 and estimate >= window - math.min(16384, math.floor(window / 4)) then
            require("compact")(app, session)
          end
        end
      end
      opts.asked = false
      app:prompt(input, images, answered)
    end)
    app.options.transformContext = transform
    opts.retrying = false
    extensions.fire({ type = "agent_settled" })
    if not ok then
      error(err, 0)
    end
    if opts.mode == "text" and not opts.paint then
      print()
    end
    if app.state.errorMessage then
      error(app.state.errorMessage, 0)
    end
    local last = app.state.messages[#app.state.messages]
    -- Only an explicit request may turn plain prose into a picker. Otherwise
    -- a list followed by Enter could send model-generated text as user input.
    local request = input:lower():gsub("ú", "u")
    local wantsQuestion = request:match("^%s*ask me%f[%W]") or request:match("^%s*preguntame%f[%W]")
    if
      wantsQuestion
      and opts.ask
      and opts.selected.ask_user
      and not answered
      and not opts.asked
      and last
      and last.role == "assistant"
      and last.stopReason == "stop"
    then
      local text = {}
      for _, b in ipairs(last.content or {}) do
        if b.type == "text" then
          text[#text + 1] = b.text
        end
      end
      local visible = require("markdown").visible(table.concat(text, " "))
      local question = visible:match("([^\n]+%?)%s*$")
      local choices = {}
      for line in visible:gmatch("[^\n]+") do
        local option = line:match("^%s*%d+[.)]%s+(.+)")
          or line:match("^%s*[-*]+%s+(.+)")
          or line:match("^%s*•%s+(.+)")
        if option and #choices < 8 then
          choices[#choices + 1] = option
        end
        if not option and not question then
          question = line:match("([^\n]+%?)%s*$")
        end
      end
      if question and not visible:find("```", 1, true) then
        local reply = opts.ask({ question = question, options = choices }, {})
        return prompt(reply, nil, true)
      end
    end
  end
  opts.prompt = prompt
  local function reset()
    if opts.session then
      replace(openSession())
    else
      replace(openSession(false))
    end
  end
  if opts.mode == "rpc" then
    require("rpc")(app, opts, prompt, reset, function()
      return session
    end)
    extensions.fire({ type = "session_shutdown" })
    if session then
      session.close()
    end
    return
  end
  local function run(line, attachments)
    return commands.run(line, opts, app, session, reset, prompt, attachments)
  end
  local initial = table.concat(words, " ")
  if interactive and require("terminal").available() then
    require("terminal").run(app, opts, run, initial, images)
  elseif interactive then
    if initial ~= "" or #images > 0 then
      prompt(initial, images)
    end
    while not opts.reload and not opts.shutdown do
      io.write("> ")
      io.flush()
      local line = io.read()
      if not line or line == "/quit" or line == "/exit" then
        break
      end
      if line ~= "" then
        local ok, result = pcall(run, line)
        if not ok then
          io.stderr:write(tostring(result), "\n")
        elseif result then
          print(result)
        end
      end
    end
  else
    if initial == "" and #images == 0 then
      initial = io.read("*a")
    end
    assert(initial and (#initial > 0 or #images > 0), "Expected prompt")
    prompt(initial, images)
  end
  extensions.fire({ type = "session_shutdown", reason = opts.reload and "reload" or "quit" })
  if opts.reload then
    session.history = app.state.messages
    if opts.trustOverride ~= nil then
      session.trustOverride = opts.trustOverride
    end
    return session
  end
  if session then
    session.close()
  end
end
local ok, err = pcall(function()
  local previous
  repeat
    previous = main(previous)
  until not previous
end)
if not ok then
  io.stderr:write(tostring(err), "\n")
  os.exit(1)
end
