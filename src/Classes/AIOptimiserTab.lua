-- Path of Building
--
-- Dedicated AI Optimiser workspace.
-- Read-only native evidence and session-local planning preferences; no execution or save actions.
local AIOptimiserTabClass = newClass("AIOptimiserTab", "ControlHost", "Control")

-- Stable panel IDs for subsequent stages. Dashboard and settings are implemented.
local panels = {
	{id="dashboard",label="Dashboard",description="Current build assessment and compatibility."},
	{id="settings",label="Settings",description="Budget, target level and optimisation priorities."},
	{id="equipment",label="Equipment",description="Equipment comparisons and manual trade evidence."},
	{id="passives",label="Passive tree",description="Allocation and refund comparisons."},
	{id="skills",label="Skill gems",description="Gem and reservation comparisons."},
	{id="progression",label="Progression",description="Future-level milestones."},
	{id="budget",label="Budget and ranking",description="Weighted gain, cost and value comparisons."},
	{id="workflow",label="Workflow",description="Execution controls, status and diagnostics."},
}

-- These are UI planning preferences, never launcher authorisation.
local budgetLimit=10
local focusList={"Balanced","Equipment","Passive tree","Skill gems","Reservation","Progression"}
local function integer(value,minimum,maximum)
	return type(value)=="number" and value%1==0 and value>=minimum and value<=maximum
