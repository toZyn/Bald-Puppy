local json=require"cjson.safe"
local agent=require"agent"
local model=os.getenv("PI_MODEL")
if not model or arg[1]=="--help" then
  print("PI_MODEL=<modelo Ollama> luajit pi.lua [-p texto]")
  os.exit(arg[1]=="--help" and 0 or 1)
end

local function stream(name,ctx,_,update,signal)
  local messages={}
  for i,m in ipairs(ctx.messages) do
    local content=m.content
    if type(content)=="table" then
      local parts={}
      for _,block in ipairs(content) do
        if block.type=="text" then parts[#parts+1]=block.text end
      end
      content=table.concat(parts)
    end
    messages[i]={role=m.role,content=content}
  end
  local body=assert(json.encode{model=name,messages=messages,stream=true})
  local path=os.tmpname()
  local function request()
    local file=assert(io.open(path,"w"))
    local written,err=file:write(body)
    assert(file:close())
    assert(written,err)
    local pipe=assert(io.popen("curl --noproxy '*' -sSN --data-binary @"..path..
      " -H 'Content-Type: application/json' http://127.0.0.1:11434/api/chat"))
    local text=""
    local function partial()
      return {role="assistant",model=name,provider="ollama",content={{type="text",text=text}},timestamp=os.time()*1000}
    end
    local reason,problem
    update{type="start",partial=partial()}
    update{type="text_start",contentIndex=0,partial=partial()}
    for line in pipe:lines() do
      local item,why=json.decode(line)
      if not item or item.error then problem=why or item.error break end
      if signal.aborted then reason="aborted" break end
      local delta=item.message and item.message.content or ""
      if #delta>0 then
        text=text..delta
        update{type="text_delta",contentIndex=0,delta=delta,partial=partial()}
      end
      if item.done then reason=item.done_reason=="length" and "length" or "stop" break end
    end
    pipe:close()
    local msg=partial()
    msg.stopReason=reason or "error"
    if not reason then msg.errorMessage=problem or "Ollama no completó la respuesta" end
    update{type="text_end",contentIndex=0,content=text,partial=msg}
    return msg
  end
  local ok,result=pcall(request)
  os.remove(path)
  if not ok then error(result) end
  return result
end

local app=agent.new{model=model,streamFn=stream}
app:subscribe(function(e)
  local part=e.assistantMessageEvent
  if part and part.type=="text_delta" then io.write(part.delta) io.flush() end
end)
local function prompt(text)
  app:prompt(text)
  print()
  if app.state.errorMessage then io.stderr:write(app.state.errorMessage,"\n") os.exit(1) end
end
if arg[1]=="-p" then
  prompt(assert(arg[2],"Falta el texto"))
else
  while true do
    io.write("> ") io.flush()
    local line=io.read("*l")
    if not line or line=="/quit" then break end
    if line~="" then prompt(line) end
  end
end
