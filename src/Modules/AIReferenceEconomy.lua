-- Unverified local aggregate snapshot: discovery hints only.
-- Never contributes to exact listing prices, totals, target approval or savings.
local M={}
local categories={UniqueWeapon=true,UniqueArmour=true,UniqueAccessory=true}
local slots={["Weapon 1"]="UniqueWeapon",["Weapon 2"]="UniqueWeapon",
    Helmet="UniqueArmour",["Body Armour"]="UniqueArmour",Gloves="UniqueArmour",Boots="UniqueArmour",
    Amulet="UniqueAccessory",["Ring 1"]="UniqueAccessory",["Ring 2"]="UniqueAccessory",Belt="UniqueAccessory"}
local function finite(n) return type(n)=="number" and n==n and math.abs(n)<=1e12 end
local function int(n,a,b) return finite(n) and n%1==0 and n>=a and n<=b end
local function price(n) return finite(n) and n>0 end
local function text(s,n) return type(s)=="string" and #s>0 and #s<=n and s==s:match("^%s*(.-)%s*$") and not s:find("[%c%^<>]") end
local function fields(t,names)
    assert(type(t)=="table")
    local allowed={}
    for k in names:gmatch("%S+") do allowed[k]=true;assert(t[k]~=nil) end
    for k in pairs(t) do assert(allowed[k]) end
