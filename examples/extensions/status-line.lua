return function(pi)
  local count = 0
  pi:on("session_start", function()
    pi.ui.setStatus("turn", "Ready")
  end)
  pi:on("turn_start", function()
    count = count + 1
    pi.ui.setStatus("turn", "● Turn " .. count)
  end)
  pi:on("turn_end", function()
    pi.ui.setStatus("turn", "✓ Turn " .. count .. " complete")
  end)
end
