-- Private remembered reference and explicit approval identity. No raw XML,
-- target payload, market data or network permission. Local trust boundary.
local M={}
local function pathOK(path)
    if type(path)~="string" or #path<7 or #path>4096 or path:find("[%c]") then return false end
    local p=path:gsub("\\","/")
    if not p:match("^%a:/") or p:sub(-4):lower()~=".xml" or p:sub(4):find('[:*?"<>|]') or p:find("//",1,true) then return false end
    for part in p:sub(4):gmatch("[^/]+") do
        if part=="." or part==".." or part:match("[%. ]$") then return false end
    end
    return true
end
local function hex(s,n) return type(s)=="string" and #s==n and not s:find("[^0-9a-f]") end
local function approvalOK(a)
    if type(a)~="table" or a.version~=1 or not hex(a.engine,64)
        or not hex(a.sourceCommit,40) or not hex(a.digest,64) then return false end
    for k in pairs(a) do if k~="version" and k~="engine" and k~="sourceCommit" and k~="digest" then return false end end
    return true
end
local function fingerprint(t)
    if type(t)~="table" or t.version~=1 or t.mode~="configured" or t.uptime~="unverified"
        or not hex(t.inputSHA256,64) or not hex(t.referenceInputSHA256 or t.inputSHA256,64)
        or type(t.assumptions)~="string" or #t.assumptions<1 or #t.assumptions>65536
        or type(t.treeVersion)~="string" or type(t.targetVersion)~="string" then return nil end
    local fields={}
    local function add(v)
        if type(v)=="number" then
            if v~=v or math.abs(v)>=math.huge then return false end
            v=string.format("%.17g",v)
        elseif type(v)~="string" then return false end
        fields[#fields+1]=#v..":"..v
        return true
    end
    for _,k in ipairs({"version","mode","uptime","inputSHA256","treeVersion","targetVersion","assumptions",
        "level","minimumDPS","minimumEHP","physicalMaxHit","chaosMaxHit","life","freeLife","mana","freeMana"}) do
        if not add(t[k]) then return nil end
    end
    if not add(t.referenceInputSHA256 or t.inputSHA256) then return nil end
    if t.normalisation then
        if type(t.normalisation)~="table" then return nil end
        add("normalised")
        for _,k in ipairs({"slot","from","to","position","before","after"}) do
            if not add(t.normalisation[k]) then return nil end
        end
    else add("original") end
    return require("sha2").sha256(table.concat(fields))
end
function M.approval(target,engine,commit)
    if not hex(engine,64) or not hex(commit,40) or type(target)~="table" or target.sourceCommit~=commit then return nil end
    local digest=fingerprint(target)
    if not digest then return nil end
    return {version=1,engine=engine,sourceCommit=commit,digest=digest}
end
function M.approvalMatches(a,target,engine,commit)
    local current=M.approval(target,engine,commit)
    return approvalOK(a) and current~=nil and a.engine==current.engine and a.digest==current.digest
end
function M.validate(v)
    if type(v)~="table" or v.version~=1 or not pathOK(v.path) or not hex(v.inputSHA256,64)
        or type(v.preview)~="boolean" then return nil end
    for k in pairs(v) do if k~="version" and k~="path" and k~="inputSHA256" and k~="preview" and k~="approval" then return nil end end
    if v.approval~=nil and not approvalOK(v.approval) then return nil end
    return {version=1,path=v.path,inputSHA256=v.inputSHA256,preview=v.preview,approval=v.approval}
end
function M.matches(v,snapshot)
    return M.validate(v) and type(snapshot)=="table" and snapshot.path==v.path and type(snapshot.raw)=="string"
        and require("sha2").sha256(snapshot.raw)==v.inputSHA256 or false
end
local function location()
    local root,dir,commit=os.getenv("LOCALAPPDATA"),os.getenv("POB_AI_REFERENCE_DIR"),os.getenv("POB_AI_REFERENCE_COMMIT")
    if not root or not dir or not hex(commit,40) then return nil end
    root=root:gsub("\\","/"):gsub("/+$","").."/PoBTradeBridge/"
    dir=dir:gsub("\\","/")
    if dir:sub(1,#root):lower()~=root:lower() or not dir:sub(#root+1):match("^reference%-session%-[%w_%-]+$") then return nil end
    return root.."remembered-reference-v1.json"
end
function M.load()
    local path=location()
    if not path then return nil end
    local f=io.open(path,"rb")
    if not f then return nil end
    local ok,raw=pcall(f.read,f,32769);f:close()
    if not ok or type(raw)~="string" or #raw>32768 then return nil end
    local decoded,v,pos,err=pcall(require("dkjson").decode,raw)
    if not decoded or err or (pos and raw:sub(pos):find("%S")) then return nil end
    return M.validate(v)
end
function M.save(snapshot,preview,approval)
    local path=location()
    if not path or type(snapshot)~="table" or type(snapshot.raw)~="string" then return false end
    local v=M.validate({version=1,path=snapshot.path,inputSHA256=require("sha2").sha256(snapshot.raw),preview=preview==true,approval=approval})
    if not v then return false end
    local raw=require("dkjson").encode(v)
    if type(raw)~="string" or #raw>32768 then return false end
    local tmp=path..".tmp"
    local f=io.open(tmp,"wb")
    if not f then return false end
    local wrote,res=pcall(f.write,f,raw)
    local closed,closeResult=pcall(f.close,f)
    if not wrote or not res or not closed or not closeResult then os.remove(tmp);return false end
    -- Windows rename cannot overwrite. A crash in this narrow gap loses the
    -- remembered selection rather than restoring stale or partial approval.
    os.remove(path)
    if not os.rename(tmp,path) then os.remove(tmp);return false end
    return true
end
function M.clear()
    local path=location()
    if not path then return false end
    os.remove(path..".tmp")
    os.remove(path)
    local f=io.open(path,"rb")
    if f then f:close();return false end
    return true
end
function M.fixture()
    local n=0;local function check(v) assert(v,"remembered reference fixture "..(n+1));n=n+1 end
    local s={path="C:/private/Reference.xml",raw="<PathOfBuilding/>"}
    local v={version=1,path=s.path,inputSHA256=require("sha2").sha256(s.raw),preview=true}
    check(M.validate(v) and M.matches(v,s))
    check(not M.matches(v,{path=s.path,raw=s.raw.." "}))
    check(not M.matches(v,{path="C:/other.xml",raw=s.raw}))
    check(not M.matches(v,nil))
    v.preview=false;check(M.validate(v).preview==false)
    v.preview="true";check(not M.validate(v));v.preview=true
    v.approved=true;check(not M.validate(v));v.approved=nil
    v.inputSHA256="bad";check(not M.validate(v));v.inputSHA256=require("sha2").sha256(s.raw)
    for _,p in ipairs({"relative.xml","C:/a/../b.xml","//server/file.xml","C:/a//b.xml","C:/a.txt","C:/a./b.xml"}) do
        v.path=p;check(not M.validate(v))
    end
    v.path=s.path;check(M.validate(v)~=v)
    return n,n
end
function M.approvalFixture()
    local n=0;local function check(v) assert(v,"approval identity fixture "..(n+1));n=n+1 end
    local engine,commit=string.rep("a",64),string.rep("b",40)
    local t={version=1,mode="configured",uptime="unverified",sourceCommit=commit,
        inputSHA256=string.rep("c",64),referenceInputSHA256=string.rep("d",64),treeVersion="3_29",targetVersion="3_0",
        assumptions="exact",level=100,minimumDPS=100.123456789,minimumEHP=200.123456789,
        physicalMaxHit=10,chaosMaxHit=20,life=100,freeLife=99,mana=80,freeMana=60,
        normalisation={slot="Body Armour",from="R",to="G",position=5,before="R-B-R-G-R-W",after="R-B-R-G-G-W"}}
    local a=M.approval(t,engine,commit)
    check(a and M.approvalMatches(a,t,engine,commit))
    check(not M.approvalMatches(a,t,string.rep("e",64),commit))
    check(not M.approval(t,nil,commit))
    check(not M.approval(t,engine,string.rep("e",40)))
    local nextCommit=string.rep("f",40);t.sourceCommit=nextCommit
    check(M.approvalMatches(a,t,engine,nextCommit))
    for _,k in ipairs({"minimumDPS","minimumEHP","freeMana"}) do
        local old=t[k];t[k]=old+0.0000001;check(not M.approvalMatches(a,t,engine,nextCommit));t[k]=old
    end
    local old=t.assumptions;t.assumptions=old.." ";check(not M.approvalMatches(a,t,engine,nextCommit));t.assumptions=old
    old=t.normalisation.to;t.normalisation.to="B";check(not M.approvalMatches(a,t,engine,nextCommit));t.normalisation.to=old
    old=t.normalisation;t.normalisation=nil;check(not M.approvalMatches(a,t,engine,nextCommit));t.normalisation=old
    old=t.referenceInputSHA256;t.referenceInputSHA256=string.rep("e",64);check(not M.approvalMatches(a,t,engine,nextCommit));t.referenceInputSHA256=old
    local v={version=1,path="C:/fixture.xml",inputSHA256=t.referenceInputSHA256,preview=true,approval=a}
    check(M.validate(v) and M.validate(v).approval==a)
    a.extra=true;check(not M.validate(v));a.extra=nil
    check(M.approvalMatches(a,t,engine,nextCommit))
    return n,n
end
return M