end
local function array(t,max)
    assert(type(t)=="table" and #t<=max)
    local n=0;for k in pairs(t) do assert(int(k,1,#t));n=n+1 end
    assert(n==#t)
end
function M.plan(view,data,now)
    local scope=assert(view.scope)
    assert(scope.realm=="pc") -- documented API exposes no realm parameter; never use for console
    fields(data,"version source leagueId league validatedAt realm patch items currency")
    assert(data.version==1 and data.source=="poe_ninja_economy" and text(data.leagueId,80)
        and data.league==scope.league and data.realm=="unverified" and data.patch=="unverified"
        and int(now,1,1e12) and int(data.validatedAt,1,now) and now-data.validatedAt<=1800)
    array(data.items,6000)
    local seen,byName={},{}
    for _,v in ipairs(data.items) do
        fields(v,"id category name base corruption links variant chaos count listingCount")
        assert(int(v.id,1,1e12) and categories[v.category] and text(v.name,160) and text(v.base,160)
            and int(v.corruption,-1,1) and int(v.links,0,6) and (v.variant=="" or text(v.variant,160))
            and price(v.chaos) and int(v.count,3,1e7) and int(v.listingCount,3,1e7))
        local key=v.category..":"..v.id;assert(not seen[key]);seen[key]=true
        local index=v.category.."\0"..v.name.."\0"..v.base
        byName[index]=byName[index] or {};table.insert(byName[index],v)
    end
    local out={source=data.source,validatedAt=data.validatedAt,realm="unverified",patch="unverified",
        provenance="local_snapshot_unverified",kind="aggregate_discovery_only",hints={},hinted=0,currency={},
        corruptionMatched=0,contextOnly=0,linkUnmatched=0,viewIdentity=view,
        marketConfirmed=0,recommendationEligible=0}
    assert(type(data.currency)=="table")
    for k,v in pairs(data.currency) do assert((k=="divine" or k=="mirror") and price(v));out.currency[k]=v end
    for _,row in ipairs(view.rows) do
        local d=row.descriptor
        if d.rarity=="UNIQUE" and slots[row.slot] and text(d.name,160) and text(d.base,160) and type(d.corrupted)=="boolean" then
            local matches=byName[slots[row.slot].."\0"..d.name.."\0"..d.base] or {}
            -- Rank evidence quality, not price. Explicitly opposite corruption
            -- is excluded, even as context. Unknown corruption is not equality.
            -- Five/six-link body armour gets a separately labelled link fallback.
            local tiers={}
            for _,v in ipairs(matches) do
                local same=v.corruption==(d.corrupted and 1 or 0)
                if same or v.corruption==-1 then
                    local linkOK=row.slot~="Body Armour" or not d.links or d.links<5 or v.links==d.links
                    local tier=(linkOK and 0 or 2)+(same and 1 or 2)
                    local t=tiers[tier] or {low=v.chaos,high=v.chaos,variants=0,
                        minCount=v.count,minListings=v.listingCount,labels={},linkBuckets={}}
                    tiers[tier]=t
                    t.low=math.min(t.low,v.chaos);t.high=math.max(t.high,v.chaos)
                    t.minCount=math.min(t.minCount,v.count);t.minListings=math.min(t.minListings,v.listingCount)
                    t.variants=t.variants+1
                    t.labels[v.variant=="" and "(unspecified)" or v.variant]=true
                    t.linkBuckets[v.links]=true
                end
            end
            for tier=1,4 do
                local t=tiers[tier]
                if t then
                    local labels,links={},{}
                    for label in pairs(t.labels) do labels[#labels+1]=label end
                    for link in pairs(t.linkBuckets) do links[#links+1]=link end
                    table.sort(labels);table.sort(links)
                    -- Never assert known variant equality or infer a missing six-link price.
                    t.variantLabels=labels;t.linkBuckets=links;t.labels=nil
                    t.corruptionMatched=tier==1 or tier==3
                    t.linksMatched=tier<=2
                    t.kind=tier==1 and "aggregate_not_exact" or tier==2 and "corruption_unverified"
                        or tier==3 and "links_unmatched" or "corruption_and_links_unverified"
                    t.contextOnly=tier~=1
                    t.classification=row.classification;t.functionalRank=row.functionalRank
                    t.recommendationEligible=0
                    for _,currency in ipairs({"divine","mirror"}) do
                        local rate=out.currency[currency]
                        if rate and price(t.low/rate) and price(t.high/rate) then
                            t[currency.."Low"]=t.low/rate;t[currency.."High"]=t.high/rate
                        end
                    end
                    out.hints[row.slot]=t;out.hinted=out.hinted+1
                    if t.contextOnly then out.contextOnly=out.contextOnly+1 else out.corruptionMatched=out.corruptionMatched+1 end
                    if not t.linksMatched then out.linkUnmatched=out.linkUnmatched+1 end
                    break
                end
            end
        end
    end
    return out
end
-- Separate evidence lanes. Only complete exact-listing components carry
-- an acquisition band. Partial evidence and aggregate context never imply
-- group cost, a lower bound, savings, or suitability for replacement.
local laneNames={"exact_group","partial_exact","aggregate_context","unpriced"}
local lanePrefixes={"E","P","C","U"}
local dispositions={functional_repair_required=true,evidence_review_required=true,
    performance_compensation_required=true,native_retest_required=true}
function M.prioritise(view,hints,now)
    assert(type(view)=="table" and type(view.rows)=="table" and type(view.groups)=="table"
        and int(now,1,1e12) and view.marketConfirmed==0 and view.recommendationEligible==0)
    array(view.rows,13);array(view.groups,13)
    if hints and (hints.viewIdentity~=view or not int(hints.validatedAt,1,now)
        or now-hints.validatedAt>1800 or hints.kind~="aggregate_discovery_only") then hints=nil end
    local out={groups={},bySlot={},lanes={0,0,0,0},needsNativeRetest=true,
        recommendationEligible=0,marketConfirmed=0,unpricedGroups=0,exactGroups=0}
    local inventory,seen={},{}
    for _,r in ipairs(view.rows) do
        assert(text(r.slot,40) and not inventory[r.slot] and int(r.functionalRank,1,13))
        inventory[r.slot]=r
    end
    for _,g in ipairs(view.groups) do
        array(g.rows,13);array(g.slots,13)
        assert(#g.rows>0 and #g.rows==#g.slots and dispositions[g.mechanicDisposition])
        local x={key=g.key,slots={},rows={},roles={},mechanicDisposition=g.mechanicDisposition,
            exactCount=0,contextCount=0,missingCount=0,functionalRank=14,
            needsNativeRetest=true,recommendationEligible=0}
        local members,roles={},{}
        for _,r in ipairs(g.rows) do
            assert(inventory[r.slot]==r and not seen[r.slot])
            seen[r.slot]=true;members[r.slot]=true
            x.slots[#x.slots+1]=r.slot;x.rows[#x.rows+1]=r
            x.functionalRank=math.min(x.functionalRank,r.functionalRank)
            for _,req in ipairs(r.requirements or {}) do
                assert(text(req.role,64));roles[req.role]=true
            end
            if r.low~=nil then
                assert(r.status=="listing_estimate" and r.confidence=="bounded_exact_comparables"
                    and int(r.sampleCount,3,10) and price(r.low) and price(r.mid)
                    and price(r.high) and r.low<=r.mid and r.mid<=r.high)
                x.exactCount=x.exactCount+1
                x.exactPeak=math.max(x.exactPeak or 0,r.low)
            else
                local hint=hints and hints.hints[r.slot]
                if hint then
                    assert(price(hint.low) and price(hint.high) and hint.low<=hint.high)
                    x.contextCount=x.contextCount+1
                    if not x.contextPeak or hint.high>x.contextPeak
                        or (hint.high==x.contextPeak and r.slot<x.contextSlot) then
                        x.contextPeak=hint.high;x.contextSlot=r.slot
                    end
                else x.missingCount=x.missingCount+1 end
            end
        end
        for _,slot in ipairs(g.slots) do assert(members[slot]);members[slot]=nil end
        assert(next(members)==nil)
        table.sort(x.slots)
        assert(x.key==table.concat(x.slots," + "))
        table.sort(x.rows,function(a,b)return a.functionalRank<b.functionalRank end)
        for role in pairs(roles) do x.roles[#x.roles+1]=role end
        table.sort(x.roles)
        -- Verify dependency partners stay in the same investigation.
        local memberSet={};for _,slot in ipairs(x.slots) do memberSet[slot]=true end
        for _,r in ipairs(x.rows) do
            for partner in pairs(r.partners or {}) do
                assert(memberSet[partner] and inventory[partner].partners[r.slot])
            end
        end
        if x.exactCount==#x.rows then
            assert(g.complete and g.priced==#x.rows and price(g.low) and price(g.mid)
                and price(g.high) and g.low<=g.mid and g.mid<=g.high)
            local low,mid,high=0,0,0
            for _,r in ipairs(x.rows) do low=low+r.low;mid=mid+r.mid;high=high+r.high end
            local function near(a,b)return math.abs(a-b)<=math.max(1e-8,math.abs(a)*1e-12) end
            assert(near(low,g.low) and near(mid,g.mid) and near(high,g.high))
            x.acquisition={low=low,mid=mid,high=high,currency="chaos"}
            x.lane=1;x.sortValue=low;out.exactGroups=out.exactGroups+1
        elseif x.exactCount>0 then
            x.lane=2;x.sortValue=x.exactPeak
        elseif x.contextCount>0 then
            x.lane=3;x.sortValue=x.contextPeak
        else
            x.lane=4;x.sortValue=0;out.unpricedGroups=out.unpricedGroups+1
        end
        x.evidence=laneNames[x.lane]
        out.groups[#out.groups+1]=x
    end
    for slot in pairs(inventory) do assert(seen[slot]) end
    -- Evidence lanes deliberately do not compare unlike price evidence.
    -- Within context lane use largest individual observed high, never a sum.
    -- Functional priority remains independent, including fully unpriced groups.
    table.sort(out.groups,function(a,b)
        if a.lane~=b.lane then return a.lane<b.lane end
        if a.sortValue~=b.sortValue then return a.sortValue>b.sortValue end
        if a.functionalRank~=b.functionalRank then return a.functionalRank<b.functionalRank end
        return a.key<b.key
    end)
    for _,g in ipairs(out.groups) do
        out.lanes[g.lane]=out.lanes[g.lane]+1
        g.label=lanePrefixes[g.lane]..out.lanes[g.lane]
        for _,r in ipairs(g.rows) do out.bySlot[r.slot]=g end
    end
    return out
end
function M.read()
    local root,dir,commit=os.getenv("LOCALAPPDATA"),os.getenv("POB_AI_REFERENCE_DIR"),os.getenv("POB_AI_REFERENCE_COMMIT")
    if not root or not dir or type(commit)~="string" or #commit~=40 or commit:find("[^0-9a-f]") then return nil end
    root=root:gsub("\\","/"):gsub("/+$","").."/PoBTradeBridge/"
    dir=dir:gsub("\\","/")
    if dir:sub(1,#root):lower()~=root:lower() or not dir:sub(#root+1):match("^reference%-session%-[%w_%-]+$") then return nil end
    local f=io.open(root.."public-economy-v1.json","rb")
    if not f then return nil end
    local ok,raw=pcall(f.read,f,2*1024*1024+1);f:close()
    if not ok or type(raw)~="string" or #raw>2*1024*1024 then return nil end
    local decoded,v,pos,err=pcall(require("dkjson").decode,raw)
    if not decoded or err or (pos and raw:sub(pos):find("%S")) then return nil end
    return v
end
function M.fixture()
    local n=0;local function check(v) assert(v,"aggregate fixture "..(n+1));n=n+1 end
    local view={scope={league="Fixture",realm="pc"},priced=0,marketConfirmed=0,rows={
        {slot="Body Armour",classification="review_required",functionalRank=1,descriptor={rarity="UNIQUE",name="Test",base="Plate",corrupted=false,links=6}},
        {slot="Ring 1",classification="functional_failure",descriptor={rarity="RARE",base="Ring"}},
        {slot="Ring 2",classification="functional_failure",descriptor={rarity="UNIQUE",name="Mirror Ring",base="Ring",corrupted=false}}}}
    local now=72000
    local data={version=1,source="poe_ninja_economy",leagueId="fixture",league="Fixture",validatedAt=now-30,
        realm="unverified",patch="unverified",currency={divine=200},items={}}
    local function item(id,cat,name,base,corrupt,links,chaos)
        return {id=id,category=cat,name=name,base=base,corruption=corrupt,links=links,variant="",chaos=chaos,count=5,listingCount=6}
    end
    local function plan() return M.plan(view,data,now) end
    check(plan().hinted==0)
    data.items={item(1,"UniqueArmour","Test","Plate",0,6,100),item(2,"UniqueArmour","Test","Plate",0,6,200),
        item(3,"UniqueArmour","Test","Plate",1,6,900),item(4,"UniqueArmour","Test","Plate",0,5,20),
        item(5,"UniqueArmour","Test","Plate",-1,6,10),item(6,"UniqueAccessory","Mirror Ring","Ring",0,0,300)}
    local p=plan()
    check(p.hinted==2 and p.hints["Body Armour"].low==100 and p.hints["Body Armour"].high==200)
    check(p.hints["Body Armour"].variants==2 and p.hints["Body Armour"].minListings==6)
    check(p.hints["Ring 1"]==nil and p.hints["Ring 2"].low==300)
    check(p.currency.divine==200 and p.currency.mirror==nil)
    check(view.priced==0 and view.marketConfirmed==0 and p.recommendationEligible==0 and p.marketConfirmed==0)
    data.league="Other";check(not pcall(plan));data.league="Fixture"
    view.scope.realm="xbox";check(not pcall(plan));view.scope.realm="pc"
    data.patch="3.30.0";check(not pcall(plan));data.patch="unverified"
    data.validatedAt=now-1801;check(not pcall(plan));data.validatedAt=now-30
    data.items[1].count=2;check(not pcall(plan));data.items[1].count=5
    data.items[2].id=1;check(not pcall(plan));data.items[2].id=2
    data.currency.exalted=1;check(not pcall(plan));data.currency.exalted=nil
    data.items[1].name="Test^1";check(not pcall(plan));data.items[1].name="Test"
    check(plan().provenance=="local_snapshot_unverified" and plan().kind=="aggregate_discovery_only")
    -- Real source shape: absent corruption; base/variant evidence is contextual.
    data.items={item(11,"UniqueArmour","Test","Plate",-1,6,100),
        item(12,"UniqueArmour","Test","Plate",-1,6,200),
        item(13,"UniqueArmour","Test","Plate",1,6,999)}
    data.items[1].variant="A";data.items[2].variant="B"
    p=plan()
    local h=p.hints["Body Armour"]
    check(p.hinted==1 and p.contextOnly==1 and p.corruptionMatched==0 and p.linkUnmatched==0)
    check(h.kind=="corruption_unverified" and not h.corruptionMatched and h.linksMatched)
    check(h.low==100 and h.high==200 and h.variants==2 and h.variantLabels[1]=="A" and h.variantLabels[2]=="B")
    check(h.divineLow==0.5 and h.divineHigh==1 and h.mirrorLow==nil)
    data.items[1].links=5;data.items[2].links=0
    h=plan().hints["Body Armour"]
    check(h.kind=="corruption_and_links_unverified" and h.contextOnly and not h.linksMatched)
    check(h.linkBuckets[1]==0 and h.linkBuckets[2]==5 and plan().linkUnmatched==1)
    data.items[1].corruption=0
    h=plan().hints["Body Armour"]
    check(h.kind=="links_unmatched" and h.low==100 and h.high==100 and h.variants==1)
    data.items[2].links=6
    h=plan().hints["Body Armour"]
    check(h.kind=="corruption_unverified" and h.low==200) -- same link beats known corruption/different links
    data.items[1].links=6
    h=plan().hints["Body Armour"]
    check(h.kind=="aggregate_not_exact" and h.low==100 and h.variants==1)
    data.items={item(14,"UniqueArmour","Test","Plate",1,6,500)}
    check(plan().hints["Body Armour"]==nil) -- opposite corruption never accepted
    data.items={item(15,"UniqueArmour","Test","Other Plate",-1,6,500)}
    check(plan().hinted==0) -- exact base retained
    data.items={item(16,"UniqueAccessory","Mirror Ring","Ring",-1,0,300)}
    p=plan()
    check(p.hints["Ring 2"].contextOnly and p.hints["Ring 1"]==nil and p.marketConfirmed==0 and p.recommendationEligible==0 and view.priced==0)
    data.currency.divine=1e-300
    check(plan().hints["Ring 2"].divineHigh==nil)
    return n,n
end
function M.priorityFixture()
    local n=0;local function check(v) assert(v,"economic priority fixture "..(n+1));n=n+1 end
    local function row(slot,rank,partners,role)
        return {slot=slot,functionalRank=rank,partners=partners,requirements={{role=role}},status="unknown"}
    end
    local a=row("Ring 1",1,{["Ring 2"]=true},"attributes")
    local b=row("Ring 2",2,{["Ring 1"]=true},"reflection")
    local c=row("Boots",3,{},"damage")
    local d=row("Weapon 2",4,{},"activation")
    local e=row("Helmet",5,{},"resource_stress")
    local f=row("Belt",6,{},"defence")
    local function group(rs,disposition)
        local slots={};for _,r in ipairs(rs) do slots[#slots+1]=r.slot end;table.sort(slots)
        return {key=table.concat(slots," + "),slots=slots,rows=rs,mechanicDisposition=disposition,priced=0,complete=false}
    end
    local pair=group({a,b},"functional_repair_required")
    local boots=group({c},"evidence_review_required")
    local weapon=group({d},"functional_repair_required")
    local helmet=group({e},"functional_repair_required")
    local belt=group({f},"performance_compensation_required")
    local v={rows={a,b,c,d,e,f},groups={pair,boots,weapon,helmet,belt},marketConfirmed=0,recommendationEligible=0}
    local now=72000
    local hints={viewIdentity=v,kind="aggregate_discovery_only",validatedAt=now-5,hints={
        ["Ring 2"]={low=20,high=50},Boots={low=100,high=200},["Weapon 2"]={low=60,high=80},Helmet={low=1,high=2}}}
    local function plan()return M.prioritise(v,hints,now) end
    local p=plan()
    check(p.lanes[3]==4 and p.lanes[4]==1 and p.exactGroups==0)
    check(p.groups[1].key=="Boots" and p.groups[1].label=="C1" and p.groups[2].key=="Weapon 2")
    local r=p.bySlot["Ring 1"]
    check(r==p.bySlot["Ring 2"] and r.label=="C3" and r.missingCount==1 and r.contextCount==1)
    check(r.contextPeak==50 and r.contextSlot=="Ring 2" and r.acquisition==nil)
    check(r.mechanicDisposition=="functional_repair_required" and r.functionalRank==1 and r.roles[1]=="attributes" and r.roles[2]=="reflection")
    check(p.groups[5].label=="U1" and p.groups[5].key=="Belt")
    check(p.marketConfirmed==0 and p.recommendationEligible==0 and r.needsNativeRetest)
    hints.hints["Ring 1"]={low=40,high=100}
    r=plan().bySlot["Ring 1"]
    check(r.contextPeak==100 and r.contextCount==2 and r.acquisition==nil and r.contextSlot=="Ring 1")
    local function exact(r,lo,mid,hi)
        r.status="listing_estimate";r.confidence="bounded_exact_comparables";r.sampleCount=3
        r.low=lo;r.mid=mid;r.high=hi
    end
    exact(b,11,12,13)
    p=plan();check(p.groups[1].label=="P1" and p.groups[1].exactPeak==11 and p.groups[1].acquisition==nil)
    exact(a,20,30,40)
    pair.complete=true;pair.priced=2;pair.low=31;pair.mid=42;pair.high=53
    p=plan();check(p.groups[1].label=="E1" and p.groups[1].acquisition.mid==42 and p.groups[1].contextCount==0)
    check(p.exactGroups==1 and p.groups[2].label=="C1" and p.groups[2].key=="Boots")
    pair.low=30;check(not pcall(plan));pair.low=31
    a.sampleCount=2;check(not pcall(plan));a.sampleCount=3
    b.partners["Ring 1"]=nil;check(not pcall(plan));b.partners["Ring 1"]=true
    hints.validatedAt=now-1801;p=plan()
    check(p.lanes[3]==0 and p.lanes[4]==4 and p.exactGroups==1 and p.bySlot.Boots.contextPeak==nil)
    hints.validatedAt=now-5;hints.viewIdentity={};check(plan().lanes[3]==0);hints.viewIdentity=v
    v.groups[#v.groups+1]=helmet;check(not pcall(plan));v.groups[#v.groups]=nil
    v.groups[5]=nil;check(not pcall(plan));v.groups[5]=belt
    check(v.marketConfirmed==0 and v.recommendationEligible==0 and v.rows[1]==a and v.groups[1]==pair)
    return n,n
end
return M
