-- RFC 8628 device flow. Only the named provider's fixed HTTPS endpoints
-- can receive a grant. No device or refresh tokens go into session logs.
local ffi = require("ffi")
local http = require("http")
local json = require("cjson.safe")
local clock = require("clock")
require("posix")
ffi.cdef([[
int mkstemp(char *);
int flock(int,int);
int mkdir(const char *,unsigned int);
int unlink(const char *);
]])
local C = ffi.C
local providers = {
  ["kimi-coding"] = {
    client = "17e5f671-d194-4dfb-9706-5516cb48c098",
    host = "https://auth.kimi.com/api/oauth",
  },
}
local function form(values)
  local pairsOut = {}
  for k, v in pairs(values) do
    local value = tostring(v):gsub("[^%w%-%._~]", function(c)
      return ("%%%02X"):format(c:byte())
    end)
    pairsOut[#pairsOut + 1] = k .. "=" .. value
  end
  return table.concat(pairsOut, "&")
end
local function post(url, fields, signal)
  local headers = { "Content-Type: application/x-www-form-urlencoded", "Accept: application/json" }
  return http(
    url,
    headers,
    form(fields),
    signal,
    { maxRetries = 0, timeout = 30, acceptOAuthError = true },
    function(lines)
      local chunks = {}
      for line in lines do
        chunks[#chunks + 1] = line
      end
      local payload = json.decode(table.concat(chunks, "\n"))
      assert(type(payload) == "table", "Invalid OAuth response")
      return payload
    end
  )
end
local function save(path, credential)
  local raw = assert(json.encode(credential))
  local temp = ffi.new("char[?]", #path + 9, path .. ".XXXXXX")
  local fd = C.mkstemp(temp)
  assert(fd >= 0, "Cannot create private OAuth file")
  local ok = C.write(fd, raw, #raw) == #raw and C.fsync(fd) == 0
  if C.close(fd) ~= 0 or not ok or not os.rename(ffi.string(temp), path) then
    C.unlink(temp)
    error("Cannot save OAuth credential")
  end
end
local function directory()
  return os.getenv("PI_LUA_AUTH_DIR") or assert(os.getenv("HOME")) .. "/.pi-lua-auth"
end
local function store(provider, operation)
  assert(providers[provider] or provider:match("^key%.[%w_-]+$"), "Invalid provider")
  local dir = directory()
  assert(dir:sub(1, 1) == "/", "Expected absolute OAuth directory")
  if C.mkdir(dir, 448) ~= 0 then
    assert(ffi.errno() == 17, "Cannot create private OAuth directory")
  end
  local path = dir .. "/" .. provider .. ".json"
  local lock = C.open(path .. ".lock", bit.bor(2, 64, 131072, 524288), ffi.new("int", 384))
  assert(lock >= 0, "Cannot open OAuth lock")
  local ok, result = pcall(function()
    assert(C.flock(lock, 6) == 0, "OAuth update already running")
    return operation(path)
  end)
  C.close(lock)
  if not ok then
    error(result, 0)
  end
  return result
end
local function parse(data)
  assert(
    type(data.access_token) == "string"
      and #data.access_token > 0
      and type(data.refresh_token) == "string"
      and #data.refresh_token > 0
      and type(data.expires_in) == "number"
      and data.expires_in > 0,
    "Invalid OAuth grant"
  )
  return {
    access = data.access_token,
    refresh = data.refresh_token,
    expires = clock() + data.expires_in * 1000,
  }
end
local function pause(seconds, signal)
  local untilTime = clock(1) + seconds * 1000
  while clock(1) < untilTime do
    if signal.poll then
      signal.poll()
    end
    assert(not signal.aborted, "Login cancelled")
    C.usleep(50000)
  end
end
local M = {}
function M.login(provider, notify, signal, transport, wait)
  local config = assert(providers[provider], "Unsupported OAuth provider")
  signal = signal or {}
  transport = transport or post
  wait = wait or pause
  local data = transport(config.host .. "/device_authorization", { client_id = config.client }, signal)
  local url = data.verification_uri
  local host = type(url) == "string" and url:match("^https://([%w.%-]+)/")
  assert(
    host and (host == "kimi.com" or host:match("%.kimi%.com$")) and not url:find("[%c%s]"),
    "Unexpected verification host"
  )
  assert(
    type(data.user_code) == "string"
      and data.user_code:match("^[%w%-]+$")
      and type(data.device_code) == "string",
    "Invalid device code"
  )
  notify(url, data.user_code)
  local interval = math.max(1, tonumber(data.interval) or 5)
  local deadline = clock(1) + math.min(900, tonumber(data.expires_in) or 900) * 1000
  while clock(1) < deadline do
    wait(interval, signal)
    if clock(1) >= deadline or signal.aborted then
      break
    end
    local payload = transport(config.host .. "/token", {
      client_id = config.client,
      device_code = data.device_code,
      grant_type = "urn:ietf:params:oauth:grant-type:device_code",
    }, signal)
    if payload.access_token then
      local credential = parse(payload)
      store(provider, function(path)
        save(path, credential)
      end)
      return true
    elseif payload.error == "slow_down" then
      interval = math.max(interval + 5, tonumber(payload.interval) or 0)
    elseif payload.error ~= "authorization_pending" then
      error("Authorization failed or expired", 0)
    end
  end
  error("Authorization cancelled or expired", 0)
end
function M.exists(name)
  if not providers[name] then
    return false
  end
  local fd = C.open(directory() .. "/" .. name .. ".json", bit.bor(131072, 524288, 2048))
  if fd < 0 then
    return false
  end
  C.close(fd)
  return true
end
function M.access(provider, signal, transport)
  if not M.exists(provider) then
    return
  end
  return store(provider, function(path)
    local f = assert(io.open(path, "rb"))
    local raw = f:read(65536)
    f:close()
    local data = assert(json.decode(raw))
    if data.expires <= clock() + 60000 then
      local config = providers[provider]
      local result = (transport or post)(
        config.host .. "/token",
        { client_id = config.client, grant_type = "refresh_token", refresh_token = data.refresh },
        signal or {}
      )
      data = parse(result)
      save(path, data)
    end
    return data.access
  end)
end
function M.key(name)
  if not name:match("^[%w_-]+$") then
    return
  end
  local file = io.open(directory() .. "/key." .. name .. ".json", "rb")
  if not file then
    return
  end
  local data = json.decode(file:read("*a"))
  file:close()
  return data and data.key
end
function M.setKey(name, key)
  assert(name:match("^[%w_-]+$") and key:match("^%S+$"), "Invalid API key")
  store("key." .. name, function(path)
    save(path, { key = key })
  end)
end
function M.logout(name)
  store(name, function(path)
    if C.unlink(path) ~= 0 then
      assert(ffi.errno() == 2, "Cannot remove OAuth credential")
    end
  end)
end
return M
