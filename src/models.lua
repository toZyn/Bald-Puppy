local json = require("cjson.safe")
local root = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local M = {}
local sources = {
  azure = "AZURE_OPENAI_API_KEY",
  ["cloudflare-ai-gateway"] = "CLOUDFLARE_API_KEY",
  ["cloudflare-workers-ai"] = "CLOUDFLARE_API_KEY",
  ["google-vertex"] = "GOOGLE_CLOUD_API_KEY",
  ["ant-ling"] = "ANT_LING_API_KEY",
  anthropic = "ANTHROPIC_API_KEY",
  baseten = "BASETEN_API_KEY",
  cerebras = "CEREBRAS_API_KEY",
  deepseek = "DEEPSEEK_API_KEY",
  fireworks = "FIREWORKS_API_KEY",
  google = "GEMINI_API_KEY",
  groq = "GROQ_API_KEY",
  huggingface = "HF_TOKEN",
  ["kimi-coding"] = "KIMI_API_KEY",
  meta = "META_API_KEY",
  minimax = "MINIMAX_API_KEY",
  ["minimax-cn"] = "MINIMAX_CN_API_KEY",
  moonshotai = "MOONSHOT_API_KEY",
  ["moonshotai-cn"] = "MOONSHOT_API_KEY",
  nvidia = "NVIDIA_API_KEY",
  openai = "OPENAI_API_KEY",
  opencode = "OPENCODE_API_KEY",
  ["opencode-go"] = "OPENCODE_API_KEY",
  openrouter = "OPENROUTER_API_KEY",
  together = "TOGETHER_API_KEY",
  ["vercel-ai-gateway"] = "AI_GATEWAY_API_KEY",
  xai = "XAI_API_KEY",
  xiaomi = "XIAOMI_API_KEY",
  zai = "ZAI_API_KEY",
  ["zai-coding-cn"] = "ZAI_CODING_CN_API_KEY",
  ["qwen-token-plan"] = "QWEN_TOKEN_PLAN_TEAM_API_KEY",
  ["qwen-token-plan-cn"] = "QWEN_TOKEN_PLAN_TEAM_CN_API_KEY",
  ["qwen-token-plan-individual"] = "QWEN_TOKEN_PLAN_INDIVIDUAL_API_KEY",
  ["qwen-token-plan-individual-cn"] = "QWEN_TOKEN_PLAN_INDIVIDUAL_CN_API_KEY",
  ["xiaomi-token-plan-ams"] = "XIAOMI_TOKEN_PLAN_AMS_API_KEY",
  ["xiaomi-token-plan-cn"] = "XIAOMI_TOKEN_PLAN_CN_API_KEY",
  ["xiaomi-token-plan-sgp"] = "XIAOMI_TOKEN_PLAN_SGP_API_KEY",
}
local protocols = {
  ["azure-openai-responses"] = "openai-responses",
  ["google-vertex"] = "google",
  ["openai-completions"] = "openai",
  ["openai-responses"] = "openai-responses",
  ["anthropic-messages"] = "anthropic",
  ["google-generative-ai"] = "google",
}
local cache = {}
local function load(name)
  if name == "openai-responses" then
    name = "openai"
  end
  if not sources[name] then
    return {}
  end
  if cache[name] then
    return cache[name]
  end
  local f = assert(io.open(root .. "catalog/" .. name .. ".json", "r"))
  local raw = f:read("*a")
  f:close()
  local models = assert(json.decode(raw))
  local index = {}
  for _, m in ipairs(models) do
    m.provider = name
    m.type = "chat"
    index[m.id] = m
  end
  cache[name] = index
  return index
end
local registrations, routers = {}, {}
function M.virtual(name, id)
  return routers[name] and routers[name][id]
