local M = {}
local function copy(t)
  local out = {}
  for k,v in pairs(t or {}) do out[k] = v end
  return out
end

local function equal(a,b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k,v in pairs(a) do if not equal(v,b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

local function declare(ctx, pending)
  local current, wanted, added, removed = {}, {}, {}, {}
  local index
  for i,m in ipairs(pending) do if m.role == "system" then index = i end end
  local function replay(m)
    for _,name in ipairs(m.toolsRemoved or {}) do current[name] = nil end
    for _,t in ipairs(m.toolsAdded or {}) do current[t.name] = t end
  end
  for _,m in ipairs(ctx.messages) do replay(m) end
  for i,m in ipairs(pending) do if i ~= index then replay(m) end end
  for _,t in ipairs(ctx.tools or {}) do
    local d = {name=t.name, description=t.description, parameters=t.parameters}
    wanted[t.name] = true
    if not equal(current[t.name],d) then added[#added+1] = d end
  end
  for name in pairs(current) do if not wanted[name] then removed[#removed+1] = name end end
  table.sort(removed)
  if index or #added+#removed > 0 then
    local m = index and copy(pending[index]) or {role="system",content="",timestamp=os.time()*1000}
    m.toolsAdded = #added > 0 and added or nil
    m.toolsRemoved = #removed > 0 and removed or nil
    if index then pending[index] = m else table.insert(pending,1,m) end
  end
  return pending
end

local function failure(reason,terminate)
  return {content={{type="text",text=tostring(reason)}},details={},terminate=terminate},true
end

local function execute(ctx,cfg,msg,call,emit,signal)
  local function event(kind,fields)
    fields.type,fields.toolCallId,fields.toolName = kind,call.id,call.name
    emit(fields)
  end
  event("tool_execution_start",{args=call.arguments})
  local function run()
    if msg.stopReason == "length" then
      return failure(('Tool call "%s" was not executed: the response hit the output token limit, so its arguments may be truncated. Re-issue the tool call with complete arguments.'):format(call.name))
    end
    local tool
    for _,t in ipairs(ctx.tools or {}) do if t.name == call.name then tool=t break end end
    if not tool then return failure(cfg.missingToolError and cfg.missingToolError(call) or "Tool "..call.name.." not found") end
    if signal.aborted then return failure("Operation aborted") end
    local args = call.arguments
    if tool.prepareArguments then args = tool.prepareArguments(args) end
    if tool.validate then args = tool.validate(args) end
    local info = {context=ctx,assistantMessage=msg,toolCall=call,args=args}
    local before = cfg.beforeToolCall and cfg.beforeToolCall(info,signal)
    if signal.aborted then return failure("Operation aborted") end
    if before and before.block then return failure(before.reason or "Tool execution was blocked",before.terminate) end
    local ok,result = pcall(tool.execute,call.id,args,signal,function(partial)
      event("tool_execution_update",{args=args,partialResult=partial})
    end)
    if not ok then result = failure(result) end
    info.result,info.isError = result,not ok
    local patch = cfg.afterToolCall and cfg.afterToolCall(info,signal)
    if patch then
      result = copy(result)
      if patch.content then result.structuredContent = nil end
      for k,v in pairs(patch) do
        if k == "isError" then info.isError=v else result[k]=v end
      end
    end
    return result,info.isError
  end
  local ok,result,err = pcall(run)
  if not ok then result,err = failure(result) end
  event("tool_execution_end",{result=result,isError=err})
  return {role="toolResult",toolCallId=call.id,toolName=call.name,content=result.content or {},
    details=result.details,usage=result.usage,isError=err,timestamp=os.time()*1000},result.terminate == true
end

local function loop(prompts,context,config,emit,signal,stream)
  local ctx,cfg,out = copy(context),copy(config),{}
  ctx.messages = copy(ctx.messages)
  signal = signal or {}
  emit = emit or function() end
  stream = assert(stream or cfg.streamFn,"streamFn required")
  local function append(m)
    ctx.messages[#ctx.messages+1],out[#out+1] = m,m
  end
  local function publish(m)
    emit{type="message_start",message=m}
    emit{type="message_end",message=m}
    append(m)
  end
  local function poll(fn) return fn and fn() or {} end
  local function prepare(update)
    update = update or {}
    ctx,cfg.model = update.context or ctx,update.model or cfg.model
    if update.thinkingLevel then cfg.reasoning=update.thinkingLevel end
    if cfg.reasoning=="off" then cfg.reasoning=nil end
    return copy(update.messages)
  end
  emit{type="agent_start"}
  emit{type="turn_start"}
  if prompts then for _,m in ipairs(declare(ctx,copy(prompts))) do publish(m) end end
  local pending,last = poll(cfg.getSteeringMessages)
  while true do
    local batch = {}
    if last then
      if cfg.prepareNextTurn then batch=prepare(cfg.prepareNextTurn(last)) end
      if #pending==0 then pending=poll(cfg.getSteeringMessages) end
      emit{type="turn_start"}
    end
    for _,m in ipairs(pending) do batch[#batch+1]=m end
    for _,m in ipairs(declare(ctx,batch)) do publish(m) end
    if cfg.prepareRequest then
      prepare(cfg.prepareRequest({context=ctx,model=cfg.model,thinkingLevel=cfg.reasoning or "off"},signal))
    end
    local request=copy(ctx)
    request.messages=copy(ctx.messages)
    if cfg.transformContext then request.messages=cfg.transformContext(request.messages,signal) end
    if cfg.convertToLlm then request.messages=cfg.convertToLlm(request.messages) end
    local started=false
    local function update(e)
      if e.type=="start" then
        started=true
        emit{type="message_start",message=copy(e.partial)}
      elseif started then
        emit{type="message_update",message=copy(e.partial),assistantMessageEvent=e}
      end
    end
    local options=copy(cfg)
    options.signal=signal
    if cfg.getApiKey then options.apiKey=cfg.getApiKey(cfg.model.provider) or cfg.apiKey end
    local msg=stream(cfg.model,request,options,update,signal)
    msg.thinkingLevel=cfg.reasoning or "off"
    if not started then emit{type="message_start",message=copy(msg)} end
    emit{type="message_end",message=msg}
    append(msg)
    local failed=msg.stopReason=="error" or msg.stopReason=="aborted"
    local results,again={},false
    if not failed then
      for _,call in ipairs(msg.content) do
        if call.type=="toolCall" then
          local result,terminate=execute(ctx,cfg,msg,call,emit,signal)
          results[#results+1]=result
          publish(result)
          again=again or not terminate
        end
      end
    end
    last={context=ctx,message=msg,toolResults=results,newMessages=out}
    local decision=cfg.finishTurn and cfg.finishTurn(last,signal) or {}
    emit{type="turn_end",message=msg,toolResults=results}
    if failed or decision.action=="end" then break end
    pending=poll(cfg.getSteeringMessages)
    if not again and #pending==0 then
      pending=poll(cfg.getFollowUpMessages)
      if #pending==0 and decision.action~="continue" then break end
    end
  end
  emit{type="agent_end",messages=out}
  return out
end

M.runAgentLoop=loop
function M.runAgentLoopContinue(context,...)
  local last=context.messages[#context.messages]
  if not last then error("Cannot continue: no messages in context",2) end
  if last.role=="assistant" then error("Cannot continue from message role: assistant",2) end
  return loop(nil,context,...)
end

local Agent={}
Agent.__index=Agent
function M.new(options)
  local state=copy(options.initialState)
  state.messages,state.tools=copy(state.messages),copy(state.tools)
  state.model=state.model or options.model
  state.isStreaming,state.pendingToolCalls=false,{}
  return setmetatable({state=state,options=options,listeners={},steering={},followups={}},Agent)
end

function Agent:subscribe(fn)
  self.listeners[#self.listeners+1]=fn
  return function()
    for i,f in ipairs(self.listeners) do
      if f==fn then table.remove(self.listeners,i) break end
    end
  end
end
function Agent:steer(m) self.steering[#self.steering+1]=m end
function Agent:followUp(m) self.followups[#self.followups+1]=m end
function Agent:clearSteeringQueue() self.steering={} end
function Agent:clearFollowUpQueue() self.followups={} end
function Agent:clearAllQueues() self.steering,self.followups={},{} end
function Agent:hasQueuedMessages() return #self.steering+#self.followups>0 end
function Agent:peekQueuedMessages()
  local list=copy(self.steering)
  for _,m in ipairs(self.followups) do list[#list+1]=m end
  return list
end
function Agent:abort() if self.signal then self.signal.aborted=true end end

local function drain(queue,mode)
  if mode~="all" then return {table.remove(queue,1)} end
  local list=copy(queue)
  for i=#queue,1,-1 do queue[i]=nil end
  return list
end

function Agent:_run(prompts)
  local s,cfg=self.state,copy(self.options)
  assert(not s.isStreaming,"Agent is already processing a prompt")
  cfg.model=s.model
  if s.thinkingLevel then cfg.reasoning=s.thinkingLevel end
  cfg.getSteeringMessages=function() return drain(self.steering,cfg.steeringMode) end
  cfg.getFollowUpMessages=function() return drain(self.followups,cfg.followUpMode) end
  self.signal={aborted=false}
  s.isStreaming,s.errorMessage=true,nil
  local function emit(e)
    if e.type=="message_end" then
      s.messages[#s.messages+1]=e.message
      s.streamingMessage=nil
    elseif e.type=="message_start" or e.type=="message_update" then
      s.streamingMessage=e.message
    elseif e.type=="tool_execution_start" then s.pendingToolCalls[e.toolCallId]=true
    elseif e.type=="tool_execution_end" then s.pendingToolCalls[e.toolCallId]=nil
    elseif e.type=="turn_end" then s.errorMessage=e.message.errorMessage
    elseif e.type=="agent_end" then s.isStreaming=false end
    for _,fn in ipairs(copy(self.listeners)) do fn(e,self.signal) end
  end
  local context={messages=s.messages,tools=s.tools}
  local ok,result=pcall(function()
    if prompts then return loop(prompts,context,cfg,emit,self.signal) end
    return M.runAgentLoopContinue(context,cfg,emit,self.signal)
  end)
  self.signal,s.isStreaming,s.streamingMessage,s.pendingToolCalls=nil,false,nil,{}
  if not ok then s.errorMessage=tostring(result) error(result,0) end
  return result
end

function Agent:prompt(input,images)
  if type(input)=="string" then
    local content={{type="text",text=input}}
    for _,image in ipairs(images or {}) do content[#content+1]=image end
    input={role="user",content=content,timestamp=os.time()*1000}
  end
  return self:_run(input.role and {input} or input)
end
function Agent:continue()
  local messages=self.state.messages
  if messages[#messages] and messages[#messages].role=="assistant" then
    local queued=drain(self.steering,self.options.steeringMode)
    if #queued==0 then queued=drain(self.followups,self.options.followUpMode) end
    if #queued>0 then return self:_run(queued) end
  end
  return self:_run()
end
return M
