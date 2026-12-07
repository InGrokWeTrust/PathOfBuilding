-- One explicit local validation run. Existing contribution, modifier and
-- catalogue guards remain authoritative. No approval writes or market access.
local M={}
local stages={equipment=true,modifiers=true,compounds=true,alternatives=true,variants=true,complete=true,blocked=true}
local function finite(n) return type(n)=="number" and n==n and math.abs(n)<1e15 end
local function hex(v,n) return type(v)=="string" and #v==n and not v:find("[^0-9a-f]") end
local function clean(v,n) return type(v)=="string" and #v>0 and #v<=n and not v:find("[%c<>%^]") end
function M.start(run)
    assert(run and run.target and run.baseline and not run.marketJob and not run.modifiers and not run.alternatives)
    assert(run.state=="ready" or run.state=="complete" or run.state=="calculating")
    return {stage="equipment",startedAt=os.time(),target=run.target,steps=0}
end
-- One state transition or one bounded channel operation per tick.
-- Only the caller with a freshly verified approved reference can advance.
function M.tick(suite,run,snapshot,gameVersion,versions,channel,modules)
    if suite.stage=="complete" or suite.stage=="blocked" then return end
    assert(run.target==suite.target and not run.marketJob)
    modules=modules or {contribution=require("Modules.AIReferenceContribution"),mod=require("Modules.AIReferenceModifiers"),
        alt=require("Modules.AIReferenceAlternatives")}
    local function block(reason) suite.stage="blocked";suite.reason=reason end
    local function advance(job,driver)
        if not job or job.state=="blocked" then block("experiment_blocked");return false end
        if job.state=="complete" then return true end
        assert(job.state=="ready" or job.state=="calculating")
        driver.advance(job,channel)
        if job.state=="blocked" then block("experiment_blocked") end
        return false
    end
    if suite.stage=="equipment" then
        if advance(run,modules.contribution) then
            run.modifiers=modules.mod.nativeStart(snapshot,run,gameVersion,versions)
            suite.stage="modifiers"
        end
    elseif suite.stage=="modifiers" then
        if advance(run.modifiers,modules.mod) then
            if modules.mod.summary(run.modifiers).pending>0 then
                modules.mod.nativeNext(run.modifiers,snapshot,gameVersion,versions)
            else
                modules.mod.nativeCompounds(run.modifiers,snapshot,gameVersion,versions)
                suite.stage="compounds"
            end
        end
    elseif suite.stage=="compounds" then
        if advance(run.modifiers,modules.mod) then
            run.modifierRequirements=modules.mod.requirements(run.modifiers)
            run.alternatives=modules.alt.nativeStart(snapshot,run,gameVersion,versions)
            suite.stage="alternatives"
        end
    elseif suite.stage=="alternatives" then
        if advance(run.alternatives,modules.alt) then
            run.validationVariants=modules.alt.nativeVariants(snapshot,run,gameVersion,versions)
            suite.stage="variants"
        end
    elseif suite.stage=="variants" then
        if advance(run.validationVariants,modules.alt) then suite.stage="complete" end
    else block("invalid_stage") end
    suite.steps=suite.steps+1
    if suite.steps>20000 then block("step_limit") end
end
local function summary(rows)
    local out={attempted=0,measured=0,cached=0,zeroDPS=0,unavailable=0}
    for _,r in ipairs(rows or {}) do
        out.attempted=out.attempted+1
        if r and finite(r.dps) and finite(r.ehp) then
            out.measured=out.measured+1
            if r.cached then out.cached=out.cached+1 end
        elseif r and r.diagnostic=="assessment_zero_dps" then out.zeroDPS=out.zeroDPS+1
        else out.unavailable=out.unavailable+1 end
    end
    return out
