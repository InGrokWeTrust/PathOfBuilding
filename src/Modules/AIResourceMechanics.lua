-- Mechanic-aware resource evidence. No damage, cost or reservation modifications.
-- Only the bounded native equipped-weapon source of this effect is certified.
local M={}
local flagName="MeleeAttacksUsableWithoutMana"
local function valid(v)
	return type(v)=="number" and v==v and v>=0 and v<1e12
end
M.valid=valid

-- 1 = verified exception; 0 = absent/not applicable; -1 = unresolved.
-- The slot is the effective native weapon slot, never saved inventory text.
function M.nativeEvidence(actor,skill)
	if type(skill)~="table" or type(skill.skillTypes)~="table" or type(skill.skillFlags)~="table"
		or type(skill.skillCfg)~="table" or not skill.skillModList then return -1,0 end
	if skill.skillFlags.disable then return -1,0 end
	if not skill.skillTypes[SkillType.Attack] or not skill.skillTypes[SkillType.Melee] then return 0,0 end
	local entries=skill.skillModList:Tabulate("FLAG",skill.skillCfg,flagName)
	if type(entries)~="table" then return -1,0 end
	if #entries==0 then return 0,0 end
	-- Proxy/trigger mechanics need independent evidence before certification.
	if skill.skillFlags.totem or skill.skillFlags.trap or skill.skillFlags.mine or skill.skillFlags.minion
		or type(skill.skillData)~="table" or skill.skillData.triggered
		or type(actor.itemList)~="table" then return -1,0 end
	for _,entry in ipairs(entries) do
		local mod=entry.mod
		if entry.value==true and type(mod)=="table" and mod.name==flagName and mod.type=="FLAG"
			and type(mod.source)=="string" and mod.source:match("^Item:") then
			for index=1,2 do
				local slot="Weapon "..index
				local item=actor.itemList[slot]
				if item and item.modSource==mod.source and mod.sourceSlot==slot then return 1,index end
			end
		end
	end
	return -1,0
end

-- Reason: 1 ordinary payment; 2 exception required; 0 deficit; -1 unknown.
-- A zero nominal cost remains zero. Positive costs are never rewritten.
function M.manaActivation(cost,pool,exception,slot)
	if not valid(cost) then return -1,-1 end
	if cost==0 then return 1,1 end
	if not valid(pool) then return -1,-1 end
	if pool>=cost then return 1,1 end
	if exception==1 and (slot==1 or slot==2) then return 1,2 end
	if exception==0 then return 0,0 end
	return -1,-1
end

function M.skillActivation(out,disabled)
	local status,reason=-1,-1
	if valid(out.ManaCost) and valid(out.ManaCostPayablePool) then
		status,reason=M.manaActivation(out.ManaCost,out.ManaCostPayablePool,out.AIManaActivationException,out.AIManaExceptionSlot)
	end
	if disabled and status~=0 then status=-1 end
	if valid(out.LifeCost) and valid(out.LifeUnreserved) then
		if out.LifeCost>0 and out.LifeCost>=out.LifeUnreserved then status=0 end
	elseif status~=0 then status=-1 end
	local unsupported=false
	for _,key in ipairs({"ManaPercentCost","ManaPercentPerSecondCost","LifePercentCost",
		"LifePercentPerSecondCost","ESCost","ESPerSecondCost","RageCost","SoulCost"}) do
		if not valid(out[key]) or out[key]~=0 then unsupported=true end
	end
	if out.ManaCostPayablePool~=out.ManaUnreserved then unsupported=true end
	if out.RagePerSecondCost~=nil and (not valid(out.RagePerSecondCost) or out.RagePerSecondCost~=0) then unsupported=true end
	if unsupported and status~=0 then status=-1 end
	return status,reason,unsupported
end

