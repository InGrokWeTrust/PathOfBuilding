-- Reference workspace layout and local diagnostic progress. No native
-- calculation, approval mutation, market dispatch or remote publication.
local M={}
M.pages={
    {id="details",label="Reference details"},
    {id="validation",label="Analysis progress"},
    {id="equipment",label="Equipment results"},
    {id="compensation",label="Compensation plan"},
    {id="market",label="Market intelligence"},
    {id="search",label="Search plans"},
    {id="modifiers",label="Modifier diagnostics"},
    {id="dependencies",label="Dependency diagnostics"},
    {id="alternatives",label="Alternative results"},
    {id="variants",label="Variant results"},
    {id="unresolved",label="Unresolved modifiers"},
    {id="advanced",label="Advanced diagnostics"},
}
M.actions={
    details={{id="capture",label="Import XML"},{id="normalise",label="Preview correction"},{id="targets",label="Set targets"},{id="clear",label="Clear reference"}},
    validation={},equipment={},compensation={{id="prices",label="Price estimates"}},
    market={{id="scope",label="Market scope"},{id="currency",label="Fetch currency"}},
    search={{id="search",label="Prepare / next search slot"}},
    modifiers={},dependencies={},alternatives={},variants={},unresolved={},
    advanced={{id="contribution",label="Test equipment"},{id="modifiers",label="Test / next modifiers"},
        {id="dependencies",label="Test dependencies"},{id="alternatives",label="Test alternatives"},
        {id="scope",label="Market scope"},{id="currency",label="Fetch currency"},
        {id="prices",label="Price estimates"},{id="search",label="Prepare / next search slot"}},
}
function M.layout(w,h)
    if type(w)~="number" or type(h)~="number" or w<480 or h<380 then return nil end
    local compact=w<660
    local left=compact and 12 or 196
    local right=w-16
    local avail=right-left
    local gap=8
    local action=math.min(170,math.floor((avail-gap)*0.42))
    local browse=100
    local view=avail-action-gap
    -- Three compact rows at all supported widths; action controls never
    -- disappear at a horizontal threshold. Native control font stays 16.
    return {compact=compact,left=left,right=right,avail=avail,
        path={left,110,avail-browse-gap,20},browse={right-browse,107,browse,26},
        page={left,140,view,20},run={right-action,137,action,26},
        action={left,170,view,20},apply={right-action,167,action,26},
        body={left,210,avail-22,h-222},scroll={right-16,210,16,h-222}}
