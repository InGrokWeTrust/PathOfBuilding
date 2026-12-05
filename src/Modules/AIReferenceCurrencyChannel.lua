-- Private native UI to optional local currency worker. No external transport.
-- Only the explicit confirmed UI action may call submit. Readiness is not consent.
local M={}
local sequence,pending=0,nil
local MAX=24
local source="ggg_currency_exchange"
local function hex(v,n) return type(v)=="string" and #v==n and not v:find("[^0-9a-f]") end
local function int(v,lo,hi) return type(v)=="number" and v==v and v%1==0 and v>=lo and v<=hi end
local function fields(t,names)
    if type(t)~="table" then return false end
    local allowed={}
    for k in names:gmatch("%S+") do allowed[k]=true;if t[k]==nil then return false end end
    for k in pairs(t) do if not allowed[k] then return false end end
    return true
end
local function equal(a,b)
    if type(a)~="table" or type(b)~="table" then return false end
    for k,v in pairs(a) do if b[k]~=v then return false end end
    for k,v in pairs(b) do if a[k]~=v then return false end end
    return true
end
local function scope(v,commit)
    return fields(v,"sourceCommit inputSHA256 referenceInputSHA256 league realm patch treeVersion")
        and hex(commit,40) and v.sourceCommit==commit and hex(v.inputSHA256,64) and hex(v.referenceInputSHA256,64)
        and type(v.league)=="string" and #v.league>0 and #v.league<=80 and not v.league:find("[%c%^<>]")
        and v.league==v.league:match("^%s*(.-)%s*$")
        and (v.realm=="pc" or v.realm=="xbox" or v.realm=="sony")
        and type(v.patch)=="string" and #v.patch<=16 and v.patch:match("^3%.%d+%.%d+[%a]?$")~=nil
        and type(v.treeVersion)=="string" and #v.treeVersion<=32 and v.treeVersion:match("^3_%d+$")~=nil
