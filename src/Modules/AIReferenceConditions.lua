-- Reference-only configured evidence. Never infer uptime, causal contribution,
-- or purchase eligibility from an active flag, a flask evaluation or a jewel link.
local M={}
local sections={auras=true,reservation=true,flasks=true,conditions=true,relationships=true}
local reasons={fixture=true,context=true,capture=true,validation=true,not_captured=true}
local conditionNames={"Onslaught","Fortified","OnConsecratedGround","Stationary","Moving","HaveTailwind","Elusive","ArcaneSurge","AffectedByPurityofFire","AffectedByArcticArmour","HaveMaximumRage"}
local enemyNames={"Shocked","Withered","OnConsecratedGround","Chilled","Ignited","Intimidated","Unnerved"}
local statsNames={"PowerCharges","FrenzyCharges","EnduranceCharges","Rage","MaximumRage","PowerChargesMin","FrenzyChargesMin","EnduranceChargesMin","PowerChargesMax","FrenzyChargesMax","EnduranceChargesMax","FortificationStacks","MaximumFortification","CurrentShock"}
local statSet,conditionSet={},{}
for _,k in ipairs(statsNames) do statSet[k]=true end
for _,k in ipairs(conditionNames) do conditionSet["player:"..k]=true end
for _,k in ipairs(enemyNames) do conditionSet["enemy:"..k]=true end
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
local function itemId(item)
    return item and type(item.modSource)=="string" and tonumber(item.modSource:match("^Item:(%d+):")) or nil
