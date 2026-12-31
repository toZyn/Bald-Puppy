-- Linux terminal front end. The input pump is shared by the editor, HTTP
-- transfers and child tools, so Esc and steering remain live during a turn.
local ffi = require("ffi")
local clock = require("clock")
local json = require("cjson.safe")
local C = ffi.C
ffi.cdef([[
struct pi_termios { unsigned int input, output, control, localflags; unsigned char line, cc[32]; unsigned int ispeed, ospeed; };
struct pi_winsize {unsigned short rows, cols, x, y;};
struct pi_term_poll {int fd; short events, revents;};
int isatty(int fd);
int tcgetattr(int fd,struct pi_termios *);
int tcsetattr(int fd,int action,const struct pi_termios *);
int ioctl(int,unsigned long,...);
int poll(struct pi_term_poll *,unsigned long,int);
long read(int,void*,unsigned long);
char *setlocale(int,const char*);
int wcwidth(int);
]])
local M = {}
function M.available()
  return C.isatty(0) == 1 and C.isatty(1) == 1 and os.getenv("TERM") ~= "dumb"
end
local function clean(s)
  return (tostring(s or ""):gsub("\t", "    "):gsub("[%z\1-\9\11-\31\127]", ""))
end
local function previous(s, i)
  i = i - 1
  while i > 1 and bit.band(s:byte(i), 192) == 128 do
    i = i - 1
  end
  return math.max(1, i)
