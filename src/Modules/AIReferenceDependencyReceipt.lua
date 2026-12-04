-- Bounded reference-only dependency receipt. No target gate or build edits.
local M={}
local reasons={fixture=true,capture=true,validation=true,reconciliation=true,not_captured=true}
local function fields(v,keys)
    if type(v)~="table" then return false end
    for k in pairs(v) do if not keys[k] then return false end end
    for k in pairs(keys) do if v[k]==nil then return false end end
    return true
end
function M.unavailable(reason)
    return {version=1,status="unavailable",reason=reasons[reason] and reason or "not_captured"}
end
function M.capture(env,ready)
    if not ready then return M.unavailable("fixture") end
    local ok,graph=pcall(function() return require("Modules.AIReferenceDependencies").capture(env) end)
    if not ok then return M.unavailable("capture") end
    local checked,valid=pcall(function() return require("Modules.AIReferenceDependencies").validate(graph) end)
    if not checked or not valid then return M.unavailable("validation") end
    return {version=1,status="captured",fixturePassed=34,fixtureTotal=34,graph=graph,
        expansion=require("Modules.AIReferenceScaling").unavailable("not_captured"),
        treeDefence=require("Modules.AIReferenceTreeDefence").unavailable("not_captured"),
        conditions=require("Modules.AIReferenceConditions").unavailable("not_captured")}
end
function M.validate(v,stats,context,mechanics,resources)
    if type(v)~="table" or v.version~=1 then return false end
    if v.status=="unavailable" then
        return fields(v,{version=true,status=true,reason=true}) and reasons[v.reason]==true
    end
    if v.status~="captured" or not fields(v,{version=true,status=true,fixturePassed=true,fixtureTotal=true,graph=true,expansion=true,treeDefence=true,conditions=true})
        or v.fixturePassed~=34 or v.fixtureTotal~=34 then return false end
    local ok,valid=pcall(function() return require("Modules.AIReferenceDependencies").validate(v.graph) end)
    if not ok or not valid or type(stats)~="table" or type(context)~="table" or context.status~="captured"
        or type(mechanics)~="table" or mechanics.complete~=1 or type(mechanics.rows)~="table"
        or type(resources)~="table" then return false end
    local g=v.graph
    if #g.skills~=stats.AIResourceSkillCount or #g.skills~=stats.AIResourceCalculatedCount or #g.skills~=#mechanics.rows then return false end
    local main,independent
    for i,s in ipairs(g.skills) do if s.main==1 then main=i end end
    for _,row in ipairs(mechanics.rows) do
        if row.main==1 then if independent then return false end; independent=row end
    end
    if not main or not independent or g.skills[main].part~=context.part or independent.skill~=context.skill then return false end
    for _,edge in ipairs(g.edges) do
        if edge.kind=="mana_exception" and edge.skill==main then
            if edge.state=="applied" then
                local hand=edge.slot=="Weapon 1" and 1 or 2
                if independent.manaException~=1 or independent.sourceSlot~=hand or independent.triggered~=0
                    or independent.ManaCost~=edge.value or independent.ManaCostPayablePool~=edge.pool
                    or resources.ManaCost~=edge.value or resources.ManaCostPayablePool~=edge.pool then return false end
            elseif edge.state=="absent" and (independent.manaException~=0 or independent.sourceSlot~=0) then return false end
        end
    end
    return require("Modules.AIReferenceTreeDefence").validate(v.treeDefence,g)
        and require("Modules.AIReferenceScaling").validate(v.expansion,g,mechanics,v.treeDefence)
        and require("Modules.AIReferenceConditions").validate(v.conditions,g,v.treeDefence,context)
end
function M.finish(v,stats,context,mechanics,resources)
    local ok,valid=pcall(M.validate,v,stats,context,mechanics,resources)
    if not ok or not valid then return M.unavailable("reconciliation") end
    return v
end
local function hash(v,n) return type(v)=="string" and #v==n and not v:find("[^0-9a-f]") end
local function clone(v)
    if type(v)~="table" then return v end
    local t={};for k,x in pairs(v) do t[k]=clone(x) end;return t
end
-- Only called inside the existing guarded explicit approval path, AFTER
-- configured target/normalisation validation. Never marks a target approved.
function M.associate(target,evidence)
    if type(target)~="table" or type(evidence)~="table" or target.mode~="configured"
        or not hash(target.sourceCommit,40) or not hash(target.inputSHA256,64)
        or evidence.sourceCommit~=target.sourceCommit or evidence.hash~=target.inputSHA256
        or evidence.mode~="EFFECTIVE" or evidence.level~=target.level
        or type(evidence.stats)~="table" or evidence.stats.AIAssessmentPreservation~=7
        or evidence.stats.AIAssessmentReferenceMet~=1 or evidence.dps~=target.minimumDPS
        or evidence.ehp~=target.minimumEHP or evidence.stats.CombinedDPS~=target.minimumDPS
        or evidence.stats.TotalEHP~=target.minimumEHP or type(evidence.context)~="table"
        or evidence.context.assumptions~=target.assumptions then return nil end
    local original=target.referenceInputSHA256 or target.inputSHA256
    if not hash(original,64) then return nil end
    local value=M.finish(evidence.dependencies,evidence.stats,evidence.context,evidence.mechanics,evidence.resources)
    return {version=1,sourceCommit=target.sourceCommit,inputSHA256=target.inputSHA256,
        referenceInputSHA256=original,inventory=clone(value),
        reconciliation=value.status=="captured" and require("Modules.AIReferenceReconciliation").build(value) or nil}
