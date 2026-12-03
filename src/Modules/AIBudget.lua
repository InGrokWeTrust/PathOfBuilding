-- Offline currency accounting only. No exchange rates, market data or spending.
-- Use integer millionths of a chaos orb to avoid binary-float sum boundaries.
-- Reject prices that cannot round-trip at this precision; never round an offer.
local budget = {}
local scale = 1000000
function budget.units(value)
	if type(value) ~= "number" or value ~= value or value < 0 or value > 10000 then return nil end
	local units = math.floor(value * scale + 0.5)
	if units / scale ~= value then return nil end
	return units
end

function budget.account(maxChaos, items)
	if type(maxChaos) ~= "number" or maxChaos < 1 or maxChaos > 10000 or maxChaos % 1 ~= 0
		or type(items) ~= "table" or #items < 1 or #items > 3 then return nil end
	local count = 0
	for key in pairs(items) do
		if type(key) ~= "number" or key % 1 ~= 0 or key < 1 or key > #items then return nil end
		count = count + 1
	end
	if count ~= #items then return nil end
	local total = 0
	for _, item in ipairs(items) do
		if type(item) ~= "table" then return nil end
		local units = budget.units(item.amount)
		if units == nil or (item.equipped ~= nil and item.equipped ~= true)
			or (item.equipped == true and units ~= 0)
			or (item.equipped == nil and units == 0) then return nil end
		total = total + units
	end
	local remaining = maxChaos * scale - total
	return { totalUnits = total, remainingUnits = remaining, totalChaos = total / scale,
		remainingChaos = remaining / scale, affordable = remaining >= 0 }
end

-- The caller supplies a normalized native weighted improvement, in percent.
-- Cost is explicit scenario evidence, not proof of a market offer.
-- Zero-cost references and unknown inputs have no finite per-chaos value.
function budget.value(gain, amount)
	local function finite(v)
		return type(v) == "number" and v == v and math.abs(v) < math.huge
	end
	local units = budget.units(amount)
	local row = {scoreKnown=finite(gain) and 1 or 0, costKnown=units ~= nil and 1 or 0, valueKnown=0}
	if row.scoreKnown == 1 then row.gain = gain end
	if units ~= nil then row.costChaos = units / scale end
	if row.scoreKnown == 1 and units and units > 0 then
		local ratio = gain / row.costChaos
		if finite(ratio) then row.perChaos, row.valueKnown = ratio, 1 end
	end
	return row
end

-- Individual price classification. The budget is a caller-approved ceiling,
-- not a balance check, purchase authorization or market-availability claim.
-- Only explicit chaos prices or zero-cost equipped references are accepted.
-- Unknown affordability is -1; unaffordable is 0; affordable is 1.
function budget.individual(maxChaos, amount, currency, equipped)
	local limitKnown = type(maxChaos) == "number" and maxChaos >= 1
		and maxChaos <= 10000 and maxChaos % 1 == 0
	local units
	if currency == "chaos" and (equipped == nil or equipped == true) then
		local price = budget.units(amount)
		if price ~= nil and ((equipped == true and price == 0) or
			(equipped == nil and price > 0)) then units = price end
	end
	local stats = {
		AIBudgetLimitKnown = limitKnown and 1 or 0,
		AIBudgetPriceKnown = units ~= nil and 1 or 0,
		AIBudgetEquippedReference = equipped == true and units == 0 and 1 or 0,
		AIBudgetAffordable = -1,
	}
	if limitKnown then stats.AIBudgetLimitChaos = maxChaos end
	if units ~= nil then stats.AIBudgetPriceChaos = units / scale end
	if limitKnown and units ~= nil then
		local remaining = maxChaos * scale - units
		stats.AIBudgetRemainingChaos = remaining / scale
		stats.AIBudgetAffordable = remaining >= 0 and 1 or 0
	end
	return stats
end

-- Bounded allocation over explicit individual offers, not trade discovery.
-- At most three candidates, seven subsets, one replacement per ordinary slot.
local allocationSlots = {Amulet=true,Belt=true,["Ring 1"]=true,["Ring 2"]=true,
	Helmet=true,Gloves=true,Boots=true,["Body Armour"]=true,["Weapon 1"]=true,["Weapon 2"]=true}
