return function(pi)
  for name, delivery in pairs({ ask = "prompt", steer = "steer", followup = "followUp" }) do
    pi:registerCommand(name, function(args, ctx)
      if args == "" then
        return "Usage: /" .. name .. " <message>"
      end
      if not ctx:isIdle() and delivery == "prompt" then
        return "Agent is busy. Use /steer or /followup."
      end
      pi:sendUserMessage(args, { deliverAs = delivery })
    end)
  end
end
