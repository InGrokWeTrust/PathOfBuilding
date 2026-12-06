-- Reference-scoped, offline comparable research. No transport or purchase.
-- A plan is not an offer, a price, a legal item or a validated replacement.
local M={}
local function integer(x,lo,hi)
    return type(x)=="number" and x>=lo and x<=hi and x%1==0
end
local function hex(x,n)
    return type(x)=="string" and #x==n and not x:find("[^0-9a-f]")
end
local function clean(x,n)
    return type(x)=="string" and #x>0 and #x<=n and not x:find("[%c%^<>]")
end
local function array(t,max)
    assert(type(t)=="table" and #t<=max)
    local n=0
    for k in pairs(t) do assert(integer(k,1,#t));n=n+1 end
    assert(n==#t)
end
local function scope(s)
    assert(type(s)=="table" and hex(s.sourceCommit,40) and hex(s.inputSHA256,64)
        and hex(s.referenceInputSHA256,64) and clean(s.league,80)
        and s.league==s.league:match("^%s*(.-)%s*$")
        and (s.realm=="pc" or s.realm=="xbox" or s.realm=="sony")
        and clean(s.patch,16) and s.patch:match("^3%.%d+%.%d+[%a]?$")
        and clean(s.treeVersion,32))
    return {sourceCommit=s.sourceCommit,inputSHA256=s.inputSHA256,
        referenceInputSHA256=s.referenceInputSHA256,league=s.league,realm=s.realm,
        patch=s.patch,treeVersion=s.treeVersion}
end
local function routes(row)
    local d=row.descriptor
    assert(type(d)=="table" and hex(d.fingerprint,64) and clean(d.base,160)
        and (d.rarity=="RARE" or d.rarity=="UNIQUE" or d.rarity=="RELIC")
        and type(d.corrupted)=="boolean" and integer(d.links,0,6))
    assert(d.rarity=="RARE" or clean(d.name,160))
    array(row.requirements,64)
    local seen,roles,compensation={},{},{}
    for _,r in ipairs(row.requirements) do
        assert(clean(r.role,64) and not seen[r.role]);seen[r.role]=true
        roles[#roles+1]=r.role
        array(r.routes,16)
        for _,route in ipairs(r.routes) do
            assert(clean(route,64));compensation[route]=true
        end
    end
    table.sort(roles)
    local channels={}
    for k in pairs(compensation) do channels[#channels+1]=k end
    table.sort(channels)
    local q={slot=row.slot,itemId=row.itemId,referenceFingerprint=d.fingerprint,
        base=d.base,rarity=d.rarity,name=d.name,referenceCorrupted=d.corrupted,
        referenceLinks=d.links,roles=roles,compensationRoutes=channels,
        exact={kind="direct_listing",state="provider_evidence_required",minIndependentSellers=3,
            fingerprintRequired=true,maxAgeSeconds=1800},
        functional={kind="alternative_acquisition",state="candidate_evidence_required",
            exactFingerprintRequired=false,legalItemRequired=true,wholeBuildNativeRetest=true},
        networkEligible=false,recommendationEligible=0}
    -- Rare does not establish mirror/craft eligibility. Never substitute these
    -- research routes for asking prices. Corrupted rare eligibility is unresolved.
    if d.rarity=="RARE" then
        q.mirror={kind="copy_service",state="eligibility_and_quote_required",
            mirrorEligibilityRequired=true,mirrorCurrencyCostRequired=true,serviceFeeRequired=true}
        q.craft={kind="craft_model",state="recipe_and_cost_evidence_required",
            patchRulesRequired=true,probabilityEvidenceRequired=true,materialCostsRequired=true}
    end
    return q
end
function M.plan(view,hints,now)
    assert(type(view)=="table" and view.marketConfirmed==0 and view.recommendationEligible==0)
    local sc=scope(view.scope)
    local priority=require("Modules.AIReferenceEconomy").prioritise(view,hints,now)
    local out={version=1,scope=sc,groups={},networkEligible=false,
        marketConfirmed=0,recommendationEligible=0,needsNativeRetest=true,
        status="research_plan_only",exactPriceGroups=priority.exactGroups,
        candidateGroups=0,unverifiedPatch=true,items=0,mirrorRoutes=0,craftRoutes=0}
    local ids={}
    for _,g in ipairs(priority.groups) do
        local q={key=g.key,priority=g.label,functionalRank=g.functionalRank,
            mechanicDisposition=g.mechanicDisposition,roles={},slots={},items={},
            jointNativeRetest=true,acquisitionMode="separate_physical_items",
            state="evidence_required",recommendationEligible=0}
        for _,r in ipairs(g.roles) do q.roles[#q.roles+1]=r end
        for _,s in ipairs(g.slots) do q.slots[#q.slots+1]=s end
        for _,r in ipairs(g.rows) do
            assert(integer(r.itemId,1,1000000) and not ids[r.itemId])
            ids[r.itemId]=true
            local item=routes(r)
            q.items[#q.items+1]=item;out.items=out.items+1
            if item.mirror then out.mirrorRoutes=out.mirrorRoutes+1 end
            if item.craft then out.craftRoutes=out.craftRoutes+1 end
        end
        out.groups[#out.groups+1]=q
    end
    return out
end
-- Actual V17 priority engine, not a stub. Synthetic inventory only.
function M.fixture()
    local n=0;local function check(v) assert(v,"comparable fixture "..(n+1));n=n+1 end
    local sc={sourceCommit=string.rep("a",40),inputSHA256=string.rep("b",64),
        referenceInputSHA256=string.rep("c",64),league="Fixture",realm="pc",patch="3.30.0",treeVersion="3_29"}
    local function row(slot,id,rarity,corrupted,partners,role,rank)
        return {slot=slot,itemId=id,functionalRank=rank,partners=partners,status="unknown",
            requirements={{role=role,routes={"equipment","passives"}}},
            descriptor={rarity=rarity,base="Fixture Base",name=rarity~="RARE" and "Fixture Unique" or nil,
                fingerprint=string.rep("d",64),corrupted=corrupted,links=0}}
    end
    local a=row("Ring 1",1,"RARE",false,{["Ring 2"]=true},"attributes",1)
    local b=row("Ring 2",2,"UNIQUE",true,{["Ring 1"]=true},"ring_pair",2)
    local c=row("Boots",3,"RARE",true,{},"damage",3)
    a.requirements[2]={role="ring_pair",routes={"paired_equipment"}}
    local pair={key="Ring 1 + Ring 2",slots={"Ring 1","Ring 2"},rows={a,b},mechanicDisposition="functional_repair_required",priced=0,complete=false}
    local boots={key="Boots",slots={"Boots"},rows={c},mechanicDisposition="evidence_review_required",priced=0,complete=false}
    local v={scope=sc,rows={a,b,c},groups={pair,boots},marketConfirmed=0,recommendationEligible=0}
    local now=72000
    local hints={viewIdentity=v,kind="aggregate_discovery_only",validatedAt=now-5,hints={["Ring 2"]={low=20,high=50}}}
    local function plan()return M.plan(v,hints,now) end
    local p=plan();local g=p.groups[1];local x,y=g.items[1],g.items[2]
    check(p.scope~=sc and p.scope.inputSHA256==sc.inputSHA256)
    check(p.networkEligible==false and p.marketConfirmed==0 and p.recommendationEligible==0)
    check(p.candidateGroups==0 and p.unverifiedPatch and p.status=="research_plan_only")
    check(#p.groups==2 and p.items==3 and #g.items==2 and g.jointNativeRetest)
    check(g.priority=="C1" and g.functionalRank==1 and p.groups[2].priority=="U1")
    check(g.acquisitionMode=="separate_physical_items" and g.acquisition==nil)
    check(x.referenceFingerprint==a.descriptor.fingerprint and x.exact.fingerprintRequired)
    check(x.exact.minIndependentSellers==3 and x.exact.maxAgeSeconds==1800)
    check(x.functional.wholeBuildNativeRetest and x.functional.legalItemRequired and not x.functional.exactFingerprintRequired)
    check(x.mirror.mirrorEligibilityRequired and x.mirror.serviceFeeRequired and x.mirror.mirrorCurrencyCostRequired)
    check(x.craft.probabilityEvidenceRequired and x.craft.patchRulesRequired and x.craft.materialCostsRequired)
    check(y.mirror==nil and y.craft==nil and y.referenceCorrupted)
    check(p.mirrorRoutes==2 and p.craftRoutes==2 and p.groups[2].items[1].referenceCorrupted)
    check(#x.compensationRoutes==3 and x.compensationRoutes[2]=="paired_equipment")
    check(not x.networkEligible and not y.networkEligible and x.functional.amount==nil)
    hints.validatedAt=now-1801;check(plan().groups[1].priority=="U1");hints.validatedAt=now-5
    b.low=11;b.mid=12;b.high=13;b.status="listing_estimate";b.confidence="bounded_exact_comparables";b.sampleCount=3
    check(plan().groups[1].priority=="P1" and plan().exactPriceGroups==0)
    a.low=20;a.mid=30;a.high=40;a.status=b.status;a.confidence=b.confidence;a.sampleCount=3
    pair.complete=true;pair.priced=2;pair.low=31;pair.mid=42;pair.high=53
    p=plan();check(p.groups[1].priority=="E1" and p.exactPriceGroups==1 and p.candidateGroups==0 and p.groups[1].acquisition==nil)
    pair.low=30;check(not pcall(plan));pair.low=31
    local old=sc.patch;sc.patch="3.30";check(not pcall(plan));sc.patch=old
    old=sc.inputSHA256;sc.inputSHA256="bad";check(not pcall(plan));sc.inputSHA256=old
    old=a.descriptor.fingerprint;a.descriptor.fingerprint="bad";check(not pcall(plan));a.descriptor.fingerprint=old
    old=a.descriptor.corrupted;a.descriptor.corrupted=nil;check(not pcall(plan));a.descriptor.corrupted=old
    old=c.itemId;c.itemId=1;check(not pcall(plan));c.itemId=old
    b.partners["Ring 1"]=nil;check(not pcall(plan));b.partners["Ring 1"]=true
    v.recommendationEligible=1;check(not pcall(plan));v.recommendationEligible=0
    a.requirements[3]=a.requirements[1];check(not pcall(plan));a.requirements[3]=nil
    check(plan().status=="research_plan_only" and v.rows[1]==a and v.groups[1]==pair)
    return n,n
end
return M
