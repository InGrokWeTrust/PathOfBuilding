-- Offline, private reference valuation. No transport, approval, purchase or
-- candidate application. Only a separately authorised local adapter may
-- supply observations. Receipt fields cannot grant provider permission.
local M={}
local currency={chaos=true,divine=true,mirror=true}
local realms={pc=true,xbox=true,sony=true}
local kinds={functional_failure=true,review_required=true,unmeasured=true,
    performance_deficit=true,no_measured_deficit=true}
local function finite(x) return type(x)=="number" and x==x and math.abs(x)<1e15 end
local function positive(x) return finite(x) and x>0 end
local function integer(x,lo,hi) return finite(x) and x%1==0 and x>=lo and x<=hi end
local function hex(x,n) return type(x)=="string" and #x==n and not x:find("[^0-9a-f]") end
local function token(x,n) return type(x)=="string" and #x>0 and #x<=n and not x:find("[^%w_%-%.]") end
local function clean(x,n) return type(x)=="string" and #x>0 and #x<=n and not x:find("[%c%^<>]") end
local function hash(s) return require("sha2").sha256(s) end
local function fields(t,keys)
    assert(type(t)=="table")
    local allowed={}
    for k in keys:gmatch("%S+") do allowed[k]=true;assert(t[k]~=nil) end
    for k in pairs(t) do assert(allowed[k]) end
