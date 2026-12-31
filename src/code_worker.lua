-- Worker process for Lua source. The parent alone owns and invokes tools.
package.path = package.path:gsub("%.[/]%?%.lua;?", "")
package.cpath = package.cpath:gsub("%.[/]%?%.so;?", "")
local json = require("cjson.safe")
local function send(obj)
  local encoded = assert(json.encode(obj))
  assert(#encoded <= 1048576, "Worker response exceeds 1 MiB")
  io.write(encoded, "\n")
  io.flush()
end
local function receive()
  return assert(json.decode(assert(io.read())))
end
local config = receive()
local function tool(name)
  return function(args)
    send({ action = "call", name = name, args = args or {} })
    local result = receive()
    if result.error then
      error(result.error, 2)
    end
    return result.value
  end
end
local tools, descriptions = {}, {}
for _, item in ipairs(config.tools) do
  tools[item.name] = tool(item.name)
  descriptions[item.name] = item
end
local function display(v)
  send({ action = "text", value = type(v) == "string" and v or assert(json.encode(v)) })
end
local done = {}
local env = {
  assert = assert,
  error = error,
  ipairs = ipairs,
  next = next,
  pairs = pairs,
  select = select,
  tonumber = tonumber,
  tostring = tostring,
  type = type,
  unpack = unpack,
  math = math,
  table = table,
  tools = tools,
  ALL_TOOLS = config.tools,
  text = display,
  print = display,
  exit = function()
    error(done, 0)
  end,
  api = function(name)
    return name and descriptions[name] or config.tools
  end,
  describeTool = function(name)
    return descriptions[name]
  end,
  searchTools = function(query)
    send({ action = "search", query = query })
    return receive()
  end,
  load = function(key)
    return config.values[key]
  end,
  store = function(key, value)
    assert(type(key) == "string", "Expected string key")
    config.values[key] = value
  end,
  json = { encode = json.encode, decode = json.decode },
}
env.string = {}
for key, v in pairs(string) do
  if key ~= "dump" then
    env.string[key] = v
  end
end
local function run()
  local fn = assert(load(config.code, "codemode", "t", env))
  local result = fn()
  if result ~= nil then
    display(result)
  end
end
local ok, err = pcall(run)
if ok or err == done then
  send({ action = "done", values = config.values })
else
  send({ action = "failed", message = tostring(err) })
end
