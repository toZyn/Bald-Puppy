local http = require("http")
local json = require("cjson.safe")
local M = {}
function M.base(provider, explicit)
  local url = explicit
  if provider == "llama.cpp" then
    url = url or os.getenv("LLAMA_BASE_URL") or "http://127.0.0.1:9931"
    return url:gsub("[?#].*$", ""):gsub("/+$", ""):gsub("/v1$", "") .. "/v1"
  end
  return (url or "http://127.0.0.1:11434"):gsub("/+$", "")
end
function M.list(provider, explicit)
  local base = M.base(provider, explicit)
  local llama = provider == "llama.cpp"
  local headers = { "Accept: application/json" }
  local token = explicit and os.getenv("PI_API_KEY") or not explicit and llama and os.getenv("LLAMA_API_KEY")
  if token then
    headers[#headers + 1] = "Authorization: Bearer " .. token
  end
  local result = http(
    base .. (llama and "/models" or "/api/tags"),
    headers,
    nil,
    {},
    { timeout = 10, maxRetries = 0 },
    function(lines)
      local parts = {}
      for line in lines do
        parts[#parts + 1] = line
      end
      return assert(json.decode(table.concat(parts, "\n")))
    end
  )
  local models = {}
  for _, m in ipairs(llama and result.data or result.models or {}) do
    local id = m.id or m.name or m.model
    if id then
      local meta = m.meta or {}
      models[#models + 1] = {
        id = id,
        name = id,
        provider = provider,
        baseUrl = base,
        api = llama and "openai-completions" or "ollama",
        contextWindow = meta.n_ctx or meta.n_ctx_train,
        reasoning = meta.reasoning,
      }
    end
  end
  return models
end
return M
