return function(pi)
  pi:on("model_select", function(event, ctx)
    if event.source ~= "restore" then
      ctx.ui.notify("Model: " .. event.model.provider .. "/" .. event.model.id, "info")
    end
    ctx.ui.setStatus("model", event.model.id)
  end)
end
