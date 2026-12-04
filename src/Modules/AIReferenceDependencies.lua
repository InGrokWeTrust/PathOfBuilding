-- Stage 4.5: bounded native dependency inventory foundation.
-- Read only; never a compatibility gate, price estimate or uptime proof.
local M = {}
local slots = {"Weapon 1", "Weapon 2", "Helmet", "Body Armour", "Gloves", "Boots",
    "Amulet", "Ring 1", "Ring 2", "Ring 3", "Belt"}
local slotSet = {}
for _, slot in ipairs(slots) do slotSet[slot] = true end
local registry = {mana_exception = "MeleeAttacksUsableWithoutMana", socket_quality = "MatchingSocketQualityBonus"}
local socketReasons={mapping_unavailable=true,position_unmatched=true,source_disabled=true,item_unmatched=true,
    socket_missing=true,gem_config_missing=true,gem_colour_unknown=true,bonus_unavailable=true,
    native_quality_missing=true,quality_mismatch=true,non_gem_zero=true}
local function integer(v, lo, hi)
    return type(v) == "number" and v % 1 == 0 and v >= lo and v <= hi
end
local function finite(v)
    return type(v) == "number" and v >= 0 and v < 1e12
end
local function token(v)
    return type(v) == "string" and #v <= 160 and v:match("^[%w_%-]+$") ~= nil
end
local function itemID(item)
    if type(item) ~= "table" or type(item.modSource) ~= "string" then return nil end
    local id = tonumber(item.modSource:match("^Item:(%d+):"))
    if integer(id, 1, 1000000) and (item.id == nil or item.id == id) then return id end
end
local function positionMap(env)
    local groups = env.override and env.override.aiSkillGroups
    if type(groups) ~= "table" or #groups > 100 then return nil end
    local map, offsets = {}, {}
    for g, group in ipairs(groups) do
        if type(group.gemList) ~= "table" or #group.gemList > 100 then return nil end
        local slot = group.slot
        if slot then
            if type(slot) ~= "string" then return nil end
            local offset = offsets[slot] or 0
            for p, gem in ipairs(group.gemList) do
                if type(gem) ~= "table" or map[gem] then return nil end
                map[gem] = {group = g, position = offset + p, slot = slot:gsub(" Swap$", ""), enabled = gem.enabled == true and group.slotEnabled ~= false and group.enabled ~= false}
            end
            offsets[slot] = offset + #group.gemList
        end
    end
    return map
end

