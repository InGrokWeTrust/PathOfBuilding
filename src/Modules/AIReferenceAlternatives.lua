-- Bounded local catalogue discovery. Native calculations are the authority.
-- Catalogue entries are not proof of availability, legality or lower price.
local M={}
local hash=function(s) return require("sha2").sha256(s) end
local function clean(s,n)
    return type(s)=="string" and #s>0 and #s<=n and not s:find("[%c<>%^]")
end
local function rawItem(item)
    local raw
    for _,v in ipairs(item or {}) do
        if type(v)=="string" then if raw then return nil end;raw=v end
    end
    return raw
end
local function header(raw)
    if type(raw)~="string" or #raw>16384 then return nil end
    local lines={}
    for l in raw:gmatch("[^\r\n]+") do
        l=l:match("^%s*(.-)%s*$")
        if l~="" then lines[#lines+1]=l;if #lines==2 then break end end
    end
    if clean(lines[1],120) and clean(lines[2],120) then return lines[1],lines[2] end
end
local keywords={
    attributes={"strength","dexterity","intelligence","attributes"},
    gem_requirements={"strength","dexterity","intelligence","attributes","requirements"},
    activation={"mana","cost","insufficient"},
    resource_stress={"mana","cost","leech","regenerate"},
    reservation={"reservation","mana"},
    damage={"damage","attack speed","critical","strength"},
    scaling={"strength","damage","attack speed","critical"},
    defence={"life","armour","evasion","energy shield","resistance","block","damage taken"},
    socket_quality={"quality","socketed"},sockets={"socket"},supports={"support","socketed"},
    active_skills={"grants","skill"},passive_grant={"allocates","grants"},
    aura_restriction={"aura","reservation"}
}
local function roleMatches(raw,roles)
    local lower=raw:lower()
    local n=0
    for _,role in ipairs(roles or {}) do
        for _,word in ipairs(keywords[role] or {}) do
            if lower:find(word,1,true) then n=n+1;break end
        end
    end
    return n
end
local function compatible(old,base)
    return type(old)=="table" and type(base)=="table" and old.type==base.type
        and (not old.weapon or (base.weapon and old.subType==base.subType))
        and not base.hidden
end
function M.rank(row,catalogue,bases)
    local d=row.descriptor
    local old=bases[d.base]
    if not old then return {} end
    local roles={}
    for _,req in ipairs(row.requirements or {}) do roles[#roles+1]=req.role end
    local out,seen,count={},{},0
    for _,entries in pairs(catalogue) do
        if type(entries)=="table" then
            for _,raw in ipairs(entries) do
                count=count+1;assert(count<=20000)
                local name,base=header(raw)
                if name and compatible(old,bases[base]) and not seen[raw]
                    and not raw:lower():find("no longer obtainable",1,true)
                    and not raw:lower():find("unreleased:",1,true) then
                    seen[raw]=true
                    out[#out+1]={name=name,base=base,raw=raw,sameName=name==d.name and 1 or 0,
                        sameBase=base==d.base and 1 or 0,matches=roleMatches(raw,roles)}
                end
            end
        end
    end
    table.sort(out,function(a,b)
        if a.sameName~=b.sameName then return a.sameName>b.sameName end
        if a.matches~=b.matches then return a.matches>b.matches end
        if a.sameBase~=b.sameBase then return a.sameBase>b.sameBase end
        if a.name~=b.name then return a.name<b.name end
        if a.base~=b.base then return a.base<b.base end
        return a.raw<b.raw
    end)
    while #out>12 do out[#out]=nil end
    return out
end
local function layout(item)
    local out={}
    for i,s in ipairs(item.sockets or {}) do
        if i>6 or type(s.color)~="string" or not s.color:match("^[RGBW]$")
            or type(s.group)~="number" then return nil end
        out[#out+1]={color=s.color,group=s.group}
    end
    return out
end
local function sameLayout(a,b)
    if not a or not b or #a~=#b then return false end
    for i=1,#a do
        if a[i].color~=b[i].color then return false end
        if i>1 and (a[i].group==a[i-1].group)~=(b[i].group==b[i-1].group) then return false end
    end
    return true
end
local function supported(item,entry,bases)
    if type(item)~="table" or item.rarity~="UNIQUE" or item.base~=bases[entry.base]
        or item.baseName~=entry.base or item.title~=entry.name
        or item.unreleased or item.corrupted or item.mirrored or item.versionList
        or item.usesVariantGroups or item.hasAltVariant or item.hasAltVariant2
        or item.hasAltVariant3 or item.hasAltVariant4 or item.hasAltVariant5
        or (item.abyssalSocketCount or 0)~=0 then return false end
    if item.variantList then
        local current,count=nil,0
        for i,label in ipairs(item.variantList) do if label=="Current" then current=i;count=count+1 end end
        if count~=1 or item.variant~=current then return false end
    end
    return true
end
-- Native item parser round trip, copying only the existing socket layout.
-- No rare affixes, corruption, rolls or synthetic mechanics are invented.
function M.render(entry,original,bases,parseItem)
    local raw=rawItem(original)
    if not raw then return nil end
    local ok,result=pcall(function()
        local old=parseItem(raw)
        local item=parseItem(entry.raw)
        if not old or not supported(item,entry,bases) or not compatible(old.base,item.base) then return nil end
        local sockets=layout(old)
        if not sockets or #sockets>(item.base.socketLimit or 0) then return nil end
        item.sockets=sockets
        local generated=item:BuildRaw()
        if type(generated)~="string" or #generated>4096 or #generated==0 or generated==raw then return nil end
        local check=parseItem(generated)
        if not supported(check,entry,bases) or not sameLayout(sockets,layout(check)) then return nil end
        if check:BuildRaw()~=generated then return nil end
        return generated
    end)
    return ok and result or nil
end
-- A bounded single-slot search; each hypothesis already passed exact XML
-- reconstruction. The paired route composes these edits before dispatch.
local function choose(snapshot,row,gameVersion,versions,catalogue,bases,parseItem,requirements,seen,excludeName)
    local contribution=require("Modules.AIReferenceContribution")
    local slotReq=requirements and requirements.bySlot[row.slot]
    if slotReq then assert(slotReq.itemId==row.itemId) end
    local options={}
    for _,entry in ipairs(M.rank(row,catalogue,bases)) do
        local ok,candidate=pcall(contribution.replacement,snapshot,
            {slot=row.slot,itemId=row.itemId,functions={}},gameVersion,versions,
            function(original)
                local generated=M.render(entry,original,bases,parseItem)
                if not generated then return nil end
                return generated,entry.name
            end,"catalogue_candidate")
        if ok and candidate and not seen[candidate.hash] and entry.name~=excludeName then
            seen[candidate.hash]=true
            candidate.catalogueName=entry.name;candidate.catalogueBase=entry.base
            candidate.roleMatches=entry.matches;candidate.cost={status="unknown",marketConfirmed=0}
            if slotReq then
                local items=require("Modules.AIReferenceModifiers")
                local generated=assert(candidate.snapshot.raw)
                -- Parse the exact rendered candidate, not the catalogue keywords.
                -- The candidate is already round-trip checked by M.render.
                local xml,err=common.xml.ParseXML(generated)
                if not err and xml and xml[1] then
                    for _,node in ipairs(xml[1]) do
                        if type(node)=="table" and node.elem=="Items" then
                            for _,item in ipairs(node) do
                                if type(item)=="table" and item.elem=="Item" and tonumber(item.attrib.id)==candidate.replacementId then
                                    local raw=rawItem(item)
                                    if raw then
                                        local parsedOK,parsed=pcall(parseItem,raw)
                                        if parsedOK and parsed then candidate.mechanicalEvidence=items.catalogueEvidence(slotReq,parsed) end
                                    end
                                end
                            end
                        end
                    end
                end
            end
            options[#options+1]=candidate
            if not slotReq then break end
        end
    end
    -- Stable tie break: retain prior catalogue order. A stat-name
    -- overlap is a research priority, never equivalence certification.
    local best
    for _,c in ipairs(options) do
        local a,b=c.mechanicalEvidence,best and best.mechanicalEvidence
        if not best or (a and (not b or a.criticalMissing<b.criticalMissing or
            (a.criticalMissing==b.criticalMissing and (a.matched>b.matched or
            (a.matched==b.matched and a.compoundMatched>b.compoundMatched))))) then best=c end
    end
    return best
end
function M.select(snapshot,view,gameVersion,versions,catalogue,bases,parseItem,requirements)
    local priority=require("Modules.AIReferenceEconomy").prioritise(view,nil,1)
    local out,seen,skipped={}, {},0
    for _,group in ipairs(priority.groups) do
        if #group.rows==1 then
            if #out<8 then
                local best=choose(snapshot,group.rows[1],gameVersion,versions,catalogue,bases,parseItem,requirements,seen)
                if best then out[#out+1]=best end
            end
        elseif #out<9 and requirements and requirements.compoundComplete==true and #group.rows==2
            and group.slots[1]=="Ring 1" and group.slots[2]=="Ring 2" then
            -- The reflection pair is a single scenario. Never dispatch the
            -- intermediate one-ring replacement or add its individual delta.
            local first,second=group.rows[1],group.rows[2]
            local a=choose(snapshot,first,gameVersion,versions,catalogue,bases,parseItem,requirements,{})
            local b=a and choose(a.snapshot,second,gameVersion,versions,catalogue,bases,parseItem,requirements,{},a.catalogueName)
            if a and b and a.replacementId~=b.replacementId and not seen[b.hash] then
                b.changes={{slot=a.slot,itemId=a.itemId,replacementId=a.replacementId},
                    {slot=b.slot,itemId=b.itemId,replacementId=b.replacementId}}
                b.catalogueName=a.catalogueName.." + "..b.catalogueName
                b.catalogueBase=a.catalogueBase.." + "..b.catalogueBase
                b.roleMatches=a.roleMatches+b.roleMatches
                -- Keep each slot's evidence independent, not aggregated into
                -- a purported functional equivalence score.
                b.pairedEvidence={a.mechanicalEvidence or false,b.mechanicalEvidence or false}
                seen[b.hash]=true;out[#out+1]=b
            else skipped=skipped+1 end
        else skipped=skipped+1 end
    end
    return out,skipped
end
function M.start(snapshot,reference,gameVersion,versions,catalogue,bases,parseItem)
    local t,b=reference.target,reference.baseline
    assert(reference.state=="complete" and t.sourceCommit==b.sourceCommit
        and t.inputSHA256==b.hash and hash(snapshot.raw)==t.inputSHA256
        and t.minimumDPS==b.dps and t.minimumEHP==b.ehp
        and t.assumptions==b.context.assumptions and b.stats.AIAssessmentPreservation==7
        and b.stats.AIAssessmentReferenceMet==1)
    local view=require("Modules.AIReferenceMarket").inspect(reference,snapshot,1)
    local requirements=reference.modifierRequirements
    if requirements then
        assert(requirements.sourceCommit==t.sourceCommit and requirements.inputSHA256==t.inputSHA256
            and requirements.needsWholeBuildRetest and requirements.recommendationEligible==0)
    end
    local candidates,skipped=M.select(snapshot,view,gameVersion,versions,catalogue,bases,parseItem,requirements)
    return {target=t,baseline=b,native=reference.native,candidates=candidates,results={},index=1,
        state=#candidates>0 and "ready" or "complete",pairedGroupsDeferred=skipped,
        marketConfirmed=0,recommendationEligible=0,modifierRequirements=requirements}
end
function M.nativeStart(snapshot,reference,gameVersion,versions)
    return M.start(snapshot,reference,gameVersion,versions,data.uniques,data.itemBases,function(raw)
        local item=new("Item"):Item(raw)
        if item.base then item:BuildModList() end
        return item
    end)
end
-- Explicit related-unique counterfactuals are not constrained by the
-- top-12 catalogue ranking. No linked group is split for this experiment.
function M.selectVariants(snapshot,view,gameVersion,versions,catalogue,bases,parseItem,requirements)
    local out,seen,skipped={}, {},0
    for _,group in ipairs(view.groups) do
        if #group.rows==1 then
            local row=group.rows[1];local d=row.descriptor
            if d.rarity=="UNIQUE" and d.name then
                local family=d.name:gsub("^Replica ","")
                local entries,count={},0
                for _,list in pairs(catalogue) do if type(list)=="table" then
                    for _,raw in ipairs(list) do
                        count=count+1;assert(count<=20000)
                        local name,base=header(raw)
                        if name and name~=d.name and name:gsub("^Replica ","")==family and base==d.base
                            and not raw:lower():find("no longer obtainable",1,true)
                            and not raw:lower():find("unreleased:",1,true) then
                            entries[#entries+1]={name=name,base=base,raw=raw}
                        end
                    end
                end end
                table.sort(entries,function(a,b)return a.raw<b.raw end)
                for _,entry in ipairs(entries) do
                    if #out>=12 then skipped=skipped+1;break end
                    local evidence
                    local req=requirements and requirements.bySlot[row.slot]
                    if req then assert(req.itemId==row.itemId) end
                    local ok,c=pcall(require("Modules.AIReferenceContribution").replacement,snapshot,
                        {slot=row.slot,itemId=row.itemId,functions={}},gameVersion,versions,
                        function(original)
                            local raw=M.render(entry,original,bases,parseItem)
                            if raw then
                                if req then
                                    local valid,result=pcall(function()
                                        return require("Modules.AIReferenceModifiers").catalogueEvidence(req,parseItem(raw))
                                    end)
                                    if valid then evidence=result end
                                end
                                return raw,entry.name
                            end
                        end,"catalogue_candidate")
                    if ok and c and not seen[c.hash] then
                        seen[c.hash]=true;c.catalogueName=entry.name;c.catalogueBase=entry.base;c.roleMatches=0;c.mechanicalEvidence=evidence
                        out[#out+1]=c
                    else skipped=skipped+1 end
                end
            end
        else skipped=skipped+1 end
    end
    return out,skipped
end
function M.variantStart(snapshot,reference,gameVersion,versions,catalogue,bases,parseItem)
    local t,b=reference.target,reference.baseline
    assert(reference.state=="complete" and t.sourceCommit==b.sourceCommit
        and t.inputSHA256==b.hash and hash(snapshot.raw)==t.inputSHA256
        and t.minimumDPS==b.dps and t.minimumEHP==b.ehp and t.assumptions==b.context.assumptions
        and b.stats.AIAssessmentPreservation==7 and b.stats.AIAssessmentReferenceMet==1)
    local view=require("Modules.AIReferenceMarket").inspect(reference,snapshot,1)
    local req=reference.modifierRequirements
    if req then assert(req.sourceCommit==t.sourceCommit and req.inputSHA256==t.inputSHA256
        and req.needsWholeBuildRetest and req.recommendationEligible==0) end
    local out,skipped=M.selectVariants(snapshot,view,gameVersion,versions,catalogue,bases,parseItem,req)
    return {target=t,baseline=b,native=reference.native,candidates=out,results={},index=1,
        state=#out>0 and "ready" or "complete",pairedGroupsDeferred=skipped,marketConfirmed=0,recommendationEligible=0}
end
function M.nativeVariants(snapshot,reference,gameVersion,versions)
    return M.variantStart(snapshot,reference,gameVersion,versions,data.uniques,data.itemBases,function(raw)
        local item=new("Item"):Item(raw)
        if item.base then item:BuildModList() end
        return item
    end)
end
function M.advance(run,channel)
    require("Modules.AIReferenceContribution").advance(run,channel)
end
function M.summary(run)
    local out={measured=0,configuredEquivalent=0,unavailable=0,marketConfirmed=0,recommendationEligible=0}
    for _,r in ipairs(run.results) do
        if type(r.dps)=="number" and type(r.ehp)=="number" then
            out.measured=out.measured+1
            if r.status=="no_measured_loss" and r.preservation==7 and r.contextSame and r.skillSame
                and r.enemySame and r.skillCoverageChanged==false and #(r.failed or {})==0
                and #(r.unknown or {})==0 and r.dps>=run.target.minimumDPS and r.ehp>=run.target.minimumEHP then
                out.configuredEquivalent=out.configuredEquivalent+1
            end
        else out.unavailable=out.unavailable+1 end
    end
    return out
end
function M.fixture()
    local n=0;local function check(v) assert(v,"alternative fixture "..(n+1));n=n+1 end
    local hat={type="Helmet",socketLimit=4}
    local other={type="Helmet",socketLimit=4}
    local ring={type="Ring",socketLimit=0}
    local bases={Hat=hat,Cap=other,Ring=ring}
    local catalogue={helmet={"New Hat\nHat\n+20 to Strength","Old Hat\nHat\n+10 to Strength",
        "Cap Life\nCap\n+20 to maximum Life","Lost Hat\nHat\nSource: No longer obtainable",
        "Future Hat\nHat\nUnreleased: true"},ring={"Ring Thing\nRing\n+10 to Strength"}}
    local row={slot="Helmet",itemId=7,functionalRank=1,partners={},requirements={{role="attributes"}},
        descriptor={base="Hat",name="Old Hat"}}
    local r=M.rank(row,catalogue,bases)
    check(#r==3 and r[1].name=="Old Hat" and r[2].name=="New Hat" and r[3].name=="Cap Life")
    check(r[1].matches==1 and r[3].matches==0)
    row.descriptor.base="Missing";check(#M.rank(row,catalogue,bases)==0);row.descriptor.base="Hat"
    local function parse(s)
        local name,base=header(s:gsub("^Rarity: UNIQUE\n",""))
        local item={title=name,baseName=base,base=bases[base],rarity="UNIQUE",
            sockets={{color="R",group=0},{color="G",group=0}},abyssalSocketCount=0}
        if s:find("INVALID",1,true) then item.corrupted=true end
        if s:find("LEGACY",1,true) then item.variantList={"Pre 3.0.0","Current"};item.variant=1 end
        if s:find("Abyss",1,true) then item.sockets[1].color="A" end
        if s:find("TOO MANY",1,true) then for i=3,5 do item.sockets[i]={color="R",group=0} end end
        if s:find("CHANGED",1,true) then item.sockets[2].color="B" end
        if s:find("CurrentOnly",1,true) then item.variantList={"Pre","Current"};item.variant=2 end
        function item:BuildRaw() return "Rarity: UNIQUE\n"..name.."\n"..base.."\nSockets: R-G\nImplicits: 0" end
        return item
    end
    local old={"Rarity: UNIQUE\nOld Hat\nHat\nSockets: R-G\nImplicits: 1\n+10 to Strength"}
    check(M.render(r[2],old,bases,parse)=="Rarity: UNIQUE\nNew Hat\nHat\nSockets: R-G\nImplicits: 0")
    check(M.render(r[2],{"Rarity: UNIQUE\nOld Hat\nHat\nAbyss"},bases,parse)==nil)
    check(M.render(r[2],{"Rarity: UNIQUE\nOld Hat\nHat\nTOO MANY"},bases,parse)==nil)
    check(M.render(r[2],{"Rarity: UNIQUE\nOld Hat\nHat\nCHANGED"},bases,parse)==nil)
    local entry={name="New Hat",base="Hat",raw="New Hat\nHat\nINVALID"}
    check(M.render(entry,old,bases,parse)==nil)
    entry.raw="New Hat\nHat\nLEGACY";check(M.render(entry,old,bases,parse)==nil)
    entry.raw="New Hat\nHat\nCurrentOnly";check(M.render(entry,old,bases,parse)~=nil)
    entry.raw="New Hat\nRing";check(M.render(entry,old,bases,parse)==nil)
    check(M.render(r[2],{},bases,parse)==nil)
    check(M.render(r[2],old,bases,function() error("parse") end)==nil)
    local raw='<PathOfBuilding><Build level="100" targetVersion="3_0" mainSocketGroup="1"/><Items activeItemSet="1"><Item id="7">'..old[1]..'</Item><Item id="8">Rarity: UNIQUE\nRing Thing\nRing</Item><ItemSet id="1"><Slot name="Helmet" itemId="7"/><Slot name="Ring 1" itemId="8"/></ItemSet><ItemSet id="2"><Slot name="Helmet" itemId="7"/></ItemSet></Items><Skills activeSkillSet="1"><SkillSet id="1"><Skill/></SkillSet></Skills><Tree activeSpec="1"><Spec treeVersion="3_30"/></Tree><Config activeConfigSet="1"><ConfigSet id="1"/></Config></PathOfBuilding>'
    local snap={raw=raw,path="C:/fixture.xml"}
    local versions={["3_30"]=true}
    local contribution=require("Modules.AIReferenceContribution")
    local function replace(slot,id,kind)
        return contribution.replacement(snap,{slot=slot,itemId=id,functions={}},"3_0",versions,
            function(original) return M.render(r[2],original,bases,parse),"New Hat" end,kind)
    end
    check(not pcall(replace,"Helmet",7,nil))
    local c=replace("Helmet",7,"catalogue_candidate")
    check(c.replacementId==9 and c.itemId==7 and c.snapshot.raw:find('name="Helmet" itemId="9"',1,true))
    check(c.snapshot.raw:find('name="Helmet" itemId="7"',1,true) and c.snapshot.raw:find(old[1],1,true) and snap.raw==raw)
    check(c.cost.status=="unknown" and c.cost.marketConfirmed==0 and c.hash==hash(c.snapshot.raw))
    check(not pcall(replace,"Helmet",8,"catalogue_candidate"))
    check(not pcall(replace,"Jewel 1",7,"catalogue_candidate"))
    local view={rows={row},groups={{key="Helmet",slots={"Helmet"},rows={row},mechanicDisposition="evidence_review_required",priced=0,complete=false}},marketConfirmed=0,recommendationEligible=0}
    row.status="unknown"
    local rows,skipped=M.select(snap,view,"3_0",versions,catalogue,bases,parse)
    check(#rows==1 and skipped==0 and rows[1].catalogueName=="Old Hat" and rows[1].cost.status=="unknown")
    local evidence={bySlot={Helmet={itemId=7,required={{nativeStats={"UnknownStat"}}},review={},unmeasured={}}}}
    rows,skipped=M.select(snap,view,"3_0",versions,catalogue,bases,parse,evidence)
    check(#rows==1 and rows[1].mechanicalEvidence.required==1 and rows[1].mechanicalEvidence.unresolved==1)
    local second={slot="Ring 1",itemId=8,functionalRank=2,partners={Helmet=true},requirements={},status="unknown",descriptor={base="Ring",name="Ring Thing"}}
    row.partners={["Ring 1"]=true};view.rows[2]=second;view.groups[1].key="Helmet + Ring 1";view.groups[1].slots[2]="Ring 1";view.groups[1].rows[2]=second
    rows,skipped=M.select(snap,view,"3_0",versions,catalogue,bases,parse)
    check(#rows==0 and skipped==1)
    local pairedRaw=raw:gsub('name="Helmet" itemId="7"','name="Ring 2" itemId="7"')
    local pairedSnap={raw=pairedRaw,path=snap.path}
    local rr1={slot="Ring 1",itemId=8,functionalRank=1,partners={["Ring 2"]=true},requirements={},
        status="unknown",descriptor={base="Ring",name="Ring Thing"}}
    local rr2={slot="Ring 2",itemId=7,functionalRank=2,partners={["Ring 1"]=true},requirements={},
        status="unknown",descriptor={base="Hat",name="Old Hat"}}
    local pv={rows={rr1,rr2},groups={{key="Ring 1 + Ring 2",slots={"Ring 1","Ring 2"},rows={rr1,rr2},
        mechanicDisposition="evidence_review_required",priced=0,complete=false}},marketConfirmed=0,recommendationEligible=0}
    -- Synthetic parse has two sockets on every item; the Ring base allows none,
    -- so no partially generated pair can enter the calculation queue.
    local paired,missing=M.select(pairedSnap,pv,"3_0",versions,catalogue,bases,parse,{bySlot={},compoundComplete=true})
    check(#paired==0 and missing==1)
    -- Complete pair: both native-rendered definitions appended, old items retained.
    local realPair=pairedRaw:gsub("Old Hat\nHat\nSockets: R%-G\nImplicits: 1\n%+10 to Strength","Other Ring\nRing\nImplicits: 0")
    rr2.descriptor={base="Ring",name="Other Ring"}
    local rings={ring={"Ring Thing\nRing\n+10 to Strength","Other Ring\nRing\n+20 to Strength","Third Ring\nRing\n+30 to Strength"}}
    local function ringParser(s)
        local name,base=header(s:gsub("^Rarity: UNIQUE\n",""))
        local item={title=name,baseName=base,base=bases[base],rarity="UNIQUE",sockets={},abyssalSocketCount=0}
        function item:BuildRaw() return "Rarity: UNIQUE\n"..name.."\n"..base.."\nImplicits: 0" end
        return item
    end
    paired,missing=M.select({raw=realPair,path=snap.path},pv,"3_0",versions,rings,bases,ringParser,{bySlot={},compoundComplete=true})
    check(#paired==1 and missing==0 and #paired[1].changes==2 and paired[1].changes[1].replacementId~=paired[1].changes[2].replacementId)
    local run={target={minimumDPS=100,minimumEHP=200},results={}}
    local function measured(d,e,state)
        return {dps=d,ehp=e,status=state,preservation=7,contextSame=true,skillSame=true,enemySame=true,skillCoverageChanged=false,failed={},unknown={}}
    end
    run.results={measured(100,200,"no_measured_loss"),measured(99,200,"performance_loss"),{status="native_unavailable"}}
    local s=M.summary(run);check(s.measured==2 and s.configuredEquivalent==1 and s.unavailable==1)
    run.results[1].contextSame=false;check(M.summary(run).configuredEquivalent==0)
    run.results[1].contextSame=true;run.results[1].failed={"activation"};check(M.summary(run).configuredEquivalent==0)
    run.results[1].failed={};run.results[1].ehp=199;check(M.summary(run).configuredEquivalent==0)
    run.results[1].ehp=200;run.results[1].preservation=6;check(M.summary(run).configuredEquivalent==0)
    check(s.marketConfirmed==0 and s.recommendationEligible==0)
    local vrow={slot="Helmet",itemId=7,descriptor={base="Hat",name="Old Hat",rarity="UNIQUE"}}
    local vv={groups={{rows={vrow}}}}
    local variants={helmet={"Replica Old Hat\nHat\n+20 to Strength","Old Hat\nHat\n+10 to Strength","Replica Old Hat\nCap\n+10 to Strength","Replica Old Hat\nHat\nUnreleased: true"}}
    local vc,vs=M.selectVariants(snap,vv,"3_0",versions,variants,bases,parse,evidence)
    check(#vc==1 and vs==0 and vc[1].catalogueName=="Replica Old Hat" and vc[1].mechanicalEvidence.unresolved==1)
    check(vc[1].snapshot.raw:find('name="Helmet" itemId="9"',1,true) and snap.raw==raw)
    vv.groups[1].rows[2]=second
    vc,vs=M.selectVariants(snap,vv,"3_0",versions,variants,bases,parse,evidence)
    check(#vc==0 and vs==1)
    return n,n
end
return M
