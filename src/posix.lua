require("ffi").cdef([[
int open(const char *path,int flags,...);
int close(int fd);
int fsync(int fd);
long write(int fd,const void *data,unsigned long count);
]])
local C = require("ffi").C
local ffi = require("ffi")
return function(fd, data)
  local offset = 0
  local ptr = ffi.cast("const char *", data)
  while offset < #data do
    local n = tonumber(C.write(fd, ptr + offset, #data - offset))
    if n > 0 then
      offset = offset + n
    elseif n == 0 or ffi.errno() ~= 4 then
      return false
    end
  end
  return true
end
