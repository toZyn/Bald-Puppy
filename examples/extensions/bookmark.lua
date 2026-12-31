return function(pi)
  pi:registerCommand("bookmark", {
    description = "Bookmark the last assistant message",
    handler = function(args, ctx)
      local entries = ctx.sessionManager:getEntries()
      for i = #entries, 1, -1 do
        local row = entries[i]
        if row.type == "message" and row.message.role == "assistant" then
          local label = args ~= "" and args or "bookmark-" .. require("clock")()
          pi:setLabel(row.id, label)
          return "Bookmarked as " .. label
        end
      end
      return "No assistant message to bookmark"
    end,
  })
  pi:registerCommand("unbookmark", function(_, ctx)
    local entries = ctx.sessionManager:getEntries()
    for i = #entries, 1, -1 do
      local id = entries[i].id
      local label = ctx.sessionManager:getLabel(id)
      if label then
        pi:setLabel(id, nil)
        return "Removed bookmark " .. label
      end
    end
    return "No bookmarked entry found"
  end)
end
