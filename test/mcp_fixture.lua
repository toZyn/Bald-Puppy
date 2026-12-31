local json = require("cjson.safe")
for line in io.lines() do
  local request = assert(json.decode(line))
  local result
  if request.method == "initialize" then
    result = { protocolVersion = "2025-06-18", serverInfo = { name = "demo", version = "1" }, capabilities = {
      tools = {},
    } }
  elseif request.method == "tools/list" then
    result = {
      tools = {
        {
          name = "greet",
          description = "Send a greeting",
          inputSchema = { type = "object", properties = { name = { type = "string" } }, required = { "name" } },
        },
      },
    }
  elseif request.method == "tools/call" then
    result = { content = { { type = "text", text = "Hello " .. request.params.arguments.name } } }
  end
  if result then
    print(assert(json.encode({ jsonrpc = "2.0", id = request.id, result = result })))
    io.flush()
  end
end
