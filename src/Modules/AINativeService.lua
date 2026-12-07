-- Single-owner native calculation service. No live UI, cache, approval or network.
-- V1 intentionally limits item experiments to existing ordinary glove roll reductions,
-- config to validated reductions, tree to <=2 ordinary refunds/allocations, and one support.
return function(build, rawXML, assessment)
    assert(AI_REFERENCE_ISOLATED_WORKER=='reference-probe-v1' and AI_NATIVE_SERVICE_V1==true)
    local json=require('dkjson')
    local function exact(t,keys)
        if type(t)~='table' or (getmetatable(t) and getmetatable(t).__jsontype=='array') then return false end
        local n=0;for k in pairs(t) do if not keys[k] then return false end;n=n+1 end
        local m=0;for _ in pairs(keys) do m=m+1 end
        return n==m
    end
    local function integer(x,lo,hi) return type(x)=='number' and x%1==0 and x>=lo and x<=hi end
    local function hex(s,n) return type(s)=='string' and #s==n and not s:find('[^0-9a-f]') end
    local function token(s) return type(s)=='string' and #s>=1 and #s<=64 and not s:find('[^A-Za-z0-9_-]') end
    local function array(t,max)
        if type(t)~='table' or (getmetatable(t) and getmetatable(t).__jsontype=='object') or #t>max then return false end
        local n=0;for k in pairs(t) do if not integer(k,1,#t) then return false end;n=n+1 end
        return n==#t
    end
    -- The host emits strict JSON. Reject duplicate object members, excessive nesting,
    -- and noncanonical/trailing tokens independently at the native boundary.
    local function readJSON(name)
        local f=assert(io.open('../'..name,'rb'));local raw=f:read(65537);f:close()
        assert(raw and #raw>0 and #raw<=65536)
        local pos,nodes=1,0
        local function ws() while raw:sub(pos,pos):match('%s') do pos=pos+1 end end
        local function str()
            assert(raw:sub(pos,pos)=='"');local v,nextpos,err=json.decode(raw,pos,json.null)
            assert(not err and type(v)=='string' and nextpos>pos);pos=nextpos;return v
        end
        local value
        value=function(depth)
            nodes=nodes+1;assert(depth<=12 and nodes<=2048);ws();local c=raw:sub(pos,pos)
            if c=='{' then
                pos=pos+1;ws();local seen={}
                if raw:sub(pos,pos)=='}' then pos=pos+1;return end
                while true do
                    ws();local k=str();assert(not seen[k]);seen[k]=true;ws();assert(raw:sub(pos,pos)==':');pos=pos+1
                    value(depth+1);ws();c=raw:sub(pos,pos);pos=pos+1;if c=='}' then break end;assert(c==',')
                end
            elseif c=='[' then
                pos=pos+1;ws();if raw:sub(pos,pos)==']' then pos=pos+1;return end
                while true do value(depth+1);ws();c=raw:sub(pos,pos);pos=pos+1;if c==']' then break end;assert(c==',') end
            elseif c=='"' then str()
            else
                local x,np,e=json.decode(raw,pos,json.null);assert(not e and np>pos and (type(x)=='boolean' or type(x)=='number'))
                if type(x)=='number' then assert(x==x and math.abs(x)<math.huge) end
                pos=np
            end
        end
        value(0);ws();assert(pos==#raw+1)
        local t,np,e=json.decode(raw,1,json.null);assert(not e and type(t)=='table');return t
    end
    local function send(name,t)
        local encoded=assert(json.encode(t));assert(#encoded>0 and #encoded<=524288)
        local f=assert(io.open('../'..name..'.tmp','wb'));assert(f:write(encoded));assert(f:close())
        assert(os.rename('../'..name..'.tmp','../'..name..'.json'))
    end
    local identity=readJSON('service-context.json')
    assert(exact(identity,{version=true,context=true,sourceCommit=true,engineTree=true,inputSHA256=true,originalItem=true}))
    assert(identity.version==1 and hex(identity.context,32) and hex(identity.sourceCommit,40) and hex(identity.engineTree,40)
        and hex(identity.inputSHA256,64) and require('sha2').sha256(rawXML)==identity.inputSHA256
        and type(identity.originalItem)=='string' and #identity.originalItem<=4096)
    local tab=build.itemsTab;local calc=build.calcsTab.calcs;local trade=assert(tab.tradeQuery)
    local helper=require('Classes.TradeHelpers')
    local original=assert(build.configTab);local active=original.activeConfigSetId
    local ctx=require('Modules.AIReferenceContext');local dep=require('Modules.AIReferenceDependencyReceipt')
    local td=require('Modules.AIReferenceTreeDefence');local conditions=require('Modules.AIReferenceConditions')
    local score=require('Modules.TradeScore')
    local weights={{stat='CombinedDPS',weightMult=0.5},{stat='TotalEHP',weightMult=0.5}}
    local keys={'CombinedDPS','TotalEHP','Life','LifeUnreserved','Mana','ManaUnreserved','PhysicalMaximumHitTaken','ChaosMaximumHitTaken'}
    local function finite(n) return type(n)=='number' and n==n and math.abs(n)<math.huge end
    local function project(out) local p={};for _,k in ipairs(keys) do assert(finite(out[k]));p[k]=out[k] end;return p end
    local slot=assert(tab.slots.Gloves);local equipped=assert(tab.items[slot.selItemId]);assert(equipped.baseName=='Leviathan Gauntlets')
    local locked={{line='Non-Vaal Strike Skills target 2 additional nearby Enemies',value=2,kind='strike_coverage'}, {line='3% increased Damage per 100 Strength',value=3,kind='strength_scaling'}}
    local function hasLocks(item)
        for _,p in ipairs(locked) do
            local n=0;for _,m in ipairs(item.implicitModLines or {}) do if m.line==p.line then n=n+1 end end
            if n~=1 then return false end
        end
        return true
    end
    local rules={multiplierRage={old=111,new=20},multiplierSoulEater={old=45,new=0},multiplierWitheredStackCount={old=15,new=0},
        conditionShockEffect={old=50,new=20},buffFortification={old=true,new=false},usePowerCharges={old=true,new=false},
        useFrenzyCharges={old=true,new=false},useEnduranceCharges={old=true,new=false},conditionOnConsecratedGround={old=true,new=false},conditionEnemyShocked={old=true,new=false}}
    local function validate(edits)
        if type(edits)~="table" or #edits>10 then return nil,10 end
        local seen={};local n=0
        for k,e in pairs(edits) do
            if type(k)~="number" or k%1~=0 or k<1 or k>#edits or type(e)~="table" then return nil,10 end
            n=n+1
            local rule=rules[e.key]
            if not rule or seen[e.key] or e.old~=rule.old or original.input[e.key]~=e.old then return nil,11 end
            if e.new~=rule.new then return nil,12 end
            for field in pairs(e) do if field~="key" and field~="old" and field~="new" then return nil,10 end end
            seen[e.key]=true
        end
        if n~=#edits then return nil,10 end
        return true
    end
    local captureSlot,capturedEquipment
    local function capture(b,env,uuid)
        local context=ctx.capture(b,env)
        local d=dep.capture(env,true)
        assert(d.status=="captured")
        local tree=td.capture(b,env,d.graph)
        assert(td.validate(tree,d.graph))
        local c=conditions.capture(b,env,d.graph,tree,context)
        assert(c.status=="partial" and conditions.validate(c,d.graph,tree,context))
        local flags,stats={},{}
        for _,row in ipairs(c.conditions) do flags[row.actor..":"..row.kind]=row.active end
        for _,row in ipairs(c.stats) do stats[row.kind]=row.value end
        local issues={};for _,v in ipairs(c.issues) do issues[v]=true end
        assert(not issues.conditions)
        -- Capability flags are native evidence, not proof of generation or uptime.
        local capabilities,sourceEvidence={},{}
        local attribution=require("Modules.AIReferenceAttribution")
        local sourceMap=attribution.index(b,env,d.graph,tree)
        for _,k in ipairs({"CanGainRage","CanHaveSoulEater","CanWither"}) do
            local skill=assert(env.player.mainSkill)
            local name="Condition:"..k
            capabilities[k]=skill.skillModList:Flag(nil,name) and 1 or 0
            local counts={equipment=0,tree=0,jewel=0,base=0,configured=0,unresolved=0}
            local entries=skill.skillModList:Tabulate("FLAG",nil,name)
            assert(#entries<=256)
            for _,entry in ipairs(entries) do
                if entry.value==true then
                    local src=entry.mod and entry.mod.source
                    local identity=attribution.resolve(sourceMap,src)
                    local kind=identity and identity.kind or (src=="Config" and "configured" or "unresolved")
                    counts[kind]=(counts[kind] or 0)+1
                end
            end
            sourceEvidence[k]=counts
        end
        if captureSlot then
            local selected=assert(env.player.itemList[captureSlot])
            local identityId=assert(selected.id)
            local present=false
            for _,v in ipairs(d.graph.items) do if v.slot==captureSlot and v.itemId==identityId then present=true end end
            assert(present)
            local scaling=assert(require('Modules.AIReferenceScaling').capture(env,d.graph,uuid,nil,b,tree))
            local rows,defence={},{}
            for _,v in ipairs(scaling.rows) do if v.slot==captureSlot and v.itemId==identityId then rows[#rows+1]=v end end
            for _,v in ipairs(tree.modifiers) do if v.slot==captureSlot and v.source=='equipment' and v.id==identityId then defence[#defence+1]=v end end
            capturedEquipment={nativeItemId=identityId,strength=scaling.strength,scalingRows=rows,defenceRows=defence,ringLinks=scaling.links,scalingIssues=scaling.issues,coverage='partial_native_capture'}
        end
        return {flags=flags,stats=stats,capabilities=capabilities,sourceEvidence=sourceEvidence,issues=issues,uptime="unverified"}
    end
    local function disjoint(a,b)
        local originals,visited={},{}
        local function collect(t)
            if type(t)~="table" or originals[t] then return end
            originals[t]=true
            for k,v in pairs(t) do collect(k);collect(v) end
        end
        local function check(t)
            if type(t)~="table" then return true end
            if originals[t] then return false end
            if visited[t] then return true end
            visited[t]=true
            for k,v in pairs(t) do if not check(k) or not check(v) then return false end end
            return true
        end
        collect(a);return check(b)
    end
    local function withConfig(edits,operation)
        local ok,reason=validate(edits);if not ok then return nil,reason end
        -- Real native ConfigTab and native controls; no closures belonging to
        -- the original tab. Native constructor's buildFlag/SyncLoadouts are
        -- confined to this proxy, never the saved reference.
        local proxy=setmetatable({SyncLoadouts=function() end},{__index=build})
        local shadow=new("ConfigTab"):ConfigTab(proxy)
        proxy.configTab=shadow
        -- PoB copyTable's second argument is noRecurse, NOT deepCopy.
        shadow.configSets=copyTable(original.configSets)
        shadow.configSetOrderList=copyTable(original.configSetOrderList)
        if not disjoint(original.configSets,shadow.configSets)
            or not disjoint(original.configSetOrderList,shadow.configSetOrderList) then return nil,113 end
        shadow:SetActiveConfigSet(active,true)
        if shadow.input~=shadow.configSets[active].input or shadow.placeholder~=shadow.configSets[active].placeholder
            or shadow.input==original.input or shadow.placeholder==original.placeholder then return nil,113 end
        for _,e in ipairs(edits) do shadow.input[e.key]=e.new end
        shadow:UpdateControls()
        shadow:BuildModList()
        for _,e in ipairs(edits) do assert(shadow.input[e.key]==e.new) end
        if not disjoint(original.configSets,shadow.configSets)
            or shadow.input==original.input or shadow.placeholder==original.placeholder
            or shadow.modList==original.modList or shadow.enemyModList==original.enemyModList then return nil,114 end
        assert(shadow.enemyLevel==original.enemyLevel)
        -- Native code reads build.configTab in several calculation stages.
        -- Only swap the pointer in the isolated worker, always restore it
        -- before the existing seven-category preservation comparison.
        build.configTab=shadow
        local ran,out,why=pcall(operation)
        build.configTab=original
        if not ran then error(out,0) end
        if out then
            out.inputs={};for k in pairs(rules) do out.inputs[k]=shadow.input[k] end
        end
        return out,why
    end
    local queryPhase='not_started'
    local function query(queryBase,queryRaw,queryCalc)
        queryPhase='initialise_generator'
        -- PriceItem normally constructs this lazily. Never call PriceItem or
        -- attach the new generator to the live TradeQuery instance.
        local file=assert(io.open('Data/QueryMods.lua','rb'));file:close()
        local statsFile=assert(io.open('Data/TradeSiteStats.lua','rb'));statsFile:close()
        local detachedQuery={itemsTab=tab}
        local generator=new('TradeQueryGenerator'):TradeQueryGenerator(detachedQuery)
        assert(generator and generator.queryTab==detachedQuery and generator.modData and generator.modData.Explicit)
        assert(trade.tradeQueryGenerator~=generator)
        queryPhase='catalogue_lookup'
        -- Real native StartQuery, GenerateModWeights and FinishQuery. Only the
        -- two popup operations are skipped by the scratch-only instrumentation.
        -- The reference Item object is never passed to the generator for edits.
        local orig=new('Item'):Item(queryRaw);assert(hasLocks(orig) and orig.baseName==equipped.baseName)
        local catalog={};local implicit={}
        for _,cat in ipairs(helper.getTradeStats()) do
            for _,entry in ipairs(cat.entries) do catalog[entry.id]=true;if cat.id=='implicit' then implicit[#implicit+1]=entry end end
        end
        local required,lockEvidence={},{}
        for _,p in ipairs(locked) do
            local ids={};local count=0
            -- First use exact native catalog text; if its wording differs, use
            -- PoB's native stat-descriptor hash lookup, not invented stat IDs.
            for _,entry in ipairs(implicit) do
                if entry.text:gsub('#',tostring(p.value))==p.line and not ids[entry.id] then ids[entry.id]=true;count=count+1 end
            end
            local method='exact_catalog'
            if count~=1 then
                ids={};count=0;method='native_hash'
                local hashes,val,negate,prefix=helper.findTradeHash(p.line)
                if val~=p.value or negate or prefix~='stat_' then return nil,104 end
                for _,h in ipairs(hashes) do local id='implicit.'..prefix..tostring(h);if catalog[id] and not ids[id] then ids[id]=true;count=count+1 end end
            end
            if count~=1 then return nil,105 end
            local id=next(ids);required[#required+1]={tradeId=id,value=p.value};lockEvidence[#lockEvidence+1]={kind=p.kind,tradeId=id,min=p.value,method=method,classification='conservative_preserve_not_proven_essential'}
        end
        if required[1].tradeId==required[2].tradeId then return nil,106 end
        -- Restrict the first offline run to bounded ordinary explicit modifiers.
        -- All ranges and trade IDs are from the committed native QueryMods data.
        queryPhase='select_modifiers'
        local wanted={['+# to maximum Life']='life',['#% increased Attack Speed']='attack_speed',['+# to Strength']='strength',['+#% to Chaos Resistance']='chaos_resistance',['#% increased Armour']='armour',['#% increased Melee Damage']='melee_damage'}
        local selected,found,labels={}, {}, {}
        for _,k in ipairs((function() local a={};for k in pairs(generator.modData.Explicit) do a[#a+1]=k end;table.sort(a);return a end)()) do
            local e=generator.modData.Explicit[k];local label=wanted[e.tradeMod.text];local range=e.Gloves
            if label and range and not found[label] and catalog[e.tradeMod.id] and finite(range.min) and finite(range.max) and range.min>0 and range.max>=range.min then
                found[label]=true;selected[#selected+1]=e;labels[e.tradeMod.id]=label
            end
        end
        if not found.life or not found.attack_speed then return nil,107 end
        -- Feed native weighting the same detached native calculator proven in N2a.
        local calls=0
        local function calcFunc(override)
            assert(override and override.repSlotName=='Gloves' and override.repItem)
            calls=calls+1;assert(calls<=#selected+2)
            return queryCalc(override.repItem)
        end
        local proxyCalcs={GetMiscCalculator=function() return calcFunc,queryBase end}
        local proxyBuild=setmetatable({calcsTab=proxyCalcs},{__index=build})
        local proxyTab=setmetatable({build=proxyBuild,items={[slot.selItemId]=orig}},{__index=tab})
        local callbackCount=0;local payload,err
        local gen=generator
        detachedQuery.itemsTab=proxyTab
        gen.itemsTab=proxyTab
        gen.aiN2Offline=true
        gen.tradeTypeIndex=2
        gen.requesterContext={}
        gen.requesterCallback=function(_,q,e) callbackCount=callbackCount+1;payload=q;err=e end
        local options={statWeights=weights,requiredMods=required,blockedMods={},includeMirrored=false,includeTalisman=false,includeCorrupted=false,includeScourge=false,includeEldritch='Remove',maxLevel=100,sockets=4,links=4}
        local popupCount=#main.popups
        queryPhase='start_query'
        gen:StartQuery(slot,options)
        assert(gen.calcContext.itemCategory=='Gloves' and gen.calcContext.itemCategoryQueryStr=='armour.gloves')
        queryPhase='native_weighting'
        local co=coroutine.create(function() gen:GenerateModWeights(selected) end)
        local resumes=0
        while coroutine.status(co)~='dead' do resumes=resumes+1;assert(resumes<=32);local ok,e=coroutine.resume(co);if not ok then error(e,0) end end
        queryPhase='finish_query'
        gen:FinishQuery()
        queryPhase='validate_payload'
        assert(callbackCount==1 and not err and type(payload)=='table' and #main.popups==popupCount and calls==#selected+2)
        local missingFlexible={};for _,label in pairs(wanted) do if not found[label] then missingFlexible[#missingFlexible+1]=label end end;table.sort(missingFlexible)
        local modWeights={};for _,e in ipairs(gen.modWeights) do assert(finite(e.weight) and finite(e.meanStatDiff) and e.weight>0 and labels[e.tradeModId]);modWeights[#modWeights+1]={label=labels[e.tradeModId],tradeId=e.tradeModId,weight=e.weight,meanStatDiff=e.meanStatDiff,invert=e.invert} end
        assert(#modWeights>0)
        for _,group in ipairs(payload.stats) do for _,filter in ipairs(group.filters) do assert(catalog[filter.id], 'native catalog missing query stat') end end
        return {query=payload,locks=lockEvidence,modWeights=modWeights,selectedCount=#selected,missingFlexible=missingFlexible,nativeCalls=calls,callbacks=callbackCount,popupUnchanged=true,scope='bounded_native_offline_gloves',nativeThreshold=payload.stats[1].value.min}
    end

    local refNative,refConditions,refMechanics
    local evKeys={"AttributeRequirementsMet","AIGemSocketsMet","AIGemMainSkillMet","AIGemItemsMet","AIGemResourceActivationMet","AIGemResourceReservationMet","AIResourceSkillCount","AIResourceCalculatedCount","AIGemResourceStatus","MainSkillManaAffordable","ManaCost","ManaCostPayablePool","AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin","AIGemSupportsMet","AIGemChanges","AIGemChangedSupports","AIGemAppliedChangedSupports","AIGemLostSupports"}
    local function calculate(p,item,replacementSlot,resourceMode)
        local out,native,override,details=calc.getAIN2CombinedOutput(build,item,p and p.tree,p and p.gem,capture,replacementSlot,resourceMode)
        if not out then return nil,native end
        if not native.referenceContext or not native.referenceContext.flags then return nil,123 end
        if not refNative then refNative=native;refConditions=native.referenceContext end
        -- Compare the exact intended effective item set, not candidate against itself.
        local expected=copyTable(refNative,true);expected.effectiveItems=copyTable(refNative.effectiveItems,true)
        if item then expected.effectiveItems[replacementSlot or "Gloves"]=item end
        local evidence,mechanics=trade:AIN2GemEvidence(build,out,native,override,expected)
        if evidence.AIGemItemsMet~=1 or evidence.AIGemMainSkillMet~=1 then return nil,124 end
        local ev={};for _,k in ipairs(evKeys) do if finite(evidence[k]) then ev[k]=evidence[k] end end
        if replacementSlot then
            for _,k in ipairs({'AIGemRequirementsMet','AIGemAttributesMet','AIGemActiveSkillsMet','AIGemTriggersMet','AIGemDisabledSkills','AIGemChangedTriggerGroups'}) do
                if finite(evidence[k]) then ev[k]=evidence[k] end
            end
        end
        assert(mechanics.complete==1 and #mechanics.rows==ev.AIResourceSkillCount and ev.AIResourceSkillCount==ev.AIResourceCalculatedCount)
        local mainRow
        for _,m in ipairs(mechanics.rows) do if m.main==1 then assert(not mainRow);mainRow=m end end
        if not mainRow then return nil,125 end
        if not refMechanics then refMechanics=mainRow end
        local dependencyChecks={}
        for _,k in ipairs({'CanGainRage','CanHaveSoulEater','CanWither'}) do
            dependencyChecks[k]=native.referenceContext.capabilities[k]==refConditions.capabilities[k]
        end
        dependencyChecks.mainManaException=mainRow.manaException==refMechanics.manaException and mainRow.sourceSlot==refMechanics.sourceSlot
        dependencyChecks.activation=ev.AIGemResourceActivationMet==1 and ev.AIGemResourceReservationMet==1
        dependencyChecks.changedSupport=not p or not p.gem or (ev.AIGemChanges==1 and ev.AIGemSupportsMet==1)
        local inputs={};for k in pairs(rules) do inputs[k]=build.configTab.input[k] end
        return {dependencyChecks=dependencyChecks,output=out,evidence=ev,mechanics=mechanics,conditions=native.referenceContext,inputs=inputs,points=details and {pointsAfter=details.pointsAfter,pointsUsed=details.pointsUsed,pointCeiling=details.pointCeiling,refundsRequired=details.refundsRequired,pointsAdded=details.pointsAdded,confirmedFree=details.confirmedFree} or nil}
    end
    local function record(row,x,base)
        row.metrics=project(x.output);row.evidence=x.evidence;row.mechanics=x.mechanics;row.conditions=x.conditions;row.inputs=x.inputs;row.points=x.points;row.dependencyChecks=x.dependencyChecks
        row.nativeTradeScore=score(base or x.output,x.output,weights)
        row.equipmentEvidence=x.equipmentEvidence
    end
    local function baseline() return calculate(nil,nil) end
    local originalRaw=identity.originalItem
    local originalItem=new('Item'):Item(originalRaw)
    assert(originalItem.baseName==equipped.baseName and hasLocks(originalItem) and hasLocks(equipped))
    local function sameLayout(a,b)
        if a.baseName~=b.baseName or type(a.sockets)~='table' or type(b.sockets)~='table' or #a.sockets~=#b.sockets
          or (not not a.sockets.colourAlwaysMatches)~=(not not b.sockets.colourAlwaysMatches) then return false end
        for i,v in ipairs(a.sockets) do if v.color~=b.sockets[i].color or v.group~=b.sockets[i].group then return false end end
        return #a.sockets==4
    end
    assert(sameLayout(originalItem,equipped))
    local expected=trade.AIProgressionPreservationSnapshot(build)
    local function guarded(fn)
        local started=os.clock();local result,reason,audit=trade:AIN2ProbeGuard(build,fn,expected)
        local row={cpuMs=(os.clock()-started)*1000,preservation=audit and audit.categories or 0,unchanged=audit and audit.unchanged==1 or false}
        if not row.unchanged or row.preservation~=7 or reason==20 or reason==21 or reason==22 then
            row.status='blocked';row.reason=reason or 99;row.category=audit and audit.category or 0;row.errorLine=audit and audit.errorLine or 0
        elseif not result then row.status='rejected';row.reason=reason or 99
        else row.status='measured' end
        return result,row
    end
    local ref,baseRow=guarded(baseline);assert(ref and baseRow.status=='measured');record(baseRow,ref)
    assert(baseRow.metrics.CombinedDPS>0 and baseRow.metrics.TotalEHP>0 and baseRow.evidence.AIGemSocketsMet==1)
    local opFields={calcs={},reset={},close={},itemisation={item=true},equipment={replacement=true},equipment_compensation={replacement=true,tree=true,gem=true,edits=true},passive_tree={tree=true},skill_gems={gem=true},configuration={edits=true},combined={item=true,tree=true,gem=true,edits=true},trade={item=true,tree=true,gem=true,edits=true}}
    local equipmentSlots={['Weapon 1']=true,['Weapon 2']=true,Helmet=true,['Body Armour']=true,Gloves=true,Boots=true,Amulet=true,['Ring 1']=true,['Ring 2']=true,Belt=true}
    local function replacementValid(q)
        if not exact(q,{slot=true,raw=true,itemSHA256=true}) or type(q.slot)~='string' or not equipmentSlots[q.slot] or not hex(q.itemSHA256,64) then return false end
        local raw=q.raw
        if type(raw)~='string' or #raw<16 or #raw>8192 or raw:find('[^ -~\n]') or require('sha2').sha256(raw)~=q.itemSHA256 then return false end
        local rarity=raw:match('^Rarity: ([A-Z]+)\n[^\n]+\n')
        if rarity~='NORMAL' and rarity~='MAGIC' and rarity~='RARE' and rarity~='UNIQUE' then return false end
        local _,lines=raw:gsub('\n','');if lines>127 then return false end
        if raw:find('Custom Modifiers',1,true) or raw:lower():find('{custom',1,true) or raw:find('{variant:',1,true) or raw:find('{range:',1,true) then return false end
        return true
    end
    local function planValid(op,p)
        if type(p)~='table' or (getmetatable(p) and getmetatable(p).__jsontype=='array') or not opFields[op] then return false end
        local count=0;for k in pairs(p) do if not opFields[op][k] then return false end;count=count+1 end
        if op~='trade' and op~='combined' and op~='equipment_compensation' and not exact(p,opFields[op]) then return false end
        if op=='combined' and count<2 then return false end
        if op=='equipment_compensation' and (not p.replacement or count<2) then return false end
        if p.replacement~=nil and not replacementValid(p.replacement) then return false end
        if p.item~=nil then
            local q=p.item;if not exact(q,{kind=true,value=true}) then return false end
            if not ((q.kind=='life' and integer(q.value,100,128)) or (q.kind=='attack_speed' and integer(q.value,12,16))) then return false end
        end
        if p.tree~=nil then
            local q=p.tree;if not exact(q,{adds=true,removes=true}) or not array(q.adds,2) or not array(q.removes,2) or #q.removes==0 or #q.adds>#q.removes then return false end
            local seen={};for _,v in ipairs(q.adds) do if not integer(v,1,2147483647) or seen[v] then return false end;seen[v]=true end
            for _,v in ipairs(q.removes) do if not integer(v,1,2147483647) or seen[v] then return false end;seen[v]=true end
        end
        if p.gem~=nil then
            local q=p.gem
            if not exact(q,{groupIndex=true,gemIndex=true,oldSkillId=true,oldLevel=true,oldQuality=true,level=true,quality=true,gemId=true})
                or not integer(q.groupIndex,1,24) or not integer(q.gemIndex,1,12) or not token(q.oldSkillId)
                or not integer(q.oldLevel,1,21) or not integer(q.oldQuality,0,23) or not integer(q.level,1,21) or not integer(q.quality,0,23)
                or type(q.gemId)~='string' or #q.gemId>160 or #q.gemId<1 or q.gemId:find('[^A-Za-z0-9_/.-]') then return false end
        end
        if p.edits~=nil then
            if not array(p.edits,10) or #p.edits==0 or not validate(p.edits) then return false end
        end
        return true
    end
    local function prepare(p)
        local prepared={tree=p.tree,edits=p.edits or {}}
        local itemRaw=originalRaw
        if p.item then
            local old,new
            if p.item.kind=='life' then old='+129 to maximum Life';new='+'..p.item.value..' to maximum Life'
            else old='17% increased Attack Speed';new=p.item.value..'% increased Attack Speed' end
            local a,b=itemRaw:find(old,1,true);if not a or itemRaw:find(old,b+1,true) then return nil,108 end
            itemRaw=itemRaw:sub(1,a-1)..new..itemRaw:sub(b+1)
        end
        local item=p.item and new('Item'):Item(itemRaw) or nil
        if item and (not sameLayout(equipped,item) or not hasLocks(item)) then return nil,126 end
        if p.gem then
            local g=p.gem;local group=build.skillsTab.socketGroupList[g.groupIndex]
            local old=group and group.gemList[g.gemIndex]
            if not old or not old.gemData or not old.gemData.grantedEffect or not old.gemData.grantedEffect.support
                or old.gemData.grantedEffectId~=g.oldSkillId or old.level~=g.oldLevel or old.quality~=g.oldQuality then return nil,12 end
            prepared.gem=copyTable(g,true);prepared.gem.expectedGemId=old.gemId
            prepared.gem.gemId=g.gemId=='same' and old.gemId or g.gemId
            if prepared.gem.gemId==old.gemId and g.level==old.level and g.quality==old.quality then return nil,12 end
        end
        return {plan=prepared,item=item,raw=itemRaw}
    end
    local function apply(p,operation)
        if #p.edits>0 then return withConfig(p.edits,operation) end
        return operation()
    end
    -- Full-item diagnostics: keep saved lists and selected groups unchanged.
    -- Initial expansion supports a single ordinary slot, no socket relocation,
    -- no implicit adjustment of configuration. New composition is explicitly scoped.
    local function equipment(q,p)
        local actual=q.slot
        if (actual=='Weapon 1' or actual=='Weapon 2') and tab.activeItemSet.useSecondWeaponSet then actual=actual..' Swap' end
        local control=tab.slots[actual];local old=control and tab.items[control.selItemId]
        if not old or type(old.sockets)~='table' then return nil,130 end
        local parsed,candidate=pcall(function() return new('Item'):Item(q.raw) end)
        if not parsed or not candidate or not candidate.base or type(candidate.sockets)~='table' then return nil,131 end
        -- Give the detached item its own bounded native source identity, not
        -- the reference item's ID or the parser's shared -1 placeholder.
        local id=999999
        while tab.items[id] and id>999000 do id=id-1 end
        if tab.items[id] then return nil,132 end
        candidate.id=id;candidate:BuildModList()
        if #old.sockets~=#candidate.sockets or (not not old.sockets.colourAlwaysMatches)~=(not not candidate.sockets.colourAlwaysMatches) then return nil,133 end
        for i,s in ipairs(old.sockets) do local t=candidate.sockets[i];if s.color~=t.color or s.group~=t.group then return nil,133 end end
        local unparsed=0
        for _,key in ipairs({'implicitModLines','explicitModLines','enchantModLines','scourgeModLines','crucibleModLines','classRequirementModLines'}) do
            for _,line in ipairs(candidate[key] or {}) do if line.extra and not line.disabled then unparsed=unparsed+1 end end
        end
        captureSlot=q.slot;capturedEquipment=nil
        local ok,x,why=pcall(function()
            if p then return apply(p,function() return calculate(p,candidate,q.slot,true) end) end
            return calculate(nil,candidate,q.slot)
        end)
        captureSlot=nil
        local captured=capturedEquipment;capturedEquipment=nil
        if not ok then error(x,0) end
        if not x then return nil,why end
        if not captured or captured.nativeItemId~=id then return nil,134 end
        if not finite(x.output.CombinedDPS) or x.output.CombinedDPS<=0 or not finite(x.output.TotalEHP) or x.output.TotalEHP<=0 then return nil,135 end
        captured.slot=q.slot;captured.itemSHA256=q.itemSHA256;captured.unparsedModifiers=unparsed
        x.equipmentEvidence=captured
        return x
    end
    local function execute(op,p)
        if op=='calcs' or op=='reset' or op=='close' then return baseline() end
        if op=='equipment' then return equipment(p.replacement) end
        if op=='equipment_compensation' then
            local q,reason=prepare(p);if not q then return nil,reason end
            return equipment(p.replacement,q.plan)
        end
        local q,reason=prepare(p);if not q then return nil,reason end
        return apply(q.plan,function()
            if op=='trade' then
                local x,why=calculate(q.plan,q.item);if not x then return nil,why end
                if x.evidence.AIGemSocketsMet~=1 or x.evidence.AttributeRequirementsMet~=1 then return nil,127 end
                for _,ok in pairs(x.dependencyChecks) do if ok~=true then return nil,127 end end
                return query(x.output,q.raw,function(item)
                    local o,n=calc.getAIN2CombinedOutput(build,item,q.plan.tree,q.plan.gem,nil)
                    assert(o and n.effectiveItems.Gloves==item);return o
                end)
            end
            return calculate(q.plan,q.item)
        end)
    end
    local function envelope(seq,id,op,hash,row)
        return {version=1,context=identity.context,sourceCommit=identity.sourceCommit,engineTree=identity.engineTree,inputSHA256=identity.inputSHA256,
            sequence=seq,candidateId=id,operation=op,requestSHA256=hash,authoritativeTargets=false,recommendationEligible=false,marketNetwork='disabled',row=row}
    end
    send('service-ready', {version=1,context=identity.context,sourceCommit=identity.sourceCommit,engineTree=identity.engineTree,inputSHA256=identity.inputSHA256,
        status='ready',baseline=baseRow,assessment=assessment,authoritativeTargets=false,recommendationEligible=false,marketNetwork='disabled'})
    for seq=1,128 do
        -- Blocking on the pipe avoids native spin-polling. EOF closes the context.
        local signal=io.stdin:read(1);if signal==nil then return end;assert(signal=='R')
        local r=readJSON('service-request.json')
        assert(exact(r,{version=true,context=true,sourceCommit=true,engineTree=true,inputSHA256=true,sequence=true,candidateId=true,operation=true,requestSHA256=true,plan=true}))
        assert(r.version==1 and r.context==identity.context and r.sourceCommit==identity.sourceCommit and r.engineTree==identity.engineTree
            and r.inputSHA256==identity.inputSHA256 and r.sequence==seq and token(r.candidateId) and hex(r.requestSHA256,64) and type(r.operation)=='string')
        send('service-busy',{version=1,context=identity.context,sequence=seq,requestSHA256=r.requestSHA256,status='busy'})
        local x,row=guarded(function()
            if not planValid(r.operation,r.plan) then return nil,110 end
            return execute(r.operation,r.plan)
        end)
        if x then
            if r.operation=='trade' then row.query=x else record(row,x,ref.output) end
        end
        send('service-result',envelope(seq,r.candidateId,r.operation,r.requestSHA256,row))
        if row.status=='blocked' or r.operation=='close' then return end
    end
end