-- Called only with the same detached EFFECTIVE native pass as the reference metrics.
-- Only the MAIN skill has a reconciled resource output here. Other skills require
-- their own independent native calculation before activation can be attributed.
function M.capture(env, resource)
    assert(type(env) == "table" and env.mode == "CALCULATOR" and env.mode_effective)
    local actor = assert(env.player)
    assert(type(actor.itemList) == "table" and type(actor.activeSkillList) == "table")
    assert(#actor.activeSkillList >= 1 and #actor.activeSkillList <= 24)
    resource = resource or require("Modules.AIResourceMechanics")
    local out = assert(actor.output)
    local result = {version = 1, coverage = "partial", uptime = "unverified", items = {}, skills = {}, edges = {}}
    local items, mainCount, positions = {}, 0, positionMap(env)
    for _, slot in ipairs(slots) do
        local item = actor.itemList[slot]
        if item then
            local id = itemID(item)
            result.items[#result.items + 1] = {slot = slot, itemId = id or 0}
            items[slot] = id
        end
    end
    local function add(kind, index, effect, state, role, slot, value, position, group, pool)
        assert(registry[kind] and #result.edges < 400)
        result.edges[#result.edges + 1] = {kind = kind, skill = index, effect = effect, state = state,
            role = role, slot = slot or "", itemId = items[slot] or 0, value = value or 0, position = position or 0, group = group or 0, pool = pool or 0}
    end
    for i, skill in ipairs(actor.activeSkillList) do
        local active = assert(skill.activeEffect)
        local id = assert(active.grantedEffect).id
        assert(token(id) and type(skill.skillFlags) == "table")
        local part = active.srcInstance and active.srcInstance.skillPart or 1
        assert(integer(part, 1, 100))
        local main = skill == actor.mainSkill
        if main then mainCount = mainCount + 1 end
        local disabled = skill.skillFlags.disable or (skill.socketGroup and skill.socketGroup.enabled == false)
        result.skills[i] = {id = id, part = part, main = main and 1 or 0, state = disabled and "disabled" or "selected", effects = {}}
        local effects = assert(skill.effectList)
        assert(#effects >= 1 and #effects <= 16 and effects[1] == active)
        for j, effect in ipairs(effects) do
            local granted = assert(effect.grantedEffect)
            assert(token(granted.id))
            result.skills[i].effects[j] = {id = granted.id, support = granted.support and 1 or 0}
            local p = positions and positions[effect.srcInstance]
            local slot = p and p.slot
            local item = slot and actor.itemList[slot]
            local sockets = item and item.sockets
            local socket = sockets and p and sockets[p.position]
            local base = effect.srcInstance and (effect.srcInstance.grantedEffect or
                (effect.srcInstance.gemData and effect.srcInstance.gemData.grantedEffect))
            local colour = base and ({"R", "G", "B"})[base.color]
            local bonus = env.data and env.data.misc and env.data.misc.MatchingSocketQualityBonus
            local q = effect.socketQuality
            local cfg = effect.gemCfg
            local resolved = not disabled and p and p.enabled and slotSet[slot] and items[slot] and socket
                and cfg and cfg.slotName == slot and colour and finite(bonus) and bonus > 0 and finite(q)
            if resolved and q == ((sockets.colourAlwaysMatches or socket.color == colour) and bonus or 0) then
                add("socket_quality", i, j, q > 0 and "applied" or "absent", "unknown", slot, q, p.position, p.group)
            else
                add("socket_quality", i, j, disabled and "disabled" or "unresolved", "unknown")
                if not disabled then
                    local reason
                    if q==0 and not cfg and effect.srcInstance and not effect.srcInstance.gemData
                        and not effect.gemData then reason="non_gem_zero"
                    elseif not positions then reason="mapping_unavailable"
                    elseif not p then reason="position_unmatched"
                    elseif not p.enabled then reason="source_disabled"
                    elseif not slotSet[slot] or not items[slot] then reason="item_unmatched"
                    elseif not socket then reason="socket_missing"
                    elseif not cfg or cfg.slotName~=slot then reason="gem_config_missing"
                    elseif not colour then reason="gem_colour_unknown"
                    elseif not finite(bonus) or bonus<=0 then reason="bonus_unavailable"
                    elseif not finite(q) then reason="native_quality_missing"
                    else reason="quality_mismatch" end
                    result.edges[#result.edges].reason=reason
                end
            end
        end
        if disabled then
            add("mana_exception", i, 0, "disabled", "unknown")
        elseif main then
            local status, hand = resource.nativeEvidence(actor, skill)
            local cost, pool = out.ManaCost, out.ManaCostPayablePool
            local slot = integer(hand, 1, 2) and slots[hand] or nil
            if status == 1 and slot and items[slot] and finite(cost) and finite(pool)
                and out.AIManaActivationException == status and out.AIManaExceptionSlot == hand then
                add("mana_exception", i, 0, "applied", cost > pool and "build_enabling_provisional" or "unknown", slot, cost, 0, 0, pool)
            elseif status == 0 and out.AIManaActivationException == 0 and out.AIManaExceptionSlot == 0 then
                add("mana_exception", i, 0, "absent", "unknown")
            else
                add("mana_exception", i, 0, "unresolved", "unknown")
            end
        else
            add("mana_exception", i, 0, "unresolved", "unknown")
        end
    end
    assert(mainCount == 1)
    return result
end

-- Validate the bounded internal graph before it can be projected into a receipt.
-- This is not yet a transport validator or a reference approval decision.
function M.validate(v)
    local function fields(t, names)
        if type(t) ~= "table" then return false end
        local n = 0
        for k in pairs(t) do if not names[k] then return false end; n = n + 1 end
        local expected = 0
        for _ in pairs(names) do expected = expected + 1 end
        return n == expected
    end
    local function array(t, limit)
        if type(t) ~= "table" or #t > limit then return false end
        local n = 0
        for k in pairs(t) do if not integer(k, 1, #t) then return false end; n = n + 1 end
        return n == #t
    end
    if not fields(v, {version=true, coverage=true, uptime=true, items=true, skills=true, edges=true})
        or v.version ~= 1 or v.coverage ~= "partial" or v.uptime ~= "unverified"
        or not array(v.items, #slots) or not array(v.skills, 24) or #v.skills < 1
        or not array(v.edges, 400) then return false end
    local items, seen, mains, expected = {}, {}, 0, 0
    for _, item in ipairs(v.items) do
        if not fields(item, {slot=true, itemId=true}) or not slotSet[item.slot] or items[item.slot] ~= nil
            or not integer(item.itemId, 0, 1000000) then return false end
        items[item.slot] = item.itemId
    end
    for _, skill in ipairs(v.skills) do
        if not fields(skill, {id=true, part=true, main=true, state=true, effects=true}) or not token(skill.id)
            or not integer(skill.part, 1, 100) or not integer(skill.main, 0, 1) or (skill.state ~= "disabled" and skill.state ~= "selected")
            or not array(skill.effects, 16) or #skill.effects < 1 then return false end
        mains = mains + skill.main
        expected = expected + #skill.effects + 1
        for j, effect in ipairs(skill.effects) do
            if not fields(effect, {id=true, support=true}) or not token(effect.id)
                or effect.support ~= (j == 1 and 0 or 1) or (j == 1 and effect.id ~= skill.id) then return false end
        end
    end
    if mains ~= 1 or #v.edges ~= expected then return false end
    for _, e in ipairs(v.edges) do
        local basic=fields(e,{kind=true,skill=true,effect=true,state=true,role=true,slot=true,itemId=true,value=true,position=true,group=true,pool=true})
        local diagnostic=fields(e,{kind=true,skill=true,effect=true,state=true,role=true,slot=true,itemId=true,value=true,position=true,group=true,pool=true,reason=true})
        if diagnostic and (e.kind~="socket_quality" or e.state~="unresolved" or not socketReasons[e.reason]) then return false end
        if (not basic and not diagnostic)
            or not registry[e.kind] or not integer(e.skill, 1, #v.skills) or not finite(e.value)
            or not integer(e.itemId, 0, 1000000) or not integer(e.position, 0, 12) or not integer(e.group, 0, 100) or not finite(e.pool) then return false end
        local skill = v.skills[e.skill]
        if e.kind == "mana_exception" and e.effect ~= 0 then return false end
        if e.kind == "socket_quality" and not integer(e.effect, 1, #skill.effects) then return false end
        local key = e.kind .. ":" .. e.skill .. ":" .. e.effect
        if seen[key] then return false end
        seen[key] = true
        if (skill.state == "disabled") ~= (e.state == "disabled") then return false end
        if e.state == "applied" or (e.state == "absent" and e.kind == "socket_quality") then
            if not slotSet[e.slot] or e.itemId == 0 or items[e.slot] ~= e.itemId then return false end
            if e.kind == "socket_quality" then
                if e.position == 0 or e.group == 0 or e.pool ~= 0 or (e.value > 0) ~= (e.state == "applied") or e.role ~= "unknown" then return false end
            elseif skill.main ~= 1 or e.position ~= 0 or e.group ~= 0 or (e.slot ~= slots[1] and e.slot ~= slots[2])
                or (e.role ~= "unknown" and e.role ~= "build_enabling_provisional")
                or ((e.role == "build_enabling_provisional") ~= (e.value > e.pool)) then return false end
        elseif e.state == "disabled" or e.state == "unresolved" or e.state == "absent" then
            if e.state == "absent" and skill.main ~= 1 then return false end
            if e.slot ~= "" or e.itemId ~= 0 or e.value ~= 0 or e.position ~= 0 or e.group ~= 0 or e.pool ~= 0 or e.role ~= "unknown" then return false end
        else return false end
    end
    return true
end

-- Standalone structural fixtures. Native PoB integration remains a separate test.
function M.fixture()
    local n = 0
    local function check(v) assert(v, 'fixture failed ' .. (n+1)); n=n+1 end
    local function scenario()
        local ag={enabled=true, skillPart=1, grantedEffect={id='AttackFixture',color=1}}
        local sg={enabled=true, grantedEffect={id='SupportFixture',color=2,support=true}}
        local spell={enabled=true,grantedEffect={id='SpellFixture',color=3}}
        local g={slot='Body Armour',enabled=true,slotEnabled=true,gemList={ag,sg}}
        local g2={slot='Helmet',enabled=true,slotEnabled=true,gemList={spell}}
        local a={srcInstance=ag,grantedEffect=ag.grantedEffect,gemCfg={slotName='Body Armour'},socketQuality=10}
        local s={srcInstance=sg,grantedEffect=sg.grantedEffect,gemCfg={slotName='Body Armour'},socketQuality=10}
        local b={srcInstance=spell,grantedEffect=spell.grantedEffect,gemCfg={slotName='Helmet'},socketQuality=0}
        local main={activeEffect=a,effectList={a,s},skillFlags={},socketGroup=g}
        local second={activeEffect=b,effectList={b},skillFlags={},socketGroup=g2}
        local items={['Weapon 2']={id=3,modSource='Item:3:fixture'},['Body Armour']={id=4,modSource='Item:4:fixture',sockets={{color='R'},{color='G'}}},['Helmet']={id=5,modSource='Item:5:fixture',sockets={{color='W'}}}}
        local actor={itemList=items,activeSkillList={main,second},mainSkill=main,output={ManaCost=73,ManaCostPayablePool=46,AIManaActivationException=1,AIManaExceptionSlot=2}}
        local env={mode='CALCULATOR',mode_effective=true,player=actor,data={misc={MatchingSocketQualityBonus=10}},override={aiSkillGroups={g,g2}}}
        local resource={nativeEvidence=function()return 1,2 end}
        return env,resource
    end
    local env,r=scenario()
    local function capture() local v=M.capture(env,r); assert(M.validate(v)); return v end
    local v=capture()
    check(v.coverage=='partial' and v.uptime=='unverified')
    check(#v.items==3 and #v.skills==2 and #v.edges==5)
    check(v.edges[1].state=='applied' and v.edges[1].position==1 and v.edges[1].itemId==4 and v.edges[1].group==1)
    check(v.edges[2].state=='applied' and v.edges[2].position==2 and v.skills[1].effects[2].support==1)
    check(v.edges[3].role=='build_enabling_provisional' and v.edges[3].slot=='Weapon 2' and v.edges[3].value==73 and v.edges[3].pool==46)
    check(v.edges[4].state=='absent' and v.edges[4].value==0 and v.edges[5].state=='unresolved')
    check(env.player.output.ManaCost==73 and env.player.output.ManaCostPayablePool==46 and env.player.itemList['Body Armour'].sockets[2].color=='G')
    env.player.output.ManaCostPayablePool=90; check(capture().edges[3].role=='unknown')
    env,r=scenario(); env.player.itemList['Weapon 2']=nil; check(capture().edges[3].state=='unresolved')
    env,r=scenario(); env.player.itemList['Weapon 2 Swap']=env.player.itemList['Weapon 2']; env.player.itemList['Weapon 2']=nil; check(capture().edges[3].state=='unresolved')
    env,r=scenario(); env.player.output.AIManaExceptionSlot=1; check(capture().edges[3].state=='unresolved')
    env,r=scenario(); r.nativeEvidence=function() return -1,0 end; check(capture().edges[3].state=='unresolved')
    env,r=scenario(); r.nativeEvidence=function() return 0,0 end; env.player.output.AIManaActivationException=0;env.player.output.AIManaExceptionSlot=0; check(capture().edges[3].state=='absent')
    env,r=scenario(); env.player.mainSkill.skillFlags.disable=true; v=capture(); check(v.edges[1].state=='disabled' and v.edges[3].state=='disabled')
    env,r=scenario(); env.player.mainSkill.effectList[2].srcInstance.enabled=false; check(capture().edges[2].state=='unresolved')
    env,r=scenario(); env.player.mainSkill.effectList[2].gemCfg.slotName='Helmet'; check(capture().edges[2].state=='unresolved')
    env,r=scenario(); env.player.itemList['Body Armour'].sockets[2].color='W'; check(capture().edges[2].state=='unresolved')
    env.player.mainSkill.effectList[2].socketQuality=0; check(capture().edges[2].state=='absent')
    env,r=scenario(); env.override.aiSkillGroups=nil; v=capture(); check(v.edges[1].state=='unresolved' and v.edges[1].reason=='mapping_unavailable')
    env,r=scenario(); env.player.itemList['Body Armour'].modSource='Item:99:wrong'; check(capture().edges[1].state=='unresolved')
    env,r=scenario(); env.player.mainSkill.effectList[2].socketQuality=999; v=capture(); check(v.edges[2].state=='unresolved' and v.edges[2].reason=='quality_mismatch')
    env,r=scenario(); v=capture(); v.edges[2]=v.edges[1]; check(not M.validate(v))
    v=capture(); v.edges[3].pool=100; check(not M.validate(v))
    v=capture(); v.edges[3].itemId=9; check(not M.validate(v))
    v=capture(); v.edges[1].slot='Weapon 1'; check(not M.validate(v))
    v=capture(); v.edges[2].position=0; check(not M.validate(v))
    v=capture(); v.skills[2].main=1; check(not M.validate(v))
    v=capture(); v.edges[2]=nil; check(not M.validate(v))
    v=capture(); v.items[1].raw='private'; check(not M.validate(v))
    v=capture(); v.coverage='complete'; check(not M.validate(v))
    v=capture(); v.uptime='sustained'; check(not M.validate(v))
    v=capture(); v.edges[3].value=0/0; check(not M.validate(v))
    v=capture(); v.edges[1].role='replaceable'; check(not M.validate(v))
    v=capture(); v.skills[1].id='C:/private'; check(not M.validate(v))
    return n, n
end
return M
