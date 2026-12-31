local root = arg[0]:match("^(.*[/])") or "./"
package.path = root .. "?.lua;" .. package.path:gsub("%.[/]%?%.lua;?", "")
package.cpath = package.cpath:gsub("%.[/]%?%.so;?", "")
local clock = require("clock")
local agent = require("agent")
local wire = require("wire")
local provider = require("provider")
local registry = require("tools")
local openSession = require("session")

local help = [[
pi [options] [prompt]
  -p, --print              Run one prompt
  --mode text|json|rpc     Text, JSONL events or RPC on stdin
  --provider NAME          ollama, openai, openai-responses, anthropic
  --model NAME             Model ID or PI_MODEL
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
}
local flags = {
  provider = true,
  model = true,
  tools = true,
  session = true,
  mode = true,
  ["base-url"] = true,
  ["system-prompt"] = true,
  ["max-turns"] = true,
}
local function main()
  local i, words, plugins = 1, {}, {}
  while i <= #arg do
    local a = arg[i]
    local key = a:match("^%-%-(.+)$")
    if a == "-h" or a == "--help" then
      print(help)
      return
    end
    if a == "-p" or a == "--print" then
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
  local key
  if opts.provider ~= "ollama" then
    key = os.getenv("PI_API_KEY")
    if not opts["base-url"] then
      key = key or os.getenv(opts.provider == "anthropic" and "ANTHROPIC_API_KEY" or "OPENAI_API_KEY")
    end
  end
  local stream = provider.new(opts.provider, opts["base-url"], key)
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
    initialState = { messages = history, tools = tools },
    idle = function()
      ffi.C.usleep(2000)
    end,
    prepareRequest = function()
      turns = turns + 1
      assert(turns <= max, "Turn limit reached")
    end,
  })
  for _, path in ipairs(plugins) do
    local init = assert(loadfile(path))()
    assert(type(init) == "function", "Expected extension initializer")
    init(app)
  end
  app:subscribe(function(e)
    if e.type == "message_end" then
      session.save(e.message)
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
  local function prompt(input)
    turns = 0
    app:prompt(input)
    if opts.mode == "text" then
      print()
    end
    if app.state.errorMessage then
      error(app.state.errorMessage, 0)
    end
  end
  local function reset()
    session.close()
    if opts.session then
      session = openSession()
    else
      session = openSession(false)
    end
    opts.session = session.path or nil
    session.save(history[1])
    app:reset()
    app.state.messages = { history[1] }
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
  local interactive = not opts.print and opts.mode == "text"
  if #words > 0 then
    prompt(table.concat(words, " "))
  elseif not interactive then
    local input = io.read("*a")
    assert(input and #input > 0, "Expected prompt")
    prompt(input)
  end
  if interactive then
    local read = require("terminal")
    while true do
      local line = read(app.state.model)
      if not line or line == "/quit" or line == "/exit" then
        break
      end
      if line == "/new" then
        reset()
      elseif line == "/session" then
        print(opts.session or "In memory")
      elseif line == "/compact" then
        local ok, result = pcall(require("compact"), app, session)
        print(ok and "Compacted" or result)
      elseif line == "/tree" then
        for _, row in ipairs(session.entries) do
          print(
            row.id,
            type(row.parentId) == "string" and row.parentId or "-",
            row.message and row.message.role or row.type
          )
        end
      elseif line:match("^/tree%s+") then
        local ok, result = pcall(session.select, line:match("^/tree%s+(.+)"))
        if ok then
          app.state.messages = result
        else
          print(result)
        end
      elseif line:match("^/model%s+%S") then
        app.state.model = line:match("^/model%s+(.+)")
      elseif line == "/help" then
        print("/new /session /model NAME /compact /tree [ID] /quit")
      elseif line ~= "" then
        local ok, err = pcall(prompt, line)
        if not ok then
          io.stderr:write(tostring(err), "\n")
        end
      end
    end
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
