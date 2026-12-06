-- Acquisition research only. Manual scenarios are unverified assumptions,
-- never exact listings, provider permission, native legality or recommendations.
local M={}
local function integer(x,a,b)
    return type(x)=="number" and x>=a and x<=b and x%1==0
end
local function number(x,a,b)
    return type(x)=="number" and x>=a and x<=b
end
local function hex(x,n)
    return type(x)=="string" and #x==n and not x:find("[^0-9a-f]")
end
local function fields(t,names)
    assert(type(t)=="table")
    local allowed={}
    for k in names:gmatch("%S+") do allowed[k]=true;assert(t[k]~=nil) end
    for k in pairs(t) do assert(allowed[k]) end
end
local function array(t,max)
    assert(type(t)=="table" and #t<=max)
    local n=0
    for k in pairs(t) do assert(integer(k,1,#t));n=n+1 end
    assert(n==#t)
end
local function sameScope(expected,actual)
    fields(actual,"sourceCommit inputSHA256 referenceInputSHA256 league realm patch treeVersion")
    for k,v in pairs(expected) do assert(actual[k]==v) end
end
local function cost(x,request)
    assert(type(x)=="table" and x.slot==request.slot and x.itemId==request.itemId
        and x.referenceFingerprint==request.referenceFingerprint and hex(x.candidateFingerprint,64))
    local out={slot=x.slot,itemId=x.itemId,candidateFingerprint=x.candidateFingerprint,
        kind=x.kind,currency="chaos",confidence="unverified_manual_assumptions",
        needsNativeRetest=true,recommendationEligible=0}
    local common="slot itemId referenceFingerprint candidateFingerprint kind "
    if x.kind=="direct_offer" then
        fields(x,common.."askingChaos")
        assert(number(x.askingChaos,0.000001,1e12))
        out.scenarioChaos=x.askingChaos
    elseif x.kind=="mirror_service" then
        fields(x,common.."mirrorChaos feeChaos")
        assert(request.mirror and number(x.mirrorChaos,0.000001,1e12)
            and number(x.feeChaos,0,1e12))
        out.mirrorChaos=x.mirrorChaos;out.feeChaos=x.feeChaos
        out.scenarioChaos=x.mirrorChaos+x.feeChaos
        out.eligibility="unverified"
    elseif x.kind=="repeat_craft" then
        fields(x,common.."attemptChaos successChance recipeFingerprint")
        assert(request.craft and number(x.attemptChaos,0.000001,1e12)
            and number(x.successChance,0.000001,1) and hex(x.recipeFingerprint,64))
        -- Only an independent, identical, fully reset attempt including all
        -- input/base costs. No salvage, partial progress or finite-state claims.
        out.attemptChaos=x.attemptChaos;out.successChance=x.successChance
        out.expectedAttempts=1/x.successChance
        out.attempts95=x.successChance==1 and 1 or math.ceil(math.log(0.05)/math.log(1-x.successChance))
        out.scenarioChaos=x.attemptChaos*out.expectedAttempts
        out.singleItemBudget95Chaos=x.attemptChaos*out.attempts95
        out.recipeFingerprint=x.recipeFingerprint;out.eligibility="unverified"
    else error("unsupported acquisition kind") end
    assert(number(out.scenarioChaos,0.000001,1e18))
    return out
end
local function manual(plan,batch,now)
    fields(batch,"version source scope observedAt scenarios")
    assert(batch.version==1 and batch.source=="manual_local"
        and integer(batch.observedAt,1,now) and now-batch.observedAt<=1800)
    sameScope(plan.scope,batch.scope);array(batch.scenarios,13)
    local groups,seen,out={},{},{}
    for _,g in ipairs(plan.groups) do groups[g.key]=g end
    for _,s in ipairs(batch.scenarios) do
        fields(s,"groupKey items")
        local g=assert(groups[s.groupKey]);assert(not seen[g.key]);seen[g.key]=true
        array(s.items,#g.items);assert(#s.items>0)
        local requests,used={},{}
        for _,r in ipairs(g.items) do requests[r.slot]=r end
        local row={key=g.key,items={},complete=false,confidence="unverified_manual_assumptions",
            jointNativeRetest=true,recommendationEligible=0}
        local total=0
        for _,x in ipairs(s.items) do
            local request=assert(requests[x.slot]);assert(not used[x.slot]);used[x.slot]=true
            local c=cost(x,request);row.items[#row.items+1]=c;total=total+c.scenarioChaos
        end
        row.complete=#row.items==#g.items
        if row.complete then
            -- Scenario sum only, not a purchase price or joint confidence bound.
            row.scenarioChaos=total
        end
        out[#out+1]=row
    end
    return out
end
function M.collect(view,hints,batch,now)
    local plan=require("Modules.AIReferenceComparable").plan(view,hints,now)
    local priority=require("Modules.AIReferenceEconomy").prioritise(view,hints,now)
    local out={plan=plan,exactItems=0,contextItems=0,unknownItems=0,
        exactGroups=priority.exactGroups,manualGroups=0,completeManualGroups=0,
        manualStatus="not_supplied",scenarios={},marketConfirmed=0,
        recommendationEligible=0,networkEligible=false,needsNativeRetest=true}
    for _,g in ipairs(priority.groups) do
        out.exactItems=out.exactItems+g.exactCount
        out.contextItems=out.contextItems+g.contextCount
        out.unknownItems=out.unknownItems+g.missingCount
    end
    assert(out.exactItems+out.contextItems+out.unknownItems==plan.items)
    if batch~=nil then
        local ok,scenarios=pcall(manual,plan,batch,now)
        if ok then
            out.manualStatus="unverified_scenarios";out.scenarios=scenarios;out.manualGroups=#scenarios
            for _,s in ipairs(scenarios) do
                if s.complete then out.completeManualGroups=out.completeManualGroups+1 end
            end
        else out.manualStatus="rejected" end
    end
    return out
end
-- Deliberate local file provision only. No upload, URL, provider or receipt
-- promotion. The same private session boundary as the aggregate mirror.
function M.read()
    local root,dir,commit=os.getenv("LOCALAPPDATA"),os.getenv("POB_AI_REFERENCE_DIR"),os.getenv("POB_AI_REFERENCE_COMMIT")
    if not root or not dir or not hex(commit,40) then return nil end
    root=root:gsub("\\","/"):gsub("/+$","").."/PoBTradeBridge/"
    dir=dir:gsub("\\","/")
    if dir:sub(1,#root):lower()~=root:lower() or not dir:sub(#root+1):match("^reference%-session%-[%w_%-]+$") then return nil end
    local f=io.open(root.."manual-acquisition-v1.json","rb")
    if not f then return nil end
    local ok,raw=pcall(f.read,f,131073);f:close()
    if not ok or type(raw)~="string" or #raw>131072 then return false end
    local decoded,v,pos,err=pcall(require("dkjson").decode,raw)
    if not decoded or err or type(v)~="table" or (pos and raw:sub(pos):find("%S")) then return false end
    return v
end
function M.fixture()
    local n=0;local function check(v) assert(v,"acquisition fixture "..(n+1));n=n+1 end
    local sc={sourceCommit=string.rep("a",40),inputSHA256=string.rep("b",64),
        referenceInputSHA256=string.rep("c",64),league="Fixture",realm="pc",patch="3.30.0",treeVersion="3_29"}
    local function row(slot,id,rarity,partners)
        return {slot=slot,itemId=id,functionalRank=id,partners=partners,status="unknown",
            requirements={{role="attributes",routes={"equipment"}}},
            descriptor={rarity=rarity,base="Fixture Base",name=rarity~="RARE" and "Fixture Unique" or nil,
                fingerprint=string.rep("d",64),corrupted=false,links=0}}
    end
    local a=row("Ring 1",1,"RARE",{["Ring 2"]=true})
    local b=row("Ring 2",2,"UNIQUE",{["Ring 1"]=true})
    local g={key="Ring 1 + Ring 2",slots={"Ring 1","Ring 2"},rows={a,b},mechanicDisposition="functional_repair_required",priced=0,complete=false}
    local v={scope=sc,rows={a,b},groups={g},marketConfirmed=0,recommendationEligible=0}
    local now=72000
    local hints={viewIdentity=v,kind="aggregate_discovery_only",validatedAt=now-1,hints={["Ring 2"]={low=20,high=50}}}
    local function item(r,kind)
        return {slot=r.slot,itemId=r.itemId,referenceFingerprint=r.descriptor.fingerprint,candidateFingerprint=string.rep("e",64),kind=kind}
    end
    local x=item(a,"mirror_service");x.mirrorChaos=1000;x.feeChaos=200
    local y=item(b,"direct_offer");y.askingChaos=50
    local s={groupKey=g.key,items={x,y}}
    local batch={version=1,source="manual_local",scope=sc,observedAt=now-2,scenarios={s}}
    local function plan()return M.collect(v,hints,batch,now) end
    local p=M.collect(v,hints,nil,now)
    check(p.manualStatus=="not_supplied" and p.contextItems==1 and p.unknownItems==1)
    p=plan();check(p.manualStatus=="unverified_scenarios" and p.manualGroups==1 and p.completeManualGroups==1)
    check(p.scenarios[1].scenarioChaos==1250 and p.scenarios[1].items[1].eligibility=="unverified")
    check(p.scenarios[1].items[1].mirrorChaos==1000 and p.scenarios[1].items[1].feeChaos==200)
    check(p.marketConfirmed==0 and p.recommendationEligible==0 and not p.networkEligible and p.needsNativeRetest)
    check(p.scenarios[1].jointNativeRetest and p.exactItems==0 and p.contextItems==1)
    s.items[2]=nil;p=plan();check(p.manualGroups==1 and p.completeManualGroups==0 and p.scenarios[1].scenarioChaos==nil);s.items[2]=y
    x.feeChaos=nil;check(plan().manualStatus=="rejected");x.feeChaos=0
    check(plan().scenarios[1].scenarioChaos==1050)
    x.feeChaos=-1;check(plan().manualStatus=="rejected");x.feeChaos=200
    x.mirrorChaos=0;check(plan().manualStatus=="rejected");x.mirrorChaos=1000
    x.candidateFingerprint="bad";check(plan().manualStatus=="rejected");x.candidateFingerprint=string.rep("e",64)
    x.referenceFingerprint=string.rep("f",64);check(plan().manualStatus=="rejected");x.referenceFingerprint=a.descriptor.fingerprint
    x.itemId=2;check(plan().manualStatus=="rejected");x.itemId=1
    s.items[2]=x;check(plan().manualStatus=="rejected");s.items[2]=y
    batch.scenarios[2]=s;check(plan().manualStatus=="rejected");batch.scenarios[2]=nil
    batch.observedAt=now-1801;check(plan().manualStatus=="rejected");batch.observedAt=now+1;check(plan().manualStatus=="rejected");batch.observedAt=now-2
    batch.scope={};for k,z in pairs(sc) do batch.scope[k]=z end
    batch.scope.patch="3.31.0";check(plan().manualStatus=="rejected");batch.scope=sc
    batch.source="provider";check(plan().manualStatus=="rejected");batch.source="manual_local"
    x.extra=true;check(plan().manualStatus=="rejected");x.extra=nil
    local z=item(a,"repeat_craft");z.attemptChaos=10;z.successChance=0.1;z.recipeFingerprint=string.rep("f",64)
    s.items[1]=z;p=plan();local c=p.scenarios[1].items[1]
    check(c.expectedAttempts==10 and c.attempts95==29 and c.singleItemBudget95Chaos==290)
    check(p.scenarios[1].scenarioChaos==150 and p.scenarios[1].singleItemBudget95Chaos==nil)
    z.successChance=1;c=plan().scenarios[1].items[1];check(c.expectedAttempts==1 and c.attempts95==1)
    z.successChance=0;check(plan().manualStatus=="rejected");z.successChance=1.01;check(plan().manualStatus=="rejected");z.successChance=0.1
    z.attemptChaos=0/0;check(plan().manualStatus=="rejected");z.attemptChaos=10
    z.recipeFingerprint="bad";check(plan().manualStatus=="rejected");z.recipeFingerprint=string.rep("f",64)
    s.items[1]=x;local w=item(b,"mirror_service");w.mirrorChaos=1;w.feeChaos=0;s.items[2]=w
    check(plan().manualStatus=="rejected");s.items[2]=y
    hints.validatedAt=now-1801;p=plan();check(p.contextItems==0 and p.unknownItems==2 and p.manualGroups==1)
    check(v.marketConfirmed==0 and v.recommendationEligible==0 and batch.scenarios[1]==s)
    check(M.collect(v,hints,false,now).manualStatus=="rejected")
    return n,n
end
return M