end
local function modifierResults(rows)
    local out={}
    for _,r in ipairs(rows or {}) do if r.result then out[#out+1]=r.result end end
    return out
end
-- No raw XML, paths, account/seller IDs, arbitrary error messages or
-- authoritative target approval. Only bounded result counters and catalogue
-- variant names (not private rare names) are exported to the local report.
function M.report(suite,run,now)
    assert(stages[suite.stage] and (suite.stage=="complete" or suite.stage=="blocked"))
    assert(run.target==suite.target and hex(run.target.sourceCommit,40) and hex(run.target.inputSHA256,64))
    local t=run.target
    assert(finite(t.minimumDPS) and t.minimumDPS>0 and finite(t.minimumEHP) and t.minimumEHP>0)
    local mod=run.modifiers or {}
    local inventory={total=#(mod.rows or {}),deferred=0,pending=0,critical=0}
    for _,r in ipairs(mod.rows or {}) do
        if r.state=="pending" or r.state=="queued" then inventory.pending=inventory.pending+1
        elseif r.state~="evaluated" then inventory.deferred=inventory.deferred+1 end
        if r.requirement and (r.requirement.classification=="zero_dps_dependency"
            or r.requirement.classification=="new_viability_failure") then inventory.critical=inventory.critical+1 end
    end
    -- Single-line compound measurements can update the original rows;
    -- count them separately as evidence coverage, not distinct native jobs.
    local out={version=1,status=suite.stage,reason=suite.reason or "none",sourceCommit=t.sourceCommit,
        inputSHA256=t.inputSHA256,startedAt=suite.startedAt,finishedAt=now,
        benchmarkDPS=t.minimumDPS,benchmarkEHP=t.minimumEHP,authoritativeTargets=false,
        marketConfirmed=0,recommendationEligible=0,inventory=inventory,
        equipment=summary(run.results),modifiers=summary(modifierResults(mod.rows)),
        compounds=summary(modifierResults(mod.compoundRows)),alternatives=summary(run.alternatives and run.alternatives.results),
        variants=summary(run.validationVariants and run.validationVariants.results),variantResults={}}
    local v=run.validationVariants
    if v then
        for i,r in ipairs(v.results) do
            local c=v.candidates[i]
            assert(clean(c.catalogueName,120) and clean(c.slot,40))
            local row={slot=c.slot,name=c.catalogueName,status=r.status,cached=r.cached==true}
            local e=c.mechanicalEvidence
            if e then row.mechanical={required=e.required,matched=e.matched,criticalMissing=e.criticalMissing} end
            if finite(r.dps) and finite(r.ehp) then row.dps=r.dps;row.ehp=r.ehp
            elseif r.diagnostic=="assessment_zero_dps" then row.zeroDPS=true end
            out.variantResults[#out.variantResults+1]=row
        end
    end
    return out
end
function M.publish(suite,run)
    local root=os.getenv("LOCALAPPDATA")
    local dir=os.getenv("POB_AI_REFERENCE_DIR")
    if not root or not dir or os.getenv("POB_AI_REFERENCE_COMMIT")~=suite.target.sourceCommit then return false end
    root=root:gsub("\\","/"):gsub("/+$","").."/PoBTradeBridge/"
    dir=dir:gsub("\\","/")
    if dir:sub(1,#root):lower()~=root:lower() or not dir:sub(#root+1):match("^reference%-session%-[%w_%-]+$") then return false end
    local final=dir.."/validation-report.json"
    local old=io.open(final,"rb");if old then old:close();return false end
    local raw=require("dkjson").encode(M.report(suite,run,os.time()))
    if #raw>32768 then return false end
    local draft=dir.."/validation-report.tmp"
    local f=io.open(draft,"wb");if not f then return false end
    local ok,wrote=pcall(f.write,f,raw);local closed,result=pcall(f.close,f)
    if not ok or not wrote or not closed or not result or not os.rename(draft,final) then os.remove(draft);return false end
    return true
end
function M.fixture()
    local n=0;local function check(v) assert(v,"validation runner fixture "..(n+1));n=n+1 end
    local target={sourceCommit=string.rep("a",40),inputSHA256=string.rep("b",64),minimumDPS=100,minimumEHP=200}
    local function job() return {state="ready",results={}} end
    local run=job();run.target=target;run.baseline={}
    local suite=M.start(run)
    local function advance(j)
        j.state="complete";j.results={{dps=99,ehp=199,cached=true,status="performance_loss"}}
    end
    local mods={contribution={advance=advance},mod={advance=advance,
        nativeStart=function() local j=job();j.rows={};return j end,
        summary=function(j) return {pending=j.extra and 0 or 1} end,
        nativeNext=function(j) j.state="ready";j.extra=true end,
        nativeCompounds=function(j) j.state="ready";j.compoundRows={} end,
        requirements=function() return {fixture=true} end},
        alt={advance=advance,nativeStart=job,nativeVariants=function() local j=job();j.candidates={{slot="Boots",catalogueName="Fixture",mechanicalEvidence={required=3,matched=2,criticalMissing=1}}};return j end}}
    local function tick() M.tick(suite,run,{},"3_0",{},nil,mods) end
    check(suite.stage=="equipment")
    tick();check(run.state=="complete" and suite.stage=="equipment")
    tick();check(suite.stage=="modifiers" and run.modifiers.state=="ready")
    tick();tick();check(run.modifiers.extra and run.modifiers.state=="ready")
    tick();tick();check(suite.stage=="compounds")
    tick();tick();check(suite.stage=="alternatives" and run.modifierRequirements.fixture)
    tick();tick();check(suite.stage=="variants")
    tick();tick();check(suite.stage=="complete")
    local report=M.report(suite,run,suite.startedAt)
    check(report.equipment.cached==1 and report.variants.measured==1 and report.variantResults[1].name=="Fixture")
    check(report.variantResults[1].mechanical.criticalMissing==1)
    check(report.authoritativeTargets==false and report.marketConfirmed==0 and report.recommendationEligible==0)
    check(target.minimumDPS==100 and target.minimumEHP==200)
    run=job();run.target=target;run.baseline={};suite=M.start(run);run.state="blocked";tick()
    check(suite.stage=="blocked" and suite.reason=="experiment_blocked")
    check(M.report(suite,run,suite.startedAt).status=="blocked")
    run=job();run.target=target;run.baseline={};suite=M.start(run);run.marketJob={}
    check(not pcall(tick))
    return n,n
end
return M
