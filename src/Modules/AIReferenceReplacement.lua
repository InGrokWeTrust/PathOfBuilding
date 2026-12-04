-- Experimental normal-base weapon controls, not offers or crafting advice.
-- All raw text is constructed from the committed native base catalogue.
local M={}
local function text(item)
    local raw
    for _,v in ipairs(item or {}) do
        if type(v)=="string" then if raw then return nil end;raw=v end
    end
    return raw
end
local function socketLayout(raw)
    local value,count=nil,0
    for line in raw:gmatch("[^\r\n]+") do
        local layout=line:match("^%s*Sockets: (.-)%s*$")
        if layout then count=count+1;value=layout end
    end
    if count~=1 or #value<1 or #value>11 then return nil end
    for i=1,#value do
        local c=value:sub(i,i)
        if i%2==1 then if not c:match("^[RGBW]$") then return nil end
        elseif c~="-" and c~=" " then return nil end
    end
    if #value%2~=1 then return nil end
    return value
end
local function nativeLayout(item)
    local out={}
    for i,s in ipairs(item.sockets or {}) do
        if i>1 then out[#out+1]=s.group==item.sockets[i-1].group and "-" or " " end
        out[#out+1]=s.color
    end
    return table.concat(out)
end
-- Restrict to a known ordinary weapon base, one exact socket layout and
-- unmodified native implicits. No unique, explicit or special mods copied.
function M.baseControl(item,bases,parseItem)
    local raw=text(item)
    if not raw or #raw>16384 then return nil end
    local lines={}
    for line in raw:gmatch("[^\r\n]+") do
        line=line:match("^%s*(.-)%s*$")
        if line~="" then lines[#lines+1]=line end
    end
    local rarity=lines[1] and lines[1]:match("^Rarity: (%a+)$")
    if rarity~="UNIQUE" and rarity~="RARE" and rarity~="NORMAL" then return nil end
    local name=lines[rarity=="NORMAL" and 2 or 3]
    local base=name and bases and bases[name]
    local layout=socketLayout(raw)
    if type(base)~="table" or not base.weapon or not layout
        or type(base.socketLimit)~="number" or (#layout+1)/2>base.socketLimit
        or not name or #name>120 or name:find("[%c<>]") then return nil end
    -- A normal item is generated even when the original is corrupted/mirrored;
    -- it is an independent diagnostic base, not a modification of that item.
    local mods={}
    if base.implicit then
        if type(base.implicit)~="string" or #base.implicit>2048 then return nil end
        for line in base.implicit:gmatch("[^\r\n]+") do mods[#mods+1]=line end
    end
    local generated="Rarity: NORMAL\n"..name.."\nQuality: 0\nSockets: "..layout.."\nImplicits: "..#mods
    if #mods>0 then generated=generated.."\n"..table.concat(mods,"\n") end
    local ok,parsed=pcall(parseItem,generated)
    if not ok or type(parsed)~="table" or parsed.base~=base or parsed.baseName~=name
        or parsed.rarity~="NORMAL" or not parsed.weaponData or nativeLayout(parsed)~=layout
        or #(parsed.explicitModLines or {})~=0 then return nil end
    return generated,name
end
function M.nativeControl(item)
    return M.baseControl(item,data and data.itemBases,function(raw)
        local parsed=new("Item"):Item(raw)
        if parsed.base then parsed:BuildModList() end
        return parsed
    end)
end
-- Historical notes are comparable only within their original denomination.
-- No price is inferred for a hypothetical item, no FX and no market ranking.
function M.costPriority(rows)
    local out={groups={},unpriced=0,known=0,marketConfirmed=0}
    for _,row in ipairs(rows) do
        if not row.replacementId then
            local c=row.cost
            if type(c)=="table" and c.status=="saved_note" and c.marketConfirmed==0
                and (c.currency=="chaos" or c.currency=="divine" or c.currency=="mirror")
                and type(c.amount)=="number" and c.amount>0 and c.amount<=1000000 then
                local g=out.groups[c.currency] or {}
                g[#g+1]={slot=row.slot,amount=c.amount,itemId=row.itemId}
                out.groups[c.currency]=g;out.known=out.known+1
            else out.unpriced=out.unpriced+1 end
        end
    end
    for _,g in pairs(out.groups) do table.sort(g,function(a,b)
        if a.amount~=b.amount then return a.amount>b.amount end
        return a.slot<b.slot
    end) end
    return out
end
function M.fixture()
    local n=0;local function check(v) assert(v,"replacement fixture "..(n+1));n=n+1 end
    local base={weapon={},socketLimit=3,implicit="25% increased Global Critical Strike Multiplier"}
    local bases={Rapier=base}
    local raw="Rarity: UNIQUE\nFixture\nRapier\nSockets: R-W B\nImplicits: 1\nDouble damage\nCorrupted"
    local function parsed(s)
        return {base=base,baseName="Rapier",rarity="NORMAL",weaponData={},explicitModLines={},
            sockets={{color="R",group=0},{color="W",group=0},{color="B",group=1}}}
    end
    local function control(s,p) return M.baseControl({s},bases,p or parsed) end
    local s,name=control(raw)
    check(name=="Rapier" and s=="Rarity: NORMAL\nRapier\nQuality: 0\nSockets: R-W B\nImplicits: 1\n25% increased Global Critical Strike Multiplier")
    check(not s:find("Double damage",1,true) and not s:find("Corrupted",1,true))
    check(control(raw:gsub("Rapier","Unknown"))==nil)
    check(control(raw:gsub("R%-W B","R-A B"))==nil)
    check(control(raw.."\nSockets: R-R-R")==nil)
    check(control(raw:gsub("R%-W B","R-W-B-R"))==nil)
    check(control(raw,function() local p=parsed();p.sockets[1].color="G";return p end)==nil)
    check(control(raw,function() local p=parsed();p.explicitModLines={1};return p end)==nil)
    check(control(raw,function() error("fixture") end)==nil)
    check(control(raw:gsub("UNIQUE","MAGIC"))==nil)
    local rows={{slot="Weapon 1",itemId=1,cost={status="saved_note",amount=3,currency="divine",marketConfirmed=0}},
        {slot="Ring 1",itemId=2,cost={status="saved_note",amount=5,currency="divine",marketConfirmed=0}},
        {slot="Ring 2",itemId=3,cost={status="saved_note",amount=100,currency="chaos",marketConfirmed=0}},
        {slot="Helmet",itemId=4,cost={status="unknown"}},
        {slot="Weapon 1",itemId=1,replacementId=9,cost={status="unknown"}}}
    local p=M.costPriority(rows)
    check(p.known==3 and p.unpriced==1 and p.marketConfirmed==0)
    check(p.groups.divine[1].slot=="Ring 1" and p.groups.divine[2].slot=="Weapon 1" and #p.groups.chaos==1)
    rows[4].cost={status="saved_note",amount=0,currency="chaos",marketConfirmed=0};check(M.costPriority(rows).unpriced==1)
    rows[4].cost={status="saved_note",amount=10,currency="divine",marketConfirmed=1};check(M.costPriority(rows).unpriced==1)
    return n,n
end
return M
