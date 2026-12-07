-- Path of Building
--
-- Module: Calcs
-- Manages the calculation system.
--
local pairs = pairs
local ipairs = ipairs
local t_insert = table.insert
local s_format = string.format
local m_min = math.min
local m_ceil = math.ceil

---@class Calcs
local calcs = require("Modules.CalcBase")
calcs.breakdownModule = "Modules.CalcBreakdown"
require("Modules.CalcSetup")
require("Modules.CalcPerform")
require("Modules.CalcActiveSkill")
require("Modules.CalcDefence")
require("Modules.CalcOffence")
require("Modules.CalcTriggers")
require("Modules.CalcMirages")

-- Get the average value of a table -- note this is unused
function math.average(t)
	local sum = 0
	local count = 0
	for k,v in pairs(t) do
		if type(v) == 'number' then
			sum = sum + v
			count = count + 1
		end
	end
	return (sum / count)
end

-- Print various tables to the console
local function infoDump(env)
	if env.modDB.parent then
		env.modDB.parent:Print()
	end
	env.modDB:Print()
	if env.minion then
		ConPrintf("=== Minion Mod DB ===")
		env.minion.modDB:Print()
	end
	ConPrintf("=== Enemy Mod DB ===")
	env.enemyDB:Print()
	local mainSkill = env.minion and env.minion.mainSkill or env.player.mainSkill
	ConPrintf("=== Main Skill ===")
	for _, skillEffect in ipairs(mainSkill.effectList) do
		ConPrintf("%s %d/%d", skillEffect.grantedEffect.name, skillEffect.level, skillEffect.quality)
	end
	ConPrintf("=== Main Skill Flags ===")
	ConPrintf("Mod: %s", modLib.formatFlags(mainSkill.skillCfg.flags, ModFlag))
	ConPrintf("Keyword: %s", modLib.formatFlags(mainSkill.skillCfg.keywordFlags, KeywordFlag))
	ConPrintf("=== Main Skill Mods ===")
	mainSkill.skillModList.parent:Print()
	mainSkill.skillModList:Print()
	ConPrintf("=== Main Skill Data ===")
	prettyPrintTable(mainSkill.skillData)
	ConPrintf("== Aux Skills ==")
	for i, aux in ipairs(env.auxSkillList) do
		ConPrintf("Skill #%d:", i)
		for _, skillEffect in ipairs(aux.effectList) do
			ConPrintf("  %s %d/%d", skillEffect.grantedEffect.name, skillEffect.level, skillEffect.quality)
		end
	end
	ConPrintf("== Output Table ==")
	prettyPrintTable(env.player.output)
end


---@class CalcOverride
---@field spec PassiveSpec?
---@field addNodes table<Node|number, boolean>? A set of passive nodes. Only keyed by node id for anointed nodes.
---@field removeNodes table<Node|number, boolean>? A set of passive nodes. Only keyed by node id for anointed nodes.
---@field repSlotName string? The name of the replaced item slot
---@field repItem Item?
---@field repItems table<string, Item>? AI simultaneous replacement map keyed by actual equipment slot
---@field aiSkillGroups table? Detached calculation-only socket groups for AI gem evaluation
---@field aiCharacterLevel number? Bounded future player level for isolated CALCULATOR scenarios
---@field toggleFlask Item? Item object used as a table key.
---@field toggleTincture Item? Item object used as a table key.
---@field conditions string[]?
---@field extraJewelFuncs ModList?

-- Get calculator for other changes (adding/removing nodes, items, gems, etc)
---@param build Build
---@return fun(override?: CalcOverride, useFullDPS?: boolean): Output calcFunc
---@return Output output
function calcs.getMiscCalculator(build)
	-- Run base calculation pass
	local env, cachedPlayerDB, cachedEnemyDB, cachedMinionDB = calcs.initEnv(build, "CALCULATOR")
	calcs.perform(env)
	local fullDPS = calcs.calcFullDPS(build, "CALCULATOR", {}, { cachedPlayerDB = cachedPlayerDB, cachedEnemyDB = cachedEnemyDB, cachedMinionDB = cachedMinionDB, env = nil})
	local usedFullDPS = #fullDPS.skills > 0
	if usedFullDPS then
		env.player.output.SkillDPS = fullDPS.skills
		env.player.output.FullDPS = fullDPS.combinedDPS
		env.player.output.FullDotDPS = fullDPS.TotalDotDPS
	end
	return function(override, useFullDPS)
		local env, cachedPlayerDB, cachedEnemyDB, cachedMinionDB = calcs.initEnv(build, "CALCULATOR", override)
		-- Trigger-source calculations shared by this override's main and Full DPS passes
		env.triggerSourceCache = { }
		calcs.perform(env)
		local mainUUID = cacheSkillUUID(env.player.mainSkill, env)
		local mainEntry = GlobalCache.cachedData["CALCULATOR"][mainUUID]
		if mainEntry and mainEntry.Env == env then
			env.triggerSourceCache[mainUUID] = mainEntry
		end
		if (useFullDPS ~= false or build.viewMode == "TREE") and usedFullDPS then
			-- prevent upcoming calculation from using Cached Data and thus forcing it to re-calculate new FullDPS roll-up 
			-- without this, FullDPS increase/decrease when for node/item/gem comparison would be all 0 as it would be comparing
			-- A with A (due to cache reuse) instead of A with B
			local fullDPS = calcs.calcFullDPS(build, "CALCULATOR", override, { cachedPlayerDB = cachedPlayerDB, cachedEnemyDB = cachedEnemyDB, cachedMinionDB = cachedMinionDB, env = nil, triggerSourceCache = env.triggerSourceCache })
			env.player.output.SkillDPS = fullDPS.skills
			env.player.output.FullDPS = fullDPS.combinedDPS
			env.player.output.FullDotDPS = fullDPS.TotalDotDPS
		end
		return env.player.output
	end, env.player.output
end

local function getActiveSkillCount(activeSkill)
	if not activeSkill.socketGroup then
		return 1, true
	elseif activeSkill.socketGroup.groupCount then
		return activeSkill.socketGroup.groupCount, true
	else
		local gemList = activeSkill.socketGroup.gemList
		for _, gemData in pairs(gemList) do
			if gemData.gemData then
				if gemData.gemData.vaalGem then
					if activeSkill.activeEffect.grantedEffect == gemData.gemData.grantedEffectList[1] then
						return gemData.count or 1,  gemData.enableGlobal1 == true
					elseif activeSkill.activeEffect.grantedEffect == gemData.gemData.grantedEffectList[2] then
						return gemData.count or 1,  gemData.enableGlobal2 == true
					end
				else
					if (activeSkill.activeEffect.grantedEffect == gemData.gemData.grantedEffect and not gemData.gemData.grantedEffect.support) or (activeSkill.activeEffect.grantedEffect == gemData.gemData.secondaryGrantedEffect) then
						return gemData.count or 1, true
					end
				end
			end
		end
	end
	return 1, true
end

