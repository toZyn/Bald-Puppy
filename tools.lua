local ffi = require("ffi")
require("posix")
ffi.cdef([[
int mkstemp(char *tpl);
int fchmod(int fd,unsigned int mode);
int statx(int dirfd,const char *path,int flags,unsigned int mask,void *buf);
]])
local C = ffi.C
local function quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end
local function fail(reason)
  error(reason, 0)
end
local function readAll(path)
  local f, err = io.open(path, "rb")
  if not f then
    fail(err)
  end
  local data, why = f:read("*a")
  f:close()
  if not data then
    fail(why)
  end
  if data:find("%z") then
    fail("Binary file: " .. path)
  end
  return data
end

local function replace(path, data)
  local dir = path:match("^(.*)/[^/]+$") or "."
  if os.execute("mkdir -p -- " .. quote(dir)) ~= 0 then
    fail("Cannot create directory")
  end
  local info = ffi.new("uint16_t[256]")
  local mode = 384
  if C.statx(-100, path, 256, 3, info) == 0 then
    local bits = tonumber(info[14])
    if bit.band(bits, 61440) ~= 32768 then
      fail("Expected regular file")
    end
    mode = bit.band(bits, 511)
  elseif ffi.errno() ~= 2 then
    fail("Cannot inspect " .. path)
  end
  local name = ffi.new("char[?]", #path + 12, path .. ".XXXXXX")
  local fd = C.mkstemp(name)
  if fd < 0 then
    fail("Cannot create temporary file")
  end
  local ok = C.fchmod(fd, mode) == 0 and C.write(fd, data, #data) == #data and C.fsync(fd) == 0
  if C.close(fd) ~= 0 or not ok then
    os.remove(ffi.string(name))
    fail("Cannot write " .. path)
  end
  local moved, err = os.rename(ffi.string(name), path)
  if not moved then
    os.remove(ffi.string(name))
    fail(err)
  end
end

local function read(a)
  local f = assert(io.open(a.path, "rb"))
  local lines, bytes, start = {}, 0, a.offset or 1
  local n = 0
  for line in f:lines() do
    n = n + 1
    if n >= start then
      if #lines == 0 and #line > 51200 then
        f:close()
        fail("Line exceeds 50 KiB. Use a narrower text selection.")
      end
      if #lines >= math.min(2000, a.limit or 2000) or bytes + #line > 51200 then
        lines[#lines + 1] = "[Continue at offset " .. n .. "]"
        break
      end
      if line:find("%z") then
        f:close()
        fail("Binary file")
      end
      lines[#lines + 1] = line
      bytes = bytes + #line + 1
    end
  end
  f:close()
  if start > n + 1 then
    fail("Offset beyond end of file")
  end
  return table.concat(lines, "\n")
end

local function edit(a)
  local original = readAll(a.path)
  local ranges = {}
  for _, e in ipairs(a.edits) do
    local first, last = original:find(e.oldText, 1, true)
    if not first then
      fail("Could not find oldText in " .. a.path)
    end
    if original:find(e.oldText, first + 1, true) then
      fail("Multiple matches for oldText")
    end
    ranges[#ranges + 1] = { first = first, last = last, text = e.newText }
  end
  table.sort(ranges, function(x, y)
    return x.first < y.first
  end)
  local pos, out = 1, {}
  for _, r in ipairs(ranges) do
    if r.first < pos then
      fail("Overlapping edits")
    end
    out[#out + 1] = original:sub(pos, r.first - 1)
    out[#out + 1] = r.text
    pos = r.last + 1
  end
  out[#out + 1] = original:sub(pos)
  local updated = table.concat(out)
  if updated == original then
    fail("No changes made")
  end
  if readAll(a.path) ~= original then
    fail("File changed during edit")
  end
  replace(a.path, updated)
  return "Successfully replaced text in " .. a.path .. "."
end

local spawn = require("process")
local function run(command, limit, search, signal)
  local child = spawn(command, signal, true)
  local text, size = "", 0
  for chunk in child.chunk do
    size = size + #chunk
    if search then
      if #text < 51200 then
        text = (text .. chunk):sub(1, 51200)
      end
    else
      text = (text .. chunk):sub(-51200)
    end
  end
  local code = child.close()
  if text:find("%z") then
    fail("Binary output")
  end
  if signal and signal.aborted then
    fail("Operation aborted")
  end
  if code ~= 0 and not (search and code == 1 and text == "") then
    fail(text .. "\nCommand exited with code " .. code)
  end
  local lines = {}
  for line in text:gmatch("([^\n]*)\n?") do
    lines[#lines + 1] = line
  end
  if lines[#lines] == "" then
    table.remove(lines)
  end
  local truncated = size > 51200 or #lines > limit
  if search then
    text = table.concat(lines, "\n", 1, math.min(limit, #lines))
  else
    text = table.concat(lines, "\n", math.max(1, #lines - limit + 1))
  end
  return text .. (truncated and "\n[Output truncated]" or "")
end

local str = { type = "string" }
local nonempty = { type = "string", minLength = 1 }
local count = { type = "integer", minimum = 1, maximum = 2147483647 }
local bool = { type = "boolean" }
local function object(props, required)
  return { type = "object", properties = props, required = required, additionalProperties = false }
end
local registry = {}
local function add(name, description, props, required, fn)
  registry[name] = {
    name = name,
    description = description,
    parameters = object(props, required),
    execute = function(_, a, signal)
      local text = fn(a, signal)
      return { content = { { type = "text", text = text } }, details = {} }
    end,
  }
end
add(
  "read",
  "Read a text file. Offset starts at line 1.",
  { path = nonempty, offset = count, limit = count },
  { "path" },
  read
)
add(
  "write",
  "Create or overwrite a file.",
  { path = nonempty, content = str },
  { "path", "content" },
  function(a)
    replace(a.path, a.content)
    return ("Successfully wrote %d bytes to %s"):format(#a.content, a.path)
  end
)
add(
  "edit",
  "Apply unique, exact, non-overlapping replacements in one file.",
  {
    path = nonempty,
    edits = { type = "array", minItems = 1, items = object(
      { oldText = nonempty, newText = str },
      { "oldText", "newText" }
    ) },
  },
  { "path", "edits" },
  edit
)
add(
  "bash",
  "Run a Bash command. Optional timeout in seconds.",
  { command = nonempty, timeout = count },
  { "command" },
  function(a, signal)
    return run(
      (a.timeout and "timeout -k 2 " .. a.timeout .. " " or "") .. "bash -c " .. quote(a.command),
      2000,
      false,
      signal
    )
  end
)
add("ls", "List directory entries.", { path = nonempty, limit = count }, nil, function(a, signal)
  return run("ls -1Ap -- " .. quote(a.path or "."), a.limit or 500, true, signal)
end)
add(
  "find",
  "Find files by glob.",
  { pattern = nonempty, path = nonempty, limit = count },
  { "pattern" },
  function(a, signal)
    return run(
      "rg --files --hidden -g " .. quote(a.pattern) .. " -g '!.git' -- " .. quote(a.path or "."),
      a.limit or 1000,
      true,
      signal
    )
  end
)
add(
  "grep",
  "Search text using ripgrep.",
  {
    pattern = str,
    path = nonempty,
    limit = count,
    glob = str,
    ignoreCase = bool,
    literal = bool,
    context = { type = "integer", minimum = 0, maximum = 10000 },
  },
  { "pattern" },
  function(a, signal)
    return run(
      "rg --hidden -g '!.git' -nH "
        .. (a.literal and "-F " or "")
        .. (a.ignoreCase and "-i " or "")
        .. (a.glob and "-g " .. quote(a.glob) .. " " or "")
        .. (a.context and "-C " .. a.context .. " " or "")
        .. "-- "
        .. quote(a.pattern)
        .. " "
        .. quote(a.path or "."),
      a.limit or 100,
      true,
      signal
    )
  end
)
return registry
