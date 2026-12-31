-- Bind an ephemeral loopback socket. No external network or API keys required.
local ffi = require("ffi")
ffi.cdef([[
struct pi_addr {unsigned short family; unsigned short port; unsigned int address; char pad[8];};
int socket(int,int,int);
int bind(int,const void*,unsigned int);
int getsockname(int,void*,unsigned int*);
int listen(int,int);
int accept(int,void*,void*);
unsigned short ntohs(unsigned short);
long read(int,void*,size_t);
long send(int,const void*,size_t,int);
int close(int);
int usleep(unsigned int);
]])
local C = ffi.C
local server = C.socket(2, 1, 0)
local addr = ffi.new("struct pi_addr", { 2, 0, 0x0100007f })
local len = ffi.new("unsigned int[1]", 16)
assert(C.bind(server, addr, 16) == 0 and C.listen(server, 4) == 0)
assert(C.getsockname(server, addr, len) == 0)
print(C.ntohs(addr.port))
io.flush()
local json = require("cjson.safe")
local seen = {}
while true do
  local fd = C.accept(server, nil, nil)
  assert(fd >= 0)
  local buf = ffi.new("char[8192]")
  local req = ""
  while true do
    local n = C.read(fd, buf, 8192)
    if n <= 0 then
      break
    end
    req = req .. ffi.string(buf, n)
    local i = req:find("\r\n\r\n", 1, true)
    if i and #req - i - 3 >= tonumber(req:lower():match("content%-length: (%d+)")) then
      break
    end
  end
  local path = req:match("^POST (/[^ ]+) ")
  if path then
    seen[path] = (seen[path] or 0) + 1
    local status, body =
      200, 'data: {"choices":[{"delta":{"content":"yes"},"finish_reason":"stop"}]}\r\n\r\ndata: [DONE]'
    if path:find("/retry/") and seen[path] == 1 then
      status, body = 429, '{"error":{"message":"retry later"}}'
    elseif path:find("/denied/") then
      status, body = 401, '{"error":{"message":"denied"}}'
    elseif path:find("/cut/") then
      body = 'data: {"choices":[{"delta":{"content":"partial"}}]}'
    elseif path:find("/slow/") then
      C.usleep(200000)
    elseif path:find("/api/stream") then
      local input = assert(json.decode(req:match("\r\n\r\n(.*)")))
      assert(
        input.options.reasoning == "medium" and input.options.authToken == nil and input.options.apiKey == nil
      )
      body = table.concat({
        'data: {"type":"start"}',
        'data: {"type":"text_start","contentIndex":0}',
        'data: {"type":"text_delta","contentIndex":0,"delta":"hello"}',
        'data: {"type":"text_end","contentIndex":0,"contentSignature":"sig"}',
        'data: {"type":"toolcall_start","contentIndex":1,"id":"x","toolName":"ls"}',
        'data: {"type":"toolcall_end","contentIndex":1,"toolCall":{"type":"toolCall","id":"x","name":"ls","arguments":{}}}',
        'data: {"type":"done","reason":"toolUse"}',
      }, "\r\n")
    end
    local bytes = "HTTP/1.1 "
      .. status
      .. " Test\r\nConnection: close\r\nRetry-After: 0\r\nContent-Length: "
      .. #body
      .. "\r\n\r\n"
      .. body
    C.send(fd, bytes, #bytes, 16384)
  end
  C.close(fd)
end
