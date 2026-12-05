-- Private local remembered reference selection. No raw XML, targets, market
-- data or network permission. The exact file is reverified before restoration.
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
function M.validate(v)
    if type(v)~="table" or v.version~=1 or not pathOK(v.path) or not hex(v.inputSHA256,64)
        or type(v.preview)~="boolean" then return nil end
    for k in pairs(v) do if k~="version" and k~="path" and k~="inputSHA256" and k~="preview" then return nil end end
    return {version=1,path=v.path,inputSHA256=v.inputSHA256,preview=v.preview}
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
function M.save(snapshot,preview)
    local path=location()
    if not path or type(snapshot)~="table" or type(snapshot.raw)~="string" then return false end
    local v=M.validate({version=1,path=snapshot.path,inputSHA256=require("sha2").sha256(snapshot.raw),preview=preview==true})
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
return M
