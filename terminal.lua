local ffi = require("ffi")
ffi.cdef([[
int isatty(int fd);
char *readline(const char *prompt);
void add_history(const char *line);
void free(void *);
]])
local ok, rl = pcall(ffi.load, "libreadline.so.8")
if not ok or ffi.C.isatty(0) == 0 then
  return function()
    io.write("> ")
    io.flush()
    return io.read()
  end
end
return function(model)
  local prefix = model:gsub("%c", "")
  local line = rl.readline(prefix .. " > ")
  if line == nil then
    return
  end
  local value = ffi.string(line)
  if #value > 0 then
    rl.add_history(line)
  end
  ffi.C.free(line)
  return value
end
