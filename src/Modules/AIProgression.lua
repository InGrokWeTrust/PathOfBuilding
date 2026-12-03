-- Offline progression evidence. Native PoB remains the calculation authority.
-- No allocations, quest assumptions, character-level changes or new scoring weights.
local progression = {}

local function integer(value, minimum, maximum)
	return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

local function finite(value)
	return type(value) == "number" and value == value and math.abs(value) < math.huge
end

-- The ceiling includes campaign rewards even if the player has not earned
-- them. Its unused portion is a planning upper bound, NOT spendable points.
-- Ascendancy counts follow CountAllocNodes: total includes secondary.
function progression.points(level, used, ascUsed, secondaryUsed, ceiling, mainExtra, nativeExtra)
	local stats = { AIProgressionPointContextKnown = 0, AIProgressionPointCeilingMet = -1 }
	if not integer(level, 1, 100) or not integer(used, 0, 300)
		or not integer(ascUsed, 0, 300) or not integer(secondaryUsed, 0, ascUsed)
		or not integer(ceiling, 0, 300) or not integer(mainExtra, 0, 100)
		or not integer(nativeExtra, 0, 100) or mainExtra ~= nativeExtra
		or ceiling < level - 1 + nativeExtra then return stats end
	stats.AIProgressionLevel = level
	stats.AIProgressionPointsUsed = used
	stats.AIProgressionAscendancyUsed = ascUsed
	stats.AIProgressionSecondaryAscendancyUsed = secondaryUsed
	stats.AIProgressionPointCeiling = ceiling
	stats.AIProgressionNativeExtraPoints = nativeExtra
	stats.AIProgressionPointHeadroom = ceiling - used
	stats.AIProgressionPointCeilingMet = used <= ceiling and 1 or 0
	stats.AIProgressionPointContextKnown = 1
	return stats
end

-- Compare every core metric independently; equality of weighted scores
-- alone can conceal offsetting differences. Missing evidence stays unknown.
function progression.reference(baseline, native, score)
	local stats = { AIProgressionReferenceKnown = 0, AIProgressionReferenceMet = -1,
		AIProgressionReferenceCompared = 0, AIProgressionReferenceMatched = 0 }
	local mismatch, unknown = false, false
	for _, key in ipairs({"CombinedDPS","TotalEHP","Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved"}) do
		local a, b = baseline[key], native[key]
		if finite(a) and finite(b) then
			stats.AIProgressionReferenceCompared = stats.AIProgressionReferenceCompared + 1
			if math.abs(a-b) <= 1e-6 * math.max(1,math.abs(a),math.abs(b)) then
				stats.AIProgressionReferenceMatched = stats.AIProgressionReferenceMatched + 1
			else mismatch = true end
		else unknown = true end
	end
	if finite(score) then
		stats.AIProgressionReferenceScore = score
		if math.abs(score) > 1e-6 then mismatch = true end
	else unknown = true end
	stats.AIProgressionReferenceKnown = not unknown and 1 or 0
	stats.AIProgressionReferenceMet = mismatch and 0 or (unknown and -1 or 1)
	return stats
end

-- Reuse the existing tri-state compatibility and resource gates. A baseline
-- can be reported even when it fails a gate; do not certify it for ranking.
function progression.gate(stats)
	local unknown = false
	for _, key in ipairs({"AIProgressionPointCeilingMet","AIProgressionReferenceMet",
		"AIProgressionCompatibility","AIProgressionResources","AIProgressionPreservationMet"}) do
		if stats[key] == 0 then return 0 end
		if stats[key] ~= 1 then unknown = true end
	end
	return unknown and -1 or 1
end

