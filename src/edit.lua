-- Match in normalized text and apply byte ranges to the untouched source.
local ffi = require("ffi")
local json = require("cjson.safe")
ffi.cdef([[
extern const char uninorm_nfkc[1];
unsigned char *u8_normalize(const void *, const char *, size_t, void *, size_t *);
void free(void *);
]])
local hasUnicode, unicode
for _, name in ipairs({ "libunistring.so.5", "libunistring.so", "unistring" }) do
  hasUnicode, unicode = pcall(ffi.load, name)
  if hasUnicode then break end
end
local M = {}
local function single(v)
  return type(v) == "table" and type(v.oldText) == "string" and type(v.newText) == "string"
end
function M.prepare(input)
  if type(input) ~= "table" then
    return input
  end
  local out = {}
  for k, v in pairs(input) do
    out[k] = v
  end
  local edits = input.edits
  if type(edits) == "string" then
    edits = json.decode(edits) or edits
  end
  if single(edits) then
    edits = { edits }
  end
  if single(input) then
    local list = {}
    if type(edits) == "table" then
      for _, v in ipairs(edits) do
        list[#list + 1] = v
      end
    end
    list[#list + 1] = { oldText = input.oldText, newText = input.newText }
    edits = list
    out.oldText, out.newText = nil, nil
  end
  out.edits = edits
  return out
end
local function lf(s)
  return (s:gsub("\r\n", "\n"):gsub("\r", "\n"))
end
local function fuzzy(s)
  if hasUnicode and s:find("[\128-\255]") then
    local n = ffi.new("size_t[1]")
    local buf = unicode.u8_normalize(unicode.uninorm_nfkc, s, #s, nil, n)
    assert(buf ~= nil, "Cannot normalize Unicode")
    s = ffi.string(buf, n[0])
    ffi.C.free(buf)
  end
  s = s:gsub("\226\128[\152-\155]", "'"):gsub("\226\128[\156-\159]", '"')
  s = s:gsub("\226\128[\144-\149]", "-"):gsub("−", "-"):gsub(" ", " ")
  return ((s .. "\n"):gsub("[ \t\v\f]+\n", "\n"):sub(1, -2))
end
local function spans(s)
  local starts = { 1 }
  for i in s:gmatch("\n()") do
    starts[#starts + 1] = i
  end
  starts[#starts + 1] = #s + 1
  return starts
end
local function widen(source, base, ranges)
  local a, b = spans(source), spans(base)
  assert(#a == #b, "Line count changed during normalization")
  local line, groups = 1, {}
  for _, r in ipairs(ranges) do
    while b[line + 1] <= r.first do
      line = line + 1
    end
    local group = groups[#groups]
    if not group or line > group.lastLine then
      group = { startLine = line, parts = {}, pos = b[line] }
      groups[#groups + 1] = group
    end
    group.parts[#group.parts + 1] = base:sub(group.pos, r.first - 1)
    group.parts[#group.parts + 1] = r.text
    group.pos = r.last + 1
    while b[line + 1] <= r.last do
      line = line + 1
    end
    group.lastLine = line
  end
  local result = {}
  for _, g in ipairs(groups) do
    g.parts[#g.parts + 1] = base:sub(g.pos, b[g.lastLine + 1] - 1)
    result[#result + 1] =
      { first = a[g.startLine], last = a[g.lastLine + 1] - 1, text = table.concat(g.parts) }
  end
  return result
end
function M.apply(raw, edits)
  local bom = raw:match("^\239\187\191") or ""
  local original = raw:sub(#bom + 1)
  local source = lf(original)
  local normalized = fuzzy(source)
  local base = source
  for _, e in ipairs(edits) do
    assert(#e.oldText > 0, "Empty edit target")
    if not source:find(lf(e.oldText), 1, true) then
      base = normalized
      break
    end
  end
  local ranges = {}
  for _, e in ipairs(edits) do
    local target = lf(e.oldText)
    local key = fuzzy(target)
    local first, last = base:find(target, 1, true)
    if not first and #key > 0 then
      first, last = base:find(key, 1, true)
    end
    assert(first, "Could not find oldText")
    local _, finish = normalized:find(key, 1, true)
    if #key > 0 and finish and normalized:find(key, finish + 1, true) then
      error("Multiple matches for oldText", 0)
    end
    ranges[#ranges + 1] = { first = first, last = last, text = lf(e.newText) }
  end
  table.sort(ranges, function(x, y)
    return x.first < y.first
  end)
  for i = 2, #ranges do
    assert(ranges[i].first > ranges[i - 1].last, "Overlapping edits")
  end
  if base ~= source then
    ranges = widen(source, base, ranges)
  end
  local pos, skipped, parts = 1, 0, { bom }
  local nextCRLF = original:find("\r\n", 1, true)
  local function offset(i)
    while nextCRLF and nextCRLF - skipped < i do
      skipped = skipped + 1
      nextCRLF = original:find("\r\n", nextCRLF + 2, true)
    end
    return i + skipped
  end
  local function push(s)
    if s == "" then
      return
    end
    if parts[#parts]:sub(-1) == "\r" and s:sub(1, 1) == "\n" then
      parts[#parts + 1] = "\n"
    end
    parts[#parts + 1] = s
  end
  local lastLF
  for _, r in ipairs(ranges) do
    local start = offset(r.first)
    push(original:sub(pos, start - 1))
    local feed = original:find("\n", start, true)
    if not feed then
      if lastLF == nil then
        lastLF = original:match("^.*()\n") or false
      end
      feed = lastLF
    end
    local ending = "\n"
    if feed and original:sub(feed - 1, feed - 1) == "\r" then
      ending = "\r\n"
    elseif not feed and original:find("\r", 1, true) then
      ending = "\r"
    end
    push((r.text:gsub("\n", ending)))
    pos = offset(r.last + 1)
  end
  push(original:sub(pos))
  local updated = table.concat(parts)
  assert(lf(updated) ~= lf(raw), "No changes made")
  return updated
end
return M
