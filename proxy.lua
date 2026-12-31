local json = require("cjson.safe")
local clock = require("clock")
local wire = require("wire")
local http = require("http")
local M = {}
local fields = {
  "temperature",
  "samplingParams",
  "maxTokens",
  "reasoning",
  "cacheRetention",
  "sessionId",
  "disableContinuation",
  "headers",
  "metadata",
  "transport",
  "thinkingBudgets",
  "maxRetryDelayMs",
}
function M.payload(model, ctx, opts)
  local serialized = {}
  for _, k in ipairs(fields) do
    serialized[k] = opts[k]
  end
  return wire.encode({ model = model, context = { messages = ctx.messages }, options = serialized })
end
local function consume(lines, msg, emit, signal)
  local arguments = {}
  for line in lines do
    if signal.aborted then
      error("Request aborted by user", 0)
    end
    local raw = line:match("^data:%s*(.+)")
    if raw then
      local e = assert(json.decode(raw))
      local kind = e.type
      if kind == "done" or kind == "error" then
        msg.stopReason = e.reason
        msg.usage = e.usage or msg.usage
        msg.errorMessage = e.errorMessage
        msg.providerThinkingLevel = e.providerThinkingLevel
        if kind == "done" and next(arguments) and e.reason ~= "length" then
          error("Incomplete tool call")
        end
        return msg
      elseif kind == "start" then
        emit({ type = "start", partial = msg })
      else
        local field, phase = kind:match("^(%a+)_(%a+)$")
        if field == "text" or field == "thinking" or field == "toolcall" then
          local i = e.contentIndex + 1
          local block = msg.content[i]
          local expected = field == "toolcall" and "toolCall" or field
          local out = { type = kind, contentIndex = e.contentIndex, partial = msg }
          if phase == "start" then
            assert(i == #msg.content + 1, "Unexpected content index")
            if field == "toolcall" then
              msg.content[i] = { type = "toolCall", id = e.id, name = e.toolName, arguments = {} }
              arguments[i] = ""
            else
              msg.content[i] = { type = field, [field] = "" }
            end
          else
            assert(
              block and block.type == expected,
              "Received " .. kind .. " for non-" .. expected .. " content"
            )
            if phase == "delta" then
              out.delta = e.delta
              if field == "toolcall" then
                arguments[i] = arguments[i] .. e.delta
                block.arguments = json.decode(arguments[i]) or block.arguments
              else
                block[field] = block[field] .. e.delta
              end
            elseif phase == "end" then
              if field == "toolcall" then
                assert(type(e.toolCall.arguments) == "table", "Missing tool arguments")
                msg.content[i] = e.toolCall
                out.toolCall = e.toolCall
                arguments[i] = nil
              else
                block[field .. "Signature"] = e.contentSignature
                out.content = block[field]
              end
            end
          end
          emit(out)
        end
      end
    end
  end
  error("Connection closed by proxy server before the response completed", 0)
end
function M.stream(model, context, options, emit, signal)
  signal = signal or options.signal or {}
  local msg = {
    role = "assistant",
    model = model.id,
    api = model.api,
    provider = model.provider,
    stopReason = "pending",
    timestamp = clock(),
    content = {},
    usage = {
      input = 0,
      output = 0,
      cacheRead = 0,
      cacheWrite = 0,
      totalTokens = 0,
      cost = { input = 0, output = 0, cacheRead = 0, cacheWrite = 0, total = 0 },
    },
  }
  local ok, why = pcall(function()
    local url = assert(options.proxyUrl):gsub("/$", "") .. "/api/stream"
    local headers =
      { "Authorization: Bearer " .. assert(options.authToken), "Content-Type: application/json" }
    http(url, headers, M.payload(model, context, options), signal, { maxRetries = 0 }, function(lines)
      return consume(lines, msg, emit, signal)
    end)
  end)
  if not ok then
    msg.stopReason = signal.aborted and "aborted" or "error"
    msg.errorMessage = tostring(why)
  end
  return msg
end
return M
