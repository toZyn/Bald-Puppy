local wire = require("wire")
local ffi = require("ffi")
require("posix")
local json = require("cjson.safe")
local clock = require("clock")
ffi.cdef([[
int flock(int fd,int how);
char *getcwd(char *buf,unsigned long size);
]])
local function id()
  local f = assert(io.open("/proc/sys/kernel/random/uuid"))
  local value = f:read()
  f:close()
  return value
end
local function now()
  local ms = clock()
  return os.date("!%Y-%m-%dT%H:%M:%S", math.floor(ms / 1000)) .. (".%03dZ"):format(ms % 1000)
end
local function directory(cwd)
  local root = os.getenv("PI_CODING_AGENT_DIR") or assert(os.getenv("HOME")) .. "/.pi-lua/agent"
  local dir = root .. "/sessions/--" .. cwd:sub(2):gsub("[/:]", "-") .. "--"
  local quoted = "'" .. dir:gsub("'", "'\\''") .. "'"
  assert(os.execute("umask 077; mkdir -p -- " .. quoted) == 0, "Cannot create session directory")
  return dir, quoted
end
local function open(path, resume, parentSession)
  local buf = ffi.new("char[4096]")
  assert(ffi.C.getcwd(buf, 4096) ~= nil, "Cannot resolve working directory")
  local cwd = ffi.string(buf)
  local header =
    { parentSession = parentSession, type = "session", version = 3, cwd = cwd, id = id(), timestamp = now() }
  if path == nil then
    local dir, quoted = directory(cwd)
    if resume then
      local listing = assert(io.popen("ls -1t -- " .. quoted))
      for name in listing:lines() do
        if name:match("^[%w._%-]+%.jsonl$") then
          path = dir .. "/" .. name
          break
        end
      end
      listing:close()
    end
    path = path or dir .. "/" .. header.timestamp:gsub(":", "-") .. "_" .. header.id .. ".jsonl"
  end
  local fd
  if path then
    fd = ffi.C.open(path, bit.bor(2, 64, 1024, 131072, 524288), ffi.new("int", 384))
    assert(fd >= 0, "Cannot open session " .. path)
  end
  local function close()
    if fd then
      ffi.C.close(fd)
      fd = nil
    end
  end
  if fd and ffi.C.flock(fd, 6) ~= 0 then
    close()
    error("Session already in use")
  end
  local entries, byId, labels = {}, {}, {}
  local session = { path = path, entries = entries, close = close }
  local function append(entry)
    if not path then
      return
    end
    local line = wire.encode(entry) .. "\n"
    if not fd or not require("posix")(fd, line) or ffi.C.fsync(fd) ~= 0 then
      close()
      error("Session write failed")
    end
  end
  local function index(row)
    if row.type == "custom_message" then
      row.message = {
        role = "custom",
        customType = row.customType,
        content = row.content,
        display = row.display,
        details = row.details,
        timestamp = row.timestamp,
      }
    end
    assert(row.id and not byId[row.id], "Invalid session entry id")
    assert(row.parentId == json.null or byId[row.parentId], "Missing session parent")
    assert(
      row.type == "message"
        or row.type == "compaction"
        or row.type == "model_change"
        or row.type == "thinking_level_change"
        or row.type == "session_info"
        or row.type == "usage"
        or row.type == "custom_message"
        or row.type == "label"
        or row.type == "custom",
      "Unsupported entry " .. tostring(row.type)
    )
    if row.type == "session_info" then
      session.name = row.name
    end
    if row.type == "label" then
      labels[row.targetId] = row.label
    end
    byId[row.id] = row
    entries[#entries + 1] = row
    session.leafId = row.id
  end
  local function load()
    if not fd then
      return
    end
    local file = assert(io.open("/proc/self/fd/" .. fd, "r"))
    local n = 0
    for line in file:lines() do
      local row = assert(json.decode(line))
      if n == 0 then
        assert(row.type == "session" and row.version == 3 and row.cwd == cwd, "Incompatible session or cwd")
        header = row
      else
        index(row)
      end
      n = n + 1
    end
    if n > 0 then
      file:seek("end", -1)
      assert(file:read(1) == "\n", "Incomplete last session record")
    end
    file:close()
    if n == 0 then
      append(header)
    end
  end
  local function history()
    local tail, history = {}, {}
    local row = byId[session.leafId]
    local summary, boundary
    while row do
      if row.type == "compaction" and not summary then
        summary = row
        boundary = assert(byId[row.firstKeptEntryId], "Missing compaction boundary")
      elseif row.type == "message" or row.type == "custom_message" then
        tail[#tail + 1] = assert(row.message)
        if row == boundary then
          local system = summary.systemMessage
          if not system then
            local parent = byId[row.parentId]
            while parent do
              if parent.message and parent.message.role == "system" then
                system = parent.message
              end
              parent = byId[parent.parentId]
            end
          end
          if system then
            history[1] = system
          end
          history[#history + 1] = {
            role = "user",
            content = "Prior conversation summary:\n" .. summary.summary,
            timestamp = clock(),
            compactedTurn = summary.compactedTurn,
            carriedCalls = summary.carriedCalls,
          }
          boundary = nil
          break
        end
      end
      row = byId[row.parentId]
    end
    assert(not boundary, "Invalid compaction boundary")
    for i = #tail, 1, -1 do
      history[#history + 1] = tail[i]
    end
    return history
  end
  local ok, why = pcall(function()
    load()
    session.history = history()
  end)
  if not ok then
    close()
    error(why)
  end
  session.id = header.id
  local function add(row)
    repeat
      row.id = id():sub(1, 8)
    until not byId[row.id]
    row.parentId = session.leafId or json.null
    row.timestamp = now()
    append(row)
    index(row)
  end
  session.header = header
  function session.getEntry(id)
    return byId[id]
  end
  function session.label(id)
    return labels[id]
  end
  function session.branch(id)
    local out = {}
    local row = byId[id or session.leafId]
    while row do
      out[#out + 1] = row
      row = byId[row.parentId]
    end
    for i = 1, math.floor(#out / 2) do
      local j = #out + 1 - i
      out[i], out[j] = out[j], out[i]
    end
    return out
  end
  function session.lastModel()
    local row = byId[session.leafId]
    while row do
      if row.type == "model_change" then
        return row
      end
      row = byId[row.parentId]
    end
  end
  function session.latest(kind)
    local row = byId[session.leafId]
    while row do
      if row.type == "custom" and row.customType == kind then
        return row.data
      end
      row = byId[row.parentId]
    end
  end
  session.record = add
  function session.fork(entryId, clone)
    local row = assert(byId[clone and session.leafId or entryId], "Unknown entry")
    local selected
    if not clone then
      assert(row.message and row.message.role == "user", "Expected user message")
      selected = row.message
      row = byId[row.parentId]
    end
    local branch = {}
    while row do
      branch[#branch + 1] = row
      row = byId[row.parentId]
    end
    local child
    if path then
      child = open(nil, false, path)
    else
      child = open(false)
    end
    local ok, err = pcall(function()
      for i = #branch, 1, -1 do
        child.import(branch[i])
      end
      if child.leafId then
        child.history = child.select(child.leafId)
      end
    end)
    if not ok then
      child.close()
      error(err)
    end
    return child, selected
  end
  function session.import(entry)
    append(entry)
    index(entry)
  end
  function session.save(message)
    if message.role == "custom" then
      add({
        type = "custom_message",
        customType = message.customType,
        content = message.content,
        display = message.display,
        details = message.details,
      })
      return
    end
    add({ type = "message", message = message })
  end
  function session.compact(summary, first, system, tokens, carried, inTurn)
    for i = #entries, 1, -1 do
      if entries[i].message == first then
        add({
          type = "compaction",
          summary = summary,
          firstKeptEntryId = entries[i].id,
          systemMessage = system,
          tokensBefore = tokens,
          compactedTurn = (inTurn == true or (inTurn == nil and carried ~= nil)) or nil,
          carriedCalls = carried,
        })
        return history()
      end
    end
    error("Cannot locate kept message")
  end
  function session.tree()
    local nodes, roots = {}, {}
    for _, entry in ipairs(entries) do
      local node = { entry = entry, children = {} }
      nodes[entry.id] = node
      local parent = nodes[entry.parentId]
      local list = parent and parent.children or roots
      list[#list + 1] = node
    end
    return roots
  end
  function session.select(entryId)
    assert(byId[entryId], "Unknown entry")
    session.leafId = entryId
    return history()
  end
  return session
end
return open
