local ffi = require("ffi")
require("posix")
local json = require("cjson.safe")
local function escape(s)
  return (s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end
local function html(session, messages, path)
  assert(type(path) == "string" and not path:find("%z"), "Invalid output path")
  local out = {
    [1] = [[<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none';style-src 'unsafe-inline'"><title>Bald Puppy session</title>
<style>body{font:16px/1.55 system-ui;max-width:54rem;margin:5vh auto;padding:0 1rem;background:#12161c;color:#ecf0f5}h2{color:#75ddc8;font-size:1rem}article{border-top:1px solid #38434e}pre{white-space:pre-wrap;overflow-wrap:anywhere;font-size:.875rem}.user h2{color:#90bbff}.toolResult{color:#adbac9}</style><main>]],
  }
  table.insert(out, "<h1>" .. escape(session.name or "Bald Puppy session") .. "</h1>")
  for _, m in ipairs(messages) do
    local role = escape(m.role)
    table.insert(out, '<article class="' .. role .. '"><h2>' .. role .. "</h2>")
    local blocks = type(m.content) == "string" and { { type = "text", text = m.content } } or m.content
    for _, block in ipairs(blocks or {}) do
      local text = block.text or block.thinking
      if block.type == "toolCall" then
        text = block.name .. " " .. assert(json.encode(block.arguments))
      end
      if block.type == "image" then
        text = "[" .. block.mimeType .. "]"
      end
      if text then
        table.insert(out, "<pre>" .. escape(text) .. "</pre>")
      end
    end
    table.insert(out, "</article>")
  end
  local data = table.concat(out, "\n") .. "</main></html>"
  return data
end
return function(session, messages, path)
  path = path or ("bald-puppy-" .. session.id .. ".html")
  assert(type(path) == "string" and not path:find("%z"), "Invalid output path")
  local fd = ffi.C.open(path, 193, ffi.new("int", 384))
  assert(fd >= 0, "Cannot create export. Choose a new file name.")
  local write = require("posix")
  local ok = pcall(function()
    if path:match("%.jsonl$") then
      local encode = require("wire").encode
      assert(write(fd, encode(session.header) .. "\n"))
      for _, entry in ipairs(session.entries) do
        assert(write(fd, encode(entry) .. "\n"))
      end
    else
      assert(write(fd, html(session, messages, path)))
    end
    assert(ffi.C.fsync(fd) == 0)
  end)
  if ffi.C.close(fd) ~= 0 or not ok then
    os.remove(path)
    error("Export failed")
  end
  return { path = path }
end
