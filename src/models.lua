local json = require("cjson.safe")
local root = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local M = {}
local sources = {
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
  return sources[name] or name == "ollama" or name == "llama.cpp" or name == "openai-responses"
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
  return load(name)[id]
end
function M.list(query, available)
  local out = {}
  for provider, env in pairs(sources) do
    if
      not available
      or os.getenv(env)
      or require("oauth").exists(provider)
      or require("oauth").key(provider)
    then
      for _, m in pairs(load(provider)) do
        local key = provider .. "/" .. m.id
        if not query or key:lower():find(query:lower(), 1, true) then
          out[#out + 1] = m
        end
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
  if name == "llama.cpp" then
    local key = custom and os.getenv("PI_API_KEY") or not custom and os.getenv("LLAMA_API_KEY")
    return "openai", require("local_models").base(name, custom), key, nil
  end
  local model = M.get(name, id)
  local protocol = name
  local base = custom
  if model and not (custom and name == "openai") then
    protocol = assert(protocols[model.api], "Unsupported API " .. model.api)
    if not base then
      base = model.baseUrl
      if protocol == "anthropic" then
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
