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

return budget
