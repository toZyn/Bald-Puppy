local models = require("models")
local provider = require("provider")
local json = require("cjson.safe")
local M = {}
local function messageText(m)
  if type(m.content) == "string" then
    return m.content
  end
  local parts = {}
  for _, b in ipairs(m.content) do
    if b.type == "text" then
      parts[#parts + 1] = b.text
    end
  end
  return table.concat(parts, "\n")
end
function M.stats(session, messages)
  local result = {
    sessionFile = session.path or nil,
    sessionId = session.id,
    userMessages = 0,
    assistantMessages = 0,
    toolCalls = 0,
    toolResults = 0,
    totalMessages = #messages,
    cost = 0,
    tokens = { input = 0, output = 0, cacheRead = 0, cacheWrite = 0, total = 0 },
  }
  for _, m in ipairs(messages) do
    if m.role == "user" then
      result.userMessages = result.userMessages + 1
    elseif m.role == "toolResult" then
      result.toolResults = result.toolResults + 1
    elseif m.role == "assistant" then
      result.assistantMessages = result.assistantMessages + 1
      for _, b in ipairs(m.content) do
        if b.type == "toolCall" then
          result.toolCalls = result.toolCalls + 1
        end
      end
      local u = m.usage or {}
      for _, k in ipairs({ "input", "output", "cacheRead", "cacheWrite" }) do
        result.tokens[k] = result.tokens[k] + (u[k] or 0)
        result.tokens.total = result.tokens.total + (u[k] or 0)
      end
      result.cost = result.cost + (u.cost and u.cost.total or 0)
    end
  end
  for _, row in ipairs(session.entries or {}) do
    if row.type == "usage" then
      for _, field in ipairs({ "input", "output", "cacheRead", "cacheWrite" }) do
        local n = row.usage[field] or 0
        result.tokens[field] = result.tokens[field] + n
        result.tokens.total = result.tokens.total + n
      end
      result.cost = result.cost + (row.usage.cost and row.usage.cost.total or 0)
    end
  end
  return result
end
function M.attach(app, opts, getSession, replace)
  local s = app.state
  local function current()
    for _, m in ipairs(opts.localModels or {}) do
      if m.id == s.model and m.provider == opts.provider then
        return m
      end
    end
    return models.get(opts.provider, s.model) or { id = s.model, provider = opts.provider }
  end
  local function levels()
    local m = current()
    if m.thinkingLevels then
      return m.thinkingLevels
    end
    if m.reasoning == false then
      return { "off" }
    end
    local map = m.thinkingLevelMap
    local out = {}
    for _, k in ipairs({ "off", "minimal", "low", "medium", "high", "xhigh", "max" }) do
      if map and map[k] ~= nil and map[k] ~= json.null or not map and k ~= "xhigh" and k ~= "max" then
        out[#out + 1] = k
      end
    end
    if #out == 0 then
      return { "off" }
    end
    return out
  end
  local function setThinking(level)
    for _, v in ipairs(levels()) do
      if v == level then
        if level ~= s.thinkingLevel then
          getSession().record({ type = "thinking_level_change", thinkingLevel = level })
          s.thinkingLevel = level
        end
        return
      end
    end
    error("Unsupported thinking level: " .. tostring(level))
  end
  local function setModel(name, id, restore)
    assert(not opts["base-url"] or name == opts.provider, "Custom URL is bound to one provider")
    models.resolve(name, id, opts["base-url"])
    local stream = provider.forProvider(name, opts["base-url"])
    if not restore then
      getSession().record({ type = "model_change", modelId = id, provider = name })
    end
    local previous = not opts.pendingModel and current() or nil
    s.model, opts.provider, app.options.streamFn = id, name, stream
    opts.model, opts.pendingModel = id, nil
    local first = s.messages[1]
    if first and first.role == "system" and type(first.content) == "string" then
      first.content = first.content:gsub("<model>.-</model>", function()
        return "<model>\nYou are powered by the model " .. id .. " (provider: " .. name .. ").\n</model>"
      end, 1)
    end
    local model = current()
    app.model = model
    if opts.extensions then
      opts.extensions.fire({
        type = "model_select",
        model = model,
        previousModel = previous,
        source = restore and "restore" or "set",
      })
    end
    return model
  end
  local function available()
    local list = opts["base-url"] and {} or models.list(nil, true)
    for _, m in ipairs(opts.localModels or {}) do
      list[#list + 1] = m
    end
    for _, m in ipairs(list) do
      if m.id == s.model and m.provider == opts.provider then
        return list
      end
    end
    if not opts.pendingModel then
      list[#list + 1] = current()
    end
    return list
  end
  local shell
  local function command(cmd)
    local k = cmd.type
    local session = getSession()
    if k == "abort_bash" then
      if shell then
        shell.aborted = true
      end
      return
    end
    if k == "list_sessions" then
      local cwd = opts.resources.cwd
      local resources = require("resources")
      local dir = resources.root() .. "/sessions/--" .. cwd:sub(2):gsub("[/:]", "-") .. "--"
      local pipe = assert(io.popen("ls -1t -- " .. resources.quote(dir) .. " 2>/dev/null"))
      local rows = {}
      for file in pipe:lines() do
        local path = dir .. "/" .. file
        if file:match("^[%w._%-]+%.jsonl$") and path ~= session.path then
          rows[#rows + 1] = { path = path, name = file:gsub("%.jsonl$", "") }
        end
      end
      pipe:close()
      return rows
    end
    if k == "list_branches" then
      local rows = {}
      for _, e in ipairs(session.entries) do
        if e.type == "custom" and opts.entries[e.customType] then
          local text = opts.entries[e.customType](e, { expanded = false })
          if type(text) == "string" then
            rows[#rows + 1] = { id = e.id, text = text }
          end
        elseif e.message then
          local label = session.label(e.id)
          rows[#rows + 1] = {
            id = e.id,
            text = (label and "[" .. label .. "] " or "") .. e.message.role .. "  " .. messageText(e.message)
              :sub(1, 150)
              :gsub("%s+", " "),
          }
        end
      end
      return rows
    end
    if k == "get_commands" then
      local list = {}
      for name, item in pairs(opts.resources.commands) do
        list[#list + 1] = {
          name = name:sub(2),
          description = item.description,
          source = item.source,
          sourceInfo = { path = item.path, source = "local", scope = "temporary", origin = "top-level" },
        }
      end
      for name in pairs(opts.customCommands or {}) do
        list[#list + 1] = {
          name = name:sub(2),
          description = opts.descriptions[name],
          source = "extension",
          sourceInfo = { source = "local", scope = "temporary", origin = "top-level" },
        }
      end
      return { commands = list }
    end
    if k == "export_html" then
      return require("export")(session, s.messages, cmd.outputPath)
    end
    if k == "bash" then
      local enabled = false
      for _, t in ipairs(s.tools) do
        if t.name == "bash" then
          enabled = true
        end
      end
      assert(enabled, "Bash disabled")
      assert(not shell and not s.isStreaming, "Agent busy")
      shell = { poll = app.options.poll, aborted = false }
      opts.shell = shell
      local ok, result = pcall(require("bash").run, cmd.command, shell)
      shell, opts.shell = nil, nil
      if not ok then
        error(result, 0)
      end
      if not cmd.excludeFromContext then
        local message = {
          role = "user",
          content = "Ran `" .. cmd.command .. "`\n" .. result.output,
          timestamp = require("clock")(),
        }
        session.save(message)
        s.messages[#s.messages + 1] = message
      end
      return result
    end
    if k == "get_available_models" then
      return { models = available() }
    end
    if k == "get_available_thinking_levels" then
      return { levels = levels() }
    end
    if k == "get_session_stats" then
      return M.stats(session, s.messages)
    end
    if k == "get_fork_messages" then
      local rows = {}
      for _, entry in ipairs(session.entries) do
        if entry.message and entry.message.role == "user" then
          rows[#rows + 1] = { entryId = entry.id, text = messageText(entry.message) }
        end
      end
      return { messages = rows }
    end
    if k == "set_auto_retry" or k == "set_auto_compaction" then
      assert(type(cmd.enabled) == "boolean", "Expected boolean")
      if k == "set_auto_retry" then
        app.options.maxRetries = cmd.enabled and 3 or 0
      else
        opts.autoCompact = cmd.enabled
      end
      return
    end
    if k == "abort_retry" then
      if opts.retrying then
        app:abort()
      end
      return
    end
    assert(not s.isStreaming, "Agent busy")
    if k == "set_model" then
      return setModel(cmd.provider, cmd.modelId, cmd.restore)
    end
    if k == "cycle_model" then
      local list = available()
      local patterns = (opts.settings or {}).enabledModels
      if patterns and #patterns > 0 then
        local scoped = {}
        for _, m in ipairs(list) do
          for _, pattern in ipairs(patterns) do
            local match = "^" .. pattern:lower():gsub("([^%w*])", "%%%1"):gsub("%*", ".*") .. "$"
            if (m.provider .. "/" .. m.id):lower():match(match) or m.id:lower():match(match) then
              scoped[#scoped + 1] = m
              break
            end
          end
        end
        list = scoped
      end
      if #list == 0 then
        return json.null
      end
      for i, m in ipairs(list) do
        if m.provider == opts.provider and m.id == s.model then
          local nextModel = list[i % #list + 1]
          return { model = setModel(nextModel.provider, nextModel.id), thinkingLevel = s.thinkingLevel }
        end
      end
      return { model = setModel(list[1].provider, list[1].id), thinkingLevel = s.thinkingLevel }
    end
    if k == "set_thinking_level" then
      return setThinking(cmd.level)
    end
    if k == "cycle_thinking_level" then
      local list = levels()
      if #list == 1 then
        return json.null
      end
      local index = 0
      for i, v in ipairs(list) do
        if v == s.thinkingLevel then
          index = i
        end
      end
      setThinking(list[index % #list + 1])
      return { level = s.thinkingLevel }
    end
    if k == "set_session_name" then
      local name = assert(cmd.name):match("^%s*(.-)%s*$")
      assert(name ~= "", "Empty session name")
      session.record({ type = "session_info", name = name })
      return
    end
    if k == "switch_session" then
      local path = assert(cmd.sessionPath)
      local file = assert(io.open(path, "r"))
      file:close()
      replace(require("session")(path))
      return { cancelled = false }
    end
    if k == "fork" or k == "clone" then
      local nextSession, m = session.fork(cmd.entryId, k == "clone")
      replace(nextSession)
      return { cancelled = false, text = m and messageText(m) }
    end
    error("Unsupported command: " .. tostring(k), 0)
  end
  local function lastText()
    for i = #s.messages, 1, -1 do
      if s.messages[i].role == "assistant" then
        return messageText(s.messages[i])
      end
    end
  end
  return { model = current, command = command, lastText = lastText }
end
return M
