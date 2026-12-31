local clock = require("clock")
local wire = require("wire")
local ffi = require("ffi")
local json = require("cjson.safe")
require("process")
ffi.cdef([[
struct pi_pollfd { int fd; short events; short revents; };
int poll(struct pi_pollfd *fds,unsigned long nfds,int timeout);
]])
local function reader()
  local fd = ffi.new("struct pi_pollfd[1]")
  fd[0].events = 1
  local buf = ffi.new("char[8192]")
  local pending, eof = "", false
  return function(wait)
    while true do
      local pos = pending:find("\n", 1, true)
      if pos then
        local line = pending:sub(1, pos - 1)
        pending = pending:sub(pos + 1)
        return line
      end
      if eof then
        if pending == "" then
          return
        end
        local line = pending
        pending = ""
        return line
      end
      local ready = ffi.C.poll(fd, 1, wait and -1 or 0)
      if ready == 0 then
        return
      end
      if ready > 0 then
        local n = ffi.C.read(0, buf, 8192)
        if n <= 0 then
          eof = true
        else
          pending = pending .. ffi.string(buf, n)
        end
        assert(#pending <= 16777216, "RPC record exceeds 16 MiB")
      elseif ffi.errno() ~= 4 then
        error("RPC input failed")
      end
    end
  end
end

return function(app, opts, prompt, reset, getSession)
  local read = reader()
  local function respond(cmd, success, data)
    local reply = { type = "response", id = cmd.id, command = cmd.type or "unknown", success = success }
    if success then
      reply.data = data
    else
      reply.error = tostring(data)
    end
    io.write(wire.encode(reply), "\n")
    io.flush()
  end
  local function handle(cmd)
    local kind, s = cmd.type, app.state
    local session = getSession()
    if kind == "get_tree" then
      return { tree = session.tree(), leafId = session.leafId }
    end
    if kind == "get_entries" then
      local entries, found = {}, cmd.since == nil
      for _, row in ipairs(session.entries) do
        if found then
          entries[#entries + 1] = row
        end
        if row.id == cmd.since then
          found = true
        end
      end
      assert(found, "Unknown entry")
      return { entries = entries, leafId = session.leafId }
    end
    if kind == "compact" then
      return require("compact")(app, session, cmd.customInstructions)
    end
    if kind == "get_messages" then
      return { messages = s.messages }
    end
    if kind == "get_state" then
      return {
        model = opts.runtime.model(),
        sessionName = session.name,
        isStreaming = s.isStreaming,
        isCompacting = false,
        autoCompactionEnabled = opts.autoCompact,
        messageCount = #s.messages,
        pendingMessageCount = #app:peekQueuedMessages(),
        sessionFile = opts.session,
        sessionId = getSession().id,
        steeringMode = app.options.steeringMode or "one-at-a-time",
        followUpMode = app.options.followUpMode or "one-at-a-time",
        thinkingLevel = s.thinkingLevel or "off",
      }
    end
    if kind == "get_last_assistant_text" then
      for i = #s.messages, 1, -1 do
        local m = s.messages[i]
        if m.role == "assistant" then
          local parts = {}
          for _, b in ipairs(m.content) do
            if b.type == "text" then
              parts[#parts + 1] = b.text
            end
          end
          return { text = table.concat(parts) }
        end
      end
      return {}
    end
    if kind == "abort" then
      app:abort()
      return
    end
    if kind == "clear_queue" then
      app:clearAllQueues()
      return
    end
    if kind == "set_steering_mode" or kind == "set_follow_up_mode" then
      assert(cmd.mode == "one-at-a-time" or cmd.mode == "all", "Invalid queue mode")
      app.options[kind == "set_steering_mode" and "steeringMode" or "followUpMode"] = cmd.mode
      return
    end
    if kind == "prompt" or kind == "steer" or kind == "follow_up" then
      assert(type(cmd.message) == "string", "Expected message")
      if cmd.images then
        assert(type(cmd.images) == "table", "Expected image array")
        for _, image in ipairs(cmd.images) do
          assert(
            image.type == "image"
              and type(image.data) == "string"
              and image.mimeType:match("^image/[%w.+%-]+$"),
            "Invalid image"
          )
        end
      end
      if s.isStreaming then
        local mode = kind == "prompt" and cmd.streamingBehavior or kind
        local m = { role = "user", content = { { type = "text", text = cmd.message } }, timestamp = clock() }
        for _, image in ipairs(cmd.images or {}) do
          table.insert(m.content, image)
        end
        if mode == "steer" then
          app:steer(m)
        elseif mode == "followUp" or mode == "follow_up" then
          app:followUp(m)
        else
          error("Specify streamingBehavior while busy")
        end
        return { disposition = "queued" }
      end
      return { disposition = "started" }, cmd.message
    end
    if kind == "new_session" then
      assert(not s.isStreaming, "Agent busy")
      reset()
      return { cancelled = false }
    end
    return opts.runtime.command(cmd)
  end
  local deferred = {}
  local function dispatch(line)
    local cmd, err = json.decode(line)
    if type(cmd) ~= "table" then
      respond({}, false, err or "Expected object")
      return
    end
    if opts.shell and cmd.type ~= "abort_bash" and cmd.type ~= "get_state" then
      deferred[#deferred + 1] = line
      return
    end
    local ok, data, input = pcall(handle, cmd)
    respond(cmd, ok, data)
    if ok and input then
      local success, why = pcall(prompt, input, cmd.images)
      if not success then
        io.stderr:write(tostring(why), "\n")
      end
    end
  end
  app.options.poll = function()
    if #deferred > 0 then
      return
    end
    local line = read(false)
    if line then
      dispatch(line)
    end
  end
  while true do
    local line = table.remove(deferred, 1) or read(true)
    if not line then
      break
    end
    dispatch(line)
  end
end
