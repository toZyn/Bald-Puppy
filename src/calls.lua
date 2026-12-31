local json = require("cjson.safe")
local M = {}

function M.summary(items)
  local counts, first, failed, distinct = {}, nil, 0, 0
  for _, item in ipairs(items) do
    local name = item.tool
    if not counts[name] then
      distinct = distinct + 1
    end
    counts[name] = (counts[name] or 0) + 1
    if not first or counts[name] > counts[first] then
      first = name
    end
    if item.failed then
      failed = failed + 1
    end
  end
  local n = counts[first]
  local text = first:gsub("^%l", string.upper)
    .. " was called "
    .. (n == 1 and "once" or n == 2 and "twice" or n .. " times")
  local other = #items - n
  if other > 0 then
    text = text .. (distinct == 2 and ", and one other tool was used" or ", and other tools were used")
  end
  if failed > 0 then
    text = text .. ". " .. failed .. " failed"
  end
  return text .. ".", failed > 0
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
      if messages[i].role == "user" then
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
