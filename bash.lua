local spawn = require("process")
local clock = require("clock")
local M = {}
local function quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end
function M.run(command, signal, timeout, update)
  assert(type(command) == "string" and #command > 0 and not command:find("%z"), "Expected Bash command")
  local started = clock(1)
  local child = spawn(
    "exec "
      .. (timeout and "timeout --foreground -k 2 " .. timeout .. " " or "")
      .. "bash -c "
      .. quote(command),
    signal,
    true
  )
  local tail, bytes, count = "", 0, 0
  local last = started
  local path, file, why
  local function save(data)
    if file then
      local ok, err = file:write(data)
      if not ok then
        file:close()
        os.remove(path)
        file, path, why = nil, nil, err
      end
    end
  end
  local ok, err = pcall(function()
    for chunk in child.chunk do
      local _, n = chunk:gsub("\n", "")
      count = count + n
      bytes = bytes + #chunk
      if
        not file
        and not why
        and (bytes > 51200 or count > 2000 or count == 2000 and chunk:sub(-1) ~= "\n")
      then
        path = os.tmpname()
        file, why = io.open(path, "wb")
        if not file then
          os.remove(path)
          path = nil
        end
        save(tail)
      end
      save(chunk)
      tail = (tail .. chunk):sub(-51200)
      if update and clock(1) - last >= 100 then
        last = clock(1)
        update({ content = { { type = "text", text = tail } } })
      end
    end
  end)
  local code = child.close(not ok)
  if file then
    local done, problem = file:close()
    if not done then
      os.remove(path)
      path, why = nil, problem
    end
  end
  if not ok then
    error(err, 0)
  end
  local total = count + ((bytes > 0 and tail:sub(-1) ~= "\n") and 1 or 0)
  local truncated = bytes > 51200 or total > 2000
  if truncated then
    if bytes > 51200 then
      local first = tail:find("\n", 1, true)
      if first and first < #tail then
        tail = tail:sub(first + 1)
      end
    end
    local i = 0
    for at in tail:reverse():gmatch("\n()") do
      if at > 2 then
        i = i + 1
      end
      if i == 2000 then
        tail = tail:sub(#tail - at + 3)
        break
      end
    end
    tail = tail:gsub("^[\128-\191]+", "")
  end
  local result = {
    output = tail,
    cancelled = signal and signal.aborted or false,
    truncated = truncated,
    fullOutputPath = path,
    fullOutputError = why,
  }
  if not result.cancelled then
    result.exitCode = code
  end
  return result,
    { totalBytes = bytes, totalLines = total, outputBytes = #tail, wallTime = (clock(1) - started) / 1000 }
end
function M.execute(_, args, signal, update)
  local res, info = M.run(args.command, signal, args.timeout, update)
  local text = res.output == "" and "(no output)" or res.output
  if res.truncated then
    text = text
      .. "\n\n[Output truncated. "
      .. (res.fullOutputPath and "Full output: " .. res.fullOutputPath or tostring(res.fullOutputError))
      .. "]"
  end
  if res.cancelled then
    text = text .. "\n\nOperation aborted"
  elseif res.exitCode == 124 and args.timeout then
    text = text .. "\n\nCommand timed out after " .. args.timeout .. " seconds"
  elseif res.exitCode ~= 0 then
    text = text .. "\n\nCommand exited with code " .. res.exitCode
  end
  local details
  if res.truncated then
    details =
      { truncation = info, fullOutputPath = res.fullOutputPath, fullOutputError = res.fullOutputError }
  end
  return {
    isError = res.cancelled or res.exitCode ~= 0,
    content = { { type = "text", text = text } },
    details = details,
    structuredContent = {
      output = res.output,
      truncated = res.truncated,
      exit_code = res.exitCode,
      wall_time_seconds = info.wallTime,
      full_output_path = res.fullOutputPath,
      full_output_error = res.fullOutputError,
    },
  }
end
return M