end
function M.setVirtual(m, route)
  local name, id = m.provider, m.id
  assert(type(name) == "string" and type(id) == "string" and id ~= "", "Invalid virtual model")
  routers[name] = routers[name] or {}
  if not route then
    routers[name][id] = nil
    if not next(routers[name]) then
      routers[name] = nil
    end
    return
  end
  assert(not load(name)[id], "Model already registered")
  local model = {
    provider = name,
    id = id,
    name = m.name or id,
    contextWindow = m.contextWindow,
    maxTokens = m.maxTokens,
    input = m.input or { "text", "image" },
    thinkingLevels = m.thinkingLevels or { "off" },
    api = "virtual",
  }
  routers[name][id] = { model = model, route = route }
end
function M.handler(name)
  return registrations[name] and registrations[name].spec.streamSimple
end
local function expand(value)
  if not value then
    return
  end
  assert(type(value) == "string" and value:sub(1, 1) ~= "!", "Expected a literal or environment variable")
  return (
    value:gsub("%$%{([%w_]+)%}", "$%1"):gsub("%$([%w_]+)", function(k)
      return assert(os.getenv(k), "Missing environment variable " .. k)
    end)
  )
end
function M.unregister(name)
  local prior = registrations[name]
  if prior then
    sources[name], cache[name], registrations[name] = prior.source, prior.index, nil
  end
end
function M.register(name, spec)
  assert(type(name) == "string" and name:match("^[%w_.-]+$") and type(spec) == "table", "Invalid provider")
  local original = registrations[name] or { source = sources[name], index = load(name) }
  local index = {}
  local function add(m)
    local item = {}
    for k, v in pairs(m) do
      item[k] = v
    end
    for k, v in pairs((spec.modelOverrides or {})[m.id] or {}) do
      item[k] = v
    end
    item.provider = name
    item.name = item.name or item.id
    item.api = item.api or spec.api
    if type(spec.streamSimple) == "function" then
      item.api = item.api or name
      item.baseUrl = item.baseUrl or ""
    end
    item.baseUrl = spec.baseUrl or item.baseUrl
    assert(type(item.id) == "string" and item.id ~= "", "Invalid model id")
    assert(
      type(item.id) == "string"
        and item.id ~= ""
        and (protocols[item.api] or type(spec.streamSimple) == "function"),
      "Invalid chat model or API for " .. name
    )
    assert(type(item.baseUrl) == "string", "Missing baseUrl for " .. name)
    item.contextWindow = item.contextWindow or 128000
    item.maxTokens = item.maxTokens or 16384
    item.input = item.input or { "text" }
    assert(
      type(item.contextWindow) == "number"
        and item.contextWindow > 0
        and type(item.maxTokens) == "number"
        and item.maxTokens > 0,
      "Invalid token limits"
    )
    index[item.id] = item
  end
  for _, m in pairs(original.index) do
    add(m)
  end
  for _, m in ipairs(spec.models or {}) do
    if not m.type or m.type == "chat" then
      add(m)
    end
  end
  assert(next(index), "No chat models for " .. name)
  registrations[name] = { source = original.source, index = original.index, spec = spec }
  sources[name], cache[name] = original.source or name:upper():gsub("%W", "_") .. "_API_KEY", index
