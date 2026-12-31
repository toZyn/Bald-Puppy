-- libcurl multi keeps the Lua thread responsive while DNS, TLS or the
-- provider is idle. Callbacks only copy bytes; parsing runs outside C.
local ffi = require("ffi")
local json = require("cjson.safe")
local clock = require("clock")
ffi.cdef([[
typedef struct { int msg; void *easy_handle; union { void *whatever; int result; } data; } pi_curlmsg;
typedef size_t (*pi_writer)(const char *,size_t,size_t,void *);
int curl_global_init(long);
void *curl_easy_init(void);
void curl_easy_cleanup(void *);
int curl_easy_setopt(void *,int,...);
int curl_easy_getinfo(void *,int,...);
const char *curl_easy_strerror(int);
void *curl_slist_append(void *,const char *);
void curl_slist_free_all(void *);
void *curl_multi_init(void);
int curl_multi_add_handle(void *,void *);
int curl_multi_remove_handle(void *,void *);
int curl_multi_perform(void *,int *);
int curl_multi_poll(void *,void *,unsigned int,int,int *);
pi_curlmsg *curl_multi_info_read(void *,int *);
int curl_multi_cleanup(void *);
int usleep(unsigned int);
]])
local curl
for _, name in ipairs({ "libcurl.so.4", "libcurl.so", "curl" }) do
  local ok, library = pcall(ffi.load, name)
  if ok then
    curl = library
    break
  end
end
assert(curl, "libcurl is required")
assert(curl.curl_global_init(3) == 0, "libcurl init failed")
local function long(n)
  return ffi.new("long", n)
end
local function message(code)
  return ffi.string(curl.curl_easy_strerror(code))