-- Rank only within one target level. The caller supplies actual native
-- marginal scores relative to the unchanged native build at that level.
-- A bounded candidate sample is not an exhaustive tree search.
function progression.rankPassives(reference, candidates)
	local rows, seen = {reference}, {[reference.id]=true}
	if reference.points ~= 0 or reference.score ~= 0 then return nil end
	for _, row in ipairs(candidates) do
		if row.level ~= reference.level or seen[row.id] or not integer(row.points,1,6) then return nil end
		seen[row.id] = true
		rows[#rows+1] = row
	end
	local function tier(row)
		return row.gate == 1 and 2 or row.gate == 0 and 0 or 1
	end
	for _,row in ipairs(rows) do
		row.eligible = (row ~= reference and reference.gate == 1 and row.gate == 1
			and finite(row.score) and row.score > 1e-6) and 1 or 0
		row.perPoint = row.points > 0 and finite(row.score) and row.score / row.points or nil
	end
	table.sort(rows,function(a,b)
		if tier(a) ~= tier(b) then return tier(a) > tier(b) end
		local ak,bk = finite(a.score),finite(b.score)
		if ak ~= bk then return ak end
		if ak and a.score ~= b.score then return a.score > b.score end
		if a.points ~= b.points then return a.points < b.points end
		return a.id < b.id
	end)
	for i,row in ipairs(rows) do row.rank = i end
	return rows
end

-- Parsed native equipment requirement, never the item's itemLevel.
-- Explicit evidence must come from the bounded scenario/source; a base
-- requirement alone is not proof of the final requirement on a crafted item.
function progression.equipmentLevel(item, level, confirmed)
	if not integer(level,1,100) or type(item) ~= "table" or not item.base then return -1 end
	local required = item.requirements and item.requirements.level
	local baseRequired = item.base.req and item.base.req.level
	if integer(baseRequired,0,100) and baseRequired > level then return 0 end
	if integer(required,0,100) and required > level then return 0 end
	if confirmed ~= true or not integer(required,0,100)
		or (integer(baseRequired,0,100) and required < baseRequired) then return -1 end
	return 1
end

-- Future equipment alternatives are independent, same-level scenarios.
-- Gate tri-state evidence before gain; never infer market availability.
function progression.rankEquipment(reference, candidates)
	if type(reference) ~= "table" or reference.id ~= "reference"
		or not integer(reference.level,1,100) or reference.changes ~= 0
		or reference.score ~= 0 or type(candidates) ~= "table" or #candidates > 8 then return nil end
	local rows, seen = {reference}, {reference=true}
	for _, row in ipairs(candidates) do
		if type(row.id) ~= "string" or row.id == "" or seen[row.id]
			or row.level ~= reference.level or not integer(row.changes,1,3) then return nil end
		seen[row.id] = true
		rows[#rows+1] = row
	end
	local function tier(row)
		return row.gate == 1 and 2 or row.gate == 0 and 0 or 1
	end
	for _,row in ipairs(rows) do
		row.eligible = row ~= reference and reference.gate == 1 and row.gate == 1
			and finite(row.score) and row.score > 1e-6 and 1 or 0
		-- This phase evaluates hypothetical equipment, not sourced offers.
		row.marketConfirmed, row.recommendationEligible = 0,0
	end
	table.sort(rows,function(a,b)
		if tier(a) ~= tier(b) then return tier(a) > tier(b) end
		local ak,bk = finite(a.score),finite(b.score)
		if ak ~= bk then return ak end
		if ak and a.score ~= b.score then return a.score > b.score end
		if a.changes ~= b.changes then return a.changes < b.changes end
		return a.id < b.id
	end)
	for i,row in ipairs(rows) do row.rank = i end
	return rows
end

-- Account an explicitly ordered same-slot replacement route. Each step
-- must have independently calculated before/after evidence at its own level.
-- No passive/gem dependencies, sale credit, currency income or market claims.
-- Multi-slot retained equipment states belong to combined progression.
function progression.budgetSequence(maxChaos, startLevel, steps)
	local budget = require("Modules.AIBudget")
	if budget.individual(maxChaos,1,"chaos").AIBudgetLimitKnown ~= 1
		or not integer(startLevel,1,100) or type(steps) ~= "table"
		or #steps < 1 or #steps > 3 then return nil end
	local count = 0
	for key in pairs(steps) do
		if not integer(key,1,#steps) then return nil end
		count = count+1
	end
	if count ~= #steps then return nil end
	local result = {steps={},gate=1,marketConfirmed=0,recommendationEligible=0}
	local costs,knownCosts,seen = {},{},{reference=true}
	local lastLevel,lastId,slot = startLevel,"reference",nil
	local allPrices = true
	for i,step in ipairs(steps) do
		if type(step) ~= "table" or type(step.id) ~= "string" or #step.id < 1
			or #step.id > 64 or not step.id:match("^[%w_-]+$") or seen[step.id]
			or type(step.slot) ~= "string" or step.slot == "" or (slot and step.slot ~= slot)
			or not integer(step.level,lastLevel,100) or step.fromLevel ~= step.level
			or step.fromId ~= lastId then return nil end
		seen[step.id] = true
		slot,lastLevel,lastId = step.slot,step.level,step.id
		local price = budget.individual(maxChaos,step.amount,step.currency)
		if price.AIBudgetPriceKnown ~= 1 then allPrices = false
		else knownCosts[#knownCosts+1] = {amount=price.AIBudgetPriceChaos} end
		costs[i] = {amount=price.AIBudgetPriceChaos}
		local account = allPrices and budget.account(maxChaos,costs) or nil
		local affordable = account and (account.affordable and 1 or 0) or -1
		-- A known subtotal above the cap proves failure even when another
		-- price is unknown; missing cost never establishes affordability.
		local lowerBound = #knownCosts > 0 and budget.account(maxChaos,knownCosts) or nil
		if lowerBound and not lowerBound.affordable then affordable = 0 end
		local value = budget.value(step.marginalScore,price.AIBudgetPriceChaos)
		local improvement = finite(step.marginalScore) and (step.marginalScore > 1e-6 and 1 or 0) or -1
		local gate = budget.allEvidence({prior=result.gate,before=step.fromGate,after=step.toGate,
			reference=step.referenceGate,improvement=improvement,affordable=affordable},
			{"prior","before","after","reference","improvement","affordable"})
		local row = {id=step.id,level=step.level,fromId=step.fromId,gate=gate,
			priceKnown=price.AIBudgetPriceKnown,affordable=affordable,
			cost=price.AIBudgetPriceChaos,marginalScore=value.gain,perChaos=value.perChaos,
			totalCost=account and account.totalChaos,remaining=account and account.remainingChaos,
			scenarioEligible=gate == 1 and 1 or 0,marketConfirmed=0,recommendationEligible=0}
		result.steps[i],result.gate = row,gate
	end
	result.scenarioEligible = result.gate == 1 and 1 or 0
	return result
end

-- Roadmaps use a bounded internal catalog and independently calculated
-- states keyed by level and the exact sorted set of retained action IDs.
-- Every transition AND every level checkpoint needs its own native evidence.
-- No resale, refunds, same-slot replacement, assumed income or market claims.
function progression.rankRoadmaps(maxChaos,startLevel,endLevel,actions,states,routes)
	local budget = require("Modules.AIBudget")
	local function dense(t,min,max)
		if type(t) ~= "table" or #t < min or #t > max then return false end
		local n = 0
		for k in pairs(t) do if not integer(k,1,#t) then return false end; n=n+1 end
		return n == #t
	end
	local function id(v)
		return type(v) == "string" and #v >= 1 and #v <= 32 and v:match("^[%w_-]+$") and v ~= "reference"
	end
	if budget.individual(maxChaos,1,"chaos").AIBudgetLimitKnown ~= 1
		or not integer(startLevel,1,99) or not integer(endLevel,startLevel+1,math.min(100,startLevel+6))
		or not dense(actions,1,6) or type(states) ~= "table" or not dense(routes,1,8) then return nil end
	local catalog = {}
	for _,a in ipairs(actions) do
		if type(a) ~= "table" or not id(a.id) or catalog[a.id]
			or (a.kind ~= "item" and a.kind ~= "passive" and a.kind ~= "natural_gem")
			or not integer(a.earliest,startLevel+1,endLevel) then return nil end
		if a.kind == "item" then
			if type(a.slot) ~= "string" or a.slot == "" then return nil end
		elseif a.slot ~= nil or a.amount ~= nil or a.currency ~= nil then return nil end
		catalog[a.id] = a
	end
	local function key(selected)
		local ids = {}
		for name in pairs(selected) do ids[#ids+1] = name end
		table.sort(ids)
		return #ids == 0 and "reference" or table.concat(ids,"+")
	end
	local function evidence(level,selected)
		local name = key(selected)
		local group = states[level]
		local row = type(group) == "table" and group[name]
		if type(row) ~= "table" or row.level ~= level or row.key ~= name then return nil,-1 end
		local scoreKnown = finite(row.score) and 1 or -1
		if name == "reference" and finite(row.score) and row.score ~= 0 then scoreKnown = 0 end
		local gate = budget.allEvidence({native=row.gate,preservation=row.preservation == 7 and 1 or -1,
			score=scoreKnown},{"native","preservation","score"})
		return finite(row.score) and row.score or nil,gate
	end
	local function evaluate(route)
		if not dense(route.checkpoints,endLevel-startLevel,endLevel-startLevel) then return nil end
		local selected,slots,knownCosts = {},{},{}
		local row = {id=route.id,gate=1,steps={},checkpoints={},marketConfirmed=0,recommendationEligible=0}
		local allPrices,allScores = true,true
		local itemCount,earlySum = 0,0
		local function account()
			if itemCount == 0 then return 0,maxChaos,1 end
			local a = #knownCosts > 0 and budget.account(maxChaos,knownCosts) or nil
			local affordable = a and not a.affordable and 0 or (allPrices and 1 or -1)
			return allPrices and a and a.totalChaos or nil,allPrices and a and a.remainingChaos or nil,affordable
		end
		local function gate(values,keys)
			values.prior = row.gate
			keys[#keys+1] = "prior"
			row.gate = budget.allEvidence(values,keys)
		end
		for i,checkpoint in ipairs(route.checkpoints) do
			local level = startLevel+i
			if type(checkpoint) ~= "table" or checkpoint.level ~= level or not dense(checkpoint.actions,0,6) then return nil end
			local _,referenceGate = evidence(level,{})
			local before,beforeGate = evidence(level,selected)
			gate({reference=referenceGate,carry=beforeGate},{"reference","carry"})
			for _,name in ipairs(checkpoint.actions) do
				local a = type(name) == "string" and catalog[name]
				if not a or selected[name] then return nil end
				local allowed = level >= a.earliest and 1 or 0
				if a.kind == "item" then
					if slots[a.slot] or itemCount >= 3 then return nil end
					slots[a.slot] = true
					itemCount=itemCount+1
					local p = budget.individual(maxChaos,a.amount,a.currency)
					if p.AIBudgetPriceKnown == 1 then knownCosts[#knownCosts+1] = {amount=p.AIBudgetPriceChaos}
					else allPrices = false end
				end
				selected[name] = true
				local after,afterGate = evidence(level,selected)
				local cost,remaining,affordable = account()
				gate({allowed=allowed,native=afterGate,affordable=affordable},{"allowed","native","affordable"})
				row.steps[#row.steps+1] = {id=name,level=level,gate=row.gate,nativeGate=afterGate,
					totalCost=cost,remaining=remaining,affordable=affordable,score=after,
					-- Same-level score difference, in percentage points only.
					delta=finite(before) and finite(after) and after-before or nil}
				before = after
			end
			local score,finalGate = evidence(level,selected)
			gate({native=finalGate},{"native"})
			if not finite(score) then allScores = false
			elseif level < endLevel then earlySum=earlySum+score end
			row.checkpoints[i] = {level=level,key=key(selected),score=score,gate=row.gate}
			row.finalScore = score
		end
		row.totalCost,row.remaining,row.affordable = account()
		row.earlyScore = allScores and earlySum/(endLevel-startLevel > 1 and endLevel-startLevel-1 or 1) or nil
		row.actionCount = #row.steps
		row.scenarioEligible = row.gate == 1 and finite(row.finalScore) and row.finalScore > 1e-6 and 1 or 0
		row.tier = row.scenarioEligible == 1 and 4 or row.id == "reference" and 3
			or row.gate == -1 and 2 or row.gate == 1 and 1 or 0
		return row
	end
	local fallback = {id="reference",checkpoints={}}
	for level=startLevel+1,endLevel do fallback.checkpoints[#fallback.checkpoints+1]={level=level,actions={}} end
	local result = {rows={evaluate(fallback)},eligible=0,marketConfirmed=0,recommendationEligible=0}
	local seen = {reference=true}
	for _,route in ipairs(routes) do
		if type(route) ~= "table" or not id(route.id) or seen[route.id] then return nil end
		seen[route.id]=true
		local row=evaluate(route)
		if not row then return nil end
		result.rows[#result.rows+1]=row
		result.eligible=result.eligible+row.scenarioEligible
	end
	-- Fixed, transparent lexicographic policy: valid positive routes first,
	-- final gain, lower spend, earlier checkpoint gain, fewer actions, ID.
	-- Earlier gains are not added to the final performance score.
	table.sort(result.rows,function(a,b)
		if a.tier ~= b.tier then return a.tier > b.tier end
		for _,field in ipairs({"finalScore","totalCost","earlyScore"}) do
			local x,y=a[field],b[field]
			if finite(x) ~= finite(y) then return finite(x) end
			if finite(x) and x ~= y then
				if field == "totalCost" then return x < y else return x > y end
			end
		end
		if a.actionCount ~= b.actionCount then return a.actionCount < b.actionCount end
		return a.id < b.id
	end)
	for i,row in ipairs(result.rows) do
		row.rank=i
		-- Pareto alternatives expose earlier performance versus saving,
		-- without silently weighting the duration of a character level.
		row.frontier=0
		if row.gate == 1 and (row.scenarioEligible == 1 or row.id == "reference") then
			row.frontier=1
			for _,other in ipairs(result.rows) do
				if other ~= row and other.gate == 1 and (other.scenarioEligible == 1 or other.id == "reference")
					and other.finalScore >= row.finalScore and other.totalCost <= row.totalCost
					and other.earlyScore >= row.earlyScore
					and (other.finalScore > row.finalScore or other.totalCost < row.totalCost
						or other.earlyScore > row.earlyScore) then row.frontier=0; break end
			end
		end
	end
	result.best=result.rows[1].id
	return result
end

-- Explicit offline request schema and deterministic state enumeration.
-- Every prefix and retained checkpoint is evaluated at its own level.
function progression.requestPlan(job)
	local budget=require("Modules.AIBudget")
	local function fields(t,keys)
		if type(t)~="table" then return false end
		local n=0
		for k in pairs(t) do if not keys[k] then return false end; n=n+1 end
		for k in pairs(keys) do if t[k]==nil then return false end; n=n-1 end
		return n==0
	end
	local function array(t,lo,hi)
		if type(t)~="table" or #t<lo or #t>hi or (getmetatable(t) and getmetatable(t).__jsontype=="object") then return false end
		local n=0
		for k in pairs(t) do if not integer(k,1,#t) then return false end; n=n+1 end
		return n==#t
	end
	local function id(v,max)
		return type(v)=="string" and #v>=1 and #v<=max and v:match("^[A-Za-z0-9_-]+$")
	end
	if not fields(job,{version=true,kind=true,id=true,league=true,expectedLevel=true,expectedPointsUsed=true,
		targetLevel=true,maxChaos=true,actions=true,routes=true}) or job.version~=1 or job.kind~="progression"
		or not id(job.id,64) or type(job.league)~="string" or #job.league<1 or #job.league>100
		or not integer(job.expectedLevel,1,99) or not integer(job.targetLevel,job.expectedLevel+1,math.min(100,job.expectedLevel+6))
		or not integer(job.expectedPointsUsed,0,300) or budget.individual(job.maxChaos,1,"chaos").AIBudgetLimitKnown~=1
		or not array(job.actions,1,6) or not array(job.routes,1,8) then return nil end
	local catalog,slots,nodes={}, {}, {}
	local gemCount,itemCount=0,0
	for _,a in ipairs(job.actions) do
		if type(a)~="table" or not id(a.id,32) or a.id=="reference" or catalog[a.id]
			or not integer(a.earliest,job.expectedLevel+1,job.targetLevel) then return nil end
		local keys={id=true,kind=true,earliest=true}
		if a.kind=="item" then
			keys.slot,keys.currency,keys.itemText,keys.requiredLevel=true,true,true,true
			if a.currency=="chaos" then keys.amount=true
			elseif a.currency~="unknown" then return nil end
			local allowed={Amulet=true,Belt=true,["Ring 1"]=true,["Ring 2"]=true,Helmet=true,Gloves=true,
				Boots=true,["Body Armour"]=true,["Weapon 1"]=true,["Weapon 2"]=true}
			if not allowed[a.slot] or slots[a.slot] or itemCount>=3
				or type(a.itemText)~="string" or #a.itemText<1 or #a.itemText>4096 or a.itemText:find("%z")
				or not integer(a.requiredLevel,0,100) then return nil end
			if a.currency=="chaos" and (not budget.units(a.amount) or a.amount<=0) then return nil end
			slots[a.slot]=true; itemCount=itemCount+1
		elseif a.kind=="passive" then
			keys.nodeId=true
			if not integer(a.nodeId,1,2147483647) or nodes[a.nodeId] then return nil end
			nodes[a.nodeId]=true
		elseif a.kind=="natural_gem" then
			keys.groupIndex,keys.gemIndex,keys.expectedGemId,keys.level,keys.quality=true,true,true,true,true
			if gemCount~=0 or not integer(a.groupIndex,1,100) or not integer(a.gemIndex,1,20)
				or type(a.expectedGemId)~="string" or #a.expectedGemId<1 or #a.expectedGemId>128
				or not a.expectedGemId:match("^[A-Za-z0-9_ /%-]+$")
				or not integer(a.level,1,100) or not integer(a.quality,0,20) then return nil end
			gemCount=1
		else return nil end
		if not fields(a,keys) then return nil end
		catalog[a.id]=a
	end
	local plan,seen,routeIds,used={},{},{reference=true},{}
	local function add(level,selected)
		local ids={}
		for name in pairs(selected) do ids[#ids+1]=name end
		table.sort(ids)
		local key=#ids==0 and "reference" or table.concat(ids,"+")
		local index=level..":"..key
		if not seen[index] then
			seen[index]=true
			plan[#plan+1]={level=level,key=key,ids=ids}
		end
	end
	for level=job.expectedLevel+1,job.targetLevel do add(level,{}) end
	for _,route in ipairs(job.routes) do
		if not fields(route,{id=true,checkpoints=true}) or not id(route.id,32) or routeIds[route.id]
			or not array(route.checkpoints,job.targetLevel-job.expectedLevel,job.targetLevel-job.expectedLevel) then return nil end
		routeIds[route.id]=true
		local selected={}
		for i,c in ipairs(route.checkpoints) do
			local level=job.expectedLevel+i
			if not fields(c,{level=true,actions=true}) or c.level~=level or not array(c.actions,0,6) then return nil end
			add(level,selected)
			for _,name in ipairs(c.actions) do
				if type(name)~="string" or not catalog[name] or selected[name] then return nil end
				selected[name],used[name]=true,true
				add(level,selected)
			end
		end
	end
	for name in pairs(catalog) do if not used[name] then return nil end end
	if #plan>24 then return nil end
	table.sort(plan,function(a,b)
		if a.level~=b.level then return a.level<b.level end
		if a.key=="reference" then return b.key~="reference" end
		if b.key=="reference" then return false end
		return a.key<b.key
	end)
	return plan,catalog
end

return progression
