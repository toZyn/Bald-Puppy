local compact = require("compact")
local M = {}
M.names = {
  "/help",
  "/login",
  "/logout",
  "/hotkeys",
  "/export",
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
    return "Ctrl+L  Select model\nCtrl+P  Cycle models\nShift+Tab  Thinking level\nCtrl+O  Tool details\nCtrl+T  Thinking text\nEsc  Cancel\nCtrl+D  Exit"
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
      end
      return table.concat(lines, "\n")
    end
    app.state.messages = session.select(rest)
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
    runtime.command({ type = "switch_session", sessionPath = rest })
    return rest
  end
  if cmd and opts.customCommands and opts.customCommands[cmd] then
    return opts.customCommands[cmd](rest, app)
  end
  return prompt(line, images)
end
return M
