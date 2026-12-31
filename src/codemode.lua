local spawn = require("process")
local json = require("cjson.safe")
local search = require("discovery").search
local root = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local function quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end
local function text(result)
  local list = {}
  for _, b in ipairs(result.content or {}) do
    if b.type == "text" then
      list[#list + 1] = b.text
    end
  end
  return table.concat(list, "\n")
end
return function(app, getSession)
  return {
    name = "codemode",
    description = "Run Lua source that combines tools. Invoke tools.read{path='file'}, inspect api() or searchTools(query), output text(value), and persist JSON with store(key,value) and load(key).",
    executionMode = "sequential",
    exposure = "model-only",
    parameters = {
      type = "object",
      properties = { code = { type = "string", minLength = 1 } },
      required = {
        "code",
      },
    },
    execute = function(_, args, signal)
      for _, item in ipairs(app:getPendingNamespaces()) do
        item.ready()
      end
      local declarations, allowed = {}, {}
      for _, t in ipairs(app:getNestedTools()) do
        declarations[#declarations + 1] =
          { name = t.name, description = t.description, parameters = t.parameters }
        allowed[t.name] = true
      end
      local cmd = "exec prlimit --as=268435456 --cpu=5 --core=0 -- luajit -joff "
        .. quote(root .. "code_worker.lua")
      local child = spawn(cmd, signal, false, true)
      local output, total = {}, 0
      local function send(obj)
        local bytes = assert(json.encode(obj))
        assert(#bytes <= 16777216, "Worker input exceeds 16 MiB")
        child.send(bytes .. "\n")
      end
      local function run()
        local session = getSession()
        local values = session.latest("codemode-store") or {}
        send({ code = args.code, tools = declarations, values = values })
        for _ = 1, 1024 do
          local item =
            assert(json.decode((assert(child.line(), "Worker stopped or reached a resource limit"))))
          if item.action == "done" then
            if next(item.values) or next(values) then
              session.record({ type = "custom", customType = "codemode-store", data = item.values })
            end
            return
          elseif item.action == "failed" then
            error(item.message, 0)
          elseif item.action == "call" then
            assert(allowed[item.name], "Tool unavailable")
            local outcome = app:executeTool(item.name, item.args)
            if outcome.isError then
              send({ error = text(outcome.result) })
            else
              send({ value = outcome.result.structuredContent or text(outcome.result) })
            end
          elseif item.action == "search" then
            send(search(declarations, item.query))
          elseif item.action == "text" then
            total = total + #item.value
            assert(total <= 51200, "Script output exceeds 50 KiB")
            output[#output + 1] = item.value
          else
            error("Invalid worker message")
          end
        end
        error("Script operation limit reached")
      end
      local ok, err = pcall(run)
      child.close(true)
      if not ok then
        output[#output + 1] = "Script error: " .. tostring(err)
      end
      table.insert(output, 1, ok and "Script completed" or "Script failed")
      return { content = { { type = "text", text = table.concat(output, "\n") } }, isError = not ok }
    end,
  }
end
