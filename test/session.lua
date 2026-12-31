local open = require("session")
local f = os.tmpname()
local s = open(f)
local messages = {
  { role = "system", content = "system" },
  { role = "user", content = "hi" },
  { role = "assistant", content = { { type = "text", text = "hello" } } },
  { role = "user", content = "next" },
  { role = "assistant", content = { { type = "text", text = "yes" } } },
}
for _, m in ipairs(messages) do
  s.save(m)
end
local previous = s.leafId
local app = {
  state = { messages = messages },
  options = {
    streamFn = function(_, ctx)
      assert(ctx.messages[2].content:find("hello") and not ctx.messages[2].content:find("next"))
      return { stopReason = "stop", content = { { type = "text", text = "summary" } } }
    end,
  },
}
require("compact")(app, s)
assert(#app.state.messages == 4 and app.state.messages[2].content:find("summary"))
s.close()
s = open(f)
assert(#s.history == 4 and s.history[4].content[1].text == "yes")
assert(#s.select(previous) == 5)
s.save({ role = "user", content = "fork" })
s.close()
s = open(f)
assert(#s.history == 6 and s.history[6].content == "fork")
assert(#s.tree()[1].children[1].children[1].children[1].children[1].children == 2)
s.close()
local out = assert(io.open(f, "a"))
out:write("{")
out:close()
assert(not pcall(open, f))
os.remove(f)
print("session and compaction ok")