function M.fixture()
	local passed,total=0,0
	local function check(ok) total=total+1; if ok then passed=passed+1 end end
	local parsed,extra=modLib.parseMod("Insufficient Mana doesn't prevent your Melee Attacks")
	check(parsed and not extra and #parsed==1 and parsed[1].name==flagName and parsed[1].type=="FLAG")
	local source="Item:1:fixture"
	local mod={name=flagName,type="FLAG",source=source,sourceSlot="Weapon 2"}
	local actor={itemList={["Weapon 2"]={modSource=source}}}
	local entries={{value=true,mod=mod}}
	local skill={skillTypes={[SkillType.Attack]=true,[SkillType.Melee]=true},skillFlags={},skillData={},
		skillCfg={},skillModList={Tabulate=function() return entries end}}
	local a,b=M.nativeEvidence(actor,skill); check(a==1 and b==2)
	a,b=M.manaActivation(73,46,a,b); check(a==1 and b==2)
	actor.itemList["Weapon 2"]=nil; check(M.nativeEvidence(actor,skill)==-1)
	entries={}; check(M.nativeEvidence(actor,skill)==0)
	check(M.manaActivation(73,46,0,0)==0)
	actor.itemList["Weapon 2 Swap"]={modSource=source}; check(M.nativeEvidence(actor,skill)==0)
	entries={{value=true,mod=mod}}; check(M.nativeEvidence(actor,skill)==-1)
	actor.itemList["Weapon 2"]={modSource=source}
	skill.skillTypes[SkillType.Melee]=nil; check(M.nativeEvidence(actor,skill)==0)
	skill.skillTypes[SkillType.Melee]=true; skill.skillTypes[SkillType.Attack]=nil; check(M.nativeEvidence(actor,skill)==0)
	skill.skillTypes[SkillType.Attack]=true; skill.skillData.triggered=true; check(M.nativeEvidence(actor,skill)==-1)
	skill.skillData.triggered=nil; skill.skillFlags.disable=true; check(M.nativeEvidence(actor,skill)==-1)
	skill.skillFlags.disable=nil; mod.sourceSlot="Weapon 1"; check(M.nativeEvidence(actor,skill)==-1)
	mod.sourceSlot="Weapon 2"; mod.source="Custom"; check(M.nativeEvidence(actor,skill)==-1)
	mod.source=source; entries={{value=false,mod=mod}}; check(M.nativeEvidence(actor,skill)==-1)
	check(M.manaActivation(20,46,0,0)==1)
	check(M.manaActivation(0,nil,nil,nil)==1)
	check(M.manaActivation(73,46,nil,0)==-1)
	check(M.manaActivation(73,46,1,0)==-1)
	check(M.manaActivation(nil,46,1,2)==-1)
	check(M.manaActivation(73,nil,1,2)==-1)
	local out={ManaCost=73,ManaUnreserved=46,ManaCostPayablePool=46,AIManaActivationException=1,AIManaExceptionSlot=2,
		LifeCost=10,LifeUnreserved=100,ManaPercentCost=0,ManaPercentPerSecondCost=0,LifePercentCost=0,
		LifePercentPerSecondCost=0,ESCost=0,ESPerSecondCost=0,RageCost=0,SoulCost=0}
	check(M.skillActivation(out,false)==1)
	out.LifeCost=100; check(M.skillActivation(out,false)==0)
	out.LifeCost=10; out.SoulCost=1; check(M.skillActivation(out,false)==-1)
	out.SoulCost=0; out.AIManaActivationException=0; out.AIManaExceptionSlot=0; check(M.skillActivation(out,false)==0)
	out.ManaCost=0; check(M.skillActivation(out,false)==1)
	out.LifeUnreserved=nil; check(M.skillActivation(out,false)==-1)
	out.LifeUnreserved=100; check(M.skillActivation(out,true)==-1)
	return passed,total
end

-- Exercise the production parser and native item/modifier classes, not a
-- second ModParser instance or a mocked Tabulate result. This is a bounded
-- component integration fixture; the actual imported build is independently
-- calculated with the real selected equipment/skills by the reference worker.
function M.nativeFixture()
	local passed,total=0,0
	local function check(ok)
		total=total+1
		-- Preserve the failing assertion's source line in the bounded receipt.
		if not ok then error("native resource integration assertion failed",2) end
		passed=passed+1
	end
	local line="Insufficient Mana doesn't prevent your Melee Attacks"
	local allies=line.." Allies within 3 metres have +50% to Critical Strike Multiplier"
	local souls=line.." Eat 4 Souls when you Kill a Rare or Unique Enemy with this Weapon"
	local other="Insufficient Mana doesn't prevent your Spells"
	local stale={nil,line.." "}
	local unaffected={nil,other.." "}
	local scratch={[line]=stale,[allies]=stale,[souls]=stale}
	modLib.importPrecompiledModCache({[line]=stale,[allies]=stale,[souls]=stale,[other]=unaffected},scratch)
	check(scratch[line]==nil)
	check(scratch[allies]==nil)
	check(scratch[souls]==nil)
	check(scratch[other]==unaffected)
	local raw="Rarity: UNIQUE\nSoul Taker\nSiege Axe\nImplicits: 0\n"..line
	local weapon=new("Item"):Item(raw)
	local function evaluate(item,index,skillId,inventory)
		local db=new("ModDB"):ModDB()
		if item then db:ScaleAddList(item.slotModList[index],1) end
		local actor={itemList=inventory or {},modDB=db}
		db.actor=actor
		local types=assert(data.skills[skillId]).skillTypes
		local skill={skillTypes=types,skillFlags={},skillData={},skillCfg={skillTypes=types},
			skillModList=new("ModList"):ModList(db)}
		return M.nativeEvidence(actor,skill)
	end
	local off={["Weapon 2"]=weapon}
	local list=weapon.slotModList and weapon.slotModList[2]
	-- Item slot lists are plain arrays, not ModList instances.
	-- Exercise the same native database import as CalcSetup.
	local db=new("ModDB"):ModDB()
	if list then db:ScaleAddList(list,1) end
	local rows=db:Tabulate("FLAG",nil,flagName)
	check(#rows==1 and rows[1].value==true)
	check(#rows==1 and rows[1].mod.source==weapon.modSource and rows[1].mod.sourceSlot=="Weapon 2")
	local a,b=evaluate(weapon,2,"DualStrikeAltX",off); check(a==1 and b==2)
	a,b=evaluate(weapon,2,"LeapSlam",off); check(a==1 and b==2)
	check(evaluate(weapon,2,"Frostblink",off)==0)
	check(evaluate(weapon,2,"Despair",off)==0)
	check(evaluate(nil,2,"DualStrikeAltX",{})==0)
	check(evaluate(nil,2,"DualStrikeAltX",{["Weapon 2 Swap"]=weapon})==0)
	check(evaluate(weapon,2,"DualStrikeAltX",{["Weapon 2 Swap"]=weapon})==-1)
	local disabled=new("Item"):Item(raw)
	local found=false
	for _,modLine in ipairs(disabled.explicitModLines) do
		if modLine.line==line then modLine.disabled=true; found=true end
	end
	disabled:BuildModList()
	check(found and evaluate(disabled,2,"DualStrikeAltX",{["Weapon 2"]=disabled})==0)
	local restored=new("Item"):Item(weapon:BuildRaw())
	a,b=evaluate(restored,2,"DualStrikeAltX",{["Weapon 2"]=restored}); check(a==1 and b==2)
	a,b=evaluate(weapon,1,"DualStrikeAltX",{["Weapon 1"]=weapon}); check(a==1 and b==1)
	local ordinary=new("Item"):Item("Rarity: NORMAL\nSiege Axe")
	check(evaluate(ordinary,2,"DualStrikeAltX",{["Weapon 2"]=ordinary})==0)
	return passed,total
end
return M