end
local function nextChar(s, i)
  i = i + 1
  while i <= #s and bit.band(s:byte(i), 192) == 128 do
    i = i + 1
  end
  return math.min(#s + 1, i)
end
local function width(ch)
  if #ch == 1 then
    return 1
  end
  local cp = bit.band(ch:byte(), bit.rshift(127, #ch))
  for i = 2, #ch do
    cp = cp * 64 + bit.band(ch:byte(i), 63)
  end
  return math.max(0, C.wcwidth(cp))
end
local function wrap(text, cols)
  local lines, start, n = {}, 1, 0
  for i, ch in text:gmatch("()([%z\1-\127\194-\244][\128-\191]*)") do
    local w = width(ch)
    if ch == "\n" or n + w > cols then
      lines[#lines + 1] = text:sub(start, i - 1)
      start = ch == "\n" and i + 1 or i
      n = 0
    end
    if ch ~= "\n" then
      n = n + w
    end
  end
  lines[#lines + 1] = text:sub(start)
  return lines, n
end
local function location(row, col)
  return ("\27[%d;%dH"):format(row, col)
end
local reset = "\27[0m"
local function color(n)
  return "\27[38;5;" .. n .. "m"
end
local function tokens(n)
  if n < 1000 then
    return tostring(n)
  end
  if n < 10000 then
    return ("%.1fk"):format(n / 1000)
  end
  return ("%.0fk"):format(n / 1000)
end
local function keys(timeout)
  local fd = ffi.new("struct pi_term_poll[1]")
  fd[0].events = 1
  local ready = C.poll(fd, 1, timeout)
  if ready <= 0 then
    return ""
  end
  local data = ffi.new("char[8192]")
  local n = C.read(0, data, 8192)
  if n <= 0 then
    return nil
  end
  return ffi.string(data, n)
end
local function ui(app, opts, run, initial, images)
  local s = app.state
  local screen = ffi.new("struct pi_winsize[1]")
  local input, cur, scroll, notice = "", 1, 0, ""
  local history, historyIndex = {}, 1
  local running, quit, expanded, thinking = false, false, false, true
  local pending, pasting = "", false
  local lastFrame, oldWidth, oldHeight = {}, 0, 0
  local stat, statLog, statCount, statEntries
  local lastPaint, lastInterrupt = 0, -1000
  opts.notify = function(text)
    notice = clean(text)
  end
  local status = "Ready"
  local menu, panel, login
  opts.readKey = function(name)
    login = name
    return "API key for " .. name .. " · Esc cancel"
  end
  local function filter(query)
    menu.query, menu.items, menu.index = query, {}, 1
    for _, item in ipairs(menu.all) do
      local search = (menu.command == "/login" or menu.command == "/logout") and item.provider
        or item.label
        or item.provider .. "/" .. item.id
      if search:lower():find(query:lower(), 1, true) then
        table.insert(menu.items, item)
      end
    end
  end
  local function draw(force)
    local now = clock(1)
    if not force and now - lastPaint < 33 then
      return
    end
    lastPaint = now
    C.ioctl(1, 0x5413, screen)
    local cols, rows = tonumber(screen[0].cols), tonumber(screen[0].rows)
    if cols == 0 then
      cols = 80
    end
    if rows == 0 then
      rows = 24
    end
    if cols < 12 or rows < 7 then
      return
    end
    if cols ~= oldWidth or rows ~= oldHeight then
      lastFrame, oldWidth, oldHeight = {}, cols, rows
      io.write("\27[2J")
    end
    local frame = {}
    local function place(i, text, c)
      frame[i] = color(c) .. wrap(clean(text), cols - 1)[1] .. reset
    end
    local edit = wrap("> " .. (login and ("*"):rep(#input) or input), cols - 1)
    local before, x = wrap("> " .. (login and ("*"):rep(cur - 1) or input:sub(1, cur - 1)), cols - 1)
    local height = math.min(#edit, math.max(1, math.floor(rows / 3)))
    local first = math.max(1, #before - height + 1)
    local top = rows - height - 3
    local rule = ("─"):rep(cols - 1)
    place(top, rule, running and 214 or 74)
    for i = 1, height do
      place(top + i, edit[first + i - 1] or "", 255)
    end
    place(rows - 2, rule, 74)
    local entryCount = #app.sessionManager:getEntries()
    if statLog ~= s.messages or statCount ~= #s.messages or statEntries ~= entryCount then
      statEntries = entryCount
      stat = opts.runtime.command({ type = "get_session_stats" })
      statLog, statCount = s.messages, #s.messages
    end
    local model = opts.runtime.model()
    local footer = ("%s  •  %s  ↑%s ↓%s  $%.4f"):format(
      opts.pendingModel and "No model" or opts.provider .. "/" .. s.model,
      s.thinkingLevel or "off",
      tokens(stat.tokens.input),
      tokens(stat.tokens.output),
      stat.cost
    )
    if model.contextWindow then
      footer = footer .. "  " .. tokens(model.contextWindow) .. " ctx"
    end
    local statuses = {}
    for _, value in pairs(opts.statuses or {}) do
      statuses[#statuses + 1] = value
    end
    table.sort(statuses)
    place(rows - 1, table.concat(statuses, " ") .. " " .. (os.getenv("PWD") or "."), 244)
    place(rows, footer, 110)
    local summary = "Enter send   Shift+Tab thinking   Ctrl+L model   /help"
    if running then
      summary = ({ "◐", "◓", "◑", "◒" })[math.floor(now / 140) % 4 + 1]
        .. " "
        .. status
        .. "   Esc cancel"
    end
    place(top - 1, notice ~= "" and notice or summary, notice ~= "" and 215 or 245)
    local log = {}
    local function add(text, c)
      for _, line in ipairs(wrap(clean(text), cols - 2)) do
        log[#log + 1] = { line, c }
      end
    end
    local function markdown(text, kind)
      for _, transform in ipairs(opts.markdown) do
        if transform.types[kind] then
          local ok, val = pcall(transform.fn, text, { messageType = kind, availableWidth = cols - 2 })
          if ok and type(val) == "string" then
            text = val
          end
        end
      end
      return text
    end
    local function render(m)
      if m.role == "custom" then
        if not m.display then
          return
        end
        local renderer = opts.renderers[m.customType]
        if renderer then
          local ok, body = pcall(renderer, m, { expanded = expanded, width = cols - 2 })
          if ok and type(body) == "string" then
            add(body, 81)
            return
          end
        end
        add(m.customType, 81)
      end
      if m.role == "system" then
        return
      end
      if m.role == "user" then
        add("You", 81)
      elseif m.role == "assistant" then
        add("Bald Puppy", 114)
      elseif m.role == "toolResult" then
        local ok, custom =
          pcall(opts.renderTool, m.toolName, "renderResult", m, { expanded = expanded, isPartial = false })
        if ok and type(custom) == "string" then
          add(custom, 246)
          return
        end
        add((m.isError and "✗ " or "✓ ") .. m.toolName, m.isError and 203 or 114)
      end
      local blocks = type(m.content) == "string" and { { type = "text", text = m.content } } or m.content
      for _, b in ipairs(blocks or {}) do
        if b.type == "text" then
          local body = markdown(b.text, m.role)
          if m.role == "toolResult" and not expanded then
            body = body:match("^[^\n]*"):sub(1, cols)
          end
          add(body, m.role == "toolResult" and 246 or 252)
        elseif b.type == "thinking" and thinking then
          add(markdown(b.thinking, "assistant-thinking"), 244)
        elseif b.type == "toolCall" then
          local ok, custom =
            pcall(opts.renderTool, b.name, "renderCall", b.arguments, { expanded = expanded })
          add(
            ok and type(custom) == "string" and custom
              or "→ "
                .. b.name
                .. " "
                .. (json.encode(b.arguments) or ""):sub(1, expanded and 4096 or cols),
            179
          )
        elseif b.type == "image" then
          add("[" .. b.mimeType .. "]", 245)
        end
      end
      if m.errorMessage then
        add(m.errorMessage, 203)
      end
      add("", 245)
    end
    -- Render only the visible tail, plus the requested scrollback.
    local groups, used = {}, 0
    if s.streamingMessage then
      render(s.streamingMessage)
    end
    for i = #s.messages, 1, -1 do
      if used + #log >= top + scroll then
        break
      end
      groups[#groups + 1] = log
      used = used + #log
      log = {}
      render(s.messages[i])
    end
    if used + #log < top + scroll then
      if #s.messages <= 1 then
        add("/model       Choose a model", 252)
        add("/login       Connect a provider", 252)
        add("/help        All commands", 252)
        add("/hotkeys     Keyboard shortcuts", 252)
      end
      table.insert(log, 1, { "Bald Puppy", 81 })
      table.insert(log, 2, { "", 245 })
    end
    for i = #groups, 1, -1 do
      for _, line in ipairs(groups[i]) do
        log[#log + 1] = line
      end
    end
    if panel then
      log = {}
      add(panel, 252)
    end
    scroll = math.min(scroll, math.max(0, #log - top + 2))
    local start = math.max(1, #log - top + 3 - scroll)
    for i = 1, top - 2 do
      local line = log[start + i - 1]
      if line then
        place(i, line[1], line[2])
      end
    end
    if menu then
      local visible = math.min(top - 2, 10)
      local from = math.max(1, menu.index - visible + 1)
      for i = 1, visible do
        local j = from + i - 1
        local item = menu.items[j]
        place(
          top - 1 - visible + i - 1,
          item and ((j == menu.index and "› " or "  ") .. (item.label or item.provider .. "/" .. item.id))
            or "",
          j == menu.index and 81 or 248
        )
      end
      place(
        top - 1,
        (menu.command or "Select model")
          .. " · Search: "
          .. menu.query
          .. "  ("
          .. #menu.items
          .. ")  ↑↓ Enter Esc",
        81
      )
    end
    local output = { "\27[?25l" }
    for i = 1, rows do
      local value = frame[i] or ""
      if value ~= (lastFrame[i] or "") then
        output[#output + 1] = location(i, 1) .. "\27[2K" .. value
      end
    end
    lastFrame = frame
    output[#output + 1] = location(top + #before - first + 1, x + 1) .. "\27[?25h"
    io.write(table.concat(output))
    io.flush()
  end
  local function setInput(text)
    input = text
    cur = #input + 1
  end
  local function insert(text)
    input = input:sub(1, cur - 1) .. text .. input:sub(cur)
    cur = cur + #text
  end
  local function action(cmd)
    local ok, value = pcall(opts.runtime.command, cmd)
    if not ok then
      notice = tostring(value)
    end
    return ok and value
  end
  local function submit(text, attachments, follow)
    if text == "" and not attachments then
      return
    end
    if not text:match("^/login%s") then
      history[#history + 1] = text
    end
    historyIndex = #history + 1
    scroll = 0
    if running then
      local command, args = text:match("^(/[%w_-]+)%s*(.*)$")
      if opts.customCommands[command] then
        local ok, result = pcall(opts.customCommands[command], args, app)
        if not ok or result then
          notice = tostring(result)
        end
        return
      end
      local m = { role = "user", content = { { type = "text", text = text } }, timestamp = clock() }
      if follow then
        app:followUp(m)
      else
        app:steer(m)
      end
      notice = follow and "Queued follow-up" or "Queued steering message"
      return
    end
    if text == "/quit" or text == "/exit" then
      quit = true
      return
    end
    panel = nil
    if
      text == "/settings"
      or text == "/thinking"
      or text == "/resume"
      or text == "/tree"
      or text == "/fork"
      or text == "/trust"
    then
      local rows = {}
      local function choice(value, label)
        rows[#rows + 1] = { provider = value, id = "", label = label or value }
      end
      if text == "/settings" then
        local function toggle(key, label, on)
          choice(key .. (on and " off" or " on"), label .. (on and "  on → off" or "  off → on"))
        end
        toggle("compaction", "Auto compaction", opts.autoCompact)
        toggle("retry", "Retry on error", app.options.maxRetries > 0)
      elseif text == "/trust" then
        choice("no", "Do not trust " .. opts.resources.cwd)
        choice("yes", "Trust " .. opts.resources.cwd)
      elseif text == "/thinking" then
        local result = action({ type = "get_available_thinking_levels" })
        if not result then
          return
        end
        for _, level in ipairs(result.levels) do
          choice(level)
        end
      elseif text == "/resume" then
        for _, row in ipairs(action({ type = "list_sessions" }) or {}) do
          choice(row.path, row.name)
        end
      elseif text == "/tree" then
        for _, row in ipairs(action({ type = "list_branches" }) or {}) do
          choice(row.id, row.text)
        end
      else
        local result = action({ type = "get_fork_messages" })
        if not result then
          return
        end
        for _, row in ipairs(result.messages) do
          choice(row.entryId, row.text)
        end
      end
      if #rows == 0 then
        notice = "No matching entries"
        return
      end
      menu = { command = text, all = rows }
      filter("")
      return
    end
    if text == "/login" or text == "/logout" then
      local all = {}
      local auth = require("oauth")
      for _, label in ipairs(require("models").providers()) do
        local name = label:match("^%S+")
        if text == "/login" or auth.key(name) or auth.exists(name) then
          all[#all + 1] = { provider = name, id = "", label = label }
        end
      end
      if #all == 0 then
        notice = "No stored credentials"
        return
      end
      menu = { all = all, command = text }
      filter("")
      return
    end
    if text == "/model" then
      local result = action({ type = "get_available_models" })
      if result then
        local all = result.models
        if #all == 0 then
          notice = "No models. Use /login"
          return
        end
        menu = { all = all }
        filter("")
      end
      return
    end
    running, status, notice = true, "Working", ""
    draw(true)
    local ok, message = pcall(run, text, attachments)
    running = false
    if ok and text:match("^/fork%s") and type(message) == "string" then
      setInput(message)
      message = "Fork created"
    end
    notice = ok and (message or notice) or tostring(message)
    if type(notice) == "string" and (notice:find("\n") or #notice >= oldWidth) then
      panel, notice = notice, "PgUp/PgDn · Esc close"
      scroll = math.max(0, #wrap(clean(panel), oldWidth - 2) - oldHeight + 6)
    end
  end
  local function key(ch)
    if login then
      if ch == "\27" or ch == "\3" then
        login = nil
        setInput("")
        notice = ""
      elseif ch == "\r" then
        local name = login
        local ok, err = pcall(require("oauth").setKey, name, input)
        login = nil
        setInput("")
        if not ok then
          notice = tostring(err)
          return
        end
        local m = require("models").default(name)
        if m and not opts["base-url"] then
          action({ type = "set_model", provider = name, modelId = m.id })
        end
        notice = "Saved credentials for " .. name
      elseif ch == "\127" or ch == "\8" then
        setInput(input:sub(1, -2))
      elseif #ch == 1 and ch:match("%g") then
        insert(ch)
      end
      return
    end
    notice = ""
    if menu then
      if ch == "\27" then
        menu = nil
      elseif ch == "\27[A" then
        menu.index = math.max(1, menu.index - 1)
      elseif ch == "\27[B" then
        menu.index = math.min(#menu.items, menu.index + 1)
      elseif ch == "\r" then
        local item = menu.items[menu.index]
        if item then
          if menu.command then
            local command = menu.command
            menu = nil
            submit(command .. " " .. item.provider)
            return
          end
          if action({ type = "set_model", provider = item.provider, modelId = item.id }) then
            notice = item.provider .. "/" .. item.id
          end
          menu = nil
        end
      elseif ch == "\127" or ch == "\8" then
        filter(menu.query:sub(1, previous(menu.query, #menu.query + 1) - 1))
      elseif ch:byte() >= 32 then
        filter(menu.query .. ch)
      end
    elseif opts.shortcuts and opts.shortcuts[ch] then
      local ok, result = pcall(opts.shortcuts[ch], app)
      if not ok or result then
        notice = tostring(result)
      end
    elseif ch == "\3" or ch == "\27" then
      if running then
        app:abort()
        if opts.shell then
          opts.shell.aborted = true
        end
        app:clearAllQueues()
        status = "Cancelling"
      elseif ch == "\3" then
        local now = clock(1)
        if now - lastInterrupt < 800 then
          quit = true
        end
        lastInterrupt = now
        setInput("")
        notice = "Ctrl+C again to exit"
      else
        panel, scroll = nil, 0
      end
    elseif ch == "\4" and input == "" then
      quit = true
      app:abort()
    elseif ch == "\r" or ch == "\27\r" then
      local text = input
      setInput("")
      submit(text, nil, ch == "\27\r")
    elseif ch == "\n" or ch == "\27[13;2u" then
      insert("\n")
    elseif ch == "\127" or ch == "\8" then
      local start = previous(input, cur)
      input = input:sub(1, start - 1) .. input:sub(cur)
      cur = start
    elseif ch == "\27[3~" or ch == "\4" then
      input = input:sub(1, cur - 1) .. input:sub(nextChar(input, cur))
    elseif ch == "\27[D" or ch == "\2" then
      cur = previous(input, cur)
    elseif ch == "\27[C" or ch == "\6" then
      cur = nextChar(input, cur)
    elseif ch == "\27[H" or ch == "\1" then
      cur = 1
    elseif ch == "\27[F" or ch == "\5" then
      cur = #input + 1
    elseif ch == "\21" then
      setInput(input:sub(cur))
      cur = 1
    elseif ch == "\11" then
      input = input:sub(1, cur - 1)
    elseif ch == "\27[A" or ch == "\27[B" then
      historyIndex = math.max(1, math.min(#history + 1, historyIndex + (ch == "\27[A" and -1 or 1)))
      setInput(history[historyIndex] or "")
    elseif ch == "\27[5~" then
      scroll = scroll + 10
    elseif ch == "\27[6~" then
      scroll = math.max(0, scroll - 10)
    elseif ch == "\15" then
      expanded = not expanded
    elseif ch == "\20" then
      thinking = not thinking
    elseif ch == "\12" and not running then
      submit("/model")
    elseif ch == "\16" then
      action({ type = "cycle_model" })
    elseif ch == "\27[Z" then
      action({ type = "cycle_thinking_level" })
    elseif ch == "\t" and input:sub(1, 1) == "/" then
      local matches = {}
      for _, word in ipairs(opts.commands) do
        if word:sub(1, #input) == input then
          matches[#matches + 1] = word
        end
      end
      if #matches == 1 then
        setInput(matches[1])
      else
        notice = table.concat(matches, "  ")
      end
    elseif ch:byte() >= 32 and ch:byte() ~= 127 then
      insert(ch)
    end
  end
  local function poll(timeout)
    local data = keys(timeout)
    if not data then
      quit = true
      app:abort()
      return
    end
    pending = pending .. data
    while pending ~= "" and not quit do
      if pasting then
        local at = pending:find("\27[201~", 1, true)
        if not at then
          break
        end
        insert(clean(pending:sub(1, at - 1):gsub("\r\n?", "\n")))
        pending = pending:sub(at + 6)
        pasting = false
      else
        local ch = pending:sub(1, 1)
        if ch == "\27" then
          if #pending == 1 then
            pending = pending .. (keys(15) or "")
          end
          if pending:sub(2, 2) == "[" then
            ch = pending:match("^\27%[[%d;?]*[A-Za-z~]")
            if not ch then
              if #pending < 20 and data ~= "" then
                break
              end
              ch = "\27"
            end
          elseif pending:sub(2, 2) == "\r" then
            ch = "\27\r"
          end
        elseif ch:byte() >= 128 then
          local n = ch:byte() >= 240 and 4 or ch:byte() >= 224 and 3 or 2
          if #pending < n then
            break
          end
          ch = pending:sub(1, n)
        end
        pending = pending:sub(#ch + 1)
        if ch == "\27[200~" then
          pasting = true
        else
          key(ch)
        end
      end
    end
    draw(data ~= "")
  end
  app.options.poll = function()
    poll(0)
  end
  opts.paint = function(e)
    if e.type == "tool_execution_start" then
      status = e.toolName
    elseif e.type == "turn_start" then
      status = "Thinking"
    end
    draw(false)
  end
  if initial ~= "" or #images > 0 then
    submit(initial, images)
  end
  draw(true)
  while not quit and not opts.reload and not opts.shutdown do
    poll(120)
  end
end
function M.run(...)
  local saved = ffi.new("struct pi_termios[1]")
  assert(C.tcgetattr(0, saved) == 0, "Cannot read terminal attributes")
  local raw = ffi.new("struct pi_termios[1]")
  ffi.copy(raw, saved, ffi.sizeof(saved))
  raw[0].localflags = bit.band(raw[0].localflags, bit.bnot(1 + 2 + 8 + 32768))
  raw[0].input = bit.band(raw[0].input, bit.bnot(256 + 1024))
  raw[0].cc[6], raw[0].cc[5] = 1, 0
  C.setlocale(0, "")
  assert(C.tcsetattr(0, 0, raw) == 0, "Cannot set terminal attributes")
  io.write("\27[?1049h\27[?2004h")
  local ok, why = pcall(ui, ...)
  C.tcsetattr(0, 0, saved)
  io.write("\27[0m\27[?25h\27[?2004l\27[?1049l")
  io.flush()
  if not ok then
    error(why, 0)
  end
end
return M
