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

return progression
