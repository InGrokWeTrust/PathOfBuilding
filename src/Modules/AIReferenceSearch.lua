-- V22c: private, offline mechanic-aware search intent and price research.
-- This module never dispatches a query, grants provider permission, or
-- promotes manual/aggregate evidence to an offer or approved replacement.
local M={}
local function int(v,a,b) return type(v)=="number" and v>=a and v<=b and v%1==0 end
local function num(v,a,b) return type(v)=="number" and v>=a and v<=b end
local function clean(v,n) return type(v)=="string" and #v>0 and #v<=n and not v:find("[%c%^<>]") end
local function hex(v,n) return type(v)=="string" and #v==n and not v:find("[^0-9a-f]") end
local function array(t,max)
    assert(type(t)=="table" and #t<=max)
    local n=0;for k in pairs(t) do assert(int(k,1,#t));n=n+1 end
    assert(n==#t)
end
local function fields(t,names)
    assert(type(t)=="table")
    local set={}
    for k in names:gmatch("%S+") do set[k]=true;assert(t[k]~=nil) end
    for k in pairs(t) do assert(set[k]) end
end
local function median(t)
    table.sort(t);local n=#t
    return (t[math.floor((n+1)/2)]+t[math.ceil((n+1)/2)])/2
end
-- These are local search intents, not API payloads. Native hashes are only
-- provisional until a permitted provider verifies its stat catalogue.
-- A positive minimum is proposed only for a simple scalar explicit line.
-- Never convert a range, negative modifier, option, or magnitude multiplier
-- into a numeric threshold by guessing.
function M.filter(r,lookup)
    assert(type(r.line)=="string" and #r.line>0 and #r.line<=2048)
    local display=r.line:gsub("[\r\n]+"," ")
    assert(clean(display,2048))
    local critical=r.classification=="zero_dps_dependency" or r.classification=="new_viability_failure"
    local out={line=display,kind=r.kind,classification=r.classification,
        critical=critical,nativeStats=r.nativeStats or {},action=r.action,
        state="manual_mapping_required",networkEligible=false}
    if display~=r.line or (r.kind~="explicit" and r.kind~="implicit") then return out end
    local ok,ids,value,negate,prefix=pcall(lookup,r.line)
    if not ok or type(ids)~="table" or #ids~=1 or not int(ids[1],0,4294967295)
        or prefix~="stat_" or negate~=false then return out end
    out.provisionalId=r.kind..".stat_"..string.format("%.0f",ids[1])
    out.state="provider_catalogue_verification_required"
    local _,count=r.line:gsub("%d+%.?%d*","")
    local l=r.line:lower()
    local simple=l:match("^%+%d+ to strength$") or l:match("^%+%d+ to dexterity$")
        or l:match("^%+%d+ to intelligence$") or l:match("^%+%d+ to all attributes$")
        or l:match("^%+%d+ to maximum life$") or l:match("^%d+%% increased strength$")
        or l:match("^%d+%% increased attack speed$") or l:match("^%+%d+%% to chaos resistance$")
    if not critical and count==1 and simple and num(value,0.000001,1000000) then
        out.referenceValue=value
        out.minimums={value,math.floor(value*0.8),math.floor(value*0.6)}
    end
    return out
end
local function family(n) return (n:gsub("^Replica ","")) end
-- Related names are a research lane, never equivalent. Include same-base
-- unrelated uniques in the existing catalogue search, not this variant lane.
function M.variants(d,catalogue,parseItem,req)
    local out,seen={},{}
    if not d.name or d.rarity~="UNIQUE" then return out end
    local scanned=0
    for _,entries in pairs(catalogue or {}) do
        if type(entries)=="table" then for _,raw in ipairs(entries) do
            scanned=scanned+1;assert(scanned<=20000)
            if type(raw)=="string" and #raw<=16384 then
                local name,base=raw:match("^%s*([^\r\n]+)\r?\n([^\r\n]+)")
                if clean(name,160) and base==d.base and family(name)==family(d.name) and not seen[raw]
                    and not raw:lower():find("no longer obtainable",1,true) and not raw:lower():find("unreleased:",1,true) then
                    seen[raw]=true;assert(#out<16)
                    local ok,item=pcall(parseItem,raw)
                    local evidence
                    if ok and type(item)=="table" and item.base and req then
                        evidence=require("Modules.AIReferenceModifiers").catalogueEvidence(req,item)
                    end
                    out[#out+1]={name=name,base=base,relation=name==d.name and "same_named_unique" or "related_variant",
                        evidence=evidence,price="unknown",needsNativeRetest=true,
                        pricePremiumReason="unverified",recommendationEligible=0}
                end
            end
        end end
    end
    table.sort(out,function(a,b)
        if a.relation~=b.relation then return a.relation=="same_named_unique" end
        return a.name<b.name
    end)
    return out
end
function M.plan(view,requirements,lookup,catalogue,parseItem)
    assert(view.marketConfirmed==0 and view.recommendationEligible==0)
    array(view.rows,13);array(view.groups,13)
    local out={scope=view.scope,groups={},items=0,filters=0,mapped=0,critical=0,variants=0,
        networkEligible=false,marketConfirmed=0,recommendationEligible=0,needsNativeRetest=true,
        historyStatus="not_supplied",scopeSelected=view.scope~=nil}
    if requirements then
        assert(view.scope and requirements.sourceCommit==view.scope.sourceCommit
            and requirements.inputSHA256==view.scope.inputSHA256
            and requirements.needsWholeBuildRetest and requirements.recommendationEligible==0)
    end
    local seen={}
    for _,g in ipairs(view.groups) do
        array(g.rows,13)
        local group={key=g.key,items={},jointNativeRetest=true}
        for _,row in ipairs(g.rows) do
            assert(not seen[row.slot]);seen[row.slot]=true
            local d=row.descriptor
            assert(clean(row.slot,40) and int(row.itemId,1,1000000) and hex(d.fingerprint,64)
                and clean(d.base,160) and (d.rarity=="RARE" or d.rarity=="UNIQUE" or d.rarity=="RELIC"))
            local req=requirements and requirements.bySlot[row.slot]
            if req then assert(req.itemId==row.itemId) end
            local q={slot=row.slot,itemId=row.itemId,fingerprint=d.fingerprint,name=d.name,base=d.base,rarity=d.rarity,
                required={},review=0,unmeasured=0,compound=0,construction=0,linked=0,conditional=0,
                variants={},needsNativeRetest=true,networkEligible=false,
                routes={{kind="exact_fingerprint",match="exact",priceOrder="ascending"},
                    {kind="same_item_relaxed",match=d.name and "same_unique_name" or "same_rare_base",
                        priceOrder="ascending",relaxation={1,0.8,0.6}},
                    {kind="functional_alternative",match="native_mechanics",priceOrder="ascending"}},
                pricePremiumReason="unverified",referenceCorrupted=d.corrupted,referenceLinks=d.links}
            if req then
                array(req.required,128)
                q.review=#req.review;q.unmeasured=#req.unmeasured;q.compound=#(req.compound or {})
                q.construction=#(req.construction or {});q.linked=#(req.linked or {});q.conditional=#(req.conditional or {})
                for _,r in ipairs(req.required) do
                    local f=M.filter(r,lookup);q.required[#q.required+1]=f
                    out.filters=out.filters+1
                    if f.provisionalId then out.mapped=out.mapped+1 end
                    if f.critical then out.critical=out.critical+1 end
                end
            end
            q.variants=M.variants(d,catalogue,parseItem,req);out.variants=out.variants+#q.variants
            group.items[#group.items+1]=q;out.items=out.items+1
        end
        out.groups[#out.groups+1]=group
    end
    assert(out.items==#view.rows)
    for _,r in ipairs(view.rows) do assert(seen[r.slot]) end
    return out
end
-- Use the existing aggregate parser and its freshness/corruption gates for
-- every variant. Each row remains context only; no price-premium cause.
function M.variantContext(plan,data,now)
    local rows,variants={},{}
    for _,g in ipairs(plan.groups) do for _,q in ipairs(g.items) do
        -- Separate calls keep actual slot category validation intact.
        for _,v in ipairs(q.variants) do
            rows[#rows+1]={slot=q.slot,descriptor={rarity="UNIQUE",name=v.name,base=v.base,
                corrupted=q.referenceCorrupted,links=q.referenceLinks},classification="review_required",functionalRank=1}
            variants[#variants+1]=v
        end
    end end
    local out={validatedAt=nil,hinted=0,rows={},marketConfirmed=0,recommendationEligible=0}
    for i,row in ipairs(rows) do
        local h=require("Modules.AIReferenceEconomy").plan({scope=plan.scope,rows={row}},data,now)
        out.validatedAt=h.validatedAt
        local v=h.hints[row.slot]
        if v then
            out.rows[variants[i]]=v
            out.hinted=out.hinted+1
        end
    end
    return out
end
function M.nativePlan(view,requirements)
    return M.plan(view,requirements,require("Classes.TradeHelpers").findTradeHash,data.uniques,function(raw)
        local item=new("Item"):Item(raw)
        if item.base then item:BuildModList() end
        return item
    end)
end
-- Optional deliberately supplied local research dataset. No receipt can
-- authorise transport. Historical medians are per identical item fingerprint,
-- same league/realm/patch, in chaos with explicit manual conversion provenance.
-- Require independent sellers for current comparisons, exclude candidate,
-- and never compare different corruption/roll fingerprints.
function M.priceResearch(plan,batch,now)
    fields(batch,"version source scope leagueStart leagueEnd history listings")
    assert(batch.version==1 and batch.source=="manual_local_research" and plan.scope and int(now,1,1e12))
    fields(batch.scope,"sourceCommit inputSHA256 referenceInputSHA256 league realm patch treeVersion")
    for k,v in pairs(plan.scope) do assert(batch.scope[k]==v) end
    assert(int(batch.leagueStart,1,now) and int(batch.leagueEnd,batch.leagueStart+1,1e12)
        and batch.leagueEnd-batch.leagueStart<=366*86400)
    array(batch.history,512);array(batch.listings,130)
    local phase=now>=batch.leagueEnd and "ended" or
        (now-batch.leagueStart<=7*86400 and "early" or
        (batch.leagueEnd-now<=14*86400 and "late" or "mid"))
    local out={phase=phase,leagueStart=batch.leagueStart,leagueEnd=batch.leagueEnd,leagueDates="manual_unverified",history={},opportunities={},
        networkEligible=false,marketConfirmed=0,recommendationEligible=0,needsNativeRetest=true}
    local histories,days={},{}
    for _,r in ipairs(batch.history) do
        fields(r,"fingerprint observedAt medianChaos independentSellers")
        assert(hex(r.fingerprint,64) and int(r.observedAt,batch.leagueStart,math.min(now,batch.leagueEnd))
            and num(r.medianChaos,0.000001,1e12) and int(r.independentSellers,3,10000))
        local day=math.floor(r.observedAt/86400)
        local key=r.fingerprint..":"..day;assert(not days[key]);days[key]=true
        local h=histories[r.fingerprint] or {};histories[r.fingerprint]=h;h[#h+1]=r
    end
    for fp,rows in pairs(histories) do
        table.sort(rows,function(a,b)return a.observedAt<b.observedAt end)
        local values={}
        for _,r in ipairs(rows) do values[#values+1]=r.medianChaos end
        out.history[fp]={days=#rows,first=rows[1].observedAt,last=rows[#rows].observedAt,
            median=median(values),latest=rows[#rows].medianChaos,firstMedian=rows[1].medianChaos,confidence="manual_context_only"}
    end
    local ids,byFingerprint={},{}
    for _,r in ipairs(batch.listings) do
        fields(r,"fingerprint listingId sellerKey observedAt askingChaos")
        assert(hex(r.fingerprint,64) and clean(r.listingId,128) and hex(r.sellerKey,64)
            and int(r.observedAt,batch.leagueStart,now) and num(r.askingChaos,0.000001,1e12)
            and not ids[r.listingId])
        ids[r.listingId]=true
        if now-r.observedAt<=1800 and r.observedAt<=batch.leagueEnd and phase~="ended" then
            local rows=byFingerprint[r.fingerprint] or {};byFingerprint[r.fingerprint]=rows;rows[#rows+1]=r
        end
    end
    -- Only exact reference fingerprints can be flagged by this bounded pilot.
    for _,g in ipairs(plan.groups) do for _,q in ipairs(g.items) do
        local rows=byFingerprint[q.fingerprint] or {}
        assert(#rows<=10)
        for _,candidate in ipairs(rows) do
            local sellers,values={},{}
            for _,r in ipairs(rows) do
                if r.sellerKey~=candidate.sellerKey then
                    local old=sellers[r.sellerKey]
                    sellers[r.sellerKey]=old and math.min(old,r.askingChaos) or r.askingChaos
                end
            end
            for _,price in pairs(sellers) do values[#values+1]=price end
            if #values>=3 then
                local mid=median(values)
                -- 30% below the observed peer median is a research heuristic,
                -- never a verified saving, fair value or available listing.
                if candidate.askingChaos<=0.7*mid then
                    out.opportunities[#out.opportunities+1]={slot=q.slot,fingerprint=q.fingerprint,
                        listingId=candidate.listingId,askingChaos=candidate.askingChaos,peerMedianChaos=mid,
                        independentPeers=#values,observedAt=candidate.observedAt,
                        status="manual_underpricing_hypothesis",needsNativeRetest=true,recommendationEligible=0}
                end
            end
        end
    end end
    table.sort(out.opportunities,function(a,b)
        local ar,br=a.askingChaos/a.peerMedianChaos,b.askingChaos/b.peerMedianChaos
        if ar~=br then return ar<br end
        if a.slot~=b.slot then return a.slot<b.slot end
        return a.listingId<b.listingId
    end)
    return out
end
function M.read()
    local root,dir=os.getenv("LOCALAPPDATA"),os.getenv("POB_AI_REFERENCE_DIR")
    if not root or not dir then return nil end
    root=root:gsub("\\","/"):gsub("/+$","").."/PoBTradeBridge/"
    dir=dir:gsub("\\","/")
    if dir:sub(1,#root):lower()~=root:lower() or not dir:sub(#root+1):match("^reference%-session%-[%w_%-]+$") then return nil end
    local f=io.open(root.."manual-market-research-v1.json","rb")
    if not f then return nil end
    local ok,raw=pcall(f.read,f,262145);f:close()
    if not ok or type(raw)~="string" or #raw>262144 then return nil end
    local decoded,value,pos,err=pcall(require("dkjson").decode,raw)
    if decoded and not err and type(value)=="table" and not raw:sub(pos or 1):find("%S") then return value end
end
function M.fixture()
    local n=0;local function check(v) assert(v,"search research fixture "..(n+1));n=n+1 end
    local fp=string.rep("a",64)
    local sc={sourceCommit=string.rep("b",40),inputSHA256=fp,referenceInputSHA256=fp,
        league="Fixture",realm="pc",patch="3.30.0",treeVersion="3_30"}
    local r={slot="Boots",itemId=7,descriptor={fingerprint=fp,base="Boots",name="Replica Fixture",rarity="UNIQUE",corrupted=false,links=0}}
    local view={scope=sc,rows={r},groups={{key="Boots",rows={r}}},marketConfirmed=0,recommendationEligible=0}
    local req={sourceCommit=sc.sourceCommit,inputSHA256=fp,needsWholeBuildRetest=true,recommendationEligible=0,
        bySlot={Boots={itemId=7,required={{line="+100 to Strength",kind="explicit",classification="measured_performance_loss",nativeStats={"Str"}},
            {line="Fixture critical",kind="explicit",classification="zero_dps_dependency",nativeStats={"Damage"}}},
            review={},unmeasured={},compound={},construction={},linked={},conditional={}}}}
    local function lookup(line) return {123},100,false,"stat_" end
    local function parse(raw)
        return {base={},explicitModLines={{line="+100 to Strength",modList={{name="Str"}}}}}
    end
    local catalogue={boots={"Fixture\nBoots\n+100 to Strength","Replica Fixture\nBoots\nFixture critical","Other\nBoots\n+20 to Strength"}}
    local p=M.plan(view,req,lookup,catalogue,parse)
    check(p.items==1 and p.filters==2 and p.mapped==2 and p.critical==1 and p.variants==2)
    local q=p.groups[1].items[1]
    check(q.required[1].provisionalId=="explicit.stat_123" and q.required[1].minimums[2]==80)
    check(q.required[2].critical and q.required[2].minimums==nil)
    check(q.variants[1].name=="Replica Fixture" and q.variants[2].relation=="related_variant")
    check(q.variants[2].evidence.criticalMissing==1 and q.variants[2].pricePremiumReason=="unverified")
    check(#q.routes==3 and q.routes[2].match=="same_unique_name")
    check(not p.networkEligible and p.marketConfirmed==0 and p.recommendationEligible==0)
    check(M.filter(req.bySlot.Boots.required[1],function() return {1,2},100,false,"stat_" end).provisionalId==nil)
    check(M.filter(req.bySlot.Boots.required[1],function() return {1},100,true,"stat_" end).provisionalId==nil)
    check(M.filter({line="Adds 1 to 90 Damage per 80 Strength",kind="explicit"},lookup).minimums==nil)
    check(M.filter({line="+100 to Strength",kind="crafted"},lookup).provisionalId==nil)
    req.inputSHA256=string.rep("c",64);check(not pcall(M.plan,view,req,lookup,catalogue,parse));req.inputSHA256=fp
    local now=10000000
    local batch={version=1,source="manual_local_research",scope=sc,leagueStart=now-86400*3,leagueEnd=now+86400*60,
        history={{fingerprint=fp,observedAt=now-86400,medianChaos=120,independentSellers=3}},
        listings={}}
    for i,v in ipairs({20,100,110,120}) do
        batch.listings[i]={fingerprint=fp,listingId=tostring(i),sellerKey=string.rep(tostring(i),64),observedAt=now,askingChaos=v}
    end
    local h=M.priceResearch(p,batch,now)
    check(h.phase=="early" and h.history[fp].median==120 and #h.opportunities==1)
    check(h.opportunities[1].askingChaos==20 and h.opportunities[1].peerMedianChaos==110 and h.opportunities[1].independentPeers==3)
    check(h.marketConfirmed==0 and h.recommendationEligible==0 and h.opportunities[1].needsNativeRetest)
    batch.listings[4].sellerKey=batch.listings[3].sellerKey;check(#M.priceResearch(p,batch,now).opportunities==0)
    batch.listings[4].sellerKey=string.rep("4",64);batch.listings[4].observedAt=now-1801
    check(#M.priceResearch(p,batch,now).opportunities==0)
    batch.listings[4].observedAt=now;batch.listings[4].fingerprint=string.rep("d",64)
    check(#M.priceResearch(p,batch,now).opportunities==0)
    batch.listings[4].fingerprint=fp;batch.leagueEnd=now+86400*5;batch.leagueStart=now-86400*20
    check(M.priceResearch(p,batch,now).phase=="late")
    batch.leagueEnd=now;check(#M.priceResearch(p,batch,now).opportunities==0)
    batch.leagueEnd=now+86400*5;batch.history[2]=batch.history[1];check(not pcall(M.priceResearch,p,batch,now))
    batch.history[2]=nil;batch.listings[4].listingId="3";check(not pcall(M.priceResearch,p,batch,now))
    batch.listings[4].listingId="4";batch.source="trusted";check(not pcall(M.priceResearch,p,batch,now))
    batch.source="manual_local_research";batch.scope={};check(not pcall(M.priceResearch,p,batch,now))
    check(M.filter({line="Strength bonus\nfixture",kind="explicit"},lookup).provisionalId==nil)
    local data={version=1,source="poe_ninja_economy",leagueId="Fixture",league="Fixture",
        validatedAt=now,realm="unverified",patch="unverified",currency={},items={
            {id=1,category="UniqueArmour",name="Fixture",base="Boots",corruption=-1,links=0,variant="",chaos=5,count=3,listingCount=3},
            {id=2,category="UniqueArmour",name="Replica Fixture",base="Boots",corruption=-1,links=0,variant="",chaos=80,count=3,listingCount=3}}}
    local ctx=M.variantContext(p,data,now)
    check(ctx.hinted==2 and ctx.rows[q.variants[2]].low==5 and ctx.rows[q.variants[1]].low==80
        and ctx.rows[q.variants[2]].contextOnly and ctx.marketConfirmed==0)
    data.validatedAt=now-1801;check(not pcall(M.variantContext,p,data,now))
    return n,n
end
return M