end
function M.actionList(page)
    local out={{id="none",label="Select an action"}}
    for _,a in ipairs(M.actions[page] or {}) do out[#out+1]={id=a.id,label=a.label} end
    return out
end
local stages={equipment=true,modifiers=true,compounds=true,alternatives=true,variants=true,complete=true,blocked=true}
local function count(v) return type(v)=="number" and v>=0 and v%1==0 and v<=20001 end
local function hex(s,n) return type(s)=="string" and #s==n and not s:find("[^0-9a-f]") end
function M.progress(suite,run,now)
    assert(run.target==suite.target and stages[suite.stage] and count(suite.steps))
    assert(hex(run.target.sourceCommit,40) and hex(run.target.inputSHA256,64))
    assert(type(now)=="number" and now>=suite.startedAt)
    local mod=run.modifiers
    local current=suite.stage=="equipment" and run or (suite.stage=="modifiers" or suite.stage=="compounds") and mod
        or suite.stage=="alternatives" and run.alternatives or suite.stage=="variants" and run.validationVariants
    local attempted,total=0,0
    if current then attempted=#(current.results or {});total=#(current.candidates or {}) end
    local all=0
    for _,row in ipairs(mod and mod.rows or {}) do if row.result then all=all+1 end end
    local cached=0
    local function add(rows) for _,r in ipairs(rows or {}) do if r.cached then cached=cached+1 end end end
    add(run.results);add(run.alternatives and run.alternatives.results);add(run.validationVariants and run.validationVariants.results)
    for _,r in ipairs(mod and mod.rows or {}) do if r.result and r.result.cached then cached=cached+1 end end
    -- Coverage, not unique native execution count. Compound results can
    -- update individual rows; do not add them to the cache coverage total.
    return {version=1,status=suite.stage,sourceCommit=run.target.sourceCommit,inputSHA256=run.target.inputSHA256,
        startedAt=suite.startedAt,observedAt=now,steps=suite.steps,batchAttempted=attempted,batchTotal=total,
        modifierRows=all,modifierInventory=#(mod and mod.rows or {}),cachedCoverage=cached,
        authoritativeTargets=false,marketConfirmed=0}
end
function M.publishProgress(suite,run)
    local root=os.getenv("LOCALAPPDATA")
    local dir=os.getenv("POB_AI_REFERENCE_DIR")
    if not root or not dir or os.getenv("POB_AI_REFERENCE_COMMIT")~=suite.target.sourceCommit then return false end
    root=root:gsub("\\","/"):gsub("/+$","").."/PoBTradeBridge/"
    dir=dir:gsub("\\","/")
    if dir:sub(1,#root):lower()~=root:lower() or not dir:sub(#root+1):match("^reference%-session%-[%w_%-]+$") then return false end
    local raw=require("dkjson").encode(M.progress(suite,run,os.time()))
    if #raw>4096 then return false end
    -- Alternate two fixed filenames. On Windows rename cannot replace an
    -- existing file. The other slot remains readable during replacement.
    local slot=(suite.progressSlot or 0)%2+1
    local final=dir.."/validation-progress-"..slot..".json"
    local draft=dir.."/validation-progress.tmp"
    local f=io.open(draft,"wb");if not f then return false end
    local ok,wrote=pcall(f.write,f,raw);local closed,result=pcall(f.close,f)
    if not ok or not wrote or not closed or not result then os.remove(draft);return false end
    os.remove(final)
    if not os.rename(draft,final) then os.remove(draft);return false end
    suite.progressSlot=slot
    return true
end
function M.fixture()
    local n=0;local function check(v) assert(v,"reference workspace fixture "..(n+1));n=n+1 end
    check(not M.layout(479,580))
    check(not M.layout(660,379))
    for _,w in ipairs({480,520,659,660,824,1000,1364,1920}) do
        local l=M.layout(w,400)
        local ok=l~=nil
        for _,key in ipairs({"path","browse","page","run","action","apply","body","scroll"}) do
            local r=l[key];ok=ok and r[1]>=0 and r[2]>=0 and r[3]>0 and r[4]>0 and r[1]+r[3]<=w and r[2]+r[4]<=400
        end
        check(ok and l.path[1]+l.path[3]<l.browse[1] and l.page[1]+l.page[3]<l.run[1] and l.action[1]+l.action[3]<l.apply[1])
    end
    check(M.layout(659,580).compact and not M.layout(660,580).compact)
    check(#M.pages==12 and #M.actionList("advanced")==9)
    check(M.actionList("details")[4].id=="targets")
    check(#M.actionList("validation")==1)
    local t={sourceCommit=string.rep("a",40),inputSHA256=string.rep("b",64)}
    local run={target=t,results={{cached=true}},candidates={{},{}},modifiers={rows={{result={cached=true}}},results={},candidates={}}}
    local s={target=t,stage="equipment",startedAt=10,steps=2}
    local p=M.progress(s,run,15)
    check(p.batchAttempted==1 and p.batchTotal==2 and p.cachedCoverage==2)
    check(p.authoritativeTargets==false and p.marketConfirmed==0 and p.modifierInventory==1)
    s.stage="modifiers";check(M.progress(s,run,16).batchTotal==0)
    s.stage="complete";check(M.progress(s,run,17).status=="complete")
    s.target={};check(not pcall(M.progress,s,run,17))
    return n,n
end
return M
