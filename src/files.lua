local ffi = require("ffi")
local M = {}
local function mime(s)
  if s:sub(1, 8) == "\137PNG\r\n\26\n" then
    return "image/png"
  end
  if s:sub(1, 3) == "\255\216\255" then
    return "image/jpeg"
  end
  if s:match("^GIF8[79]a") then
    return "image/gif"
  end
  if s:match("^RIFF....WEBP") then
    return "image/webp"
  end
  if s:sub(1, 2) == "BM" and s:sub(7, 10) == "\0\0\0\0" then
    return "image/bmp"
  end
end
local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local bytes = ffi.new("unsigned char[64]")
ffi.copy(bytes, alphabet, 64)
local function base64(data)
  local n = #data
  local output = ffi.new("unsigned char[?]", math.ceil(n / 3) * 4 + 1)
  local pos = 0
  for i = 1, n, 3 do
    local a, b, c = data:byte(i, i + 2)
    local v = a * 65536 + (b or 0) * 256 + (c or 0)
    output[pos] = bytes[bit.rshift(v, 18)]
    output[pos + 1] = bytes[bit.band(bit.rshift(v, 12), 63)]
    output[pos + 2] = b and bytes[bit.band(bit.rshift(v, 6), 63)] or 61
    output[pos + 3] = c and bytes[bit.band(v, 63)] or 61
    pos = pos + 4
  end
  return ffi.string(output, pos)
end
local function size(n)
  if n < 1024 then
    return n .. "B"
  end
  if n < 1048576 then
    return ("%.1fKB"):format(n / 1024)
  end
  return ("%.1fMB"):format(n / 1048576)
end
local function image(file, kind)
  local raw = assert(file:read(16777217))
  assert(#raw <= 16777216, "Image exceeds 16 MiB")
  return { type = "image", mimeType = kind, data = base64(raw) }
end
local function withFile(path, fn)
  local file = assert(io.open(path, "rb"))
  local ok, result = pcall(function()
    local prefix, err = file:read(12)
    if err then
      error(err)
    end
    assert(file:seek("set", 0))
    return fn(file, mime(prefix or ""))
  end)
  file:close()
  if not ok then
    error(result, 0)
  end
  return result
end
function M.attachment(path)
  return withFile(path, function(file, kind)
    if kind then
      return image(file, kind)
    end
    local text = file:read(16777217) or ""
    assert(#text <= 16777216 and not text:find("%z"), "Invalid text attachment")
    return { type = "text", text = ("<file name=%q>\n%s\n</file>"):format(path, text) }
  end)
end
local function textResult(content, details)
  return { content = { { type = "text", text = content } }, details = details }
end
local function selectLines(file, a, signal)
  local start = a.offset or 1
  local stop = start + (a.limit or math.huge)
  local line, selected, total, first, last = 1, 0, 0, 0, 0
  local parts, lines = {}, {}
  local length = 0
  local function finish()
    if line >= start and line < stop then
      if selected == 0 then
        first = length
      else
        total = total + 1
      end
      total = total + length
      selected = selected + 1
      last = length
      if selected <= 2001 and total <= 51200 then
        lines[#lines + 1] = table.concat(parts)
      end
    end
    parts = {}
    length = 0
    line = line + 1
  end
  while true do
    if signal and signal.poll then
      signal.poll()
    end
    if signal and signal.aborted then
      error("Operation aborted")
    end
    local data, err = file:read(65536)
    if err then
      error(err)
    end
    if not data then
      break
    end
    if data:find("%z") then
      error("Binary file")
    end
    local from = 1
    repeat
      local nl = data:find("\n", from, true)
      local count = (nl or #data + 1) - from
      if line >= start and line < stop then
        length = length + count
        if selected <= 2000 and total + length <= 51200 then
          parts[#parts + 1] = data:sub(from, from + count - 1)
        end
      end
      if not nl then
        break
      end
      finish()
      from = nl + 1
    until from > #data
  end
  finish()
  local all = line - 1
  if start > all then
    error(("Offset %d is beyond end of file (%d lines total)"):format(start, all), 0)
  end
  local count = selected - (last == 0 and 1 or 0)
  if count <= 2000 and total <= 51200 then
    local content = table.concat(lines, "\n")
    if all >= stop then
      content = content
        .. ("\n\n[%d more lines in file. Use offset=%d to continue.]"):format(all - stop + 1, stop)
    end
    return textResult(content)
  end
  local output = math.min(#lines, 2000, count)
  local text = table.concat(lines, "\n", 1, output)
  local reason = output >= 2000 and "lines" or "bytes"
  local details = {
    truncation = {
      content = text,
      truncated = true,
      truncatedBy = reason,
      totalLines = count,
      totalBytes = total,
      outputLines = output,
      outputBytes = #text,
      lastLinePartial = false,
      firstLineExceedsLimit = first > 51200,
      maxBytes = 51200,
      maxLines = 2000,
    },
  }
  if first > 51200 then
    text = ("[Line %d is %s, exceeds 50.0KB limit. Use bash: sed -n '%dp' %s | head -c 51200]"):format(
      start,
      size(first),
      start,
      a.path
    )
  else
    text = text
      .. ("\n\n[Showing lines %d-%d of %d%s. Use offset=%d to continue.]"):format(
        start,
        start + output - 1,
        all,
        reason == "bytes" and " (50.0KB limit)" or "",
        start + output
      )
  end
  return textResult(text, details)
end
function M.read(_, a, signal)
  return withFile(a.path, function(file, kind)
    if not kind then
      return selectLines(file, a, signal)
    end
    local result = textResult("Read image file " .. a.path .. " [" .. kind .. "]")
    result.content[2] = image(file, kind)
    return result
  end)
end
return M
