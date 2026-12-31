return function(pi)
  pi:registerCommand("commands", {
    description = "List available slash commands",
    handler = function(filter)
      local rows = {}
      for _, item in ipairs(pi:getCommands()) do
        if filter == "" or filter == item.source then
          rows[#rows + 1] = item.source .. "  /" .. item.name .. "  " .. (item.description or "")
        end
      end
      table.sort(rows)
      return #rows > 0 and table.concat(rows, "\n") or "No commands found"
    end,
  })
end
