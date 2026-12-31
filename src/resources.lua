local json = require("cjson.safe")
local ffi = require("ffi")
ffi.cdef([[char *getcwd(char *buf,unsigned long size);]])
local M = {}
function M.read(path)
  local f = io.open(path, "rb")
  if not f then
    return
  end
  local data = f:read("*a")
  f:close()
  return data
end
local function root()
  return os.getenv("PI_CODING_AGENT_DIR") or (os.getenv("HOME") or ".") .. "/.pi-lua/agent"
end
M.root = root
function M.quote(value)
  return "'" .. value:gsub("'", "'\\''") .. "'"
end
local function cwd()
  local b = ffi.new("char[4096]")
  assert(ffi.C.getcwd(b, 4096) ~= nil)
  return ffi.string(b)
end
local function preferences()
  local path = root() .. "/preferences.json"
  local raw = M.read(path)
  return raw and assert(json.decode(raw)) or {}, path
end
function M.preference(key, value)
  local data, path = preferences()
  if value == nil then
    return data[key]
  end
  assert(os.execute("umask 077; mkdir -p -- " .. M.quote(root())) == 0)
  data[key] = value
  ffi.cdef([[int mkstemp(char *);]])
  local write = require("posix")
  local temp = ffi.new("char[?]", #path + 9, path .. ".XXXXXX")
  local fd = ffi.C.mkstemp(temp)
  assert(fd >= 0, "Cannot create preferences")
  local ok = write(fd, assert(json.encode(data))) and ffi.C.fsync(fd) == 0
  local file = ffi.string(temp)
  if ffi.C.close(fd) ~= 0 or not ok or not os.rename(file, path) then
    os.remove(file)
    error("Cannot save preferences")
  end
end
function M.trust(value)
  local projects = M.preference("projects") or {}
  if value ~= nil then
    projects[cwd()] = value
    M.preference("projects", projects)
  end
  return projects[cwd()] == true
end
function M.settings(trust)
  local opts = {}
  local function merge(path)
    local raw = M.read(path)
    if not raw then
      return
    end
    local data = assert(json.decode(raw))
    for k, v in pairs(data) do
      if type(v) == "table" and type(opts[k]) == "table" and #v == 0 then
        for field, value in pairs(v) do
          opts[k][field] = value
        end
      else
        opts[k] = v
      end
    end
  end
  merge(root() .. "/settings.json")
  if trust then
    merge(".pi/settings.json")
  end
  return opts
end
function M.arguments(input)
  local args, word, quote = {}, nil, nil
  local i, mark = 1, 0
  while i <= #input do
    local c = input:sub(i, i)
    if quote then
      if c == "\\" and input:sub(i + 1, i + 1) == quote then
        word = word .. quote
        i = i + 1
      elseif c == quote then
        quote = nil
      else
        word = word .. c
      end
    elseif not word and (c == '"' or c == "'") then
      word, quote, mark = "", c, i
    elseif c:match("%s") then
      if word then
        table.insert(args, word)
        word = nil
      end
    else
      word = (word or "") .. c
    end
    if quote and i == #input then
      word, quote, i = quote, nil, mark
    end
    i = i + 1
  end
  if word then
    table.insert(args, word)
  end
  return args
end
function M.expand(body, input)
  local args = M.arguments(input)
  local all = table.concat(args, " ")
  local parts, i = {}, 1
  local function value(k)
    return (k == "@" or k == "ARGUMENTS") and all or args[tonumber(k)]
  end
  while i <= #body do
    local pos = body:find("$", i, true)
    if not pos then
      parts[#parts + 1] = body:sub(i)
      break
    end
    parts[#parts + 1] = body:sub(i, pos - 1)
    local rest = body:sub(pos + 1)
    local key, default, stop = rest:match("^{([%w@]+):%-([^}]*)}()")
    local start, count, finish = rest:match("^{@:(%d+):?(%d*)}()")
    local simple = rest:match("^ARGUMENTS") or rest:match("^@") or rest:match("^%d+")
    if key and (tonumber(key) or key == "ARGUMENTS" or key == "@") then
      local v = value(key)
      parts[#parts + 1] = (v and v ~= "") and v or default
      i = pos + stop
    elseif start then
      local from = math.max(1, tonumber(start))
      local to = math.min(#args, from + (tonumber(count) or #args) - 1)
      parts[#parts + 1] = table.concat(args, " ", from, to)
      i = pos + finish
    elseif simple then
      parts[#parts + 1] = value(simple) or ""
      i = pos + 1 + #simple
    else
      parts[#parts + 1] = "$"
      i = pos + 1
    end
  end
  return table.concat(parts)
end
local function loadMarkdown(path, kind)
  local raw = assert(M.read(path), "Missing " .. path):gsub("\r\n", "\n")
  local meta, body = raw:match("^%-%-%-\n(.-)\n%-%-%-\n(.*)$")
  meta = "\n" .. (meta or "")
  local desc = meta:match("\ndescription:%s*([^\n]+)")
  if desc and desc:match("^[>|]") then
    desc = (meta:match("\ndescription:[^\n]*\n(.*)") or ""):match("^(.-)\n%S")
      or meta:match("\ndescription:[^\n]*\n(.*)")
    if desc then
      desc = desc:gsub("%s+", " ")
    end
  end
  local name = path:match("([^/]+)%.md$")
  if kind == "skill" then
    name = meta:match("\nname:%s*[\"']?([%w_.%-]+)") or path:match("([^/]+)/SKILL.md$")
  end
  return { path = path, body = body or raw, name = name, description = desc or name, source = kind }
end
local function discover(dir, pattern, depth)
  local probe = io.open(dir, "r")
  if not probe then
    return {}
  end
  probe:close()
  local cmd = "find '"
    .. dir:gsub("'", "'\\''")
    .. "' -maxdepth "
    .. depth
    .. " -type f -name '"
    .. pattern
    .. "' -print0 2>/dev/null"
  local f = assert(io.popen(cmd))
  local list = {}
  for path in f:read("*a"):gmatch("[^%z]+") do
    list[#list + 1] = path
  end
  f:close()
  table.sort(list)
  return list
end
function M.load(opts)
  local resources = { commands = {}, context = {}, skills = {}, cwd = cwd(), servers = {}, extensions = {} }
  local dirs = { root() }
  if opts.trust then
    dirs[#dirs + 1] = resources.cwd .. "/.pi"
  end
  local function add(path, kind)
    local item = loadMarkdown(path, kind)
    assert(item.name, "Unknown resource name")
    local key = "/" .. (kind == "skill" and "skill:" or "") .. item.name
    if resources.commands[key] and kind == "skill" then
      for i, old in ipairs(resources.skills) do
        if old.name == item.name then
          table.remove(resources.skills, i)
          break
        end
      end
    end
    resources.commands[key] = item
    if kind == "skill" then
      resources.skills[#resources.skills + 1] = item
    end
  end
  local function standardSkills(base)
    if opts.noSkills then
      return
    end
    for _, folder in ipairs({ ".claude/skills", ".agents/skills" }) do
      for _, path in ipairs(discover(base .. "/" .. folder, "SKILL.md", 8)) do
        add(path, "skill")
      end
    end
  end
  if os.getenv("HOME") then
    standardSkills(os.getenv("HOME"))
  end
  for _, dir in ipairs(dirs) do
    if dir ~= root() then
      standardSkills(resources.cwd)
    end
    if not opts.noExtensions then
      local base = dir .. "/extensions"
      for _, path in ipairs(discover(base, "*.lua", 2)) do
        local relative = path:sub(#base + 2)
        if not relative:find("/", 1, true) or relative:match("^[^/]+/init%.lua$") then
          table.insert(resources.extensions, path)
        end
      end
    end
    local mcp = M.read(dir .. "/mcp.json")
    if mcp and opts.tools ~= "" then
      local config = assert(json.decode(mcp))
      for name, cfg in pairs(config.mcpServers or config.servers or {}) do
        resources.servers[name] = cfg
      end
    end
    if not opts.noPrompts then
      for _, path in ipairs(discover(dir .. "/prompts", "*.md", 1)) do
        add(path, "prompt")
      end
    end
    if not opts.noSkills then
      for _, path in ipairs(discover(dir .. "/skills", "SKILL.md", 8)) do
        add(path, "skill")
      end
    end
  end
  for _, path in ipairs(opts.promptPaths or {}) do
    add(path, "prompt")
  end
  for _, path in ipairs(opts.skillPaths or {}) do
    add(path, "skill")
  end
  local function context(dir)
    for _, name in ipairs({ "AGENTS.md", "CLAUDE.md" }) do
      local path = dir .. "/" .. name
      local body = M.read(path)
      if body then
        table.insert(resources.context, { path = path, body = body })
        return
      end
    end
  end
  if not opts.noContext then
    context(root())
    if opts.trust then
      local path = ""
      for component in resources.cwd:gmatch("[^/]+") do
        path = path .. "/" .. component
        context(path)
      end
    end
  end
  return resources
end
local snippets = {
  read = "Read file contents",
  bash = "Execute bash commands (ls, grep, find, etc.)",
  edit = "Make precise file edits with exact text replacement, including multiple disjoint edits in one call",
  write = "Create or overwrite files",
  find = "Find files by glob pattern (respects .gitignore)",
  grep = "Search file contents for patterns (respects .gitignore)",
  ls = "List directory contents",
}
function M.system(opts, tools, res)
  local parts = {}
  local function section(name, text)
    if text and #text > 0 then
      parts[#parts + 1] = "<" .. name .. ">\n" .. text .. "\n</" .. name .. ">"
    end
  end
  parts[1] = opts["system-prompt"]
    or "You are a coding assistant running inside Bald Puppy, a coding agent harness. Help users inspect files, run commands, and modify code. Respond in English unless the user requests another language. Keep private reasoning out of replies."
  if not opts["system-prompt"] then
    local available, names = {}, {}
    for _, t in ipairs(tools) do
      available[t.name] = true
      names[#names + 1] = "- " .. t.name .. ": " .. (snippets[t.name] or t.description)
    end
    section(
      "tools",
      (#names > 0 and table.concat(names, "\n") or "(none)") .. "\n\nAdditional tools may be available."
    )
    local rules = {}
    if available.ask_user then
      rules[#rules + 1] =
        "When asked to ask a question, or when a user decision is needed, call ask_user immediately with a clear question and 2–5 meaningful options. Do not just list the choices in chat. Never request secrets."
    end
    if available.web_search then
      rules[#rules + 1] =
        "Use web_search for current public information. Cite relevant URLs. If searches fail, say so once and stop. Never loop over the same query."
    end
    if available.bash and not (available.find or available.ls or available.grep) then
      rules[#rules + 1] = "Use bash for file operations like ls, rg, find"
    end
    if available.read then
      rules[#rules + 1] = "Use read to examine files instead of cat or sed."
    end
    if available.edit then
      rules[#rules + 1] = "Use edit for targeted changes. Batch changes to one file in a single call."
    end
    if available.write then
      rules[#rules + 1] = "Use write only for new files or complete rewrites."
    end
    rules[#rules + 1] = "Be concise in your responses"
    rules[#rules + 1] = "Show file paths clearly when working with files"
    section("rules", "- " .. table.concat(rules, "\n- "))
  end
  section("addendum", opts["append-system-prompt"])
  local files = {}
  for _, item in ipairs(res.context) do
    files[#files + 1] = ('<project_instructions path="%s">\n%s\n</project_instructions>'):format(
      item.path,
      item.body
    )
  end
  if #files > 0 then
    section(
      "project_context",
      "Project-specific instructions and guidelines:\n\n" .. table.concat(files, "\n\n")
    )
  end
  local skills = {}
  for _, item in ipairs(res.skills) do
    skills[#skills + 1] = item.name .. ": " .. item.description .. " (" .. item.path .. ")"
  end
  if #skills > 0 then
    table.insert(
      skills,
      1,
      "When a task matches a skill, load its instructions with load_skill or read before acting. Resolve relative paths from its directory."
    )
  end
  section("skills", table.concat(skills, "\n"))
  local model = require("models").get(opts.provider, opts.model)
  local name = model and model.name or opts.model
  section(
    "model",
    "You are powered by the model "
      .. name
      .. " ("
      .. (name ~= opts.model and "id: " .. opts.model .. ", " or "")
      .. "provider: "
      .. opts.provider
      .. ")."
  )
  section("cwd", res.cwd)
  return table.concat(parts, "\n\n")
end
function M.transform(text, res)
  local key, args = text:match("^(/[^%s]+)%s*(.*)")
  local item = res.commands[key]
  if not item then
    return text
  end
  if item.source == "skill" then
    return ('<skill name="%s" location="%s">\n%s\n</skill>\n\n%s'):format(
      item.name,
      item.path,
      item.body,
      args
    )
  end
  return M.expand(item.body, args)
end
return M
