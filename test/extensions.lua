local agent = require("agent")
local resources = require("resources")
local session = require("session")(false)
local app = agent.new({ initialState = { tools = { require("tools").write } } })
local function getSession()
  return session
end
local opts = {
  commands = {},
  customCommands = {},
  descriptions = {},
  resources = { servers = { demo = { command = "luajit", args = { "test/mcp_fixture.lua" }, exposure = "deferred" } } },
  selected = { tool_search = true, codemode = true },
  provider = "ollama",
}
opts.runtime = require("runtime").attach(app, opts, getSession)
local ext = require("extensions").attach(app, opts, getSession)
for _, name in ipairs({ "hello", "protected-paths", "session-name", "input-transform", "pirate" }) do
  assert(loadfile("examples/extensions/" .. name .. ".lua"))()(app)
end
ext.start()
assert(app:executeTool("hello", { name = "Lua" }).result.details.greeted == "Lua")
assert(ext.fire({ type = "input", text = "ping" }).message == "pong")
assert(opts.customCommands["/session-name"]("test") == "Session named: test")
local dir = os.tmpname()
local file = dir .. ".env"
assert(app:executeTool("write", { path = file, content = "x" }).isError)
assert(not io.open(file))
os.remove(dir)
local function call(name, args)
  local out = agent.runToolCall(
    { name = name, id = "x", arguments = args },
    { tools = app.state.tools, context = app.state, assistantMessage = {} }
  )
  return out.result.content[1].text, out.isError
end
local result = call("tool_search", { query = "greet" })
assert(result:find("mcp__demo__greet"), result)
assert(call("mcp__demo__greet", { name = "world" }) == "Hello world")
local first, failed = call("codemode", { code = 'store("number",42) return tools.hello{name="Lua"}' })
assert(not failed and first:find("Hello, Lua!"), first)
assert(call("codemode", { code = 'return load("number")' }):find("42"))
local blocked, err = call("codemode", { code = 'tools.write{path="' .. file .. '",content="bad"}' })
assert(err and blocked:find("protected") and not io.open(file))
ext.fire({ type = "session_shutdown" })
assert(resources.expand("$1 $2 ${@:2:1} ${4:-ok}", [["a b" c]]) == "a b c c ok")
assert(resources.expand("$1", "$2") == "$2")
print("Lua extensions, tool discovery, code worker and MCP stdio ok")
