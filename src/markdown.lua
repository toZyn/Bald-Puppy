-- Parse plain text first. Only the renderer may emit terminal control sequences.
local M = {}
function M.visible(text)
  local out, inside = {}, false
  for chunk, tag in (text .. "<end>"):gmatch("(.-)(</?[%a_]+>)") do
    if not inside then
      out[#out + 1] = chunk
    end
    if tag == "<think>" or tag == "<thinking>" then
      inside = true
    elseif tag == "</think>" or tag == "</thinking>" then
      if not inside then
        out = {}
      end
      inside = false
    elseif not inside and tag ~= "<end>" then
      out[#out + 1] = tag
    end
  end
  return table.concat(out):gsub("<t?h?i?n?k?i?n?g?$", ""):gsub("^%s+", "")
end
local function cells(line)
  local fields = {}
  for cell in (line:gsub("^%s*|", ""):gsub("|%s*$", "") .. "|"):gmatch("(.-)|") do
    fields[#fields + 1] = cell:match("^%s*(.-)%s*$")
  end
  return fields
end
function M.render(body, w, wrap, color, reset, rgb, log)
  local function emit(line, tone, literal)
    local styles, parts, pos = {}, {}, 1
    local function span(text, code)
      if code and rgb then
        styles[pos] = code
        styles[pos + #text] = "\27[0m" .. reset .. color(tone)
      end
      parts[#parts + 1] = text
      pos = pos + #text
    end
    if literal then
      span(line)
    else
      line = line:gsub("%[([^%]]+)%]%((https?://[^%)]+)%)", "%1 (%2)")
      local i = 1
      while i <= #line do
        local a, b = line:find("[*`~_]", i)
        if not a then
          span(line:sub(i))
          break
        end
        span(line:sub(i, a - 1))
        local mark = line:sub(a, a)
        if line:sub(a + 1, a + 1) == mark and mark ~= "`" then
          mark = mark .. mark
        end
        local stop = line:find(mark, a + #mark, true)
        if
          stop
          and stop > a + #mark
          and mark ~= "~"
          and not (mark == "_" and line:sub(a - 1, a - 1):match("%w"))
        then
          span(
            line:sub(a + #mark, stop - 1),
            mark == "`" and color(81) or mark == "~~" and "\27[9m" or #mark == 2 and "\27[1m" or "\27[3m"
          )
          i = stop + #mark
        else
          span(mark)
          i = a + #mark
        end
      end
    end
    local offset, active = 1, ""
    for _, row in ipairs(wrap(table.concat(parts), w, not literal)) do
      local rendered = { active }
      for j = 1, #row do
        if styles[offset] then
          active = styles[offset]
          rendered[#rendered + 1] = active
        end
        rendered[#rendered + 1] = row:sub(j, j)
        offset = offset + 1
      end
      log[#log + 1] = { table.concat(rendered) .. (rgb and "\27[0m" .. reset or ""), tone, true }
    end
  end
  local lines = {}
  for line in (body .. "\n"):gmatch("([^\n]*)\n") do
    lines[#lines + 1] = line
  end
  local fence, headers, skip
  for i, line in ipairs(lines) do
    local marker, lang = line:match("^%s*([`~][`~][`~])%s*([%w_+#.-]*)")
    if skip then
      skip = false
    elseif marker and (not fence or marker == fence) then
      if fence then
        fence = nil
        emit(("─"):rep(w), 245, true)
      else
        fence = marker
        emit("─ " .. (lang == "" and "code" or lang), 81, true)
      end
    elseif fence then
      emit(line, 252, true)
    elseif
      line:find("|", 1, true)
      and (lines[i + 1] or ""):find("---", 1, true)
      and (lines[i + 1] or ""):match("^[| :%-]+$")
    then
      headers = cells(line)
      skip = true
    elseif headers and line:find("|", 1, true) then
      for j, value in ipairs(cells(line)) do
        emit("**" .. (headers[j] or tostring(j)) .. "**  " .. value, 252)
      end
      emit("", 245)
    else
      headers = nil
      local title = line:match("^#+%s+(.+)")
      if title then
        emit(title, 81)
      elseif line:match("^%-%-%-+$") then
        emit(("─"):rep(w), 245, true)
      else
        line = line
          :gsub("^>%s?", "│ ")
          :gsub("^(%s*)[-*+] %[[xX]%] ", "%1✓ ")
          :gsub("^(%s*)[-*+] %[ %] ", "%1○ ")
          :gsub("^(%s*)[-*+] ", "%1• ")
        emit(line, 252)
      end
    end
  end
end
return M
