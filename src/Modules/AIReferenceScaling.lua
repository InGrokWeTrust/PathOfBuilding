-- Partial, reference-only native evidence. Values are native evaluated modifiers,
-- not additive DPS/EHP deltas, replacement locks or proof of uptime.
local M={}
local band=require("bit").band
local attribution=require("Modules.AIReferenceAttribution")
local kinds={
    strength_flat="actor",strength_inc="actor",strength_more="actor",strength_ratio="actor",
    strength_damage="per",strength_block="per",chaos_min_per_str="per",chaos_max_per_str="per",
    iron_will="flag",spell_to_attack="flag",spell_to_attack_ratio="ratio",strength_attack_transfer="derived",
    deny_physical="flag",deny_fire="flag",deny_cold="flag",deny_lightning="flag",deny_chaos="flag",deny_all="flag",
    convert_physical="conversion",convert_fire="conversion",convert_cold="conversion",convert_lightning="conversion",
    gain_physical="gain",gain_fire="gain",gain_cold="gain",gain_lightning="gain"
}
local reasons={fixture=true,capture=true,capture_context=true,reconciliation=true,validation=true,not_captured=true}
local sections={strength_modifiers=true,attack_transfer=true,damage_restrictions=true,chaos_scaling=true,ring_copy=true,skill_identity=true,resource_identity=true}
local function rowSection(kind)
    if kind:match("^deny_") then return "damage_restrictions" end
    if kind:match("^chaos_") or kind:match("^convert_") or kind:match("^gain_") then return "chaos_scaling" end
    if kind=="iron_will" or kind=="strength_attack_transfer" or kind:match("^spell_to_attack") then return "attack_transfer" end
    return "strength_modifiers"
end
local scopes={actor=true,main=true,hand1=true,hand2=true}
local function fields(t,k)
    if type(t)~="table" then return false end
    for n in pairs(t) do if not k[n] then return false end end
    for n in pairs(k) do if t[n]==nil then return false end end
    return true
