local spawn = require("process")
local server = spawn("exec luajit test/server.lua", {}, false)
local ok, err = pcall(function()
  local base = "http://127.0.0.1:" .. assert(server.line())
  local provider = require("provider")
  local calls, retries = 0, 0
  local opts = {
    onRetry = function()
      retries = retries + 1
    end,
    onResponse = function()
      calls = calls + 1
    end,
  }
  local function query(path, signal)
    return provider.new("openai", base .. path)("test", { messages = {} }, opts, function() end, signal or {})
  end
  local msg = query("/retry")
  assert(msg.stopReason == "stop" and msg.content[1].text == "yes" and retries == 1 and calls == 2)
  assert(query("/denied").errorMessage:match("401: denied") and calls == 3)
  assert(query("/cut").stopReason == "error" and calls == 4)
  local proxy = require("agent").streamProxy(
    { id = "x", provider = "demo", api = "test" },
    { messages = {} },
    { proxyUrl = base, authToken = "fixture", reasoning = "medium", apiKey = "fixture" },
    function() end,
    {}
  )
  assert(
    proxy.stopReason == "toolUse"
      and proxy.content[1].textSignature == "sig"
      and proxy.content[2].name == "ls"
  )
  for i = 1, 100 do
    assert(query("/ok").stopReason == "stop")
  end
  local signal = {}
  local polls = 0
  signal.poll = function()
    polls = polls + 1
    signal.aborted = polls >= 3
  end
  assert(query("/slow", signal).stopReason == "aborted")
end)
server.close(true)
assert(ok, err)
print("HTTP streaming, retries, cancellation and proxy ok")