end
local function session()
    local root,dir,commit=os.getenv("LOCALAPPDATA"),os.getenv("POB_AI_REFERENCE_DIR"),os.getenv("POB_AI_REFERENCE_COMMIT")
    if os.getenv("POB_AI_CURRENCY_READY")~="1" or not root or not dir or not hex(commit,40) then return nil end
    root=root:gsub("\\","/"):gsub("/+$","").."/PoBTradeBridge/"
    dir=dir:gsub("\\","/")
    if dir:sub(1,#root):lower()~=root:lower() or not dir:sub(#root+1):match("^reference%-session%-[%w_%-]+$") then return nil end
    return dir.."/",commit
end
function M.ready() return session()~=nil end
local function draft(sc,commit,id,now,hour,confirmed)
    if confirmed~=true or not scope(sc,commit) or not int(id,1,MAX) or not int(now,7200,1e12)
        or hour~=math.floor(now/3600)*3600-3600 then return nil end
    local copy={};for k,v in pairs(sc) do copy[k]=v end
    return {version=1,job=id,scope=copy,source=source,approvedAt=now,hour=hour,
        intent="user_confirmed_one_public_currency_request"}
end
local failures={request_invalid=true,scope_invalid=true,scope_changed=true,approval_declined=true,
    approval_required=true,approval_expired=true,source_blocked=true,receipt_invalid=true,
    provider_unavailable=true,provider_unconfigured=true}
local function validate(v,job)
    if type(v)~="table" or v.version~=1 or v.job~=job.id then return nil,"receipt_invalid" end
    if v.status=="failed" and fields(v,"version job status reason") and failures[v.reason] then return nil,v.reason end
    if v.status~="returned" or not fields(v,"version job status receipt") then return nil,"receipt_invalid" end
    local r=v.receipt
    if not fields(r,"version scope hour source status rates") or r.version~=1 or r.hour~=job.hour
        or r.source~=source or not equal(r.scope,job.scope) then return nil,"receipt_invalid" end
    -- Market.currencyPlan validates all rate fields, freshness and approved snapshot.
    return r
end
local function reap()
    if not pending then return end
    local job=pending
    if GetTime()-job.started>90000 then job.state="timeout";return end
    if job.nextPoll and GetTime()<job.nextPoll then return end
    job.nextPoll=GetTime()+1000
    local f=io.open(job.dir.."currency-result-"..job.id..".json","rb")
    if not f then return end
    local ok,raw=pcall(f.read,f,16385);f:close()
    pending=nil;job.state="failed";job.reason="receipt_invalid"
    if not ok or type(raw)~="string" or #raw>16384 then return end
    local decoded,value,pos,err=pcall(require("dkjson").decode,raw)
    if not decoded or err or type(value)~="table" or (pos and raw:sub(pos):find("%S")) then return end
    local r,reason=validate(value,job)
    job.receipt=r;job.reason=reason
    if r then job.state="returned" end
end
function M.submit(sc,hour,confirmed)
    reap()
    if pending then return nil,"busy" end
    local dir,commit=session()
    if not dir then return nil,"provider_unconfigured" end
    local id=sequence+1
    local value=draft(sc,commit,id,os.time(),hour,confirmed)
    if not value then return nil,"request_invalid" end
    local path=dir.."currency-"..id
    for _,suffix in ipairs({".json",".tmp"}) do
        local check=io.open(path..suffix,"rb")
        if check then check:close();return nil,"request_invalid" end
    end
    local raw=require("dkjson").encode(value)
    if type(raw)~="string" or #raw>4096 then return nil,"request_invalid" end
    local f=io.open(path..".tmp","wb")
    if not f then return nil,"provider_unavailable" end
    local wrote,res=pcall(f.write,f,raw)
    local closed,closeResult=pcall(f.close,f)
    if not wrote or not res or not closed or not closeResult or not os.rename(path..".tmp",path..".json") then
        os.remove(path..".tmp");return nil,"provider_unavailable"
    end
    sequence=id
    pending={id=id,dir=dir,scope=value.scope,hour=hour,started=GetTime(),state="pending"}
    return pending
end
function M.poll(job)
    if type(job)~="table" then return "failed",nil,"receipt_invalid" end
    reap()
    return job.state,job.receipt,job.reason
end
function M.fixture()
    local n=0;local function check(v) assert(v,"currency channel fixture "..(n+1));n=n+1 end
    local c=string.rep("a",40)
    local s={sourceCommit=c,inputSHA256=string.rep("b",64),referenceInputSHA256=string.rep("c",64),
        league="Fixture",realm="pc",patch="3.30.0",treeVersion="3_29"}
    local d=draft(s,c,1,7201,3600,true)
    check(d and d.scope~=s and equal(d.scope,s) and d.approvedAt==7201 and d.hour==3600)
    check(d.intent=="user_confirmed_one_public_currency_request" and d.source==source)
    check(not draft(s,c,1,7201,3600,false))
    check(not draft(s,c,1,7201,3600,"true"))
    check(not draft(s,c,1,7201,0,true))
    check(not draft(s,c,25,7201,3600,true))
    check(not draft(s,string.rep("d",40),1,7201,3600,true))
    s.league=" Fixture";check(not draft(s,c,1,7201,3600,true));s.league="Fixture"
    s.realm="poe2";check(not draft(s,c,1,7201,3600,true));s.realm="pc"
    s.extra=true;check(not draft(s,c,1,7201,3600,true));s.extra=nil
    local job={id=1,scope=d.scope,hour=3600}
    local r={version=1,scope=s,hour=3600,source=source,status="observed",rates={}}
    local v={version=1,job=1,status="returned",receipt=r}
    check(validate(v,job)==r)
    v.job=2;check(not validate(v,job));v.job=1
    r.hour=7200;check(not validate(v,job));r.hour=3600
    s.league="Other";check(not validate(v,job));s.league="Fixture"
    r.extra=1;check(not validate(v,job));r.extra=nil
    v.approval=true;check(not validate(v,job));v.approval=nil
    local _,reason=validate({version=1,job=1,status="failed",reason="source_blocked"},job)
    check(reason=="source_blocked")
    local _,bad=validate({version=1,job=1,status="failed",reason="secret"},job)
    check(bad=="receipt_invalid")
    return n,n
end
return M
