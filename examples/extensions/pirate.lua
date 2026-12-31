return function(pi)
  local active = false
  pi:registerCommand("pirate", {
    description = "Toggle pirate mode",
    handler = function()
      active = not active
      return active and "Arrr! Pirate mode enabled!" or "Pirate mode disabled"
    end,
  })
  pi:on("before_agent_start", function(e)
    if active then
      return {
        systemPrompt = e.systemPrompt
          .. "\n\nSpeak like a pirate. Use nautical expressions such as Arrr! and Ahoy! Keep all technical work accurate.",
      }
    end
  end)
end
