local loop = require("agent").runAgentLoop
local ctx = { messages = {} }
local input = { { role = "user", content = "ping" } }
local cfg = {
  streamFn = function()
    return { role = "assistant", content = {}, stopReason = "stop" }
  end,
}
local start = os.clock()
for i = 1, 100000 do
  loop(input, ctx, cfg)
end
print(string.format("%.2f us/turn", (os.clock() - start) * 10))