end
local function open(url, headers, body, signal, timeout)
  local easy = curl.curl_easy_init()
  assert(easy ~= nil, "curl_easy_init failed")
  local multi = curl.curl_multi_init()
  local list, writer, headerWriter, attached
  local state = { status = 0, headers = {} }
  local chunks, bytes = {}, 0
  local function close()
    if not easy then
      return
    end
    if attached then
      curl.curl_multi_remove_handle(multi, easy)
    end
    if multi ~= nil then
      curl.curl_multi_cleanup(multi)
    end
    curl.curl_easy_cleanup(easy)
    if list ~= nil then
      curl.curl_slist_free_all(list)
    end
    if writer then
      writer:free()
    end
    if headerWriter then
      headerWriter:free()
    end
    easy = nil
  end
  local function option(k, v)
    local code = curl.curl_easy_setopt(easy, k, v)
    if code ~= 0 then
      error(message(code))
    end
  end
  local function init()
    assert(multi ~= nil, "curl_multi_init failed")
    for _, value in ipairs(headers) do
      assert(not value:find("[\r\n%z]"), "Invalid HTTP header")
      local nextList = curl.curl_slist_append(list, value)
      assert(nextList ~= nil, "Cannot allocate HTTP headers")
      list = nextList
    end
    writer = ffi.cast("pi_writer", function(ptr, size, n)
      local len = tonumber(size * n)
      bytes = bytes + len
      if bytes > 16777216 then
        return 0
      end
      chunks[#chunks + 1] = ffi.string(ptr, len)
      return len
    end)
    headerWriter = ffi.cast("pi_writer", function(ptr, size, n)
      local len = tonumber(size * n)
      local line = ffi.string(ptr, len)
      local status = line:match("^HTTP/%S+%s+(%d+)")
      if status then
        state.status = tonumber(status)
        state.headers = {}
      end
      local name, value = line:match("^([^:]+):%s*(.-)%s*$")
      if name then
        state.headers[name:lower()] = value
      end
      return len
    end)
    option(10002, url) -- URL
    option(10023, list) -- HTTPHEADER
    if body then
      option(60, long(#body)) -- POSTFIELDSIZE
      option(10165, body) -- COPYPOSTFIELDS
    end
    option(20011, writer)
    option(20079, headerWriter)
    option(10177, "localhost,127.0.0.1,::1") -- NOPROXY
    option(78, long(15)) -- CONNECTTIMEOUT
    if timeout then
      option(13, long(timeout))
    else
      option(19, long(1)) -- LOW_SPEED_LIMIT
      option(20, long(600)) -- LOW_SPEED_TIME
    end
    option(99, long(1)) -- NOSIGNAL
    assert(curl.curl_multi_add_handle(multi, easy) == 0, "Cannot start HTTP request")
    attached = true
  end
  local ok, why = pcall(init)
  if not ok then
    close()
    error(why, 0)
  end
  local active = ffi.new("int[1]")
  local count = ffi.new("int[1]")
  local function chunk()
    while not state.done do
      if signal.poll then
        signal.poll()
      end
      if signal.aborted then
        state.done = true
        return
      end
      assert(curl.curl_multi_perform(multi, active) == 0, "HTTP transfer failed")
      if active[0] == 0 then
        state.done = true
        local result = curl.curl_multi_info_read(multi, count)
        assert(result ~= nil and result.msg == 1, "Missing HTTP completion")
        state.code = tonumber(result.data.result)
      end
      if bytes > 0 then
        local data = table.concat(chunks)
        chunks, bytes = {}, 0
        return data
      end
      if not state.done then
        assert(curl.curl_multi_poll(multi, nil, 0, 30, count) == 0, "HTTP poll failed")
      end
    end
  end
  -- LuaJIT cannot reenter a compiled trace from a C callback.
  jit.off(chunk, true)
  local pending = ""
  local function line()
    while true do
      local i = pending:find("\n", 1, true)
      if i then
        local value = pending:sub(1, i - 1)
        pending = pending:sub(i + 1)
        return (value:gsub("\r$", ""))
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
      assert(#pending <= 16777216, "HTTP record exceeds 16 MiB")
    end
  end
  state.close, state.line, state.chunk = close, line, chunk
  return state
end
local retryStatus = {
  [408] = true,
  [409] = true,
  [429] = true,
  [500] = true,
  [502] = true,
  [503] = true,
  [504] = true,
  [529] = true,
}
local retryCode = { [6] = true, [7] = true, [18] = true, [28] = true, [52] = true, [55] = true, [56] = true }
local function request(url, headers, body, signal, opts, consume)
  local authority = url:match("^http://([^/]+)")
  assert(
    not url:find("[%c%s]")
      and (
        url:match("^https://[^/]+")
        or (authority and (authority:match("^127%.0%.0%.1:%d+$") or authority:match("^localhost:%d+$")))
      ),
    "HTTP requires TLS or a loopback endpoint"
  )
  local retries = opts.maxRetries or 3
  local function attempt(state)
    local first = state.line()
    if signal.aborted then
      return false, "Operation aborted"
    end
    if opts.onResponse then
      opts.onResponse({ status = state.status, headers = state.headers }, opts.model)
    end
    if state.status < 200 or state.status >= 300 then
      local raw = first or ""
      while #raw < 65536 do
        local line = state.line()
        if not line then
          break
        end
        raw = raw .. "\n" .. line
      end
      local info = json.decode(raw)
      if
        opts.acceptOAuthError
        and state.status == 400
        and type(info) == "table"
        and type(info.error) == "string"
      then
        return true, { error = info.error, interval = info.interval }
      end
      local detail = type(info) == "table" and info.error
      if type(detail) == "table" then
        detail = detail.message
      end
      local why = state.status == 0 and message(state.code or 52) or "HTTP " .. state.status
      if type(detail) == "string" then
        why = why .. ": " .. detail:sub(1, 1024)
      end
      return false, why, retryStatus[state.status] or (state.status == 0 and retryCode[state.code])
    end
    if first == nil and opts.allowEmpty then
      return true, nil
    end
    if first == nil then
      return false, "Empty model response", true
    end
    -- Once any response data has reached the parser, never replay this request.
    local function lines()
      if first ~= nil then
        local v = first
        first = nil
        return v
      end
      return state.line()
    end
    return true, consume(lines)
  end
  for n = 0, retries do
    if signal.aborted then
      error("Operation aborted", 0)
    end
    local state = open(url, headers, body, signal, opts.timeout)
    local ok, accepted, result, retry = pcall(attempt, state)
    state.close()
    if not ok then
      error(accepted, 0)
    end
    if accepted then
      return result
    end
    if not retry or n == retries or signal.aborted then
      error(result, 0)
    end
    local seconds = tonumber(state.headers["retry-after"])
    local delay = seconds and seconds * 1000 or (opts.baseDelayMs or 2000) * 2 ^ n
    if delay > (opts.maxRetryDelayMs or 60000) then
      error(result, 0)
    end
    if opts.onRetry then
      opts.onRetry(n + 1, delay, result)
    end
    local untilTime = clock(1) + delay
    while not signal.aborted and clock(1) < untilTime do
      if signal.poll then
        signal.poll()
      end
      ffi.C.usleep(10000)
    end
  end
end
return request