end
function M.summary(target)
    local a=target and target.dependencyEvidence
    if type(a)~="table" or a.sourceCommit~=target.sourceCommit or a.inputSHA256~=target.inputSHA256
        or a.referenceInputSHA256~=(target.referenceInputSHA256 or target.inputSHA256) then return {status="unavailable"} end
    local v=a.inventory
    if v.status~="captured" then return {status="unavailable",reason=v.reason} end
    local s={status="partial",items=#v.graph.items,skills=#v.graph.skills,applied=0,absent=0,unresolved=0,disabled=0,mana=0,socket=0}
    for _,e in ipairs(v.graph.edges) do
        s[e.state]=s[e.state]+1
        if e.state=="applied" then
            if e.kind=="mana_exception" then s.mana=s.mana+1 else s.socket=s.socket+1 end
        end
    end
    s.expansion=require("Modules.AIReferenceScaling").summary(v.expansion)
    s.treeDefence=require("Modules.AIReferenceTreeDefence").summary(v.treeDefence)
    s.conditions=require("Modules.AIReferenceConditions").summary(v.conditions,v.treeDefence)
    s.reconciliation=require("Modules.AIReferenceReconciliation").summary(a.reconciliation)
    return s
end
function M.fixture()
    local n=0
    local function check(v) assert(v,"dependency receipt fixture");n=n+1 end
    local g={version=1,coverage="partial",uptime="unverified",items={{slot="Weapon 2",itemId=7}},
        skills={{id="AttackFixture",part=1,main=1,state="selected",effects={{id="AttackFixture",support=0}}}},
        edges={{kind="socket_quality",skill=1,effect=1,state="unresolved",role="unknown",slot="",itemId=0,value=0,position=0,group=0,pool=0},
            {kind="mana_exception",skill=1,effect=0,state="applied",role="build_enabling_provisional",slot="Weapon 2",itemId=7,value=73,position=0,group=0,pool=46}}}
    local v={version=1,status="captured",fixturePassed=34,fixtureTotal=34,graph=g,
        expansion=require("Modules.AIReferenceScaling").unavailable("not_captured"),
        treeDefence=require("Modules.AIReferenceTreeDefence").unavailable("not_captured"),
        conditions=require("Modules.AIReferenceConditions").unavailable("not_captured")}
    local stats={AIResourceSkillCount=1,AIResourceCalculatedCount=1,AIAssessmentPreservation=7,AIAssessmentReferenceMet=1,CombinedDPS=100,TotalEHP=200}
    local c={status="captured",part=1,skill="Fixture",assumptions="fixture"}
    local m={complete=1,rows={{main=1,skill="Fixture",manaException=1,sourceSlot=2,triggered=0,ManaCost=73,ManaCostPayablePool=46}}}
    local r={ManaCost=73,ManaCostPayablePool=46}
    local function valid() return M.validate(v,stats,c,m,r) end
    check(valid())
    check(M.validate(M.unavailable("capture"),stats,c,m,r))
    check(not M.validate({version=1,status="unavailable",reason="raw"},stats,c,m,r))
    v.fixturePassed=33;check(not valid());v.fixturePassed=34
    stats.AIResourceCalculatedCount=2;check(not valid());stats.AIResourceCalculatedCount=1
    c.part=2;check(not valid());c.part=1
    m.rows[1].sourceSlot=1;check(not valid());m.rows[1].sourceSlot=2
    r.ManaCost=72;check(M.finish(v,stats,c,m,r).status=="unavailable");r.ManaCost=73
    m.complete=0;check(not valid());m.complete=1
    local sha,raw,corrected=string.rep("a",40),string.rep("b",64),string.rep("c",64)
    local t={mode="configured",sourceCommit=sha,inputSHA256=corrected,referenceInputSHA256=raw,level=100,minimumDPS=100,minimumEHP=200,assumptions="fixture"}
    local e={mode="EFFECTIVE",sourceCommit=sha,hash=corrected,level=100,dps=100,ehp=200,stats=stats,context=c,mechanics=m,resources=r,dependencies=v}
    t.dependencyEvidence=M.associate(t,e)
    check(t.dependencyEvidence and t.dependencyEvidence.referenceInputSHA256==raw and t.dependencyEvidence.inventory~=v)
    local s=M.summary(t);check(s.status=="partial" and s.applied==1 and s.unresolved==1 and s.mana==1)
    e.hash=raw;check(M.associate(t,e)==nil);e.hash=corrected
    e.dps=99;check(M.associate(t,e)==nil);e.dps=100
    stats.AIAssessmentPreservation=6;check(M.associate(t,e)==nil);stats.AIAssessmentPreservation=7
    t.inputSHA256=raw;check(M.summary(t).status=="unavailable");t.inputSHA256=corrected
    e.dependencies=nil;t.dependencyEvidence=M.associate(t,e);check(M.summary(t).status=="unavailable")
    return n,n
end
return M