function budget.plan(maxChaos, offers)
	if budget.individual(maxChaos,1,"chaos").AIBudgetLimitKnown ~= 1
		or type(offers) ~= "table" or #offers < 1 or #offers > 3 then return nil end
	local count, seen = 0, {}
	for key in pairs(offers) do
		if type(key) ~= "number" or key % 1 ~= 0 or key < 1 or key > #offers then return nil end
		count = count + 1
	end
	if count ~= #offers then return nil end
	local result = {plans={},excluded={},unknown=0,unaffordable=0,conflicts=0,overBudget=0,limit=maxChaos}
	local available = {}
	for _,offer in ipairs(offers) do
		if type(offer) ~= "table" or type(offer.id) ~= "string" or #offer.id < 1
			or #offer.id > 64 or not offer.id:match("^[%w_-]+$") or seen[offer.id] or offer.id == "current"
			or type(offer.slot) ~= "string" or not allocationSlots[offer.slot] or offer.equipped ~= nil then return nil end
		seen[offer.id] = true
		local price = budget.individual(maxChaos,offer.amount,offer.currency)
		if price.AIBudgetAffordable == -1 then
			result.unknown = result.unknown + 1
			result.excluded[#result.excluded+1] = {id=offer.id,reason="unknown_price"}
		elseif price.AIBudgetAffordable == 0 then
			result.unaffordable = result.unaffordable + 1
			result.excluded[#result.excluded+1] = {id=offer.id,reason="over_budget",totalChaos=price.AIBudgetPriceChaos}
		else available[#available+1] = {id=offer.id,slot=offer.slot,amount=price.AIBudgetPriceChaos} end
	end
	table.sort(available,function(a,b) return a.id < b.id end)
	for mask=1,2^#available-1 do
		local slots, items, ids, conflict = {},{},{},false
		for i,offer in ipairs(available) do
			if math.floor(mask/2^(i-1)) % 2 == 1 then
				if slots[offer.slot] then conflict = true end
				slots[offer.slot] = true
				items[#items+1],ids[#ids+1] = offer,offer.id
			end
		end
		if conflict then
			result.conflicts = result.conflicts + 1
			result.excluded[#result.excluded+1] = {id=table.concat(ids,"+"),reason="slot_conflict"}
		else
			local account = budget.account(maxChaos,items)
			if not account then return nil end
			if account.affordable then
				result.plans[#result.plans+1] = {id=table.concat(ids,"+"),items=items,
					totalUnits=account.totalUnits,totalChaos=account.totalChaos,remainingChaos=account.remainingChaos}
			else
				result.overBudget = result.overBudget + 1
				result.excluded[#result.excluded+1] = {id=table.concat(ids,"+"),reason="over_budget",totalChaos=account.totalChaos}
			end
		end
	end
	return result
end

-- Choose only among native evaluated gains. Zero-cost no-op wins ties at zero.
-- Missing or rejected native outputs are counted, never fabricated. This is
-- a performance leader only, not compatibility or recommendation evidence.
function budget.leader(plan, gains)
	local result = {id="current",gain=0,cost=0,remaining=plan.limit,evaluated=0,unknown=0}
	for _,row in ipairs(plan.plans) do
		local gain = gains[row.id]
		if type(gain) ~= "number" or gain ~= gain or math.abs(gain) >= math.huge then
			result.unknown = result.unknown + 1
		else
			result.evaluated = result.evaluated + 1
			if gain > result.gain or (gain == result.gain and
				(row.totalChaos < result.cost or (row.totalChaos == result.cost and row.id < result.id))) then
				result.id,result.gain,result.cost,result.remaining = row.id,gain,row.totalChaos,row.remainingChaos
			end
		end
	end
	return result
end

-- Tri-state evidence aggregation. Missing, malformed and unsupported evidence
-- never passes. Explicit failure takes precedence over unknown evidence.
function budget.allEvidence(stats, keys)
	local unknown = false
	for _,key in ipairs(keys) do
		if stats[key] == 0 then return 0 end
		if stats[key] ~= 1 then unknown = true end
	end
	return unknown and -1 or 1
end

-- Gate compatibility and sustainability separately from gain and ranking.
-- A pass is scoped to the native stress scenario, not every game rotation.
function budget.validation(stats)
	local compatibility = budget.allEvidence(stats,{"AttributeRequirementsMet",
		"ElementalResistanceCapsMet","MainSkillManaAffordable","AISocketRequirementsMet",
		"AICombinationMainSkillMet","AIBudgetItemsMet","AIBudgetSkillsMet"})
	local resources = budget.allEvidence(stats,{"AIGemResourceStatus"})
	local score = stats.AIBudgetWeightedGain
	local performance = stats.AIBudgetScoreKnown == 1 and type(score) == "number"
		and score == score and math.abs(score) < math.huge and 1 or -1
	local status = budget.allEvidence({compatibility=compatibility,resources=resources,
		performance=performance,preservation=stats.AIBudgetPreservationMet,
		affordability=stats.AIBudgetAffordable,reference=stats.AIBudgetReferenceMet},
		{"compatibility","resources","performance","preservation","affordability","reference"})
	return {AIBudgetCompatibilityMet=compatibility,AIBudgetResourceMet=resources,
		AIBudgetPerformanceKnown=performance,AIBudgetValidationStatus=status}
end

-- Rank explicit offline scenarios, not marketplace availability. No caller
-- supplied flag can convert a scenario into a confirmed purchase opportunity.
-- Keep current equipment as the safe fallback even if its reference is unknown.
function budget.recommend(plan, rows, referenceMet)
	local result = {rows={},best="current",eligible=0,unknown=0,rejected=0,noImprovement=0,excluded=0}
	local function append(row) result.rows[#result.rows+1] = row end
	append({id="current",tier=4,classification="retain_current",gain=0,cost=0,
		remaining=plan.limit,validation=referenceMet==1 and 1 or referenceMet==0 and 0 or -1,
		eligible=0,marketConfirmed=0})
	for _,scenario in ipairs(plan.plans) do
		local candidate = rows[scenario.id]
		local stats = candidate and candidate.stats or {}
		local price = budget.units(scenario.totalChaos)
		local amount = candidate and budget.units(candidate.amount)
		local value = budget.value(stats.AIBudgetWeightedGain,scenario.totalChaos)
		local gain = stats.AIBudgetScoreKnown == 1 and value.gain or nil
		local validation = budget.validation(stats).AIBudgetValidationStatus
		-- Reconcile the exact cost and native score rather than trusting a
		-- stored aggregate pass flag. Unknown evidence cannot be promoted.
		if validation ~= 0 and (price == nil or price <= 0 or amount ~= price
			or price > plan.limit * scale or value.valueKnown ~= 1
			or stats.AIBudgetValidationStatus ~= 1 or referenceMet ~= 1) then validation = -1 end
		local row = {id=scenario.id,cost=scenario.totalChaos,remaining=scenario.remainingChaos,
			gain=gain,perChaos=gain ~= nil and value.perChaos or nil,validation=validation,
			eligible=0,marketConfirmed=0}
		if validation == 0 then
			row.tier,row.classification = 1,"incompatible"
			result.rejected = result.rejected + 1
		elseif validation ~= 1 or gain == nil then
			row.tier,row.classification = 3,"unverified"
			result.unknown = result.unknown + 1
		elseif gain <= 1e-6 then
			row.tier,row.classification = 2,"no_improvement"
			result.noImprovement = result.noImprovement + 1
		else
			row.tier,row.classification,row.eligible = 5,"validated_scenario",1
			result.eligible = result.eligible + 1
		end
		append(row)
	end
	for _,entry in ipairs(plan.excluded or {}) do
		append({id=entry.id,tier=0,classification=entry.reason,cost=entry.totalChaos,
			validation=-1,eligible=0,marketConfirmed=0})
		result.excluded = result.excluded + 1
	end
	table.sort(result.rows,function(a,b)
		if a.tier ~= b.tier then return a.tier > b.tier end
		if (a.gain ~= nil) ~= (b.gain ~= nil) then return a.gain ~= nil end
		if a.gain ~= b.gain then return a.gain > b.gain end
		if (a.cost ~= nil) ~= (b.cost ~= nil) then return a.cost ~= nil end
		if a.cost ~= b.cost then return a.cost < b.cost end
		return a.id < b.id
	end)
	for index,row in ipairs(result.rows) do row.rank=index end
	result.best=result.rows[1].id
	return result
end

-- Marginal values compare independently calculated subsets of the same
-- original build. Deltas are percentage points of the agreed weighted score,
-- not percent growth relative to the intermediate allocation.
-- Only single-item additions are edges; no resale, switching or price guesses.
function budget.marginal(plan,gains,recommendations)
	local epsilon = 1e-6
	local function finite(v)
		return type(v) == "number" and v == v and math.abs(v) < math.huge
	end
	local evidence = {}
	for _,row in ipairs(recommendations and recommendations.rows or {}) do evidence[row.id]=row end
	local nodes,byId = {},{}
	local function add(id,items,units,gain)
		local rec=evidence[id]
		local known=finite(gain)
		local cost=units/scale
		local validated=known and rec and rec.validation==1 and rec.gain==gain
			and budget.units(rec.cost)==units and 1 or 0
		local row={id=id,items=items,units=units,cost=cost,remaining=(plan.limit*scale-units)/scale,
			gain=known and gain or nil,validated=validated}
		nodes[#nodes+1],byId[id]=row,row
	end
	add("current",{},0,0)
	for _,scenario in ipairs(plan.plans) do
		add(scenario.id,scenario.items,scenario.totalUnits,gains[scenario.id])
	end
	local result={edges={},known=0,unknown=0,validated=0,rawFrontier={},validatedFrontier={},
		rawDominated={},validatedDominated={}}
	for _,from in ipairs(nodes) do
		for _,to in ipairs(nodes) do
			if #to.items==#from.items+1 then
				local present,added={},nil
				for _,item in ipairs(from.items) do present[item.id]=true end
				local common=0
				for _,item in ipairs(to.items) do
					if present[item.id] then common=common+1 else added=item end
				end
				if common==#from.items and added then
					local units=to.units-from.units
					local edge={from=from.id,to=to.id,added=added.id,cost=units/scale,
						remaining=to.remaining,known=0,validated=0}
					local single=byId[added.id]
					if units>0 and budget.units(added.amount)==units and from.gain~=nil and to.gain~=nil then
						local delta=to.gain-from.gain
						local rate=delta/edge.cost
						if finite(delta) and finite(rate) then
							edge.known,edge.gain,edge.perChaos=1,delta,rate
							edge.returnStatus=delta>epsilon and 1 or delta < -epsilon and -1 or 0
							if single and single.gain~=nil and finite(delta-single.gain) then
								edge.standaloneGain=single.gain
								edge.interaction=delta-single.gain
								edge.interactionStatus=edge.interaction>epsilon and 1
									or edge.interaction < -epsilon and -1 or 0
							end
							if from.units>0 then
								local prior=from.gain/from.cost
								if finite(prior) and finite(rate-prior) then
									edge.priorAverage=prior
									edge.efficiencyChange=rate-prior
									edge.efficiencyStatus=edge.efficiencyChange>epsilon and 1
										or edge.efficiencyChange < -epsilon and -1 or 0
								end
							end
							edge.validated=from.validated==1 and to.validated==1 and 1 or 0
							result.known=result.known+1
							result.validated=result.validated+edge.validated
						end
					end
					if edge.known==0 then result.unknown=result.unknown+1 end
					result.edges[#result.edges+1]=edge
				end
			end
		end
	end
	-- Pareto frontier: a strictly cheaper or better known alternative
	-- dominates when it costs no more and yields no less. Equal points tie.
	local function frontier(validated,front,dominated)
		for _,row in ipairs(nodes) do
			if row.gain~=nil and (not validated or row.validated==1) then
				local best
				for _,other in ipairs(nodes) do
					if other.gain~=nil and (not validated or other.validated==1)
						and other.units<=row.units and other.gain>=row.gain
						and (other.units<row.units or other.gain>row.gain) then
						if not best or other.gain>best.gain or (other.gain==best.gain and
							(other.units<best.units or (other.units==best.units and other.id<best.id))) then best=other end
					end
				end
				if best then dominated[row.id]=best.id
				else front[#front+1]={id=row.id,cost=row.cost,gain=row.gain,remaining=row.remaining} end
			end
		end
		table.sort(front,function(a,b)
			if a.cost~=b.cost then return a.cost<b.cost end
			if a.gain~=b.gain then return a.gain>b.gain end
			return a.id<b.id
		end)
	end
	frontier(false,result.rawFrontier,result.rawDominated)
	frontier(true,result.validatedFrontier,result.validatedDominated)
	return result
end

return budget
