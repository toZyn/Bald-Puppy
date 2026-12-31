return function(pi)
  pi:registerMessageRenderer("status-update", function(message, view)
    local body = "[" .. message.details.level:upper() .. "] " .. message.content
    if view.expanded then
      body = body .. "\n" .. os.date("%X", math.floor(message.details.timestamp / 1000))
    end
    return body
  end)
  pi:registerCommand("status", function(args)
    local level, text = args:match("^(%w+)%s*(.*)$")
    if level ~= "warn" and level ~= "error" then
      level, text = "info", args
    end
    pi:sendMessage({
      customType = "status-update",
      content = text ~= "" and text or "Status update",
      display = true,
      details = { level = level, timestamp = require("clock")() },
    })
  end)
end
