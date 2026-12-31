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
-- Adapted from toZyn/burpy-cli banner, glass and screen layout (Apache-2.0).
local mascot = require("mascot")
local rgb = not os.getenv("NO_COLOR")
local motion = not os.getenv("NO_MOTION") and not os.getenv("BALD_PUPPY_NO_MOTION")
local reset = rgb and "\27[48;2;39;41;43m\27[38;2;232;235;231m" or ""
local function color(n)
  if not rgb then
    return ""
  end
  local tone = n == 81 and "195;215;169"
    or n == 114 and "137;174;115"
    or n == 203 and "255;155;145"
    or n and n >= 244 and n <= 248 and "169;175;173"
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
  connect = "Conectar proveedor",
  motion = "Alternar animaciones",
  help = "Ver comandos",
  login = "Conectar proveedor",
  logout = "Desconectar proveedor",
  model = "Seleccionar modelo",
  new = "Nueva sesión",
  resume = "Reanudar sesión",
  settings = "Preferencias",
  compact = "Resumir contexto",
  tree = "Explorar ramas",
  quit = "Salir",
  reload = "Recargar recursos",
  trust = "Confianza del proyecto",
  hotkeys = "Atajos de teclado",
  export = "Exportar sesión",
  import = "Importar sesión",
  copy = "Copiar respuesta",
  session = "Datos de sesión",
  thinking = "Nivel de razonamiento",
  name = "Nombrar sesión",
  fork = "Crear rama",
  clone = "Duplicar sesión",
  share = "Compartir sesión",
  bug = "Informar de un error",
  changelog = "Cambios",
  ["scoped-models"] = "Limitar modelos",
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
  local epoch = clock(1)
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
    return list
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
    local pad = cols >= 40 and 2 or 1
    local margin = rows >= 18 and 2 or 1
    local w = cols - pad * 2 - 1
    local h = rows - margin - 1
    local phase = motion and math.floor((now - epoch) / 64) or 1
    local function raw(i, text)
      frame[i] = (" "):rep(pad) .. text .. reset
    end
    local function clip(text, n)
      return wrap(clean(text), n or w)[1]
    end
    local function place(i, text, c)
      raw(i, color(c) .. clip(text))
    end
    local modelName = opts.pendingModel and "Sin modelo" or s.model or "Sin modelo"
    local provider = opts.pendingModel and "Sin conexión" or opts.provider or "Sin conexión"
    local title = "Bald Puppy 1.12.0"
    local state = running
        and (now - lastText < 500 and "typing" or status == "Thinking" and "thinking" or status == "Working" and "thinking" or "typing")
      or now - activity > 30000 and "sleep"
      or "idle"
    local header = 0
    if h >= 7 then
      header = 1
      if menu or login then
        place(margin + 1, " Bald Puppy", 81)
      elseif w < 24 or h < 12 then
        place(margin + 1, title .. " · " .. modelName, 81)
      else
        local small = w < 76 or h < 31
        local art = mascot(small, state, phase, rgb)
        header = #art
        local right = w - (small and 14 or 30)
        local path = clean(opts.resources.cwd)
        if #wrap(path, right) > 1 then
          local start, used = #path + 1, 1
          while start > 1 do
            local j = previous(path, start)
            used = used + width(path:sub(j, start - 1))
            if used > right then
              break
            end
            start = j
          end
          path = "…" .. path:sub(start)
        end
        local info = { title, modelName, provider, "Ideas que avanzan." }
        if not small then
          table.insert(info, "/help · Comandos")
        end
        table.insert(info, path)
        for i, line in ipairs(art) do
          raw(margin + i, line .. reset .. "  " .. color(i == 1 and 81 or 245) .. clip(info[i] or "", right))
        end
      end
    end
    local offset = margin + header
    local top = rows - 4
    local available = math.max(0, top - offset - 2)
    local rule = rail(w, phase)
    raw(top, rule)
    raw(top + 2, rule)
    local value = menu and menu.query or login and ("•"):rep(#input) or input:gsub("\n", "↵")
    local cursor = menu and #value + 1 or login and #value + 1 or #input:sub(1, cur - 1):gsub("\n", "↵") + 1
    local start, x = cursor, 0
    while start > 1 do
      local j = previous(value, start)
      local n = width(value:sub(j, start - 1))
      if x + n >= w - 4 then
        break
      end
      x, start = x + n, j
    end
    local hint = login and "API key…" or menu and "Filtrar…" or "Escribe un mensaje…"
    raw(
      top + 1,
      color(114)
        .. " ❯ "
        .. color(value == "" and 81 or 252)
        .. clip(value == "" and hint or value:sub(start), w - 4)
    )
    local entryCount = #app.sessionManager:getEntries()
    if statLog ~= s.messages or statCount ~= #s.messages or statEntries ~= entryCount then
      statEntries = entryCount
      stat = opts.runtime.command({ type = "get_session_stats" })
      statLog, statCount = s.messages, #s.messages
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
    local details = limit and limit > 0 and ("%d / %d (%.1f%%)"):format(count, limit, 100 * count / limit)
      or modelName
    if w >= 64 then
      details = modelName .. " · " .. details .. " · " .. (stat.sessionId or ""):sub(1, 8)
    end
    if opts.pendingModel then
      details = "Sin conexión"
    end
    if not menu and not login then
      place(rows - 1, " " .. details, 245)
    end
    local statuses = {}
    for _, v in pairs(opts.statuses or {}) do
      table.insert(statuses, v)
    end
    local summary = notice ~= "" and notice or table.concat(statuses, " ")
    if running then
      local spin = motion and ({ "◐", "◓", "◑", "◒" })[phase % 4 + 1] or "●"
      local label = state == "thinking" and "Pensando"
        or now - lastText < 500 and "Escribiendo"
        or "Herramienta · " .. status
      summary = ("%s %s · %d s · Esc cancela"):format(spin, label, (now - since) / 1000)
    end
    place(top - 1, "  " .. (menu and "" or summary), 245)
    local log = {}
    local function add(text, c)
      for _, line in ipairs(wrap(clean(text), w - 4)) do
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
      local code = false
      for line in (clean(body) .. "\n"):gmatch("([^\n]*)\n") do
        local language = line:match("^%s*```(%S*)")
        if language then
          if language == "" then
            language = "text"
          end
          add(
            code and ("─"):rep(w - 4)
              or "─ " .. language .. " " .. ("─"):rep(math.max(0, w - 7 - #language)),
            245
          )
          code = not code
        elseif code then
          add(line, 252)
        else
          local heading = line:match("^#+%s+(.+)")
          line = (heading or line)
            :gsub("^>%s?", "│ ")
            :gsub("^(%s*)[-*+] %[[xX]%] ", "%1✓ ")
            :gsub("^(%s*)[-*+] %[ %] ", "%1○ ")
            :gsub("^(%s*)[-*+] ", "%1• ")
          if line:match("^%-%-%-+$") then
            line = ("─"):rep(w - 4)
          end
          local firstLine = #log + 1
          add(line, heading and 81 or 252)
          for i = firstLine, #log do
            local row = log[i]
            local function style(pattern, seq)
              row[1] = row[1]:gsub(pattern, function(t)
                return rgb and seq .. t .. "\27[0m" .. reset .. color(row[2]) or t
              end)
            end
            style("%*%*([^*]+)%*%*", "\27[1m")
            style("`([^`]+)`", color(81))
            row[3] = true
          end
        end
      end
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
        add("› Tú", 245)
      elseif m.role == "assistant" then
        add("● Bald Puppy", 81)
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
          if m.role == "assistant" then
            richText(body)
          else
            add(body, m.role == "toolResult" and 246 or 252)
          end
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
    if not force and not running and cachedLog and cachedLog.w == w and cachedLog.h == h then
      log = cachedLog.lines
    else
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
      if used + #log == 0 and not s.streamingMessage then
        add("", 245)
        add("¿Qué vamos a construir?", 81)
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
      cachedLog = not running and { w = w, h = h, lines = log } or nil
    end
    scroll = math.min(scroll, math.max(0, #log - available))
    local first = math.max(1, #log - available + 1 - scroll)
    if menu or palette or login then
      local list = menu and menu.items or choices()
      local selected = menu and menu.index or index
      local title = login and ("API key · " .. login)
        or menu and (menu.command or "Seleccionar modelo")
        or "Comandos"
      if available > 0 then
        place(offset + 1, "  " .. title, 81)
      end
      if not login then
        local count = math.max(1, math.floor((available - 2) / 2))
        local from = math.max(1, selected - count + 1)
        if #list == 0 and available > 1 then
          place(offset + 2, "  Sin coincidencias", 245)
        end
        for j = from, math.min(#list, from + count - 1) do
          local item = list[j]
          local row = offset + 2 + (j - from) * 2
          local label, desc
          if menu then
            label = item.label or item.id
            desc = item.description or item.provider
          else
            local key = item:sub(2)
            label = ("%-9s %s"):format(item, opts.descriptions[item] or descriptions[key] or "")
            desc = "Uso: " .. item
          end
          if row < top - 1 then
            place(row, (j == selected and "  ❯ " or "    ") .. label, j == selected and 81 or 252)
          end
          if row + 1 < top - 1 then
            place(row + 1, "    " .. desc, 245)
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
    if not running then
      output[#output + 1] = location(top + 1, pad + 4 + x) .. "\27[?25h"
    end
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
    if text == "/help" then
      palette, index = true, 1
      return
    end
    if text == "/motion" then
      motion = not motion
      notice = motion and "Animaciones activadas" or "Animaciones desactivadas"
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
    running = false
    if ok and text:match("^/fork%s") and type(message) == "string" then
      setInput(message)
      message = "Fork created"
    end
    notice = ok and (message or notice) or tostring(message)
    if type(notice) == "string" and (notice:find("\n") or #notice >= oldWidth) then
      panel, notice = notice, "PgUp/PgDn · Esc close"
      scroll = math.max(0, #wrap(clean(panel), math.max(4, oldWidth - 9)) + 1)
    end
  end
  local function key(ch)
    activity = clock(1)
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
          if old ~= input and not menu and not login and input ~= dismissed then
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
  app.options.poll = function()
    poll(0)
  end
  opts.paint = function(e)
    if e.type == "tool_execution_start" then
      status, lastText, since = e.toolName, 0, clock(1)
    elseif e.type == "message_update" then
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
    poll(motion and 64 or 200)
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
  io.write("\27[0m\27[?25h\27[?1006l\27[?1000l\27[?2004l\27[?1049l")
  io.flush()
  if not ok then
    error(why, 0)
  end
end
return M
