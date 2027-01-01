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
local md = require("markdown")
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
local function wrap(text, cols, words)
  local split, carry
  local lines, start, n = {}, 1, 0
  for i, ch in text:gmatch("()([%z\1-\127\194-\244][\128-\191]*)") do
    local w = width(ch)
    if ch == "\n" or n + w > cols then
      if words and split and split > start and ch ~= "\n" then
        lines[#lines + 1] = text:sub(start, split)
        start, n = split + 1, n - carry
      else
        lines[#lines + 1] = text:sub(start, i - 1)
        start = ch == "\n" and i + 1 or i
        n = 0
      end
      split = nil
    end
    if ch ~= "\n" then
      n = n + w
      if ch == " " then
        split, carry = i, n
      end
    end
  end
  lines[#lines + 1] = text:sub(start)
  return lines, n
end
local function blankLine(line)
  return line ~= nil and not line.heading and (line[1] or ""):gsub("\27%[[%d;]*m", ""):match("^%s*$") ~= nil
end

local function location(row, col)
  return ("\27[%d;%dH"):format(row, col)
end
-- Adapted from toZyn/burpy-cli banner, glass and screen layout (Apache-2.0).
local mascot = require("mascot")
local rgb = not os.getenv("NO_COLOR")
local motion = not os.getenv("NO_MOTION") and not os.getenv("BALD_PUPPY_NO_MOTION")
local reset = rgb and "\27[48;2;16;17;20m\27[38;2;232;235;231m" or ""
local function color(n)
  if not rgb then
    return ""
  end
  local tone = n == 240 and "53;57;64"
    or n == 81 and "235;237;241"
    or n == 114 and "133;221;201"
    or n == 203 and "255;155;145"
    or n and n >= 244 and n <= 248 and "163;174;192"
    or "232;235;231"
  return "\27[38;2;" .. tone .. "m"
end
local function rail(w, phase)
  if not rgb then
    return " " .. ("─"):rep(w - 2)
  end
  local line, last = " ", -1
  local period = math.max(72, w + 27)
  for i = 1, w - 2 do
    local d = (i - phase) % period - period / 2
    local t = math.floor(7 * math.exp(-d * d / 45) + 0.5)
    if t ~= last then
      local function shade(a, b)
        return math.floor(a + (b - a) * t / 7 + 0.5)
      end
      line = line .. ("\27[38;2;%d;%d;%dm"):format(shade(103, 230), shade(125, 245), shade(115, 237))
      last = t
    end
    line = line .. "─"
  end
  return line .. reset
end
local descriptions = {
  connect = "Connect a provider",
  motion = "Toggle animation",
  help = "Browse commands",
  login = "Save a provider key",
  logout = "Remove a saved key",
  model = "Select model",
  new = "Start a session",
  resume = "Resume a session",
  settings = "Adjust preferences",
  compact = "Summarize context",
  tree = "Browse branches",
  quit = "Exit Bald Puppy",
  reload = "Reload resources",
  trust = "Manage project access",
  hotkeys = "Keyboard shortcuts",
  export = "Export a session",
  import = "Import a session",
  copy = "Copy the last reply",
  session = "Session details",
  thinking = "Reasoning level",
  name = "Rename session",
  fork = "Branch from a message",
  clone = "Duplicate session",
  share = "Share session",
  bug = "Report an issue",
  changelog = "Release notes",
  ["scoped-models"] = "Limit model cycling",
  skills = "Browse skills",
  search = "Search the public web",
  ask = "Ask me a question",
  calls = "Inspect tool calls",
  mcp = "Inspect MCP servers",
}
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
  local running, quit, expanded, thinking = false, false, false, false
  local pending, pasting = "", false
  local lastFrame, oldWidth, oldHeight = {}, 0, 0
  local stat, statLog, statCount, statEntries
  local lastPaint, lastInterrupt = 0, -1000
  opts.notify = function(text)
    notice = clean(text)
  end
  local status = "Ready"
  local menu, panel, login, question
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
  local epoch = clock(1)
  local agentActive = false
  local activity, since, lastText = epoch, epoch, 0
  local palette, index, dismissed = false, 1, nil
  local cachedLog
  local function choices()
    local list = {}
    local query = input:match("^/") and input:lower() or ""
    for _, word in ipairs({ "/connect", "/motion" }) do
      if word:sub(1, #query) == query then
        list[#list + 1] = word
      end
    end
    for _, word in ipairs(opts.commands) do
      if word:lower():sub(1, #query) == query then
        list[#list + 1] = word
      end
    end
    table.sort(list)
    return list
  end
  local function draw(force)
    local now = clock(1)
    if not force and now - lastPaint < 60 then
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
    local pad = cols >= 40 and 2 or 1
    local margin = rows >= 18 and 1 or 0
    local w = cols - pad * 2 - 1
    local h = rows - margin - 1
    local phase = motion and math.floor((now - epoch) / 90) or 1
    local function raw(i, text)
      frame[i] = (" "):rep(pad) .. text .. reset
    end
    local function clip(text, n)
      return wrap(clean(text), n or w)[1]
    end
    local function place(i, text, c)
      raw(i, color(c) .. clip(text))
    end
    local modelName = opts.pendingModel and "No model" or s.model or "No model"

    local state = question and "waiting"
      or (opts.searchSignal or agentActive and status == "web_search") and "search"
      or agentActive and (now - lastText < 550 and "typing" or (status == "Working" or status == "Thinking") and "thinking" or "tool")
      or s.errorMessage and "error"
      or now - activity > 30000 and "sleep"
      or "idle"
    local entryCount = #app.sessionManager:getEntries()
    if statLog ~= s.messages or statCount ~= #s.messages or statEntries ~= entryCount then
      statEntries = entryCount
      stat = opts.runtime.command({ type = "get_session_stats" })
      statLog, statCount = s.messages, #s.messages
    end
    local header = 0
    local label = ({
      waiting = "Your input",
      search = "Searching",
      thinking = "Thinking",
      typing = "Typing",
      tool = status,
      error = "Attention",
      sleep = "Resting",
      idle = "Ready",
    })[state]
    if h >= 7 then
      if w >= 28 and h >= 15 then
        local compact = h < 30
        local art = mascot(state, phase, rgb, compact)
        header = #art
        local cwd = (opts.resources and opts.resources.cwd) or ""
        local home = os.getenv("HOME")
        if home and home ~= "" and (cwd == home or cwd:sub(1, #home + 1) == home .. "/") then
          cwd = "~" .. cwd:sub(#home + 1)
        end
        local modelLine = modelName
        if opts.provider and opts.provider ~= "" and not opts.pendingModel then
          modelLine = opts.provider .. " / " .. modelName
        end
        local info = {
          "Bald Puppy  ·  1.12.0",
          modelLine,
          cwd,
          ("Tools  %d"):format(#s.tools),
          ("Calls  %d"):format(stat.toolCalls),
          "● " .. label,
        }
        if compact then
          info = {
            "Bald Puppy  ·  1.12.0",
            modelLine,
            cwd,
            "● " .. label,
          }
        end
        for i, line in ipairs(art) do
          raw(
            margin + i,
            line
              .. reset
              .. "  "
              .. color(i == 1 and 81 or i == header and 114 or 245)
              .. clip(info[i], w - (compact and 14 or 18))
          )
        end
      else
        header = 1
        place(margin + 1, w >= 24 and " ᐡ•ᴥ•ᐡ ▣  Bald Puppy  ·  " .. label or " Bald Puppy", 81)
      end
    end
    local offset = margin + header + (h >= 22 and 1 or 0)
    local inputLines = { input }
    if not menu and not login and input:find("\n", 1, true) then
      inputLines = {}
      for part in (input .. "\n"):gmatch("(.-)\n") do
        inputLines[#inputLines + 1] = part
      end
    end
    local inputRows = math.min(4, math.max(1, #inputLines))
    local top = rows - 3 - inputRows
    local available = math.max(0, top - offset - 2)
    local rule = rail(w, 0)
    raw(top, rule)
    raw(top + 1 + inputRows, rule)
    local hint = question and "Type a custom answer…"
      or login and "API key…"
      or menu and "Filter…"
      or "Message Bald Puppy…"
    local cursorRow, x = 1, 0
    if menu or login or #inputLines == 1 then
      local value = menu and menu.query or login and ("•"):rep(#input) or input
      local cursor = menu and #value + 1 or login and #value + 1 or cur
      local start = cursor
      while start > 1 do
        local j = previous(value, start)
        local n = width(value:sub(j, start - 1))
        if x + n >= w - 4 then
          break
        end
        x, start = x + n, j
      end
      raw(
        top + 1,
        color(114)
          .. " ❯ "
          .. color(value == "" and 81 or 252)
          .. clip(value == "" and hint or value:sub(start), w - 4)
      )
    else
      local before = input:sub(1, cur - 1)
      local lineIndex = 1
      for _ in before:gmatch("\n") do
        lineIndex = lineIndex + 1
      end
      local lineStart = before:match(".*\n()") or 1
      local firstLine = math.max(1, lineIndex - inputRows + 1)
      for row = 1, inputRows do
        local idx = firstLine + row - 1
        local text = inputLines[idx] or ""
        local prefix = idx == 1 and " ❯ " or "   "
        raw(top + row, color(114) .. prefix .. color(252) .. clip(text, w - 4))
      end
      cursorRow = lineIndex - firstLine + 1
      local shown = inputLines[lineIndex] or ""
      local target = cur - lineStart + 1
      local sliceStart, used, scan = 1, 0, 1
      while scan < target and scan <= #shown do
        local nxt = nextChar(shown, scan)
        local n = width(shown:sub(scan, nxt - 1))
        if used + n >= w - 4 then
          sliceStart = nxt
          used = 0
        end
        used = used + n
        scan = nxt
      end
      x = used
      if sliceStart > 1 then
        local prefix = lineIndex == 1 and " ❯ " or "   "
        raw(top + cursorRow, color(114) .. prefix .. color(252) .. clip(shown:sub(sliceStart), w - 4))
      end
    end
    local model = opts.runtime.model()
    local limit = model.contextWindow
    local count = 0
    for i = #s.messages, 1, -1 do
      local usage = s.messages[i].usage
      if usage then
        count = usage.totalTokens
          or (usage.input or 0) + (usage.output or 0) + (usage.cacheRead or 0) + (usage.cacheWrite or 0)
        break
      end
    end
    local details = modelName
    if limit and limit > 0 then
      details = details .. ("   ·   %d / %d (%.1f%%)"):format(count, limit, 100 * count / limit)
    end
    if w >= 48 then
      details = details .. "   ·   Reasoning  " .. (s.thinkingLevel or "off")
    end
    if w >= 78 then
      details = details .. "   ·   Ctrl+P  Commands"
    end
    if opts.pendingModel then
      details = "Offline · /login"
    end
    if question or palette or menu then
      place(rows - 1, " ↑↓ Move   Enter Select   Esc Back", 245)
    elseif not login then
      place(rows - 1, " " .. details, 245)
    end
    local statuses = {}
    for _, v in pairs(opts.statuses or {}) do
      table.insert(statuses, v)
    end
    local summary = notice ~= "" and notice or table.concat(statuses, " ")
    if agentActive or opts.searchSignal then
      local spin = motion and ({ "◐", "◓", "◑", "◒" })[phase % 4 + 1] or "●"
      local label = opts.searchSignal and "Searching the web"
        or state == "thinking" and "Thinking"
        or now - lastText < 500 and "Writing"
        or "Tool · " .. status
      summary = ("%s %s · %d s · Esc stop"):format(spin, label, (now - since) / 1000)
    end
    place(top - 1, "  " .. (menu and "" or summary), 245)
    local log = {}
    local function add(text, c)
      for _, line in ipairs(wrap(clean(text), w - 4, c ~= 246)) do
        log[#log + 1] = { line, c }
      end
    end
    local function markdown(text, kind)
      for _, transform in ipairs(opts.markdown) do
        if transform.types[kind] then
          local ok, val = pcall(transform.fn, text, { messageType = kind, availableWidth = w - 4 })
          if ok and type(val) == "string" then
            text = val
          end
        end
      end
      return text
    end
    local function richText(body)
      local start = #log + 1
      md.render(clean(md.visible(body)), w - 4, wrap, color, reset, rgb, log)
      for i = start, #log do
        if not blankLine(log[i]) then
          log[i].prose = true
        end
      end
    end
    local completed = {}
    local function diff(a)
      if type(a) ~= "table" or type(a.path) ~= "string" then
        return
      end
      local changes = type(a.edits) == "table" and a.edits or { a }
      if changes.oldText then
        changes = { changes }
      end
      local total, lines = 0, {}
      local function push(text, tone, mark)
        if type(text) ~= "string" or text == "" then
          return
        end
        for row in (text:gsub("\n$", "") .. "\n"):gmatch("([^\n]*)\n") do
          total = total + 1
          if total <= (expanded and 80 or 6) then
            lines[#lines + 1] = { mark .. row, tone }
          end
        end
      end
      for _, change in ipairs(changes) do
        if type(change) == "table" then
          push(change.oldText, 203, "− ")
          push(change.newText, 114, "+ ")
        end
      end
      if #lines == 0 then
        return
      end
      add("╭─ " .. clip(a.path, w - 8), 245)
      for _, item in ipairs(lines) do
        add("│ " .. clip(item[1], w - 6), item[2])
      end
      if #lines < total then
        add("│ … " .. (total - #lines) .. " more lines", 245)
      end
      add("╰" .. ("─"):rep(math.max(2, math.min(w - 6, 48))), 240)
    end
    local function render(m)
      if m.role == "custom" then
        if not m.display then
          return
        end
        local renderer = opts.renderers[m.customType]
        if renderer then
          local ok, body = pcall(renderer, m, { expanded = expanded, width = w - 4 })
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
        add("You", 245)
        log[#log].speaker = "user"
        log[#log].continuation = require("calls").continues(m)
        log[#log].carriedCalls = m.carriedCalls
      elseif m.role == "assistant" then
        local missingResult = false
        if not agentActive and type(m.content) == "table" and m.stopReason ~= "aborted" and m.stopReason ~= "error" then
          for _, b in ipairs(m.content) do
            if b.type == "toolCall" and b.id and not completed[b.id] then
              missingResult = true
            end
          end
        end
        local visible = missingResult
          or m.stopReason == "aborted"
          or m.stopReason == "length"
          or m.errorMessage
          or thinking
          or expanded
          or type(m.content) == "string"
        if not visible then
          for _, b in ipairs(m.content or {}) do
            if
              (b.type == "text" and md.visible(b.text) ~= "")
              or b.type == "image"
              or (
                b.type == "toolCall"
                and b.name == "edit"
                and completed[b.id]
                and not completed[b.id].isError
              )
            then
              visible = true
              break
            end
          end
        end
        if not visible then
          return
        end
        add("✎ Bald Puppy", 81)
        log[#log].speaker = "assistant"
        log[#log].startsText = require("calls").hasText(m)
      elseif m.role == "toolResult" then
        if m.toolCallId then
          completed[m.toolCallId] = m
        end
        log[#log + 1] = { tool = m.toolName, failed = m.isError }
        local ok, custom =
          pcall(opts.renderTool, m.toolName, "renderResult", m, { expanded = expanded, isPartial = false })
        if ok and type(custom) == "string" then
          add(custom, 246)
          return
        end
        if not expanded then
          return
        end
      end
      local blocks = type(m.content) == "string" and { { type = "text", text = m.content } } or m.content
      for _, b in ipairs(blocks or {}) do
        if b.type == "text" then
          local body = markdown(b.text, m.role)
          if m.role == "assistant" then
            richText(body)
          else
            if body ~= "" then
              add(body, m.role == "toolResult" and 246 or 252)
            end
          end
        elseif b.type == "thinking" and thinking then
          add(markdown(b.thinking, "assistant-thinking"), 244)
        elseif
          b.type == "toolCall"
          and b.name == "edit"
          and completed[b.id]
          and not completed[b.id].isError
        then
          diff(b.arguments)
        elseif b.type == "toolCall" and expanded then
          local ok, custom =
            pcall(opts.renderTool, b.name, "renderCall", b.arguments, { expanded = expanded })
          local args = b.arguments or {}
          local detail = expanded and json.encode(args)
            or type(args) == "table" and (args.path or args.command or args.query or args.name)
          add(
            ok and type(custom) == "string" and custom
              or "  ↳ " .. b.name .. "  " .. clip(tostring(detail or ""), math.max(4, w - 12 - #b.name)),
            245
          )
        elseif b.type == "image" then
          add("[" .. b.mimeType .. "]", 245)
        end
      end
      if m.role == "assistant" and type(m.content) == "table" and not agentActive
          and m.stopReason ~= "aborted" and m.stopReason ~= "error" then
        for _, b in ipairs(m.content) do
          if b.type == "toolCall" and b.id and not completed[b.id] then
            log[#log + 1] = { tool = b.name or "tool", failed = true }
          end
        end
      end
      local noticeStart = #log + 1
      if m.stopReason == "aborted" then
        add("Cancelled", 245)
      elseif m.stopReason == "length" then
        add("Response stopped at the model output limit.", 203)
      elseif m.errorMessage then
        add(m.errorMessage, 203)
      end
      if m.role == "assistant" and (m.stopReason == "aborted" or m.stopReason == "error") then
        for i = noticeStart, #log do
          log[i].stopNotice = true
        end
      end
    end
    if
      cachedLog
      and cachedLog.w == w
      and cachedLog.h == h
      and cachedLog.messages == s.messages
      and cachedLog.count == #s.messages
      and cachedLog.active == agentActive
      and cachedLog.panel == panel
      and cachedLog.expanded == expanded
      and cachedLog.thinking == thinking
      and scroll <= cachedLog.scroll
      and not s.streamingMessage
    then
      log = cachedLog.lines
    else
      if panel then
        add(panel, 246)
      else
        -- Keep response boundaries intact when walking backward from the viewport.
        local groups, used = {}, 0
        if s.streamingMessage then
          render(s.streamingMessage)
        end
        for i = #s.messages, 1, -1 do
          if used + #log >= top + scroll and s.messages[i + 1] and s.messages[i + 1].role == "user"
              and not require("calls").continues(s.messages[i + 1]) then
            break
          end
          groups[#groups + 1] = log
          used = used + #log
          log = {}
          render(s.messages[i])
        end
        if used + #log == 0 and not s.streamingMessage then
          add("", 245)
          add("What would you like to build?", 81)
          if available >= 5 then
            add("", 245)
            add("/model   Select model", 252)
            add("/help    Browse commands", 245)
            add("Ctrl+J   New line", 245)
          end
        end
        -- Each contiguous batch of tool calls gets one summary, kept where the batch finished.
        local head = log
        log = {}
        local speaker, continuing = nil, false
        local batch = {}
        local function trimTrailingBlanks()
          while #log > 0 and blankLine(log[#log]) do
            log[#log] = nil
          end
        end
        local function spaceBeforeDivider()
          trimTrailingBlanks()
          if #log > 0 and not log[#log].heading then
            add("", 245)
          end
        end
        local function emitBatch(items)
          items = items or batch
          if #items == 0 then
            return
          end
          local text, failed = require("calls").summary(items)
          trimTrailingBlanks()
          for i, line in ipairs(wrap(clean(text), math.max(2, w - 10), true)) do
            add((i == 1 and "  ╰┈➤ " or "      ") .. line, failed and 203 or 245)
            log[#log].summary = true
          end
          batch = {}
        end
        local function afterSummary()
          return #log > 0 and log[#log].summary
        end
        local function finish(complete)
          continuing = false
          if speaker ~= "assistant" and #batch == 0 then
            return
          end
          if complete then
            emitBatch()
            if speaker == "assistant" then
              spaceBeforeDivider()
              add(("─"):rep(w - 4), 240)
              log[#log].divider = true
            end
          else
            -- Show completed calls now. A later iteration without intervening text
            -- updates this same line in place until the assistant writes again.
            local running, currentResults = false, 0
            if agentActive and not s.streamingMessage then
              for i = #s.messages, 1, -1 do
                local m = s.messages[i]
                if m.role == "toolResult" then
                  currentResults = currentResults + 1
                elseif m.role == "assistant" then
                  if m.stopReason ~= "aborted" and m.stopReason ~= "error" and type(m.content) == "table" then
                    local expected = 0
                    for _, block in ipairs(m.content) do
                      if block.type == "toolCall" then
                        expected = expected + 1
                      end
                    end
                    running = currentResults < expected
                  end
                  break
                elseif m.role == "user" then
                  break
                end
              end
            end
            if running then
              local previous = {}
              for i = 1, #batch - currentResults do
                previous[#previous + 1] = batch[i]
              end
              emitBatch(previous)
            else
              emitBatch()
            end
          end
          batch = {}
        end
        local function closeExisting()
          if #batch > 0 then
            emitBatch()
          end
        end
        local function append(group)
          for _, line in ipairs(group) do
            if line.speaker == "user" and line.continuation then
              closeExisting()
              if #log > 0 and not afterSummary() then
                add("", 245)
              end
              add("› You", 245)
              log[#log].heading = "user"
              continuing = true
            elseif line.speaker or line.tool then
              local who = line.speaker or "assistant"
              if line.startsText then
                closeExisting()
              end
              if continuing and who == "assistant" then
                continuing = false
                if #log > 0 and not afterSummary() then
                  add("", 245)
                end
                speaker = who
                add("✎ Bald Puppy", 81)
                log[#log].heading = who
              elseif who == "user" or speaker ~= who then
                finish(true)
                if #log > 0 and not afterSummary() then
                  add("", 245)
                end
                speaker = who
                add(who == "user" and "› You" or "✎ Bald Puppy", who == "user" and 245 or 81)
                log[#log].heading = who
              end
              if line.tool then
                batch[#batch + 1] = line
              end
            else
              if (line.prose or line.stopNotice) and #batch > 0 then
                emitBatch()
              end
              if afterSummary() and blankLine(line) then
                -- Keep the text under a summary attached to it.
              else
                log[#log + 1] = line
              end
            end
          end
          -- The first line of a compacted message is its user heading.
          for _, item in ipairs(group[1] and group[1].carriedCalls or {}) do
            batch[#batch + 1] = item
            if item.endBatch then
              emitBatch()
            end
          end
        end
        append(head)
        for i = #groups, 1, -1 do
          append(groups[i])
        end
        finish(not agentActive and not s.streamingMessage)
      end
      cachedLog = not s.streamingMessage
          and {
            w = w,
            h = h,
            lines = log,
            messages = s.messages,
            count = #s.messages,
            panel = panel,
            active = agentActive,
            expanded = expanded,
            thinking = thinking,
            scroll = scroll,
          }
        or nil
    end
    scroll = math.min(scroll, math.max(0, #log - available))
    local first = math.max(1, #log - available + 1 - scroll)
    -- Avoid a stray tail of an older reply above a complete message on mobile.
    if not panel and scroll == 0 and first > 1 and available >= 6 then
      for j = first, math.min(first + 3, #log) do
        if log[j].heading then
          first = j
          break
        end
      end
    end
    if question then
      local lines = wrap(clean(question.title), w - 4, true)
      local show = math.min(#lines, math.max(0, available - 1))
      question.scroll = math.min(question.scroll or 0, #lines - show)
      if #lines > show then
        place(rows - 1, " PgUp/PgDn Read   Esc Cancel", 245)
      end
      for i = 1, show do
        place(offset + i, "  " .. lines[i + question.scroll], 81)
      end
      local count = available - show
      local first = math.max(1, question.index - count + 1)
      for j = first, math.min(#question.items, first + count - 1) do
        local chosen = j == question.index
        place(
          offset + show + 1 + j - first,
          (chosen and "  ❯ " or "    ") .. question.items[j],
          chosen and 114 or 252
        )
      end
      place(top - 1, "  " .. (question.items[question.index] or ""), 245)
    elseif menu or palette or login then
      local list = menu and menu.items or choices()
      local selected = menu and menu.index or index
      local title = login and ("API key · " .. login)
        or menu and (menu.command and descriptions[menu.command:sub(2)] or "Select model")
        or "Commands"
      if available > 0 then
        place(offset + 1, "  " .. title .. (login and "" or "   " .. #list), 81)
      end
      if not login then
        local count = math.max(1, available - 1)
        local from = math.max(1, selected - count + 1)
        if #list == 0 and available > 1 then
          place(offset + 2, "  No matches", 245)
        end
        for j = from, math.min(#list, from + count - 1) do
          local item = list[j]
          local row = offset + 2 + (j - from)
          local label, desc
          if menu then
            label = item.label or item.id
            desc = item.description or (not item.label and item.provider) or ""
          else
            local key = item:sub(2)
            label = item
            desc = opts.descriptions[item]
              or descriptions[key]
              or (opts.resources.commands[item] or {}).description
              or ""
          end
          if row < top - 1 then
            local selectedRow = j == selected
            local suffix = desc and desc ~= "" and desc ~= label and desc or ""
            local name = ("%-12s"):format(label)
            local text = name .. "  " .. suffix
            if menu and not item.label then
              text = label .. "  ·  " .. item.provider
            end
            place(row, (selectedRow and "  ❯ " or "    ") .. text, selectedRow and 81 or 252)
            if selectedRow then
              local detail = menu and not item.label and item.provider .. "/" .. item.id
                or suffix ~= "" and suffix
                or label
              place(top - 1, "  " .. detail, 245)
            end
          end
        end
      end
    else
      for i = 1, available do
        local line = log[first + i - 1]
        if line then
          if line[3] then
            raw(offset + i, "  " .. color(line[2]) .. line[1])
          else
            place(offset + i, "  " .. line[1], line[2])
          end
        end
      end
    end
    local output = { "\27[?25l" }
    for i = 1, rows do
      local value = frame[i] or ""
      frame[i] = value
      if value ~= lastFrame[i] then
        output[#output + 1] = location(i, 1) .. reset .. "\27[2K" .. value
      end
    end
    lastFrame = frame
    if #output == 1 and not force then
      return
    end
    if not running or question then
      output[#output + 1] = location(top + cursorRow, pad + 4 + x) .. "\27[?25h"
    end
    -- Commit changed rows together on terminals supporting synchronized updates.
    io.write("\27[?2026h" .. table.concat(output) .. "\27[?2026l")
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
    if text:match("^/calls$") or text:match("^/calls%s") then
      panel = require("calls").inspect(s.messages, text:match("^/calls%s*(.-)%s*$"))
      notice = "PgUp/PgDn · Esc close"
      scroll = math.huge
      return
    end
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
    if text == "/help" then
      palette, index = true, 1
      return
    end
    if text == "/motion" then
      motion = not motion
      notice = motion and "Motion enabled" or "Motion disabled"
      return
    end
    if text == "/skills" and #opts.resources.skills > 0 then
      local all = {}
      for _, item in ipairs(opts.resources.skills) do
        all[#all + 1] = { label = item.name, description = item.description, provider = item.name, id = "" }
      end
      table.sort(all, function(a, b)
        return a.label < b.label
      end)
      menu = { command = text, all = all }
      filter("")
      return
    end
    if text == "/ask" then
      setInput("/ask ")
      return
    end
    if text == "/search" then
      setInput("/search ")
      return
    end
    if text == "/connect" then
      text = "/login"
    end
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
      palette = false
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
    since, lastText = clock(1), 0
    running, status, notice = true, "Working", ""
    draw(true)
    local ok, message = pcall(run, text, attachments)
    running, agentActive = false, false
    if ok and text:match("^/fork%s") and type(message) == "string" then
      setInput(message)
      message = "Fork created"
    end
    notice = ok and (message or notice) or tostring(message)
    local latest = s.messages[#s.messages]
    if latest and latest.errorMessage and notice == latest.errorMessage then
      notice = ""
    end
    if type(notice) == "string" and (notice:find("\n") or #notice >= oldWidth) then
      panel, notice = notice, "PgUp/PgDn · Esc close"
      scroll = math.max(0, #wrap(clean(panel), math.max(4, oldWidth - 9)) + 1)
    end
  end
  local function key(ch)
    if question then
      if question.done then
        return
      end
      if ch:match("^\27%[<") then
        return
      end
      local q = question
      if ch == "\27" or ch == "\3" then
        q.done = true
        app:abort()
      elseif ch == "\27[5~" or ch == "\27[6~" then
        q.scroll = math.max(0, (q.scroll or 0) + (ch == "\27[5~" and -1 or 1))
      elseif ch == "\27[A" or ch == "\27[B" or ch == "\t" then
        q.index = (q.index - 1 + (ch == "\27[A" and -1 or 1)) % #q.items + 1
      elseif ch == "\r" then
        if q.index < #q.items or input:find("%S") then
          q.answer = q.index < #q.items and q.items[q.index] or input
          q.done = true
        end
      elseif ch == "\127" or ch == "\8" then
        setInput(input:sub(1, previous(input, #input + 1) - 1))
      elseif ch:byte() >= 32 and ch:byte() ~= 127 then
        q.index = #q.items
        insert(ch)
      end
      return
    end
    local button = ch:match("^\27%[<(%d+);")
    if button then
      if not menu and not login and not palette and ch:sub(-1) == "M" then
        scroll = math.max(0, scroll + (button == "64" and 3 or button == "65" and -3 or 0))
      end
      return
    end
    if not login and not menu then
      if ch == "\16" then
        palette, index = not palette, 1
        dismissed = not palette and input or nil
        return
      end
      if palette then
        local list = choices()
        if ch == "\27" then
          palette, dismissed = false, input
          return
        end
        if ch == "\27[A" or ch == "\27[B" then
          if #list > 0 then
            index = (index - 1 + (ch == "\27[A" and -1 or 1)) % #list + 1
          end
          return
        end
        if (ch == "\t" or ch == "\r") and list[index] then
          local word = list[index]
          palette, dismissed = false, word
          local complete = input == word
          setInput(word)
          if not complete or ch == "\t" then
            return
          end
        end
      end
    end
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
      if ch == "\27" or ch == "\3" then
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
            if command == "/skills" then
              setInput("/skill:" .. item.provider .. " ")
            else
              submit(command .. " " .. item.provider)
            end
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
      if panel then
        panel, scroll = nil, 0
        return
      end
      if running then
        app:abort()
        if opts.searchSignal then
          opts.searchSignal.aborted = true
        end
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
    elseif ch == "\14" then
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
        if question then
          question.index = #question.items
        end
        pasting = false
      else
        local ch = pending:sub(1, 1)
        if ch == "\27" then
          if #pending == 1 then
            pending = pending .. (keys(15) or "")
          end
          if pending:sub(2, 2) == "[" then
            ch = pending:match("^\27%[[<%d;?]*[A-Za-z~]")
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
          local old = input
          key(ch)
          if question and question.done then
            break
          end
          if old ~= input and not question and not menu and not login and input ~= dismissed then
            if input ~= "" or old ~= "/help" then
              palette = input:match("^/%S*$") ~= nil
            end
            dismissed, index = nil, 1
          end
        end
      end
    end
    draw(data ~= "")
  end
  opts.ask = function(a, signal)
    local saved, pos, open = input, cur, palette
    local q = { title = a.question, items = {}, index = 1 }
    for _, option in ipairs(a.options or {}) do
      q.items[#q.items + 1] = option
    end
    q.items[#q.items + 1] = "Custom answer…"
    question, palette = q, false
    setInput("")
    local ok, err = pcall(function()
      draw(true)
      while not q.done and not quit and not signal.aborted do
        poll(100)
      end
    end)
    question, input, cur, palette = nil, saved, pos, open
    if not ok then
      error(err, 0)
    end
    return assert(q.answer, "Question cancelled")
  end
  app.options.poll = function()
    poll(0)
  end
  opts.paint = function(e)
    if e.type == "agent_start" then
      agentActive, activity = true, clock(1)
    elseif e.type == "agent_end" then
      agentActive, activity = false, clock(1)
    elseif e.type == "tool_execution_start" then
      status, lastText, since = e.toolName, 0, clock(1)
    elseif e.type == "message_update" and e.assistantMessageEvent.type == "text_delta" then
      lastText = clock(1)
    elseif e.type == "tool_execution_end" then
      status = "Thinking"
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
    poll(motion and 90 or 250)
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
  io.write("\27[?1049h\27[?2004h\27[?1000h\27[?1006h")
  local ok, why = pcall(ui, ...)
  C.tcsetattr(0, 0, saved)
  io.write("\27[?2026l\27[0m\27[?25h\27[?1006l\27[?1000l\27[?2004l\27[?1049l")
  io.flush()
  if not ok then
    error(why, 0)
  end
end
return M
