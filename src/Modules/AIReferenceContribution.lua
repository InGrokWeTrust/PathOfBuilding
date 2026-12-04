-- Approved reference-only, one-slot removal experiments. Each candidate is
-- an isolated full XML import, not an edit to the active or reference build.
-- No purchase, target approval, market access or additive delta prediction.
local M={}
local slots={"Weapon 1","Weapon 2","Helmet","Body Armour","Gloves","Boots","Amulet","Ring 1","Ring 2","Ring 3","Belt"}
local function hash(s) return require("sha2").sha256(s) end
local function finite(v) return type(v)=="number" and v==v and math.abs(v)<1e15 end
local function int(v) return finite(v) and v>=1 and v<=1000000 and v%1==0 end
local function parse(raw)
    local ok,xml,err=pcall(common.xml.ParseXML,raw)
    if not ok or err or type(xml)~="table" or type(xml[1])~="table" or xml[1].elem~="PathOfBuilding" then return nil end
    return xml[1]
end
local function unique(parent,tag,id)
    local found
    for _,n in ipairs(parent or {}) do
        if type(n)=="table" and n.elem==tag and (not id or tonumber(n.attrib.id)==id) then
            if found then return nil end;found=n
        end
    end
    return found
end
local function inventory(root,meta)
    local items=assert(unique(root,"Items"))
    local set=assert(unique(items,"ItemSet",meta.itemSet))
    assert(set.attrib.useSecondWeaponSet~="true")
    local bySlot,byId={},{}
    for _,n in ipairs(set) do
        if type(n)=="table" and n.elem=="Slot" then
            local name,id=n.attrib.name,tonumber(n.attrib.itemId)
            assert(type(name)=="string" and bySlot[name]==nil and finite(id) and id>=0 and id%1==0)
            bySlot[name]=id
        end
    end
    for _,n in ipairs(items) do
        if type(n)=="table" and n.elem=="Item" then
            local id=tonumber(n.attrib.id)
            assert(int(id) and not byId[id]);byId[id]=n
        end
    end
    return bySlot,byId,set
end
-- Saved listing notes are historical, unverified hints only. Missing is
-- unknown, never zero; no FX conversion or total market valuation here.
function M.savedCost(item)
    local note,count=nil,0
    for _,v in ipairs(item or {}) do
        if type(v)=="string" then
            for line in v:gmatch("[^\r\n]+") do
                if line:match("^%s*Note:") then
                    count=count+1
                    local amount,currency=line:match("^%s*Note:%s*~price%s+([%d.]+)%s+(%a+)%s*$")
                    if not amount then amount,currency=line:match("^%s*Note:%s*~b/o%s+([%d.]+)%s+(%a+)%s*$") end
                    local n=tonumber(amount)
                    if finite(n) and n>0 and n<=1000000 and (currency=="chaos" or currency=="divine" or currency=="mirror") then
                        note={status="saved_note",amount=n,currency=currency,marketConfirmed=0}
                    end
                end
            end
        end
    end
    return count==1 and note or {status="unknown",marketConfirmed=0}
end
local function locate(raw,setId,slot,itemId)
    local begin,finish,cursor=nil,nil,1
    while true do
        local a,b=raw:find("<ItemSet%s+[^<>]*>",cursor)
        if not a then break end
        if tonumber(raw:sub(a,b):match('%sid="(%d+)"'))==setId then
            assert(not begin);begin=b+1;finish=assert(raw:find("</ItemSet>",begin,true))
        end
        cursor=b+1
    end
    assert(begin and finish)
    local segment=raw:sub(begin,finish-1)
    local at,last=nil,nil
    for offset,tag in segment:gmatch("()(<Slot%s+[^<>]*/>)") do
        if tag:match('%sname="([^"]+)"')==slot then
            assert(not at and tonumber(tag:match('%sitemId="(%d+)"'))==itemId)
            local a,b=tag:find('%sitemId="%d+"')
            assert(a)
            local q=assert(tag:find('"',a,true))
            at,last=begin+offset+q-1,begin+offset+b-3
        end
    end
    assert(at and last and raw:sub(at,last)==tostring(itemId))
    return raw:sub(1,at-1).."0"..raw:sub(last+1)
