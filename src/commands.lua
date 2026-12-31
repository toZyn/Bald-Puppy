local compact = require("compact")
local M = {}
M.names = {
  "/help",
  "/skills",
  "/search",
  "/ask",
  "/calls",
  "/reload",
  "/trust",
  "/changelog",
  "/bug",
  "/share",
  "/login",
  "/logout",
  "/hotkeys",
  "/export",
  "/copy",
  "/import",
  "/scoped-models",
  "/new",
  "/session",
  "/compact",
  "/tree",
  "/model",
  "/thinking",
  "/name",
  "/fork",
  "/clone",
  "/resume",
  "/settings",
  "/quit",
}
function M.run(line, opts, app, session, reset, prompt, images)
  local cmd, rest = line:match("^(/[%w_-]+)%s*(.*)$")
  local runtime = opts.runtime
  if cmd == "/calls" then
    return require("calls").inspect(app.state.messages, rest)
  end
  if cmd == "/ask" then
    if not opts.ask or not opts.selected.ask_user then
      return "Use an interactive terminal with ask_user enabled."
    end
    if rest:find("|", 1, true) then
      local items = {}
      for part in rest:gmatch("[^|]+") do
        if part:find("%S") then
          items[#items + 1] = part:match("^%s*(.-)%s*$")
        end
      end
      assert(#items >= 2, "Usage: /ask Question | First option | Second option")
      local title = table.remove(items, 1)
      local answer = opts.ask({ question = title, options = items }, {})
      return prompt(title .. "\nMy answer: " .. answer, images)
    end
    return prompt("Ask me a question using ask_user with several distinct options. " .. rest, images)
  end
  if cmd == "/search" then
    if rest == "" then
      return "Usage: /search public search terms"
    end
    if not opts.selected.web_search then
      return "Enable web_search with --tools to search"
    end
    opts.searchSignal = { poll = app.options.poll }
    local ok, result = pcall(require("search"), { query = rest }, opts.searchSignal)
    opts.searchSignal = nil
    if not ok then
      error(result, 0)
    end
    return result
  end
  if cmd == "/skills" then
    local rows = {}
    for _, item in ipairs(opts.resources.skills) do
      if item.name:lower():find(rest:lower(), 1, true) then
        rows[#rows + 1] = "/skill:" .. item.name .. "  " .. item.description
      end
    end
    table.sort(rows)
    return #rows > 0 and table.concat(rows, "\n") or "No matching skills"
  end
  if cmd == "/reload" then
    opts.reload = true
    return "Reloading resources"
  end
  if cmd == "/trust" then
    if rest == "" then
      return opts.resources.cwd
        .. "\n"
        .. (opts.trust and "Trusted" or "Untrusted")
        .. "\n/trust yes  ·  /trust no"
    end
    assert(rest == "yes" or rest == "no", "Usage: /trust yes | no")
    opts.trustOverride = rest == "yes"
    require("resources").trust(opts.trustOverride)
    opts.reload = true
    return "Saved trust decision"
  end
  if cmd == "/changelog" then
    return "Bald Puppy · LuaJIT\nMarkdown and interactive questions\nKeyless web search and skill discovery\nMCP resources, prompts and tools\nCustom providers via models.json\nSession export and import · JSONL v3\nExtension events, labels and model selection\nhttps://github.com/toZyn/Bald-Puppy/commits/main"
  end
  if cmd == "/bug" then
    local title = rest:gsub("[^%w%-_%.~]", function(c)
      return ("%%%02X"):format(c:byte())
    end)
    return "https://github.com/toZyn/Bald-Puppy/issues/new?title=" .. title
  end
  if cmd == "/share" then
    if rest ~= "gist" then
      return "Use /share gist to upload the session as an unlisted GitHub gist. Anyone with the URL can read messages and tool output."
    end
    assert(os.execute("command -v gh >/dev/null 2>&1") == 0, "GitHub CLI required")
    local quote = require("resources").quote
    local file = os.tmpname()
    local path = file .. ".html"
    local ok, result = pcall(function()
      require("export")(session, app.state.messages, path)
      local out = require("bash").run("gh gist create --filename session.html - < " .. quote(path), {}, 60)
      assert(out.exitCode == 0, out.output)
      return out.output
    end)
    os.remove(file)
    os.remove(path)
    assert(ok, result)
    return result
  end
  if cmd == "/import" then
    assert(rest:match("%.jsonl$"), "Usage: /import path.jsonl")
    local file = assert(io.open(rest, "r"))
    local header = require("cjson.safe").decode(file:read("*l") or "")
    file:close()
    assert(
      header and header.type == "session" and header.version == 3 and header.cwd == opts.resources.cwd,
      "Invalid session or different working directory"
    )
    assert(header.id:match("^[%w%-]+$"), "Invalid session ID")
    local target = require("resources").root()
      .. "/sessions/--"
      .. header.cwd:sub(2):gsub("[/:]", "-")
      .. "--"
    assert(os.execute("umask 077; mkdir -p -- " .. require("resources").quote(target)) == 0)
    target = target .. "/import_" .. header.id .. ".jsonl"
    local source = require("session")(rest)
    local ok, err = pcall(require("export"), source, source.history, target)
    source.close()
    assert(ok, err)
    runtime.command({ type = "switch_session", sessionPath = target })
    return target
  end
  if cmd == "/copy" then
    local text = assert(runtime.lastText(), "No assistant response")
    for _, command in ipairs({
      "termux-clipboard-set",
      "wl-copy",
      "xclip -selection clipboard",
      "xsel --clipboard --input",
      "pbcopy",
    }) do
      if os.execute("command -v " .. command:match("^%S+") .. " >/dev/null 2>&1") == 0 then
        local tmp = os.tmpname()
        local f = assert(io.open(tmp, "wb"))
        assert(f:write(text))
        assert(f:close())
        local status = os.execute(command .. " < " .. require("resources").quote(tmp))
        os.remove(tmp)
        assert(status == 0, "Clipboard unavailable")
        return "Copied last response"
      end
    end
    error("No clipboard command available")
  end
  if cmd == "/scoped-models" then
    if rest ~= "" then
      local patterns = {}
      if rest ~= "all" then
        for pat in rest:gmatch("[^,%s]+") do
          patterns[#patterns + 1] = pat
        end
      end
      require("resources").preference("enabledModels", patterns)
      opts.settings.enabledModels = patterns
    end
    return #(opts.settings.enabledModels or {}) > 0 and table.concat(opts.settings.enabledModels, "\n")
      or "All available models"
  end
  if cmd == "/export" then
    return runtime.command({ type = "export_html", outputPath = rest ~= "" and rest or nil }).path
  end
  if line:sub(1, 1) == "!" then
    local exclude = line:sub(1, 2) == "!!"
    return runtime.command({
      type = "bash",
      command = line:sub(exclude and 3 or 2),
      excludeFromContext = exclude,
    }).output
  end
  if cmd == "/login" or cmd == "/logout" then
    if rest == "" then
      return cmd .. " <provider>\n" .. table.concat(require("models").providers(), "\n")
    end
    assert(require("models").known(rest) and rest:match("^[%w_-]+$"), "Unknown provider")
    if cmd == "/login" then
      assert(opts.readKey, "Set the provider environment variable or use the interactive terminal")
      return opts.readKey(rest)
    end
    local auth = require("oauth")
    auth.logout("key." .. rest)
    if auth.exists(rest) then
      auth.logout(rest)
    end
    app.options.streamFn = require("provider").forProvider(opts.provider, opts["base-url"])
    return "Removed saved credentials for " .. rest
  end
  if cmd == "/hotkeys" then
    return "Ctrl+L  Select model\nCtrl+P  Commands\nCtrl+N  Cycle models\nShift+Tab  Thinking level\nCtrl+O  Tool details\nCtrl+T  Thinking text\nEsc  Cancel\nCtrl+D  Exit"
  end
  if cmd == "/help" then
    return table.concat(opts.commands, "  ")
  end
  if cmd == "/new" then
    reset()
    return "New session"
  end
  if cmd == "/session" then
    local stats = runtime.command({ type = "get_session_stats" })
    return ("%s  ·  %d messages  ·  %d tokens"):format(
      session.name or opts.session or "In memory",
      stats.totalMessages,
      stats.tokens.total
    )
  end
  if cmd == "/compact" then
    compact(app, session, rest)
    return "Compacted"
  end
  if cmd == "/tree" then
    if rest == "" then
      local lines = {}
      for _, row in ipairs(session.entries) do
        local parent = type(row.parentId) == "string" and row.parentId or "-"
        lines[#lines + 1] = row.id
          .. " ← "
          .. parent
          .. "  "
          .. (row.message and row.message.role or row.type)
          .. " "
          .. (session.label(row.id) or "")
      end
      return table.concat(lines, "\n")
    end
    local previous = session.leafId
    local decision =
      opts.extensions.fire({ type = "session_before_tree", targetId = rest, oldLeafId = previous })
    if decision and decision.cancel then
      return "Navigation cancelled"
    end
    app.state.messages = session.select(rest)
    opts.extensions.fire({ type = "session_tree", oldLeafId = previous, newLeafId = rest })
    return "Selected " .. rest
  end
  if cmd == "/model" then
    if rest == "" then
      return opts.provider .. "/" .. app.state.model
    end
    local name, id = rest:match("^([^/]+)/(.+)$")
    if not name or not require("models").known(name) then
      name, id = opts.provider, rest
    end
    runtime.command({ type = "set_model", provider = name, modelId = id })
    return name .. "/" .. id
  end
  if cmd == "/thinking" then
    if rest == "" then
      return table.concat(runtime.command({ type = "get_available_thinking_levels" }).levels, ", ")
    end
    runtime.command({ type = "set_thinking_level", level = rest })
    return rest
  end
  if cmd == "/settings" then
    if rest ~= "" then
      local name, value = rest:match("^(%w+)%s+(%w+)$")
      assert(
        (name == "retry" or name == "compaction") and (value == "on" or value == "off"),
        "Use /settings retry|compaction on|off"
      )
      require("resources").preference(name, value == "on")
      runtime.command({ type = "set_auto_" .. name, enabled = value == "on" })
    end
    return ("Auto compaction %s  ·  retries %d  ·  %d tools"):format(
      opts.autoCompact and "on" or "off",
      app.options.maxRetries,
      #app.state.tools
    )
  end
  if cmd == "/name" then
    runtime.command({ type = "set_session_name", name = rest })
    return rest
  end
  if cmd == "/fork" then
    if rest == "" then
      local lines = {}
      for _, entry in ipairs(runtime.command({ type = "get_fork_messages" }).messages) do
        lines[#lines + 1] = entry.entryId .. "  " .. entry.text
      end
      return table.concat(lines, "\n")
    end
    local result = runtime.command({ type = "fork", entryId = rest })
    return result.text
  end
  if cmd == "/clone" then
    runtime.command({ type = "clone" })
    return "Cloned session"
  end
  if cmd == "/resume" then
    if rest == "" then
      local paths = {}
      for _, row in ipairs(runtime.command({ type = "list_sessions" })) do
        paths[#paths + 1] = row.path
      end
      return #paths > 0 and table.concat(paths, "\n") or "No other sessions"
    end
    runtime.command({ type = "switch_session", sessionPath = rest })
    return rest
  end
  if cmd and opts.customCommands and opts.customCommands[cmd] then
    return opts.customCommands[cmd](rest, app)
  end
  return prompt(line, images)
end
return M
