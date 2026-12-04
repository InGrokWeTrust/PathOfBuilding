-- Read-only compensation hypotheses and reference-scoped manual valuation.
-- Native counterfactuals establish intervention effects, not individual mod
-- causality, sustained uptime, item legality or market availability.
local M={}
local gates={
    AttributeRequirementsMet="attributes",MainSkillManaAffordable="activation",
    AIGemRequirementsMet="gem_requirements",AIGemSocketsMet="sockets",
    AIGemSupportsMet="supports",AIGemActiveSkillsMet="active_skills",
    AIGemTriggersMet="triggers",AIGemMainSkillMet="main_skill",AIGemItemsMet="item_compatibility",
    AIGemResourceActivationMet="activation",AIGemResourceReservationMet="reservation",
    AIGemResourceStatus="resource_stress",AIProgressionPointCeilingMet="passive_ceiling",
    resource_coverage="skill_coverage"}
local routes={
    attributes={"equipment","passives","gem_requirements"},activation={"equipment","gem_cost","reservation","passives"},
    gem_requirements={"equipment","passives","gem_requirements"},sockets={"equipment","socket_layout","gem_links"},
    supports={"gem_links","equipment"},active_skills={"gem_links","equipment"},triggers={"gem_links","equipment"},
    main_skill={"equipment","gem_links"},item_compatibility={"equipment","passives"},
    reservation={"reservation","equipment","passives"},resource_stress={"equipment","gem_cost","reservation","passives"},
    passive_ceiling={"passives"},skill_coverage={"gem_links","equipment"},
    damage={"equipment","passives","gem_links"},defence={"equipment","passives","reservation"},
    socket_quality={"socket_layout","equipment","gem_links"},passive_grant={"equipment","passives"},
    aura_restriction={"equipment","reservation","gem_links"},ring_pair={"paired_equipment"},
    scaling={"equipment","passives","gem_links"},context={"configured_context"},
    native_evidence={"native_retest"}}
local graphRoles={mana_exception="activation",socket_quality="socket_quality",scaling_evidence="scaling",
    defence_evidence="defence",ordinary_grant="passive_grant",aura_flag="aura_restriction",ring_reflection="ring_pair"}
local currencies={chaos=true,divine=true,mirror=true}
local function finite(v) return type(v)=="number" and v==v and math.abs(v)<1e15 end
local function identity(t)
    return t and type(t.sourceCommit)=="string" and #t.sourceCommit==40 and not t.sourceCommit:find("[^0-9a-f]")
        and type(t.inputSHA256)=="string" and #t.inputSHA256==64 and not t.inputSHA256:find("[^0-9a-f]")
end
local function leagueValid(league)
    return type(league)=="string" and #league>0 and #league<=80 and not league:find("[%c%^]")
end
local function slotMap(run)
    local map={}
    for _,c in ipairs(run.candidates or {}) do
        if not c.replacementId then assert(not map[c.slot]);map[c.slot]=c end
    end
    return map
