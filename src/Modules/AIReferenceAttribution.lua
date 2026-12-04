-- Exact native source identities, no name or value based matching.
-- All source strings remain process-local; only typed identities leave capture.
local M={}
local function add(map,source,identity)
    if type(source)~="string" or source=="" then return end
    if map[source]~=nil then map[source]=false else map[source]=identity end
end
local function nativeItem(item,id)
    return type(item)=="table" and type(item.modSource)=="string"
        and id>0 and tonumber(item.modSource:match("^Item:(%d+):"))==id
        and (item.id==nil or item.id==id)
end
function M.index(build,env,g,td)
    local map={}
    add(map,"Base",{kind="base",id=0})
    local actor=assert(env.player)
    for _,e in ipairs(g.items) do
        local item=actor.itemList[e.slot]
        if nativeItem(item,e.itemId) then add(map,item.modSource,{kind="equipment",id=e.itemId,slot=e.slot}) end
    end
    if td and td.status=="partial" then
        for _,n in ipairs(td.nodes) do
            local native=env.allocNodes and env.allocNodes[n.id]
            if native and native.id==n.id then add(map,"Tree:"..n.id,{kind="tree",id=n.id}) end
        end
        local jewels={}
        for _,j in ipairs(td.jewels) do jewels[j.socket]=j.itemId end
        for _,slot in ipairs(build and build.itemsTab and build.itemsTab.orderedSlots or {}) do
            local id=slot.nodeId and jewels[slot.nodeId]
            local item=actor.itemList[slot.slotName]
            if id and nativeItem(item,id) and item.type=="Jewel"
                and not (item.jewelData and item.jewelData.limitDisabled) then
                add(map,item.modSource,{kind="jewel",id=slot.nodeId})
            end
        end
    end
    return map
end
function M.resolve(map,source)
    local v=type(source)=="string" and map[source]
    return v or nil
end
-- Alternative exact row shape is accepted only for a known non-equipment source.
-- The independent validated tree/jewel inventory is the reference namespace.
function M.validExtra(kind,id,td)
    if type(id)~="number" or id%1~=0 or id<0 or id>1000000000 then return false end
    if kind=="base" then return id==0 end
    if id==0 or not td or td.status~="partial" then return false end
    if kind=="tree" then
        for _,n in ipairs(td.nodes) do if n.id==id then return true end end
    elseif kind=="jewel" then
        for _,j in ipairs(td.jewels) do if j.socket==id then return true end end
    end
    return false
end
function M.fixture()
    local count=0
    local function check(v) assert(v,"source attribution fixture "..(count+1));count=count+1 end
    local weapon={modSource="Item:7:fixture",id=7}
    local j={modSource="Item:9:fixture",id=9,type="Jewel",jewelData={}}
    local env={player={itemList={["Weapon 2"]=weapon,["Jewel 3"]=j}},allocNodes={[2]={id=2},[3]={id=3}}}
    local build={itemsTab={orderedSlots={{slotName="Jewel 3",nodeId=3}}}}
    local g={items={{slot="Weapon 2",itemId=7}}}
    local td={status="partial",nodes={{id=2},{id=3}},jewels={{socket=3,itemId=9}}}
    local function index() return M.index(build,env,g,td) end
    local v=index()
    check(M.resolve(v,"Base").kind=="base")
    check(M.resolve(v,weapon.modSource).slot=="Weapon 2")
    check(M.resolve(v,"Tree:2").id==2 and M.resolve(v,"Tree:2").kind=="tree")
    check(M.resolve(v,j.modSource).id==3 and M.resolve(v,j.modSource).kind=="jewel")
    check(not M.resolve(v,"Tree:002") and not M.resolve(v,"Tree:2:extra") and not M.resolve(v,"Item:9:other"))
    check(not M.resolve(v,"Tree:99") and not M.resolve(v,"private"))
    check(M.validExtra("tree",2,td) and M.validExtra("jewel",3,td) and M.validExtra("base",0,td))
    check(not M.validExtra("tree",9,td) and not M.validExtra("jewel",9,td) and not M.validExtra("base",2,td))
    check(not M.validExtra("tree",2,nil) and not M.validExtra("jewel",3,{status="unavailable"}))
    check(not M.validExtra("equipment",7,td) and not M.validExtra("tree",2.5,td))
    env.allocNodes[2]=nil;check(not M.resolve(index(),"Tree:2"));env.allocNodes[2]={id=2}
    j.jewelData.limitDisabled=true;check(not M.resolve(index(),j.modSource));j.jewelData.limitDisabled=nil
    j.id=8;check(not M.resolve(index(),j.modSource));j.id=9
    j.id=7;j.modSource=weapon.modSource;td.jewels[1].itemId=7
    check(not M.resolve(index(),weapon.modSource))
    return count,count
end
-- Integration fixture runs the real capture/finish/validation functions with
-- controlled native query shapes. It is separate from the original 36 checks.
function M.integrationFixture()
    local count=0
    local function check(v) assert(v,"attribution integration fixture "..(count+1));count=count+1 end
    local scaling=require("Modules.AIReferenceScaling")
    local ring={modSource="Item:7:fixture",id=7}
    local jewel={modSource="Item:9:fixture",type="Jewel",jewelData={}}
    local g={items={{slot="Ring 1",itemId=7}},skills={{id="A",part=1,main=1,state="selected"}}}
    local td={status="partial",nodes={{id=2},{id=3}},jewels={{socket=3,itemId=9}}}
    local db={}
    function db:Tabulate(typ,cfg,name)
        if typ=="BASE" and name=="Str" then return {
            {value=10,mod={source="Base"}},{value=20,mod={source="Tree:2"}},
            {value=30,mod={source=jewel.modSource}},{value=40,mod={source=ring.modSource}},
            {value=50,mod={source="private"}}} end
        return {}
    end
    local list={}
    function list:Flag() return false end
    function list:Tabulate() return {} end
    local skill={activeEffect={grantedEffect={id="A"},srcInstance={skillPart=1}},
        skillFlags={},skillModList=list,skillCfg={}}
    local actor={mainSkill=skill,activeSkillList={skill},output={Str=150},modDB=db,
        itemList={["Ring 1"]=ring,["Jewel 3"]=jewel}}
    local env={mode="CALCULATOR",mode_effective=true,player=actor,allocNodes={[2]={id=2},[3]={id=3}}}
    local build={itemsTab={orderedSlots={{slotName="Jewel 3",nodeId=3}}}}
    local m={complete=1,rows={{main=1,manaException=0,sourceSlot=0}}}
    local native=scaling.capture(env,g,function() return "fixture" end,nil,build,td)
    local v=scaling.finish(native,native.ids,g,m)
    check(#v.rows==5 and #v.issues==0 and scaling.validate(v,g,m,td))
    check(v.rows[1].sourceKind=="base" and v.rows[1].sourceId==0)
    check(v.rows[2].sourceKind=="tree" and v.rows[2].sourceId==2)
    check(v.rows[3].sourceKind=="jewel" and v.rows[3].sourceId==3)
    check(v.rows[4].slot=="Ring 1" and v.rows[4].itemId==7 and v.rows[4].sourceKind==nil)
    check(v.rows[5].slot=="" and v.rows[5].sourceKind==nil)
    check(not scaling.validate(v,g,m,nil))
    v.rows[3].sourceId=9;check(not scaling.validate(v,g,m,td));v.rows[3].sourceId=3
    v.rows[2].slot="Ring 1";v.rows[2].itemId=7;check(not scaling.validate(v,g,m,td))
    return count,count
end
return M
