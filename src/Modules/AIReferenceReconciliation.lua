-- Reference-only projection of an already validated private dependency receipt.
-- No transport schema change, native formula change, approval, or edit.
local M={}
local function key(...) local a={...};for i,x in ipairs(a) do a[i]=tostring(x) end;return table.concat(a,":") end
local function item(slot,id) return key("equipment",slot,id) end
local function skill(i,s) return key("skill",i,s.id,s.part) end
local function node(id) return key("node",id) end
local function jewel(socket,id) return key("jewel",socket,id) end
local function evidence(section,i) return key(section,i) end
local function usable(v) return type(v)=="table" and v.status=="partial" end
local function project(v)
    assert(v.status=="captured")
    local g,x,t,c=v.graph,v.expansion,v.treeDefence,v.conditions
    local out={version=1,coverage="partial",uptime="unverified",entities={},edges={},gaps={},socketDiagnostics={}}
    local known,seen,items,skills,jewels,clusters,conquests,grants={},{},{},{},{},{},{},{}
    local function entity(id,kind)
        if known[id] then assert(known[id]==kind);return id end
        assert(#out.entities<4096)
        known[id]=kind;out.entities[#out.entities+1]={id=id,kind=kind};return id
    end
    local function gap(id)
        assert(#out.gaps<2048);out.gaps[#out.gaps+1]=id
    end
    local function edge(id,kind,sources,target,state,level,refs,roles)
        assert(not seen[id] and known[target] and #out.edges<4096 and #refs>0)
        local unique={}
        for _,source in ipairs(sources) do assert(known[source] and not unique[source]);unique[source]=true end
        seen[id]=true
        out.edges[#out.edges+1]={id=id,kind=kind,sources=sources,target=target,state=state,
            evidenceLevel=level,evidence=refs,roles=roles or {}}
    end
    local function section(name,v)
        if not usable(v) then gap(name..":unavailable");return false end
        for _,issue in ipairs(v.issues) do gap(key(name,issue)) end
        return true
    end
    local sx,st,sc=section("scaling",x),section("treeDefence",t),section("conditions",c)
    local function subsystem(id) return entity(key("subsystem",id),"subsystem") end
    local manaPool=subsystem("Mana")
    for _,e in ipairs(g.items) do
        items[e.slot]=entity(item(e.slot,e.itemId),"equipment")
        if e.itemId==0 then gap(key("equipment_identity",e.slot)) end
    end
    for i,s in ipairs(g.skills) do
        skills[i]=entity(skill(i,s),"skill")
        for j,fx in ipairs(s.effects) do
            local id=entity(key(skills[i],"effect",j,fx.id),"effect")
            edge(key("effect_membership",i,j),"effect_membership",{id},skills[i],
                s.state=="disabled" and "disabled" or "observed","native_inventory",{evidence("graph.skills",i)},{"membership"})
        end
    end
    if st then
        for _,n in ipairs(t.nodes) do
            local id=entity(node(n.id),"passive")
            if n.mastery>0 then
                local src=entity(key(id,"mastery",n.mastery),"mastery")
                edge(key("mastery",n.id),"selected_mastery",{src},id,"observed","native_inventory",{key("tree.node",n.id)},{"membership"})
            end
            for _,kind in ipairs({"tattoo","runegraft"}) do
                if n[kind]==1 then
                    local src=entity(key(id,kind),kind)
                    edge(key(kind,n.id),"node_override",{src},id,"observed","native_inventory",{key("tree.node",n.id)},{"membership"})
                end
            end
        end
        for _,j in ipairs(t.jewels) do
            local id=entity(jewel(j.socket,j.itemId),"jewel")
            jewels[j.socket]=id
            if known[node(j.socket)] then
                edge(key("jewel_socket",j.socket),"socketed_jewel",{id},node(j.socket),"observed","native_inventory",{key("tree.jewel",j.socket)},{"membership"})
            else gap(key("jewel_socket",j.socket)) end
        end
    end
    local function source(slot)
        return slot~="" and {assert(items[slot])} or {}
    end
    for i,e in ipairs(g.edges) do
        local refs={evidence("graph.edges",i)}
        if e.kind=="mana_exception" then
            local state,slot,role=e.state,e.slot,e.role
            local independent=sx and x.resources[e.skill]
            local level="native_inventory"
            if independent then
                refs[#refs+1]=evidence("expansion.resources",e.skill)
                if independent.row>0 then refs[#refs+1]=evidence("mechanics.rows",independent.row) end
                if independent.state~="unresolved" then
                    if state~="unresolved" and (state~=independent.state or slot~=independent.slot or e.itemId~=independent.itemId or role~=independent.role) then
                        state,slot,role="conflict","","unknown"
                    else
                        if state=="unresolved" then level="reconciled_native" end
                        state,slot,role=independent.state,independent.slot,independent.role
                        if e.state~="unresolved" then level="corroborated_native" end
                    end
                else gap(key("independent_mana",e.skill)) end
            else gap(key("independent_mana",e.skill)) end
            local roles={}
            if state=="applied" then
                roles={"observed_application","conditional_requirement"}
                if role=="build_enabling_provisional" and independent and independent.state=="applied" then
                    roles[#roles+1]="build_enabling_provisional"
                end
            end
            edge(key("mana",e.skill),"mana_exception",source(slot),skills[e.skill],state,level,refs,roles)
        else
            local fx=g.skills[e.skill].effects[e.effect]
            local target=key(skills[e.skill],"effect",e.effect,fx.id)
            local src={}
            if e.slot~="" then
                local id=entity(key(assert(items[e.slot]),"socket",e.position),"socket")
                src={id}
                local membership=key("socket_membership",id)
                if not seen[membership] then
                    edge(membership,"socket_membership",{assert(items[e.slot])},id,"observed","native_inventory",refs,{"membership"})
                end
            end
            edge(key("socket_quality",e.skill,e.effect),"socket_quality",src,target,e.state,"native_inventory",refs,
                e.state=="applied" and {"observed_application"} or {})
            if e.state=="unresolved" then
                out.socketDiagnostics[#out.socketDiagnostics+1]={skill=e.skill,effect=e.effect,reason=e.reason or "not_recorded"}
            end
        end
    end
    if sx then
        for i,e in ipairs(x.rows) do
            local src=source(e.slot)
            local kind,level="scaling_evidence","native_evaluated"
            if e.sourceKind=="tree" then src={node(e.sourceId)}
            elseif e.sourceKind=="jewel" then src={assert(jewels[e.sourceId])}
            elseif e.sourceKind=="base" then
                assert(e.sourceId==0);src={subsystem("native_base")};level="native_base"
            elseif e.sourceKind~=nil then error("invalid attribution") end
            if e.kind=="strength_attack_transfer" or e.kind:match("^convert_") or e.kind:match("^gain_") then
                assert(#src==0)
                kind,level="scaling_aggregate","derived_aggregate"
                if e.kind=="strength_attack_transfer" then src={subsystem("Strength")} end
            end
            edge(evidence("scaling",i),kind,src,subsystem(key("scaling",e.scope,e.kind)),
                "observed",level,{evidence("expansion.rows",i)},{"scaling"})
        end
        for i,e in ipairs(x.links) do
            -- Reflector depends on reflected partner; no causal DPS claim.
            edge(evidence("ring_copy",i),"ring_reflection",{assert(items[e.partnerSlot])},assert(items[e.slot]),
                "observed","native_relationship",{evidence("expansion.links",i)},{"cross_item_dependency"})
        end
        edge("strength_total","strength_total",{},subsystem("Strength"),"observed","derived_aggregate",{"expansion.strength"},{})
    end
    if st then
        for i,e in ipairs(t.modifiers) do
            local src,level={},"native_evaluated"
            if e.source=="equipment" then src=source(e.slot)
            elseif e.source=="tree" then src={node(e.id)}
            elseif e.source=="jewel" then src={assert(jewels[e.id])}
            elseif e.source=="base" then assert(e.id==0);src={subsystem("native_base")};level="native_base" end
            edge(evidence("defence_modifier",i),"defence_evidence",src,subsystem(key("defence",e.kind,e.type)),
                "observed",level,{evidence("treeDefence.modifiers",i)},{"defensive_scaling"})
        end
        for i,e in ipairs(t.defence) do
            edge(evidence("defence_total",i),"defence_total",{},subsystem(key("defence_total",e.kind)),
                "observed","derived_aggregate",{evidence("treeDefence.defence",i)},{})
        end
        for i,e in ipairs(t.shifts) do
            edge(evidence("damage_shift",i),"damage_shift",{},subsystem(key("damage_shift",e.mode,e.from,e.to)),
                "observed","derived_aggregate",{evidence("treeDefence.shifts",i)},{})
        end
    end
    if sc then
        for i,e in ipairs(c.relationships) do
            local src={assert(jewels[e.socket])}
            local roles={"cross_system_dependency"}
            if e.kind=="cluster_parent" then clusters[e.node]=true
            elseif e.kind=="conquest_identity" then conquests[e.node]=true
            elseif e.kind=="forbidden_pair" then
                grants[e.node]=true;src[#src+1]=assert(jewels[e.partner]);roles[#roles+1]="cross_item_dependency"
            end
            edge(evidence("relationship",i),e.kind,src,node(e.node),"observed","native_relationship",
                {evidence("conditions.relationships",i)},roles)
        end
        for i,e in ipairs(c.auras) do
            edge(evidence("aura",i),"aura_self_merge",{skills[e.skill]},subsystem("self_aura"),
                e.disabled==1 and "disabled" or e.selfMerged==1 and "observed" or "unresolved",
                "native_evaluated",{evidence("conditions.auras",i)},e.selfMerged==1 and {"observed_application"} or {})
            if e.disableFlag==1 or e.enableFlag==1 then gap(key("aura_flag_source",e.skill)) end
        end
        for i,e in ipairs(c.reservation) do
            edge(evidence("reservation",i),"reservation",{skills[e.skill]},subsystem(e.pool),
                "observed","native_evaluated",{evidence("conditions.reservation",i)},{"resource_accounting"})
        end
        for i,e in ipairs(c.pools) do
            edge(evidence("pool",i),"resource_pool",{},subsystem(e.pool),"observed","derived_aggregate",{evidence("conditions.pools",i)},{})
        end
        for i,e in ipairs(c.flasks) do
            local id=entity(key("flask",e.slot,e.itemId),"flask")
            edge(evidence("flask",i),"configured_flask",{id},subsystem("flask_effect"),
                e.evaluated==1 and "observed" or "unresolved","native_evaluated",{evidence("conditions.flasks",i)},{"configured_condition"})
        end
        for i,e in ipairs(c.conditions) do
            local id=entity(key("condition",e.actor,e.kind),"condition")
            edge(evidence("condition",i),"configured_condition",{id},subsystem(key("conditions",e.actor)),
                e.active==1 and "observed" or "absent","configured_observation",{evidence("conditions.conditions",i)},{"configured_condition"})
        end
        for i,e in ipairs(c.stats) do
            edge(evidence("condition_stat",i),"condition_stat",{},subsystem(key("condition_stat",e.kind)),
                "observed","derived_aggregate",{evidence("conditions.stats",i)},{})
        end
    end
    if st then
        for _,n in ipairs(t.nodes) do
            if n.clusterSocket>0 and not clusters[n.id] then gap(key("cluster_parent",n.id)) end
            if n.conquered==1 and not conquests[n.id] then gap(key("conquest_identity",n.id)) end
            if n.granted==1 and not grants[n.id] then gap(key("grant_source",n.id)) end
        end
    end
    return out
end
function M.build(v)
    local ok,result=pcall(project,v)
    if not ok then return nil end
    return result
end
function M.summary(v)
    if not v then return {status="unavailable"} end
    local s={status="partial",entities=#v.entities,edges=#v.edges,gaps=#v.gaps,unknown=0,conflicts=0,
        reconciledMana=0,appliedMana=0,provisional=0,unattributedRows=0,observedRows=0,
        attributedRows=0,baseRows=0,aggregateRows=0,socketUnknowns=#v.socketDiagnostics,grantGaps=0,auraGaps=0,socketReasons={}}
    for _,d in ipairs(v.socketDiagnostics) do s.socketReasons[d.reason]=(s.socketReasons[d.reason] or 0)+1 end
    for _,id in ipairs(v.gaps) do
        if id:match("^grant_source:") then s.grantGaps=s.grantGaps+1 end
        if id:match("^aura_flag_source:") then s.auraGaps=s.auraGaps+1 end
    end
    for _,e in ipairs(v.edges) do
        if e.state=="unresolved" then s.unknown=s.unknown+1 end
        if e.state=="conflict" then s.conflicts=s.conflicts+1 end
        if e.kind=="mana_exception" then
            if e.evidenceLevel=="reconciled_native" then s.reconciledMana=s.reconciledMana+1 end
            if e.state=="applied" then s.appliedMana=s.appliedMana+1 end
        end
        if e.kind=="scaling_evidence" or e.kind=="defence_evidence" or e.kind=="scaling_aggregate" then
            s.observedRows=s.observedRows+1
            if e.evidenceLevel=="derived_aggregate" then s.aggregateRows=s.aggregateRows+1
            elseif e.evidenceLevel=="native_base" then s.baseRows=s.baseRows+1
            elseif #e.sources==0 then s.unattributedRows=s.unattributedRows+1
            else s.attributedRows=s.attributedRows+1 end
        end
        for _,role in ipairs(e.roles) do if role=="build_enabling_provisional" then s.provisional=s.provisional+1 end end
    end
    return s
end
-- Synthetic projection fixture; real receipts are validated before association.
function M.fixture()
    local count=0
    local function check(v) assert(v,"reconciliation fixture "..(count+1));count=count+1 end
    local absent={status="unavailable"}
    local function scenario()
        return {status="captured",graph={items={{slot="Weapon 2",itemId=7}},skills={
            {id="A",part=1,state="selected",effects={{id="A"}}},
            {id="B",part=1,state="selected",effects={{id="B"}}}},edges={
            {kind="mana_exception",skill=1,state="applied",slot="Weapon 2",itemId=7,role="build_enabling_provisional"},
            {kind="mana_exception",skill=2,state="unresolved",slot="",itemId=0,role="unknown"},
            {kind="socket_quality",skill=2,effect=1,state="unresolved",slot="",position=0}}},
            expansion={status="partial",issues={},rows={},links={},resources={
            {skill=1,row=1,state="applied",slot="Weapon 2",itemId=7,role="build_enabling_provisional"},
            {skill=2,row=2,state="applied",slot="Weapon 2",itemId=7,role="unknown"}}},treeDefence=absent,conditions=absent}
    end
    local v=scenario();local p=M.build(v);local s=M.summary(p)
    check(s.status=="partial" and p.uptime=="unverified")
    check(s.appliedMana==2 and s.reconciledMana==1 and s.provisional==1)
    check(s.unknown==1 and s.conflicts==0 and s.gaps==2)
    check(v.graph.edges[2].state=="unresolved")
    v.expansion.resources[1].role="unknown";s=M.summary(M.build(v));check(s.conflicts==1 and s.provisional==0)
    v=scenario();v.expansion=absent;s=M.summary(M.build(v));check(s.appliedMana==1 and s.provisional==0 and s.unknown==2)
    v=scenario();v.graph.edges[3]=v.graph.edges[2];check(M.build(v)==nil)
    v=scenario();v.expansion.resources[2].slot="Weapon 1";check(M.build(v)==nil)
    v=scenario();v.treeDefence={status="partial",issues={},nodes={{id=1,mastery=0,tattoo=0,runegraft=0,clusterSocket=0,conquered=0,granted=1}},jewels={},modifiers={},defence={},shifts={}}
    s=M.summary(M.build(v));check(s.gaps==2)
    check(M.summary(nil).status=="unavailable")
    v=scenario()
    v.treeDefence={status="partial",issues={},nodes={{id=3,mastery=0,tattoo=0,runegraft=0,clusterSocket=0,conquered=0,granted=0}},
        jewels={{socket=3,itemId=9}},modifiers={{source="base",id=0,slot="",kind="FireResistMax",type="BASE"}},defence={},shifts={}}
    v.expansion.rows={
        {kind="strength_flat",scope="actor",slot="",sourceKind="tree",sourceId=3},
        {kind="strength_inc",scope="actor",slot="",sourceKind="jewel",sourceId=3},
        {kind="strength_flat",scope="actor",slot="",sourceKind="base",sourceId=0},
        {kind="strength_attack_transfer",scope="main",slot=""},
        {kind="gain_physical",scope="main",slot=""},
        {kind="strength_flat",scope="actor",slot=""}}
    v.graph.edges[3].reason="gem_config_missing"
    p=M.build(v);s=M.summary(p)
    check(s.observedRows==7 and s.attributedRows==2 and s.baseRows==2 and s.aggregateRows==2 and s.unattributedRows==1)
    check(s.socketUnknowns==1 and s.socketReasons.gem_config_missing==1 and s.unknown==1)
    check(s.grantGaps==0 and s.auraGaps==0)
    v.expansion.rows[1].sourceId=99;check(M.build(v)==nil);v.expansion.rows[1].sourceId=3
    v.expansion.rows[2].sourceId=99;check(M.build(v)==nil);v.expansion.rows[2].sourceId=3
    v.expansion.rows[4].sourceKind="base";v.expansion.rows[4].sourceId=0;check(M.build(v)==nil)
    return count,count
end
return M
