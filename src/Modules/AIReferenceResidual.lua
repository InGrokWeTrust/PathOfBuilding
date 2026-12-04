-- Resolve remaining configured relationships without changing native mechanics.
-- Only exact native source identities leave this module.
local M={}
local attribution=require("Modules.AIReferenceAttribution")
local function int(v,l,h) return type(v)=="number" and v%1==0 and v>=l and v<=h end
local function fields(v,keys)
    if type(v)~="table" then return false end
    for k in pairs(v) do if not keys[k] then return false end end
    for k in pairs(keys) do if v[k]==nil then return false end end
    return true
end
local function array(v,cap)
    if type(v)~="table" or #v>cap then return false end
    local n=0;for k in pairs(v) do if not int(k,1,#v) then return false end;n=n+1 end
    return n==#v
end
local function expected(td,c)
    local rows,pairs={},{}
    for _,e in ipairs(c.relationships) do if e.kind=="forbidden_pair" then pairs[e.node]=true end end
    if td.status=="partial" then
        for _,n in ipairs(td.nodes) do
            if n.granted==1 and not pairs[n.id] then rows[#rows+1]={kind="grant",target=n.id,flag=""} end
        end
    end
    for _,e in ipairs(c.auras) do
        for _,p in ipairs({{"disableFlag","DisableSkill"},{"enableFlag","EnableSkill"}}) do
            if e[p[1]]==1 then rows[#rows+1]={kind="aura",target=e.skill,flag=p[2]} end
        end
    end
    return rows
end
local function key(e) return e.kind..":"..e.target..":"..e.flag end
local function sourceKey(e) return e.kind..":"..e.slot..":"..e.id end
function M.capture(build,env,g,td,c)
    local map=attribution.index(build,env,g,td)
    local rows=expected(td,c)
    assert(#rows<=128)
    local total=0
    for _,row in ipairs(rows) do
        local raw={}
        if row.kind=="grant" then
            local recorded=env.aiReferenceOrdinaryGrants and env.aiReferenceOrdinaryGrants[row.target]
            if type(recorded)=="table" then raw=recorded end
        else
            local skill=assert(env.player.activeSkillList[row.target])
            assert(skill.activeEffect.grantedEffect.id==g.skills[row.target].id)
            for _,entry in ipairs(skill.skillModList:Tabulate("FLAG",skill.skillCfg,row.flag)) do
                if entry.value==true then raw[#raw+1]=entry.mod and entry.mod.source or false end
            end
        end
        assert(#raw<=256)
        local seen,unmatched={},0
        row.sources={}
        for _,source in ipairs(raw) do
            local v=attribution.resolve(map,source)
            if v and v.kind~="base" then
                local e={kind=v.kind,id=v.id,slot=v.slot or ""}
                local k=sourceKey(e)
                if not seen[k] then row.sources[#row.sources+1]=e;seen[k]=true end
            else unmatched=unmatched+1 end
        end
        total=total+#row.sources
        assert(#row.sources<=64 and total<=512)
        table.sort(row.sources,function(a,b)return sourceKey(a)<sourceKey(b)end)
        row.unmatched=#raw==0 and 1 or unmatched
    end
    return rows
end
function M.validate(rows,g,td,c)
    if not array(rows,128) then return false end
    local want,seen,items={},{},{}
    for _,e in ipairs(expected(td,c)) do want[key(e)]=true end
    for _,e in ipairs(g.items) do items[e.slot]=e.itemId end
    local total=0
    for _,row in ipairs(rows) do
        if not fields(row,{kind=true,target=true,flag=true,sources=true,unmatched=true})
            or (row.kind~="grant" and row.kind~="aura") or not int(row.target,1,1000000000)
            or type(row.flag)~="string" or not array(row.sources,64) or not int(row.unmatched,0,256)
            or (#row.sources==0 and row.unmatched==0) then return false end
        total=total+#row.sources;if total>512 then return false end
        local k=key(row);if not want[k] or seen[k] then return false end;seen[k]=true
        local unique={}
        for _,e in ipairs(row.sources) do
            if not fields(e,{kind=true,id=true,slot=true}) or not int(e.id,1,1000000000) or type(e.slot)~="string" then return false end
            if e.kind=="equipment" then
                if items[e.slot]~=e.id then return false end
            elseif e.kind=="tree" or e.kind=="jewel" then
                if e.slot~="" or not attribution.validExtra(e.kind,e.id,td) then return false end
                -- A granted passive cannot establish itself as its own source.
                if row.kind=="grant" and e.kind=="tree" and e.id==row.target then return false end
            else return false end
            local k=sourceKey(e);if unique[k] then return false end;unique[k]=true
        end
    end
    for k in pairs(want) do if not seen[k] then return false end end
    return true
end
-- Explicit readiness for investigation, never for replacement or export.
function M.readiness(summary,sections)
    local s=summary
    if not s or s.status~="partial" or not sections then return "unavailable" end
    if s.conflicts>0 or s.unknown>0 or s.gaps>0 then return "review_required" end
    if s.unattributedRows>0 then return "conditional_analysis" end
    return "configured_analysis"
end
function M.fixture()
    local n=0
    local function check(x) assert(x,"residual fixture "..(n+1));n=n+1 end
    local g={items={{slot="Amulet",itemId=7}},skills={{id="Aura",part=1}}}
    local td={status="partial",nodes={{id=2,granted=1},{id=3,granted=0}},jewels={{socket=3,itemId=9}}}
    local c={relationships={},auras={{skill=1,disableFlag=0,enableFlag=1}}}
    local am={modSource="Item:7:fixture",id=7}
    local j={modSource="Item:9:fixture",id=9,type="Jewel",jewelData={}}
    local db={}
    function db:Tabulate(typ,cfg,name)
        assert(typ=="FLAG" and name=="EnableSkill")
        return {{value=true,mod={source=j.modSource}},{value=false,mod={source="private"}}}
    end
    local env={player={itemList={Amulet=am,["Jewel 3"]=j},activeSkillList={{activeEffect={grantedEffect={id="Aura"}},skillModList=db,skillCfg={}}}},
        allocNodes={[2]={id=2},[3]={id=3}},aiReferenceOrdinaryGrants={[2]={am.modSource}}}
    local build={itemsTab={orderedSlots={{slotName="Jewel 3",nodeId=3}}}}
    local function capture() return M.capture(build,env,g,td,c) end
    local v=capture()
    check(M.validate(v,g,td,c) and #v==2)
    check(v[1].sources[1].kind=="equipment" and v[1].unmatched==0)
    check(v[2].sources[1].kind=="jewel" and v[2].unmatched==0)
    env.aiReferenceOrdinaryGrants[2]={am.modSource,"private",am.modSource}
    v=capture();check(M.validate(v,g,td,c) and #v[1].sources==1 and v[1].unmatched==1)
    env.aiReferenceOrdinaryGrants=nil;v=capture();check(M.validate(v,g,td,c) and #v[1].sources==0 and v[1].unmatched==1)
    v[1].unmatched=0;check(not M.validate(v,g,td,c))
    v=capture();v[2].sources[1].id=9;check(not M.validate(v,g,td,c))
    v=capture();v[2].flag="DisableSkill";check(not M.validate(v,g,td,c))
    v=capture();v[2]=nil;check(not M.validate(v,g,td,c))
    v=capture();v[3]=v[1];check(not M.validate(v,g,td,c))
    v=capture();v[1].sources={{kind="tree",id=2,slot=""}};check(not M.validate(v,g,td,c))
    v=capture();v[2].sources[2]=v[2].sources[1];check(not M.validate(v,g,td,c))
    v=capture();v[1].raw="private";check(not M.validate(v,g,td,c))
    c.relationships={{kind="forbidden_pair",node=2}};v=capture();check(M.validate(v,g,td,c) and #v==1)
    local s={status="partial",conflicts=0,unknown=0,gaps=0,unattributedRows=26}
    check(M.readiness(s,true)=="conditional_analysis")
    s.gaps=1;check(M.readiness(s,true)=="review_required");s.gaps=0
    s.unattributedRows=0;check(M.readiness(s,true)=="configured_analysis")
    check(M.readiness(s,false)=="unavailable")
    return n,n
end
return M
