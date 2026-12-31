return function(pi)
  pi.events.on("my:notification", function(data)
    pi.ui.notify("Event from " .. data.from .. ": " .. data.message, "info")
  end)
  pi:registerCommand("emit", {
    description = "Emit my:notification event",
    handler = function(args)
      pi.events.emit("my:notification", { message = args ~= "" and args or "hello", from = "/emit command" })
    end,
  })
  pi:on("session_start", function()
    pi.events.emit("my:notification", { message = "Session started", from = "event-bus-example" })
  end)
end