end
local function int(v,l,h) return type(v)=="number" and v%1==0 and v>=l and v<=h end
local function num(v) return type(v)=="number" and v==v and math.abs(v)<1e12 end
local function array(v,cap)
    if type(v)~="table" or #v>cap then return false end
    local n=0;for k in pairs(v) do if not int(k,1,#v) then return false end;n=n+1 end
    return n==#v
end
function M.unavailable(reason)
    return {version=1,status="unavailable",reason=reasons[reason] and reason or "not_captured"}
end
local function sourceMap(graph,actor)
    local map={}
    for _,entry in ipairs(graph.items) do
        local item=actor.itemList[entry.slot]
        if entry.itemId>0 and item and type(item.modSource)=="string"
            and tonumber(item.modSource:match("^Item:(%d+):"))==entry.itemId then
            if map[item.modSource]~=nil then map[item.modSource]=false
            else map[item.modSource]={slot=entry.slot,id=entry.itemId,item=item} end
        end
    end
    return map
end
local function strDiv(mod)
    for _,tag in ipairs(mod) do
        if tag.type=="PerStat" and tag.stat=="Str" then
            local d=tonumber(tag.div or 1)
            if num(d) and d>0 then return d end
        end
    end
end
-- Identities are process-local and never encoded into receipts.
local function identity(skill,env,uuid)
    local effect=skill.activeEffect
    return {key=uuid(skill,env),id=effect.grantedEffect.id,
        part=effect.srcInstance and effect.srcInstance.skillPart or 1,
        main=skill==env.player.mainSkill and 1 or 0}
end
M.identity=identity
function M.capture(env,graph,uuid,fixtureAttackFlag,build,td)
    local actor=type(env)=="table" and env.player
    local main=actor and actor.mainSkill
    local strength=actor and actor.output and actor.output.Str
    if not actor or env.mode~="CALCULATOR" or not env.mode_effective or not main
        or type(main.skillFlags)~="table" or main.skillFlags.disable or not num(strength) or strength<0 then
        return nil,"capture_context"
    end
    local rows,ids,links,issues={}, {}, {}, {}
    local sources=sourceMap(graph,actor)
    local nativeSources=attribution.index(build,env,graph,td)
    -- A failed query cannot leak raw error text or leave a half-captured section.
    -- Keep other verified evidence and the configured target independent.
    local function section(name,fn)
        local before=#rows
        local ok=pcall(fn)
        if not ok then
            for i=#rows,before+1,-1 do rows[i]=nil end
            if name=="ring_copy" then links={} end
            if name=="skill_identity" then ids={} end
            issues[#issues+1]=name
        end
    end
    local function add(kind,scope,value,div,src)
        assert(kinds[kind] and scopes[scope] and num(value) and value~=0 and #rows<256)
        local equipment=src and src.kind=="equipment"
        local row={kind=kind,scope=scope,value=value,divisor=div or 0,
            slot=equipment and src.slot or "",itemId=equipment and src.id or 0}
        if src and not equipment then row.sourceKind,row.sourceId=src.kind,src.id end
        rows[#rows+1]=row
    end
    local function scan(db,cfg,scope,typ,name,kind,per,derived)
        for _,entry in ipairs(db:Tabulate(typ,cfg,name)) do
            local mod=entry.mod
            local v=typ=="FLAG" and (entry.value==true and 1 or 0) or entry.value
            local d=0
            if per then d=strDiv(mod) end
            local src=not derived and attribution.resolve(nativeSources,mod.source) or nil
            if num(v) and v~=0 and (not per or d) and (not derived or mod.source=="Strength")
                and (not derived or band(mod.flags,fixtureAttackFlag or ModFlag.Attack)~=0) then
                -- Source identity is exact and separate from evaluated value.
                -- Derived values never acquire an equipment attribution.
                add(kind,scope,v,d,src)
            end
        end
    end
    local db,list,cfg=actor.modDB,main.skillModList,main.skillCfg
    section("strength_modifiers",function()
        scan(db,nil,"actor","BASE","Str","strength_flat")
        scan(db,nil,"actor","INC","Str","strength_inc")
        scan(db,nil,"actor","MORE","Str","strength_more")
        scan(db,nil,"actor","BASE","StrDmgBonusRatioOverride","strength_ratio")
        scan(db,nil,"actor","BASE","BlockChance","strength_block",true)
        assert(type(cfg)=="table")
        scan(list,cfg,"main","INC","Damage","strength_damage",true)
    end)
    section("attack_transfer",function()
        assert(type(cfg)=="table")
        scan(list,nil,"main","FLAG","IronWill","iron_will")
        if list:Flag(nil,"SpellDamageAppliesToAttacks") then
            scan(list,nil,"main","FLAG","SpellDamageAppliesToAttacks","spell_to_attack")
        else
            scan(list,cfg,"main","FLAG","SpellDamageAppliesToAttacks","spell_to_attack")
        end
        if list:Flag(nil,"SpellDamageAppliesToAttacks") or list:Flag(cfg,"SpellDamageAppliesToAttacks") then
            scan(list,cfg,"main","MAX","ImprovedSpellDamageAppliesToAttacks","spell_to_attack_ratio")
            scan(list,cfg,"main","INC","Damage","strength_attack_transfer",false,true)
        end
    end)
    section("damage_restrictions",function()
        assert(type(cfg)=="table")
        for _,d in ipairs({"Physical","Fire","Cold","Lightning","Chaos","Damage"}) do
            scan(list,cfg,"main","FLAG","DealNo"..d,d=="Damage" and "deny_all" or "deny_"..d:lower())
        end
    end)
    local function damagePass(c,scope,conversion)
        if not c then return end
        scan(list,c,scope,"BASE","ChaosMin","chaos_min_per_str",true)
        scan(list,c,scope,"BASE","ChaosMax","chaos_max_per_str",true)
        for _,d in ipairs({"Physical","Fire","Cold","Lightning"}) do
            local row=conversion and conversion[d]
            if row then
                local conv=row.conversion and row.conversion.Chaos or 0
                local gain=row.gain and row.gain.Chaos or 0
                if num(conv) and conv>0 then add("convert_"..d:lower(),scope,conv*100) end
                if num(gain) and gain>0 then add("gain_"..d:lower(),scope,gain*100) end
            end
        end
    end
    section("chaos_scaling",function()
        assert(type(cfg)=="table")
        damagePass(cfg,"main",main.conversionTable)
        damagePass(main.weapon1Cfg,"hand1",main.weapon1Cfg and main.weapon1Cfg.conversionTable)
        damagePass(main.weapon2Cfg,"hand2",main.weapon2Cfg and main.weapon2Cfg.conversionTable)
    end)
    section("ring_copy",function()
        local copy=env.aiReferenceRingCopy
        if copy then
            local src=sources[copy.reflector.modSource]
            local partner=sources[copy.partner.modSource]
            assert(src and partner and src.item==copy.reflector and partner.item==copy.partner
                and src.slot==copy.slot and int(copy.count,1,256))
            links[1]={kind="ring_reflection",slot=src.slot,itemId=src.id,
                partnerSlot=partner.slot,partnerId=partner.id,copyCount=copy.count}
        end
    end)
    section("skill_identity",function()
        assert(type(uuid)=="function")
        for i,s in ipairs(actor.activeSkillList) do
            ids[i]=identity(s,env,uuid)
            assert(type(ids[i].key)=="string" and #ids[i].key>0
                and graph.skills[i] and ids[i].id==graph.skills[i].id and ids[i].part==graph.skills[i].part
                and ids[i].main==graph.skills[i].main)
        end
        assert(#ids==#graph.skills)
    end)
    return {strength=strength,rows=rows,links=links,ids=ids,issues=issues}
end
local function same(a,b)
    return type(a)=="table" and type(b)=="table" and type(a.key)=="string" and #a.key>0
        and a.key==b.key and a.id==b.id and a.part==b.part and a.main==b.main
end
local function resource(i,j,g,mechanics,items)
    local s=g.skills[i]
    local result={skill=i,row=j,state="unresolved",slot="",itemId=0,role="unknown"}
    if j==0 then return result end
    local r=mechanics.rows[j]
    if not r or r.main~=s.main then return nil end
    if s.state=="disabled" then result.state="disabled"
    elseif r.manaException==0 and r.sourceSlot==0 then result.state="absent"
    elseif r.manaException==1 and r.triggered==0 and (r.sourceSlot==1 or r.sourceSlot==2)
        and num(r.ManaCost) and r.ManaCost>=0 and num(r.ManaCostPayablePool) and r.ManaCostPayablePool>=0 then
        local slot="Weapon "..r.sourceSlot
        if (items[slot] or 0)>0 then
            result.state,result.slot,result.itemId="applied",slot,items[slot]
            if r.manaReason==2 and r.ManaCost>r.ManaCostPayablePool then result.role="build_enabling_provisional" end
        end
    end
    return result
end
function M.finish(captured,identities,g,mechanics)
    if type(captured)~="table" or mechanics.complete~=1 then return M.unavailable("reconciliation") end
    local items,counts,issues={}, {}, {}
    for _,issue in ipairs(captured.issues) do issues[#issues+1]=issue end
    for _,entry in ipairs(g.items) do items[entry.slot]=entry.itemId end
    local matches={}
    if type(identities)=="table" and #identities==#mechanics.rows and #captured.ids==#g.skills then
        for i,id in ipairs(captured.ids) do
            local found,n=0,0
            for j,other in ipairs(identities) do if same(id,other) then found=j;n=n+1 end end
            if n==1 then matches[i]=found;counts[found]=(counts[found] or 0)+1 end
        end
    end
    local resources,unmatched={},false
    for i=1,#g.skills do
        local j=matches[i] or 0
        if j~=0 and counts[j]~=1 then j=0 end
        if j==0 then unmatched=true end
        resources[i]=assert(resource(i,j,g,mechanics,items))
    end
    if unmatched then issues[#issues+1]="resource_identity" end
    return {version=1,status="partial",uptime="unverified",fixturePassed=36,fixtureTotal=36,
        strength=captured.strength,rows=captured.rows,links=captured.links,resources=resources,issues=issues}
end
function M.validate(v,g,m,td)
    if type(v)~="table" or v.version~=1 then return false end
    if v.status=="unavailable" then
        return fields(v,{version=true,status=true,reason=true}) and reasons[v.reason]==true
    end
    if not fields(v,{version=true,status=true,uptime=true,fixturePassed=true,fixtureTotal=true,
        strength=true,rows=true,links=true,resources=true,issues=true}) or v.status~="partial" or v.uptime~="unverified"
        or v.fixturePassed~=36 or v.fixtureTotal~=36 or not num(v.strength) or v.strength<0
        or not array(v.rows,256) or not array(v.links,1) or not array(v.resources,24) or #v.resources~=#g.skills
        or m.complete~=1 then return false end
    local items,seen,failed={}, {}, {}
    if not array(v.issues,7) then return false end
    for _,issue in ipairs(v.issues) do
        if not sections[issue] or failed[issue] then return false end
        failed[issue]=true
    end
    if failed.ring_copy and #v.links~=0 then return false end
    for _,e in ipairs(g.items) do items[e.slot]=e.itemId end
    for _,e in ipairs(v.rows) do
        local basic=fields(e,{kind=true,scope=true,value=true,divisor=true,slot=true,itemId=true})
        local extra=fields(e,{kind=true,scope=true,value=true,divisor=true,slot=true,itemId=true,sourceKind=true,sourceId=true})
        if not basic and not extra then return false end
        local k=kinds[e.kind]
        if extra and (e.slot~="" or e.itemId~=0 or not attribution.validExtra(e.sourceKind,e.sourceId,td)
            or k=="conversion" or k=="gain" or k=="derived") then return false end
        if not k or failed[rowSection(e.kind)] or not scopes[e.scope] or not num(e.value) or e.value==0 or not num(e.divisor)
            or not int(e.itemId,0,1000000)
            or (e.slot=="" and e.itemId~=0) or (e.slot~="" and (e.itemId==0 or items[e.slot]~=e.itemId))
            or (k=="per" and e.divisor<=0) or (k~="per" and e.divisor~=0)
            or (k=="actor" and e.scope~="actor") or (k=="flag" and (e.scope~="main" or e.value~=1))
            or ((k=="conversion" or k=="gain" or k=="derived") and e.itemId~=0)
            or (k=="conversion" and (e.value<=0 or e.value>100 or e.scope=="actor"))
            or (k=="gain" and (e.value<=0 or e.scope=="actor"))
            or (k=="ratio" and (e.scope~="main" or e.value<=0))
            or (k=="derived" and e.scope~="main")
            or (e.kind=="strength_block" and e.scope~="actor") or (e.kind=="strength_damage" and e.scope~="main")
            or ((e.kind=="chaos_min_per_str" or e.kind=="chaos_max_per_str") and e.scope=="actor") then return false end
    end
    for _,e in ipairs(v.links) do
        if not fields(e,{kind=true,slot=true,itemId=true,partnerSlot=true,partnerId=true,copyCount=true})
            or e.kind~="ring_reflection" or (e.slot~="Ring 1" and e.slot~="Ring 2")
            or e.partnerSlot~=(e.slot=="Ring 1" and "Ring 2" or "Ring 1")
            or not int(e.itemId,1,1000000) or not int(e.partnerId,1,1000000) or e.itemId==e.partnerId
            or items[e.slot]~=e.itemId or items[e.partnerSlot]~=e.partnerId or not int(e.copyCount,1,256) then return false end
    end
    local unmatched=false
    for i,e in ipairs(v.resources) do
        if not fields(e,{skill=true,row=true,state=true,slot=true,itemId=true,role=true})
            or e.skill~=i or not int(e.row,0,#m.rows) or (e.row~=0 and seen[e.row]) then return false end
        if e.row~=0 then
            if failed.skill_identity then return false end
            seen[e.row]=true
        else unmatched=true end
        local wanted=resource(i,e.row,g,m,items)
        if not wanted then return false end
        for k,x in pairs(wanted) do if e[k]~=x then return false end end
    end
    return unmatched==(failed.resource_identity==true)
end
function M.summary(v)
    if not v or v.status~="partial" then return {status="unavailable",reason=v and reasons[v.reason] and v.reason or "not_captured"} end
    local s={status="partial",strength=v.strength,scaling=#v.rows,links=#v.links,resolved=0,skills=#v.resources,mana=0,unresolved=0,
        issues=table.concat(v.issues,", ")}
    for _,e in ipairs(v.resources) do
        if e.row>0 then s.resolved=s.resolved+1 end
        if e.state=="applied" then s.mana=s.mana+1 end
        if e.state=="unresolved" then s.unresolved=s.unresolved+1 end
    end
    return s
end
function M.fixture()
    local n=0
    local function check(ok) assert(ok,"scaling fixture");n=n+1 end
    local g={items={{slot="Weapon 2",itemId=7},{slot="Boots",itemId=8},{slot="Ring 1",itemId=9},{slot="Ring 2",itemId=10}},
        skills={{id="A",part=1,main=1,state="selected"},{id="B",part=2,main=0,state="selected"}}}
    local a={key="privateA",id="A",part=1,main=1}
    local b={key="privateB",id="B",part=2,main=0}
    local c={strength=2000,rows={{kind="chaos_max_per_str",scope="hand1",value=2250,divisor=80,slot="Boots",itemId=8},
        {kind="deny_physical",scope="main",value=1,divisor=0,slot="Boots",itemId=8}},
        links={{kind="ring_reflection",slot="Ring 2",itemId=10,partnerSlot="Ring 1",partnerId=9,copyCount=3}},ids={a,b},issues={}}
    local m={complete=1,rows={{main=0,manaException=1,sourceSlot=2,triggered=0,ManaCost=55,ManaCostPayablePool=46,manaReason=2},
        {main=1,manaException=0,sourceSlot=0,triggered=0,ManaCost=10,ManaCostPayablePool=46,manaReason=1}}}
    local function build(ids) return M.finish(c,ids or {b,a},g,m) end
    local v=build()
    check(M.validate(v,g,m))
    check(v.resources[1].row==2 and v.resources[2].row==1)
    check(v.resources[2].state=="applied" and v.resources[2].role=="build_enabling_provisional")
    check(M.summary(v).resolved==2 and M.summary(v).mana==1)
    check(build({a,a}).resources[1].row==0)
    check(build({{key=b.key,id=b.id,part=1,main=0},a}).resources[2].row==0)
    check(M.validate(M.unavailable("capture"),g,m))
    check(not M.validate({version=1,status="unavailable",reason="private"},g,m))
    v.rows[1].itemId=7;check(not M.validate(v,g,m));v.rows[1].itemId=8
    v.rows[1].divisor=0;check(not M.validate(v,g,m));v.rows[1].divisor=80
    v.rows[2].value=2;check(not M.validate(v,g,m));v.rows[2].value=1
    v.links[1].partnerId=10;check(not M.validate(v,g,m));v.links[1].partnerId=9
    v.resources[2].row=2;check(not M.validate(v,g,m));v.resources[2].row=1
    v.resources[2].role="replaceable";check(not M.validate(v,g,m));v.resources[2].role="build_enabling_provisional"
    m.rows[1].triggered=1;check(not M.validate(v,g,m));m.rows[1].triggered=0
    m.complete=0;check(build().status=="unavailable");m.complete=1
    v.rows[1].raw="private";check(not M.validate(v,g,m));v.rows[1].raw=nil
    check(v.ids==nil and v.resources[1].key==nil and M.validate(v,g,m))
    -- Capture fixture: real query shape, explicit native item provenance,
    -- per-stat tag filtering and separate conversion/gain values.
    local boots={modSource="Item:8:Fixture"}
    local ring1={modSource="Item:9:Fixture"}
    local ring2={modSource="Item:10:Fixture"}
    local weapon={modSource="Item:7:Fixture"}
    local db={}
    function db:Tabulate(typ,cfg,name)
        if typ=="BASE" and name=="Str" then return {{value=144,mod={source=ring1.modSource}}} end
        return {}
    end
    local list={}
    function list:Flag() return false end
    function list:Tabulate(typ,cfg,name)
        if typ=="BASE" and name=="ChaosMax" then
            return {{value=2250,mod={source=boots.modSource,{type="PerStat",stat="Str",div=80}}},
                {value=17,mod={source=weapon.modSource}}}
        elseif typ=="FLAG" and name=="DealNoPhysical" then return {{value=true,mod={source=boots.modSource}}} end
        return {}
    end
    local sa={activeEffect={grantedEffect={id="A"},srcInstance={skillPart=1}},skillFlags={},
        skillModList=list,skillCfg={},conversionTable={Physical={conversion={Chaos=0.5},gain={Chaos=0.25}}}}
    local sb={activeEffect={grantedEffect={id="B"},srcInstance={skillPart=2}},skillFlags={}}
    local actor={mainSkill=sa,activeSkillList={sa,sb},output={Str=2000},modDB=db,
        itemList={["Boots"]=boots,["Weapon 2"]=weapon,["Ring 1"]=ring1,["Ring 2"]=ring2}}
    local env={mode="CALCULATOR",mode_effective=true,player=actor,
        aiReferenceRingCopy={reflector=ring2,partner=ring1,slot="Ring 2",count=3}}
    local native=M.capture(env,g,function(s) return s==sa and a.key or b.key end)
    check(native.strength==2000 and #native.ids==2)
    check(#native.rows==5 and native.rows[1].slot=="Ring 1")
    check(native.rows[3].kind=="chaos_max_per_str" and native.rows[3].divisor==80 and native.rows[3].itemId==8)
    check(native.rows[4].kind=="convert_physical" and native.rows[4].value==50 and native.rows[5].kind=="gain_physical" and native.rows[5].value==25)
    check(#native.links==1 and native.links[1].itemId==10 and native.links[1].partnerId==9)
    check(M.validate(M.finish(native,{b,a},g,m),g,m))
    -- Exercise exactly the previously untested native flag-filter path.
    local oldTabulate=list.Tabulate
    function list:Flag(_,name) return name=="SpellDamageAppliesToAttacks" end
    function list:Tabulate(typ,cfg,name)
        if typ=="FLAG" and name=="IronWill" then return {{value=true,mod={source="Tree"}}}
        elseif typ=="FLAG" and name=="SpellDamageAppliesToAttacks" then return {{value=true,mod={source="Helmet"}}}
        elseif typ=="MAX" and name=="ImprovedSpellDamageAppliesToAttacks" then return {{value=150,mod={source="Helmet"}}}
        elseif typ=="INC" and name=="Damage" then
            return {{value=900,mod={source="Strength",flags=4}},{value=600,mod={source="Strength",flags=8}},
                {value=100,mod={source="Other",flags=4}}}
        end
        return oldTabulate(self,typ,cfg,name)
    end
    local function capture(uuid) return M.capture(env,g,uuid or function(s) return s==sa and a.key or b.key end,4) end
    local full=capture()
    check(#full.issues==0)
    local transfer=0
    for _,e in ipairs(full.rows) do if e.kind=="strength_attack_transfer" then transfer=transfer+1;assert(e.value==900 and e.itemId==0) end end
    check(transfer==1)
    check(M.validate(M.finish(full,{b,a},g,m),g,m))
    local transferTabulate=list.Tabulate
    function list:Tabulate(typ,cfg,name)
        if typ=="MAX" then error("private error must never enter receipt") end
        return transferTabulate(self,typ,cfg,name)
    end
    local isolated=M.finish(capture(),{b,a},g,m)
    check(M.validate(isolated,g,m) and #isolated.issues==1 and isolated.issues[1]=="attack_transfer")
    check(#isolated.rows==5 and #isolated.links==1 and M.summary(isolated).resolved==2)
    check(M.summary(isolated).issues=="attack_transfer")
    isolated.issues[2]="private";check(not M.validate(isolated,g,m));isolated.issues[2]=nil
    isolated.rows[#isolated.rows+1]={kind="iron_will",scope="main",value=1,divisor=0,slot="",itemId=0}
    check(not M.validate(isolated,g,m));isolated.rows[#isolated.rows]=nil
    list.Tabulate=transferTabulate
    local noIdentity=M.finish(capture(function() error("private identity") end),{b,a},g,m)
    check(M.validate(noIdentity,g,m) and noIdentity.issues[1]=="skill_identity" and noIdentity.issues[2]=="resource_identity"
        and M.summary(noIdentity).resolved==0 and #noIdentity.rows>5)
    local noRows=M.finish(full,nil,g,m)
    check(M.validate(noRows,g,m) and noRows.issues[1]=="resource_identity" and #noRows.links==1)
    noRows.issues={};check(not M.validate(noRows,g,m))
    check(M.summary(M.unavailable("validation")).reason=="validation" and M.validate(M.unavailable("capture_context"),g,m))
    return n,n
end
return M
