return function(pi)
  pi:registerTool({
    name = "hello",
    label = "Hello",
    description = "A simple greeting tool",
    parameters = {
      type = "object",
      properties = { name = { type = "string", description = "Name to greet" } },
      required = { "name" },
    },
    execute = function(_, params)
      return {
        content = { { type = "text", text = "Hello, " .. params.name .. "!" } },
        details = {
          greeted = params.name,
        },
      }
    end,
  })
end