end
local function validatedSettings(budget,target,focus,current)
	if not integer(current,1,100) then return nil,"Current character level unavailable." end
	if not integer(budget,1,budgetLimit) then return nil,"Budget must be 1-10 chaos." end
	if not integer(target,current,100) then return nil,"Target must be current level to 100." end
	if not integer(focus,1,#focusList) then return nil,"Select an optimisation focus." end
	return {maxChaos=budget,targetLevel=target,focus=focusList[focus],focusIndex=focus}
end

-- Disposable validation of boundaries; no live character is modified.
function AIOptimiserTabClass.SettingsFixture()
	local cases={
		{10,78,1,78,true},{1,100,6,78,true},{1,1,1,1,true},
		{0,78,1,78,false},{11,78,1,78,false},{1.5,78,1,78,false},
		{10,77,1,78,false},{10,101,1,78,false},{10,78.5,1,78,false},
		{10,78,0,78,false},{10,78,7,78,false},{10,78,1,0,false},
		{10,78,1,79,false},{10,100,1,100,true},
	}
	local passed=0
	for _,case in ipairs(cases) do
		local value=validatedSettings(case[1],case[2],case[3],case[4])
		if (value~=nil)==case[5] then passed=passed+1 end
	end
	return passed,#cases
end

function AIOptimiserTabClass:AIOptimiserTab(build)
	self:ControlHost()
	self:Control()
	self.build = build
	self.panelId = "dashboard"
	self.dashboardPage = "overview"
	self.panels = {}
	for index, panel in ipairs(panels) do
		self.panels[panel.id] = panel
		local id = panel.id
		local button = new("ButtonControl"):ButtonControl({"TOPLEFT",self,"TOPLEFT"},
			{12,72+(index-1)*28,160,24},panel.label,function()
				self:SelectPanel(id)
			end)
		button.locked = function() return self.panelId == id end
		self.controls["panel_"..id] = button
	end
	for index,page in ipairs({{"overview","Overview"},{"checks","Compatibility"}}) do
		local id=page[1]
		local button=new("ButtonControl"):ButtonControl({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*120,110,114,22},page[2],function() self.dashboardPage=id end)
		button.locked=function() return self.dashboardPage==id end
		self.controls["dashboard_"..id]=button
	end
	local ok,passed,total=pcall(self.SettingsFixture)
	self.settingsFixturePassed=ok and passed==total and total==14
	self.controls.settings_budget=new("EditControl"):EditControl({"TOPLEFT",self,"TOPLEFT"},
		{354,114,120,22},"10",nil,"%D",2)
	self.controls.settings_target=new("EditControl"):EditControl({"TOPLEFT",self,"TOPLEFT"},
		{354,148,120,22},"",nil,"%D",3)
	self.controls.settings_focus=new("DropDownControl"):DropDownControl({"TOPLEFT",self,"TOPLEFT"},
		{354,182,136,22},focusList,function() end)
	self.controls.settings_apply=new("ButtonControl"):ButtonControl({"TOPLEFT",self,"TOPLEFT"},
		{196,224,136,24},"Apply preferences",function() self:ApplySettings() end)
	self.controls.settings_apply.enabled=function()
		return self.settingsFixturePassed and self:ReadSettingsDraft()~=nil
	end
	self.controls.settings_reset=new("ButtonControl"):ButtonControl({"TOPLEFT",self,"TOPLEFT"},
		{340,224,134,24},"Reset preferences",function() self:ResetSettings() end)
	self.controls.settings_reset.enabled=function() return self.settingsFixturePassed end
	-- Build.lua constructs this tab before loading character level; initialise
	-- defaults lazily on first entry to Settings.
	return self
end

function AIOptimiserTabClass:ReadSettingsDraft()
	if not self.settingsFixturePassed then return nil,"Settings validation unavailable." end
	return validatedSettings(tonumber(self.controls.settings_budget.buf),
		tonumber(self.controls.settings_target.buf),self.controls.settings_focus.selIndex,self.build.characterLevel)
end

function AIOptimiserTabClass:ApplySettings()
	local prefs=self:ReadSettingsDraft()
	if not prefs then return false end
	self.settings=prefs
	return true
end

function AIOptimiserTabClass:ResetSettings()
	if not self.settingsFixturePassed then return false end
	local prefs=validatedSettings(budgetLimit,self.build.characterLevel,1,self.build.characterLevel)
	if not prefs then return false end
	self.controls.settings_budget:SetText(tostring(prefs.maxChaos))
	self.controls.settings_target:SetText(tostring(prefs.targetLevel))
	self.controls.settings_focus.selIndex=1
	self.settings=prefs
	self.settingsInitialised=true
	return true
end

-- Return a fresh validated copy. Later engines must independently check
-- launcher scope, build revision, workflow inputs and approval evidence.
function AIOptimiserTabClass:GetOptimisationSettings()
	if not self.settingsFixturePassed or not self.settings then return nil end
	return validatedSettings(self.settings.maxChaos,self.settings.targetLevel,
		self.settings.focusIndex,self.build.characterLevel)
end

function AIOptimiserTabClass:SelectPanel(id)
	if type(id) ~= "string" or not self.panels[id] then return false end
	self.panelId = id
	if id=="settings" and not self.settingsInitialised then self:ResetSettings() end
	return true
end

-- Wrap only the fixed UI copy, with no external or user-supplied text.
local function drawWrapped(x,y,width,text)
	local line = ""
	for word in text:gmatch("%S+") do
		local nextLine = line == "" and word or line.." "..word
		if line ~= "" and DrawStringWidth(16,"VAR",nextLine) > width then
			DrawString(x,y,"LEFT",16,"VAR",line)
			y = y+20
			line = word
		else
			line = nextLine
		end
	end
	if line ~= "" then DrawString(x,y,"LEFT",16,"VAR",line) end
end

local function number(value,format)
	if type(value)~="number" or value~=value or math.abs(value)==math.huge then return "N/A" end
	return string.format(format or "%.0f",value)
end

local function gate(value)
	if value==1 then return "^2Pass" end
	if value==0 then return "^1Fail" end
	return "^8Unknown"
end

local function allGates(stats,keys)
	local unknown=false
	for _,key in ipairs(keys) do
		if stats[key]==0 then return 0 end
		if stats[key]~=1 then unknown=true end
	end
	return unknown and -1 or 1
end

local function drawRow(x,y,width,label,value)
	DrawString(x,y,"LEFT",14,"VAR","^7"..label)
	DrawString(x+width,y,"RIGHT_X",14,"VAR","^7"..value)
end

function AIOptimiserTabClass:DrawDashboard(x,y,width)
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	local ok,view=false,nil
	if trade then ok,view=pcall(trade.AIGetDashboardSnapshot,trade,self.build) end
	if not ok or not view then
		drawWrapped(x,y,width,"Current native calculations unavailable.")
		return
	end
	local s=view.stats
	local a=view.assessment or {}
	local rows={}
	if self.dashboardPage=="overview" then
		rows={
			{"Character level",number(view.level)},
			{"Combined DPS",number(s.CombinedDPS)},
			{"Effective hit pool",number(s.TotalEHP)},
			{"Life / unreserved",number(s.Life).." / "..number(s.LifeUnreserved)},
			{"Mana / unreserved",number(s.Mana).." / "..number(s.ManaUnreserved)},
			{"Fire / Cold",number(s.FireResist,"%.0f%%").." / "..number(s.ColdResist,"%.0f%%")},
			{"Lightning / Chaos",number(s.LightningResist,"%.0f%%").." / "..number(s.ChaosResist,"%.0f%%")},
			{"Hit / crit chance",number(s.HitChance,"%.1f%%").." / "..number(s.CritChance,"%.1f%%")},
		}
		DrawString(x,y,"LEFT",14,"VAR","^8Current MAIN output (active PoB configuration)")
	else
		local assessmentLabels={current="^2Current assessment",stale="^xFFD080Assessment outdated",
			failed="^1Assessment failed",not_assessed="^8No assessment in this session"}
		DrawString(x,y,"LEFT",14,"VAR",assessmentLabels[view.assessmentState] or "^8Assessment unavailable")
		rows={
			{"Attribute requirements",gate(s.AttributeRequirementsMet)},
			{"Elemental resistance caps",gate(s.ElementalResistanceCapsMet)},
			{"Chaos cap (advisory)",s.ChaosResistanceCapMet==0 and "^xFFD080Below cap" or gate(s.ChaosResistanceCapMet)},
			{"Main skill mana (one use)",gate(s.MainSkillManaAffordable)},
			{"Gems / sockets / supports",gate(allGates(a,{"AIGemRequirementsMet","AIGemSocketsMet","AIGemSupportsMet"}))},
			{"Active skills / items / triggers",gate(allGates(a,{"AIGemMainSkillMet","AIGemActiveSkillsMet","AIGemItemsMet","AIGemTriggersMet"}))},
			{"Reservation / activation / stress",gate(allGates(a,{"AIGemResourceReservationMet","AIGemResourceActivationMet","AIGemResourceStatus"}))},
			{"Passive point ceiling",gate(a.AIProgressionPointCeilingMet)},
			{"Native preservation",a.AIAssessmentPreservation==7 and "^2 7/7" or "^8Unknown"},
		}
	end
	for i,row in ipairs(rows) do drawRow(x,y+i*19,width,row[1],row[2]) end
end

function AIOptimiserTabClass:DrawSettings(x,y,width)
	local draft,reason=self:ReadSettingsDraft()
	local applied=self:GetOptimisationSettings()
	DrawString(x,y,"LEFT",14,"VAR","Budget (chaos)")
	DrawString(x,y+34,"LEFT",14,"VAR","Target level")
	DrawString(x,y+68,"LEFT",14,"VAR","Preferred focus")
	if not self.settingsFixturePassed then
		DrawString(x,y+144,"LEFT",14,"VAR","^1Settings self-check failed.")
	elseif not draft then
		DrawString(x,y+144,"LEFT",14,"VAR","^1"..reason)
	elseif not applied or draft.maxChaos~=applied.maxChaos or draft.targetLevel~=applied.targetLevel
		or draft.focusIndex~=applied.focusIndex then
		DrawString(x,y+144,"LEFT",14,"VAR","^xFFD080Draft not applied.")
	else
		DrawString(x,y+144,"LEFT",14,"VAR","^2Session preferences applied.")
	end
	drawWrapped(x,y+164,width,"Planning only. Launcher limits and approval still apply.")
	drawWrapped(x,y+206,width,"Focus is a preference, not a change to scoring or safety checks.")
end

function AIOptimiserTabClass:Draw(viewPort,inputEvents)
	self.x,self.y = viewPort.x,viewPort.y
	self.width,self.height = viewPort.width,viewPort.height
	main:DrawBackground(viewPort)
	-- On very narrow viewports show a safe compact notice rather than
	-- overlapping buttons or clipping the native sidebar.
	local wide = self.width >= 520 and self.height >= 400
	for _, panel in ipairs(panels) do
		self.controls["panel_"..panel.id].shown = wide
	end
	for _,id in ipairs({"overview","checks"}) do
		self.controls["dashboard_"..id].shown=wide and self.panelId=="dashboard"
	end
	for _,id in ipairs({"budget","target","focus","apply","reset"}) do
		self.controls["settings_"..id].shown=function() return wide and self.panelId=="settings" end
	end
	self:ProcessControlsInput(inputEvents,viewPort)
	SetDrawColor(1,1,1)
	if not wide then
		drawWrapped(self.x+8,self.y+12,math.max(1,self.width-16),
			"AI Optimiser: enlarge the window to view the workspace.")
		return
	end
	DrawString(self.x+12,self.y+12,"LEFT",22,"VAR","AI Optimiser")
	DrawString(self.x+12,self.y+40,"LEFT",16,"VAR","^8Read-only analysis / session preferences")
	SetDrawColor(0.22,0.22,0.22)
	DrawImage(nil,self.x+184,self.y+72,self.width-196,self.height-84)
	SetDrawColor(1,1,1)
	local panel = self.panels[self.panelId] or self.panels.dashboard
	DrawString(self.x+196,self.y+84,"LEFT",18,"VAR",panel.label)
	if panel.id=="settings" then
		self:DrawSettings(self.x+196,self.y+118,self.width-220)
		self:DrawControls(viewPort)
		return
	end
	if panel.id=="dashboard" then
		self:DrawDashboard(self.x+196,self.y+140,self.width-220)
		self:DrawControls(viewPort)
		return
	end
	drawWrapped(self.x+196,self.y+116,self.width-208,panel.description)
	drawWrapped(self.x+196,self.y+176,self.width-208,
		"Panel planned. Native calculations and workflow actions are not enabled in this workspace yet.")
	drawWrapped(self.x+196,self.y+244,self.width-208,
		"Existing PoB tools and the local bridge continue to operate independently.")
	self:DrawControls(viewPort)
end
