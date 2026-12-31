-- Validate the JSON Schema subset used by the built-in tools.
local function check(s, v, path)
  path = path or "arguments"
  local function requireValue(ok, why)
    if not ok then
      error(path .. ": " .. why, 0)
    end
  end
  if s.enum then
    local match = false
    for _, item in ipairs(s.enum) do
      if item == v then
        match = true
      end
    end
    requireValue(match, "invalid choice")
  end
  local kind = s.type
  if kind == "object" then
    requireValue(type(v) == "table", "expected object")
    for _, k in ipairs(s.required or {}) do
      requireValue(v[k] ~= nil, "missing " .. k)
    end
    for k, x in pairs(v) do
      requireValue(type(k) == "string", "expected named properties")
      local sub = s.properties and s.properties[k]
      if sub then
        check(sub, x, path .. "." .. k)
      else
        requireValue(s.additionalProperties ~= false, "unexpected " .. k)
      end
    end
  elseif kind == "array" then
    requireValue(type(v) == "table", "expected array")
    for k in pairs(v) do
      requireValue(type(k) == "number" and k >= 1 and k <= #v, "invalid index")
    end
    requireValue(#v >= (s.minItems or 0) and #v <= (s.maxItems or math.huge), "invalid array length")
    for i, x in ipairs(v) do
      check(s.items or {}, x, path .. "[" .. i .. "]")
    end
  elseif kind == "integer" or kind == "number" then
    requireValue(
      type(v) == "number" and math.abs(v) < math.huge and (kind == "number" or v % 1 == 0),
      "expected " .. kind
    )
    requireValue(v >= (s.minimum or -math.huge) and v <= (s.maximum or math.huge), "out of range")
  elseif kind == "string" then
    requireValue(type(v) == "string" and not v:find("%z"), "expected string without NUL")
    requireValue(#v >= (s.minLength or 0), "string too short")
  elseif kind then
    requireValue(type(v) == kind, "expected " .. kind)
  end
  return v
end
return check
