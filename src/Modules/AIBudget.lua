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

return budget
