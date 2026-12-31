return function(pi)
  local pending = false
  pi:registerCommand("reload-runtime", function()
    pi:reload()
  end)
  pi:registerTool({
    name = "reload_runtime",
    description = "Reload extensions, skills and prompts after this turn",
    parameters = { type = "object", properties = {} },
    execute = function()
      pending = true
      return { content = { { type = "text", text = "Reload requested." } }, terminate = true }
    end,
  })
  pi:on("agent_settled", function()
    if pending then
      pending = false
      pi:reload()
    end
  end)
end