function calcs.calcFullDPS(build, mode, override, specEnv)
	local fullEnv, cachedPlayerDB, cachedEnemyDB, cachedMinionDB = calcs.initEnv(build, mode, override, specEnv)
	fullEnv.triggerSourceCache = mode == "CALCULATOR" and (specEnv and specEnv.triggerSourceCache or { }) or nil
	local usedEnv = nil

	local fullDPS = {
		combinedDPS = 0,
		TotalDotDPS = 0,
		skills = { },
		TotalPoisonDPS = 0,
		causticGroundDPS = 0,
		impaleDPS = 0,
		igniteDPS = 0,
		burningGroundDPS = 0,
		bleedDPS = 0,
		corruptingBloodDPS = 0,
		decayDPS = 0,
		dotDPS = 0,
		cullingMulti = 0
	}

	local bleedSource = ""
	local corruptingBloodSource = ""
	local igniteSource = ""
	local burningGroundSource = ""
	local causticGroundSource = ""
	
	for _, activeSkill in ipairs(fullEnv.player.activeSkillList) do
		if activeSkill.socketGroup and activeSkill.socketGroup.includeInFullDPS then
			local activeSkillCount, enabled = getActiveSkillCount(activeSkill)
			if enabled then
				fullEnv.player.mainSkill = activeSkill
				calcs.perform(fullEnv, true)
				usedEnv = fullEnv
				local minionName = nil
				if activeSkill.minion or usedEnv.minion then
					if usedEnv.minion.output.TotalDPS and usedEnv.minion.output.TotalDPS > 0 then
						minionName = (activeSkill.minion and activeSkill.minion.minionData.name..": ") or (usedEnv.minion and usedEnv.minion.minionData.name..": ") or ""
						t_insert(fullDPS.skills, { name = activeSkill.activeEffect.grantedEffect.name, dps = usedEnv.minion.output.TotalDPS, count = activeSkillCount, trigger = activeSkill.infoTrigger, skillPart = minionName..activeSkill.skillPartName })
						fullDPS.combinedDPS = fullDPS.combinedDPS + usedEnv.minion.output.TotalDPS * activeSkillCount
					end
					if usedEnv.minion.output.BleedDPS and usedEnv.minion.output.BleedDPS > fullDPS.bleedDPS then
						fullDPS.bleedDPS = usedEnv.minion.output.BleedDPS
						bleedSource = activeSkill.activeEffect.grantedEffect.name
					end
					if usedEnv.minion.output.IgniteDPS and usedEnv.minion.output.IgniteDPS > fullDPS.igniteDPS then
						fullDPS.igniteDPS = usedEnv.minion.output.IgniteDPS
						igniteSource = activeSkill.activeEffect.grantedEffect.name
					end
					if usedEnv.minion.output.PoisonDPS and usedEnv.minion.output.PoisonDPS > 0 then
						fullDPS.TotalPoisonDPS = fullDPS.TotalPoisonDPS + usedEnv.minion.output.TotalPoisonDPS * activeSkillCount
					end
					if usedEnv.minion.output.ImpaleDPS and usedEnv.minion.output.ImpaleDPS > 0 then
						fullDPS.impaleDPS = fullDPS.impaleDPS + usedEnv.minion.output.ImpaleDPS * activeSkillCount
					end
					if usedEnv.minion.output.DecayDPS and usedEnv.minion.output.DecayDPS > 0 then
						fullDPS.decayDPS = fullDPS.decayDPS + usedEnv.minion.output.DecayDPS
					end
					if usedEnv.minion.output.TotalDot and usedEnv.minion.output.TotalDot > 0 then
						fullDPS.dotDPS = fullDPS.dotDPS + usedEnv.minion.output.TotalDot
					end
					if usedEnv.minion.output.CullMultiplier and usedEnv.minion.output.CullMultiplier > 1 and usedEnv.minion.output.CullMultiplier > fullDPS.cullingMulti then
						fullDPS.cullingMulti = usedEnv.minion.output.CullMultiplier
					end
					-- This is a fix to prevent skills such as Absolution or Dominating Blow from being counted multiple times when increasing minions count
					if (activeSkill.activeEffect.grantedEffect.name:match("Absolution") and fullEnv.modDB:Flag(false, "Condition:AbsolutionSkillDamageCountedOnce"))
						or (activeSkill.activeEffect.grantedEffect.name:match("Dominating Blow") and fullEnv.modDB:Flag(false, "Condition:DominatingBlowSkillDamageCountedOnce"))
						or (activeSkill.activeEffect.grantedEffect.name:match("Holy Strike") and fullEnv.modDB:Flag(false, "Condition:HolyStrikeSkillDamageCountedOnce"))then
						activeSkillCount = 1
						activeSkill.infoMessage2 = "Skill Damage"
					end
				end

				if activeSkill.mirage then
					local mirageCount = (activeSkill.mirage.count or 1) * activeSkillCount
					if activeSkill.mirage.output.TotalDPS and activeSkill.mirage.output.TotalDPS > 0 then
						t_insert(fullDPS.skills, { name = activeSkill.mirage.name .. " (Mirage)", dps = activeSkill.mirage.output.TotalDPS, count = mirageCount, trigger = activeSkill.mirage.infoTrigger, skillPart = activeSkill.mirage.skillPartName })
						fullDPS.combinedDPS = fullDPS.combinedDPS + activeSkill.mirage.output.TotalDPS * mirageCount
					end
					if activeSkill.mirage.output.BleedDPS and activeSkill.mirage.output.BleedDPS > fullDPS.bleedDPS then
						fullDPS.bleedDPS = activeSkill.mirage.output.BleedDPS
						bleedSource = activeSkill.activeEffect.grantedEffect.name .. " (Mirage)"
					end
					if activeSkill.mirage.output.IgniteDPS and activeSkill.mirage.output.IgniteDPS > fullDPS.igniteDPS then
						fullDPS.igniteDPS = activeSkill.mirage.output.IgniteDPS
						igniteSource = activeSkill.activeEffect.grantedEffect.name .. " (Mirage)"
					end
					if activeSkill.mirage.output.PoisonDPS and activeSkill.mirage.output.PoisonDPS > 0 then
						fullDPS.TotalPoisonDPS = fullDPS.TotalPoisonDPS + activeSkill.mirage.output.TotalPoisonDPS * mirageCount
					end
					if activeSkill.mirage.output.ImpaleDPS and activeSkill.mirage.output.ImpaleDPS > 0 then
						fullDPS.impaleDPS = fullDPS.impaleDPS + activeSkill.mirage.output.ImpaleDPS * mirageCount
					end
					if activeSkill.mirage.output.DecayDPS and activeSkill.mirage.output.DecayDPS > 0 then
						fullDPS.decayDPS = fullDPS.decayDPS + activeSkill.mirage.output.DecayDPS
					end
					if activeSkill.mirage.output.TotalDot and activeSkill.mirage.output.TotalDot > 0 and (activeSkill.skillFlags.DotCanStack or (usedEnv.player.output.TotalDot and usedEnv.player.output.TotalDot == 0)) then
						fullDPS.dotDPS = fullDPS.dotDPS + activeSkill.mirage.output.TotalDot * (activeSkill.skillFlags.DotCanStack and mirageCount or 1)
					end
					if activeSkill.mirage.output.CullMultiplier and activeSkill.mirage.output.CullMultiplier > 1 and activeSkill.mirage.output.CullMultiplier > fullDPS.cullingMulti then
						fullDPS.cullingMulti = activeSkill.mirage.output.CullMultiplier
					end
					if activeSkill.mirage.output.BurningGroundDPS and activeSkill.mirage.output.BurningGroundDPS > fullDPS.burningGroundDPS then
						fullDPS.burningGroundDPS = activeSkill.mirage.output.BurningGroundDPS
						burningGroundSource = activeSkill.activeEffect.grantedEffect.name .. " (Mirage)"
					end
					if activeSkill.mirage.output.CausticGroundDPS and activeSkill.mirage.output.CausticGroundDPS > fullDPS.causticGroundDPS then
						fullDPS.causticGroundDPS = activeSkill.mirage.output.CausticGroundDPS
						causticGroundSource = activeSkill.activeEffect.grantedEffect.name .. " (Mirage)"
					end
				end

				if usedEnv.player.output.TotalDPS and usedEnv.player.output.TotalDPS > 0 then
					t_insert(fullDPS.skills, { name = activeSkill.activeEffect.grantedEffect.name, dps = usedEnv.player.output.TotalDPS, count = activeSkillCount, trigger = activeSkill.infoTrigger, skillPart = minionName and activeSkill.infoMessage2 or activeSkill.skillPartName })
					fullDPS.combinedDPS = fullDPS.combinedDPS + usedEnv.player.output.TotalDPS * activeSkillCount
				end
				if usedEnv.player.output.BleedDPS and usedEnv.player.output.BleedDPS > fullDPS.bleedDPS then
					fullDPS.bleedDPS = usedEnv.player.output.BleedDPS
					bleedSource = activeSkill.activeEffect.grantedEffect.name
				end
				if usedEnv.player.output.CorruptingBloodDPS and usedEnv.player.output.CorruptingBloodDPS > fullDPS.corruptingBloodDPS then
					fullDPS.corruptingBloodDPS = usedEnv.player.output.CorruptingBloodDPS
					corruptingBloodSource = activeSkill.activeEffect.grantedEffect.name
				end
				if usedEnv.player.output.IgniteDPS and usedEnv.player.output.IgniteDPS > fullDPS.igniteDPS then
					fullDPS.igniteDPS = usedEnv.player.output.IgniteDPS
					igniteSource = activeSkill.activeEffect.grantedEffect.name
				end
				if usedEnv.player.output.BurningGroundDPS and usedEnv.player.output.BurningGroundDPS > fullDPS.burningGroundDPS then
					fullDPS.burningGroundDPS = usedEnv.player.output.BurningGroundDPS
					burningGroundSource = activeSkill.activeEffect.grantedEffect.name
				end
				if usedEnv.player.output.PoisonDPS and usedEnv.player.output.PoisonDPS > 0 then
					fullDPS.TotalPoisonDPS = fullDPS.TotalPoisonDPS + usedEnv.player.output.TotalPoisonDPS * activeSkillCount
				end
				if usedEnv.player.output.CausticGroundDPS and usedEnv.player.output.CausticGroundDPS > fullDPS.causticGroundDPS then
					fullDPS.causticGroundDPS = usedEnv.player.output.CausticGroundDPS
					causticGroundSource = activeSkill.activeEffect.grantedEffect.name
				end
				if usedEnv.player.output.ImpaleDPS and usedEnv.player.output.ImpaleDPS > 0 then
					fullDPS.impaleDPS = fullDPS.impaleDPS + usedEnv.player.output.ImpaleDPS * activeSkillCount
				end
				if usedEnv.player.output.DecayDPS and usedEnv.player.output.DecayDPS > 0 then
					fullDPS.decayDPS = fullDPS.decayDPS + usedEnv.player.output.DecayDPS
				end
				if usedEnv.player.output.TotalDot and usedEnv.player.output.TotalDot > 0 then
					fullDPS.dotDPS = fullDPS.dotDPS + usedEnv.player.output.TotalDot * (activeSkill.skillFlags.DotCanStack and activeSkillCount or 1)
				end
				if usedEnv.player.output.CullMultiplier and usedEnv.player.output.CullMultiplier > 1 and usedEnv.player.output.CullMultiplier > fullDPS.cullingMulti then
					fullDPS.cullingMulti = usedEnv.player.output.CullMultiplier
				end

				-- Re-Build env calculator for new run
				local accelerationTbl = {
					nodeAlloc = true,
					requirementsItems = true,
					requirementsGems = true,
					skills = true,
					everything = true,
				}
				fullEnv, _, _, _ = calcs.initEnv(build, mode, override, { cachedPlayerDB = cachedPlayerDB, cachedEnemyDB = cachedEnemyDB, cachedMinionDB = cachedMinionDB, env = fullEnv, accelerate = accelerationTbl })
			end
		end
	end

	-- Re-Add ailment DPS components
	fullDPS.TotalDotDPS = 0
	if fullDPS.bleedDPS > 0 then
		t_insert(fullDPS.skills, { name = "Best Bleed DPS", dps = fullDPS.bleedDPS, count = 1, source = bleedSource })
		fullDPS.TotalDotDPS = fullDPS.TotalDotDPS + fullDPS.bleedDPS
	end
	if fullDPS.corruptingBloodDPS > 0 then
		t_insert(fullDPS.skills, { name = "Corrupting Blood DPS", dps = fullDPS.corruptingBloodDPS, count = 1, source = corruptingBloodSource })
		fullDPS.TotalDotDPS = fullDPS.TotalDotDPS + fullDPS.corruptingBloodDPS
	end
	if fullDPS.igniteDPS > 0 then
		t_insert(fullDPS.skills, { name = "Best Ignite DPS", dps = fullDPS.igniteDPS, count = 1, source = igniteSource })
		fullDPS.TotalDotDPS = fullDPS.TotalDotDPS + fullDPS.igniteDPS
	end
	if fullDPS.burningGroundDPS > 0 then
		t_insert(fullDPS.skills, { name = "Best Burning Ground DPS", dps = fullDPS.burningGroundDPS, count = 1, source = burningGroundSource })
		fullDPS.TotalDotDPS = fullDPS.TotalDotDPS + fullDPS.burningGroundDPS
	end
	if fullDPS.TotalPoisonDPS > 0 then
		fullDPS.TotalPoisonDPS = m_min(fullDPS.TotalPoisonDPS, data.misc.DotDpsCap)
		t_insert(fullDPS.skills, { name = "Full Poison DPS", dps = fullDPS.TotalPoisonDPS, count = 1 })
		fullDPS.TotalDotDPS = fullDPS.TotalDotDPS + fullDPS.TotalPoisonDPS
	end
	if fullDPS.causticGroundDPS > 0 then
		t_insert(fullDPS.skills, { name = "Best Caustic Ground DPS", dps = fullDPS.causticGroundDPS, count = 1, source = causticGroundSource })
		fullDPS.TotalDotDPS = fullDPS.TotalDotDPS + fullDPS.causticGroundDPS
	end
	if fullDPS.impaleDPS > 0 then
		t_insert(fullDPS.skills, { name = "Full Impale DPS", dps = fullDPS.impaleDPS, count = 1 })
		fullDPS.combinedDPS = fullDPS.combinedDPS + fullDPS.impaleDPS
	end
	if fullDPS.decayDPS > 0 then
		t_insert(fullDPS.skills, { name = "Full Decay DPS", dps = fullDPS.decayDPS, count = 1 })
		fullDPS.TotalDotDPS = fullDPS.TotalDotDPS + fullDPS.decayDPS
	end
	if fullDPS.dotDPS > 0 then
		t_insert(fullDPS.skills, { name = "Full DoT DPS", dps = fullDPS.dotDPS, count = 1 })
		fullDPS.TotalDotDPS = fullDPS.TotalDotDPS + fullDPS.dotDPS
	end
	fullDPS.TotalDotDPS = m_min(fullDPS.TotalDotDPS, data.misc.DotDpsCap)
	fullDPS.combinedDPS = fullDPS.combinedDPS + fullDPS.TotalDotDPS
	if fullDPS.cullingMulti > 0 then
		fullDPS.cullingDPS = fullDPS.combinedDPS * (fullDPS.cullingMulti - 1)
		t_insert(fullDPS.skills, { name = "Full Culling DPS", dps = fullDPS.cullingDPS, count = 1 })
		fullDPS.combinedDPS = fullDPS.combinedDPS + fullDPS.cullingDPS
	end

	return fullDPS
end

-- Process active skill; a trigger-source cost probe returns the partial output of a rejected candidate
function calcs.buildActiveSkill(env, mode, skill, targetUUID, limitedProcessingFlags, minimumCost, sourceCache)
	-- Only a rejected probe's environment can be reused: published results keep referencing theirs
	local reusable = sourceCache and sourceCache.rejectedEnv
	if reusable then
		sourceCache.rejectedEnv = nil
	end
	local fullEnv, cachedPlayerDB, cachedEnemyDB, cachedMinionDB = calcs.initEnv(env.build, mode, env.override, reusable)
	fullEnv.buildBreakdown = false
	fullEnv.triggerSourceCost = minimumCost

	-- env.limitedSkills contains a map of uuids that should be limited in calculation
	-- this is in order to prevent infinite recursion loops
	fullEnv.limitedSkills = fullEnv.limitedSkills or {}
	for uuid, _ in pairs(env.limitedSkills or {}) do
		fullEnv.limitedSkills[uuid] = true
	end
	for _, uuid in ipairs(limitedProcessingFlags or {}) do
		fullEnv.limitedSkills[uuid] = true
	end

	targetUUID = targetUUID or cacheSkillUUID(skill, env)
	for _, activeSkill in ipairs(fullEnv.player.activeSkillList) do
		local activeSkillUUID = cacheSkillUUID(activeSkill, fullEnv)
		if activeSkillUUID == targetUUID then
			fullEnv.player.mainSkill = activeSkill
			if calcs.perform(fullEnv, true) == false then
				if sourceCache and not fullEnv.minion and not activeSkill.mirage and not activeSkill.skillFlags.globalTrigger then
					sourceCache.rejectedEnv = { env = fullEnv, cachedPlayerDB = cachedPlayerDB, cachedEnemyDB = cachedEnemyDB, cachedMinionDB = cachedMinionDB, accelerate = { nodeAlloc = not (env.override.addNodes or env.override.removeNodes), requirementsItems = true, requirementsGems = true, skills = true } }
				end
				return fullEnv.player.output
			end
			return
		end
	end
	ConPrintf("[calcs.buildActiveSkill] Failed to process skill: " .. skill.activeEffect.grantedEffect.name)
end

-- AI candidate resource probe: isolated CALCULATOR cache, never changes selected skills.
-- Limit the number of native passes and explicitly mark incomplete results.
-- A bounded, isolated native calculation for simultaneous replacements.
-- Weapon replacements use the active weapon set, with no implicit removal
-- of an incompatible off-hand. Jewels and special slots remain unsupported.
-- The legacy one-item calculator remains unchanged.
local aiCombinationSlots = { Amulet = true, Belt = true, ["Ring 1"] = true,
	["Ring 2"] = true, Helmet = true, Gloves = true, Boots = true, ["Body Armour"] = true,
	["Weapon 1"] = true, ["Weapon 2"] = true }
-- Same ordinary weapon-type rules as ItemsTab:IsItemValidForSlot, but
-- evaluated against the proposed pair rather than the equipped main hand.
function calcs.isAIWeaponPairValid(weaponInfo, mainHand, offHand)
	if mainHand and (not mainHand.base or not mainHand.base.weapon) then return false end
	if not offHand then return true end
	if not offHand.base then return false end
	if mainHand and mainHand.weaponData and mainHand.weaponData[1]
		and mainHand.weaponData[1].countsAsDualWielding then return false end
	local mainType = mainHand and mainHand.base.type or "None"
	local offType = offHand.type
	local offInfo = weaponInfo[offType]
	if mainType == "Bow" then return offType == "Quiver" end
	if mainType == "None" then return offType == "Shield" or (offInfo and offInfo.oneHand) or false end
	local mainInfo = weaponInfo[mainType]
	if not mainInfo or not mainInfo.oneHand then return false end
	return offType == "Shield" or (offInfo and offInfo.oneHand
		and ((mainType == "Wand") == (offType == "Wand"))) or false
end

-- Clone only mutable skill group and gem instances. Retain native gem data,
-- granted effects and item identities; never replace the build's saved lists.
-- The same detached view is used by the main, Full DPS and trigger passes.
local function aiDetachedSkillGroups(build)
	local groups = {}
	for i, group in ipairs(build.skillsTab.socketGroupList) do
		local copy = {}
		for key, value in pairs(group) do copy[key] = value end
		copy.gemList = {}
		copy.displayGemList, copy.displaySkillList, copy.displaySkillListCalcs = nil, nil, nil
		for j, gem in ipairs(group.gemList) do
			local instance = {}
			for key, value in pairs(gem) do instance[key] = value end
			instance.displayEffect, instance.supportEffect = nil, nil
			copy.gemList[j] = instance
		end
		groups[i] = copy
	end
	return groups