end
local function graphItems(e)
    local g=e and e.graph
    if type(g)~="table" or type(g.items)~="table" then return nil end
    local map={}
    for _,v in ipairs(g.items) do
        if not int(v.itemId) or map[v.slot]~=nil then return nil end
        map[v.slot]=v.itemId
    end
    return map
end
local function sameMap(a,b,except)
    for k,v in pairs(a) do if k~=except and b[k]~=v then return false end end
    for k,v in pairs(b) do if k~=except and a[k]~=v then return false end end
    return true
end
-- Classify directly evidenced functions; the counts are observations, not
-- additive DPS or EHP. Follow only explicit socket membership, never an
-- arbitrary transitive path. Reflected items are linked in both directions.
function M.functions(graph,slot,id)
    local identity="equipment:"..slot..":"..id
    local sockets,kinds={},{}
    for _,edge in ipairs(graph.edges) do
        if edge.kind=="socket_membership" and edge.sources[1]==identity then sockets[edge.target]=true end
    end
    for _,edge in ipairs(graph.edges) do
        if edge.state=="applied" or edge.state=="observed" then
            local hit=false
            for _,src in ipairs(edge.sources) do
                if src==identity or sockets[src] then hit=true end
            end
            if edge.kind=="ring_reflection" and edge.target==identity then hit=true end
            if hit and edge.kind~="socket_membership" then kinds[edge.kind]=(kinds[edge.kind] or 0)+1 end
        end
    end
    local rows={}
    for kind,count in pairs(kinds) do rows[#rows+1]={kind=kind,count=count} end
    table.sort(rows,function(a,b)return a.kind<b.kind end)
    return rows
end
function M.plan(snapshot,target,gameVersion,versions)
    local ref=require("Modules.AIReferenceReplication")
    assert(type(target)=="table" and target.mode=="configured" and target.uptime=="unverified")
    assert(type(snapshot)=="table" and hash(snapshot.raw)==target.inputSHA256)
    local a=target.dependencyEvidence
    assert(a and a.sourceCommit==target.sourceCommit and a.inputSHA256==target.inputSHA256
        and a.referenceInputSHA256==(target.referenceInputSHA256 or target.inputSHA256))
    local q=require("Modules.AIReferenceReconciliation").summary(a.reconciliation)
    assert(q.readiness=="configured_analysis" or q.readiness=="conditional_analysis")
    assert(a.inventory.status=="captured")
    local native=assert(graphItems(a.inventory))
    local meta=assert(ref.inspect(snapshot.raw,gameVersion,versions))
    assert(meta.level==target.level and meta.treeVersion==target.treeVersion and meta.targetVersion==target.targetVersion)
    local root=assert(parse(snapshot.raw))
    local selected,items=inventory(root,meta)
    local rows={}
    for _,slot in ipairs(slots) do
        local id=selected[slot]
        if id and id>0 then
            assert(native[slot]==id and items[id])
            local raw=locate(snapshot.raw,meta.itemSet,slot,id)
            local cm=assert(ref.inspect(raw,gameVersion,versions))
            for k,v in pairs(meta) do if k~="bytes" then assert(cm[k]==v) end end
            local candidate=assert(parse(raw))
            local after,_,set=inventory(candidate,cm)
            assert(after[slot]==0 and sameMap(selected,after,slot))
            -- Restore the selected attribute in parsed memory and compare
            -- every node/attribute/text, including all other item sets.
            for _,n in ipairs(set) do
                if type(n)=="table" and n.elem=="Slot" and n.attrib.name==slot then n.attrib.itemId=tostring(id) end
            end
            local function equal(x,y)
                if type(x)~=type(y) then return false end
                if type(x)~="table" then return x==y end
                for k,v in pairs(x) do if not equal(v,y[k]) then return false end end
                for k in pairs(y) do if x[k]==nil then return false end end
                return true
            end
            assert(equal(root,candidate))
            rows[#rows+1]={slot=slot,itemId=id,cost=M.savedCost(items[id]),functions=M.functions(a.reconciliation,slot,id),hash=hash(raw),
                snapshot={raw=raw,meta=cm,path=snapshot.path}}
        end
    end
    local count=0;for _ in pairs(native) do count=count+1 end
    assert(#rows>0 and #rows==count and #rows<=11)
    return rows,native
end
local gates={"AttributeRequirementsMet","MainSkillManaAffordable","AIGemRequirementsMet","AIGemSocketsMet",
    "AIGemSupportsMet","AIGemActiveSkillsMet","AIGemTriggersMet","AIGemMainSkillMet","AIGemItemsMet",
    "AIGemResourceActivationMet","AIGemResourceReservationMet","AIProgressionPointCeilingMet"}
function M.evaluate(target,baseline,candidate,metrics,native)
    if type(metrics)~="table" or metrics.sourceCommit~=target.sourceCommit or metrics.hash~=candidate.hash
        or metrics.bytes~=#candidate.snapshot.raw or metrics.level~=target.level or metrics.mode~="EFFECTIVE" then return nil,"identity" end
    local s,c=metrics.stats,metrics.context
    if type(s)~="table" or s.AIAssessmentPreservation~=7 or s.AIAssessmentReferenceMet~=1
        or type(c)~="table" or c.status~="captured" then return nil,"evidence" end
    local actual=graphItems(metrics.dependencies)
    if not actual or actual[candidate.slot]~=nil or not sameMap(native,actual,candidate.slot) then return nil,"equipment_identity" end
    if not finite(metrics.dps) or metrics.dps<0 or not finite(metrics.ehp) or metrics.ehp<0
        or metrics.dps~=s.CombinedDPS or metrics.ehp~=s.TotalEHP then return nil,"metric" end
    local failed,unknown={},{}
    for _,k in ipairs(gates) do
        if s[k]==0 then failed[#failed+1]=k elseif s[k]~=1 then unknown[#unknown+1]=k end
    end
    -- Resource exception evidence is not a blanket nominal mana pass.
    local resource=s.AIGemResourceStatus
    if resource~=1 then
        local r=metrics.resources
        local ok,configured=pcall(require("Modules.AIReferenceDiagnostics").combined,s,r,metrics.mechanics)
        if not (ok and configured==1 and r.AIReferenceConfiguredResourceStatus==1
            and r.AIReferenceResourceFixturePassed==13 and r.AIReferenceSocketFixturePassed==6) then
            if resource==0 then failed[#failed+1]="AIGemResourceStatus" else unknown[#unknown+1]="AIGemResourceStatus" end
        end
    end
    if s.AIResourceSkillCount~=s.AIResourceCalculatedCount or not int(s.AIResourceSkillCount) then unknown[#unknown+1]="resource_coverage" end
    local sameContext=c.assumptions==target.assumptions
    local sameSkill=c.skill==baseline.context.skill and c.part==baseline.context.part
    local sameEnemy=c.enemyLevel==baseline.context.enemyLevel and c.enemyBoss==baseline.context.enemyBoss
    local coverageChanged=s.AIResourceSkillCount~=baseline.stats.AIResourceSkillCount
    local d,e=metrics.dps-target.minimumDPS,metrics.ehp-target.minimumEHP
    local state="no_measured_loss"
    if not sameSkill or not sameEnemy then state="changed_skill_or_enemy"
    elseif #failed>0 then state="mechanic_failure"
    elseif #unknown>0 then state="unknown_viability"
    elseif not sameContext or coverageChanged then state="context_changed"
    elseif d<0 or e<0 then state="performance_loss" end
    return {slot=candidate.slot,itemId=candidate.itemId,status=state,dps=metrics.dps,ehp=metrics.ehp,
        dpsDelta=d,ehpDelta=e,dpsPct=100*d/target.minimumDPS,ehpPct=100*e/target.minimumEHP,
        failed=failed,unknown=unknown,contextSame=sameContext,skillSame=sameSkill,enemySame=sameEnemy,
        skillCoverageChanged=coverageChanged,preservation=7,cost=candidate.cost,functions=candidate.functions,
        activation=s.MainSkillManaAffordable,resourceStatus=metrics.resources and metrics.resources.AIReferenceConfiguredResourceStatus or -1,
        recommendationEligible=0}
end
-- Session driver accepts only the currently approved native target and its
-- exact evidence. The caller verifies the original file before starting and
-- before accepting each receipt. A failed removal never changes approval.
function M.start(snapshot,target,baseline,gameVersion,versions)
    assert(target.sourceCommit==baseline.sourceCommit and target.inputSHA256==baseline.hash
        and target.level==baseline.level and target.minimumDPS==baseline.dps and target.minimumEHP==baseline.ehp
        and baseline.context.status=="captured" and target.assumptions==baseline.context.assumptions
        and baseline.stats.AIAssessmentPreservation==7 and baseline.stats.AIAssessmentReferenceMet==1)
    assert(finite(target.minimumDPS) and target.minimumDPS>0 and finite(target.minimumEHP) and target.minimumEHP>0)
    local rows,native=M.plan(snapshot,target,gameVersion,versions)
    return {target=target,baseline=baseline,candidates=rows,native=native,index=1,results={},state="ready"}
end
function M.advance(run,channel)
    if run.state~="ready" and run.state~="calculating" then return end
    local candidate=run.candidates[run.index]
    if not candidate then run.state="complete";return end
    if not run.job then
        local ok,job,state=pcall(channel.submit,candidate.snapshot)
        if not ok or not job then run.state="blocked";return end
        run.job=job;run.state=state
        return
    end
    local ok,state,metrics=pcall(channel.poll,run.job)
    if not ok then run.state="blocked";return end
    if state=="calculating" then return end
    if state=="timeout" then run.state="blocked";return end
    local result,reason
    if state=="calculated" then
        local checked,value,why=pcall(M.evaluate,run.target,run.baseline,candidate,metrics,run.native)
        if checked then result,reason=value,why else reason="evidence" end
        if reason=="identity" then run.state="blocked";return end
    end
    run.results[run.index]=result or {slot=candidate.slot,itemId=candidate.itemId,status=reason or "native_unavailable",
        cost=candidate.cost,functions=candidate.functions,recommendationEligible=0}
    run.job=nil;run.index=run.index+1
    run.state=run.index>#run.candidates and "complete" or "ready"
end
function M.fixture()
    local n=0;local function check(v) assert(v,"contribution fixture "..(n+1));n=n+1 end
    local raw='<PathOfBuilding><Build level="100" targetVersion="3_0" mainSocketGroup="1"/><Items activeItemSet="1"><Item id="7">\nRarity: UNIQUE\nNote: ~price 3 divine\n</Item><Item id="8">\nRarity: RARE\n</Item><ItemSet id="1"><Slot name="Weapon 1" itemId="7"/><Slot itemId="8" name="Helmet"/></ItemSet><ItemSet id="2"><Slot name="Weapon 1" itemId="7"/></ItemSet></Items><Skills activeSkillSet="1"><SkillSet id="1"><Skill/></SkillSet></Skills><Tree activeSpec="1"><Spec treeVersion="3_30"/></Tree><Config activeConfigSet="1"><ConfigSet id="1"/></Config></PathOfBuilding>'
    local sha=string.rep("a",40)
    local target={mode="configured",uptime="unverified",sourceCommit=sha,inputSHA256=hash(raw),level=100,treeVersion="3_30",
        targetVersion="3_0",minimumDPS=100,minimumEHP=200,assumptions="fixture"}
    local g={items={{slot="Weapon 1",itemId=7},{slot="Helmet",itemId=8}}}
    target.dependencyEvidence={sourceCommit=sha,inputSHA256=hash(raw),referenceInputSHA256=hash(raw),inventory={status="captured",graph=g},
        reconciliation={entities={},edges={},gaps={},socketDiagnostics={},socketNonGemZero=0,sectionsComplete=true}}
    local snapshot={raw=raw,path="C:/fixture.xml"}
    local function plan() return M.plan(snapshot,target,"3_0",{["3_30"]=true}) end
    local rows,native=plan()
    check(#rows==2 and rows[1].slot=="Weapon 1" and rows[2].slot=="Helmet")
    check(rows[1].snapshot.raw==raw:gsub('name="Weapon 1" itemId="7"','name="Weapon 1" itemId="0"',1))
    check(rows[2].snapshot.raw==raw:gsub('itemId="8" name="Helmet"','itemId="0" name="Helmet"',1))
    check(snapshot.raw==raw and rows[1].hash~=target.inputSHA256)
    check(rows[1].cost.status=="saved_note" and rows[1].cost.amount==3 and rows[1].cost.marketConfirmed==0)
    check(rows[2].cost.status=="unknown" and rows[2].cost.amount==nil)
    check(M.savedCost({"Note: ~price 2 chaos\nNote: ~price 3 chaos"}).status=="unknown")
    target.inputSHA256=string.rep("0",64);check(not pcall(plan));target.inputSHA256=hash(raw)
    local base={context={skill="Test",part=1,enemyLevel=84,enemyBoss="Boss"},stats={AIResourceSkillCount=2}}
    local s={CombinedDPS=80,TotalEHP=220,AIAssessmentPreservation=7,AIAssessmentReferenceMet=1,AIResourceSkillCount=2,AIResourceCalculatedCount=2,AIGemResourceStatus=1}
    for _,k in ipairs(gates) do s[k]=1 end
    local m={sourceCommit=sha,hash=rows[1].hash,bytes=#rows[1].snapshot.raw,level=100,mode="EFFECTIVE",dps=80,ehp=220,
        stats=s,context={status="captured",assumptions="fixture",skill="Test",part=1,enemyLevel=84,enemyBoss="Boss"},dependencies={graph={items={{slot="Helmet",itemId=8}}}}}
    local function evaluate() return M.evaluate(target,base,rows[1],m,native) end
    local v=evaluate();check(v.status=="performance_loss" and v.dpsDelta==-20 and v.ehpDelta==20 and v.recommendationEligible==0)
    s.MainSkillManaAffordable=0;check(evaluate().status=="mechanic_failure");s.MainSkillManaAffordable=1
    m.context.assumptions="changed";check(evaluate().status=="context_changed");m.context.assumptions="fixture"
    s.AIResourceCalculatedCount=1;check(evaluate().status=="unknown_viability");s.AIResourceCalculatedCount=2
    m.context.skill="Other";check(evaluate().status=="changed_skill_or_enemy");m.context.skill="Test"
    m.dependencies.graph.items[1].itemId=9;check(evaluate()==nil);m.dependencies.graph.items[1].itemId=8
    m.hash="bad";check(evaluate()==nil);m.hash=rows[1].hash
    m.dps=100;s.CombinedDPS=100;check(evaluate().status=="no_measured_loss")
    check(target.minimumDPS==100 and target.minimumEHP==200 and snapshot.raw==raw)
    local graph={edges={
        {kind="socket_membership",sources={"equipment:Weapon 1:7"},target="socket",state="observed"},
        {kind="socket_quality",sources={"socket"},target="gem",state="applied"},
        {kind="mana_exception",sources={"equipment:Weapon 1:7"},target="skill",state="applied"},
        {kind="mana_exception",sources={"equipment:Weapon 1:7"},target="skill2",state="absent"},
        {kind="ring_reflection",sources={"other"},target="equipment:Weapon 1:7",state="observed"}}}
    local f=M.functions(graph,"Weapon 1",7)
    check(#f==3 and f[1].kind=="mana_exception" and f[1].count==1 and f[2].kind=="ring_reflection")
    base.sourceCommit,base.hash,base.level,base.dps,base.ehp=sha,hash(raw),100,100,200
    base.context.status,base.context.assumptions="captured","fixture"
    base.stats.AIAssessmentPreservation,base.stats.AIAssessmentReferenceMet=7,1
    local run=M.start(snapshot,target,base,"3_0",{["3_30"]=true})
    local channel={submit=function() return {}, "calculating" end,poll=function() return "calculated",m end}
    M.advance(run,channel);check(run.state=="calculating" and run.job~=nil)
    M.advance(run,channel);check(run.state=="ready" and #run.results==1 and run.results[1].status=="no_measured_loss")
    M.advance(run,channel);channel.poll=function() return "failed" end;M.advance(run,channel)
    check(run.state=="complete" and #run.results==2 and run.results[2].status=="native_unavailable")
    run=M.start(snapshot,target,base,"3_0",{["3_30"]=true});channel.submit=function() return nil,"busy" end
    M.advance(run,channel);check(run.state=="blocked" and #run.results==0)
    base.dps=99;check(not pcall(M.start,snapshot,target,base,"3_0",{["3_30"]=true}))
    return n,n
end
return M
