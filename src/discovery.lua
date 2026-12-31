-- BM25 ranking with Pi's name, namespace and local-name bonuses.
local M = {}
local ignored = {}
for k in ("a an and are as at be by for from in is it of on or that the this to with"):gmatch("%w+") do
  ignored[k] = true
end
local function words(s)
  local list, n = {}, 0
  for k in s:gsub("(%l)(%u)", "%1 %2"):lower():gmatch("[%w\128-\255]+") do
    if not ignored[k] then
      list[k] = (list[k] or 0) + 1
      n = n + 1
    end
  end
  return list, n
end
function M.search(tools, query, limit)
  local terms = words(query)
  local docs, frequency, avg = {}, {}, 0
  for i, t in ipairs(tools) do
    local params = { t.description or "" }
    for name, p in pairs(t.parameters and t.parameters.properties or {}) do
      params[#params + 1] = name .. " " .. (p.description or "")
    end
    local counts, n = words(table.concat(params, " "))
    avg = avg + n
    local name = words(t.name)
    local ns = words(t.namespace or "")
    for k in pairs(terms) do
      if name[k] or counts[k] or ns[k] then
        frequency[k] = (frequency[k] or 0) + 1
      end
    end
    docs[i] = { tool = t, counts = counts, length = n, name = name, ns = ns, index = i }
  end
  if #docs == 0 then
    return {}
  end
  avg = math.max(1, avg / #docs)
  local weights, bonus = {}, 0
  for k in pairs(terms) do
    local count = frequency[k] or 0
    weights[k] = math.log(1 + (#docs - count + 0.5) / (count + 0.5))
    bonus = bonus + weights[k]
  end
  local matches = {}
  for _, d in ipairs(docs) do
    local norm = 1.2 * (0.25 + 0.75 * d.length / avg)
    d.coverage, d.score = 0, 0
    for k, w in pairs(weights) do
      local n = d.counts[k] or 0
      local weight = (d.name[k] and 3 or 0) + (d.ns[k] and 0.5 or 0) + n * 2.2 / (n + norm)
      if weight > 0 then
        d.coverage = d.coverage + 1
      end
      d.score = d.score + weight * w
    end
    if d.score > 0 then
      local name = d.tool.name:lower()
      local short = name:match(".*__(.+)") or name
      local keys = words(short)
      local full = next(keys) ~= nil
      for k in pairs(keys) do
        if not terms[k] then
          full = false
        end
      end
      if full then
        d.score = d.score + bonus
      end
      d.exact = query:lower() == name or query:lower() == short
      matches[#matches + 1] = d
    end
  end
  table.sort(matches, function(a, b)
    if a.exact ~= b.exact then
      return a.exact
    end
    if a.coverage ~= b.coverage then
      return a.coverage > b.coverage
    end
    if a.score ~= b.score then
      return a.score > b.score
    end
    return a.index < b.index
  end)
  local result = {}
  for i = 1, math.min(#matches, limit or 8) do
    result[i] = matches[i].tool
  end
  return result
end
function M.tool(app)
  return {
    name = "tool_search",
    description = "Search for deferred tools and load matches for your next call.",
    exposure = "model-only",
    parameters = {
      type = "object",
      properties = { query = { type = "string", minLength = 1 }, limit = { type = "integer", minimum = 1 } },
      required = { "query" },
    },
    execute = function(_, a)
      assert(a.query:match("%S"), "query must not be empty")
      for _, item in ipairs(app:getPendingNamespaces()) do
        item.ready()
      end
      local candidates, active, seen = {}, app:getActiveTools(), {}
      for _, name in ipairs(active) do
        seen[name] = true
      end
      for _, t in ipairs(app:getAllTools()) do
        if not seen[t.name] and (t.exposure == "deferred" or t.exposure == "codemode") then
          candidates[#candidates + 1] = t
        end
      end
      local loaded, labels = {}, {}
      for _, t in ipairs(M.search(candidates, a.query, a.limit)) do
        active[#active + 1] = t.name
        loaded[#loaded + 1] = t.name
        labels[#labels + 1] = "- " .. t.name .. ": " .. t.description:match("^[^\r\n]*")
      end
      app:setActiveTools(active)
      local text = #loaded == 0 and "No matching tools found."
        or ("Loaded %d tool%s. They are available from your next call:\n%s"):format(
          #loaded,
          #loaded == 1 and "" or "s",
          table.concat(labels, "\n")
        )
      return { content = { { type = "text", text = text } }, details = { loaded = loaded } }
    end,
  }
end
return M