end

-- Shared native slot and weapon-pair preparation for detached equipment.
local function aiPrepareCombinationItems(build,replacements)
	if type(replacements) ~= "table" then return nil, 1 end
	local count, items = 0, {}
	local tab = build.itemsTab
	local suffix = tab.activeItemSet.useSecondWeaponSet and " Swap" or ""
	local function actualSlot(slot)
		return (slot == "Weapon 1" or slot == "Weapon 2") and slot .. suffix or slot
	end
	local function equipped(slot)
		local control = tab.slots[actualSlot(slot)]
		return control and tab.items[control.selItemId]
	end
	for slot, item in pairs(replacements) do
		count = count + 1
		if count > 3 or not aiCombinationSlots[slot] or not tab.slots[actualSlot(slot)]
			or type(item) ~= "table" or not item.base then return nil, 2 end
		if slot ~= "Weapon 1" and slot ~= "Weapon 2"
			and not tab:IsItemValidForSlot(item, slot) then return nil, 3 end
		items[actualSlot(slot)] = item
	end
	if count < 1 then return nil, 4 end
	if replacements["Weapon 1"] or replacements["Weapon 2"] then
		if not calcs.isAIWeaponPairValid(build.data.weaponTypeInfo,
			replacements["Weapon 1"] or equipped("Weapon 1"),
			replacements["Weapon 2"] or equipped("Weapon 2")) then return nil, 5 end
	end
	return items
end

-- Optional detached mode for the budget optimiser; legacy callers are unchanged.
function calcs.getAICombinationOutput(build, replacements, detached, futureLevel)
	-- Progression uses the same item/weapon/slot validation and native
	-- calculator as ordinary combinations. Never allow a saved-group view.
	if futureLevel ~= nil and (not detached or type(futureLevel) ~= "number"
		or type(build.characterLevel) ~= "number" or futureLevel < build.characterLevel
		or futureLevel > 100 or futureLevel % 1 ~= 0) then return nil,nil,9 end
	local items,reason = aiPrepareCombinationItems(build,replacements)
	if not items then return nil,nil,reason end
	local priorCache = GlobalCache.cachedData["CALCULATOR"]
	local phase = 10
	local ok, output, details, rejected = pcall(function()
		GlobalCache.cachedData["CALCULATOR"] = {}
		local groups = detached and aiDetachedSkillGroups(build) or nil
		local override = { repItems = items, aiSkillGroups = groups, aiCharacterLevel = futureLevel }
		local env, cachedPlayerDB, cachedEnemyDB, cachedMinionDB = calcs.initEnv(build, "CALCULATOR", override)
		phase = 11
		for slot, item in pairs(replacements) do
			-- A disabled or displaced replacement is not an evaluated combination.
			if env.player.itemList[slot] ~= item then return nil, nil, 6 end
		end
		phase = 12
		env.triggerSourceCache = {}
		if calcs.perform(env) == false then return nil, nil, 7 end
		phase = 13
		for slot, item in pairs(replacements) do
			if env.player.itemList[slot] ~= item then return nil, nil, 8 end
		end
		if futureLevel ~= nil and env.player.level ~= futureLevel then return nil,nil,9 end
		local extra = futureLevel ~= nil and env.modDB:Sum("BASE",nil,"ExtraPoints") or nil
		phase = 14
		local full = calcs.calcFullDPS(build, "CALCULATOR", override, {
			cachedPlayerDB = cachedPlayerDB, cachedEnemyDB = cachedEnemyDB,
			cachedMinionDB = cachedMinionDB, env = nil, triggerSourceCache = env.triggerSourceCache,
		})
		phase = 15
		if #full.skills > 0 then
			env.player.output.SkillDPS = full.skills
			env.player.output.FullDPS = full.combinedDPS
			env.player.output.FullDotDPS = full.TotalDotDPS
		end
		return env.player.output, {
			repItems = items, effectiveItems = env.player.itemList, skillGroups = groups,
			mainSkill = env.player.mainSkill, activeSkills = env.player.activeSkillList,
			playerLevel = env.player.level, enemyLevel = env.enemyLevel, extraPoints = extra,
			override = override,
		}
	end)
	GlobalCache.cachedData["CALCULATOR"] = priorCache
	if ok then return output, details, rejected end
	-- Numeric-only failure diagnostics; do not export native paths or messages.
	local line = tonumber(tostring(output):match(":(%d+):")) or 0
	return nil, nil, phase, line
end

-- Read-only passive baseline for offline comparisons. Use a fresh native
-- calculator and restore the shared cache even when calculation fails.
-- Shallow cache ownership/entry snapshot for read-only optimiser auditing.
-- Do not copy cached environments recursively (they contain cycles).
function calcs.getAIPassiveCacheSnapshot(includeCalcs)
	local snapshot = {}
	local modes = includeCalcs and {"MAIN", "CALCULATOR", "CALCS"} or {"MAIN", "CALCULATOR"}
	for _, mode in ipairs(modes) do
		local cache = GlobalCache.cachedData[mode]
		local row = { reference = cache, entries = {} }
		for key, value in pairs(cache or {}) do row.entries[key] = value end
		snapshot[mode] = row
	end
	return snapshot
end

function calcs.getAIPassiveBaseline(build)
	local priorCache = GlobalCache.cachedData["CALCULATOR"]
	local ok, output = pcall(function()
		GlobalCache.cachedData["CALCULATOR"] = {}
		local _, baseline = calcs.getMiscCalculator(build)
		return baseline
	end)
	GlobalCache.cachedData["CALCULATOR"] = priorCache
	if ok and type(output) == "table" and type(output.Life) == "number" then
		return output
	end
	return nil
end

-- Ordinary passive eligibility shared by single-node and path scenarios.
local function aiPassiveNode(build, nodeId)
	local spec = build.spec
	local node = spec and type(nodeId) == "number" and spec.nodes[nodeId]
	if not node or (node.type ~= "Normal" and node.type ~= "Notable")
		or node.ascendancyName or node.isProxy or node.isMultipleChoiceOption
		or node.expansionJewel or node.isJewelSocket or node.conqueredBy
		or not spec.tree.nodes[nodeId] or #(node.intuitiveLeapLikesAffecting or {}) > 0 then
		return nil, 1
	end
	local mainEnv = build.calcsTab.mainEnv
	if not mainEnv or not mainEnv.grantedPassives then return nil, 2 end
	if mainEnv.grantedPassives[nodeId] then return nil, 1 end
	return node
end


-- One isolated native calculation for the entire override, never a sum of deltas.
local function aiPassiveOutput(build, override, captureReservation, captureReferenceContext)
	local priorCache = GlobalCache.cachedData["CALCULATOR"]
	local phase = 51
	local ok, output, extra, native = pcall(function()
		GlobalCache.cachedData["CALCULATOR"] = {}
		local env, cachedPlayerDB, cachedEnemyDB, cachedMinionDB = calcs.initEnv(build, "CALCULATOR", override)
		phase = 52
		local function applied()
			for node in pairs(override.addNodes or {}) do
				if not env.allocNodes[node.id] then return false end
				if override.repItems and env.grantedPassives[node.id] then return false end
			end
			for slot,item in pairs(override.repItems or {}) do
				if env.player.itemList[slot:gsub(" Swap$","")] ~= item then return false end
			end
			for node in pairs(override.removeNodes or {}) do
				if env.allocNodes[node.id] then return false end
			end
			return true
		end
		if not applied() then return nil end
		env.triggerSourceCache = {}
		phase = 53
		if captureReservation or captureReferenceContext then env.aiReservationCapture = {} end
		if calcs.perform(env) == false then return nil end
		local reservation = env.aiReservationCapture
		phase = 54
		if not applied() then return nil end
		phase = 55
		local extra = env.modDB:Sum("BASE", nil, "ExtraPoints")
		phase = 56
		local full = calcs.calcFullDPS(build, "CALCULATOR", override, {
			cachedPlayerDB = cachedPlayerDB, cachedEnemyDB = cachedEnemyDB,
			cachedMinionDB = cachedMinionDB, env = nil, triggerSourceCache = env.triggerSourceCache,
		})
		if #full.skills > 0 then
			env.player.output.SkillDPS = full.skills
			env.player.output.FullDPS = full.combinedDPS
			env.player.output.FullDotDPS = full.TotalDotDPS
		end
		phase = 57
		local referenceContext
		if captureReferenceContext then
			local captured,value=pcall(captureReferenceContext,build,env,cacheSkillUUID)
			if captured then referenceContext=value end
		end
		return env.player.output, extra, {
			referenceContext=referenceContext,
			effectiveItems = env.player.itemList, mainSkill = env.player.mainSkill,
			activeSkills = env.player.activeSkillList, reservation = reservation,
			playerLevel = env.player.level, enemyLevel = env.enemyLevel,
		}
	end)
	GlobalCache.cachedData["CALCULATOR"] = priorCache
	if ok and type(output) == "table" and type(output.Life) == "number" then return output, nil, extra, native end
	return nil, 5, phase, not ok and (tonumber(tostring(output):match(":(%d+):")) or 0) or 0
end

-- Unchanged native baseline using the isolated gem calculation path.
-- Reuse the existing protected native calculation and Full DPS roll-up.
function calcs.getAIGemBaseline(build)
	local groups = aiDetachedSkillGroups(build)
	local output, reason, phaseOrExtra, nativeOrErrorLine = aiPassiveOutput(build, { aiSkillGroups = groups })
	if not output then return nil, reason, phaseOrExtra, nativeOrErrorLine end
	nativeOrErrorLine.skillGroups = groups
	return output, nativeOrErrorLine
end

-- Future levels are calculator-only. Do not edit the saved level or
-- derive stats from estimated per-level gains. Return the identical override
-- for subsequent native per-skill resource probes.
function calcs.getAIProgressionLevelOutput(build, level, captureReferenceContext)
	if type(level) ~= "number" or type(build.characterLevel) ~= "number"
		or level < build.characterLevel or level > 100 or level % 1 ~= 0 then return nil,11 end
	local groups = aiDetachedSkillGroups(build)
	local override = { aiSkillGroups = groups, aiCharacterLevel = level }
	-- Only the isolated reference caller requests diagnostic native copy provenance.
	if captureReferenceContext then override.aiReferenceDependencyCapture=true end
	local output, reason, extra, native = aiPassiveOutput(build, override, nil, captureReferenceContext)
	if not output then return nil,reason end
	if native.playerLevel ~= level then return nil,12 end
	native.skillGroups, native.extraPoints = groups, extra
	return output,native,override
end

-- Native reservation evidence for an unchanged detached skill view.
-- Flat and percentage contributions are recorded separately at calculation time.
-- Do not sum per-skill rounded display amounts to infer total reservation.
function calcs.getAIReservationBaseline(build)
	local groups = aiDetachedSkillGroups(build)
	local output, reason, phase, native = aiPassiveOutput(build, { aiSkillGroups = groups }, true)
	if not output then return nil, reason, phase, native end
	if not native.reservation or type(native.reservation.skills) ~= "table" then return nil, 5 end
	native.skillGroups = groups
	return output, native
end

-- Reconcile the captured native aggregates without changing the calculator.
-- Round once across all percentage contributions, including non-skill seeds.
-- A zero-sized pool has no published reservation output; do not certify it.
function calcs.getAIReservationAccounting(output, capture)
	local function finite(v)
		return type(v) == "number" and v == v and math.abs(v) < 1e12
	end
	local function equal(a,b)
		return finite(a) and finite(b) and math.abs(a-b) <= 1e-9 * math.max(1,math.abs(a),math.abs(b))
	end
	if type(output) ~= "table" or type(capture) ~= "table" or type(capture.skills) ~= "table"
		or type(capture.initial) ~= "table" or type(capture.pools) ~= "table" then return nil, 1 end
	local result = {}
	for _,pool in ipairs({"Life","Mana"}) do
		local initial, native = capture.initial[pool], capture.pools[pool]
		if type(initial) ~= "table" or type(native) ~= "table" then return nil, 2 end
		for _,v in ipairs({"base","percent","uncancellablePercent"}) do
			if not finite(initial[v]) or not finite(native[v]) then return nil, 3 end
		end
		if not finite(native.max) or native.max < 0 or not finite(native.rawReserved)
			or not equal(native.max,output[pool]) then return nil, 3 end
		local skillBase, skillPercent, individualRounded = 0,0,0
		for _,row in ipairs(capture.skills) do
			if row.status == 1 then
				local r = row[pool]
				if type(r) ~= "table" or not finite(r.reservedFlat) or not finite(r.reservedPercent)
					or r.reservedFlat < 0 or r.reservedPercent < 0 then return nil, 4 end
				skillBase = skillBase + r.reservedFlat
				skillPercent = skillPercent + r.reservedPercent
				individualRounded = individualRounded + r.reservedFlat + math.ceil(native.max * r.reservedPercent / 100)
			elseif (row.status ~= 0 and row.status ~= -1) or row[pool] ~= nil then return nil, 4 end
		end
		local row = {
			max = native.max, skillBase = skillBase, skillPercent = skillPercent,
			nonSkillBase = initial.base, nonSkillPercent = initial.percent,
			nativeBase = native.base, nativePercent = native.percent,
			nativeRawReserved = native.rawReserved,
			initialUncancellablePercent = initial.uncancellablePercent,
			nativeUncancellablePercent = native.uncancellablePercent,
			contributionsMet = equal(skillBase + initial.base,native.base)
				and equal(skillPercent + initial.percent,native.percent) and 1 or 0,
			poolKnown = 0, accountingMet = -1, overreserved = -1,
		}
		if native.max > 0 then
			if not finite(native.percentAmount) or not finite(native.reserved) or not finite(native.unreserved)
				or not finite(output[pool.."Reserved"]) or not finite(output[pool.."Unreserved"]) then return nil, 5 end
			row.poolKnown = 1
			row.nativePercentAmount = native.percentAmount
			row.nativeReserved, row.nativeUnreserved = native.reserved, native.unreserved
			row.individualRounded = individualRounded + initial.base + math.ceil(native.max * initial.percent / 100)
			row.roundingDifference = row.individualRounded - native.rawReserved
			row.overreserved = native.rawReserved > native.max and 1 or 0
			row.accountingMet = row.contributionsMet == 1
				and equal(native.percentAmount,math.ceil(native.max * native.percent / 100))
				and equal(native.rawReserved,native.base + native.percentAmount)
				and equal(native.reserved,math.min(native.rawReserved,native.max))
				and equal(native.unreserved,native.max-native.rawReserved)
				and equal(native.reserved,output[pool.."Reserved"])
				and equal(native.unreserved,output[pool.."Unreserved"]) and 1 or 0
		end
		result[pool] = row
	end
	return result
