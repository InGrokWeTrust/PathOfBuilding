-- Reference-only modifier-line ablation. Native {disabled} keeps saved
-- ModRange indices, item identity and every other XML byte intact.
-- A line is not necessarily a complete affix. No legal item is generated.
local M={}
local hash=function(s) return require("sha2").sha256(s) end
local lists={"enchantModLines","scourgeModLines","implicitModLines","explicitModLines","crucibleModLines","classRequirementModLines","buffModLines"}
local function trim(s) return (s:match("^%s*(.-)%s*$")) end
local function strip(s) return trim((s:gsub("%b{}",""))) end
local function int(n) return type(n)=="number" and n%1==0 and n>=1 and n<=1000000 end
local function unique(parent,tag,id)
    local found
    for _,node in ipairs(parent or {}) do
        if type(node)=="table" and node.elem==tag and (not id or tonumber(node.attrib.id)==id) then
            assert(not found);found=node
        end
    end
    return assert(found)
end
local function parse(raw)
    local xml,err=common.xml.ParseXML(raw)
    assert(not err and type(xml)=="table" and xml[1].elem=="PathOfBuilding")
    return xml[1]
end
local function itemText(node)
    local raw
    for _,child in ipairs(node) do
        if type(child)=="string" then assert(not raw);raw=child
        else assert(type(child)=="table" and child.elem=="ModRange") end
    end
    assert(type(raw)=="string" and #raw>0 and #raw<=16384)
    return raw
end
local function equal(a,b)
    if type(a)~=type(b) then return false end
    if type(a)~="table" then return a==b end
    for k,v in pairs(a) do if not equal(v,b[k]) then return false end end
    for k in pairs(b) do if a[k]==nil then return false end end
    return true
end
local function nativeParse(raw,node)
    local item=new("Item"):Item("")
    item.id=tonumber(node.attrib.id)
    item:ParseRaw(raw)
    return item
end
local function flags(m)
    return {line=m.line,disabled=m.disabled==true,crafted=m.crafted==true,fractured=m.fractured==true,
        enchant=m.enchant==true,scourge=m.scourge==true,crucible=m.crucible==true,
        vestigial=m.vestigial==true,custom=m.custom==true,mutated=m.mutated==true,
        synthesis=m.synthesis==true,exarch=m.exarch==true,eater=m.eater==true,
        prefix=m.prefix==true,suffix=m.suffix==true,unscalable=m.unscalable==true,
        modGroup=m.modGroup,range=m.range,rangeFromValue=m.rangeFromValue,
        corruptedRange=m.corruptedRange,variantList=m.variantList,versionList=m.versionList,
        variantGroupList=m.variantGroupList,modTags=m.modTags,extra=m.extra,addedFromBase=m.addedFromBase}
end
local function projection(item)
    assert(type(item)=="table" and item.base and type(item.baseName)=="string")
    local out={}
    for _,key in ipairs(lists) do
        local src=item[key] or {};assert(type(src)=="table" and #src<=128)
        out[key]={}
        for i,m in ipairs(src) do
            assert(type(m.line)=="string" and #m.line<=2048)
            out[key][i]=flags(m)
        end
    end
    return out
end
-- Conservative research hints from the actual modifier text. These are not
-- native source attribution and do not imply a proven interaction.
function M.hints(line)
    local l=line:lower()
    local out={}
    local function add(role,yes) if yes then out[#out+1]=role end end
    local function has(s) return l:find(s,1,true)~=nil end
    add("mana_exception",has("insufficient mana"))
    add("damage_type_restriction",has("cannot deal") and has("damage"))
    add("ring_reflection",has("reflects opposite ring"))
    add("modifier_magnitude",has("modifier magnitudes") or has("effect of suffixes") or has("effect of prefixes"))
    add("attribute_scaling",has("strength") and (has(" per ") or has("strength's damage bonus")))
    add("damage_conversion_or_scaling",has("arcane might") or has("double damage") or has("damage taken as") or has("penetrate"))
    add("granted_skill_or_passive",has("trigger level") or has("allocates ") or has("grants level"))
    add("conditional_effect",has(" when ") or has(" if ") or has(" during ") or has("souls"))
    add("socket_or_quality",has("socketed") or has("quality"))
    add("defence",has("block") or has("maximum life") or has("resistance") or has("damage taken"))
    add("resource",has("mana") or has("leech") or has("reservation"))
    add("attribute",has("strength") or has("attributes") or has("dexterity") or has("intelligence"))
    return out
end
local function highPriority(hints)
    for _,v in ipairs(hints) do
        if v=="mana_exception" or v=="damage_type_restriction" or v=="ring_reflection"
            or v=="modifier_magnitude" or v=="attribute_scaling" or v=="damage_conversion_or_scaling"
            or v=="granted_skill_or_passive" then return 1 end
    end
    return #hints>0 and 2 or 3
end
local function nativeNames(m)
    local seen,out={},{}
    for _,v in ipairs(m.modList or {}) do
        local n=v.name
        if type(n)=="string" and #n<=100 and not n:find("[%c%^<>]") and not seen[n] then
            seen[n]=true;out[#out+1]=n
        end
    end
    table.sort(out)
    return out
end
-- Strict mechanical identity for critical lines. Native stat names alone
-- omit tags, conditions, types and scaling divisors. Canonicalise the complete
-- parsed mod payload (except the item instance's provenance source).
-- Unknown/complex non-serialisable values fail closed.
local function canonical(value,depth,seen,budget,rootMod)
    assert(depth<=12 and budget.n<2048);budget.n=budget.n+1
    local t=type(value)
    if t=="string" then assert(#value<=2048);return "s"..#value..":"..value end
    if t=="number" then assert(value==value and math.abs(value)<math.huge);return "n"..string.format("%.17g",value)..";" end
    if t=="boolean" then return value and "t" or "f" end
    assert(t=="table" and not seen[value]);seen[value]=true
    local entries={}
    for k,v in pairs(value) do
        if not (rootMod and k=="source") then
            assert(type(k)=="string" or type(k)=="number")
            entries[#entries+1]=canonical(k,depth+1,seen,budget,false)..canonical(v,depth+1,seen,budget,false)
        end
    end
    table.sort(entries);seen[value]=nil
    return "{"..table.concat(entries).."}"
end
function M.signature(m)
    local ok,s=pcall(function()
        assert(type(m.line)=="string" and #m.line<=2048 and not m.disabled and not m.extra
            and type(m.modList)=="table" and #m.modList>0 and #m.modList<=64)
        local parts={}
        for _,mod in ipairs(m.modList) do
            parts[#parts+1]=canonical(mod,0,{}, {n=0},true)
        end
        table.sort(parts)
        return hash(trim(m.line:lower():gsub("%s+"," ")).."\0"..table.concat(parts))
    end)
    return ok and s or nil
end
local function kind(key,m,item)
    if m.vestigial then return "vestigial" end
    if m.fractured then return "fractured" end
    if m.exarch or m.eater then return "eldritch" end
    if m.synthesis then return "synthesised" end
    if m.crafted then return "crafted" end
    if key=="implicitModLines" and item.corrupted then return "implicit_on_corrupted_item" end
    return key:gsub("ModLines$","")
end
-- Native parser-handled structural mechanics are not ordinary stat lines.
local function structural(line)
    local l=line:lower()
    if l:match("^[%+%-]%d+ prefix modifiers? allowed$") then return "prefix_limit" end
    if l:match("^[%+%-]%d+ suffix modifiers? allowed$") then return "suffix_limit" end
    if l=="implicit modifiers cannot be changed" then return "implicit_lock" end
    if l:match("^%d+%% increased suffix modifier magnitudes$") or
        l:match("^%d+%% increased explicit modifier magnitudes$") then return "magnitude" end
    if l=="reflects opposite ring" then return "reflection" end
    if l:match("^melee hits have %d+%% chance to fortify$") then return "conditional_fortify" end
    if l:gsub("%s+"," ")=="strength's damage bonus instead grants 3% increased melee physical damage per 10 strength" then return "strength_override" end
end
M.structural=structural
local function unsupported(key,m,item)
    if m.disabled then return "already_disabled" end
    if key=="buffModLines" or key=="classRequirementModLines" then return "special_native_line" end
    if m.addedFromBase then return "base_generated" end
    if m.extra or #(m.modList or {})==0 then return "unparsed_or_structural" end
    if m.variantList or m.versionList or m.variantGroupList or item.usesVariantGroups then return "variant_deferred" end
    if m.mutated or m.custom or m.modGroup or m.line:find("[\r\n]") then return "compound_or_special_deferred" end
end
-- Locate only the exact selected item definition, never a substring in an
-- item set or another item. Decode only standard XML entities for matching.
local function decode(s)
    local named={amp="&",lt="<",gt=">",apos="'",quot='"'}
    return (s:gsub("&(%a+);",function(k) return named[k] or "&"..k..";" end))
end
local function span(raw,id)
    local first,last,cursor
    cursor=1
    while true do
        local a,b=raw:find("<Item%s+[^<>]*>",cursor)
        if not a then break end
        if tonumber(raw:sub(a,b):match('%sid="(%d+)"'))==id then
            assert(not first)
            first=b+1;last=assert(raw:find("</Item>",first,true))-1
        end
        cursor=b+1
    end
    assert(first and last)
    return first,last
end
function M.disable(raw,id,line)
    assert(type(raw)=="string" and int(id) and type(line)=="string" and #line<=2048
        and #line>0 and not line:find("[\r\n]"))
    local first,last=span(raw,id)
    local body=raw:sub(first,last)
    local at
    for offset,s in body:gmatch("()([^\r\n]+)") do
        if not s:find("<",1,true) and strip(decode(s))==trim(line) then
            assert(not at and not s:find("{disabled}",1,true))
            at=first+offset-1+#(s:match("^%s*"))
        end
    end
    assert(at)
    return raw:sub(1,at-1).."{disabled}"..raw:sub(at)
end
-- Compare the complete parsed item-node and native line inventory. No XML
-- children, range values, socket layout, variant or item selection can drift.
function M.candidate(snapshot,row,gameVersion,versions,parseItem,extended)
    local ref=require("Modules.AIReferenceReplication")
    local root=parse(snapshot.raw)
    local items=unique(root,"Items")
    local set=unique(items,"ItemSet",snapshot.meta.itemSet)
    local matches=0
    for _,n in ipairs(set) do
        if type(n)=="table" and n.elem=="Slot" and tonumber(n.attrib.itemId)==row.itemId then
            assert(n.attrib.name==row.slot);matches=matches+1
        end
    end
    assert(matches==1)
    local before=unique(items,"Item",row.itemId)
    for k in pairs(before.attrib) do assert(k=="id") end
    local oldText=itemText(before)
    assert(hash(oldText)==row.itemHash)
    local old=parseItem(oldText,before)
    local op=projection(old)
    local mod=assert((old[row.list] or {})[row.lineIndex])
    local special=structural(row.line)
    local allowed=extended and (special=="magnitude" or special=="strength_override") and not mod.disabled
        and not mod.addedFromBase and not mod.variantList and not mod.versionList
        and not mod.variantGroupList and not old.usesVariantGroups and not mod.mutated and not mod.custom
    assert(mod.line==row.line and (not unsupported(row.list,mod,old) or allowed))
    local raw
    if allowed and special=="strength_override" and row.line:find("\n",1,true) then
        -- Exact two-line native modifier. Only the first physical line gets
        -- disabled, and the complete parsed projection below must agree.
        local first,second=row.line:match("^([^\r\n]+)\n([^\r\n]+)$")
        assert(first and second and mod.modList and #mod.modList>0 and not mod.extra)
        local a,b=span(snapshot.raw,row.itemId)
        local body=snapshot.raw:sub(a,b)
        local previous,count=nil,0
        for l in body:gmatch("[^\r\n]+") do
            local normalized=strip(decode(l))
            if previous==first and normalized==second then count=count+1 end
            previous=normalized
        end
        assert(count==1)
        raw=M.disable(snapshot.raw,row.itemId,first)
    else raw=M.disable(snapshot.raw,row.itemId,row.line) end
    local cm=assert(ref.inspect(raw,gameVersion,versions))
    for k,v in pairs(snapshot.meta) do if k~="bytes" then assert(cm[k]==v) end end
    local afterRoot=parse(raw)
    local after=unique(unique(afterRoot,"Items"),"Item",row.itemId)
    local text=itemText(after)
    assert(#text==#oldText+#"{disabled}")
    local new=parseItem(text,after)
    assert(old.base==new.base and old.baseName==new.baseName and old.rarity==new.rarity
        and old.name==new.name and equal(old.sockets,new.sockets) and old.variant==new.variant
        and old.corrupted==new.corrupted and old.mirrored==new.mirrored)
    local np=projection(new)
    op[row.list][row.lineIndex].disabled=true
    assert(equal(op,np))
    if allowed and special=="magnitude" then
        -- Item:ParseRaw records these in modMagnitudeMods, not modList.
        -- Require precisely one native magnitude record to disappear.
        assert(type(old.modMagnitudeMods)=="table" and type(new.modMagnitudeMods)=="table"
            and #old.modMagnitudeMods==#new.modMagnitudeMods+1)
        local matches=0
        for i=1,#old.modMagnitudeMods do
            local remaining={}
            for j,v in ipairs(old.modMagnitudeMods) do if i~=j then remaining[#remaining+1]=v end end
            if equal(remaining,new.modMagnitudeMods) then matches=matches+1 end
        end
        assert(matches==1)
    end
    -- Restore the one changed string in the candidate tree and require
    -- structural equality, including all ModRange children and other items.
    local replaced=0
    for i,v in ipairs(after) do
        if type(v)=="string" then after[i]=oldText;replaced=replaced+1 end
    end
    assert(replaced==1 and equal(root,afterRoot))
    return {slot=row.slot,itemId=row.itemId,replacementId=row.itemId,
        hash=hash(raw),snapshot={raw=raw,meta=cm,path=snapshot.path},
        cost={status="unknown",marketConfirmed=0},functions=row.itemFunctions}
end
function M.inventory(snapshot,view,parseItem)
    local items=unique(parse(snapshot.raw),"Items")
    local out,unavailable={},0
    for _,r in ipairs(view.rows) do
        local ok,rows=pcall(function()
            local node=unique(items,"Item",r.itemId)
            local raw=itemText(node)
            local item=parseItem(raw,node)
            local p=projection(item)
            local result={}
            local plain=true
            for k in pairs(node.attrib) do if k~="id" then plain=false end end
            for _,key in ipairs(lists) do
                for i,m in ipairs(item[key] or {}) do
                    local h=M.hints(m.line)
                    result[#result+1]={slot=r.slot,itemId=r.itemId,list=key,lineIndex=i,line=m.line,
                        itemHash=hash(raw),kind=kind(key,m,item),hints=h,nativeStats=nativeNames(m),signature=M.signature(m),
                        priority=highPriority(h),functionalRank=r.functionalRank,partners=r.partners,
                        construction={prefixLimit=item.prefixes and item.prefixes.limit,
                            suffixLimit=item.suffixes and item.suffixes.limit,implicitLocked=item.implicitsCannotBeChanged==true},
                        itemFunctions=r.requirements,state=plain and (unsupported(key,m,item) or "pending") or "variant_deferred",
                        recommendationEligible=0}
                end
            end
            assert(#result>0 and #result<=256 and p)
            return result
        end)
        if ok then for _,row in ipairs(rows) do out[#out+1]=row end
        else unavailable=unavailable+1 end
    end
    assert(#out<=1024)
    table.sort(out,function(a,b)
        if a.priority~=b.priority then return a.priority<b.priority end
        if a.functionalRank~=b.functionalRank then return a.functionalRank<b.functionalRank end
        if a.slot~=b.slot then return a.slot<b.slot end
        if a.list~=b.list then return a.list<b.list end
        return a.lineIndex<b.lineIndex
    end)
    return out,unavailable
end
-- One bounded batch, with remaining rows explicitly pending. No additive
-- prediction or automatic replacement. Original target stays immutable.
function M.nextBatch(run,snapshot,gameVersion,versions,parseItem)
    assert(run.state=="complete" and hash(snapshot.raw)==run.target.inputSHA256)
    run.candidates={};run.results={};run.index=1;run.job=nil
    for i,row in ipairs(run.rows) do
        if row.state=="pending" and #run.candidates<16 then
            local ok,c=pcall(M.candidate,snapshot,row,gameVersion,versions,parseItem)
            if ok and c then
                c.rowIndex=i;run.candidates[#run.candidates+1]=c;row.state="queued"
            else row.state="isolation_unverified" end
        end
    end
    run.state=#run.candidates>0 and "ready" or "complete"
end
function M.start(snapshot,reference,gameVersion,versions,parseItem)
    local t,b=reference.target,reference.baseline
    assert(reference.state=="complete" and t.sourceCommit==b.sourceCommit
        and t.inputSHA256==b.hash and hash(snapshot.raw)==t.inputSHA256
        and t.minimumDPS==b.dps and t.minimumEHP==b.ehp and t.assumptions==b.context.assumptions
        and b.stats.AIAssessmentPreservation==7 and b.stats.AIAssessmentReferenceMet==1)
    local view=require("Modules.AIReferenceMarket").inspect(reference,snapshot,1)
    local rows,unavailable=M.inventory(snapshot,view,parseItem)
    local run={target=t,baseline=b,native=reference.native,rows=rows,unavailableItems=unavailable,
        state="complete",marketConfirmed=0,recommendationEligible=0}
    M.nextBatch(run,snapshot,gameVersion,versions,parseItem)
    return run
end
function M.nativeStart(snapshot,reference,gameVersion,versions)
    return M.start(snapshot,reference,gameVersion,versions,nativeParse)
end
function M.nativeNext(run,snapshot,gameVersion,versions)
    return M.nextBatch(run,snapshot,gameVersion,versions,nativeParse)
end
function M.classify(row,result,baseline)
    local out={classification="unmeasured",action="retain_until_evidenced",
        hints=row.hints,nativeStats=row.nativeStats,partners=row.partners,itemRequirements=row.itemFunctions,
        dependencyScope="item_level_hints",recommendationEligible=0}
    if result and result.status=="native_unavailable" and result.diagnostic=="assessment_zero_dps" then
        out.classification="zero_dps_dependency";out.action="preserve_damage_generation_or_prove_compensation"
        out.diagnosticOnly=true;out.observedZeroDPS=true
        return out
    end
    if not result or type(result.dps)~="number" or type(result.ehp)~="number" or result.preservation~=7 then return out end
    out.dpsDelta=result.dpsDelta;out.ehpDelta=result.ehpDelta
    out.comparable=result.contextSame==true and result.skillSame==true and result.enemySame==true
        and result.skillCoverageChanged==false
    local new={}
    for _,k in ipairs(result.failed or {}) do
        if baseline.stats[k]==1 then new[#new+1]=k end
    end
    out.newFailures=new
    if #new>0 then
        out.classification="new_viability_failure";out.action="preserve_function_or_prove_compensation"
    elseif not out.comparable or #(result.failed or {})>0 or #(result.unknown or {})>0 then
        out.classification="context_or_gate_review"
    elseif result.dpsDelta<0 or result.ehpDelta<0 then
        out.classification="measured_performance_loss";out.action="retain_or_compensate_both_floors"
    elseif result.dpsDelta>0 or result.ehpDelta>0 then
        out.classification="improvement_hypothesis";out.action="retest_legal_alternative"
    else
        out.classification="no_measured_loss";out.action="retest_before_removal"
    end
    -- Known textual roles are hypotheses; no-loss is not proof of redundancy,
    -- and a linked ring's effect includes the reflected item in this context.
    if #row.hints>0 and out.classification=="no_measured_loss" then out.action="retain_or_retest_function" end
    return out
end
function M.advance(run,channel)
    local before=#run.results
    require("Modules.AIReferenceContribution").advance(run,channel)
    for i=before+1,#run.results do
        local row=(run.compoundActive and run.compoundRows or run.rows)[run.candidates[i].rowIndex]
        row.result=run.results[i]
        row.requirement=M.classify(row,row.result,run.baseline)
        row.state="evaluated"
        -- A single special-line probe can resolve its original deferred row.
        -- Multi-member experiments never overwrite individual measurements.
        if run.compoundActive and #row.members==1 and row.requirement.classification~="unmeasured" then
            local m=row.members[1]
            for _,original in ipairs(run.rows) do
                if original.itemId==m.itemId and original.list==m.list and original.lineIndex==m.lineIndex then
                    original.result=row.result;original.requirement=M.classify(original,row.result,run.baseline);original.state="evaluated"
                end
            end
        end
    end
end
function M.summary(run)
    local out={total=#run.rows,pending=0,queued=0,evaluated=0,measured=0,deferred=0,
        requirePreservation=0,review=0,zeroDPS=0,unavailableItems=run.unavailableItems or 0,recommendationEligible=0}
    for _,r in ipairs(run.rows) do
        if r.state=="pending" then out.pending=out.pending+1
        elseif r.state=="queued" then out.queued=out.queued+1
        elseif r.state=="evaluated" then
            out.evaluated=out.evaluated+1
            local q=r.requirement
            if q.classification=="zero_dps_dependency" then out.zeroDPS=out.zeroDPS+1
            elseif q.classification~="unmeasured" then out.measured=out.measured+1 end
            if q.classification=="new_viability_failure" or q.classification=="measured_performance_loss" or q.classification=="zero_dps_dependency" then
                out.requirePreservation=out.requirePreservation+1
            else out.review=out.review+1 end
        else out.deferred=out.deferred+1 end
    end
    return out
end
-- Requirements consumed by future replacement discovery. No proof of
-- functional equivalence is inferred from text, a single ablation or price.
function M.requirements(run)
    local out={sourceCommit=run.target.sourceCommit,inputSHA256=run.target.inputSHA256,
        bySlot={},compound={},compoundComplete=run.compoundRows~=nil and run.state=="complete",
        recommendationEligible=0,needsWholeBuildRetest=true,complete=false}
    for _,r in ipairs(run.rows) do
        local slot=out.bySlot[r.slot]
        if not slot then
            slot={itemId=r.itemId,partners=r.partners,required={},review={},unmeasured={},construction={},linked={},conditional={},compound={}}
            out.bySlot[r.slot]=slot
        end
        assert(slot.itemId==r.itemId)
        local q=r.requirement
        local evidence={line=r.line,kind=r.kind,nativeStats=r.nativeStats,hints=r.hints,signature=r.signature,
            itemHash=r.itemHash,list=r.list,lineIndex=r.lineIndex,state=r.state,
            diagnostic=r.result and r.result.diagnostic,
            dpsDelta=q and q.dpsDelta,ehpDelta=q and q.ehpDelta,
            comparable=q and q.comparable,newFailures=q and q.newFailures,
            classification=q and q.classification or r.state,
            action=q and q.action or "retain_until_evidenced"}
        local special=structural(r.line)
        local bucket=not q or q.classification=="unmeasured" and true
        if bucket and (special=="prefix_limit" or special=="suffix_limit" or special=="implicit_lock") then
            evidence.constraint=special;evidence.nativeConstruction=r.construction;slot.construction[#slot.construction+1]=evidence
        elseif bucket and special=="reflection" then
            -- Reflection is name-driven in CalcSetup. Disabling the text
            -- is not a valid experiment; evaluate the linked group instead.
            evidence.action="atomic_linked_replacement_and_native_retest";slot.linked[#slot.linked+1]=evidence
        elseif bucket and special=="conditional_fortify" then slot.conditional[#slot.conditional+1]=evidence
        elseif bucket then slot.unmeasured[#slot.unmeasured+1]=evidence
        elseif q.classification=="new_viability_failure" or q.classification=="measured_performance_loss" or q.classification=="zero_dps_dependency" then
            slot.required[#slot.required+1]=evidence
        else slot.review[#slot.review+1]=evidence end
    end
    for _,r in ipairs(run.compoundRows or {}) do
        local q=r.requirement
        local e={label=r.line,classification=q and q.classification or r.state,
            action=q and q.action or "retain_until_evidenced",members=r.members,
            dpsDelta=q and q.dpsDelta,ehpDelta=q and q.ehpDelta,
            diagnostic=r.result and r.result.diagnostic,recommendationEligible=0}
        out.compound[#out.compound+1]=e
        local added={}
        for _,m in ipairs(r.members) do
            local slot=assert(out.bySlot[m.slot])
            if not added[m.slot] then slot.compound[#slot.compound+1]=e;added[m.slot]=true end
        end
    end
    return out
end
-- Review every unmeasured row without attempting unsupported edits.
function M.deferred(run)
    local rows={}
    for _,r in ipairs(run.rows) do
        if r.state~="pending" and r.state~="queued" and
            (r.state~="evaluated" or not r.requirement or r.requirement.classification=="unmeasured") then
            rows[#rows+1]=r
        end
    end
    return rows
end

-- Match native parsed stat identifiers only; presence is not equal magnitude,
-- scope, conditions or function. No text-only match becomes evidence.
function M.catalogueEvidence(requirements,item)
    local out={required=0,matched=0,unresolved=0,review=0,unmeasured=0,recommendationEligible=0}
    if not requirements then return out end
    out.review=#requirements.review;out.unmeasured=#requirements.unmeasured
    out.construction=#(requirements.construction or {});out.linked=#(requirements.linked or {})
    out.conditional=#(requirements.conditional or {});out.compound=#(requirements.compound or {})
    out.criticalMissing=0;out.compoundMatched=0
    local names,signatures={},{}
    for _,key in ipairs(lists) do
        for _,m in ipairs(item[key] or {}) do
            if not m.disabled and not unsupported(key,m,item) then
                for _,n in ipairs(nativeNames(m)) do names[n]=true end
                local sig=M.signature(m);if sig then signatures[sig]=true end
            end
        end
    end
    for _,r in ipairs(requirements.required) do
        out.required=out.required+1
        local match=#r.nativeStats>0
        for _,n in ipairs(r.nativeStats) do if not names[n] then match=false end end
        local critical=r.classification=="zero_dps_dependency" or r.classification=="new_viability_failure"
        if critical then match=match and type(r.signature)=="string" and signatures[r.signature]==true end
        if match then out.matched=out.matched+1 else
            out.unresolved=out.unresolved+1
            if critical then out.criticalMissing=out.criticalMissing+1 end
        end
    end
    -- Compound evidence is a group-level requirement; no additive loss or
    -- claim of magnitude equivalence. Only rank native stat overlap.
    for _,e in ipairs(requirements.compound or {}) do
        if e.classification=="measured_performance_loss" or e.classification=="new_viability_failure" or e.classification=="zero_dps_dependency" then
            for _,m in ipairs(e.members) do
                if m.itemId==requirements.itemId and #m.nativeStats>0 then
                    local match=true
                    for _,n in ipairs(m.nativeStats) do if not names[n] then match=false end end
                    if match then out.compoundMatched=out.compoundMatched+1 end
                end
            end
        end
    end
    return out
end

-- Compose independently verified edits against the evolving isolated XML.
-- All selected slot identities remain identical; the normal contribution
-- evaluator therefore checks every equipped item, including the reflected ring.
function M.compoundCandidate(snapshot,rows,gameVersion,versions,parseItem)
    assert(#rows>=1 and #rows<=4)
    local current=snapshot
    local seen={}
    for _,r in ipairs(rows) do
        local key=r.itemId..":"..r.list..":"..r.lineIndex
        assert(not seen[key]);seen[key]=true
        local original=unique(unique(parse(snapshot.raw),"Items"),"Item",r.itemId)
        assert(hash(itemText(original))==r.itemHash)
        local copy={}
        for k,v in pairs(r) do copy[k]=v end
        local node=unique(unique(parse(current.raw),"Items"),"Item",r.itemId)
        copy.itemHash=hash(itemText(node))
        current=M.candidate(current,copy,gameVersion,versions,parseItem,true).snapshot
    end
    local first=rows[1]
    return {slot=first.slot,itemId=first.itemId,replacementId=first.itemId,
        hash=hash(current.raw),snapshot=current,cost={status="unknown",marketConfirmed=0},
        functions=first.itemFunctions}
end
function M.startCompounds(run,snapshot,gameVersion,versions,parseItem)
    assert(run.state=="complete" and not run.compoundRows and M.summary(run).pending==0
        and hash(snapshot.raw)==run.target.inputSHA256)
    run.compoundRows={};run.candidates={};run.results={};run.index=1;run.job=nil
    run.compoundActive=true
    local function add(label,rows)
        if #rows==0 then return end
        assert(#run.compoundRows<12)
        local first=rows[1]
        local member={}
        for _,r in ipairs(rows) do
            member[#member+1]={slot=r.slot,itemId=r.itemId,line=r.line,nativeStats=r.nativeStats,list=r.list,lineIndex=r.lineIndex}
        end
        local row={slot=first.slot,itemId=first.itemId,line=label,kind="compound",members=member,
            hints=first.hints,nativeStats=first.nativeStats,partners=first.partners,
            itemFunctions=first.itemFunctions,state="isolation_unverified"}
        run.compoundRows[#run.compoundRows+1]=row
        local ok,c=pcall(M.compoundCandidate,snapshot,rows,gameVersion,versions,parseItem)
        if ok then c.rowIndex=#run.compoundRows;run.candidates[#run.candidates+1]=c;row.state="queued" end
    end
    local magnitudes,scaling,boot,override={},{},{},nil
    for _,r in ipairs(run.rows) do
        local special=structural(r.line)
        if special=="magnitude" then magnitudes[#magnitudes+1]=r
        elseif special=="strength_override" then override=r end
        if r.state=="evaluated" then
            local l=r.line:lower()
            if l:match("^%+%d+ to strength$") then scaling[r.slot]=r
            elseif not scaling[r.slot] and l:match("^%d+%% increased strength$") then scaling[r.slot]=r end
            if r.slot=="Boots" and (l:find("cannot deal non-chaos damage",1,true) or
                l:find("chaos damage to attacks per",1,true)) then boot[#boot+1]=r end
        end
    end
    for _,r in ipairs(magnitudes) do
        add(r.slot.." magnitude isolation",{r})
        if scaling[r.slot] then add(r.slot.." magnitude + Strength",{r,scaling[r.slot]}) end
    end
    if override then add("Strength damage bonus override",{override}) end
    if #boot==2 then add("Chaos generation + damage restriction",boot) end
    local shared={}
    for _,slot in ipairs({"Ring 1","Amulet","Body Armour","Belt"}) do
        if scaling[slot] then shared[#shared+1]=scaling[slot] end
    end
    if #shared>=2 then add("Shared Strength sources (reflection retained)",shared) end
    run.state=#run.candidates>0 and "ready" or "complete"
end
function M.nativeCompounds(run,snapshot,gameVersion,versions)
    return M.startCompounds(run,snapshot,gameVersion,versions,nativeParse)
end

function M.fixture()
    local n=0;local function check(v) assert(v,"modifier attribution fixture "..(n+1));n=n+1 end
    local raw='<PathOfBuilding><Build level="100" targetVersion="3_0" mainSocketGroup="1"/><Items activeItemSet="1"><Item id="7">Rarity: UNIQUE\nFixture\nHat\nImplicits: 1\n{vestigial}Trigger Level 10 Void Gaze when you use a Skill\n+20 to Strength\nInsufficient Mana doesn&apos;t prevent your Melee Attacks\n<ModRange id="2" range="0.5"/></Item><Item id="8">Rarity: RARE\nOther\nRing\n+20 to Strength</Item><ItemSet id="1"><Slot name="Helmet" itemId="7"/><Slot name="Ring 1" itemId="8"/></ItemSet><ItemSet id="2"><Slot name="Helmet" itemId="7"/></ItemSet></Items><Skills activeSkillSet="1"><SkillSet id="1"><Skill/></SkillSet></Skills><Tree activeSpec="1"><Spec treeVersion="3_30"/></Tree><Config activeConfigSet="1"><ConfigSet id="1"/></Config></PathOfBuilding>'
    local versions={["3_30"]=true}
    local base={}
    local function parser(s,node)
        local item={base=base,baseName="Hat",rarity="UNIQUE",name="Fixture",sockets={},implicitModLines={},explicitModLines={}}
        for l in s:gmatch("[^\r\n]+") do
            local line=strip(l)
            if line:match("^Trigger") or line:match("^%+20") or line:match("^Insufficient") then
                local m={line=line,modList={{name="FixtureStat"}},range=0.5,
                    disabled=l:find("{disabled}",1,true)~=nil,vestigial=l:find("{vestigial}",1,true)~=nil}
                local list=line:match("^Trigger") and item.implicitModLines or item.explicitModLines
                list[#list+1]=m
            end
        end
        return item
    end
    local meta=assert(require("Modules.AIReferenceReplication").inspect(raw,"3_0",versions))
    local snapshot={raw=raw,meta=meta,path="C:/fixture.xml"}
    local view={rows={{slot="Helmet",itemId=7,functionalRank=1,partners={},requirements={}}}}
    local rows,unavailable=M.inventory(snapshot,view,parser)
    check(#rows==3 and unavailable==0)
    check(rows[1].line:find("Insufficient",1,true) and rows[1].priority==1)
    check(rows[2].kind=="vestigial" and rows[2].hints[1]=="granted_skill_or_passive")
    check(rows[3].nativeStats[1]=="FixtureStat" and rows[3].kind=="explicit")
    local c=M.candidate(snapshot,rows[1],"3_0",versions,parser)
    check(c.replacementId==7 and c.itemId==7 and c.hash==hash(c.snapshot.raw))
    check(c.snapshot.raw:find("{disabled}Insufficient Mana doesn&apos;t",1,true))
    check(c.snapshot.raw:find('<ModRange id="2" range="0.5"/>',1,true) and snapshot.raw==raw)
    check(c.snapshot.raw:gsub("{disabled}","")==raw)
    check(M.candidate(snapshot,rows[2],"3_0",versions,parser).snapshot.raw:find("{disabled}{vestigial}",1,true))
    check(M.candidate(snapshot,rows[3],"3_0",versions,parser).snapshot.raw:find("{disabled}+20",1,true))
    check(not pcall(M.disable,raw,7,"missing"))
    check(not pcall(M.disable,raw,7,"+20 to Strength\nOther"))
    check(not pcall(M.disable,raw:gsub("%+20 to Strength","+20 to Strength\n+20 to Strength",1),7,"+20 to Strength"))
    check(not pcall(M.disable,c.snapshot.raw,7,rows[1].line))
    local function badParser(s,node)
        local item=parser(s,node)
        if s:find("{disabled}",1,true) then item.explicitModLines[1].range=0.7 end
        return item
    end
    check(not pcall(M.candidate,snapshot,rows[1],"3_0",versions,badParser))
    rows[1].itemHash=string.rep("x",64);check(not pcall(M.candidate,snapshot,rows[1],"3_0",versions,parser))
    rows[1].itemHash=rows[2].itemHash
    local t={inputSHA256=hash(raw)}
    local b={stats={MainSkillManaAffordable=1}}
    local run={target=t,baseline=b,rows=rows,state="complete"}
    M.nextBatch(run,snapshot,"3_0",versions,parser)
    check(#run.candidates==3 and run.state=="ready" and M.summary(run).queued==3)
    local function result(d,e)
        return {dps=100+d,ehp=200+e,dpsDelta=d,ehpDelta=e,preservation=7,contextSame=true,
            skillSame=true,enemySame=true,skillCoverageChanged=false,failed={},unknown={}}
    end
    local r=result(-1,0);r.failed={"MainSkillManaAffordable"}
    check(M.classify(rows[1],r,b).classification=="new_viability_failure")
    r.failed={};check(M.classify(rows[1],r,b).classification=="measured_performance_loss")
    r.contextSame=false;check(M.classify(rows[1],r,b).classification=="context_or_gate_review")
    check(M.classify(rows[1],result(0,0),b).action=="retain_or_retest_function")
    check(M.classify(rows[1],result(1,0),b).classification=="improvement_hypothesis")
    check(M.classify(rows[1],nil,b).classification=="unmeasured")
    r=result(0,0);r.failed={"Other"};check(M.classify(rows[1],r,b).classification=="context_or_gate_review")
    r=result(0,0);r.unknown={"Other"};check(M.classify(rows[1],r,b).classification=="context_or_gate_review")
    check(M.classify(rows[1],result(1,-1),b).action=="retain_or_compensate_both_floors")
    rows[1].result=result(-1,0);rows[1].requirement=M.classify(rows[1],rows[1].result,b);rows[1].state="evaluated"
    local s=M.summary(run);check(s.evaluated==1 and s.measured==1 and s.requirePreservation==1 and s.recommendationEligible==0)
    check(M.hints("Reflects opposite Ring")[1]=="ring_reflection")
    check(M.hints("100% increased Explicit Modifier magnitudes")[1]=="modifier_magnitude")
    check(M.hints("Cannot deal non-Chaos Damage")[1]=="damage_type_restriction")
    check(M.hints("Adds 1 to 90 Chaos Damage to Attacks per 80 Strength")[1]=="attribute_scaling")
    check(M.hints("Attacks have 150% Arcane Might")[1]=="damage_conversion_or_scaling")
    check(M.summary(run).total==3 and run.target.inputSHA256==hash(raw))
    local req=M.requirements(run)
    check(#req.bySlot.Helmet.required==1 and #req.bySlot.Helmet.unmeasured==2)
    check(req.inputSHA256==t.inputSHA256 and req.needsWholeBuildRetest and not req.complete and req.recommendationEligible==0)
    check(req.bySlot.Helmet.required[1].action=="retain_or_compensate_both_floors")
    check(#M.deferred(run)==0)
    rows[2].state="variant_deferred";rows[3].state="evaluated";rows[3].requirement=M.classify(rows[3],nil,b)
    check(#M.deferred(run)==2)
    req=M.requirements(run)
    check(req.bySlot.Helmet.unmeasured[1].state=="variant_deferred" and req.bySlot.Helmet.required[1].lineIndex==rows[1].lineIndex)
    local ev=M.catalogueEvidence(req.bySlot.Helmet,parser(itemText(unique(unique(parse(raw),"Items"),"Item",7))))
    check(ev.required==1 and ev.matched==1 and ev.unresolved==0 and ev.unmeasured==2 and ev.recommendationEligible==0)
    ev=M.catalogueEvidence(req.bySlot.Helmet,{})
    check(ev.required==1 and ev.matched==0 and ev.unresolved==1)
    local zero=M.classify(rows[1],{status="native_unavailable",diagnostic="assessment_zero_dps"},b)
    check(zero.classification=="zero_dps_dependency" and zero.observedZeroDPS and zero.dpsDelta==nil)
    check(M.classify(rows[1],{status="native_unavailable",diagnostic="assessment_native_mismatch"},b).classification=="unmeasured")
    check(M.structural("-2 Prefix Modifiers allowed")=="prefix_limit" and M.structural("Implicit Modifiers Cannot Be Changed")=="implicit_lock")
    check(M.structural("Reflects opposite Ring")=="reflection" and M.structural("50% increased Suffix Modifier magnitudes")=="magnitude")
    local joint=M.compoundCandidate(snapshot,{rows[1],rows[2]},"3_0",versions,parser)
    check(joint.snapshot.raw:gsub("{disabled}","")==raw and #joint.snapshot.raw==#raw+20)
    check(not pcall(M.compoundCandidate,snapshot,{rows[1],rows[1]},"3_0",versions,parser))
    rows[1].requirement=zero;req=M.requirements(run)
    check(req.bySlot.Helmet.required[1].classification=="zero_dps_dependency" and M.summary(run).zeroDPS==1)
    check(M.catalogueEvidence(req.bySlot.Helmet,{}).criticalMissing==1)
    local magRaw=raw:gsub("%+20 to Strength","50%% increased Suffix Modifier magnitudes\n+20 to Strength",1)
    local magSnap={raw=magRaw,path=snapshot.path,meta=assert(require("Modules.AIReferenceReplication").inspect(magRaw,"3_0",versions))}
    local function magnitudeParser(s,node)
        local item=parser(s,node)
        local disabled=s:find("{disabled}50%% increased Suffix Modifier magnitudes")~=nil
        item.modMagnitudeMods=disabled and {} or {{quality=50,tags={"suffix"}}}
        table.insert(item.implicitModLines,1,{line="50% increased Suffix Modifier magnitudes",
            disabled=disabled,modList={},extra="50% increased Suffix Modifier magnitudes"})
        return item
    end
    local magRows=M.inventory(magSnap,view,magnitudeParser)
    local mag
    for _,r in ipairs(magRows) do if M.structural(r.line)=="magnitude" then mag=r end end
    check(mag and mag.state=="unparsed_or_structural")
    local mc=M.compoundCandidate(magSnap,{mag},"3_0",versions,magnitudeParser)
    check(mc.snapshot.raw:find("{disabled}50% increased",1,true) and mc.snapshot.raw:gsub("{disabled}","")==magRaw)
    local function badMagnitude(s,node)
        local item=magnitudeParser(s,node);item.modMagnitudeMods={{quality=50,tags={"suffix"}}};return item
    end
    check(not pcall(M.compoundCandidate,magSnap,{mag},"3_0",versions,badMagnitude))
    local critical={line="Adds 1 to 90 Chaos Damage to Attacks per 80 Strength",modList={{name="ChaosMax",type="BASE",value=90,
        flags=1,{type="Multiplier",var="Str",div=80}}}}
    local sig=M.signature(critical)
    check(type(sig)=="string" and #sig==64)
    local slot={itemId=7,required={{nativeStats={"ChaosMax"},signature=sig,classification="zero_dps_dependency"}},review={},unmeasured={}}
    local function evidence(m) return M.catalogueEvidence(slot,{explicitModLines={m}}) end
    check(evidence(critical).criticalMissing==0 and evidence(critical).matched==1)
    local wrong={line=critical.line,modList={{name="ChaosMax",type="BASE",value=90,flags=1,{type="Multiplier",var="Str",div=40}}}}
    check(evidence(wrong).criticalMissing==1 and evidence(wrong).matched==0)
    wrong.modList[1][1].div=80;wrong.line="Adds 1 to 90 Chaos Damage to Attacks"
    check(evidence(wrong).criticalMissing==1)
    wrong.line=critical.line;wrong.modList[1].source="Item:other"
    check(evidence(wrong).criticalMissing==0)
    wrong.disabled=true;check(evidence(wrong).criticalMissing==1)
    wrong.disabled=nil;wrong.modList[1].value=89;check(evidence(wrong).criticalMissing==1)
    slot.required[1].signature=nil;check(evidence(critical).criticalMissing==1)
    return n,n
end
return M
