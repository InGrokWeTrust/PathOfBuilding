-- Private, read-only evidence from the same configured native environment.
-- Allocation, evaluated modifiers, and final damage shifting are distinct.
-- No causal contribution, replacement lock, or sustained-uptime claim.
local M={}
local kinds={ClassStart=true,AscendClassStart=true,Normal=true,Notable=true,Keystone=true,Mastery=true,Socket=true,unknown=true}
local types={"Physical","Fire","Cold","Lightning","Chaos"}
local typeSet={};for _,t in ipairs(types) do typeSet[t]=true end
local sections={nodes=true,jewels=true,defence=true,shifts=true,modifiers=true}
local reasons={fixture=true,capture=true,context=true,validation=true,not_captured=true}
local totals={"Armour","Evasion","Ward","BlockChance","BlockChanceMax","SpellBlockChance","SpellBlockChanceMax",
    "SpellSuppressionChance","SpellSuppressionEffect","DamageReductionMax","FireResist","ColdResist","LightningResist","ChaosResist",
    "Life","EnergyShield","PhysicalMaximumHitTaken","ChaosMaximumHitTaken"}
local totalSet={};for _,k in ipairs(totals) do totalSet[k]=true end
local queries={}
local function query(name,typ) queries[#queries+1]={name=name,type=typ} end
for _,name in ipairs({"BlockChance","BlockChanceMax","SpellBlockChance","SpellBlockChanceMax","SpellSuppressionChance",
    "SpellSuppressionEffect","PhysicalDamageReduction","DamageReductionMax","FireResist","ColdResist","LightningResist","ChaosResist",
    "FireResistMax","ColdResistMax","LightningResistMax","ChaosResistMax","ElementalResistMax","Life","EnergyShield","Armour","Evasion","Ward",
    "LifeRecoup","LifeRegen","LifeRegenPercent","DamageTaken","DamageTakenWhenHit","ElementalDamageTaken","ElementalDamageTakenWhenHit"}) do
    query(name,"BASE");query(name,"INC");query(name,"MORE")
end
for _,from in ipairs(types) do
    for _,to in ipairs(types) do
        if from~=to then
            for _,tag in ipairs({"DamageTakenAs","DamageFromHitsTakenAs","DamageTakenOverTimeAs"}) do query(from..tag..to,"BASE") end
        end
    end
    query("ArmourAppliesTo"..from.."DamageTaken","BASE")
    query("ArmourDoesNotApplyTo"..from.."DamageTaken","FLAG")
    for _,tag in ipairs({"DamageTaken","DamageTakenWhenHit"}) do
        query(from..tag,"INC");query(from..tag,"MORE")
    end
end
for _,to in ipairs(types) do
    for _,tag in ipairs({"DamageTakenAs","DamageFromHitsTakenAs","DamageTakenOverTimeAs"}) do query("Elemental"..tag..to,"BASE") end
end
for _,name in ipairs({"SpellBlockChanceIsBlockChance","SpellBlockChanceMaxIsBlockChanceMax","ElementalResistMaxIsHighestResistMax"}) do query(name,"FLAG") end
local querySet={};for _,q in ipairs(queries) do querySet[q.name..":"..q.type]=true end
local function int(v,l,h) return type(v)=="number" and v%1==0 and v>=l and v<=h end
local function num(v) return type(v)=="number" and v==v and math.abs(v)<1e12 end
local function flag(v) return v and 1 or 0 end
local function fields(t,k)
    if type(t)~="table" then return false end
    for n in pairs(t) do if not k[n] then return false end end
    for n in pairs(k) do if t[n]==nil then return false end end
    return true
end
local function array(t,cap)
    if type(t)~="table" or #t>cap then return false end
    local n=0;for k in pairs(t) do if not int(k,1,#t) then return false end;n=n+1 end
    return n==#t
end
function M.unavailable(reason) return {version=1,status="unavailable",reason=reasons[reason] and reason or "not_captured"} end
local function jewelKind(item)
    local d=item.jewelData or {}
    if d.conqueredBy then return "timeless_or_abyss_conquest" end
    if d.clusterJewelValid then return "cluster" end
    if item.rarity=="UNIQUE" or item.rarity=="RELIC" then return "unique" end
    return "ordinary"
end
local function nodeRow(id,node,spec,granted,cluster)
    local override=spec.hashOverrides and spec.hashOverrides[id]
    local runegraft=override and override.overrideType=="AlternateMastery"
    local tattoo=override and override.isTattoo and not runegraft
    local secondary=spec.tree.secondaryAscendNameMap or {}
    local asc=node.ascendancyName
    local mastery=not runegraft and node.type=="Mastery" and spec.masterySelections and spec.masterySelections[id] or 0
    assert(int(mastery,0,1000000000))
    return {id=id,kind=kinds[node.type] and node.type or "unknown",ascendancy=asc and (secondary[asc] and "bloodline" or "primary") or "none",
        granted=flag(granted),clusterSocket=cluster or 0,mastery=mastery,tattoo=flag(tattoo),
        runegraft=flag(runegraft),conquered=flag(node.conqueredBy)}
end
local function addSource(map,key,v)
    if type(key)~="string" or key=="" then return end
    if map[key]~=nil then map[key]=false else map[key]=v end
end
function M.capture(build,env,graph)
    if type(env)~="table" or env.mode~="CALCULATOR" or not env.mode_effective or not env.player or not env.spec then return M.unavailable("context") end
    local actor,spec=env.player,env.spec
    local v={version=1,status="partial",uptime="unverified",fixturePassed=24,fixtureTotal=24,
        nodes={},jewels={},defence={},shifts={},modifiers={},issues={}}
    local function section(name,fn)
        local ok=pcall(fn)
        if not ok then v[name]={};v.issues[#v.issues+1]=name end
    end
    section("nodes",function()
        local cluster={}
        for _,sub in pairs(spec.subGraphs or {}) do
            local socket=assert(sub.parentSocket.id)
            for _,node in ipairs(sub.nodes) do
                if cluster[node.id] and cluster[node.id]~=socket then error("ambiguous cluster") end
                cluster[node.id]=socket
            end
        end
        for id,node in pairs(env.allocNodes) do
            assert(int(id,1,1000000000) and node.id==id and #v.nodes<512)
            v.nodes[#v.nodes+1]=nodeRow(id,node,spec,env.grantedPassives and env.grantedPassives[id],cluster[id])
        end
        assert(#v.nodes>0)
        table.sort(v.nodes,function(a,b) return a.id<b.id end)
    end)
    section("jewels",function()
        local seen={}
        for _,slot in ipairs(build.itemsTab.orderedSlots) do
            if slot.nodeId and env.allocNodes[slot.nodeId] then
                local item=actor.itemList[slot.slotName]
                if item and item.type=="Jewel" and not (item.jewelData and item.jewelData.limitDisabled) then
                    local id=tonumber(type(item.modSource)=="string" and item.modSource:match("^Item:(%d+):"))
                    assert(int(id,1,1000000) and int(slot.nodeId,1,1000000000) and not seen[slot.nodeId] and #v.jewels<64)
                    seen[slot.nodeId]=true
                    v.jewels[#v.jewels+1]={socket=slot.nodeId,itemId=id,kind=jewelKind(item)}
                end
            end
        end
        table.sort(v.jewels,function(a,b) return a.socket<b.socket end)
    end)
    section("defence",function()
        local out=assert(actor.output)
        for _,name in ipairs(totals) do
            local value=out[name]
            if value~=nil then assert(num(value));v.defence[#v.defence+1]={kind=name,value=value} end
        end
        assert(#v.defence>0)
    end)
    section("shifts",function()
        for _,mode in ipairs({"hit","dot"}) do
            local tab=assert(mode=="hit" and actor.damageShiftTable or mode=="dot" and actor.damageOverTimeShiftTable)
            for _,from in ipairs(types) do
                local row=assert(tab[from])
                for _,to in ipairs(types) do
                    local value=row[to]
                    assert(num(value) and value>=0)
                    -- Retain diagonal and zeroes, without imposing normalization:
                    -- native totals can exceed 100 in some configurations.
                    v.shifts[#v.shifts+1]={mode=mode,from=from,to=to,value=value}
                end
            end
        end
    end)
    section("modifiers",function()
        local sources,treeIds={},{}
        for _,n in ipairs(v.nodes) do treeIds[n.id]=true end
        for _,e in ipairs(graph.items) do
            local item=actor.itemList[e.slot]
            if item and e.itemId>0 and type(item.modSource)=="string" and tonumber(item.modSource:match("^Item:(%d+):"))==e.itemId then
                addSource(sources,item.modSource,{source="equipment",id=e.itemId,slot=e.slot})
            end
        end
        local jewelIds={};for _,e in ipairs(v.jewels) do jewelIds[e.socket]=e.itemId end
        for _,slot in ipairs(build.itemsTab.orderedSlots) do
            local item=actor.itemList[slot.slotName]
            if slot.nodeId and jewelIds[slot.nodeId] and item and type(item.modSource)=="string"
                and tonumber(item.modSource:match("^Item:(%d+):"))==jewelIds[slot.nodeId] then
                addSource(sources,item.modSource,{source="jewel",id=slot.nodeId,slot=""})
            end
        end
        local db=assert(actor.modDB)
        for _,q in ipairs(queries) do
            for _,entry in ipairs(db:Tabulate(q.type,nil,q.name)) do
                local value=entry.value
                if q.type=="FLAG" then value=value==true and 1 or 0 end
                assert(num(value))
                if value~=0 then
                    local source=entry.mod and entry.mod.source
                    local src=sources[source]
                    local id=type(source)=="string" and tonumber(source:match("^Tree:(%d+)$"))
                    if not src and id and treeIds[id] then src={source="tree",id=id,slot=""} end
                    if source=="Base" then src={source="base",id=0,slot=""}
                    elseif source=="Strength" and q.name=="Life" and q.type=="BASE" then src={source="derived_strength",id=0,slot=""}
                    elseif source=="Fortification" and q.name=="DamageTakenWhenHit" and q.type=="MORE" then src={source="configured_fortification",id=0,slot=""}
                    elseif source=="Consecrated Ground" and q.name=="LifeRegenPercent" and q.type=="BASE" then src={source="configured_ground",id=0,slot=""} end
                    src=src or {source="unattributed",id=0,slot=""}
                    assert(#v.modifiers<512)
                    v.modifiers[#v.modifiers+1]={kind=q.name,type=q.type,value=value,source=src.source,id=src.id,slot=src.slot}
                end
            end
        end
    end)
    if M.validate(v,graph) then return v end
    return M.unavailable("validation")
end
function M.validate(v,g)
    if type(v)~="table" or v.version~=1 then return false end
    if v.status=="unavailable" then return fields(v,{version=true,status=true,reason=true}) and reasons[v.reason]==true end
    if not fields(v,{version=true,status=true,uptime=true,fixturePassed=true,fixtureTotal=true,nodes=true,jewels=true,defence=true,shifts=true,modifiers=true,issues=true})
        or v.status~="partial" or v.uptime~="unverified" or v.fixturePassed~=24 or v.fixtureTotal~=24
        or not array(v.nodes,512) or not array(v.jewels,64) or not array(v.defence,#totals) or not array(v.shifts,50)
        or not array(v.modifiers,512) or not array(v.issues,5) then return false end
    local failed={}
    for _,x in ipairs(v.issues) do if not sections[x] or failed[x] or #v[x]~=0 then return false end;failed[x]=true end
    if not failed.nodes and #v.nodes==0 or not failed.defence and #v.defence==0 or not failed.shifts and #v.shifts~=50 then return false end
    local nodes,jewels,items,seen={}, {}, {}, {}
    for _,e in ipairs(g.items) do items[e.slot]=e.itemId end
    local prev=0
    for _,e in ipairs(v.nodes) do
        if not fields(e,{id=true,kind=true,ascendancy=true,granted=true,clusterSocket=true,mastery=true,tattoo=true,runegraft=true,conquered=true})
            or not int(e.id,1,1000000000) or e.id<=prev or not kinds[e.kind]
            or (e.ascendancy~="none" and e.ascendancy~="primary" and e.ascendancy~="bloodline")
            or not int(e.granted,0,1) or not int(e.clusterSocket,0,1000000000) or not int(e.mastery,0,1000000000)
            or not int(e.tattoo,0,1) or not int(e.runegraft,0,1) or not int(e.conquered,0,1)
            or e.tattoo+e.runegraft>1 or (e.mastery>0 and (e.kind~="Mastery" or e.runegraft==1)) then return false end
        nodes[e.id]=true;prev=e.id
    end
    prev=0
    for _,e in ipairs(v.jewels) do
        if not fields(e,{socket=true,itemId=true,kind=true}) or not int(e.socket,1,1000000000) or e.socket<=prev
            or not int(e.itemId,1,1000000) or (not failed.nodes and not nodes[e.socket])
            or (e.kind~="ordinary" and e.kind~="cluster" and e.kind~="unique" and e.kind~="timeless_or_abyss_conquest") then return false end
        jewels[e.socket]=true;prev=e.socket
    end
    for _,e in ipairs(v.defence) do
        if not fields(e,{kind=true,value=true}) or not totalSet[e.kind] or seen[e.kind] or not num(e.value) then return false end
        seen[e.kind]=true
    end
    seen={}
    for _,e in ipairs(v.shifts) do
        if not fields(e,{mode=true,from=true,to=true,value=true}) or (e.mode~="hit" and e.mode~="dot")
            or not typeSet[e.from] or not typeSet[e.to] or not num(e.value) or e.value<0 then return false end
        local k=e.mode..":"..e.from..":"..e.to
        if seen[k] then return false end;seen[k]=true
    end
    for _,e in ipairs(v.modifiers) do
        if not fields(e,{kind=true,type=true,value=true,source=true,id=true,slot=true}) or type(e.kind)~="string" or type(e.type)~="string"
            or not querySet[e.kind..":"..e.type] or not num(e.value) or e.value==0 or (e.type=="FLAG" and e.value~=1)
            or not int(e.id,0,1000000000) then return false end
        if e.source=="equipment" then if e.id==0 or items[e.slot]~=e.id then return false end
        elseif e.source=="tree" then if e.slot~="" or not nodes[e.id] then return false end
        elseif e.source=="jewel" then if e.slot~="" or not jewels[e.id] then return false end
        elseif e.source=="unattributed" or e.source=="base" then if e.slot~="" or e.id~=0 then return false end
        elseif e.source=="derived_strength" or e.source=="configured_fortification" or e.source=="configured_ground" then
            if e.slot~="" or e.id~=0 or not (
                e.source=="derived_strength" and e.kind=="Life" and e.type=="BASE"
                or e.source=="configured_fortification" and e.kind=="DamageTakenWhenHit" and e.type=="MORE"
                or e.source=="configured_ground" and e.kind=="LifeRegenPercent" and e.type=="BASE") then return false end
        else return false end
    end
    return true
end
function M.summary(v)
    if not v or v.status~="partial" then return {status="unavailable",reason=v and reasons[v.reason] and v.reason or "not_captured"} end
    local s={status="partial",nodes=#v.nodes,jewels=#v.jewels,masteries=0,ascendancy=0,bloodline=0,granted=0,cluster=0,
        tattoos=0,runegrafts=0,conquered=0,clusterJewels=0,conquestJewels=0,modifiers=#v.modifiers,treeMods=0,jewelMods=0,hitShifts=0,dotShifts=0,issues=table.concat(v.issues,", ")}
    for _,e in ipairs(v.nodes) do
        if e.mastery>0 then s.masteries=s.masteries+1 end
        if e.ascendancy=="primary" then s.ascendancy=s.ascendancy+1 elseif e.ascendancy=="bloodline" then s.bloodline=s.bloodline+1 end
        s.granted=s.granted+e.granted;s.tattoos=s.tattoos+e.tattoo;s.runegrafts=s.runegrafts+e.runegraft;s.conquered=s.conquered+e.conquered
        if e.clusterSocket>0 then s.cluster=s.cluster+1 end
    end
    for _,e in ipairs(v.jewels) do
        if e.kind=="cluster" then s.clusterJewels=s.clusterJewels+1 elseif e.kind=="timeless_or_abyss_conquest" then s.conquestJewels=s.conquestJewels+1 end
    end
    for _,e in ipairs(v.modifiers) do
        if e.source=="tree" then s.treeMods=s.treeMods+1 elseif e.source=="jewel" then s.jewelMods=s.jewelMods+1 end
    end
    for _,e in ipairs(v.shifts) do if e.from~=e.to and e.value>0 then if e.mode=="hit" then s.hitShifts=s.hitShifts+1 else s.dotShifts=s.dotShifts+1 end end end
    return s
end
function M.fixture()
    local n=0
    local function check(x) assert(x,"tree defence fixture");n=n+1 end
    local g={items={{slot="Body Armour",itemId=25}}}
    local nodes={[1]={id=1,type="Normal",conqueredBy={}},[2]={id=2,type="Mastery"},[3]={id=3,type="Mastery"},
        [4]={id=4,type="Notable",ascendancyName="Farrul"},[5]={id=5,type="Notable",ascendancyName="Juggernaut"},
        [6]={id=6,type="Socket"},[7]={id=7,type="Normal"}}
    local spec={tree={secondaryAscendNameMap={Farrul={}}},masterySelections={[2]=21,[3]=22},
        hashOverrides={[1]={isTattoo=true},[3]={isTattoo=true,overrideType="AlternateMastery"}},
        subGraphs={{parentSocket=nodes[6],nodes={nodes[7]}}}}
    local armour={modSource="Item:25:Fixture"}
    local jewel={type="Jewel",modSource="Item:9:Fixture",jewelData={clusterJewelValid=true}}
    local db={}
    function db:Tabulate(typ,cfg,name)
        if typ=="BASE" and name=="PhysicalDamageTakenAsFire" then return {{value=10,mod={source=armour.modSource}}}
        elseif typ=="BASE" and name=="BlockChance" then return {{value=3,mod={source="Tree:5"}},{value=4,mod={source=jewel.modSource}},{value=1,mod={source="private"}}} end
        return {}
    end
    local function shift(hit)
        local t={}
        for _,from in ipairs(types) do t[from]={};for _,to in ipairs(types) do t[from][to]=from==to and 100 or 0 end end
        if hit then t.Physical.Physical=90;t.Physical.Fire=10 end
        return t
    end
    local actor={output={Armour=5000,ChaosResist=-10},itemList={["Body Armour"]=armour,["Jewel 6"]=jewel},modDB=db,
        damageShiftTable=shift(true),damageOverTimeShiftTable=shift(false)}
    local build={itemsTab={orderedSlots={{slotName="Jewel 6",nodeId=6}}}}
    local env={mode="CALCULATOR",mode_effective=true,player=actor,spec=spec,allocNodes=nodes,grantedPassives={[5]=true}}
    local function capture() return M.capture(build,env,g) end
    local v=capture()
    check(M.validate(v,g))
    check(v.status=="partial" and #v.nodes==7 and #v.jewels==1 and #v.issues==0)
    check(v.nodes[1].tattoo==1 and v.nodes[1].conquered==1)
    check(v.nodes[2].mastery==21 and v.nodes[3].mastery==0 and v.nodes[3].runegraft==1)
    check(v.nodes[4].ascendancy=="bloodline" and v.nodes[5].ascendancy=="primary" and v.nodes[5].granted==1)
    check(v.nodes[7].clusterSocket==6 and v.jewels[1].kind=="cluster")
    check(#v.shifts==50 and #v.modifiers==4 and #v.defence==2)
    local sum=M.summary(v)
    check(sum.hitShifts==1 and sum.dotShifts==0 and sum.treeMods==1 and sum.jewelMods==1)
    check(sum.runegrafts==1 and sum.tattoos==1 and sum.masteries==1 and sum.conquered==1)
    v.nodes[2].id=1;check(not M.validate(v,g));v.nodes[2].id=2
    v.nodes[3].mastery=22;check(not M.validate(v,g));v.nodes[3].mastery=0
    v.jewels[1].socket=99;check(not M.validate(v,g));v.jewels[1].socket=6
    v.shifts[2].value=-1;check(not M.validate(v,g));v.shifts[2].value=10
    v.modifiers[1].id=99;check(not M.validate(v,g));v.modifiers[1].id=5
    v.modifiers[1].raw="private";check(not M.validate(v,g));v.modifiers[1].raw=nil
    v.issues={"nodes"};check(not M.validate(v,g));v.issues={}
    check(M.validate(v,g))
    actor.damageShiftTable=nil;local partial=capture();check(M.validate(partial,g) and partial.issues[1]=="shifts" and #partial.nodes==7 and #partial.modifiers==4)
    actor.damageShiftTable=shift(true)
    local old=db.Tabulate;function db:Tabulate() error("private") end
    partial=capture();check(M.validate(partial,g) and partial.issues[1]=="modifiers" and #partial.shifts==50)
    db.Tabulate=old
    jewel.jewelData.limitDisabled=true;partial=capture();check(M.validate(partial,g) and #partial.jewels==0 and M.summary(partial).jewelMods==0)
    jewel.jewelData.limitDisabled=nil
    check(M.validate(M.unavailable("capture"),g))
    check(not M.validate({version=1,status="unavailable",reason="private"},g))
    check(M.summary(M.unavailable("fixture")).reason=="fixture")
    check(M.validate(capture(),g) and M.summary(capture()).cluster==1)
    return n,n
end
return M
