local json = require("cjson.safe")
local M = {}

local function times(n)
  return n == 2 and "twice" or (n .. " times")
end

local function join(list, conjunction)
  if #list < 2 then
    return list[1] or ""
  end
  if not conjunction then
    return table.concat(list, ", ")
  end
  if #list == 2 then
    return list[1] .. " and " .. list[2]
  end
  local head = {}
  for i = 1, #list - 1 do
    head[i] = list[i]
  end
  return table.concat(head, ", ") .. ", and " .. list[#list]
end

function M.summary(items)
  local order, byName, anyFailed = {}, {}, false
  for _, item in ipairs(items) do
    local name = tostring(item.tool or "tool")
    local entry = byName[name]
    if not entry then
      entry = { name = name, count = 0, failed = 0 }
      byName[name] = entry
      order[#order + 1] = entry
    end
    entry.count = entry.count + 1
    if item.failed then
      entry.failed = entry.failed + 1
      anyFailed = true
    end
  end
  local main, failures = {}, {}
  for _, e in ipairs(order) do
    local name = e.name:gsub("^%l", string.upper)
    local n, f = e.count, e.failed
    if f == 0 then
      main[#main + 1] = name .. " ran " .. (n > 1 and times(n) .. " " or "") .. "successfully"
    elseif f == n then
      failures[#failures + 1] = name .. " failed" .. (n > 1 and " " .. times(n) or "")
    else
      local ran = name .. " ran " .. times(n)
      local failed = f == 1 and "one" or tostring(f)
      if #order == 1 then
        main[1] = ran .. "; " .. failed .. " failed"
      else
        main[#main + 1] = ran .. " with " .. failed .. (f == 1 and " failure" or " failures")
      end
    end
  end
  local text
  if #failures == 0 then
    text = join(main, true)
  elseif #main == 0 then
    text = join(failures, true)
  else
    text = join(main, false) .. ", while " .. join(failures, true)
  end
  return text .. ".", anyFailed
end

function M.continues(m)
  return m.role == "user" and (m.continuation or m.compactedTurn) or false
end

function M.hasText(m)
  if m.role ~= "assistant" then
    return false
  end
  local md = require("markdown")
  local blocks = type(m.content) == "string" and { { type = "text", text = m.content } } or m.content
  for _, b in ipairs(blocks or {}) do
    if b.type == "text" and md.visible(b.text or ""):match("%S") then
      return true
    end
  end
  return false
end

local function encode(value)
  return json.encode(value) or "[Unable to encode stored value]"
end

-- Call IDs can recur in a later response. Pair each result with the most recent open call.
function M.inspect(messages, query)
  local calls, pending = {}, {}
  local all = query == "all"
  local start = 1
  if not all then
    for i = #messages, 1, -1 do
      if messages[i].role == "user" and (not M.continues(messages[i]) or messages[i].compactedTurn) then
        start = i + 1
        break
      end
    end
  end
  for i = start, #messages do
    local m = messages[i]
    if m.role == "assistant" and type(m.content) == "table" then
      for _, b in ipairs(m.content) do
        if b.type == "toolCall" then
          local entry = { name = b.name, id = b.id, args = b.arguments }
          calls[#calls + 1] = entry
          if b.id then
            pending[b.id] = entry
          end
        end
      end
    elseif m.role == "toolResult" then
      local entry = pending[m.toolCallId]
      if not entry then
        entry = { name = m.toolName, id = m.toolCallId }
        calls[#calls + 1] = entry
      end
      entry.result = m
      if m.toolCallId then
        pending[m.toolCallId] = nil
      end
    end
  end
  local rows = {}
  for i, entry in ipairs(calls) do
    if all or query == "" or query == entry.name or tonumber(query) == i then
      local result = entry.result
      rows[#rows + 1] = ("#%d  %s  ·  %s"):format(
        i,
        entry.name,
        result and (result.isError and "Failed" or "Completed") or "No result"
      )
      if entry.id then
        rows[#rows + 1] = "ID  " .. entry.id
      end
      if result and result.durationMs then
        rows[#rows + 1] = "Duration  " .. result.durationMs .. " ms"
      end
      rows[#rows + 1] = "Arguments\n" .. (entry.args and encode(entry.args) or "[Not retained]")
      if result then
        rows[#rows + 1] = "Result"
        if type(result.content) == "string" then
          rows[#rows + 1] = result.content
        else
          for _, block in ipairs(result.content or {}) do
            rows[#rows + 1] = block.type == "text" and block.text
              or block.type == "image" and ("[Image · " .. (block.mimeType or "binary") .. "]")
              or encode(block)
          end
        end
        for _, key in ipairs({ "details", "usage", "structuredContent" }) do
          if result[key] and (type(result[key]) ~= "table" or next(result[key])) then
            rows[#rows + 1] = key .. "\n" .. encode(result[key])
          end
        end
      end
      rows[#rows + 1] = ""
    end
  end
  return #rows == 0 and "No matching calls. Use /calls all for session history." or table.concat(rows, "\n")
end
return M