end

-- Hypothetical stat sensitivity only: no item, passive or config is changed.
-- Accept a fixed resource scope and bounded integer efficiency delta.
function calcs.getAIReservationEfficiencyOutput(build, scope, delta)
	local names = {All="ReservationEfficiency",Life="LifeReservationEfficiency",Mana="ManaReservationEfficiency"}
	local name = names[scope]
	if not name or type(delta) ~= "number" or delta < -50 or delta > 100
		or delta % 1 ~= 0 or delta == 0 then return nil, 11 end
	local groups = aiDetachedSkillGroups(build)
	local override = {aiSkillGroups=groups,aiReservationEfficiency={[name]=delta}}
	local output,reason,phase,native = aiPassiveOutput(build,override,true)
	if not output then return nil,reason,phase,native end
	local accounting,why = calcs.getAIReservationAccounting(output,native.reservation)
	if not accounting then return nil,30+why end
	native.skillGroups = groups
	native.accounting = accounting
	return output,native,override
end

-- Prepare one ordinary gem in a detached view. No native calculation is
-- performed here, so multiple changes can be applied before a single pass.
-- IDs are canonical data.gems keys, not display names or gameId aliases.
local function aiPrepareGemChange(build, groups, groupIndex, gemIndex, expectedGemId, gemId, level, quality, characterLevel)
	local function integer(value, low, high)
		return type(value) == "number" and value >= low and value <= high and value % 1 == 0
	end
	local originalGroups = build.skillsTab.socketGroupList
	if not integer(groupIndex, 1, #originalGroups) then return nil, 11 end
	local group = originalGroups[groupIndex]
	if not group or group.source or not group.slot or not group.enabled or group.slotEnabled == false
		or not integer(gemIndex, 1, #group.gemList) then return nil, 11 end
	local original = group.gemList[gemIndex]
	if not original or not original.enabled or not original.gemData or original.triggered
		or type(expectedGemId) ~= "string" or original.gemId ~= expectedGemId then return nil, 12 end
	local gemData = type(gemId) == "string" and build.data.gems[gemId]
	local function ordinary(gem)
		return gem and gem.grantedEffect and not gem.grantedEffect.unsupported
			and not gem.vaalGem and not gem.secondaryGrantedEffect
			and gem.grantedEffectList and #gem.grantedEffectList == 1
	end
	if not ordinary(original.gemData) or not ordinary(gemData) then return nil, 11 end
	local effect = gemData.grantedEffect
	if (not not effect.support) ~= (not not original.gemData.grantedEffect.support) then return nil, 13 end
	-- Base level and quality are independent of item/support bonuses. Limit
	-- hypothetical base levels to natural maximum + one (ordinary corruption).
	if type(gemData.naturalMaxLevel) ~= "number"
		or not integer(level, 1, gemData.naturalMaxLevel + 1)
		or not effect.levels[level] or not integer(quality, 0, 23) then return nil, 14 end
	local reqLevel = effect.levels[level].levelRequirement
	if type(reqLevel) ~= "number" or reqLevel > (characterLevel or build.characterLevel)
		or type(gemData.reqStr) ~= "number" or type(gemData.reqDex) ~= "number"
		or type(gemData.reqInt) ~= "number" then return nil, 14 end

	local changed = groups[groupIndex].gemList[gemIndex]
	changed.gemId, changed.skillId, changed.nameSpec = gemId, gemData.grantedEffectId, gemData.name
	changed.gemData, changed.grantedEffect = gemData, nil
	changed.level, changed.quality = level, quality
	changed.naturalMaxLevel = gemData.naturalMaxLevel
	changed.reqLevel = reqLevel
	changed.reqStr = calcLib.getGemStatRequirement(reqLevel, effect.support, gemData.reqStr)
	changed.reqDex = calcLib.getGemStatRequirement(reqLevel, effect.support, gemData.reqDex)
	changed.reqInt = calcLib.getGemStatRequirement(reqLevel, effect.support, gemData.reqInt)
	changed.reqOverride, changed.errMsg, changed.new = nil, nil, nil
	if expectedGemId ~= gemId then
		-- Do not carry skill-part, stage, mine or minion choices from a
		-- different active skill. Existing group selection stays unchanged.
		for _, key in ipairs({"skillPart","skillPartCalcs","skillStageCount","skillStageCountCalcs",
			"skillMineCount","skillMineCountCalcs","skillMinion","skillMinionCalcs","skillMinionItemSet",
			"skillMinionItemSetCalcs","skillMinionSkill","skillMinionSkillCalcs"}) do changed[key] = nil end
		changed.count = 1
		changed.enableGlobal1, changed.enableGlobal2 = true, true
	end
	local offset = 0
	for i = 1, groupIndex - 1 do
		if groups[i].slot == group.slot then offset = offset + #groups[i].gemList end
	end
	local slot = build.itemsTab.slots[group.slot]
	local item = slot and build.itemsTab.items[slot.selItemId]
	local sockets = item and item.sockets
	local socket = sockets and sockets[offset + gemIndex]
	local colours = {"R","G","B"}
	changed.matchesSocket = sockets and (sockets.colourAlwaysMatches or
		(socket and socket.color == colours[effect.color])) or false

	return changed
end

-- One native calculation for the complete detached skill view.

-- Isolated native service composition; never called from live UI or mailbox.
-- Native gem preparation reads the original equipped item's sockets. The
-- same-slot case is safe only with an identical base and socket topology.
local function aiN2SameSocketLayout(original, replacement)
    if not original or not replacement or original.baseName~=replacement.baseName then return false end
    local a,b=original.sockets,replacement.sockets
    if type(a)~='table' or type(b)~='table' or #a==0 or #a~=#b
        or (not not a.colourAlwaysMatches)~=(not not b.colourAlwaysMatches) then return false end
    for i,x in ipairs(a) do
        local y=b[i]
        if type(x)~='table' or type(y)~='table' or x.color~=y.color or x.group~=y.group then return false end
    end
    return true
end
function calcs.getAIN2CombinedOutput(build, item, tree, gem, capture, replacementSlot, resourceMode)
    assert(AI_NATIVE_SERVICE_V1==true)
    if resourceMode and (resourceMode~=true or not replacementSlot) then return nil, 129 end
    if replacementSlot and (not item or not aiCombinationSlots[replacementSlot] or ((tree or gem) and resourceMode~=true)) then return nil, 129 end
    local groups=aiDetachedSkillGroups(build)
    local override={aiSkillGroups=groups,aiCharacterLevel=build.characterLevel}
    if resourceMode==true then override.aiResourceCompensation=true end
    local details
    if tree then
        local t,why=calcs.getAIPassiveChangeOverride(build,tree.adds,tree.removes,0,2)
        if not t then return nil,why end
        details=why;override.addNodes,override.removeNodes=t.addNodes,t.removeNodes
    end
    if item then
        local items,why=aiPrepareCombinationItems(build,{[replacementSlot or "Gloves"]=item})
        if not items then return nil,why end
        override.repItems=items
    end
    local changed
    if gem then
        local why
        changed,why=aiPrepareGemChange(build,groups,gem.groupIndex,gem.gemIndex,gem.expectedGemId,gem.gemId,gem.level,gem.quality,build.characterLevel)
        if not changed then return nil,why end
        -- Empower is in the replaced glove slot in scenario B. Native
        -- preparation's original-socket evidence remains applicable only
        -- if the proposed glove has the exact same socket layout and rules.
        if item and groups[gem.groupIndex].slot==(replacementSlot or 'Gloves') then
            local tab=build.itemsTab
            local slot=tab.slots[replacementSlot or 'Gloves']
            local original=slot and tab.items[slot.selItemId]
            if not aiN2SameSocketLayout(original,item) then return nil,120 end
        end
    end
    if capture then override.aiReferenceDependencyCapture=true end
    local output,reason,extra,native=aiPassiveOutput(build,override,nil,capture)
    if not output then return nil,reason,extra,native end
    local baselineExtra=build.calcsTab.mainEnv.modDB:Sum('BASE',nil,'ExtraPoints')
    if extra~=baselineExtra or extra~=(build.calcsTab.mainOutput.ExtraPoints or 0)
        or native.playerLevel~=build.characterLevel then return nil,121 end
    local main=build.calcsTab.mainEnv.player.mainSkill
    local mainIndex,mainGemIndex
    for i,originalGroup in ipairs(build.skillsTab.socketGroupList) do
        if main.socketGroup==originalGroup then
            mainIndex=i
            for j,originalGem in ipairs(originalGroup.gemList) do
                if originalGem==main.activeEffect.srcInstance then mainGemIndex=j;break end
            end
            break
        end
    end
    if not mainIndex or not mainGemIndex or not native.mainSkill
        or native.mainSkill.activeEffect.grantedEffect~=main.activeEffect.grantedEffect
        or native.mainSkill.socketGroup~=groups[mainIndex]
        or native.mainSkill.activeEffect.srcInstance~=groups[mainIndex].gemList[mainGemIndex] then return nil,122 end
    native.skillGroups=groups;native.changedGems=changed and {changed} or {};native.extraPoints=extra
    return output,native,override,details
end

local function aiGemOutput(build, groups, changedGems, captureReservation, efficiency, characterLevel, preparedOverride)
	local originalGroups = build.skillsTab.socketGroupList
	local main = build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.mainSkill
	if not main or not main.activeEffect or not main.socketGroup then return nil, 15 end
	local mainIndex, mainGemIndex
	for i, originalGroup in ipairs(originalGroups) do
		if main.socketGroup == originalGroup then
			mainIndex = i
			for j, gem in ipairs(originalGroup.gemList) do
				if gem == main.activeEffect.srcInstance then mainGemIndex = j; break end
			end
			break
		end
	end
	if not mainIndex or not mainGemIndex then return nil, 15 end
	local expectedMain = main.activeEffect.grantedEffect
	local candidateMain = groups[mainIndex].gemList[mainGemIndex]
	for _, changed in ipairs(changedGems) do
		if changed == candidateMain then expectedMain = changed.gemData.grantedEffect; break end
	end
	local override = preparedOverride or { aiSkillGroups = groups, aiReservationEfficiency = efficiency, aiCharacterLevel = characterLevel }
	local output, reason, phase, native = aiPassiveOutput(build, override, captureReservation)
	if not output then return nil, reason, phase, native end
	if not native.mainSkill or native.mainSkill.socketGroup ~= groups[mainIndex]
		or native.mainSkill.activeEffect.srcInstance ~= groups[mainIndex].gemList[mainGemIndex]
		or native.mainSkill.activeEffect.grantedEffect ~= expectedMain then return nil, 15 end
	if characterLevel ~= nil then
		if native.playerLevel ~= characterLevel then return nil, 15 end
		native.extraPoints = phase -- aiPassiveOutput returns native ExtraPoints on success
	end
	native.skillGroups, native.changedGems = groups, changedGems
	-- Native effect lists and outputs are evidence, not a compatibility verdict.
	-- Socket, requirement, resource and recommendation policy follow separately.
	return output, native, override
end

-- Retain the validated single-gem API and its diagnostics.
function calcs.getAIGemChangeOutput(build, groupIndex, gemIndex, expectedGemId, gemId, level, quality)
	local groups = aiDetachedSkillGroups(build)
	local changed, reason = aiPrepareGemChange(build, groups, groupIndex, gemIndex, expectedGemId, gemId, level, quality)
	if not changed then return nil, reason end
	local output, native, override, errorLine = aiGemOutput(build, groups, {changed}, nil, nil, AI_NATIVE_SERVICE_V1 and build.characterLevel or nil)
	if not output then return nil, native, override, errorLine end
	native.changedGem = changed
	return output, native, override
end

-- Future-level progression of a single existing ordinary gem. No replacement,
-- downgrade, new corruption, price, XP timing or acquisition assumptions.
-- This detached plan is validated again by the same native preparation path.
function calcs.getAIProgressionGemPlan(build, characterLevel, groupIndex, gemIndex, expectedGemId, level, quality)
	local function integer(value, low, high)
		return type(value) == "number" and value >= low and value <= high and value % 1 == 0
	end
	local current = build.characterLevel
	if not integer(current,1,100) or not integer(characterLevel,current,100) then return nil,10 end
	local originalGroups = build.skillsTab.socketGroupList
	if not integer(groupIndex,1,#originalGroups) then return nil,11 end
	local group = originalGroups[groupIndex]
	if not group or not integer(gemIndex,1,#group.gemList) then return nil,11 end
	local old = group.gemList[gemIndex]
	if not old or type(expectedGemId) ~= "string" or old.gemId ~= expectedGemId then return nil,12 end
	local data = old.gemData
	local maximum = data and data.naturalMaxLevel
	if not integer(maximum,1,100) or not integer(old.level,1,maximum)
		or not integer(old.quality,0,20) or not integer(level,old.level,maximum)
		or not integer(quality,old.quality,20) then return nil,14 end
	if level == old.level and quality == old.quality then return nil,17 end
	local groups = aiDetachedSkillGroups(build)
	local changed,reason = aiPrepareGemChange(build,groups,groupIndex,gemIndex,
		expectedGemId,expectedGemId,level,quality,characterLevel)
	if not changed then return nil,reason end
	return {groups=groups,changed=changed,characterLevel=characterLevel,
		oldLevel=old.level,oldQuality=old.quality,naturalMaxLevel=maximum}
end

function calcs.getAIProgressionGemOutput(build, characterLevel, groupIndex, gemIndex, expectedGemId, level, quality)
	local plan,reason = calcs.getAIProgressionGemPlan(build,characterLevel,groupIndex,gemIndex,expectedGemId,level,quality)
	if not plan then return nil,reason end
	local output,native,override,errorLine = aiGemOutput(build,plan.groups,{plan.changed},nil,nil,characterLevel)
	if not output then return nil,native,override,errorLine end
	native.changedGem = plan.changed
	native.progressionGem = {oldLevel=plan.oldLevel,oldQuality=plan.oldQuality,
		naturalMaxLevel=plan.naturalMaxLevel}
	return output,native,override
end

-- Shared preparation for single and simultaneous ordinary reservation auras.
local function aiPrepareAuraChange(build, groups, groupIndex, gemIndex, expectedGemId, gemId, level, quality)
	local changed, reason = aiPrepareGemChange(build, groups, groupIndex, gemIndex, expectedGemId, gemId, level, quality)
	if not changed then return nil, reason end
	local original = build.skillsTab.socketGroupList[groupIndex].gemList[gemIndex]
	local function ordinaryAura(effect)
		local types = effect and effect.skillTypes
		return effect and not effect.support and types and types[SkillType.Aura]
			and types[SkillType.HasReservation] and not types[SkillType.ReservationBecomesCost]
	end
	if not ordinaryAura(original.gemData.grantedEffect) or not ordinaryAura(changed.gemData.grantedEffect) then
		return nil, 17
	end
	local main = build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.mainSkill
	if main and main.activeEffect.srcInstance == original then return nil, 17 end
	if original.gemId == gemId and original.level == level and original.quality == quality then return nil, 18 end
	return changed
end

local function aiAuraOutput(build, groups, changedGems, efficiency)
	local output, native, override, errorLine = aiGemOutput(build, groups, changedGems, true, efficiency)
	if not output then return nil, native, override, errorLine end
	local capture = native.reservation
	local accounting, why = calcs.getAIReservationAccounting(output, capture)
	if not accounting then return nil, 30+why end
	local matched, wanted = {}, {}
	for i,gem in ipairs(changedGems) do wanted[gem] = i end
	for _,row in ipairs(capture.skills) do
		local skill = row.skill
		local index = wanted[skill.activeEffect.srcInstance]
		if index then
			if matched[index] or row.status ~= 1 or skill.skillFlags.disable
				or skill.activeEffect.grantedEffect ~= changedGems[index].gemData.grantedEffect then return nil, 19 end
			matched[index] = row
		end
	end
	for i in ipairs(changedGems) do if not matched[i] then return nil, 19 end end
	native.changedReservations, native.accounting = matched, accounting
	if #changedGems == 1 then native.changedGem, native.changedReservation = changedGems[1], matched[1] end
	return output, native, override
end

-- Preserve the validated single-aura API and diagnostics.
function calcs.getAIAuraChangeOutput(build, groupIndex, gemIndex, expectedGemId, gemId, level, quality)
	local groups = aiDetachedSkillGroups(build)
	local changed, reason = aiPrepareAuraChange(build, groups, groupIndex, gemIndex, expectedGemId, gemId, level, quality)
	if not changed then return nil, reason end
	return aiAuraOutput(build, groups, {changed})
end

-- Construct the final detached view before any native calculation.
-- Two to four distinct socketed auras (one with efficiency); combine with one bounded
-- hypothetical efficiency modifier. No arbitrary modifier strings or edits.
function calcs.getAIAuraCombinationOutput(build, changes, scope, delta)
	local function integer(v, lo, hi)
		return type(v) == "number" and v >= lo and v <= hi and v % 1 == 0
	end
	if type(changes) ~= "table" or #changes < 1 or #changes > 4
		or (#changes == 1 and scope == nil and delta == nil) then return nil, 11 end
	local count = 0
	for key in pairs(changes) do
		if not integer(key,1,#changes) then return nil, 11 end
		count = count + 1
	end
	if count ~= #changes then return nil, 11 end
	local efficiency
	if scope ~= nil or delta ~= nil then
		local names = {All="ReservationEfficiency",Life="LifeReservationEfficiency",Mana="ManaReservationEfficiency"}
		if type(scope) ~= "string" or not names[scope] or not integer(delta,-50,100) or delta == 0 then return nil, 11 end
		efficiency = {[names[scope]]=delta}
	end
	local groups = aiDetachedSkillGroups(build)
	local changedGems, changedSet, seen = {},{},{}
	local allowed = {groupIndex=true,gemIndex=true,expectedGemId=true,gemId=true,level=true,quality=true}
	for _,change in ipairs(changes) do
		if type(change) ~= "table" then return nil, 11 end
		for key in pairs(change) do if not allowed[key] then return nil, 11 end end
		local i,j = change.groupIndex,change.gemIndex
		if not integer(i,1,#groups) or not integer(j,1,#groups[i].gemList) then return nil, 11 end
		local key = i..":"..j
		if seen[key] then return nil, 11 end
		seen[key] = true
		local changed,reason = aiPrepareAuraChange(build,groups,i,j,change.expectedGemId,change.gemId,change.level,change.quality)
		if not changed then return nil, reason end
		changedGems[#changedGems+1] = changed
		changedSet[changed] = true
	end
	-- Reject duplicate enabled final effects involving an edited aura, even
	-- across socket groups; do not reject an unrelated existing duplicate.
	local effects = {}
	for _,group in ipairs(groups) do
		if group.enabled and group.slotEnabled ~= false then
			for _,gem in ipairs(group.gemList) do
				local effect = gem.gemData and gem.gemData.grantedEffect
				if gem.enabled and effect and not effect.support then
					local previous = effects[effect.id]
					if previous and (changedSet[gem] or changedSet[previous]) then return nil, 16 end
					effects[effect.id] = gem
				end
			end
		end
	end
	return aiAuraOutput(build,groups,changedGems,efficiency)
end

-- Bounded simultaneous support changes in one existing linked group.
-- Explicit two or three distinct socketed support targets; no auto-enumeration.
-- The final group is constructed before calculating, including support swaps.
function calcs.getAIGemCombinationOutput(build, groupIndex, changes)
	local function integer(value, low, high)
		return type(value) == "number" and value >= low and value <= high and value % 1 == 0
	end
	local originalGroups = build.skillsTab.socketGroupList
	if not integer(groupIndex, 1, #originalGroups) or type(changes) ~= "table"
		or #changes < 2 or #changes > 3 then return nil, 11 end
	local count = 0
	for key in pairs(changes) do
		if not integer(key, 1, #changes) then return nil, 11 end
		count = count + 1
	end
	if count ~= #changes then return nil, 11 end
	local group = originalGroups[groupIndex]
	if not group or group.source or not group.enabled or not group.slot or group.slotEnabled == false then return nil, 11 end
	local groups = aiDetachedSkillGroups(build)
	local changedGems, seen, changedSet = {}, {}, {}
	for _, change in ipairs(changes) do
		if type(change) ~= "table" then return nil, 11 end
		for key in pairs(change) do
			if key ~= "gemIndex" and key ~= "expectedGemId" and key ~= "gemId" and key ~= "level" and key ~= "quality" then return nil, 11 end
		end
		local index = change.gemIndex
		if not integer(index, 1, #group.gemList) or seen[index] then return nil, 11 end
		seen[index] = true
		local original = group.gemList[index]
		if not original.gemData or not original.gemData.grantedEffect or not original.gemData.grantedEffect.support then return nil, 13 end
		local changed, reason = aiPrepareGemChange(build, groups, groupIndex, index,
			change.expectedGemId, change.gemId, change.level, change.quality)
		if not changed then return nil, reason end
		changedGems[#changedGems + 1] = changed
		changedSet[changed] = true
	end
	-- Reject duplicate final support effects involving a changed target.
	-- Native supersession and other support interactions are audited separately.
	local finalEffects = {}
	for _, gem in ipairs(groups[groupIndex].gemList) do
		local effect = gem.gemData and gem.gemData.grantedEffect
		if gem.enabled and effect and effect.support then
			local previous = finalEffects[effect.id]
			if previous and (changedSet[gem] or changedSet[previous]) then return nil, 16 end
			finalEffects[effect.id] = gem
		end
	end
	return aiGemOutput(build, groups, changedGems)
end

-- Evaluate one ordinary passive. Point availability is checked separately.
function calcs.getAIPassiveNodeOutput(build, nodeId, action)
	local node, reason = aiPassiveNode(build, nodeId)
	if not node then return nil, reason end
	local override
	if action == "add" then
		if node.alloc or not node.path or node.pathDist ~= 1 then return nil, 3 end
		local adjacent = false
		for _, other in ipairs(node.linked) do
			if other.alloc and not other.ascendancyName and other.connectedToStart then adjacent = true end
		end
		if not adjacent then return nil, 3 end
		for _, other in ipairs(node.path) do
			if other ~= node and not other.alloc then return nil, 3 end
		end
		override = { addNodes = { [node] = true } }
	elseif action == "remove" then
		if not node.alloc or not node.depends or #node.depends ~= 1 or node.depends[1] ~= node then
			return nil, 3
		end
		override = { removeNodes = { [node] = true } }
	else
		return nil, 4
	end
	return aiPassiveOutput(build, override)
end

-- Resolve the native shortest allocation path. Only ordinary main-tree
-- additions are supported here; the path is hypothetical, not a point budget.
function calcs.getAIPassivePathOverride(build, nodeId)
	local target, reason = aiPassiveNode(build, nodeId)
	if not target then return nil, reason end
	if target.alloc or type(target.path) ~= "table" or type(target.pathDist) ~= "number"
		or target.pathDist < 1 or target.pathDist > 6 then return nil, 3 end
	local additions, count = {}, 0
	for _, node in ipairs(target.path) do
		if not node.alloc then
			if aiPassiveNode(build, node.id) ~= node or additions[node] then return nil, 1 end
			additions[node], count = true, count + 1
			if count > 6 then return nil, 3 end
		end
	end
	if not additions[target] or count ~= target.pathDist then return nil, 3 end
	-- Verify every proposed node can reach a connected allocated main-tree
	-- node through the proposed set, without relying on unallocated shortcuts.
	local reached, queue = {}, {}
	for node in pairs(additions) do
		for _, other in ipairs(node.linked) do
			if other.alloc and other.connectedToStart and not other.ascendancyName
				and other.type ~= "Mastery" and other.type ~= "AscendClassStart" then
				reached[node] = true
				queue[#queue + 1] = node
				break
			end
		end
	end
	local index = 1
	while index <= #queue do
		for _, other in ipairs(queue[index].linked) do
			if additions[other] and not reached[other] then
				reached[other] = true
				queue[#queue + 1] = other
			end
		end
		index = index + 1
	end
	if #queue ~= count then return nil, 3 end
	return { addNodes = additions }, count
end

function calcs.getAIPassivePathOutput(build, nodeId)
	local override, count = calcs.getAIPassivePathOverride(build, nodeId)
	if not override then return nil, count end
	local output, reason = aiPassiveOutput(build, override)
	if not output then return nil, reason end
	return output, count
end

-- Validate a bounded ordinary-tree change before native evaluation.
-- confirmedFree is a caller-confirmed unspent point allowance (zero if
-- unknown); refundBudget is an explicit allowance, not a currency balance.
-- Refunds are performed conceptually first, so reroutes requiring temporary
-- extra points are conservatively rejected.
local function aiPassiveChangeOverride(build, addIds, removeIds, confirmedFree, refundBudget, futureLevel)
	local spec = build.spec
	local function integer(v, max)
		return type(v) == "number" and v >= 0 and v <= max and v % 1 == 0
	end
	if not spec or type(addIds) ~= "table" or type(removeIds) ~= "table"
		or not integer(confirmedFree, 6) or not integer(refundBudget, 6) then return nil, 10 end
	local additions, removals, addCount, removeCount = {}, {}, 0, 0
	local function collect(ids, set, allocated)
		local count = 0
		for k, id in pairs(ids) do
			if not integer(k, 6) or k == 0 or not integer(id, 2147483647) then return nil end
			local node = aiPassiveNode(build, id)
			if not node or set[node] or (not not node.alloc) ~= allocated
				or (spec.allocNodes[id] ~= nil) ~= allocated then return nil end
			set[node], count = true, count + 1
		end
		for k = 1, count do if ids[k] == nil then return nil end end
		return count
	end
	addCount, removeCount = collect(addIds, additions, false), collect(removeIds, removals, true)
	if not addCount or not removeCount or addCount + removeCount < 1
		or addCount + removeCount > 6 then return nil, 11 end
	local ceiling = build:GetAIPassivePointCeiling()
	local used = spec:CountAllocNodes()
	if not integer(ceiling, 300) or not integer(used, 300) or used > ceiling then return nil, 12 end
	if futureLevel ~= nil then
		-- Future points are earned by levelling only. Do not credit possible
		-- unclaimed quest rewards or refunds to this progression allowance.
		if not integer(futureLevel,100) or not integer(build.characterLevel,100)
			or build.characterLevel < 1 or futureLevel < build.characterLevel
			or confirmedFree ~= math.min(6,futureLevel-build.characterLevel)
			or refundBudget ~= 0 or removeCount ~= 0 then return nil,10 end
		ceiling = ceiling + futureLevel - build.characterLevel
		if not integer(ceiling,300) then return nil,12 end
	end
	if confirmedFree > ceiling - used or removeCount > refundBudget
		or addCount > confirmedFree + removeCount or used - removeCount + addCount > ceiling then return nil, 13 end
	for node in pairs(removals) do
		if type(node.depends) ~= "table" or not node.connectedToStart then return nil, 14 end
		for _, dep in ipairs(node.depends) do
			if dep.alloc and not removals[dep] then return nil, 14 end
		end
	end
	local root = spec.curClass and spec.nodes[spec.curClass.startNodeId]
	if not root or root.type ~= "ClassStart" or not root.alloc then return nil, 14 end
	-- Traverse only canonical main-tree links, never mastery transit,
	-- other class starts, or ascendancy shortcuts. Unsupported existing
	-- disconnected allocations cause a conservative rejection.
	local function connected(includeAdditions)
		local reached, queue = { [root] = true }, { root }
		local function selected(node)
			return not removals[node] and (spec.allocNodes[node.id] == node or (includeAdditions and additions[node]))
		end
		local index = 1
		while index <= #queue do
			local node = queue[index]
			index = index + 1
			if node.type ~= "Mastery" then
				for _, other in ipairs(node.linked) do
					if not reached[other] and not other.ascendancyName and not other.isProxy
						and other.type ~= "ClassStart" and other.type ~= "AscendClassStart"
						and spec.nodes[other.id] == other and selected(other) then
						reached[other] = true
						queue[#queue + 1] = other
					end
				end
			end
		end
		for _, node in pairs(spec.allocNodes) do
			if not node.ascendancyName and node.type ~= "ClassStart" and node.type ~= "AscendClassStart"
				and not removals[node] and not reached[node] then return false end
		end
		if includeAdditions then
			for node in pairs(additions) do if not reached[node] then return false end end
		end
		return true
	end
	if not connected(false) or not connected(true) then return nil, 14 end
	return { addNodes = additions, removeNodes = removals }, {
		pointsUsed = used, pointCeiling = ceiling, confirmedFree = confirmedFree,
		pointsAdded = addCount, refundsRequired = removeCount,
		pointsAfter = used - removeCount + addCount,
	}
end

function calcs.getAIPassiveChangeOverride(build, addIds, removeIds, confirmedFree, refundBudget)
	return aiPassiveChangeOverride(build,addIds,removeIds,confirmedFree,refundBudget)
end

-- Shared native calculation and extra-point invariant for ordinary and
-- future-level passive overrides. Preserve the legacy public interface.
local function aiPassiveChangeOutput(build, override, details)
	local output, reason, extraOrPhase, nativeOrErrorLine = aiPassiveOutput(build, override)
	if not output then return nil, reason, extraOrPhase, nativeOrErrorLine end
	-- CALCULATOR output can omit ExtraPoints. Compare native modifiers
	-- instead, while cross-checking the MAIN output used for the ceiling.
	local baselineExtra = build.calcsTab.mainOutput.ExtraPoints or 0
	local baselineNativeExtra = build.calcsTab.mainEnv.modDB:Sum("BASE", nil, "ExtraPoints")
	local candidateNativeExtra = extraOrPhase
	local function validExtra(v)
		return type(v) == "number" and v >= 0 and v <= 100 and v % 1 == 0
	end
	if not validExtra(baselineNativeExtra) or not validExtra(candidateNativeExtra)
		or baselineNativeExtra ~= baselineExtra
		or candidateNativeExtra ~= baselineNativeExtra
		or (output.ExtraPoints ~= nil and output.ExtraPoints ~= candidateNativeExtra) then
		return nil, 15, {
			candidateExtra = output.ExtraPoints, candidateNativeExtra = candidateNativeExtra,
			baselineExtra = baselineExtra, baselineNativeExtra = baselineNativeExtra,
		}
	end
	details.baselineNativeExtra = baselineNativeExtra
	details.candidateNativeExtra = candidateNativeExtra
	details.native = nativeOrErrorLine
	return output, details, override
end

-- Isolate the current-level reference probe just as future-level evaluation
-- isolates groups and passive-granted skill metadata. No saved objects are edited.
function calcs.getAIPassiveReferenceOverride(build)
	return {aiSkillGroups=aiDetachedSkillGroups(build),aiCharacterLevel=build.characterLevel}
end

function calcs.getAIPassiveChangeOutput(build, addIds, removeIds, confirmedFree, refundBudget)
	local override, details = calcs.getAIPassiveChangeOverride(build,addIds,removeIds,confirmedFree,refundBudget)
	if not override then return nil,details end
	local isolated=calcs.getAIPassiveReferenceOverride(build)
	override.aiSkillGroups,override.aiCharacterLevel=isolated.aiSkillGroups,isolated.aiCharacterLevel
	local output,result,usedOverride=aiPassiveChangeOutput(build,override,details)
	if not output then return nil,result end
	if result.native.playerLevel~=build.characterLevel then return nil,12 end
	result.native.skillGroups=override.aiSkillGroups
	return output,result,usedOverride
end

-- A bounded future-only allocation scenario; no current unspent points,
-- refunds, quest assumptions or actual tree modifications.
function calcs.getAIProgressionPassiveOverride(build, level, addIds)
	local current = build.characterLevel
	if type(current) ~= "number" or current < 1 or current > 100 or current % 1 ~= 0
		or type(level) ~= "number" or level < current or level > 100 or level % 1 ~= 0 then return nil,10 end
	local allowance = math.min(6,level-current)
	local override,details = aiPassiveChangeOverride(build,addIds,{},allowance,0,level)
	if not override then return nil,details end
	override.aiCharacterLevel = level
	override.aiSkillGroups = aiDetachedSkillGroups(build)
	details.targetLevel,details.newLevelPoints = level,level-current
	details.levelPointsRemaining = level-current-details.pointsAdded
	return override,details
end

-- Native shortest-path proposal, with canonical IDs ordered for deterministic
-- reporting. The shared connectivity/point validator is still authoritative.
function calcs.getAIProgressionPassivePath(build,level,nodeId)
	local path,count = calcs.getAIPassivePathOverride(build,nodeId)
	if not path then return nil,count end
	local ids = {}
	for node in pairs(path.addNodes) do ids[#ids+1] = node.id end
	table.sort(ids)
	local override,details = calcs.getAIProgressionPassiveOverride(build,level,ids)
	if not override then return nil,details end
	return ids,details
end

function calcs.getAIProgressionPassiveOutput(build,level,addIds)
	local override,details = calcs.getAIProgressionPassiveOverride(build,level,addIds)
	if not override then return nil,details end
	local output,result,usedOverride = aiPassiveChangeOutput(build,override,details)
	if not output then return nil,result end
	if result.native.playerLevel ~= level then return nil,12 end
	result.native.skillGroups = override.aiSkillGroups
	result.native.extraPoints = result.candidateNativeExtra
	return output,result,usedOverride
end

-- Bounded joint progression: ordinary connected passive additions, one
-- existing natural gem upgrade, and up to three ordinary equipment slots.
-- A single detached override is used for native main, Full DPS and probes.
-- Gem/socket rearrangements and granted-skill transitions are out of scope.
function calcs.getAIProgressionCombinedOutput(build,level,addIds,gem,replacements)
	local current = build.characterLevel
	if type(current) ~= "number" or current < 1 or current > 100 or current % 1 ~= 0
		or type(level) ~= "number" or level < current or level > 100 or level % 1 ~= 0
		or type(addIds) ~= "table" or type(replacements) ~= "table" then return nil,10 end
	local hasNodes,hasItems = next(addIds) ~= nil,next(replacements) ~= nil
	if not hasNodes and not hasItems and gem == nil then return nil,11 end
	local override,points
	if hasNodes then
		override,points = calcs.getAIProgressionPassiveOverride(build,level,addIds)
		if not override then return nil,points end
	else
		override = {aiCharacterLevel=level,aiSkillGroups=aiDetachedSkillGroups(build)}
	end
	local changed = {}
	if gem ~= nil then
		if type(gem) ~= "table" then return nil,11 end
		local plan,reason = calcs.getAIProgressionGemPlan(build,level,gem.groupIndex,gem.gemIndex,
			gem.expectedGemId,gem.level,gem.quality)
		if not plan then return nil,reason end
		override.aiSkillGroups,changed = plan.groups,{plan.changed}
	end
	local count = 0
	if hasItems then
		local items,reason = aiPrepareCombinationItems(build,replacements)
		if not items then return nil,30+reason end
		-- No replacement of a configured socket group in this mixed API.
		-- This avoids certifying stale socket-match or item-granted metadata.
		for _,group in ipairs(build.skillsTab.socketGroupList) do
			local slot = type(group.slot) == "string" and group.slot:gsub(" Swap$","")
			if slot and replacements[slot] then return nil,38 end
		end
		for _ in pairs(replacements) do count = count+1 end
		override.repItems = items
	end
	local output,native,usedOverride = aiGemOutput(build,override.aiSkillGroups,changed,nil,nil,level,override)
	if not output then return nil,native end
	-- Same extra-point invariant as ordinary passive progression: no
	-- equipment-granted budget can fund an assumed future allocation.
	local baseExtra = build.calcsTab.mainEnv.modDB:Sum("BASE",nil,"ExtraPoints")
	if type(baseExtra) ~= "number" or baseExtra < 0 or baseExtra > 100 or baseExtra % 1 ~= 0
		or baseExtra ~= (build.calcsTab.mainOutput.ExtraPoints or 0)
		or native.extraPoints ~= baseExtra
		or (output.ExtraPoints ~= nil and output.ExtraPoints ~= baseExtra) then return nil,15 end
	native.points,native.itemCount,native.gemCount = points,count,#changed
	native.override,native.repItems = usedOverride,usedOverride.repItems
	return output,native,usedOverride
end

function calcs.getAIResourceProbe(build, override, expectedMain, gemEvidence, mechanicEvidence)
	local mechanics=require("Modules.AIResourceMechanics")
	if mechanicEvidence then mechanicEvidence.rows={}; mechanicEvidence.complete=0; mechanicEvidence.identities={} end
	local priorCache = GlobalCache.cachedData["CALCULATOR"]
	local ok, result = pcall(function()
		GlobalCache.cachedData["CALCULATOR"] = { }
		local env = calcs.initEnv(build, "CALCULATOR", override or { })
		local skills = env.player.activeSkillList
		local totals = {
			AIResourceSkillCount = #skills, AIResourceCalculatedCount = 0,
			AIResourceManaComplete = 0, AIResourceLifeComplete = 0,
		}
		if #skills == 0 or #skills > 24 then return totals end
		if gemEvidence then
			totals.AIGemResourceActivationMet = -1
			totals.AIGemResourceUnsupportedCosts = 0
			totals.AIGemResourceUnaffordableSkills = 0
		end
		local activationStatus = 1
		local manaComplete, lifeComplete, ordinaryMana = true, true, true
		local manaCost, manaRate, lifeCost, lifeRate = 0, 0, 0, 0
		local mainRate
		local function valid(v)
			return type(v) == "number" and v == v and v >= 0 and v < 1e12
		end
		for _, skill in ipairs(skills) do
			local uuid = cacheSkillUUID(skill, env)
			-- Do not trust another item's cached skill output.
			GlobalCache.cachedData["CALCULATOR"] = { }
			local probe = calcs.initEnv(build, "CALCULATOR", override or { })
			local selected
			for _, target in ipairs(probe.player.activeSkillList) do
				if cacheSkillUUID(target, probe) == uuid then
					if selected then return totals end
					selected = target
				end
			end
			if not selected then return totals end
			probe.player.mainSkill = selected
			probe.triggerSourceCache = { }
			if calcs.perform(probe, true) == false then return totals end
			local out = probe.player.output
			if type(out) ~= "table" then return totals end
			totals.AIResourceCalculatedCount = totals.AIResourceCalculatedCount + 1
			if gemEvidence then
				local status,reason,unsupported=mechanics.skillActivation(out,selected.skillFlags.disable)
				if unsupported then
					totals.AIGemResourceUnsupportedCosts = totals.AIGemResourceUnsupportedCosts + 1
				end
				if mechanicEvidence then
					local name=selected.activeEffect.grantedEffect.name
					if type(name)~="string" or #name<1 or #name>160 or name:find("[%c]") then return totals end
					local row={skill=name,main=skill==env.player.mainSkill and 1 or 0,
						activation=status,manaReason=reason,unsupported=unsupported and 1 or 0,
						manaException=out.AIManaActivationException or -1,sourceSlot=out.AIManaExceptionSlot or 0,
						triggered=selected.skillData.triggered and 1 or 0}
					for _,key in ipairs({"ManaCost","ManaCostPayablePool","ManaPerSecondCost","LifeCost","LifeUnreserved","LifePerSecondCost"}) do
						if valid(out[key]) then row[key]=out[key] end
					end
					-- Add evidence only for the new isolated composition operation.
					-- Existing baseline receipt shape and activation policy remain intact.
					if override and override.aiResourceCompensation==true then
						for _,key in ipairs({"EnergyShield","ESCost","ESPerSecondCost","ManaPercentCost","ManaPercentPerSecondCost","LifePercentCost","LifePercentPerSecondCost","RageCost","RagePerSecondCost","SoulCost"}) do
							if valid(out[key]) then row[key]=out[key] end
						end
					end
					t_insert(mechanicEvidence.rows,row)
					-- Process-local native identity; the reference worker removes it before encoding.
					local effect=selected.activeEffect
					mechanicEvidence.identities[#mechanicEvidence.rows]={key=uuid,id=effect.grantedEffect.id,
						part=effect.srcInstance and effect.srcInstance.skillPart or 1,main=row.main}
				end
				if status == 0 then
					totals.AIGemResourceUnaffordableSkills = totals.AIGemResourceUnaffordableSkills + 1
					activationStatus = 0
				elseif status ~= 1 and activationStatus ~= 0 then activationStatus = -1 end
			end
			if valid(out.ManaCost) and valid(out.ManaPerSecondCost) then
				manaCost, manaRate = manaCost + out.ManaCost, manaRate + out.ManaPerSecondCost
			else manaComplete = false end
			if not valid(out.ManaPercentCost) or out.ManaPercentCost ~= 0
				or not valid(out.ManaPercentPerSecondCost) or out.ManaPercentPerSecondCost ~= 0
				or not valid(out.ManaCostPayablePool) or out.ManaCostPayablePool ~= expectedMain.ManaUnreserved then
				ordinaryMana = false
			end
			if valid(out.LifeCost) and valid(out.LifePerSecondCost)
				and out.LifePercentCost == 0 and out.LifePercentPerSecondCost == 0 then
				lifeCost, lifeRate = lifeCost + out.LifeCost, lifeRate + out.LifePerSecondCost
			else lifeComplete = false end
			if skill == env.player.mainSkill then mainRate = out.ManaPerSecondCost end
		end
		if gemEvidence then totals.AIGemResourceActivationMet = activationStatus end
		if mechanicEvidence and gemEvidence and #mechanicEvidence.rows==#skills then
			mechanicEvidence.complete=1
		end
		-- Keep nominal all-use/all-rate stress unchanged. Exception-enabled
		-- attacks may still spend available mana; removing their costs from
		-- this conservative scenario would falsely prove spell availability.
		if lifeComplete then
			totals.AIResourceLifeComplete = 1
			totals.AILifeOneUseEach, totals.AILifeSumNativeRates = lifeCost, lifeRate
		end
		if manaComplete and ordinaryMana and valid(expectedMain.ManaUnreserved)
			and expectedMain.ManaCostPayablePool == expectedMain.ManaUnreserved
			and valid(mainRate) and valid(expectedMain.ManaPerSecondCost)
			and math.abs(mainRate - expectedMain.ManaPerSecondCost) <= 1e-6 * math.max(1, mainRate) then
			totals.AIResourceManaComplete = 1
			totals.AIManaOneUseEach, totals.AIManaSumNativeRates = manaCost, manaRate
			totals.AIManaFullPoolBurstMargin = expectedMain.ManaUnreserved - manaCost
			local regen = expectedMain.NetManaRegen or expectedMain.ManaRegenRecovery
			if type(regen) == "number" and regen == regen and math.abs(regen) < 1e12 then
				totals.AIManaAllRatesRegenOnlyMargin = regen - manaRate
				if valid(expectedMain.ManaLeechGainRate) then
					totals.AIManaAllRatesCombatMargin = regen + expectedMain.ManaLeechGainRate - manaRate
				end
			end
		end
		return totals
	end)
	GlobalCache.cachedData["CALCULATOR"] = priorCache
	if ok then return result end
	return { AIResourceManaComplete = 0, AIResourceLifeComplete = 0 }
end

-- Build output for display in the side bar or calcs tab
function calcs.buildOutput(build, mode)
	-- Build output for selected main skill
	local env, cachedPlayerDB, cachedEnemyDB, cachedMinionDB = calcs.initEnv(build, mode)
	calcs.perform(env)

	local output = env.player.output

	-- Build output across all skills added to FullDPS skills
	local fullDPS = calcs.calcFullDPS(build, "CALCULATOR", {}, { cachedPlayerDB = cachedPlayerDB, cachedEnemyDB = cachedEnemyDB, cachedMinionDB = cachedMinionDB, env = nil })

	-- Add Full DPS data to main `env`
	env.player.output.SkillDPS = fullDPS.skills
	env.player.output.FullDPS = fullDPS.combinedDPS
	env.player.output.FullDotDPS = fullDPS.TotalDotDPS

	if mode == "MAIN" then
		-- Snapshot the same native per-skill outputs used by PoB affordability checks.
		-- No extra calculation passes or changes to selected skills are needed.
		env.aiSkillResources = { }
		for _, skill in ipairs(env.player.activeSkillList) do
			local uuid = cacheSkillUUID(skill, env)
			if not GlobalCache.cachedData[mode][uuid] then
				calcs.buildActiveSkill(env, mode, skill, uuid)
			end
			local cached = GlobalCache.cachedData[mode][uuid]
			local row = {
				name = skill.activeEffect.grantedEffect.name,
				main = skill == env.player.mainSkill and 1 or 0,
				calculated = 0,
				stats = { },
			}
			if #env.aiSkillResources < 100 then
				t_insert(env.aiSkillResources, row)
			end
			if cached and cached.Env and cached.Env.player and cached.Env.player.output then
				local skillOutput = cached.Env.player.output
				local cachedSkill = cached.Env.player.mainSkill
				row.calculated = 1
				if cachedSkill and cachedSkill.skillData then
					row.triggered = cachedSkill.skillData.triggered and 1 or 0
				end
				if skill.skillTypes then
					row.movement = skill.skillTypes[SkillType.Movement] and 1 or 0
				end
				for _, stat in ipairs({
					"ManaCost", "ManaPerSecondCost", "ManaPercentCost", "ManaPercentPerSecondCost",
					"LifeCost", "LifePerSecondCost", "LifePercentCost", "LifePercentPerSecondCost",
					"ESCost", "ESPerSecondCost", "RageCost", "RagePerSecondCost", "SoulCost",
					"ManaCostPayablePool", "Speed", "Cooldown", "GemLevel",
				}) do
					local v = skillOutput[stat]
					if type(v) == "number" and v == v and math.abs(v) < math.huge then
						row.stats[stat] = v
					end
				end
			end
			if GlobalCache.cachedData[mode][uuid] then
				output.EnergyShieldProtectsMana = env.modDB:Flag(nil, "EnergyShieldProtectsMana")
				for pool, costResource in pairs({["LifeUnreserved"] = "LifeCost", ["ManaUnreserved"] = "ManaCost", ["Rage"] = "RageCost", ["EnergyShield"] = "ESCost"}) do
					local cachedCost = GlobalCache.cachedData[mode][uuid].Env.player.output[costResource]
					if cachedCost then
						local totalPool = (output.EnergyShieldProtectsMana and costResource == "ManaCost" and output["EnergyShield"] or 0) + (output[pool] or 0)
						if totalPool < cachedCost then
							local rawPool = pool:gsub("Unreserved$", "")
							local reservation = GlobalCache.cachedData[mode][uuid].Env.player.mainSkill and GlobalCache.cachedData[mode][uuid].Env.player.mainSkill.skillData[rawPool .. "ReservedPercent"]
							-- Skill has both cost and reservation check if there's available pool for raw cost before reservation
							if not reservation or (reservation and (totalPool + m_ceil((output[rawPool] or 0) * reservation / 100)) < cachedCost) then
								if env.player.mainSkill and env.player.mainSkill.activeEffect.grantedEffect.name == skill.activeEffect.grantedEffect.name then
									output[costResource.."Warning"] = true
								end
								output[costResource.."WarningList"] = output[costResource.."WarningList"] or {}
								t_insert(output[costResource.."WarningList"], skill.activeEffect.grantedEffect.name)
							end
						end
					end
				end
				for pool, costResource in pairs({["LifeUnreservedPercent"] = "LifePercentCost", ["ManaUnreservedPercent"] = "ManaPercentCost"}) do
					local cachedCost = GlobalCache.cachedData[mode][uuid].Env.player.output[costResource]
					if cachedCost then
						if (output[pool] or 0) < cachedCost then
							output[costResource.."PercentCostWarningList"] = output[costResource.."PercentCostWarningList"] or {}
							t_insert(output[costResource.."PercentCostWarningList"], skill.activeEffect.grantedEffect.name)
						end
					end
				end
			end
		end
	
		output.ExtraPoints = env.modDB:Sum("BASE", nil, "ExtraPoints")

		local specCfg = {
			source = "Tree"
		}
		output["Spec:LifeInc"] = env.modDB:Sum("INC", specCfg, "Life")
		output["Spec:ManaInc"] = env.modDB:Sum("INC", specCfg, "Mana")
		output["Spec:ArmourInc"] = env.modDB:Sum("INC", specCfg, "Armour", "ArmourAndEvasion")
		output["Spec:EvasionInc"] = env.modDB:Sum("INC", specCfg, "Evasion", "ArmourAndEvasion")
		output["Spec:EnergyShieldInc"] = env.modDB:Sum("INC", specCfg, "EnergyShield")

		env.skillsUsed = { }
		for _, activeSkill in ipairs(env.player.activeSkillList) do
			for _, skillEffect in ipairs(activeSkill.effectList) do
				env.skillsUsed[skillEffect.grantedEffect.name] = true
			end
			if activeSkill.minion then
				for	_, activeSkill in ipairs(activeSkill.minion.activeSkillList) do
					env.skillsUsed[activeSkill.activeEffect.grantedEffect.id] = true
				end
			end
		end

		env.conditionsUsed = { }
		env.enemyConditionsUsed = { }
		env.minionConditionsUsed = { }
		env.multipliersUsed = { }
		env.enemyMultipliersUsed = { }
		env.perStatsUsed = { }
		env.enemyPerStatsUsed = { }
		env.tagTypesUsed = { }
		env.modsUsed = { }
		local function addTo(out, var, mod)
			-- Do not count Base mods as mods being actually used as they are only used as descriptors for mods
			if mod.source == "Base" then
				return
			end
			if not out[var] then
				out[var] = { }
			end
			t_insert(out[var], mod)
		end
		local function addVarTag(out, tag, mod)
			if tag.varList then
				for _, var in ipairs(tag.varList) do
					addTo(out, var, mod)
				end
			else
				addTo(out, tag.var, mod)
			end
		end
		local function addStatTag(out, tag, mod)
			if tag.varList then
				for _, var in ipairs(tag.statList) do
					addTo(out, var, mod)
				end
			elseif tag.stat then
				addTo(out, tag.stat, mod)
			end
		end
		local function addModTags(actor, mod)
			addTo(env.modsUsed, mod.name, mod)
			
			-- Imply enemy conditionals based on damage type
			-- Needed to preemptively show config options for elemental ailments
			for dmgType, conditions in pairs({["[fi][ig][rn][ei]t?e?"] = {"Ignited", "Burning"}, ["[cf][or][le][de]z?e?"] = {"Frozen"}}) do
				if mod.name:lower():match(dmgType) then
					for _, var in ipairs(conditions) do
						addTo(env.enemyConditionsUsed, var, mod)
					end
				end
			end
			
			for _, tag in ipairs(mod) do
				addTo(env.tagTypesUsed, tag.type, mod)
				if tag.type == "IgnoreCond" then
					break
				elseif tag.type == "Condition" then
					if actor == env.player then
						addVarTag(env.conditionsUsed, tag, mod)
					else
						addVarTag(env.minionConditionsUsed, tag, mod)
					end
				elseif tag.type == "ActorCondition" and tag.var then
					if tag.actor == "enemy" then
						addTo(env.enemyConditionsUsed, tag.var, mod)
					else
						addTo(env.conditionsUsed, tag.var, mod)
					end
				elseif tag.type == "Multiplier" or tag.type == "MultiplierThreshold" then
					if not tag.actor then
						if actor == env.player then
							addVarTag(env.multipliersUsed, tag, mod)
						end
					elseif tag.actor == "enemy" then
						addVarTag(env.enemyMultipliersUsed, tag, mod)
					end
				elseif tag.type == "PerStat" or tag.type == "StatThreshold" then
					if not tag.actor then
						if actor == env.player then
							addStatTag(env.perStatsUsed, tag, mod)
						end
					elseif tag.actor == "enemy" then
						addStatTag(env.enemyPerStatsUsed, tag, mod)
					end
				end
			end
		end
		for _, actor in ipairs({env.player, env.minion}) do
			for modName, modList in pairs(actor.modDB.mods) do
				for _, mod in ipairs(modList) do
					addModTags(actor, mod)
				end
			end
		end
		for _, activeSkill in pairs(env.player.activeSkillList) do
			for _, mod in ipairs(activeSkill.baseSkillModList) do
				addModTags(env.player, mod)
			end
			for _, mod in ipairs(activeSkill.skillModList) do
				addTo(env.modsUsed, mod.name, mod)
				for _, tag in ipairs(mod) do
					addTo(env.tagTypesUsed, tag.type, mod)
				end
			end
			if activeSkill.minion then
				for _, activeSkill in pairs(activeSkill.minion.activeSkillList) do
					for _, mod in ipairs(activeSkill.baseSkillModList) do
						addModTags(env.minion, mod)
					end
				end
			end
		end
		for modName, modList in pairs(env.enemyDB.mods) do
			for _, mod in ipairs(modList) do
				for _, tag in ipairs(mod) do
					if tag.type == "IgnoreCond" then
						break
					elseif tag.type == "Condition" then
						addVarTag(env.enemyConditionsUsed, tag, mod)
					elseif tag.type == "ActorCondition" and tag.var then
						if tag.actor == "enemy" or tag.actor == "player" then
							addTo(env.conditionsUsed, tag.var, mod)
						else
							addTo(env.enemyConditionsUsed, tag.var, mod)
						end
					elseif tag.type == "Multiplier" or tag.type == "MultiplierThreshold" then
						if not tag.actor then
							addVarTag(env.enemyMultipliersUsed, tag, mod)
						end
					end
				end
			end
		end
--		ConPrintf("=== Cond ===")
--		ConPrintTable(env.conditionsUsed)
--		ConPrintf("=== Mult ===")
--		ConPrintTable(env.multipliersUsed)
--		ConPrintf("=== Minion Cond ===")
--		ConPrintTable(env.minionConditionsUsed)
--		ConPrintf("=== Enemy Cond ===")
--		ConPrintTable(env.enemyConditionsUsed)
--		ConPrintf("=== Enemy Mult ===")
--		ConPrintTable(env.enemyMultipliersUsed)
	elseif mode == "CALCS" then
		local buffList = { }
		local combatList = { }
		local curseList = { }
		if output.PowerCharges > 0 then
			t_insert(combatList, s_format("%d Power Charges", output.PowerCharges))
		end
		if output.AbsorptionCharges > 0 then
			t_insert(combatList, s_format("%d Absorption Charges", output.AbsorptionCharges))
		end
		if output.FrenzyCharges > 0 then
			t_insert(combatList, s_format("%d Frenzy Charges", output.FrenzyCharges))
		end
		if output.AfflictionCharges > 0 then
			t_insert(combatList, s_format("%d Affliction Charges", output.AfflictionCharges))
		end
		if output.EnduranceCharges > 0 then
			t_insert(combatList, s_format("%d Endurance Charges", output.EnduranceCharges))
		end
		if output.BrutalCharges > 0 then
			t_insert(combatList, s_format("%d Brutal Charges", output.BrutalCharges))
		end
		if output.BrineCharges > 0 then
			t_insert(combatList, s_format("%d Brine Charges", output.BrineCharges))
		end
		if output.SiphoningCharges > 0 then
			t_insert(combatList, s_format("%d Siphoning Charges", output.SiphoningCharges))
		end
		if output.ChallengerCharges > 0 then
			t_insert(combatList, s_format("%d Challenger Charges", output.ChallengerCharges))
		end
		if output.BlitzCharges > 0 then
			t_insert(combatList, s_format("%d Blitz Charges", output.BlitzCharges))
		end
		if build.calcsTab.mainEnv.multipliersUsed["InspirationCharge"] then
			t_insert(combatList, s_format("%d Inspiration Charges", output.InspirationCharges))
		end
		if output.GhostShrouds > 0 then
			t_insert(combatList, s_format("%d Ghost Shrouds", output.GhostShrouds))
		end
		if output.CrabBarriers > 0 then
			t_insert(combatList, s_format("%d Crab Barriers", output.CrabBarriers))
		end
		if build.calcsTab.mainEnv.multipliersUsed["BloodCharge"] then
			t_insert(combatList, s_format("%d Blood Charges", output.BloodCharges))
		end
		if build.calcsTab.mainEnv.multipliersUsed["SpiritCharge"] then
			t_insert(combatList, s_format("%d Spirit Charges", output.SpiritCharges))
		end
		if build.calcsTab.mainEnv.multipliersUsed["SpiritInfusion"] then
			t_insert(combatList, s_format("%d Spirit Infusions", output.SpiritInfusions))
		end
		if env.player.mainSkill.baseSkillModList:Flag(env.player.mainSkill.skillCfg, "Cruelty") then
			t_insert(combatList, "Cruelty")
		end
		if env.modDB:Flag(nil, "Fortify") then
			t_insert(combatList, "Fortify")
		end
		if env.modDB:Flag(nil, "Onslaught") then
			t_insert(combatList, "Onslaught")
		end
		if env.modDB:Flag(nil, "UnholyMight") then
			t_insert(combatList, "Unholy Might")
		end
		if env.modDB:Flag(nil, "ChaoticMight") then
			t_insert(combatList, "Chaotic Might")
		end
		if env.modDB:Flag(nil, "Tailwind") then
			t_insert(combatList, "Tailwind")
		end
		if env.modDB:Flag(nil, "Adrenaline") then
			t_insert(combatList, "Adrenaline")
		end
		if env.modDB:Flag(nil, "AlchemistsGenius") then
			t_insert(combatList, "Alchemist's Genius")
		end
		if env.modDB:Flag(nil, "HerEmbrace") then
			t_insert(combatList, "Her Embrace")
		end
		if env.modDB:Flag(nil, "AccelerationShrine") then
			t_insert(combatList, "Acceleration Shrine")
		end
		if env.modDB:Flag(nil, "BrutalShrine") then
			t_insert(combatList, "Brutal Shrine")
		end
		if env.modDB:Flag(nil, "DiamondShrine") then
			t_insert(combatList, "Diamond Shrine")
		end
		if env.modDB:Flag(nil, "DivineShrine") then
			t_insert(combatList, "Divine Shrine")
		end
		if env.modDB:Flag(nil, "EchoingShrine") then
			t_insert(combatList, "Echoing Shrine")
		end
		if env.modDB:Flag(nil, "GloomShrine") then
			t_insert(combatList, "Gloom Shrine")
		end
		if env.modDB:Flag(nil, "GreaterFreezingShrine") then
			t_insert(combatList, "Greater Freezing Shrine")
		end
		if env.modDB:Flag(nil, "GreaterShockingShrine") then
			t_insert(combatList, "Greater Shocking Shrine")
		end
		if env.modDB:Flag(nil, "GreaterSkeletalShrine") then
			t_insert(combatList, "Greater Skeletal Shrine")
		end
		if env.modDB:Flag(nil, "ImpenetrableShrine") then
			t_insert(combatList, "Impenetrable Shrine")
		end
		if env.modDB:Flag(nil, "MassiveShrine") then
			t_insert(combatList, "Massive Shrine")
		end
		if env.modDB:Flag(nil, "ReplenishingShrine") then
			t_insert(combatList, "Replenishing Shrine")
		end
		if env.modDB:Flag(nil, "ResistanceShrine") then
			t_insert(combatList, "Resistance Shrine")
		end
		if env.modDB:Flag(nil, "ResonatingShrine") then
			t_insert(combatList, "Resonating Shrine")
		end
		if env.modDB:Flag(nil, "LesserAccelerationShrine") then
			t_insert(combatList, "Lesser Acceleration Shrine")
		end
		if env.modDB:Flag(nil, "LesserBrutalShrine") then
			t_insert(combatList, "Lesser Brutal Shrine")
		end
		if env.modDB:Flag(nil, "LesserImpenetrableShrine") then
			t_insert(combatList, "Lesser Impenetrable Shrine")
		end
		if env.modDB:Flag(nil, "LesserMassiveShrine") then
			t_insert(combatList, "Lesser Massive Shrine")
		end
		if env.modDB:Flag(nil, "LesserReplenishingShrine") then
			t_insert(combatList, "Lesser Replenishing Shrine")
		end
		if env.modDB:Flag(nil, "LesserResistanceShrine") then
			t_insert(combatList, "Lesser Resistance Shrine")
		end
		if env.modDB:Flag(nil, "BloodShrineOfRats") then
			t_insert(combatList, "Blood Shrine of Rats")
		end
		if env.modDB:Flag(nil, "BloodShrineOfLocusts") then
			t_insert(combatList, "Blood Shrine of Locusts")
		end
		if env.modDB:Flag(nil, "BloodShrineOfToads") then
			t_insert(combatList, "Blood Shrine of Toads")
		end
		if env.modDB:Flag(nil, "BloodShrineOfCrows") then
			t_insert(combatList, "Blood Shrine of Crows")
		end
		if env.modDB:Flag(nil, "BloodShrineOfBats") then
			t_insert(combatList, "Blood Shrine of Bats")
		end
		for name in pairs(env.buffs) do
			t_insert(buffList, name)
		end
		if env.modDB:Flag(nil, "Elusive") then
			t_insert(combatList, "Elusive")
		end
		table.sort(buffList)
		env.player.breakdown.SkillBuffs = { modList = { } }
		for _, name in ipairs(buffList) do
			for _, mod in ipairs(env.buffs[name]) do
				local value = env.modDB:EvalMod(mod)
				if value and value ~= 0 then
					t_insert(env.player.breakdown.SkillBuffs.modList, {
						mod = mod,
						value = value,
					})
				end
			end
		end
		env.player.breakdown.SkillDebuffs = { modList = { } }
		for name, modList in pairs(env.debuffs) do
			t_insert(curseList, name)
		end
		table.sort(curseList)
		for index, name in ipairs(curseList) do
			for _, mod in ipairs(env.debuffs[name]) do
				local value = env.enemy.modDB:EvalMod(mod)
				if value and value ~= 0 then
					t_insert(env.player.breakdown.SkillDebuffs.modList, {
						mod = mod,
						value = value,
					})
				end
			end
			local stackCount = env.debuffs[name]:Sum("BASE", nil, "Multiplier:"..name.."Stack")
			if stackCount > 0 then
				curseList[index] = name .. " (" .. stackCount .. " stack" .. (stackCount > 1 and "s" or "") .. ")"
			end
		end
		for _, slot in ipairs(env.curseSlots) do
			t_insert(curseList, slot.name)
			if slot.modList then
				for _, mod in ipairs(slot.modList) do
					local value = env.enemy.modDB:EvalMod(mod)
					if value and value ~= 0 then
						t_insert(env.player.breakdown.SkillDebuffs.modList, {
							mod = mod,
							value = value,
						})
					end
				end
			end
		end
		output.BuffList = table.concat(buffList, ", ")
		output.CombatList = table.concat(combatList, ", ")
		output.CurseList = table.concat(curseList, ", ")
		if env.minion then
			local buffList = { }
			local combatList = { }
			if output.Minion.PowerCharges > 0 then
				t_insert(combatList, s_format("%d Power Charges", output.Minion.PowerCharges))
			end
			if output.Minion.FrenzyCharges > 0 then
				t_insert(combatList, s_format("%d Frenzy Charges", output.Minion.FrenzyCharges))
			end
			if output.Minion.EnduranceCharges > 0 then
				t_insert(combatList, s_format("%d Endurance Charges", output.Minion.EnduranceCharges))
			end
			if env.minion.modDB:Flag(nil, "Fortify") then
				t_insert(combatList, "Fortify")
			end
			if env.minion.modDB:Flag(nil, "Onslaught") then
				t_insert(combatList, "Onslaught")
			end
			if env.minion.modDB:Flag(nil, "UnholyMight") then
				t_insert(combatList, "Unholy Might")
			end
			if env.minion.modDB:Flag(nil, "ChaoticMight") then
				t_insert(combatList, "Chaotic Might")
			end
			if env.minion.modDB:Flag(nil, "Tailwind") then
				t_insert(combatList, "Tailwind")
			end
			if env.minion.modDB:Flag(nil, "DiamondShrine") then
				t_insert(combatList, "Diamond Shrine")
			end
			if env.minion.modDB:Flag(nil, "MassiveShrine") then
				t_insert(combatList, "Massive Shrine")
			end
			for name in pairs(env.minionBuffs) do
				t_insert(buffList, name)
			end
			table.sort(buffList)
			env.minion.breakdown.SkillBuffs = { modList = { } }
			for _, name in ipairs(buffList) do
				for _, mod in ipairs(env.minionBuffs[name]) do
					local value = env.minion.modDB:EvalMod(mod)
					if value and value ~= 0 then
						t_insert(env.minion.breakdown.SkillBuffs.modList, {
							mod = mod,
							value = value,
						})
					end
				end
			end
			env.minion.breakdown.SkillDebuffs = env.player.breakdown.SkillDebuffs
			output.Minion.BuffList = table.concat(buffList, ", ")
			output.Minion.CombatList = table.concat(combatList, ", ")
			output.Minion.CurseList = output.CurseList
		end

		-- infoDump(env)
	end

	return env
end

return calcs
