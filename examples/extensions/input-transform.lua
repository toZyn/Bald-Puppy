return function(pi)
  pi:on("input", function(event)
    if event.source == "extension" then
      return
    end
    local query = event.text:match("^%?quick%s+(.-)%s*$")
    if query then
      if #query == 0 then
        return { action = "handled", message = "Usage: ?quick <question>" }
      end
      return { action = "transform", text = "Respond briefly in 1-2 sentences: " .. query }
    end
    local word = event.text:lower()
    if word == "ping" then
      return { action = "handled", message = "pong" }
    end
    if word == "time" then
      return { action = "handled", message = os.date("%c") }
    end
  end)
end
