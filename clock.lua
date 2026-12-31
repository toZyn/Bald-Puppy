local ffi = require("ffi")
ffi.cdef([[
struct pi_timespec { long sec; long nsec; };
int clock_gettime(int clock_id,struct pi_timespec *tp);
]])
local scratch = ffi.new("struct pi_timespec[1]")
return function(id)
  assert(ffi.C.clock_gettime(id or 0, scratch) == 0)
  return tonumber(scratch[0].sec) * 1000 + math.floor(tonumber(scratch[0].nsec) / 1000000)
end
