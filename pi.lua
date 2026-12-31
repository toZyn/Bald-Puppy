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

local help = [[
pi [options] [prompt]
  -p, --print              Run one prompt
  --mode text|json|rpc     Text, JSONL events or RPC on stdin
  --provider NAME          ollama, openai, openai-responses, anthropic
  --model NAME             Model ID or PI_MODEL
  --list-models [SEARCH]   List chat models from the Pi catalog
  --thinking LEVEL         Select reasoning effort
  --no-retry               Disable transport retries
  --no-auto-compact        Disable automatic context summaries
  --base-url URL           Local or HTTPS API base
  --tools LIST             Comma-separated read,bash,edit,write,ls,find,grep
  --no-tools               Disable tools
  --session FILE           Create or resume a JSONL session
  -c, --continue           Resume latest session for this directory
  --no-session             Use memory only
  --system-prompt TEXT     Set the initial instructions
  -e, --extension FILE     Load a trusted Lua extension
  --max-turns N            Limit model requests per prompt
  -h, --help               Show this help
Enabled tools run with your account permissions, without confirmation.
]]
local opts = {
  provider = os.getenv("PI_PROVIDER") or "ollama",
  model = os.getenv("PI_MODEL"),
  tools = "read,bash,edit,write",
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
  ["max-turns"] = true,
}
local function main()
  local i, words, plugins = 1, {}, {}
  local images = {}
  while i <= #arg do
    local a = arg[i]
    local key = a:match("^%-%-(.+)$")
    if a == "-h" or a == "--help" then
      print(help)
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
    elseif a == "--no-retry" then
      opts.noRetry = true
    elseif a == "--no-auto-compact" then
      opts.autoCompact = false
    elseif a == "-p" or a == "--print" then
      opts.print = true
    elseif a == "--no-tools" then
      opts.tools = ""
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
    elseif a:sub(1, 1) == "-" then
      error("Unknown option " .. a)
    else
      words[#words + 1] = a
    end
    i = i + 1
  end
  assert(opts.model and opts.model ~= "", "Set PI_MODEL or --model")
  assert(opts.mode == "text" or opts.mode == "json" or opts.mode == "rpc", "Invalid output mode")
  local max = tonumber(opts["max-turns"] or math.huge)
  assert(max and max >= 1 and (max == math.huge or max % 1 == 0), "Invalid turn limit")
  local tools, seen = {}, {}
  for name in opts.tools:gmatch("[^,]+") do
    assert(not seen[name], "Duplicate tool " .. name)
    seen[name] = true
    tools[#tools + 1] = assert(registry[name], "Unknown tool " .. name)
  end
  models.resolve(opts.provider, opts.model, opts["base-url"])
  local stream = provider.forProvider(opts.provider, opts["base-url"])
  local session = openSession(opts.session, opts.resume)
  opts.session = session.path or nil
  local history = session.history
  if #history == 0 then
    history[1] = {
      role = "system",
      timestamp = clock(),
      content = opts["system-prompt"]
        or "You are a coding assistant. Use available tools to inspect files before modifying them. Verify changes and report results concisely.",
    }
    session.save(history[1])
  end
  local ffi = require("ffi")
  local turns = 0
  local app = agent.new({
    model = opts.model,
    streamFn = stream,
    maxRetries = opts.noRetry and 0 or 3,
    onRetry = function(attempt, delay, reason)
      opts.retrying = true
      if opts.mode == "text" then
        io.stderr:write(("Retry %d in %.1f s: %s\n"):format(attempt, delay / 1000, reason))
      else
        io.write(
          wire.encode({
            type = "auto_retry_start",
            attempt = attempt,
            maxAttempts = 3,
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
    prepareRequest = function()
      turns = turns + 1
      assert(turns <= max, "Turn limit reached")
    end,
  })
  local function replace(nextSession)
    if #nextSession.history == 0 then
      nextSession.history[1] = history[1]
      nextSession.save(history[1])
    end
    session.close()
    session = nextSession
    opts.session = session.path or nil
    history = session.history
    app:reset()
    app.state.messages = {}
    for i, m in ipairs(history) do
      app.state.messages[i] = m
    end
  end
  local runtime = require("runtime").attach(app, opts, function()
    return session
  end, replace)
  opts.runtime = runtime
  if opts.thinking then
    runtime.command({ type = "set_thinking_level", level = opts.thinking })
  end
  local commands = require("commands")
  opts.commands, opts.customCommands = commands.names, {}
  function app:registerCommand(name, handler)
    assert(name:match("^[%w_-]+$") and type(handler) == "function", "Invalid command")
    opts.customCommands["/" .. name] = handler
    table.insert(opts.commands, "/" .. name)
  end
  for _, path in ipairs(plugins) do
    local init = assert(loadfile(path))()
    assert(type(init) == "function", "Expected extension initializer")
    init(app)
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
  local function prompt(input, images)
    turns = 0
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
    app:prompt(input, images)
    opts.retrying = false
    if opts.mode == "text" and not opts.paint then
      print()
    end
    if app.state.errorMessage then
      error(app.state.errorMessage, 0)
    end
  end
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
    if session then
      session.close()
    end
    return
  end
  local function run(line, attachments)
    return commands.run(line, opts, app, session, reset, prompt, attachments)
  end
  local interactive = not opts.print and opts.mode == "text"
  local initial = table.concat(words, " ")
  if interactive and require("terminal").available() then
    require("terminal").run(app, opts, run, initial, images)
  elseif interactive then
    if initial ~= "" or #images > 0 then
      prompt(initial, images)
    end
    while true do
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
  if session then
    session.close()
  end
end
local ok, err = pcall(main)
if not ok then
  io.stderr:write(tostring(err), "\n")
  os.exit(1)
end