end
local function array(t,max)
    assert(type(t)=="table" and #t<=max)
    local n=0
    for k in pairs(t) do assert(integer(k,1,#t));n=n+1 end
    assert(n==#t)
end
local function fresh(t,now,age) return integer(t,1,now) and now-t<=age end
local function sameScope(a,b)
    fields(b,"sourceCommit inputSHA256 referenceInputSHA256 league realm patch treeVersion")
    for k,v in pairs(a) do assert(b[k]==v) end
end
local function scope(target,context)
    assert(target.mode=="configured" and target.uptime=="unverified" and hex(target.sourceCommit,40)
        and hex(target.inputSHA256,64) and hex(target.referenceInputSHA256 or target.inputSHA256,64)
        and positive(target.minimumDPS) and positive(target.minimumEHP)
        and clean(target.treeVersion,32))
    fields(context,"league realm patch")
    assert(clean(context.league,80) and context.league==context.league:match("^%s*(.-)%s*$") and realms[context.realm] and type(context.patch)=="string"
        and context.patch:match("^3%.%d+%.%d+[%a]?$") and #context.patch<=16)
    return {sourceCommit=target.sourceCommit,inputSHA256=target.inputSHA256,
        referenceInputSHA256=target.referenceInputSHA256 or target.inputSHA256,
        league=context.league,realm=context.realm,patch=context.patch,treeVersion=target.treeVersion}
end
-- Conservative exact-comparable identity, including native range overrides,
-- sockets, influences, corruption, crafted/fractured mods and special rolls.
-- Rare display names, instance IDs and historical price notes are not value
-- features. No fuzzy matching or unique-name-only valuation.
function M.descriptor(raw,ranges)
    assert(type(raw)=="string" and #raw>0 and #raw<=16384)
    local lines={}
    for line in raw:gmatch("[^\r\n]+") do
        line=line:match("^%s*(.-)%s*$")
        if line~="" then assert(not line:find("[%c]"));lines[#lines+1]=line end
    end
    local rarity=lines[1] and lines[1]:match("^Rarity: (%u+)$")
    assert(rarity=="RARE" or rarity=="UNIQUE" or rarity=="RELIC")
    assert(clean(lines[2],160) and clean(lines[3],160))
    local parts={lines[1],rarity=="RARE" and "<rare>" or lines[2],lines[3]}
    local notes,ids=0,0
    for i=4,#lines do
        local l=lines[i]
        if l:match("^Unique ID:") then ids=ids+1;assert(ids==1)
        elseif l:match("^Note:") then notes=notes+1;assert(notes==1)
        else parts[#parts+1]=l end
    end
    array(ranges,128)
    local rs,seen={},{}
    for _,r in ipairs(ranges) do
        fields(r,"id range")
        assert(integer(r.id,1,128) and finite(r.range) and r.range>=0 and r.range<=1 and not seen[r.id])
        seen[r.id]=true;rs[#rs+1]={id=r.id,range=r.range}
    end
    table.sort(rs,function(a,b)return a.id<b.id end)
    local vals={}
    for _,r in ipairs(rs) do vals[#vals+1]=string.format("%d:%.17g",r.id,r.range) end
    -- Length framing prevents delimiters inside item text from aliasing.
    local key=table.concat(parts,"\n")
    local corrupted,links=false,0
    for _,l in ipairs(lines) do
        if l=="Corrupted" then corrupted=true end
        local sockets=l:match("^Sockets: (.+)$")
        if sockets then
            for group in sockets:gmatch("%S+") do
                if group:match("^[RGBWA%-]+$") then
                    local _,count=group:gsub("[RGBWA]","")
                    links=math.max(links,count)
                end
            end
        end
    end
    return {fingerprint=hash(#key..":"..key..":"..table.concat(vals,",")),
        rarity=rarity,base=lines[3],name=rarity~="RARE" and lines[2] or nil,corrupted=corrupted,links=links}
end
local function unique(parent,tag,id)
    local found
    for _,n in ipairs(parent or {}) do
        if type(n)=="table" and n.elem==tag and (not id or tonumber(n.attrib.id)==id) then
            assert(not found);found=n
        end
    end
    return assert(found)
end
local function inventory(root,setId,plan)
    local items=unique(root,"Items")
    assert(items.attrib and tonumber(items.attrib.activeItemSet)==setId and items.attrib.useSecondWeaponSet~="true")
    local set=unique(items,"ItemSet",setId)
    assert(set.attrib.useSecondWeaponSet~="true")
    local ids,slots,out={},{},{}
    for _,n in ipairs(items) do
        if type(n)=="table" and n.elem=="Item" then
            local id=tonumber(n.attrib.id)
            assert(integer(id,1,1000000) and not ids[id]);ids[id]=n
        end
    end
    for _,n in ipairs(set) do
        if type(n)=="table" and n.elem=="Slot" then
            local slot,id=n.attrib.name,tonumber(n.attrib.itemId)
            assert(clean(slot,40) and integer(id,0,1000000) and slots[slot]==nil);slots[slot]=id
        end
    end
    for _,p in ipairs(plan.rows) do
        assert(slots[p.slot]==p.itemId and ids[p.itemId] and not out[p.slot])
        local raw,ranges=nil,{}
        for _,v in ipairs(ids[p.itemId]) do
            if type(v)=="string" then assert(not raw);raw=v
            else
                assert(type(v)=="table" and v.elem=="ModRange" and #v==0)
                ranges[#ranges+1]={id=tonumber(v.attrib.id),range=tonumber(v.attrib.range)}
            end
        end
        local d=M.descriptor(raw,ranges)
        out[p.slot]={itemId=p.itemId,descriptor=d}
    end
    return out
end
-- Historical aggregate traded-volume rate, explicitly chaos per source unit.
-- These IDs are from the native currency catalogue; no inverse guessing,
-- fixed ratio or transitive conversion. The source hour is not fetch time.
local exchangeIds={chaos="Metadata/Items/Currency/CurrencyRerollRare",
    divine="Metadata/Items/Currency/CurrencyModValues",
    mirror="Metadata/Items/Currency/CurrencyDuplicate"}
function M.exchangeRate(context,hour,response,from)
    fields(context,"league realm patch")
    assert(clean(context.league,80) and context.league==context.league:match("^%s*(.-)%s*$") and realms[context.realm] and type(context.patch)=="string"
        and context.patch:match("^3%.%d+%.%d+[%a]?$") and #context.patch<=16)
    assert(currency[from] and from~="chaos" and integer(hour,1,1e12) and hour%3600==0
        and type(response)=="table" and response.next_change_id==hour+3600)
    array(response.markets,20000)
    local a,b=exchangeIds[from],exchangeIds.chaos
    local found
    for _,m in ipairs(response.markets) do
        if m.league==context.league and type(m.market_pair)=="table" and #m.market_pair==2
            and ((m.market_pair[1]==a and m.market_pair[2]==b) or (m.market_pair[1]==b and m.market_pair[2]==a)) then
            assert(not found and type(m.volume_traded)=="table")
            local x,y=m.volume_traded[a],m.volume_traded[b]
            assert(integer(x,1,1e12) and integer(y,1,1e12))
            found={source="ggg_currency_exchange",kind="historical_volume_ratio",from=from,to="chaos",
                league=context.league,realm=context.realm,patch=context.patch,
                observedAt=hour+3600,baseVolume=x,quoteVolume=y}
        end
    end
    return found
end
local function analyse(plan,inv,sc,batch,providers,now)
    assert(integer(now,1,1e12))
    local out={rows={},groups={},investigation={},scope=sc,priced=0,unpriced=0,marketConfirmed=0,
        recommendationEligible=0,readiness="market_evidence_pending",uptime="unverified",
        coverage="ordinary_equipment_only",completeTotal=false}
    local rate,bySlot,listingIds={}, {},{}
    out.rateEvidence=rate
    local samples={}
    if batch~=nil then
        fields(batch,"version scope listings rates")
        assert(batch.version==1);sameScope(sc,batch.scope)
        array(batch.listings,110);array(batch.rates,2)
        for _,r in ipairs(batch.rates) do
            fields(r,"source kind from to observedAt baseVolume quoteVolume league realm patch")
            assert(providers[r.source]=="exchange" and r.source=="ggg_currency_exchange"
                and r.league==sc.league and r.realm==sc.realm and r.patch==sc.patch
                and r.kind=="historical_volume_ratio" and currency[r.from] and r.from~="chaos" and r.to=="chaos"
                and rate[r.from]==nil and integer(r.baseVolume,1,1e12) and integer(r.quoteVolume,1,1e12))
            assert(integer(r.observedAt,1,now) and r.observedAt%3600==0)
            rate[r.from]={value=r.quoteVolume/r.baseVolume,observedAt=r.observedAt,source=r.source,
                valid=fresh(r.observedAt,now,10800)}
        end
        for _,v in ipairs(batch.listings) do
            fields(v,"source kind slot itemId listingId sellerKey observedAt amount currency raw ranges league realm patch")
            assert(providers[v.source]=="listing" and v.kind=="direct_listing" and token(v.source,64)
                and v.league==sc.league and v.realm==sc.realm and v.patch==sc.patch
                and inv[v.slot] and inv[v.slot].itemId==v.itemId and token(v.listingId,128)
                and hex(v.sellerKey,64) and not listingIds[v.listingId] and currency[v.currency]
                and positive(v.amount) and v.amount<=1000000 and integer(v.observedAt,1,now))
            listingIds[v.listingId]=true
            local d=M.descriptor(v.raw,v.ranges)
            local s=samples[v.slot] or {count=0,values={},sellers={},stale=0,mismatch=0,noRate=0}
            samples[v.slot]=s;s.count=s.count+1;assert(s.count<=10)
            if d.fingerprint~=inv[v.slot].descriptor.fingerprint then s.mismatch=s.mismatch+1
            elseif not fresh(v.observedAt,now,1800) then s.stale=s.stale+1
            elseif v.currency~="chaos" and (not rate[v.currency] or not rate[v.currency].valid
                or math.abs(v.observedAt-rate[v.currency].observedAt)>10800) then s.noRate=s.noRate+1
            elseif not s.sellers[v.sellerKey] then
                local x=v.amount*(v.currency=="chaos" and 1 or rate[v.currency].value)
                assert(positive(x))
                s.sellers[v.sellerKey]=true
                s.values[#s.values+1]=x
            end
        end
    end
    for _,p in ipairs(plan.rows) do
        assert(inv[p.slot] and kinds[p.primary.classification] and not bySlot[p.slot])
        local s=samples[p.slot] or {count=0,values={},stale=0,mismatch=0,noRate=0}
        local n=#s.values
        local row={slot=p.slot,itemId=p.itemId,classification=p.primary.classification,
            requirements=p.primary.requirements,partners=p.partners,comparable=p.primary.comparable,
            functionalRank=p.investigationRank,
            descriptor=inv[p.slot].descriptor,acquisition="exact_comparable_required",
            sampleCount=n,reportedCount=s.count,stale=s.stale,mismatch=s.mismatch,noRate=s.noRate,
            status=n>=3 and "listing_estimate" or n>0 and "insufficient_sample" or "unknown",
            recommendationEligible=0,needsNativeRetest=true}
        if n>=3 then
            table.sort(s.values)
            row.low=s.values[1];row.high=s.values[n]
            row.mid=(s.values[math.floor((n+1)/2)]+s.values[math.ceil((n+1)/2)])/2
            row.confidence="bounded_exact_comparables"
            out.priced=out.priced+1
        else out.unpriced=out.unpriced+1 end
        bySlot[p.slot]=row;out.rows[#out.rows+1]=row
    end
    -- Connected partner components are one investigation, not one item.
    -- Each physical acquisition counts once. No copied ring value or assumed
    -- mirror fee, compensation cost, savings or combined native deltas.
    local seen={}
    for _,row in ipairs(out.rows) do
        if not seen[row.slot] then
            local group={slots={},rows={},priced=0,low=0,mid=0,high=0,needsNativeRetest=true,
                recommendationEligible=0}
            local function visit(x)
                if seen[x.slot] then return end
                seen[x.slot]=true;group.slots[#group.slots+1]=x.slot;group.rows[#group.rows+1]=x
                if x.low then
                    group.priced=group.priced+1
                    group.low=group.low+x.low;group.mid=group.mid+x.mid;group.high=group.high+x.high
                end
                for partner in pairs(x.partners) do
                    local other=assert(bySlot[partner]);assert(other.partners[x.slot]);visit(other)
                end
            end
            visit(row);table.sort(group.slots)
            group.key=table.concat(group.slots," + ")
            group.complete=group.priced==#group.slots
            local critical,review,deficit=false,false,false
            for _,v in ipairs(group.rows) do
                critical=critical or v.classification=="functional_failure"
                review=review or v.classification=="review_required" or v.classification=="unmeasured" or not v.comparable
                deficit=deficit or v.classification=="performance_deficit"
            end
            group.mechanicDisposition=critical and "functional_repair_required" or review and "evidence_review_required"
                or deficit and "performance_compensation_required" or "native_retest_required"
            if group.priced==0 then group.low=nil;group.mid=nil;group.high=nil end
            out.groups[#out.groups+1]=group
            if group.complete then out.investigation[#out.investigation+1]=group end
        end
    end
    table.sort(out.investigation,function(a,b)
        if a.low~=b.low then return a.low>b.low end
        return a.key<b.key
    end)
    for i,g in ipairs(out.investigation) do g.investigationRank=i end
    if out.priced>0 then
        local low,mid,high=0,0,0
        for _,v in ipairs(out.rows) do
            if v.low then low=low+v.low;mid=mid+v.mid;high=high+v.high end
        end
        out.partialTotal={low=low,mid=mid,high=high,currency="chaos",priced=out.priced,total=#out.rows}
        out.completeTotal=out.unpriced==0
        out.readiness="estimated_investigation_only"
    end
    out.ranking=#out.investigation>0 and "lower_observed_asking_band_descending" or "unavailable"
    return out
end
-- All entry points use the same exact approved snapshot and complete native
-- contribution plan. No market scope is needed to discover local equipment.
local function referenceInventory(run,snapshot)
    assert(run.state=="complete" and type(snapshot)=="table" and type(snapshot.raw)=="string"
        and #snapshot.raw<=2097152 and hash(snapshot.raw)==run.target.inputSHA256)
    assert(run.target.mode=="configured" and run.target.uptime=="unverified")
    local functional=require("Modules.AIReferenceCompensation").plan(run)
    local xml,err=common.xml.ParseXML(snapshot.raw)
    assert(not err and type(xml)=="table" and xml[1].elem=="PathOfBuilding")
    assert(snapshot.meta and integer(snapshot.meta.itemSet,1,1000000))
    return functional,inventory(xml[1],snapshot.meta.itemSet,functional)
end
local function sourcePlan(out,sc)
    out.sourcePlan={scopeSelected=sc~=nil,
        currency={source="ggg_currency_exchange",status="local_adapter_not_connected",
            kind="historical_volume_ratio",authorizationRequired=true},
        equipment={status="permitted_provider_required",authorizationRequired=true,
            automaticSearch=false},requests={}}
    for _,row in ipairs(out.rows) do
        local d=row.descriptor
        out.sourcePlan.requests[#out.sourcePlan.requests+1]={slot=row.slot,itemId=row.itemId,
            fingerprint=d.fingerprint,base=d.base,rarity=d.rarity,name=d.name,
            match="exact_comparable_required",functionalRank=row.functionalRank,
            classification=row.classification,partners=row.partners,networkEligible=false}
    end
    table.sort(out.sourcePlan.requests,function(a,b)return a.functionalRank<b.functionalRank end)
    return out
end
function M.inspect(run,snapshot,now)
    local functional,inv=referenceInventory(run,snapshot)
    return sourcePlan(analyse(functional,inv,nil,nil,{},now),nil)
end
-- Production entry is local-only. providers is a code-side allowlist, never a
-- receipt property. This is not independent retrieval/provenance verification.
function M.plan(run,snapshot,context,batch,providers,now)
    local sc=scope(run.target,context)
    local functional,inv=referenceInventory(run,snapshot)
    return sourcePlan(analyse(functional,inv,sc,batch,providers or {},now),sc)
end
-- Narrow contract for the future trusted local currency adapter. An arbitrary
-- imported JSON or mailbox receipt must never be routed here as proof of access.
-- No listing evidence is accepted and no item becomes priced by a rate alone.
function M.currencyPlan(run,snapshot,context,receipt,now)
    local sc=scope(run.target,context)
    fields(receipt,"version scope hour source status rates")
    assert(receipt.version==1 and receipt.source=="ggg_currency_exchange")
    sameScope(sc,receipt.scope)
    assert(integer(now,1,1e12) and integer(receipt.hour,3600,now)
        and receipt.hour%3600==0 and receipt.hour+3600<=now
        and now-(receipt.hour+3600)<=10800)
    local statuses={observed=true,no_matching_market=true,end_of_stream=true,
        rate_limited=true,source_unavailable=true,invalid_response=true,hour_limit=true}
    assert(statuses[receipt.status]);array(receipt.rates,2)
    assert((receipt.status=="observed" and #receipt.rates>0) or
        (receipt.status~="observed" and #receipt.rates==0))
    for _,r in ipairs(receipt.rates) do
        assert(type(r)=="table" and r.observedAt==receipt.hour+3600)
    end
    local out=M.plan(run,snapshot,context,{version=1,scope=sc,listings={},rates=receipt.rates},
        {ggg_currency_exchange="exchange"},now)
    out.sourcePlan.currency.status=receipt.status
    out.sourcePlan.currency.hour=receipt.hour
    return out
end
function M.fixture()
    local n=0;local function check(v) assert(v,"market fixture "..(n+1));n=n+1 end
    local raw="Rarity: RARE\nFixture\nRing\nUnique ID: a\nImplicits: 0\n+20 to Strength"
    local ranges={{id=1,range=0.5}}
    local d=M.descriptor(raw,ranges)
    check(d.fingerprint==M.descriptor(raw:gsub("Fixture","Other"):gsub("ID: a","ID: b").."\nNote: ~price 9 divine",ranges).fingerprint)
    check(d.fingerprint~=M.descriptor(raw:gsub("20","21"),ranges).fingerprint)
    check(d.fingerprint~=M.descriptor(raw,{{id=1,range=0.6}}).fingerprint)
    check(d.fingerprint~=M.descriptor(raw.."\nMirrored",ranges).fingerprint)
    check(not pcall(M.descriptor,raw,{{id=1,range=0.5},{id=1,range=0.6}}))
    local target={mode="configured",uptime="unverified",sourceCommit=string.rep("a",40),
        inputSHA256=string.rep("b",64),referenceInputSHA256=string.rep("c",64),
        minimumDPS=100,minimumEHP=200,treeVersion="3_29"}
    local context={league="Fixture",realm="pc",patch="3.30.0"}
    local sc=scope(target,context)
    check(sc.referenceInputSHA256~=sc.inputSHA256)
    check(not pcall(scope,target,{league="",realm="pc",patch="3.30.0"}))
    local function row(slot,id,partners)
        return {slot=slot,itemId=id,partners=partners,primary={classification="functional_failure",
            requirements={{role="ring_pair"}},comparable=true}}
    end
    local p={rows={row("Ring 1",1,{["Ring 2"]=true}),row("Ring 2",2,{["Ring 1"]=true}),row("Belt",3,{})}}
    local inv={}
    for _,v in ipairs(p.rows) do inv[v.slot]={itemId=v.itemId,descriptor=d} end
    local root={elem="PathOfBuilding",{elem="Items",attrib={activeItemSet="1"},{elem="Item",attrib={id="1"},raw,
        {elem="ModRange",attrib={id="1",range="0.5"}}},{elem="ItemSet",attrib={id="1"},
        {elem="Slot",attrib={name="Ring 1",itemId="1"}}}}}
    check(inventory(root,1,{rows={p.rows[1]}})["Ring 1"].descriptor.fingerprint==d.fingerprint)
    check(not pcall(inventory,root,1,{rows={p.rows[2]}}))
    root[1].attrib.activeItemSet="2";check(not pcall(inventory,root,1,{rows={p.rows[1]}}));root[1].attrib.activeItemSet="1"
    root[1].attrib.useSecondWeaponSet="true";check(not pcall(inventory,root,1,{rows={p.rows[1]}}));root[1].attrib.useSecondWeaponSet="false"
    local now=72000
    local batch={version=1,scope=sc,listings={},rates={}}
    local providers={fixture_listing="listing",ggg_currency_exchange="exchange"}
    local function run() return analyse(p,inv,sc,batch,providers,now) end
    local out=run()
    check(out.priced==0 and out.partialTotal==nil and #out.groups==2)
    check(out.marketConfirmed==0 and out.recommendationEligible==0 and not out.completeTotal)
    local response={next_change_id=now,markets={{league="Fixture",market_pair={exchangeIds.chaos,exchangeIds.divine},
        volume_traded={[exchangeIds.chaos]=600,[exchangeIds.divine]=3}}}}
    local rate=M.exchangeRate(context,now-3600,response,"divine")
    check(rate.baseVolume==3 and rate.quoteVolume==600 and rate.observedAt==now)
    check(M.exchangeRate(context,now-3600,response,"mirror")==nil)
    check(not pcall(M.exchangeRate,context,now-7200,response,"divine"))
    batch.rates={rate}
    local function add(slot,id,i,amount,curr)
        batch.listings[#batch.listings+1]={source="fixture_listing",kind="direct_listing",slot=slot,itemId=id,
            listingId="list-"..id.."-"..i,sellerKey=string.format("%064x",i),observedAt=now-60,
            amount=amount,currency=curr,raw=raw,ranges=ranges,league=sc.league,realm=sc.realm,patch=sc.patch}
    end
    add("Ring 1",1,1,2,"divine");add("Ring 1",1,2,3,"divine");add("Ring 1",1,3,4,"divine")
    out=run();check(out.priced==1 and out.rows[1].mid==600 and out.rows[1].low==400 and out.rows[1].high==800)
    check(#out.investigation==0 and out.partialTotal.mid==600 and not out.completeTotal)
    add("Ring 2",2,1,10,"chaos");add("Ring 2",2,2,20,"chaos");add("Ring 2",2,3,30,"chaos")
    add("Belt",3,1,100,"chaos");add("Belt",3,2,110,"chaos");add("Belt",3,3,120,"chaos")
    out=run();check(out.completeTotal and out.partialTotal.mid==730 and #out.investigation==2)
    check(out.investigation[1].key=="Ring 1 + Ring 2" and out.investigation[1].mid==620)
    check(out.investigation[1].mechanicDisposition=="functional_repair_required")
    check(out.rows[1].classification=="functional_failure" and out.rows[1].needsNativeRetest)
    check(out.marketConfirmed==0 and out.recommendationEligible==0)
    local v=batch.listings[1]
    v.raw=raw.."\nCorrupted";out=run();check(out.rows[1].mismatch==1 and out.rows[1].status=="insufficient_sample");v.raw=raw
    v.observedAt=now-1801;check(run().rows[1].stale==1);v.observedAt=now-60
    rate.observedAt=now-14400;check(run().rows[1].noRate==3);rate.observedAt=now
    v.sellerKey=batch.listings[2].sellerKey;check(run().rows[1].sampleCount==2);v.sellerKey=string.format("%064x",1)
    local old=v.listingId;v.listingId=batch.listings[2].listingId;check(not pcall(run));v.listingId=old
    v.itemId=2;check(not pcall(run));v.itemId=1
    v.amount=0;check(not pcall(run));v.amount=2
    v.kind="manual_estimate";check(not pcall(run));v.kind="direct_listing"
    v.league="Wrong";check(not pcall(run));v.league=sc.league
    rate.realm="xbox";check(not pcall(run));rate.realm=sc.realm
    check(not pcall(analyse,p,inv,sc,batch,{},now))
    batch.scope={};check(not pcall(run));batch.scope=sc
    batch.rates={rate,rate};check(not pcall(run));batch.rates={rate}
    check(target.minimumDPS==100 and target.minimumEHP==200)
    -- End-to-end local contract through the real compensation planner and XML parser.
    local nativeRaw='<PathOfBuilding><Items activeItemSet="1"><Item id="1">'..raw..
        '<ModRange id="1" range="0.5"/></Item><ItemSet id="1"><Slot name="Ring 1" itemId="1"/></ItemSet></Items></PathOfBuilding>'
    local nativeTarget={mode="configured",uptime="unverified",sourceCommit=target.sourceCommit,
        inputSHA256=hash(nativeRaw),referenceInputSHA256=target.referenceInputSHA256,
        minimumDPS=100,minimumEHP=200,treeVersion="3_29",dependencyEvidence={reconciliation={edges={}}}}
    local nativeRun={target=nativeTarget,state="complete",baseline={stats={}},
        candidates={{slot="Ring 1",itemId=1,hash="fixture",functions={}}},
        results={{slot="Ring 1",itemId=1,status="performance_loss",recommendationEligible=0,preservation=7,
            dps=80,ehp=180,contextSame=true,skillSame=true,enemySame=true,skillCoverageChanged=false,failed={},unknown={}}}}
    local snapshot={raw=nativeRaw,meta={itemSet=1}}
    local native=M.plan(nativeRun,snapshot,context,nil,nil,now)
    check(native.rows[1].slot=="Ring 1" and native.rows[1].classification=="performance_deficit"
        and native.unpriced==1 and native.partialTotal==nil)
    check(native.scope.inputSHA256==hash(nativeRaw) and native.recommendationEligible==0)
    snapshot.meta.itemSet=2;check(not pcall(M.plan,nativeRun,snapshot,context,nil,nil,now));snapshot.meta.itemSet=1
    snapshot.raw=nativeRaw.." ";check(not pcall(M.plan,nativeRun,snapshot,context,nil,nil,now));snapshot.raw=nativeRaw
    nativeTarget.mode="sustained";check(not pcall(M.plan,nativeRun,snapshot,context,nil,nil,now));nativeTarget.mode="configured"
    local discovery=M.inspect(nativeRun,snapshot,now)
    check(discovery.scope==nil and not discovery.sourcePlan.scopeSelected and discovery.unpriced==1)
    local req=discovery.sourcePlan.requests[1]
    check(req.slot=="Ring 1" and req.itemId==1 and req.base=="Ring" and req.rarity=="RARE"
        and req.fingerprint==d.fingerprint and req.name==nil and req.functionalRank==1)
    check(req.networkEligible==false and discovery.sourcePlan.equipment.status=="permitted_provider_required"
        and discovery.sourcePlan.currency.authorizationRequired)
    check(native.sourcePlan.scopeSelected and native.sourcePlan.requests[1].fingerprint==req.fingerprint)
    local receipt={version=1,scope=native.scope,hour=now-3600,source="ggg_currency_exchange",
        status="observed",rates={rate}}
    local currencyPlan=M.currencyPlan(nativeRun,snapshot,context,receipt,now)
    check(currencyPlan.rateEvidence.divine.value==200 and currencyPlan.sourcePlan.currency.status=="observed")
    check(currencyPlan.priced==0 and currencyPlan.partialTotal==nil and currencyPlan.marketConfirmed==0
        and currencyPlan.recommendationEligible==0)
    receipt.hour=now-7200;check(not pcall(M.currencyPlan,nativeRun,snapshot,context,receipt,now));receipt.hour=now-3600
    receipt.listings={};check(not pcall(M.currencyPlan,nativeRun,snapshot,context,receipt,now));receipt.listings=nil
    receipt.status="end_of_stream";check(not pcall(M.currencyPlan,nativeRun,snapshot,context,receipt,now))
    receipt.rates={};check(M.currencyPlan(nativeRun,snapshot,context,receipt,now).sourcePlan.currency.status=="end_of_stream")
    receipt.scope={};check(not pcall(M.currencyPlan,nativeRun,snapshot,context,receipt,now));receipt.scope=native.scope
    receipt.hour=now-18000;check(not pcall(M.currencyPlan,nativeRun,snapshot,context,receipt,now))
    return n,n
end
return M
