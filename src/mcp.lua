local spawn = require("process")
local http = require("http")
local json = require("cjson.safe")
local clock = require("clock")
local M = {}
local function quote(s)
  assert(type(s) == "string" and not s:find("%z"), "Invalid command argument")
  return "'" .. s:gsub("'", "'\\''") .. "'"
end
local function transport(cfg)
  if cfg.url then
    local session
    return function(request, signal)
      local headers = { "Content-Type: application/json", "Accept: application/json, text/event-stream" }
      for k, v in pairs(cfg.headers or {}) do
        assert(k:match("^[%w%-]+$"), "Invalid MCP header")
        headers[#headers + 1] = k .. ": " .. v
      end
      if session then
        headers[#headers + 1] = "Mcp-Session-Id: " .. session
      end
      return http(cfg.url, headers, assert(json.encode(request)), signal, {
        maxRetries = 0,
        allowEmpty = not request.id,
        onResponse = function(response)
          session = response.headers["mcp-session-id"] or session
        end,
      }, function(lines)
        for line in lines do
          local raw = line:match("^data:%s*(.*)$") or line
          local reply = json.decode(raw)
          if type(reply) == "table" and reply.id == request.id then
            return reply
          end
        end
      end)
    end, function() end
  end
  local argv = { quote(assert(cfg.command, "Missing MCP command")) }
  for _, arg in ipairs(cfg.args or {}) do
    argv[#argv + 1] = quote(arg)
  end
  local signal = {}
  local child = spawn("exec " .. table.concat(argv, " "), signal, false, true)
  local function close()
    child.close(true)
  end
  return function(request, current)
    local deadline = clock(1) + (cfg.timeoutMs or 30000)
    signal.poll = function()
      if current.poll then
        current.poll()
      end
      if current.aborted or clock(1) > deadline then
        signal.aborted = true
      end
    end
    child.send(assert(json.encode(request)) .. "\n")
    if not request.id then
      return
    end
    while true do
      local line = child.line()
      assert(line, "MCP disconnected, timed out or cancelled")
      local reply = assert(json.decode(line))
      if reply.id == request.id then
        return reply
      end
      if reply.method == "ping" and reply.id then
        child.send(assert(json.encode({ jsonrpc = "2.0", id = reply.id, result = {} })) .. "\n")
      end
    end
  end,
    close
end
function M.connect(app, name, cfg)
  assert(name:match("^[%w_%-]+$"), "Invalid MCP name")
  local send, close = transport(cfg)
  local seq = 0
  local function call(method, params, signal)
    seq = seq + 1
    local reply = send({ jsonrpc = "2.0", id = seq, method = method, params = params }, signal or {})
    assert(reply, "Missing MCP response")
    if reply.error then
      error(reply.error.message or "MCP request failed")
    end
    return assert(reply.result)
  end
  local function setup()
    call(
      "initialize",
      { protocolVersion = "2025-06-18", capabilities = {}, clientInfo = { name = "Bald Puppy", version = "1.12.0" } }
    )
    send({ jsonrpc = "2.0", method = "notifications/initialized" }, {})
    local cursor, used = nil, {}
    repeat
      local page = call("tools/list", { cursor = cursor })
      for _, tool in ipairs(page.tools) do
        local key = ("mcp__" .. name .. "__" .. tool.name):gsub("[^%w_]", "_")
        assert(#key <= 64, "MCP tool name exceeds 64 characters")
        local exposure = (cfg.toolExposure or {})[tool.name] or cfg.exposure or "codemode"
        if exposure ~= "disabled" then
          app:registerTool({
            name = key,
            description = tool.description or tool.name,
            parameters = tool.inputSchema or { type = "object" },
            executionMode = "sequential",
            exposure = exposure,
            namespace = name,
            defaultActive = exposure == "direct",
            execute = function(_, args, signal)
              local result = call("tools/call", { name = tool.name, arguments = args }, signal)
              return {
                content = result.content or {},
                isError = result.isError == true,
                structuredContent = result.structuredContent,
              }
            end,
          })
        end
      end
      cursor = page.nextCursor
      assert(not cursor or not used[cursor], "Repeated MCP cursor")
      if cursor then
        used[cursor] = true
      end
    until not cursor
  end
  local ok, why = pcall(setup)
  if not ok then
    close()
    error(why, 0)
  end
  app:on("session_shutdown", close)
  return close
end
return M