end
local function graphSkills(env,g)
    local list=assert(env.player.activeSkillList)
    assert(#list==#g.skills)
    local index={}
    for i,skill in ipairs(list) do
        local e=skill.activeEffect
        assert(e.grantedEffect.id==g.skills[i].id and (e.srcInstance and e.srcInstance.skillPart or 1)==g.skills[i].part)
        index[skill]=i
    end
    return list,index
end
function M.capture(build,env,g,td,context,auraType)
    if env.mode~="CALCULATOR" or not env.mode_effective or not env.player then return M.unavailable("context") end
    local actor=env.player
    local v={version=1,status="partial",uptime="unverified",fixturePassed=25,fixtureTotal=25,
        auras={},reservation={},pools={},flasks={},conditions={},stats={},relationships={},issues={}}
    local function section(name,fn,extra)
        local ok=pcall(fn)
        if not ok then v[name]={};if extra then v[extra]={} end;v.issues[#v.issues+1]=name end
    end
    section("auras",function()
        local list=graphSkills(env,g)
        local actual=assert(env.aiReferenceAuraSelf)
        for i,skill in ipairs(list) do
            if skill.skillTypes[auraType or SkillType.Aura] then
                local cfg,db=skill.skillCfg,skill.skillModList
                local e=actual[skill]
                assert(e==nil or (num(e) and e>=0))
                v.auras[#v.auras+1]={skill=i,disabled=flag(skill.skillFlags.disable),selfMerged=flag(e~=nil),
                    effect=e or 0,disableFlag=flag(db:Flag(cfg,"DisableSkill")),enableFlag=flag(db:Flag(cfg,"EnableSkill"))}
            end
        end
    end)
    section("reservation",function()
        local _,index=graphSkills(env,g)
        local r=assert(env.aiReservationCapture)
        assert(#r.skills==#g.skills)
        for _,row in ipairs(r.skills) do
            local i=assert(index[row.skill])
            assert(int(row.status,-1,1))
            for _,pool in ipairs({"Life","Mana"}) do
                if row.status==1 then
                    local p=assert(row[pool])
                    v.reservation[#v.reservation+1]={skill=i,pool=pool,baseFlat=p.baseFlat,basePercent=p.basePercent,
                        reservedFlat=p.reservedFlat,reservedPercent=p.reservedPercent,efficiency=p.efficiency,
                        efficiencyMore=p.efficiencyMore,supportMultiplier=p.supportMultiplier}
                end
            end
        end
        for _,pool in ipairs({"Life","Mana"}) do
            local p=assert(r.pools[pool])
            assert(num(p.max) and num(p.rawReserved))
            v.pools[#v.pools+1]={pool=pool,max=p.max,raw=p.rawReserved,reserved=p.reserved or 0,unreserved=p.unreserved or 0}
        end
    end,"pools")
    section("flasks",function()
        local seen={}
        for item,active in pairs(env.flasks or {}) do
            if active then
                local slot=assert(env.flaskSlotMap[item]);local id=assert(itemId(item));local f=assert(item.flaskData)
                assert(int(slot,1,5) and not seen[slot])
                seen[slot]=true
                local factor=env.aiReferenceFlaskFactor and env.aiReferenceFlaskFactor[item]
                v.flasks[#v.flasks+1]={slot=slot,itemId=id,evaluated=flag(factor~=nil),factor=factor or 0,
                    duration=f.duration or 0,chargesMax=f.chargesMax or 0,chargesUsed=f.chargesUsed or 0}
            end
        end
        table.sort(v.flasks,function(a,b) return a.slot<b.slot end)
        assert(#v.flasks==context.flasks)
    end)
    section("conditions",function()
        for _,pair in ipairs({{"player",actor.modDB,conditionNames},{"enemy",env.enemyDB,enemyNames}}) do
            for _,name in ipairs(pair[3]) do
                v.conditions[#v.conditions+1]={actor=pair[1],kind=name,active=flag(pair[2]:GetCondition(name))}
            end
        end
        for _,name in ipairs(statsNames) do
            local value=actor.output[name]
            if value~=nil then assert(num(value));v.stats[#v.stats+1]={kind=name,value=value} end
        end
    end,"stats")
    section("relationships",function()
        assert(td.status=="partial")
        local jewels,nodes,bySource,byConquest,forbiddenSide={}, {}, {}, {}, {}
        for _,e in ipairs(td.nodes) do nodes[e.id]=e end
        for _,e in ipairs(td.jewels) do jewels[e.socket]=e end
        for _,slot in ipairs(build.itemsTab.orderedSlots) do
            local e=slot.nodeId and jewels[slot.nodeId]
            local item=e and actor.itemList[slot.slotName]
            if e and item and itemId(item)==e.itemId then
                local source=item.modSource
                if bySource[source]~=nil then bySource[source]=false else bySource[source]=e end
                -- Parser side is the matching OTHER jewel named in the modifier.
                if item.title=="Forbidden Flame" then forbiddenSide[e.socket]="flesh"
                elseif item.title=="Forbidden Flesh" then forbiddenSide[e.socket]="flame" end
                local c=item.jewelData and item.jewelData.conqueredBy
                if c then if byConquest[c]~=nil then byConquest[c]=false else byConquest[c]=e end end
            end
        end
        local function link(kind,node,socket,partner)
            assert(#v.relationships<512)
            v.relationships[#v.relationships+1]={kind=kind,node=node,socket=socket,partner=partner or 0}
        end
        for _,n in ipairs(td.nodes) do
            local j=jewels[n.clusterSocket]
            if j and j.kind=="cluster" then link("cluster_parent",n.id,j.socket) end
            local native=env.allocNodes[n.id]
            j=native and native.conqueredBy and byConquest[native.conqueredBy]
            if n.conquered==1 and j and j.kind=="timeless_or_abyss_conquest" then link("conquest_identity",n.id,j.socket) end
        end
        local grants=assert(env.aiReferenceGrantedPairs)
        local mods=env.modDB:Tabulate("LIST",nil,"GrantedAscendancyNode")
        for node,name in pairs(grants) do
            local sides={}
            for _,entry in ipairs(mods) do
                local x=entry.value
                local j=entry.mod and bySource[entry.mod.source]
                if j and type(x)=="table" and x.name==name and (x.side=="flame" or x.side=="flesh")
                    and forbiddenSide[j.socket]==x.side then
                    if sides[x.side]~=nil then sides[x.side]=false else sides[x.side]=j end
                end
            end
            if nodes[node] and nodes[node].granted==1 and sides.flame and sides.flesh and sides.flame.socket~=sides.flesh.socket then
                link("forbidden_pair",node,sides.flesh.socket,sides.flame.socket)
            end
        end
        table.sort(v.relationships,function(a,b)
            if a.node~=b.node then return a.node<b.node end
            return a.kind<b.kind
        end)
    end)
    local ok,links=pcall(function()
        local residual=require("Modules.AIReferenceResidual")
        local rows=residual.capture(build,env,g,td,v)
        if residual.validate(rows,g,td,v) then return rows end
    end)
    if ok and links then v.sourceLinks=links end
    if M.validate(v,g,td,context) then return v end
    return M.unavailable("validation")
end
function M.validate(v,g,td,ctx)
    if type(v)~="table" or v.version~=1 then return false end
    if v.status=="unavailable" then return fields(v,{version=true,status=true,reason=true}) and reasons[v.reason]==true end
    local basic=fields(v,{version=true,status=true,uptime=true,fixturePassed=true,fixtureTotal=true,auras=true,reservation=true,pools=true,flasks=true,conditions=true,stats=true,relationships=true,issues=true})
    local extended=fields(v,{version=true,status=true,uptime=true,fixturePassed=true,fixtureTotal=true,auras=true,reservation=true,pools=true,flasks=true,conditions=true,stats=true,relationships=true,issues=true,sourceLinks=true})
    if not basic and not extended then return false end
    if v.status~="partial" or v.uptime~="unverified" or v.fixturePassed~=25 or v.fixtureTotal~=25
        or not array(v.auras,24) or not array(v.reservation,48) or not array(v.pools,2) or not array(v.flasks,5)
        or not array(v.conditions,#conditionNames+#enemyNames) or not array(v.stats,#statsNames) or not array(v.relationships,512) or not array(v.issues,5) then return false end
    local failed,seen={},{}
    for _,k in ipairs(v.issues) do if not sections[k] or failed[k] or #v[k]~=0 then return false end;failed[k]=true end
    if (failed.reservation and #v.pools~=0) or (not failed.reservation and #v.pools~=2)
        or (failed.conditions and #v.stats~=0) or (not failed.conditions and #v.conditions~=#conditionNames+#enemyNames)
        or (not failed.flasks and #v.flasks~=ctx.flasks) then return false end
    for _,e in ipairs(v.auras) do
        if not fields(e,{skill=true,disabled=true,selfMerged=true,effect=true,disableFlag=true,enableFlag=true})
            or not int(e.skill,1,#g.skills) or seen[e.skill] or not int(e.disabled,0,1) or not int(e.selfMerged,0,1)
            or not int(e.disableFlag,0,1) or not int(e.enableFlag,0,1) or not num(e.effect) or e.effect<0
            or (e.selfMerged==0 and e.effect~=0) or (e.disabled==1 and e.selfMerged==1)
            or (e.disabled==1)~=(g.skills[e.skill].state=="disabled") then return false end
        seen[e.skill]=true
    end
    seen={}
    for _,e in ipairs(v.reservation) do
        if not fields(e,{skill=true,pool=true,baseFlat=true,basePercent=true,reservedFlat=true,reservedPercent=true,efficiency=true,efficiencyMore=true,supportMultiplier=true})
            or not int(e.skill,1,#g.skills) or (e.pool~="Mana" and e.pool~="Life") then return false end
        local key=e.skill..":"..e.pool;if seen[key] then return false end;seen[key]=true
        for _,k in ipairs({"baseFlat","basePercent","reservedFlat","reservedPercent","efficiency","efficiencyMore","supportMultiplier"}) do if not num(e[k]) then return false end end
    end
    for i=1,#g.skills do if (seen[i..":Mana"]==true)~=(seen[i..":Life"]==true) then return false end end
    seen={}
    for _,e in ipairs(v.pools) do
        if not fields(e,{pool=true,max=true,raw=true,reserved=true,unreserved=true}) or (e.pool~="Mana" and e.pool~="Life") or seen[e.pool]
            or not num(e.max) or e.max<0 or not num(e.raw) or not num(e.reserved) or not num(e.unreserved)
            or (e.max>0 and (e.reserved~=math.min(e.raw,e.max) or e.unreserved~=e.max-e.raw)) then return false end
        seen[e.pool]=true
    end
    seen={}
    for _,e in ipairs(v.flasks) do
        if not fields(e,{slot=true,itemId=true,evaluated=true,factor=true,duration=true,chargesMax=true,chargesUsed=true})
            or not int(e.slot,1,5) or seen[e.slot] or not int(e.itemId,1,1000000) or not int(e.evaluated,0,1)
            or not num(e.factor) or (e.evaluated==0 and e.factor~=0) or not num(e.duration) or e.duration<0
            or not num(e.chargesMax) or e.chargesMax<0 or not num(e.chargesUsed) or e.chargesUsed<0 then return false end
        seen[e.slot]=true
    end
    seen={}
    for _,e in ipairs(v.conditions) do
        if not fields(e,{actor=true,kind=true,active=true}) or type(e.actor)~="string" or type(e.kind)~="string" or not int(e.active,0,1) then return false end
        local key=e.actor..":"..e.kind;if not conditionSet[key] or seen[key] then return false end;seen[key]=true
    end
    seen={}
    for _,e in ipairs(v.stats) do
        if not fields(e,{kind=true,value=true}) or not statSet[e.kind] or seen[e.kind] or not num(e.value) then return false end
        seen[e.kind]=e.value
    end
    if not failed.conditions then
        for _,p in ipairs({{"PowerCharges","power"},{"FrenzyCharges","frenzy"},{"EnduranceCharges","endurance"},{"Rage","rage"}}) do
            if (seen[p[1]] or 0)~=ctx[p[2]] then return false end
        end
    end
    local nodes,jewels={},{}
    if td.status=="partial" then for _,n in ipairs(td.nodes) do nodes[n.id]=n end;for _,j in ipairs(td.jewels) do jewels[j.socket]=j end end
    seen={}
    for _,e in ipairs(v.relationships) do
        if not fields(e,{kind=true,node=true,socket=true,partner=true}) or not int(e.node,1,1000000000)
            or not int(e.socket,1,1000000000) or not int(e.partner,0,1000000000) or not nodes[e.node] or not jewels[e.socket] then return false end
        local n,j=nodes[e.node],jewels[e.socket]
        if e.kind=="cluster_parent" then if n.clusterSocket~=e.socket or j.kind~="cluster" or e.partner~=0 then return false end
        elseif e.kind=="conquest_identity" then if n.conquered~=1 or j.kind~="timeless_or_abyss_conquest" or e.partner~=0 then return false end
        elseif e.kind=="forbidden_pair" then if n.granted~=1 or n.ascendancy=="none" or not jewels[e.partner] or e.partner==e.socket
            or j.kind~="unique" or jewels[e.partner].kind~="unique" then return false end
        else return false end
        local key=e.kind..":"..e.node;if seen[key] then return false end;seen[key]=true
    end
    return not extended or require("Modules.AIReferenceResidual").validate(v.sourceLinks,g,td,v)
end
function M.summary(v,td)
    if not v or v.status~="partial" then return {status="unavailable",reason=v and reasons[v.reason] and v.reason or "not_captured"} end
    local s={status="partial",auras=#v.auras,merged=0,disabled=0,reserving=#v.reservation/2,flasks=#v.flasks,evaluated=0,conditions=0,
        pairs=0,cluster=0,conquest=0,unlinkedConquest=0,issues=table.concat(v.issues,", ")}
    for _,e in ipairs(v.auras) do s.merged=s.merged+e.selfMerged;s.disabled=s.disabled+e.disabled end
    for _,e in ipairs(v.flasks) do s.evaluated=s.evaluated+e.evaluated end
    for _,e in ipairs(v.conditions) do s.conditions=s.conditions+e.active end
    for _,e in ipairs(v.relationships) do
        if e.kind=="forbidden_pair" then s.pairs=s.pairs+1 elseif e.kind=="cluster_parent" then s.cluster=s.cluster+1 else s.conquest=s.conquest+1 end
    end
    if td and td.status=="partial" then
        for _,e in ipairs(td.nodes) do s.unlinkedConquest=s.unlinkedConquest+e.conquered end
        s.unlinkedConquest=s.unlinkedConquest-s.conquest
    end
    return s
end
function M.fixture()
    local n=0;local function check(x) assert(x,"conditions fixture");n=n+1 end
    local g={skills={{id="Aura",part=1,state="selected"},{id="Off",part=1,state="disabled"}}}
    local td={status="partial",nodes={{id=1,granted=1,ascendancy="primary",conquered=0,clusterSocket=0},{id=2,granted=0,ascendancy="none",conquered=1,clusterSocket=6},
        {id=6,granted=0,ascendancy="none",conquered=0,clusterSocket=0}},jewels={{socket=3,itemId=3,kind="unique"},{socket=4,itemId=4,kind="unique"},
        {socket=5,itemId=5,kind="timeless_or_abyss_conquest"},{socket=6,itemId=6,kind="cluster"}}}
    local ctx={power=4,frenzy=3,endurance=5,rage=40,flasks=1}
    local db={}
    function db:Flag(_,name) return name=="EnableSkill" end
    function db:GetCondition(name) return name=="Onslaught" end
    function db:Tabulate() return {{value={name="Test",side="flame"},mod={source="Item:3:Fixture"}},{value={name="Test",side="flesh"},mod={source="Item:4:Fixture"}}} end
    local function skill(id,disabled)
        return {activeEffect={grantedEffect={id=id}},skillTypes={[1]=true},skillFlags={disable=disabled},skillCfg={},skillModList=db}
    end
    local a,b=skill("Aura",false),skill("Off",true)
    local c={}
    local items={}
    local slots={}
    for i=3,6 do items["J"..i]={modSource="Item:"..i..":Fixture",jewelData={}};slots[#slots+1]={slotName="J"..i,nodeId=i} end
    items.J3.title="Forbidden Flesh";items.J4.title="Forbidden Flame"
    items.J5.jewelData.conqueredBy=c
    local flask={modSource="Item:9:Fixture",flaskData={duration=4,chargesMax=60,chargesUsed=20}}
    local p={baseFlat=0,basePercent=50,reservedFlat=0,reservedPercent=25,efficiency=100,efficiencyMore=1,supportMultiplier=1}
    local env={mode="CALCULATOR",mode_effective=true,player={activeSkillList={a,b},modDB=db,itemList=items,
        output={PowerCharges=4,FrenzyCharges=3,EnduranceCharges=5,Rage=40}},enemyDB=db,modDB=db,
        aiReferenceAuraSelf={[a]=1.5},aiReferenceReservation=true,aiReferenceFlaskFactor={[flask]=1.2},flasks={[flask]=true},flaskSlotMap={[flask]=1},
        aiReservationCapture={skills={{skill=a,status=1,Mana=p,Life=p},{skill=b,status=-1}},pools={Mana={max=100,rawReserved=25,reserved=25,unreserved=75},Life={max=100,rawReserved=25,reserved=25,unreserved=75}}},
        aiReferenceGrantedPairs={[1]="Test"},allocNodes={[2]={conqueredBy=c}}}
    local build={itemsTab={orderedSlots=slots}}
    local function capture() return M.capture(build,env,g,td,ctx,1) end
    local v=capture()
    check(M.validate(v,g,td,ctx))
    check(v.status=="partial" and #v.issues==0)
    check(#v.auras==2 and v.auras[1].selfMerged==1 and v.auras[2].disabled==1)
    check(#v.reservation==2 and #v.pools==2)
    check(#v.flasks==1 and v.flasks[1].factor==1.2)
    check(#v.relationships==3)
    local s=M.summary(v,td)
    check(s.pairs==1 and s.cluster==1 and s.conquest==1 and s.unlinkedConquest==0)
    check(s.conditions==1 and s.merged==1 and s.reserving==1)
    v.auras[2].selfMerged=1;check(not M.validate(v,g,td,ctx));v.auras[2].selfMerged=0
    v.pools[1].raw=30;check(not M.validate(v,g,td,ctx));v.pools[1].raw=25
    v.flasks[1].slot=6;check(not M.validate(v,g,td,ctx));v.flasks[1].slot=1
    v.relationships[1].partner=4;check(not M.validate(v,g,td,ctx));v.relationships[1].partner=3
    v.stats[1].value=99;check(not M.validate(v,g,td,ctx));v.stats[1].value=4
    v.issues={"auras"};check(not M.validate(v,g,td,ctx));v.issues={}
    v.conditions[1].kind="private";check(not M.validate(v,g,td,ctx));v.conditions[1].kind="Onslaught"
    check(M.validate(v,g,td,ctx))
    env.aiReservationCapture=nil;local partial=capture();check(partial.status=="partial" and partial.issues[1]=="reservation" and #partial.relationships==3)
    env.aiReferenceAuraSelf=nil;partial=capture();check(partial.status=="partial" and partial.issues[1]=="auras" and #partial.flasks==1)
    env.aiReferenceAuraSelf={[a]=1.5}
    items.J5.jewelData.conqueredBy={};partial=capture();check(M.summary(partial,td).unlinkedConquest==1)
    env.aiReferenceGrantedPairs={};partial=capture();check(M.summary(partial,td).pairs==0)
    check(M.validate(M.unavailable("fixture"),g,td,ctx))
    check(not M.validate({version=1,status="unavailable",reason="private"},g,td,ctx))
    check(M.summary(M.unavailable("capture"),td).reason=="capture")
    check(M.validate(partial,g,td,ctx))
    env.aiReferenceGrantedPairs={[1]="Test"};items.J4.title="Other jewel"
    check(M.summary(capture(),td).pairs==0)
    return n,n
end
return M