end
function M.headers(name)
  local r = registrations[name]
  local out = {}
  for key, value in pairs(r and r.spec.headers or {}) do
    assert(key:match("^[%w_-]+$"), "Invalid HTTP header")
    out[#out + 1] = key .. ": " .. expand(value)
  end
  return out
end
function M.configure()
  routers = {}
  for name in pairs(registrations) do
    M.unregister(name)
  end
  local dir = os.getenv("PI_CODING_AGENT_DIR") or (os.getenv("HOME") or ".") .. "/.pi-lua/agent"
  local file = io.open(dir .. "/models.json", "rb")
  if not file then
    return
  end
  local raw = file:read("*a")
  file:close()
  local data = assert(json.decode(raw))
  for name, spec in pairs(data.providers or {}) do
    M.register(name, spec)
  end
end
local defaults = {
  { "ant-ling", "Ling-3.1-flash" },
  { "anthropic", "claude-opus-5-5" },
  { "openai", "gpt-6.2-sol" },
  { "nvidia", "nvidia/nemotron-3.5-super-vl-120b-a12b" },
  { "deepseek", "deepseek-v4-pro" },
  { "google", "gemini-4-argon" },
  { "openrouter", "moonshotai/kimi-k2.7-code" },
  { "vercel-ai-gateway", "zai/glm-5.3" },
  { "xai", "grok-4.7" },
  { "groq", "openai/gpt-oss-120b" },
  { "cerebras", "gpt-oss-120b" },
  { "zai", "glm-5.3" },
  { "zai-coding-cn", "glm-5.3" },
  { "minimax", "MiniMax-M3" },
  { "minimax-cn", "MiniMax-M3" },
  { "moonshotai", "kimi-k2.7-code" },
  { "moonshotai-cn", "kimi-k2.7-code" },
  { "huggingface", "moonshotai/Kimi-K2.7-Code" },
  { "fireworks", "accounts/fireworks/models/kimi-k3" },
  { "together", "moonshotai/Kimi-K3" },
  { "baseten", "zai-org/GLM-5.3" },
  { "opencode", "kimi-k3.1-pro" },
  { "opencode-go", "kimi-k3.1-pro" },
  { "kimi-coding", "kimi-for-coding" },
  { "meta", "muse-spark-1.3" },
  { "qwen-token-plan", "qwen3.8-max" },
  { "qwen-token-plan-cn", "qwen3.8-max" },
  { "qwen-token-plan-individual", "qwen3.8-max" },
  { "qwen-token-plan-individual-cn", "qwen3.8-max" },
  { "xiaomi", "mimo-v2.6-pro" },
  { "xiaomi-token-plan-cn", "mimo-v2.6-pro" },
  { "xiaomi-token-plan-ams", "mimo-v2.6-pro" },
  { "xiaomi-token-plan-sgp", "mimo-v2.6-pro" },
}
function M.default(provider)
  local list = M.list(nil, true)
  local first
  for _, m in ipairs(list) do
    if not provider or m.provider == provider then
      first = m
      break
    end
  end
  for _, d in ipairs(defaults) do
    if not provider or provider == d[1] then
      for _, m in ipairs(list) do
        if m.provider == d[1] and m.id == d[2] then
          return m
        end
      end
    end
  end
  return first
end
function M.known(name)
  return routers[name]
    or sources[name]
    or name == "ollama"
    or name == "llama.cpp"
    or name == "openai-responses"
end
function M.providers()
  local list = {}
  for name, env in pairs(sources) do
    list[#list + 1] = name
      .. "  ·  "
      .. ((os.getenv(env) or require("oauth").key(name)) and "configured" or env)
  end
  table.sort(list)
  return list
end
function M.get(name, id)
  local virtual = M.virtual(name, id)
  return virtual and virtual.model or load(name)[id]
end
local function configured(name)
  if registrations[name] then
    return true
  end
  if name == "azure" then
    return os.getenv("AZURE_OPENAI_BASE_URL") or os.getenv("AZURE_OPENAI_RESOURCE_NAME")
  end
  if name == "cloudflare-ai-gateway" then
    return os.getenv("CLOUDFLARE_ACCOUNT_ID") and os.getenv("CLOUDFLARE_GATEWAY_ID")
  end
  if name == "cloudflare-workers-ai" then
    return os.getenv("CLOUDFLARE_ACCOUNT_ID")
  end
  return true
end
function M.list(query, available)
  local out = {}
  for provider, env in pairs(sources) do
    if
      not available
      or configured(provider)
        and (registrations[provider] or os.getenv(env) or require("oauth").exists(provider) or require(
          "oauth"
        ).key(provider))
    then
      for _, m in pairs(load(provider)) do
        local key = provider .. "/" .. m.id
        if not query or key:lower():find(query:lower(), 1, true) then
          out[#out + 1] = m
        end
      end
    end
  end
  for name, group in pairs(routers) do
    for id, virtual in pairs(group) do
      if not query or (name .. "/" .. id):lower():find(query:lower(), 1, true) then
        out[#out + 1] = virtual.model
      end
    end
  end
  table.sort(out, function(a, b)
    return a.provider .. "/" .. a.id < b.provider .. "/" .. b.id
  end)
  return out
end
function M.resolve(name, id, custom)
  assert(type(id) == "string" and id ~= "", "Invalid model id")
  local route = M.virtual(name, id)
  if route then
    return "virtual", nil, nil, route.model
  end
  if name == "llama.cpp" then
    local key = custom and os.getenv("PI_API_KEY") or not custom and os.getenv("LLAMA_API_KEY")
    return "openai", require("local_models").base(name, custom), key, nil
  end
  local model = M.get(name, id)
  local protocol = name
  local base = custom
  if model and not (custom and name == "openai") then
    protocol = assert(protocols[model.api] or M.handler(name) and model.api, "Unsupported API " .. model.api)
    if not base then
      base = model.baseUrl
      if name == "azure" and base == "" then
        base = os.getenv("AZURE_OPENAI_BASE_URL")
        if not base then
          local resource = os.getenv("AZURE_OPENAI_RESOURCE_NAME")
          assert(
            resource and resource:match("^[%w-]+$"),
            "Set AZURE_OPENAI_RESOURCE_NAME or AZURE_OPENAI_BASE_URL"
          )
          base = "https://" .. resource .. ".openai.azure.com"
        end
        base = base:gsub("/+$", ""):gsub("/openai/v1/responses$", "/openai/v1")
        if base:match("^https://[^/]+$") then
          base = base .. "/openai/v1"
        elseif base:match("/openai$") then
          base = base .. "/v1"
        end
      elseif name == "google-vertex" and base:find("{location}", 1, true) then
        base = "https://aiplatform.googleapis.com/v1/publishers/google"
      elseif name:match("^cloudflare%-") then
        base = base:gsub("{(CLOUDFLARE_[A-Z_]+)}", function(key)
          local value = os.getenv(key)
          assert(value and value:match("^[%w_-]+$"), "Set " .. key)
          return value
        end)
      end
      if protocol == "anthropic" and not base:match("/v1/?$") then
        base = base .. "/v1"
      end
    end
  elseif
    name ~= "openai"
    and name ~= "openai-responses"
    and name ~= "ollama"
    and name ~= "anthropic"
    and name ~= "google"
  then
    error("Unknown model " .. name .. "/" .. id)
  end
  local env = sources[name == "openai-responses" and "openai" or name]
  local token
  if name ~= "ollama" then
    if custom then
      token = os.getenv("PI_API_KEY")
    elseif registrations[name] then
      local spec = registrations[name].spec
      token = expand(spec.apiKey)
      if not token and not spec.baseUrl then
        token = require("oauth").key(name) or os.getenv(env)
      end
    elseif env then
      token = os.getenv(env) or require("oauth").key(name) or os.getenv("PI_API_KEY")
    end
  end
  return protocol, base, token, model
end
function M.price(model, usage)
  if not model or not model.cost or not usage then
    return
  end
  local cost = { total = 0 }
  local prices = model.cost
  for _, tier in ipairs(model.cost.tiers or {}) do
    if (usage.input or 0) + (usage.cacheRead or 0) + (usage.cacheWrite or 0) > tier.inputTokensAbove then
      prices = tier
    end
  end
  for _, field in ipairs({ "input", "output", "cacheRead", "cacheWrite" }) do
    cost[field] = (prices[field] or model.cost[field] or 0) * (usage[field] or 0) / 1000000
    cost.total = cost.total + cost[field]
  end
  usage.cost = cost
end
return M
