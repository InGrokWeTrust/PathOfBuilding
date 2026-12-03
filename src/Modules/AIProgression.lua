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

return progression
