-- Linux process transport. Each child gets a private process group and a
-- nonblocking reader so task cancellation also works between output chunks.
local ffi = require("ffi")
require("posix")
ffi.cdef([[
int socketpair(int,int,int,int*);
long send(int,const char*,size_t,int);
int pipe2(int *fds,int flags);
int fcntl(int fd,int cmd,...);
long read(int fd,void *buf,unsigned long count);
int waitpid(int pid,int *status,int options);
int kill(int pid,int sig);
int access(const char *,int);
int usleep(unsigned int usec);
extern char **environ;
int posix_spawn(int *,const char *,const void *,const void *,const char **,char **);
int posix_spawn_file_actions_init(void *);
int posix_spawn_file_actions_destroy(void *);
int posix_spawn_file_actions_adddup2(void *,int,int);
int posix_spawn_file_actions_addopen(void *,int,const char *,int,unsigned int);
int posix_spawnattr_init(void *);
int posix_spawnattr_setflags(void *,short);
int posix_spawnattr_setpgroup(void *,int);
int posix_spawnattr_destroy(void *);
]])
local C = ffi.C
local function pause(signal)
  if signal and signal.poll then
    signal.poll()
  end
  local thread, isMain = coroutine.running()
  if thread and not isMain then
    coroutine.yield()
  else
    C.usleep(3000)
  end
end
local function spawn(cmd, signal, merge, duplex)
  local fds = ffi.new("int[2]")
  assert(C.pipe2(fds, 524288) == 0, "pipe failed")
  local input, output = fds[0], fds[1]
  local sockets = ffi.new("int[2]")
  if duplex and C.socketpair(1, 524289, 0, sockets) ~= 0 then
    C.close(input)
    C.close(output)
    error("socketpair failed")
  end
  local actions, attr = ffi.new("long[128]"), ffi.new("long[128]")
  local function connect()
    if duplex then
      return C.fcntl(sockets[0], 4, ffi.new("int", 2048)) == 0
        and C.posix_spawn_file_actions_adddup2(actions, sockets[1], 0) == 0
    end
    return C.posix_spawn_file_actions_addopen(actions, 0, "/dev/null", 0, 0) == 0
  end
  local pid = ffi.new("int[1]")
  -- Allocate aligned storage for the implementation-specific spawn objects.
  local prefix = os.getenv("PREFIX")
  local candidate = prefix and prefix .. "/bin/sh"
  local shell = candidate and C.access(candidate, 1) == 0 and candidate or "/bin/sh"
  local argv = ffi.new("const char *[4]", { shell, "-c", cmd, nil })
  local ok = C.fcntl(input, 4, ffi.new("int", 2048)) == 0
    and C.posix_spawn_file_actions_init(actions) == 0
    and connect()
    and C.posix_spawn_file_actions_adddup2(actions, output, 1) == 0
    and (not merge or C.posix_spawn_file_actions_adddup2(actions, output, 2) == 0)
    and C.posix_spawnattr_init(attr) == 0
    and C.posix_spawnattr_setpgroup(attr, 0) == 0
    and C.posix_spawnattr_setflags(attr, 2) == 0
    and C.posix_spawn(pid, shell, actions, attr, argv, C.environ) == 0
  C.posix_spawn_file_actions_destroy(actions)
  C.posix_spawnattr_destroy(attr)
  C.close(output)
  if duplex then
    C.close(sockets[1])
  end
  if not ok then
    if duplex then
      C.close(sockets[0])
    end
    C.close(input)
    error("Cannot launch child process")
  end
  local buffer, status = ffi.new("char[16384]"), ffi.new("int[1]")
  local done, code = false, nil
  local function close(cancel)
    if done then
      return code
    end
    done = true
    if duplex then
      C.close(sockets[0])
    end
    C.close(input)
    if cancel then
      C.kill(-pid[0], 9)
    end
    while C.waitpid(pid[0], status, 0) < 0 do
      if ffi.errno() ~= 4 then
        return 1
      end
    end
    local sig = bit.band(status[0], 127)
    code = sig == 0 and bit.rshift(status[0], 8) or 128 + sig
    return code
  end
  local function chunk()
    while not done do
      if signal and signal.aborted then
        close(true)
        return
      end
      local n = C.read(input, buffer, 16384)
      if n > 0 then
        return ffi.string(buffer, n)
      end
      if n == 0 then
        close(false)
        return
      end
      if ffi.errno() ~= 11 and ffi.errno() ~= 4 then
        close(true)
        error("Process read failed")
      end
      pause(signal)
    end
  end
  local pending = ""
  local function line()
    while true do
      local pos = pending:find("\n", 1, true)
      if pos then
        local out = pending:sub(1, pos - 1)
        pending = pending:sub(pos + 1)
        return out
      end
      local more = chunk()
      if not more then
        if pending == "" then
          return
        end
        local last = pending
        pending = ""
        return last
      end
      pending = pending .. more
      if #pending > 16777216 then
        close(true)
        error("Stream record exceeds 16 MiB")
      end
    end
  end
  local function send(text)
    assert(duplex and not done, "Process is not writable")
    local pos = 0
    while pos < #text do
      if signal and signal.aborted then
        close(true)
        error("Operation aborted")
      end
      local n = C.send(sockets[0], text:sub(pos + 1), #text - pos, 16384)
      if n > 0 then
        pos = pos + tonumber(n)
      elseif ffi.errno() == 11 or ffi.errno() == 4 then
        pause(signal)
      else
        close(true)
        error("Child closed input")
      end
    end
  end
  return { chunk = chunk, line = line, close = close, send = send }
end
return spawn
