return function(pi)
  pi:on("tool_call", function(event)
    if event.toolName == "write" or event.toolName == "edit" then
      for _, name in ipairs({ ".env", ".git/", "node_modules/" }) do
        if event.input.path:find(name, 1, true) then
          return { block = true, reason = 'Path "' .. event.input.path .. '" is protected' }
        end
      end
    end
  end)
end
