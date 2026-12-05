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
        marketConfirmed=0,recommendationEligible=0}
    assert(type(data.currency)=="table")
    for k,v in pairs(data.currency) do assert((k=="divine" or k=="mirror") and price(v));out.currency[k]=v end
    for _,row in ipairs(view.rows) do
        local d=row.descriptor
        if d.rarity=="UNIQUE" and slots[row.slot] and text(d.name,160) and text(d.base,160) and type(d.corrupted)=="boolean" then
            local matches=byName[slots[row.slot].."\0"..d.name.."\0"..d.base] or {}
            local lo,hi,n,minCount,minListings=nil,nil,0,nil,nil
            for _,v in ipairs(matches) do
                -- Explicit same corruption state only. For valuable five/six-link
                -- armour, require the known link count too. Rolls, special mods
                -- and white sockets are still unmatched; this is not a comparable.
                if v.corruption==(d.corrupted and 1 or 0) and
                    (row.slot~="Body Armour" or not d.links or d.links<5 or v.links==d.links) then
                    lo=lo and math.min(lo,v.chaos) or v.chaos
                    hi=hi and math.max(hi,v.chaos) or v.chaos
                    minCount=minCount and math.min(minCount,v.count) or v.count
                    minListings=minListings and math.min(minListings,v.listingCount) or v.listingCount
                    n=n+1
                end
            end
            if n>0 then
                out.hints[row.slot]={low=lo,high=hi,variants=n,minCount=minCount,minListings=minListings,
                    classification=row.classification,functionalRank=row.functionalRank,
                    kind="aggregate_not_exact",recommendationEligible=0}
                out.hinted=out.hinted+1
            end
        end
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
    return n,n
end
return M
