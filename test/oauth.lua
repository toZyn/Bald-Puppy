local auth = require("oauth")
local name = "kimi-coding"
local n = 0
local function fixture(url, fields)
  n = n + 1
  if n == 1 then
    return {
      device_code = "test",
      verification_uri = "https://auth.kimi.com/device",
      user_code = "UNIT-TEST",
      interval = 2,
    }
  end
  if n == 2 then
    return { error = "authorization_pending" }
  end
  if n == 3 then
    return { error = "slow_down" }
  end
  if n == 4 then
    return { access_token = "test", refresh_token = "test", expires_in = 1 }
  end
  assert(fields.grant_type == "refresh_token")
  return { access_token = "renewed", refresh_token = "renewed", expires_in = 3600 }
end
assert(os.getenv("PI_LUA_AUTH_DIR"):match("^/tmp/"))
auth.login(
  name,
  function(url, code)
    assert(code == "UNIT-TEST")
  end,
  {},
  fixture,
  function(seconds)
    if n == 3 then
      assert(seconds == 7)
    end
  end
)
assert(auth.exists(name) and auth.access(name, {}, fixture) == "renewed")
auth.logout(name)
assert(not auth.exists(name))
assert(not pcall(auth.login, name, function()
  error("should not notify")
end, {}, function()
  return { verification_uri = "https://wrong.example/" }
end))
print("OAuth device grant fixtures ok")
