return function(pi)
  local function restore()
    local branch = pi.sessionManager:getBranch()
    for i = #branch, 1, -1 do
      local m = branch[i].message
      if m and m.role == "toolResult" and m.toolName == "todo" and m.details and m.details.todos then
        local items = {}
        for j, v in ipairs(m.details.todos) do
          items[j] = { id = v.id, text = v.text, done = v.done }
        end
        return items, m.details.nextId
      end
    end
    return {}, 1
  end
  local function list(items)
    local rows = {}
    for _, v in ipairs(items) do
      rows[#rows + 1] = (v.done and "[x] " or "[ ] ") .. v.id .. "  " .. v.text
    end
    return #rows > 0 and table.concat(rows, "\n") or "No todos"
  end
  pi:registerCommand("todos", function()
    return list(restore())
  end)
  pi:registerTool({
    name = "todo",
    description = "List, add, toggle or clear todos on this branch",
    executionMode = "sequential",
    parameters = {
      type = "object",
      required = { "action" },
      properties = {
        action = { type = "string", enum = { "add", "toggle", "list", "clear" } },
        text = { type = "string" },
        id = { type = "integer" },
      },
    },
    execute = function(_, args)
      local items, nextId = restore()
      local text
      if args.action == "add" then
        assert(args.text and #args.text > 0, "Text required")
        items[#items + 1] = { id = nextId, text = args.text, done = false }
        text = "Added todo #" .. nextId .. ": " .. args.text
        nextId = nextId + 1
      elseif args.action == "toggle" then
        local item = assert(items[args.id], "Todo not found")
        item.done = not item.done
        text = "Todo #" .. args.id .. (item.done and " completed" or " uncompleted")
      elseif args.action == "clear" then
        text = "Cleared " .. #items .. " todos"
        items, nextId = {}, 1
      end
      return {
        content = { { type = "text", text = text or list(items) } },
        details = { action = args.action, todos = items, nextId = nextId },
      }
    end,
  })
end
