local p = assert(
  io.popen(
    [[{ sleep 0.2; printf '/help\r'; sleep 0.1; printf '\014'; sleep 0.1; printf '\033'; sleep 0.1; printf '/quit\r'; sleep 0.1; } | TERM=xterm-256color timeout 4 script -qefc 'luajit pi.lua --no-tools --no-session --model test' /dev/null]]
  )
)
local bytes = p:read("*a")
p:close()
assert(bytes:find("\27[?1049h", 1, true) and bytes:find("\27[?1049l", 1, true))
assert(bytes:find("Select model", 1, true))
print("terminal entered and exited ok")