end
-- Explicit user estimates, not listing receipts. No price conversion, scraping
-- or implied current availability. An entire invalid batch is rejected.
function M.manualPrices(run,league,raw)
    assert(identity(run.target) and run.state=="complete" and leagueValid(league))
    assert(type(raw)=="string" and #raw<=2048 and not raw:find("[%c%^]"))
    local slots=slotMap(run)
    local out={sourceCommit=run.target.sourceCommit,inputSHA256=run.target.inputSHA256,league=league,rows={}}
    if raw:match("^%s*$") then return out end
    assert(not raw:match("^%s*;") and not raw:match(";%s*$") and not raw:match(";%s*;"))
    for part in raw:gmatch("[^;]+") do
        local slot,amount,currency=part:match("^%s*(.-)%s*=%s*(%d+%.?%d*)%s+(%a+)%s*$")
        local n=tonumber(amount)
        assert(slot and slots[slot] and not out.rows[slot] and currencies[currency]
            and finite(n) and n>0 and n<=1000000 and #amount<=16)
        out.rows[slot]={slot=slot,itemId=slots[slot].itemId,amount=n,currency=currency,
            source="manual_estimate",marketConfirmed=0}
    end
    return out
end
local function priceMap(run,league,batch)
    local map={}
    if type(batch)~="table" or not leagueValid(league) or batch.league~=league
        or batch.sourceCommit~=run.target.sourceCommit or batch.inputSHA256~=run.target.inputSHA256
        or type(batch.rows)~="table" then return map end
    local slots=slotMap(run)
    for slot,p in pairs(batch.rows) do
        if not slots[slot] or type(p)~="table" or p.slot~=slot or p.itemId~=slots[slot].itemId
            or p.source~="manual_estimate" or p.marketConfirmed~=0 or not currencies[p.currency]
            or not finite(p.amount) or p.amount<=0 or p.amount>1000000 then return {} end
        map[slot]=p
    end
    return map
end
local function baselineGate(run,k)
    if k=="AIGemResourceStatus" then
        -- The approved configured baseline can legitimately have nominal
        -- resource stress. Do not promote it to a new failure on that basis.
        local base=run.baseline
        local r=base.resources
        if type(r)=="table" then
            local ok,status=pcall(require("Modules.AIReferenceDiagnostics").combined,base.stats,r,base.mechanics)
            if ok and status==1 and r.AIReferenceConfiguredResourceStatus==1
                and r.AIReferenceResourceFixturePassed==13 and r.AIReferenceSocketFixturePassed==6 then return 1 end
        end
        return base.stats[k]
    end
    return run.baseline.stats[k]
end
local function observation(run,c,r)
    assert(r and r.slot==c.slot and r.itemId==c.itemId and r.replacementId==c.replacementId and r.recommendationEligible==0)
    local o={kind=c.replacementId and "base_control" or "removal",status=r.status,
        candidateHash=c.hash,requirements={},measured=false,comparable=false}
    local req={}
    local function add(role,state,detail)
        if not req[role] then req[role]={role=role,evidence={},routes=routes[role]};o.requirements[#o.requirements+1]=req[role] end
        local row=req[role]
        row.evidence[#row.evidence+1]={state=state,detail=detail}
    end
    for _,f in ipairs(c.functions or {}) do
        local role=graphRoles[f.kind]
        if role then add(role,"observed_reference_link",f.kind) end
    end
    if not finite(r.dps) or not finite(r.ehp) or r.preservation~=7 then
        add("native_evidence","unavailable","counterfactual")
        o.classification="unmeasured"
        return o
    end
    assert(r.dps>=0 and r.ehp>=0)
    o.measured=true
    o.comparable=r.contextSame==true and r.skillSame==true and r.enemySame==true and r.skillCoverageChanged==false
    o.dpsDeficit=math.max(0,run.target.minimumDPS-r.dps)
    o.ehpDeficit=math.max(0,run.target.minimumEHP-r.ehp)
    local newFailure=false
    for _,k in ipairs(r.failed or {}) do
        local role=assert(gates[k])
        local base=baselineGate(run,k)
        local state=base==1 and "new_gate_failure" or base==0 and "baseline_gate_also_failed" or "baseline_gate_unknown"
        if base==1 then newFailure=true end
        add(role,state,k)
    end
    for _,k in ipairs(r.unknown or {}) do add(assert(gates[k]),"unknown_candidate_gate",k) end
    if not o.comparable then add("context","changed_or_unknown","combat_or_skill_coverage") end
    if o.dpsDeficit>0 then add("damage",o.comparable and "measured_deficit" or "context_limited_deficit","DPS") end
    if o.ehpDeficit>0 then add("defence",o.comparable and "measured_deficit" or "context_limited_deficit","EHP") end
    if newFailure then o.classification="functional_failure"
    elseif #(r.failed or {})>0 or #(r.unknown or {})>0 or not o.comparable then o.classification="review_required"
    elseif o.dpsDeficit>0 or o.ehpDeficit>0 then o.classification="performance_deficit"
    else o.classification="no_measured_deficit" end
    return o
end
function M.plan(run,league,batch)
    assert(run.state=="complete" and identity(run.target) and #run.results==#run.candidates and #run.results<=13
        and finite(run.target.minimumDPS) and run.target.minimumDPS>0 and finite(run.target.minimumEHP) and run.target.minimumEHP>0)
    local slots=slotMap(run)
    local prices=priceMap(run,league,batch)
    local out={rows={},groups={},investigation={},priced=0,unpriced=0,marketConfirmed=0,ranking="unavailable",
        recommendationEligible=0,uptime="unverified",readiness="hypotheses_only"}
    local bySlot={}
    for i,c in ipairs(run.candidates) do
        local original=assert(slots[c.slot]);assert(original.itemId==c.itemId)
        local p=bySlot[c.slot]
        if not p then
            p={slot=c.slot,itemId=c.itemId,observations={},partners={},price=prices[c.slot]}
            bySlot[c.slot]=p;out.rows[#out.rows+1]=p
        end
        local o=observation(run,c,run.results[i])
        assert(not p[o.kind]);p[o.kind]=o;p.observations[#p.observations+1]=o
    end
    local graph=run.target.dependencyEvidence.reconciliation
    local identities={}
    for slot,p in pairs(bySlot) do identities["equipment:"..slot..":"..p.itemId]=p end
    for _,e in ipairs(graph.edges) do
        if e.kind=="ring_reflection" and e.state=="observed" then
            local a,b=identities[e.sources[1]],identities[e.target]
            if a and b and a~=b then a.partners[b.slot]=true;b.partners[a.slot]=true end
        end
    end
    for _,p in ipairs(out.rows) do
        -- Prefer a measured compatible-base intervention as the investigation
        -- starting point, but retain the full removal evidence separately.
        p.primary=p.base_control and p.base_control.measured and p.base_control or p.removal
        assert(p.primary)
        if p.price then
            local g=out.groups[p.price.currency] or {};g[#g+1]=p
            out.groups[p.price.currency]=g;out.priced=out.priced+1
        else out.unpriced=out.unpriced+1 end
    end
    for _,g in pairs(out.groups) do
        table.sort(g,function(a,b)
            if a.price.amount~=b.price.amount then return a.price.amount>b.price.amount end
            return a.slot<b.slot
        end)
        for rank,p in ipairs(g) do p.priceRank=rank end
    end
    -- Prioritise investigation of proven gate changes, not buying items.
    -- No artificial weighting of DPS against EHP and no inference of price.
    local order={functional_failure=1,review_required=2,unmeasured=3,performance_deficit=4,no_measured_deficit=5}
    for _,p in ipairs(out.rows) do out.investigation[#out.investigation+1]=p end
    table.sort(out.investigation,function(a,b)
        local x,y=order[a.primary.classification],order[b.primary.classification]
        if x~=y then return x<y end
        return a.slot<b.slot
    end)
    for i,p in ipairs(out.investigation) do p.investigationRank=i end
    if out.priced>0 then out.ranking="manual_estimates_within_currency" end
    return out
end
function M.fixture()
    local n=0;local function check(v) assert(v,"compensation fixture "..(n+1));n=n+1 end
    local t={sourceCommit=string.rep("a",40),inputSHA256=string.rep("b",64),minimumDPS=100,minimumEHP=200,
        dependencyEvidence={reconciliation={edges={{kind="ring_reflection",state="observed",sources={"equipment:Ring 1:2"},target="equipment:Ring 2:3"}}}}}
    local run={target=t,state="complete",baseline={stats={MainSkillManaAffordable=1,AIGemResourceStatus=0}},
        candidates={{slot="Weapon 2",itemId=7,hash="a",functions={{kind="mana_exception",count=2}}},
            {slot="Ring 1",itemId=2,hash="b",functions={{kind="ring_reflection",count=1}}},
            {slot="Ring 2",itemId=3,hash="c",functions={}},
            {slot="Weapon 2",itemId=7,replacementId=8,hash="d",functions={{kind="mana_exception",count=2}}}},results={}}
    local function result(c,d,e)
        return {slot=c.slot,itemId=c.itemId,replacementId=c.replacementId,status="performance_loss",recommendationEligible=0,
            preservation=7,dps=d,ehp=e,contextSame=true,skillSame=true,enemySame=true,skillCoverageChanged=false,failed={},unknown={}}
    end
    for i,c in ipairs(run.candidates) do run.results[i]=result(c,80,180) end
    run.results[1].dps=nil;run.results[1].ehp=nil
    run.results[4].failed={"MainSkillManaAffordable","AIGemResourceStatus"}
    local p=M.plan(run)
    check(#p.rows==3 and p.unpriced==3 and p.ranking=="unavailable")
    check(p.rows[1].primary.kind=="base_control" and p.rows[1].removal.classification=="unmeasured")
    check(p.rows[1].primary.classification=="functional_failure" and p.rows[1].primary.dpsDeficit==20)
    local a=p.rows[1].primary.requirements
    check(a[1].role=="activation" and a[1].evidence[2].state=="new_gate_failure")
    check(a[2].role=="resource_stress" and a[2].evidence[1].state=="baseline_gate_also_failed")
    check(p.rows[2].partners["Ring 2"] and p.rows[3].partners["Ring 1"])
    check(p.recommendationEligible==0 and p.uptime=="unverified")
    check(p.investigation[1].slot=="Weapon 2" and p.rows[1].investigationRank==1)
    local function prices(raw) return M.manualPrices(run,"League",raw) end
    local b=prices("Weapon 2=3 divine; Ring 1=12 divine; Ring 2=100 chaos")
    p=M.plan(run,"League",b)
    check(p.priced==3 and p.groups.divine[1].slot=="Ring 1" and p.groups.divine[2].priceRank==2)
    check(p.groups.chaos[1].priceRank==1 and p.marketConfirmed==0)
    check(M.plan(run,"Other",b).priced==0)
    b.rows["Ring 1"].itemId=99;check(M.plan(run,"League",b).priced==0);b.rows["Ring 1"].itemId=2
    b.inputSHA256=string.rep("c",64);check(M.plan(run,"League",b).priced==0)
    check(not pcall(prices,"Weapon 2=0 divine"))
    check(not pcall(prices,"Weapon 2=3 divine; Weapon 2=4 chaos"))
    check(not pcall(prices,"Unknown=4 chaos"))
    check(not pcall(prices,"Ring 1=2 gold"))
    check(not pcall(prices,"Ring 1=2 chaos;"))
    check(M.plan(run,"League",prices("")).priced==0)
    run.results[2].contextSame=false;check(M.plan(run).rows[2].primary.classification=="review_required")
    run.results[2].contextSame=true;run.results[2].unknown={"AIGemSocketsMet"}
    check(M.plan(run).rows[2].primary.classification=="review_required")
    run.results[2].unknown={};run.results[2].dps=100;run.results[2].ehp=200
    check(M.plan(run).rows[2].primary.classification=="no_measured_deficit")
    run.results[3].itemId=99;check(not pcall(M.plan,run));run.results[3].itemId=3
    run.state="ready";check(not pcall(M.plan,run))
    check(not pcall(prices,"Ring 1=2 chaos"))
    return n,n
end
return M
