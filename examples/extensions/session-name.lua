return function(pi)
  pi:registerCommand("session-name", {
    description = "Set or show session name",
    handler = function(input)
      local name = input:match("^%s*(.-)%s*$")
      if name ~= "" then
        pi:setSessionName(name)
        return "Session named: " .. name
      end
      return pi:getSessionName() and "Session: " .. pi:getSessionName() or "No session name set"
    end,
  })
end
