-- Path of Building
--
-- Dedicated AI Optimiser workspace.
-- Read-only native evidence and session-local planning preferences; no execution or save actions.
local AIOptimiserTabClass = newClass("AIOptimiserTab", "ControlHost", "Control")

-- Stable panel IDs for the integrated read-only workspace.
local panels = {
	{id="dashboard",label="Dashboard",description="Current build assessment and compatibility."},
	{id="settings",label="Settings",description="Budget, target level and optimisation priorities."},
	{id="equipment",label="Equipment",description="Equipment comparisons and manual trade evidence."},
	{id="passives",label="Passive tree",description="Allocation and refund comparisons."},
	{id="skills",label="Skill gems",description="Guarded native gem comparisons."},
	{id="progression",label="Progression",description="Future-level milestones."},
	{id="budget",label="Budget and ranking",description="Weighted gain, cost and value comparisons."},
	{id="workflow",label="Workflow",description="Read-only execution status and diagnostics."},
	{id="reference",label="Reference build",description="Read-only reference intake and native target requirements."},
}

-- These are UI planning preferences, never launcher authorisation.
local budgetLimit=10
local minWorkspaceWidth,minWorkspaceHeight=660,580
-- All workspace push buttons use the same 16px native font, independently
-- of hit-box height. Do not modify the shared PoB ButtonControl class.
local workspaceButtonFont=16
-- Native edit and dropdown controls render text at height minus four.
local workspaceFieldHeight=workspaceButtonFont+4
local referenceWorkspace=require("Modules.AIReferenceWorkspace")
local function workspaceButton(anchor,rect,label,onClick)
	local button=new("ButtonControl"):ButtonControl(anchor,rect,label,onClick)
	button.overSizeText=(workspaceButtonFont-rect[4]+4)/2
	return button
end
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
	self.workflowPage = "status"
	self.equipmentPage = "results"
	self.equipmentIndex = 1
	self.passiveIndex = 1
	self.passivePage = "results"
	self.gemIndex = 1
	self.gemPage = "results"
	self.budgetPage = "allocations"
	self.budgetIndex = 1
	self.budgetEdgeIndex = 1
	self.progressionPage = "routes"
	self.progressionIndex = 1
	self.progressionStateIndex = 1
	self.panels = {}
	for index, panel in ipairs(panels) do
		self.panels[panel.id] = panel
		local id = panel.id
		local button = workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{12,72+(index-1)*28,160,24},panel.label,function()
				self:SelectPanel(id)
			end)
		button.locked = function() return self.panelId == id end
		self.controls["panel_"..id] = button
	end
	for index,page in ipairs({{"overview","Overview"},{"checks","Compatibility"},{"integration","Integration"}}) do
		local id=page[1]
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*140,110,132,22},page[2],function() self.dashboardPage=id end)
		button.locked=function() return self.dashboardPage==id end
		self.controls["dashboard_"..id]=button
	end
	for index,page in ipairs({{"results","Comparisons"},{"approval","Manual approval"}}) do
		local id=page[1]
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*140,110,132,22},page[2],function() self.equipmentPage=id end)
		button.locked=function() return self.equipmentPage==id end
		self.controls["equipment_"..id]=button
	end
	for index,step in ipairs({-1,1}) do
		local delta=step
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*110,140,100,22},delta<0 and "Previous" or "Next",
			function() self:MoveEquipmentRow(delta) end)
		button.enabled=function()
			local view=self:GetEquipmentView()
			local result=view.result or (view.history and view.history.data)
			local count=result and #result.rows or 0
			return count>0 and self.equipmentIndex+delta>=1 and self.equipmentIndex+delta<=count
		end
		self.controls[delta<0 and "equipment_previous" or "equipment_next"]=button
	end
	for index,page in ipairs({{"results","Comparisons"},{"changes","Node changes"}}) do
		local id=page[1]
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*140,110,132,22},page[2],function() self.passivePage=id end)
		button.locked=function() return self.passivePage==id end
		self.controls["passive_"..id]=button
	end
	for index,step in ipairs({-1,1}) do
		local delta=step
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*110,140,100,22},delta<0 and "Previous" or "Next",
			function() self:MovePassiveRow(delta) end)
		button.enabled=function()
			local view=self:GetPassiveView()
			local result=view.result or (view.history and view.history.data)
			return result~=nil and integer(self.passiveIndex+delta,1,#result.rows)
		end
		self.controls[delta<0 and "passive_previous" or "passive_next"]=button
	end
	for index,page in ipairs({{"results","Comparisons"},{"changes","Gem changes"},{"checks","Compatibility"}}) do
		local id=page[1]
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*140,110,132,22},page[2],function() self.gemPage=id end)
		button.locked=function() return self.gemPage==id end
		self.controls["gem_"..id]=button
	end
	for index,step in ipairs({-1,1}) do
		local delta=step
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*110,140,100,22},delta<0 and "Previous" or "Next",
			function() self:MoveGemRow(delta) end)
		button.enabled=function()
			local view=self:GetGemView()
			local result=view.result or (view.history and view.history.data)
			return result~=nil and integer(self.gemIndex+delta,1,#result.rows)
		end
		self.controls[delta<0 and "gem_previous" or "gem_next"]=button
	end
	for index,page in ipairs({{"routes","Roadmaps"},{"steps","Route steps"},{"states","Level states"}}) do
		local id=page[1]
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*140,110,132,22},page[2],function() self.progressionPage=id end)
		button.locked=function() return self.progressionPage==id end
		self.controls["progression_"..id]=button
	end
	for index,step in ipairs({-1,1}) do
		local delta=step
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*110,140,100,22},delta<0 and "Previous" or "Next",
			function() self:MoveProgressionRow(delta) end)
		button.enabled=function()
			local result=self:GetProgressionView()
			if not result then return false end
			local states=self.progressionPage=="states"
			return integer((states and self.progressionStateIndex or self.progressionIndex)+delta,
				1,#(states and result.states or result.rows))
		end
		self.controls[delta<0 and "progression_previous" or "progression_next"]=button
	end
	for index,page in ipairs({{"allocations","Allocations"},{"marginal","Marginal value"},{"frontier","Efficiency"}}) do
		local id=page[1]
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*140,110,132,22},page[2],function() self.budgetPage=id end)
		button.locked=function() return self.budgetPage==id end
		self.controls["budget_"..id]=button
	end
	for index,step in ipairs({-1,1}) do
		local delta=step
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*110,140,100,22},delta<0 and "Previous" or "Next",
			function() self:MoveBudgetRow(delta) end)
		button.enabled=function()
			local result=self:GetBudgetView()
			if not result then return false end
			local edge=self.budgetPage=="marginal"
			return integer((edge and self.budgetEdgeIndex or self.budgetIndex)+delta,
				1,#(edge and result.marginal or result.rows))
		end
		self.controls[delta<0 and "budget_previous" or "budget_next"]=button
	end
	for index,page in ipairs({{"status","Status"},{"recovery","Recovery"},{"preview","Preview"},{"copy","Copy test"}}) do
		local id=page[1]
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*110,110,104,22},page[2],function() self.workflowPage=id end)
		button.locked=function() return self.workflowPage==id end
		self.controls["workflow_"..id]=button
	end
	self.controls.recovery_capture=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{196,140,156,26},"Capture saved file",function() self:RecoveryAction("capture") end)
	self.controls.recovery_capture.enabled=function() return self:GetRecoveryView().state=="not_captured" end
	self.controls.recovery_compare=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{362,140,156,26},"Verify saved file",function() self:RecoveryAction("compare") end)
	self.controls.recovery_compare.enabled=function()
		local state=self:GetRecoveryView().state
		return state=="captured" or state=="identical" or state=="changed"
	end
	self.controls.recovery_backup=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{196,174,156,26},"Create local backup",function() self:RecoveryAction("backup") end)
	self.controls.recovery_backup.enabled=function()
		local view=self:GetRecoveryView()
		return not view.backup and (view.state=="captured" or view.state=="identical")
	end
	self.controls.recovery_verify_backup=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{362,174,156,26},"Verify local backup",function() self:RecoveryAction("verify_backup") end)
	for index,entry in ipairs({{"preview","Compare backup"},{"approve","Approve copy test"},{"cancel","Cancel preview"}}) do
		local id=entry[1]
		local button=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
			{196+(index-1)*140,140,132,26},entry[2],function() self:RecoveryPreviewAction(id) end)
		button.enabled=function()
			local view=self:GetRecoveryPreviewView()
			if id=="approve" then return view.state=="previewed" and view.eligible end
			if id=="cancel" then return view.state~="not_previewed" end
			return true
		end
		self.controls["preview_"..id]=button
	end
	self.controls.copy_publish=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{196,140,176,26},"Create recovery copy",function() self:RecoveryCopyAction("publish") end)
	self.controls.copy_publish.enabled=function()
		local v=self:GetRecoveryPreviewView()
		return v.state=="acknowledged" and v.eligible
	end
	self.controls.copy_verify=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{382,140,176,26},"Verify recovery copy",function() self:RecoveryCopyAction("verify") end)
	local reference=require("Modules.AIReferenceReplication")
	local rok,rp,rn=pcall(reference.fixture)
	self.referenceFixture={passed=rok and rp or 0,total=27,ok=rok and rp==27 and rn==27}
	local pok,pp,pn=pcall(require("Modules.AIReferencePersistence").fixture)
	local cok4,cp4,ct4=pcall(require("Modules.AIReferenceChannel").cacheFixture)
	local aok4,ap4,at4=pcall(require("Modules.AIReferencePersistence").approvalFixture)
	self.referencePersistenceFixture={ok=pok and pp==15 and pn==15 and cok4 and cp4==8 and ct4==8 and aok4 and ap4==15 and at4==15}
	self.controls.reference_path=new("EditControl"):EditControl({"TOPLEFT",self,"TOPLEFT"},
		{196,152,300,workspaceFieldHeight},"",nil,"%c",4096,function() self:RevokeReferenceTargets() end)
	local browser=require("Modules.AIReferenceBrowser")
	local bok,bpassed,btotal=pcall(browser.fixture)
	self.referenceBrowserFixture={passed=bok and bpassed or 0,total=16,ok=bok and bpassed==16 and btotal==16}
	local windows=require("Modules.AIReferenceWindowsPicker")
	local wok,wp,wn=pcall(windows.fixture)
	self.referenceWindowsFixture={passed=wok and wp or 0,total=10,ok=wok and wp==10 and wn==10}
	self.controls.reference_browse=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{506,149,102,26},"Browse...",function() self:ReferenceBrowse() end)
	self.controls.reference_browse.enabled=function() return self.referenceWindowsFixture.ok end
	self.controls.reference_capture=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{196,185,132,26},"Import XML",function() self:ReferenceAction("capture") end)
	self.controls.reference_capture.enabled=function() return self.referenceFixture.ok and self.controls.reference_path.buf~="" end
	self.controls.reference_clear=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{336,185,132,26},"Clear",function() self:ReferenceAction("clear") end)
	local targetOK,tp,tn=pcall(require("Modules.AIReferenceReplication").configuredFixture)
	self.referenceTargetFixture={passed=targetOK and tp or 0,total=12,ok=targetOK and tp==12 and tn==12}
	self.controls.reference_targets=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{476,185,156,26},"Set targets",function() self:ApproveReferenceTargets() end)
	self.controls.reference_targets.enabled=function()
		return self.referenceTargetFixture.ok and self.referenceImportedPath==self.controls.reference_path.buf
			and self:GetReferenceView().targets=="ready"
	end
	local normOK,np,nt=pcall(function()
		return require("Modules.AIReferenceNormalisation").fixture()
	end)
	self.referenceNormalisationFixture={passed=normOK and np or 0,total=22,ok=normOK and np==22 and nt==22}
	self.controls.reference_normalise=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{640,185,170,26},"Preview correction",function()
			local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
			if trade and self.referenceNormalisationFixture.ok
				and self.referenceImportedPath==self.controls.reference_path.buf then
				pcall(trade.AIStartReferenceNormalisation,trade,self.build,self.controls.reference_path.buf)
			end
		end)
	self.controls.reference_normalise.enabled=function()
		local v=self:GetReferenceView()
		return self.referenceNormalisationFixture.ok and self.referenceImportedPath==self.controls.reference_path.buf
			and v.normalisation and v.normalisation.eligible
	end
	local contribution=require("Modules.AIReferenceContribution")
	local cok,cfp,cft=pcall(contribution.fixture)
	local rok2,rp2,rt2=pcall(require("Modules.AIReferenceReplacement").fixture)
	local iok2,ip2,it2=pcall(contribution.replacementFixture)
	local pok,pfp,pft=pcall(require("Modules.AIReferenceCompensation").fixture)
	self.referenceCompensationFixture={ok=pok and pfp==25 and pft==25}
	local mok,mfp,mft=pcall(require("Modules.AIReferenceMarket").fixture)
	self.referenceMarketFixture={ok=mok and mfp==54 and mft==54}
	local eok,ep,et=pcall(require("Modules.AIReferenceEconomy").fixture)
	self.referenceEconomyFixture={ok=eok and ep==28 and et==28}
	local qok,qp,qt=pcall(require("Modules.AIReferenceEconomy").priorityFixture)
	self.referenceEconomicPriorityFixture={ok=qok and qp==19 and qt==19}
	local fok,fp,ft=pcall(require("Modules.AIReferenceComparable").fixture)
	self.referenceComparableFixture={ok=fok and fp==28 and ft==28}
	local aok,ap,at=pcall(require("Modules.AIReferenceAcquisition").fixture)
	self.referenceAcquisitionFixture={ok=aok and ap==32 and at==32}
	local altok,altp,altt=pcall(require("Modules.AIReferenceAlternatives").fixture)
	self.referenceAlternativesFixture={ok=altok and altp==33 and altt==33}
	local modok,modp,modt=pcall(require("Modules.AIReferenceModifiers").fixture)
	self.referenceModifierFixture={ok=modok and modp==60 and modt==60}
	local searchOK,searchP,searchT=pcall(require("Modules.AIReferenceSearch").fixture)
	self.referenceSearchFixture={ok=searchOK and searchP==27 and searchT==27}
	local vOK,vp,vt=pcall(require("Modules.AIReferenceValidation").fixture)
	self.referenceValidationFixture={ok=vOK and vp==15 and vt==15}
	local cok3,cp3,ct3=pcall(require("Modules.AIReferenceCurrencyChannel").fixture)
	self.referenceCurrencyFixture={ok=cok3 and cp3==18 and ct3==18}
	self.referenceContributionFixture={ok=cok and cfp==26 and cft==26
		and rok2 and rp2==14 and rt2==14 and iok2 and ip2==12 and it2==12}
	self.controls.reference_contribution=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{620,149,190,26},"Equipment analysis",function() self:OpenReferenceContribution() end)
	self.controls.reference_contribution.enabled=function()
		return self.referenceContributionFixture.ok and self.referenceImportedPath==self.controls.reference_path.buf
			and self:GetReferenceView().targets=="approved"
	end
	self.controls.reference_details=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{640,185,170,26},"Reference details",function() self.referenceContributionPage=false;self.referenceCompensationPage=false;self.referenceMarketPage=false end)
	self.controls.reference_plan=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{620,149,190,26},function() return (self.referenceCompensationPage or self.referenceMarketPage) and "Experiments" or "Compensation plan" end,
		function()
			if self.referenceMarketPage then self.referenceMarketPage=false;self.referenceCompensationPage=false
			else self.referenceCompensationPage=not self.referenceCompensationPage end
		end)
	self.controls.reference_plan.enabled=function()
		return self.referenceCompensationFixture.ok and self.referenceContribution and self.referenceContribution.state=="complete"
	end
	self.controls.reference_prices=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{820,185,170,26},"Price estimates",function() self:ReferencePriceEstimates() end)
	self.controls.reference_prices.enabled=function()
		return self.referenceCompensationFixture.ok and self.referenceContribution and self.referenceContribution.state=="complete"
	end
	self.controls.reference_market=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{820,185,170,26},function()
			local run=self.referenceContribution
			return self.referenceMarketPage and (run and (run.modifierPage or run.searchPage) and "Market results" or "Market scope") or "Market intelligence"
		end,function()
			local run=self.referenceContribution
			if self.referenceMarketPage and run and (run.modifierPage or run.searchPage) then run.modifierPage=false;run.searchPage=false
			elseif self.referenceMarketPage then self:ReferenceMarketScope() else self:OpenReferenceMarket() end
		end)
	self.controls.reference_market.enabled=function()
		return self.referenceMarketFixture.ok and self.referenceContribution and self.referenceContribution.state=="complete"
	end
	self.controls.reference_alternatives=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{1000,149,170,26},function()
			local run=self.referenceContribution
			return run and run.alternativePage and "Market results" or "Test alternatives"
		end,function() self:OpenReferenceAlternatives() end)
	self.controls.reference_alternatives.enabled=function()
		local run=self.referenceContribution
		return self.referenceAlternativesFixture.ok and run and run.state=="complete" and not run.marketJob
			and not (run.modifiers and (run.modifiers.state=="ready" or run.modifiers.state=="calculating"))
	end
	self.controls.reference_modifiers=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{1000,185,170,26},function()
			local run=self.referenceContribution
			if run and run.modifierPage and run.modifiers and run.modifiers.state=="complete"
				and require("Modules.AIReferenceModifiers").summary(run.modifiers).pending==0 then
				return run.modifiers.compoundRows and "Review unresolved" or "Test dependencies"
			end
			return run and run.modifierPage and "Next modifiers" or "Test modifiers"
		end,function() self:OpenReferenceModifiers() end)
	self.controls.reference_modifiers.enabled=function()
		local run=self.referenceContribution
		if not self.referenceModifierFixture.ok or not run or run.state~="complete" or run.marketJob
			or (run.alternatives and (run.alternatives.state=="ready" or run.alternatives.state=="calculating")) then return false end
		if not run.modifierPage or not run.modifiers then return true end
		return run.modifiers.state=="complete"
	end
	self.controls.reference_search=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{1180,149,170,26},function()
			local run=self.referenceContribution
			return run and run.searchPage and "Next search slot" or "Search plan"
		end,function() self:OpenReferenceSearch() end)
	self.controls.reference_search.enabled=function()
		local run=self.referenceContribution
		return self.referenceSearchFixture.ok and run and run.state=="complete" and run.marketView and run.marketView.scope
			and run.modifierRequirements and not run.marketJob
			and not (run.modifiers and (run.modifiers.state=="ready" or run.modifiers.state=="calculating"))
			and not (run.alternatives and (run.alternatives.state=="ready" or run.alternatives.state=="calculating"))
	end
	self.controls.reference_validation=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{1180,185,170,26},function()
			local run=self.referenceContribution
			return run and run.validation and "Close validation" or "Run validation"
		end,function() self:StartReferenceValidation() end)
	self.controls.reference_validation.enabled=function()
		local run=self.referenceContribution
		if run and run.validation then return run.validation.stage=="complete" or run.validation.stage=="blocked" end
		return not self.referenceValidationUsed and self.referenceValidationFixture.ok and self.referenceContributionFixture.ok and self.referenceModifierFixture.ok
			and self.referenceAlternativesFixture.ok and self.referenceMarketFixture.ok
			and self:GetReferenceView().targets=="approved"
			and (not run or (run.state=="complete" and not run.validation and not run.marketJob
				and (not run.modifiers or run.modifiers.state=="complete")
				and (not run.alternatives or run.alternatives.state=="complete")))
	end
	self.controls.reference_currency=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{820,149,170,26},"Fetch currency",function() self:ConfirmReferenceCurrency() end)
	self.controls.reference_currency.enabled=function()
		local run=self.referenceContribution
		return self.referenceMarketFixture.ok and self.referenceCurrencyFixture.ok and run and run.state=="complete"
			and run.marketContext and not run.marketJob
			and not (run.modifiers and (run.modifiers.state=="ready" or run.modifiers.state=="calculating"))
			and not (run.alternatives and (run.alternatives.state=="ready" or run.alternatives.state=="calculating"))
			and require("Modules.AIReferenceCurrencyChannel").ready()
	end
	-- Consolidated workspace. Old buttons are retained as guarded action
	-- handlers, but never occupy horizontal space in the reference page.
	local wok2,wp2,wt2=pcall(referenceWorkspace.fixture)
	self.referenceWorkspaceFixture={ok=wok2 and wp2==19 and wt2==19}
	self.referencePage="details"
	local pageChoices={}
	for _,entry in ipairs(referenceWorkspace.pages) do pageChoices[#pageChoices+1]={id=entry.id,label=entry.label} end
	self.controls.reference_view=new("DropDownControl"):DropDownControl({"TOPLEFT",self,"TOPLEFT"},
		{196,140,250,workspaceFieldHeight},pageChoices,function(_,entry)
			self:SelectReferencePage(entry.id)
		end)
	self.controls.reference_action=new("DropDownControl"):DropDownControl({"TOPLEFT",self,"TOPLEFT"},
		{196,170,250,workspaceFieldHeight},referenceWorkspace.actionList("details"))
	self.controls.reference_apply=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{454,167,150,26},"Apply action",function() self:ApplyReferenceWorkspaceAction() end)
	self.controls.reference_apply.enabled=function() return self:ReferenceWorkspaceActionEnabled() end
	self.controls.reference_primary=workspaceButton({"TOPLEFT",self,"TOPLEFT"},{454,137,150,26},function()
		local run=self.referenceContribution
		return run and (run.validation or run.validationResult) and "View analysis" or "Run analysis"
	end,function()
		local run=self.referenceContribution
		if run and (run.validation or run.validationResult) then self:SelectReferencePage("validation");return end
		if not self.controls.reference_validation:IsEnabled() then return end
		self:StartReferenceValidation()
		if self.referenceContribution and self.referenceContribution.validation then self:SelectReferencePage("validation") end
	end)
	self.controls.reference_primary.enabled=function()
		local run=self.referenceContribution
		return self.referenceWorkspaceFixture.ok and ((run and (run.validation or run.validationResult))~=nil
			or self.controls.reference_validation:IsEnabled())
	end
	self.controls.reference_scroll=new("ScrollBarControl"):ScrollBarControl({"TOPLEFT",self,"TOPLEFT"},{600,210,16,180},60)
	self.controls.reference_path.enabled=function() return not (self.referenceContribution and self.referenceContribution.validation) end
	self.controls.reference_browse.enabled=function()
		return self.referenceWindowsFixture.ok and not (self.referenceContribution and self.referenceContribution.validation)
	end
	local choices={}
	for _,p in ipairs(panels) do choices[#choices+1]={id=p.id,label=p.label} end
	self.controls.reference_compact_nav=new("DropDownControl"):DropDownControl({"TOPLEFT",self,"TOPLEFT"},
		{12,72,400,workspaceFieldHeight},choices,function(_,entry) self:SelectPanel(entry.id) end)
	local copy=require("Modules.AIRecoveryCopy")
	local copyOK,cp,cn=pcall(copy.fixture)
	self.copyFixture={passed=copyOK and cp or 0,total=16,ok=copyOK and cp==16 and cn==16}
	local preview=require("Modules.AIRecoveryPreview")
	local previewOK,pp,pn=pcall(preview.fixture)
	self.previewFixture={passed=previewOK and pp or 0,total=19,ok=previewOK and pp==19 and pn==19}
	local backup=require("Modules.AIRecoveryBackup")
	local backupOK,bp,bn=pcall(backup.fixture)
	self.backupFixture={passed=backupOK and bp or 0,total=14,ok=backupOK and bp==14 and bn==14}
	local recovery=require("Modules.AIRecoverySnapshot")
	local good,p,n=pcall(recovery.fixture)
	self.recoveryFixture={passed=good and p or 0,total=12,ok=good and p==12 and n==12}
	local ok,passed,total=pcall(self.SettingsFixture)
	self.settingsFixturePassed=ok and passed==total and total==14
	self.integrationChecks={}
	local function run(name,fn,expected)
		local success,p,n=pcall(fn)
		self.integrationChecks[#self.integrationChecks+1]={name=name,passed=success and p or 0,
			total=expected,ok=success and p==expected and n==expected}
	end
	run("Settings boundaries",self.SettingsFixture,14)
	local history=require("Modules.AIComparisonHistory")
	run("History identity and projection",history.fixture,7)
	run("Integrated history projections",history.integrationFixture,14)
	local navigationPassed=0
	for _,panel in ipairs(panels) do
		if self.panels[panel.id]==panel and self.controls["panel_"..panel.id] then navigationPassed=navigationPassed+1 end
	end
	self.integrationChecks[#self.integrationChecks+1]={name="Panel registration",passed=navigationPassed,total=#panels,ok=navigationPassed==#panels}
	-- Reuse the same fixture evidence that gates recovery actions. Do not run
	-- additional file I/O or repeat fixture execution on opening the dashboard.
	for _,entry in ipairs({{"Recovery snapshot",self.recoveryFixture},{"Recovery backup",self.backupFixture},
		{"Recovery preview / approval",self.previewFixture},{"Isolated recovery copy",self.copyFixture}}) do
		local f=entry[2]
		self.integrationChecks[#self.integrationChecks+1]={name=entry[1],passed=f.passed,total=f.total,ok=f.ok}
	end
	self.controls.settings_budget=new("EditControl"):EditControl({"TOPLEFT",self,"TOPLEFT"},
		{374,119,156,workspaceFieldHeight},"10",nil,"%D",2)
	self.controls.settings_target=new("EditControl"):EditControl({"TOPLEFT",self,"TOPLEFT"},
		{374,161,156,workspaceFieldHeight},"",nil,"%D",3)
	self.controls.settings_focus=new("DropDownControl"):DropDownControl({"TOPLEFT",self,"TOPLEFT"},
		{374,203,156,workspaceFieldHeight},focusList,function() end)
	self.controls.settings_apply=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{196,252,156,28},"Apply preferences",function() self:ApplySettings() end)
	self.controls.settings_apply.enabled=function()
		return self.settingsFixturePassed and self:ReadSettingsDraft()~=nil
	end
	self.controls.settings_reset=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{374,252,156,28},"Reset preferences",function() self:ResetSettings() end)
	self.controls.settings_reset.enabled=function() return self.settingsFixturePassed end
	-- Separate replication planning inputs; never reuse the old 10c launcher limit.
	self.controls.settings_replication_budget=new("EditControl"):EditControl({"TOPLEFT",self,"TOPLEFT"},
		{374,426,156,workspaceFieldHeight},"","No cap","%D",9)
	self.controls.settings_replication_league=new("EditControl"):EditControl({"TOPLEFT",self,"TOPLEFT"},
		{374,460,156,workspaceFieldHeight},"","Not set","%c",80)
	self.controls.settings_replication_apply=workspaceButton({"TOPLEFT",self,"TOPLEFT"},
		{196,494,156,26},"Apply replication",function()
			local raw=self.controls.settings_replication_budget.buf
			local budget=tonumber(raw)
			local league=self.controls.settings_replication_league.buf:match("^%s*(.-)%s*$")
			if (raw=="" or integer(budget,1,999999999)) and #league<=80 and not league:find("[%c%^]") then
				local oldLeague=self.replicationPreferences and self.replicationPreferences.league
				self.replicationPreferences={maxChaos=budget,league=league~="" and league or nil}
				if oldLeague~=self.replicationPreferences.league and self.referenceContribution then
					local run=self.referenceContribution;run.marketContext=nil;run.marketView=nil;run.marketReceipt=nil
				end
				self.replicationPreferenceStatus="Replication preferences applied (session only)."
			else self.replicationPreferenceStatus="Invalid replication preferences." end
		end)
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

-- Reference-only text display list: preserve original row order/values,
-- reflow narrow content without mutating global drawing functions.
local referenceCanvas
local function recordReference(y,kind,content,value,size)
	local c=referenceCanvas
	c[#c+1]={y=y,order=#c+1,kind=kind,text=content,value=value,size=size}
end
local function referenceText(x,y,align,size,font,text)
	if referenceCanvas then recordReference(y,"text",text,nil,size)
	else DrawString(x,y,align,size,font,text) end
end
-- Wrap only the fixed UI copy, with no external or user-supplied text.
local function drawWrapped(x,y,width,text)
	if referenceCanvas then recordReference(y,"text",text,nil,16);return end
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
	if referenceCanvas then recordReference(y,"row",label,value,14);return end
	DrawString(x,y,"LEFT",14,"VAR","^7"..label)
	DrawString(x+width,y,"RIGHT_X",14,"VAR","^7"..value)
end

function AIOptimiserTabClass:DrawDashboard(x,y,width)
	if self.dashboardPage=="integration" then
		DrawString(x,y,"LEFT",14,"VAR","^7Local disposable UI checks (not native engine regression)")
		local passed,total,allOK=0,0,true
		for i,c in ipairs(self.integrationChecks) do
			drawRow(x,y+i*22,width,c.name,(c.ok and "^2" or "^1")..number(c.passed).."/"..number(c.total))
			passed=passed+c.passed; total=total+c.total; allOK=allOK and c.ok
		end
		drawRow(x,y+204,width,"Total integration checks",(allOK and "^2" or "^1")..number(passed).."/"..number(total))
		drawWrapped(x,y+238,width,"^7Fixtures only; not proof of current file integrity or native engine regression.")
		drawWrapped(x,y+280,width,"^7Workflow / Copy test verifies the saved file, backup and isolated copy locally.")
		drawWrapped(x,y+322,width,"^7No automatic allocation, trade dispatch or original-build restoration.")
		return
	end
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
		if view.assessmentState~="current" and view.history then
			DrawString(x,y+202,"LEFT",14,"VAR","^xFFD080Historical assessment retained - fresh native assessment required")
			DrawString(x,y+220,"LEFT",14,"VAR",view.historyMatch and "^8Selected baseline metrics match only" or "^xFFD080Baseline changed or unavailable")
		end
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
	DrawString(x,y+4,"LEFT",14,"VAR","Budget (chaos)")
	DrawString(x,y+46,"LEFT",14,"VAR","Target level")
	DrawString(x,y+88,"LEFT",14,"VAR","Preferred focus")
	if not self.settingsFixturePassed then
		DrawString(x,y+182,"LEFT",14,"VAR","^1Settings self-check failed.")
	elseif not draft then
		DrawString(x,y+182,"LEFT",14,"VAR","^1"..reason)
	elseif not applied or draft.maxChaos~=applied.maxChaos or draft.targetLevel~=applied.targetLevel
		or draft.focusIndex~=applied.focusIndex then
		DrawString(x,y+182,"LEFT",14,"VAR","^xFFD080Draft not applied.")
	else
		DrawString(x,y+182,"LEFT",14,"VAR","^2Session preferences applied.")
	end
	SetDrawColor(1,1,1)
	drawWrapped(x,y+210,width,"^7Planning only. Launcher limits and approval still apply.")
	SetDrawColor(1,1,1)
	drawWrapped(x,y+252,width,"^7Focus is a preference, not a change to scoring or safety checks.")
	DrawString(x,y+286,"LEFT",16,"VAR","Reference replication - lowest achievable cost")
	DrawString(x,y+312,"LEFT",14,"VAR","Optional cap (chaos)")
	DrawString(x,y+346,"LEFT",14,"VAR","Market league")
	drawWrapped(x,y+414,width,self.replicationPreferenceStatus or "Optional planning inputs; no market search or budget dispatch.")
end

function AIOptimiserTabClass:GetEquipmentView()
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if trade then
		local ok,view=pcall(trade.AIGetEquipmentView,trade,self.build)
		if ok and type(view)=="table" then
			local result=view.result or (view.history and view.history.data)
			if self.equipmentResult~=result then
				self.equipmentResult=result
				self.equipmentIndex=1
			end
			return view
		end
	end
	return {state="unavailable"}
end

function AIOptimiserTabClass:MoveEquipmentRow(delta)
	local view=self:GetEquipmentView()
	local result=view.result or (view.history and view.history.data)
	if not result then return end
	local index=self.equipmentIndex+delta
	if integer(index,1,#result.rows) then self.equipmentIndex=index end
end

local function fitText(text,width)
	if referenceCanvas then return text end
	-- Only printable ASCII from local item descriptions / request IDs.
	local s=tostring(text or ""):gsub("[^ -~]","?"):gsub("%^"," ")
	if DrawStringWidth(14,"VAR",s)<=width then return s end
	while #s>0 and DrawStringWidth(14,"VAR",s.."...")>width do s=s:sub(1,-2) end
	return s.."..."
end

-- Historical display has no live validation, rank eligibility, approval or
-- market status. A baseline match is weaker than native proof.
local function drawHistory(x,y,width,view,index,showNodes)
	local h=view.history
	local data=h.data
	DrawString(x,y,"LEFT",14,"VAR","^xFFD080Historical comparison only - fresh evaluation required")
	DrawString(x,y+18,"LEFT",14,"VAR","^7"..fitText(h.id.." | Level "..number(h.level).." | Current: "..view.state,width))
	DrawString(x,y+36,"LEFT",14,"VAR",view.historyMatch
		and "^8Selected baseline metrics match (not full build validation)"
		or "^xFFD080Baseline changed or unavailable")
	local row=data.rows[index]
	if not row then return end
	DrawString(x,y+56,"LEFT",14,"VAR","^7"..fitText("Row "..index.."/"..#data.rows..": "..(row.label or row.id),width))
	if showNodes then
		local change=data.changes[row.id]
		local offset=y+78
		if change then
			for _,kind in ipairs({"add","remove"}) do
				DrawString(x,offset,"LEFT",14,"VAR","^8"..(kind=="add" and "Historical additions" or "Historical refunds"))
				offset=offset+17
				for i,node in ipairs(change[kind]) do
					if i>5 then DrawString(x,offset,"LEFT",14,"VAR","^8More nodes in original result"); offset=offset+17; break end
					DrawString(x,offset,"LEFT",14,"VAR","^7"..fitText(number(node.id)..": "..(node.name or "Unknown node"),width))
					offset=offset+17
				end
			end
		end
		return
	end
	local s,ref=row.stats,data.reference
	local rows={{"Historical weighted gain",number(row.score or row.gain,"%+.3f%%")},
		{"Past DPS (reference / candidate)",number(ref.CombinedDPS).." / "..number(s.CombinedDPS)},
		{"Past EHP (reference / candidate)",number(ref.TotalEHP).." / "..number(s.TotalEHP)},
		{"Past life (reference / candidate)",number(ref.Life).." / "..number(s.Life)}}
	if data.kind then
		rows[#rows+1]={"Past cost / remaining (c)",number(row.cost,"%.6g").." / "..number(row.remaining,"%.6g")}
	else
		rows[#rows+1]={"Past adds / refunds",number(row.pointsAdded).." / "..number(row.refundsRequired)}
	end
	for i,pair in ipairs(rows) do drawRow(x,y+56+i*18,width,pair[1],pair[2]) end
	DrawString(x,y+170,"LEFT",14,"VAR","^8Previous preservation 7/7 | No current recommendation")
end

function AIOptimiserTabClass:DrawEquipment(x,y,width)
	local view=self:GetEquipmentView()
	if self.equipmentPage=="approval" then
		local p=view.pending
		if p then
			DrawString(x,y,"LEFT",14,"VAR",p.state=="approval_required" and "^xFFD080Local approval required" or "^1Invalid manual evidence")
			drawRow(x,y+22,width,"Slot",fitText(p.slot,140))
			drawRow(x,y+42,width,"Level / maximum chaos",number(p.level).." / "..number(p.maxChaos))
			drawRow(x,y+62,width,"Candidate limit",number(p.maxCandidates))
			DrawString(x,y+84,"LEFT",14,"VAR","^7"..fitText("Plan: "..p.id,width))
			if p.level~=self.build.characterLevel then
				DrawString(x,y+106,"LEFT",14,"VAR","^1Current level differs from plan.")
			end
			drawWrapped(x,y+130,width,"^7Use the local ai_trade_transport.py approval prompt. Review the exact plan and provide manually observed listing evidence.")
		else
			drawWrapped(x,y,width,"^7No pending manual trade plan observed in this session.")
			drawWrapped(x,y+58,width,"^7Approval and cancellation remain in the existing local console workflow.")
		end
		return
	end
	if view.state~="current" then
		if view.history then drawHistory(x,y+34,width,view,self.equipmentIndex,false); return end
		local messages={not_evaluated="No equipment comparison in this session.",stale="Comparison outdated; request a fresh evaluation.",
			failed="Latest equipment evaluation failed.",unavailable="Equipment evidence unavailable."}
		drawWrapped(x,y+34,width,"^7"..(messages[view.state] or messages.unavailable))
		drawWrapped(x,y+92,width,"^7Existing budget and manual trade requests populate this panel. No search is started here.")
		return
	end
	local result=view.result
	local row=result.rows[self.equipmentIndex]
	DrawString(x,y+34,"LEFT",14,"VAR","^7"..(result.kind=="trade_search" and "Manual observation" or "Offline price scenario")
		.." | "..number(result.maxChaos).."c ceiling | "..number(#result.rows).." rows")
	if not row then
		drawWrapped(x,y+62,width,"^7No candidates returned.")
		return
	end
	local names={}
	for id in tostring(row.id):gmatch("[^+]+") do names[#names+1]=result.labels[id] or id end
	DrawString(x,y+54,"LEFT",14,"VAR","^7"..fitText("Row "..self.equipmentIndex..": "..table.concat(names," + "),width))
	local s=row.stats or {}
	local ref=result.reference or {}
	local gain=row.score or row.gain
	local status=row.validation
	local eligible=row.scenarioEligible or row.eligible
	local gainText=number(gain,"%+.3f%%")
	local label=eligible==1 and "^2Validated alternative" or "^xFFD080Not a validated improvement"
	if row.id=="current" then label="^7Current build" end
	local cost=number(row.cost,"%.6g")
	local remaining=number(row.remaining,"%.6g")
	local rows={
		{"Weighted gain / rank",gainText.." / "..number(row.rank)},
		{"Cost / remaining (c)",cost.." / "..remaining},
		{"Gain per chaos",number(row.perChaos,"%.3f%%")},
		{"Validation / reference",gate(status).." ^7/ "..gate(result.referenceGate)},
		{"Compatibility / resources",gate(row.compatibility or s.AIBudgetCompatibilityMet).." ^7/ "..gate(row.resources or s.AIBudgetResourceMet)},
		{"DPS (current / candidate)",number(ref.CombinedDPS).." / "..number(s.CombinedDPS)},
		{"EHP (current / candidate)",number(ref.TotalEHP).." / "..number(s.TotalEHP)},
		{"Life (current / candidate)",number(ref.Life).." / "..number(s.Life)},
	}
	for i,pair in ipairs(rows) do drawRow(x,y+58+i*18,width,pair[1],pair[2]) end
	DrawString(x,y+222,"LEFT",14,"VAR",label)
	DrawString(x,y+240,"LEFT",14,"VAR","^8Preservation "..number(result.preservation).."/7 | Market unverified")
end

function AIOptimiserTabClass:GetPassiveView()
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if trade then
		local ok,view=pcall(trade.AIGetPassiveView,trade,self.build)
		if ok and type(view)=="table" then
			local result=view.result or (view.history and view.history.data)
			if self.passiveResult~=result then
				self.passiveResult=result
				self.passiveIndex=1
			end
			return view
		end
	end
	return {state="unavailable"}
end

function AIOptimiserTabClass:MovePassiveRow(delta)
	local view=self:GetPassiveView()
	local index=self.passiveIndex+delta
	local result=view.result or (view.history and view.history.data)
	if result and integer(index,1,#result.rows) then self.passiveIndex=index end
end

function AIOptimiserTabClass:DrawPassives(x,y,width)
	local view=self:GetPassiveView()
	local headroom=type(view.ceiling)=="number" and type(view.used)=="number" and view.ceiling-view.used or nil
	drawRow(x,y+30,width,"Allocated / point ceiling",number(view.used).." / "..number(view.ceiling))
	drawRow(x,y+48,width,"Headroom (upper bound only)",number(headroom))
	if view.state~="current" then
		if view.history then drawHistory(x,y+78,width,view,self.passiveIndex,self.passivePage=="changes"); return end
		local messages={not_evaluated="No passive comparison in this session.",stale="Passive comparison outdated.",
			failed="Latest passive evaluation failed.",unavailable="Passive evidence unavailable."}
		drawWrapped(x,y+78,width,"^7"..(messages[view.state] or messages.unavailable))
		drawWrapped(x,y+130,width,"^7A fresh guarded passive request is required. No points are allocated here.")
		return
	end
	local result=view.result
	local row=result.rows[self.passiveIndex]
	if not row then return end
	local changes=result.changes[row.id] or {add={},remove={}}
	local s=row.stats or {}
	local ref=result.reference or {}
	DrawString(x,y+70,"LEFT",14,"VAR","^7"..fitText("Row "..self.passiveIndex.."/"..#result.rows..": "..row.id,width))
	drawRow(x,y+90,width,"Confirmed free / refund limit",number(result.confirmedFree).." / "..number(result.refundBudget))
	if self.passivePage=="changes" then
		local offset=112
		for _,kind in ipairs({"add","remove"}) do
			local nodes=changes[kind]
			DrawString(x,y+offset,"LEFT",14,"VAR","^7"..(kind=="add" and "Proposed additions" or "Proposed refunds").." ("..#nodes..")")
			offset=offset+17
			for i,node in ipairs(nodes) do
				if i>5 then DrawString(x,y+offset,"LEFT",14,"VAR","^8More nodes in original result"); offset=offset+17; break end
				DrawString(x,y+offset,"LEFT",14,"VAR","^7"..fitText(number(node.id)..": "..(node.name or "Unknown node"),width))
				offset=offset+17
			end
		end
		return
	end
	if row.status=="rejected" then
		DrawString(x,y+112,"LEFT",14,"VAR","^1Candidate rejected (code "..number(row.code)..")")
		drawRow(x,y+134,width,"Requested adds / refunds",#changes.add.." / "..#changes.remove)
		drawWrapped(x,y+158,width,"^7No candidate performance is available. See Node changes for the rejected proposal.")
		return
	end
	local rows={
		{"Weighted gain / rank",number(row.score,"%+.3f%%").." / "..number(s.AIPassiveRank)},
		{"Adds / refunds / resulting points",number(row.pointsAdded).." / "..number(row.refundsRequired).." / "..number(row.pointsAfter)},
		{"Gain per change",number(s.AIPassiveGainPerChange,"%.3f%%")},
		{"Compatibility / resources",gate(s.AIPassiveCompatibility).." ^7/ "..gate(s.AIPassiveResourceStatus)},
		{"DPS (current / candidate)",number(ref.CombinedDPS).." / "..number(s.CombinedDPS)},
		{"EHP (current / candidate)",number(ref.TotalEHP).." / "..number(s.TotalEHP)},
		{"Life (current / candidate)",number(ref.Life).." / "..number(s.Life)},
	}
	for i,pair in ipairs(rows) do drawRow(x,y+94+i*18,width,pair[1],pair[2]) end
	local status=row.id=="reference" and "^7Current tree" or s.AIPassiveRecommendationEligible==1
		and "^2Validated improvement" or "^xFFD080Not a validated improvement"
	DrawString(x,y+234,"LEFT",14,"VAR",status)
	DrawString(x,y+252,"LEFT",14,"VAR","^8Preservation "..number(result.preservation).."/7 | No points spent")
end

function AIOptimiserTabClass:GetGemView()
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if trade then
		local ok,view=pcall(trade.AIGetGemView,trade,self.build)
		if ok and type(view)=="table" then
			local result=view.result or (view.history and view.history.data)
			if self.gemResult~=result then self.gemResult=result; self.gemIndex=1 end
			return view
		end
	end
	return {state="unavailable"}
end

function AIOptimiserTabClass:MoveGemRow(delta)
	local view=self:GetGemView()
	local result=view.result or (view.history and view.history.data)
	local index=self.gemIndex+delta
	if result and integer(index,1,#result.rows) then self.gemIndex=index end
end

function AIOptimiserTabClass:DrawGems(x,y,width)
	local view=self:GetGemView()
	local historical=view.state~="current" and view.history~=nil
	local result=view.result or (historical and view.history.data)
	if not result then
		local messages={not_evaluated="No gem comparison in this session.",stale="Gem comparison outdated.",
			failed="Latest gem evaluation failed.",unavailable="Gem evidence unavailable."}
		drawWrapped(x,y+34,width,"^7"..(messages[view.state] or messages.unavailable))
		drawWrapped(x,y+80,width,"^7A fresh guarded gem request is required. No gems are changed here.")
		return
	end
	local row=result.rows[self.gemIndex]
	if not row then return end
	DrawString(x,y+34,"LEFT",14,"VAR",historical and "^xFFD080Historical only - fresh evaluation required" or "^2Current native gem comparison")
	DrawString(x,y+52,"LEFT",14,"VAR","^7"..fitText("Row "..self.gemIndex.."/"..#result.rows..": "..row.id,width))
	if historical then
		DrawString(x,y+70,"LEFT",14,"VAR","^8"..fitText("Current state: "..view.state.." | "..(view.historyMatch and "Selected metrics match only" or "Baseline changed or unavailable"),width))
	else
		DrawString(x,y+70,"LEFT",14,"VAR","^8"..fitText("Request: "..result.id,width))
	end
	local offset=y+92
	local changes=result.changes[row.id] or {}
	if row.status=="rejected" then
		DrawString(x,offset,"LEFT",14,"VAR","^1"..(historical and "Previously rejected" or "Candidate rejected").." (code "..number(row.code)..")")
		offset=offset+18
		if self.gemPage~="changes" then
			drawWrapped(x,offset,width,"^7No evaluated candidate statistics. See Gem changes for the rejected proposal.")
			return
		end
	end
	if self.gemPage=="changes" then
		if #changes==0 then DrawString(x,offset,"LEFT",14,"VAR","^7Reference - no proposed changes"); return end
		for _,c in ipairs(changes) do
			DrawString(x,offset,"LEFT",14,"VAR","^8Group "..number(c.group).." / Gem "..number(c.index))
			DrawString(x,offset+16,"LEFT",14,"VAR","^7"..fitText("Expected: "..c.oldName.." | L"..number(c.oldLevel).." Q"..number(c.oldQuality).."%",width))
			DrawString(x,offset+32,"LEFT",14,"VAR","^7"..fitText("Proposed: "..c.name.." | L"..number(c.level).." Q"..number(c.quality).."%",width))
			offset=offset+50
		end
		return
	end
	local s,ref=row.stats or {},result.reference or {}
	local rows
	if self.gemPage=="checks" then
		rows={
			{"Compatibility / resources",gate(s.AIGemCompatibility).." ^7/ "..gate(s.AIGemResourceStatus)},
			{"Requirements / attributes",gate(s.AIGemRequirementsMet).." ^7/ "..gate(s.AIGemAttributesMet)},
			{"Sockets / supports",gate(s.AIGemSocketsMet).." ^7/ "..gate(s.AIGemSupportsMet)},
			{"Main / active skills",gate(s.AIGemMainSkillMet).." ^7/ "..gate(s.AIGemActiveSkillsMet)},
			{"Items / triggers",gate(s.AIGemItemsMet).." ^7/ "..gate(s.AIGemTriggersMet)},
			{"Reservation / activation",gate(s.AIGemResourceReservationMet).." ^7/ "..gate(s.AIGemResourceActivationMet)},
			{"Skills calculated / total",number(s.AIResourceCalculatedCount).." / "..number(s.AIResourceSkillCount)},
			{"Mana burst / combat margin",number(s.AIManaFullPoolBurstMargin).." / "..number(s.AIManaAllRatesCombatMargin,"%.2f")},
			{"Unaffordable skills",number(s.AIGemResourceUnaffordableSkills)},
		}
	else
		rows={
			{"Weighted gain / rank",number(row.score,"%+.3f%%").." / "..number(s.AIGemRank)},
			{"Changes / gain per change",number(#changes).." / "..number(s.AIGemGainPerChange,"%.3f%%")},
			{"Compatibility / resources",gate(s.AIGemCompatibility).." ^7/ "..gate(s.AIGemResourceStatus)},
			{"DPS (reference / candidate)",number(ref.CombinedDPS).." / "..number(s.CombinedDPS)},
			{"EHP (reference / candidate)",number(ref.TotalEHP).." / "..number(s.TotalEHP)},
			{"Life (reference / candidate)",number(ref.Life).." / "..number(s.Life)},
			{"Free mana (ref / candidate)",number(ref.ManaUnreserved).." / "..number(s.ManaUnreserved)},
		}
	end
	for i,pair in ipairs(rows) do drawRow(x,offset+(i-1)*17,width,pair[1],pair[2]) end
	local status=historical and "^xFFD080No current recommendation"
		or row.id=="reference" and "^7Current reference"
		or (s.AIGemRecommendationEligible==1 and s.AIGemCompatibility==1 and s.AIGemResourceStatus==1
			and s.AIGemPreservationMet==1 and s.AIGemPreservationCategories==7)
			and "^2Validated comparison" or "^xFFD080Not a validated improvement"
	DrawString(x,offset+#rows*17,"LEFT",14,"VAR",status)
	DrawString(x,offset+#rows*17+17,"LEFT",14,"VAR","^8"..(historical and "Previous preservation " or "Preservation ")..number(result.preservation).."/7 | No gems changed")
end

function AIOptimiserTabClass:GetProgressionView()
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	local view={state="unavailable"}
	if trade then
		local ok,value=pcall(trade.AIGetProgressionView,trade,self.build)
		if ok and type(value)=="table" then view=value end
	end
	local result=view.result or (view.history and view.history.data)
	if self.progressionResult~=result then
		self.progressionResult=result
		self.progressionIndex,self.progressionStateIndex=1,1
	end
	return result,view
end

function AIOptimiserTabClass:MoveProgressionRow(delta)
	local result=self:GetProgressionView()
	if not result then return end
	if self.progressionPage=="states" then
		local index=self.progressionStateIndex+delta
		if integer(index,1,#result.states) then self.progressionStateIndex=index end
	else
		local index=self.progressionIndex+delta
		if integer(index,1,#result.rows) then self.progressionIndex=index end
	end
end

function AIOptimiserTabClass:DrawProgression(x,y,width)
	local result,view=self:GetProgressionView()
	if not result then
		local messages={not_evaluated="No progression result in this session.",stale="Progression result outdated.",
			failed="Latest progression evaluation failed.",unavailable="Progression evidence unavailable."}
		drawWrapped(x,y+34,width,"^7"..(messages[view.state] or messages.unavailable))
		drawWrapped(x,y+80,width,"^7A fresh guarded progression request is required. No character changes are applied here.")
		return
	end
	local historical=view.state~="current"
	DrawString(x,y+34,"LEFT",14,"VAR",historical and "^xFFD080Historical only - fresh evaluation required" or "^2Current native future-level scenarios")
	DrawString(x,y+52,"LEFT",14,"VAR","^7"..fitText("Level "..result.expectedLevel.." to "..result.targetLevel.." | Budget "..result.maxChaos.."c | "..result.expectedPointsUsed.." starting points",width))
	DrawString(x,y+70,"LEFT",14,"VAR","^8"..fitText(historical and ("Current: "..view.state.." | "..(view.historyMatch and "Selected metrics match only" or "Baseline changed or unavailable")) or ("Request: "..result.id),width))
	local offset=y+92
	if self.progressionPage=="states" then
		local row=result.states[self.progressionStateIndex]
		if not row then return end
		DrawString(x,offset,"LEFT",14,"VAR","^7"..fitText("State "..self.progressionStateIndex.."/"..#result.states.." | L"..row.level.." | "..row.key,width))
		if row.available~=1 then
			DrawString(x,offset+20,"LEFT",14,"VAR","^8Native state unavailable - no validated performance")
			return
		end
		local ref={}
		for _,s in ipairs(result.states) do if s.level==row.level and s.key=="reference" then ref=s; break end end
		local rows={
			{"Weighted gain vs same-level reference",number(row.score,"%+.3f%%")},
			{"DPS (reference / scenario)",number(ref.CombinedDPS).." / "..number(row.CombinedDPS)},
			{"EHP (reference / scenario)",number(ref.TotalEHP).." / "..number(row.TotalEHP)},
			{"Life (reference / scenario)",number(ref.Life).." / "..number(row.Life)},
			{"Free mana (reference / scenario)",number(ref.ManaUnreserved).." / "..number(row.ManaUnreserved)},
			{"Native gate / reference",gate(row.gate).." ^7/ "..gate(row.referenceGate)},
			{"Compatibility / resources",gate(row.compat).." ^7/ "..gate(row.resources)},
			{"Level / passive / gem",gate(row.levelGate).." ^7/ "..gate(row.pointsMet).." ^7/ "..gate(row.gemMet)},
			{"Structure / coverage",gate(row.structure).." ^7/ "..gate(row.coverage)},
			{"Skills calculated / total",number(row.calculatedCount).." / "..number(row.skillCount)},
		}
		for i,pair in ipairs(rows) do drawRow(x,offset+i*17,width,pair[1],pair[2]) end
	elseif self.progressionPage=="steps" then
		local row=result.rows[self.progressionIndex]
		if not row then return end
		DrawString(x,offset,"LEFT",14,"VAR","^7"..fitText("Route "..self.progressionIndex.."/"..#result.rows..": "..row.id,width))
		offset=offset+20
		if #row.steps==0 then DrawString(x,offset,"LEFT",14,"VAR","^8Reference route - no proposed actions") end
		for i,step in ipairs(row.steps) do
			DrawString(x,offset,"LEFT",14,"VAR","^7"..fitText(i..". L"..step.level.." "..(result.labels[step.id] or step.id),width))
			drawRow(x,offset+16,width,"Route / native gate",gate(step.gate).." ^7/ "..gate(step.nativeGate))
			drawRow(x,offset+32,width,"Cumulative cost (c) / score",number(step.totalCost,"%.6g").." / "..number(step.score,"%+.3f%%"))
			offset=offset+50
		end
		DrawString(x,offset+4,"LEFT",14,"VAR","^8Preservation 7/7 | Proposed sequence only")
		return
	else
		local row=result.rows[self.progressionIndex]
		if not row then return end
		DrawString(x,offset,"LEFT",14,"VAR","^7"..fitText("Route "..self.progressionIndex.."/"..#result.rows..": "..row.id,width))
		local rows={
			{"Rank / proposed actions",number(row.rank).." / "..number(row.actionCount)},
			{"Final / early weighted gain",number(row.finalScore,"%+.3f%%").." / "..number(row.earlyScore,"%+.3f%%")},
			{"Scenario cost / remaining (c)",number(row.totalCost,"%.6g").." / "..number(row.remaining,"%.6g")},
			{"Route validation / affordability",gate(row.gate).." ^7/ "..gate(row.affordable)},
		}
		for i,pair in ipairs(rows) do drawRow(x,offset+i*17,width,pair[1],pair[2]) end
		local status=historical and "^xFFD080No current recommendation"
			or row.id=="reference" and "^7Reference route"
			or (result.eligible and result.eligible[row.id]) and "^2Validated offline scenario"
			or "^xFFD080Not a validated improvement"
		offset=offset+85
		DrawString(x,offset,"LEFT",14,"VAR",status)
		offset=offset+19
		for _,c in ipairs(row.checkpoints) do
			drawRow(x,offset,width,"Level "..c.level.." checkpoint",number(c.score,"%+.3f%%").." ^7/ "..gate(c.gate))
			offset=offset+17
		end
		DrawString(x,offset+4,"LEFT",14,"VAR","^8Same-level scores | Prices unverified | Preservation 7/7")
		return
	end
	DrawString(x,y+286,"LEFT",14,"VAR","^8"..(historical and "Previous preservation " or "Preservation ")..number(result.preservation).."/7 | No changes applied")
end

function AIOptimiserTabClass:GetBudgetView()
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	local view={state="unavailable"}
	if trade then
		local ok,value=pcall(trade.AIGetBudgetView,trade,self.build)
		if ok and type(value)=="table" then view=value end
	end
	local result=view.result or (view.history and view.history.data)
	if self.budgetResult~=result then
		self.budgetResult=result
		self.budgetIndex,self.budgetEdgeIndex=1,1
	end
	return result,view
end

function AIOptimiserTabClass:MoveBudgetRow(delta)
	local result=self:GetBudgetView()
	if not result then return end
	if self.budgetPage=="marginal" then
		local index=self.budgetEdgeIndex+delta
		if integer(index,1,#result.marginal) then self.budgetEdgeIndex=index end
	else
		local index=self.budgetIndex+delta
		if integer(index,1,#result.rows) then self.budgetIndex=index end
	end
end

local function budgetLabel(result,id)
	if id=="current" then return "Current equipment" end
	local labels={}
	for key in id:gmatch("[^+]+") do labels[#labels+1]=result.labels[key] or key end
	return table.concat(labels," + ")
end

function AIOptimiserTabClass:DrawBudget(x,y,width)
	local result,view=self:GetBudgetView()
	if not result then
		local messages={not_evaluated="No budget result in this session.",stale="Budget result outdated.",
			failed="Latest budget evaluation failed.",unavailable="Budget evidence unavailable."}
		drawWrapped(x,y+34,width,"^7"..(messages[view.state] or messages.unavailable))
		drawWrapped(x,y+80,width,"^7A fresh guarded offline budget request is required. No trade or equipment actions here.")
		return
	end
	local historical=view.state~="current"
	DrawString(x,y+34,"LEFT",14,"VAR",historical and "^xFFD080Historical only - fresh evaluation required" or "^2Current native offline budget scenarios")
	DrawString(x,y+52,"LEFT",14,"VAR","^7"..fitText("Evaluated ceiling: "..result.maxChaos.."c | Prices unverified",width))
	DrawString(x,y+70,"LEFT",14,"VAR","^8"..fitText(historical and ("Current: "..view.state.." | "..(view.historyMatch and "Selected metrics match only" or "Baseline changed or unavailable")) or ("Request: "..result.id),width))
	local offset=y+92
	local rows={}
	local status
	if self.budgetPage=="marginal" then
		local e=result.marginal[self.budgetEdgeIndex]
		if not e then drawWrapped(x,offset,width,"^8No marginal additions returned."); return end
		DrawString(x,offset,"LEFT",14,"VAR","^7"..fitText("Edge "..self.budgetEdgeIndex.."/"..#result.marginal..": "..e.from.." -> "..e.to,width))
		DrawString(x,offset+17,"LEFT",14,"VAR","^7"..fitText("Add: "..budgetLabel(result,e.added),width))
		offset=offset+18
		rows={
			{"Added cost / remaining (c)",number(e.cost,"%.6g").." / "..number(e.remaining,"%.6g")},
			{"Marginal weighted gain (pp)",number(e.gain,"%+.3f")},
			{"Marginal gain per chaos (pp/c)",number(e.perChaos,"%+.3f")},
			{"Standalone weighted gain (pp)",number(e.standaloneGain,"%+.3f")},
			{"Interaction (pp)",number(e.interaction,"%+.3f")},
			{"Prior average / change (pp/c)",number(e.priorAverage,"%+.3f").." / "..number(e.efficiencyChange,"%+.3f")},
			{"Native edge validation",e.known~=1 and "^8Unknown" or gate(e.validated)},
		}
		status=e.known~=1 and "^8Marginal evidence unavailable" or e.validated==1
			and "^7Validated endpoints (not a purchase recommendation)" or "^xFFD080Unvalidated marginal comparison"
	else
		local row=result.rows[self.budgetIndex]
		if not row then return end
		DrawString(x,offset,"LEFT",14,"VAR","^7"..fitText("Rank "..row.rank.."/"..#result.rows..": "..budgetLabel(result,row.id),width))
		DrawString(x,offset+17,"LEFT",14,"VAR","^8"..fitText("Scenario: "..row.id.." | "..row.classification:gsub("_"," "),width))
		offset=offset+18
		local s=row.id=="current" and result.reference or row.stats
		rows={
			{"Weighted gain",number(row.gain,"%+.3f%%")},
			{"Cost / remaining (c)",number(row.cost,"%.6g").." / "..number(row.remaining,"%.6g")},
			{"Gain per chaos (pp/c)",number(row.perChaos,"%+.3f")},
			{"Validation / reference",gate(row.validation).." ^7/ "..gate(result.referenceGate)},
		}
		if self.budgetPage=="frontier" then
			local function member(list,id)
				for _,v in ipairs(list) do if v==id then return true end end
				return false
			end
			rows[#rows+1]={"Raw efficiency frontier",member(result.rawFrontier,row.id) and "^7Included" or "^8Not included"}
			rows[#rows+1]={"Validated efficiency frontier",member(result.validatedFrontier,row.id) and "^7Included" or "^8Not included"}
			rows[#rows+1]={"Native top ranked scenario",row.id==result.best and "^7Yes" or "^8No"}
		else
			rows[#rows+1]={"Compatibility / resources",gate(s.AIBudgetCompatibilityMet).." ^7/ "..gate(s.AIBudgetResourceMet)}
			rows[#rows+1]={"DPS (reference / scenario)",number(result.reference.CombinedDPS).." / "..number(s.CombinedDPS)}
			rows[#rows+1]={"EHP (reference / scenario)",number(result.reference.TotalEHP).." / "..number(s.TotalEHP)}
			rows[#rows+1]={"Life (reference / scenario)",number(result.reference.Life).." / "..number(s.Life)}
		end
		status=row.id=="current" and "^7Reference allocation"
			or (result.eligible and result.eligible[row.id]) and "^2Validated offline scenario"
			or "^xFFD080Not a validated improvement"
	end
	for i,pair in ipairs(rows) do drawRow(x,offset+i*17,width,pair[1],pair[2]) end
	offset=offset+(#rows+1)*17
	DrawString(x,offset,"LEFT",14,"VAR",historical and "^xFFD080No current recommendation" or status)
	DrawString(x,offset+18,"LEFT",14,"VAR","^8"..(historical and "Previous preservation " or "Preservation ")..number(result.preservation).."/7 | No currency spent")
end

function AIOptimiserTabClass:GetReferenceView()
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if trade then
		local ok,v=pcall(trade.AIGetReferenceView,trade,self.build)
		if ok and type(v)=="table" then return v end
	end
	return {state="unavailable"}
end
function AIOptimiserTabClass:ReferenceBrowse()
	if not self.referenceWindowsFixture.ok then return end
	local picker=require("Modules.AIReferenceWindowsPicker")
	local path,reason=picker.pick(main.buildPath)
	if path then
		self.controls.reference_path:SetText(path,true)
		return
	end
	if reason=="cancelled" then return end
	if reason=="cwd" then
		main:OpenMessagePopup("Reference browse","Windows could not restore PoB's working directory. Close PoB normally and reopen before importing.")
	elseif reason=="path" then
		main:OpenMessagePopup("Reference browse","Choose a local drive XML file. Network paths and unsupported filenames are not accepted.")
	elseif self.referenceBrowserFixture.ok then
		self:ReferenceFolderBrowse()
	else
		main:OpenMessagePopup("Reference browse","Windows dialog unavailable. Enter the full XML path manually.")
	end
end
function AIOptimiserTabClass:ReferenceFolderBrowse()
	if not self.referenceBrowserFixture.ok then return end
	local browser=require("Modules.AIReferenceBrowser")
	local controls={}
	local popupWidth=math.min(592,math.max(420,self.width-24))
	local current,notice
	local function reload(path)
		current=nil
		local result,reason=browser.list(path,NewFileSearch)
		controls.entries:ResetSearch()
		if result then
			current=result
			controls.directory:SetText(result.directory)
			local entries={{label="Select a folder or XML file"}}
			for _,entry in ipairs(result.entries) do entries[#entries+1]=entry end
			controls.entries:SetList(entries)
			notice=result.limited and "Listing limited: refine the folder." or
				(#result.entries==0 and "No matching entries, or folder unavailable." or "Select a folder or XML file.")
		else
			controls.entries:SetList({{label="No entries"}})
			notice=reason=="path" and "Enter an absolute drive folder path." or "Folder listing unavailable."
		end
		controls.entries.selIndex=1
	end
	local function selected()
		if not current or browser.directory(controls.directory.buf)~=current.directory then return nil end
		local row=controls.entries:GetSelValue()
		return row and row.path and row or nil
	end
	controls.directory=new("EditControl"):EditControl({"TOPLEFT",nil,"TOPLEFT"},{20,48,popupWidth-146,workspaceFieldHeight},"",nil,"%c",4096)
	controls.go=workspaceButton({"TOPLEFT",nil,"TOPLEFT"},{popupWidth-116,45,96,26},"Go",function() reload(controls.directory.buf) end)
	controls.up=workspaceButton({"TOPLEFT",nil,"TOPLEFT"},{20,86,110,26},"Up",function()
		local parent=browser.parent(controls.directory.buf)
		if parent then reload(parent) end
	end)
	controls.up.enabled=function() return browser.parent(controls.directory.buf)~=nil end
	controls.builds=workspaceButton({"TOPLEFT",nil,"TOPLEFT"},{140,86,140,26},"PoB Builds",function() reload(main.buildPath) end)
	controls.entries=new("DropDownControl"):DropDownControl({"TOPLEFT",nil,"TOPLEFT"},{20,126,popupWidth-40,workspaceFieldHeight},
		{{label="No entries"}},function() end)
	controls.entries.enabled=function() return current~=nil and browser.directory(controls.directory.buf)==current.directory end
	controls.notice=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,164,0,16},function()
		if current and browser.directory(controls.directory.buf)~=current.directory then return "Click Go to list the entered folder." end
		return notice or "Folder listing unavailable."
	end)
	controls.help=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,22,0,16},"Select a saved XML file; import separately.")
	controls.choose=workspaceButton({"TOPLEFT",nil,"TOPLEFT"},{20,202,164,26},function()
		local row=selected()
		return row and row.folder and "Open folder" or "Select XML"
	end,function()
		local row=selected()
		if not row then return end
		if row.folder then reload(row.path); return end
		self.controls.reference_path:SetText(row.path,true)
		main:ClosePopup()
	end)
	controls.choose.enabled=function() return selected()~=nil end
	controls.cancel=workspaceButton({"TOPLEFT",nil,"TOPLEFT"},{194,202,112,26},"Cancel",function() main:ClosePopup() end)
	-- Start at the configured Builds directory, never load or inspect a file.
	controls.directory:SetText(type(main.buildPath)=="string" and main.buildPath or "")
	reload(controls.directory.buf)
	main:OpenPopup(popupWidth,248,"Choose reference XML",controls,nil,nil,"cancel")
end
-- Only a successful guarded capture for this exact draft can display Loaded.
-- Verification describes the last check, not continuous on-disk monitoring.
local function referenceLoadState(view,draft,imported,notice)
	if type(view)~="table" then return "unavailable" end
	if imported and imported==draft and view.level~=nil and view.categories==7
		and (view.state=="captured" or view.state=="verified") and notice==view.state then
		return view.state=="verified" and "verified" or "loaded"
	end
	if imported and imported~=draft then return draft~="" and "selected" or "empty" end
	local state=notice or view.state
	if state=="unavailable" then return "unavailable" end
	if state~="not_captured" and state~="captured" and state~="verified" then return "failed" end
	return draft~="" and "selected" or "empty"
end
function AIOptimiserTabClass:RevokeReferenceTargets()
	self.referenceRestorePreview=nil;self.referenceRestoreApproval=nil
	if not self.referenceRestoringPath then pcall(require("Modules.AIReferencePersistence").clear) end
	self.referenceContribution=nil;self.referenceContributionPage=false;self.referenceCompensationPage=false;self.referenceMarketPage=false
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if trade then trade:AIRevokeReferenceTargets(true) end
end
function AIOptimiserTabClass:ApproveReferenceTargets()
	if not self.referenceTargetFixture.ok or self.referenceImportedPath~=self.controls.reference_path.buf
		or self:GetReferenceView().targets~="ready" then return end
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if trade then
		local ok,why=pcall(trade.AIApproveReferenceTargets,trade,self.build,self.controls.reference_path.buf)
		if not ok then self:RevokeReferenceTargets()
		elseif why=="approved" and self.referencePersistenceFixture.ok and trade.aiReplicationReference then
			local persistence=require("Modules.AIReferencePersistence")
			local aok,approval=pcall(persistence.approval,trade.aiReplicationTargets,os.getenv("POB_AI_REFERENCE_ENGINE"),os.getenv("POB_AI_REFERENCE_COMMIT"))
			local saved,res=pcall(persistence.save,trade.aiReplicationReference,trade.aiReplicationNormalisationState=="ready",aok and approval or nil)
			self.referenceRestoreApproval=nil
			self.referencePersistenceNotice=saved and res and approval and "Explicit approval remembered for this engine and exact target."
				or "Approval is session-only; durable identity unavailable."
		end
	end
end
function AIOptimiserTabClass:ReferenceAction(action)
	self.referenceRestorePreview=nil;self.referenceRestoreApproval=nil
	self.referenceRestoreAttempted=true
	if action=="capture" and not self.referenceRestoreExpected then pcall(require("Modules.AIReferencePersistence").clear) end
	if action=="clear" then
		self.referenceRestoreExpected=nil;self.referenceRestorePreview=nil
		local ok,res=pcall(require("Modules.AIReferencePersistence").clear)
		self.referencePersistenceNotice=ok and res and "Remembered reference cleared." or "Remembered reference could not be cleared."
	end
	self.referenceContribution=nil;self.referenceContributionPage=false;self.referenceCompensationPage=false;self.referenceMarketPage=false
	if not self.referenceFixture.ok and action~="clear" then return end
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if not trade then
		self.referenceNotice="unavailable"
		self.referenceImportedPath=nil
		if action=="clear" then self.controls.reference_path:SetText("") end
		return
	end
	local ok,result=pcall(trade.AIReferenceAction,trade,self.build,action,self.controls.reference_path.buf)
	self.referenceNotice=ok and result or "unavailable"
	if action=="capture" then
		self.referenceImportedPath=nil
		if ok and result=="captured" then
			-- Re-read the exact captured file using the existing guarded verification.
			-- Future native evaluators must repeat this immediately before use.
			local verified,why=pcall(trade.AIReferenceAction,trade,self.build,"verify",self.controls.reference_path.buf)
			self.referenceNotice=verified and why or "unavailable"
			if verified and why=="verified" then
				local expected=self.referenceRestoreExpected
				self.referenceRestoreExpected=nil
				local persistence=require("Modules.AIReferencePersistence")
				if expected and not persistence.matches(expected,trade.aiReplicationReference) then
					self.referenceRestorePreview=nil
					pcall(trade.AIReferenceAction,trade,self.build,"clear",self.controls.reference_path.buf)
					self.referenceNotice="changed";return
				end
				self.referenceImportedPath=self.controls.reference_path.buf
				if self.referencePersistenceFixture.ok then
					local saved,res=pcall(persistence.save,trade.aiReplicationReference,expected and expected.preview or false,expected and expected.approval or nil)
					self.referencePersistenceNotice=saved and res and "Reference selection remembered locally." or "Reference selection could not be remembered."
				end
				pcall(trade.AIStartReferenceCalculation,trade,self.build)
			end
		end
	elseif action=="verify" and (not ok or result~="verified") then
		self.referenceImportedPath=nil
	elseif action=="clear" then
		self.referenceImportedPath=nil
		self.controls.reference_path:SetText("")
	end
end
-- Restore only the previously imported exact file, through the ordinary guards.
-- A previously explicit approval may be restored only after exact cached evidence and the ordinary guarded target validation.
function AIOptimiserTabClass:RestoreRememberedReference()
	if self.referenceRestoreAttempted or not self.referencePersistenceFixture.ok then return end
	if self.controls.reference_path.buf~="" then self.referenceRestoreAttempted=true;return end
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if not trade or self.build.buildFlag or trade.aiBridgeBusy or not self.build.calcsTab or not self.build.calcsTab.mainOutput
		or (trade.tradeQueryGenerator and trade.tradeQueryGenerator.calcContext and trade.tradeQueryGenerator.calcContext.co) then return end
	self.referenceRestoreAttempted=true
	local persistence=require("Modules.AIReferencePersistence")
	local ok,saved=pcall(persistence.load)
	if not ok or not saved then return end
	local valid,snapshot=pcall(require("Modules.AIReferenceReplication").capture,saved.path,self.build.dbFileName,liveTargetVersion,treeVersions)
	if not valid or not persistence.matches(saved,snapshot) then
		self.referencePersistenceNotice="Remembered reference unavailable or changed; import explicitly."
		return
	end
	self.referenceRestoringPath=true
	self.controls.reference_path:SetText(saved.path)
	self.referenceRestoringPath=nil
	self.referenceRestoreExpected=saved
	self:ReferenceAction("capture")
	self.referenceRestoreExpected=nil
	if self.referenceImportedPath==saved.path then
		self.referenceRestorePreview=saved.preview
		if saved.approval then self.referenceRestoreApproval=saved end
	end
end
function AIOptimiserTabClass:RestoreReferencePreview(view)
	if not self.referenceRestorePreview then return end
	if self.referenceImportedPath~=self.controls.reference_path.buf or view.state~="verified" then
		self.referenceRestorePreview=nil;return
	end
	if view.probeState~="calculated" then return end
	self.referenceRestorePreview=nil
	if view.normalisation and view.normalisation.eligible and self.referenceNormalisationFixture.ok then
		local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
		if trade then pcall(trade.AIStartReferenceNormalisation,trade,self.build,self.referenceImportedPath) end
	end
end
function AIOptimiserTabClass:RestoreReferenceApproval(view)
	local remembered=self.referenceRestoreApproval
	if not remembered then return end
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if not trade or self.build.buildFlag or trade.aiBridgeBusy
		or (trade.tradeQueryGenerator and trade.tradeQueryGenerator.calcContext and trade.tradeQueryGenerator.calcContext.co) then return end
	local terminal=view.state~="verified" or self.referenceImportedPath~=self.controls.reference_path.buf
		or remembered.approval.engine~=os.getenv("POB_AI_REFERENCE_ENGINE")
		or (view.probeState~="calculating" and view.probeState~="calculated")
	if not terminal and view.probeState~="calculated" then return end
	if not terminal and remembered.preview then
		local n=view.normalisation
		if self.referenceRestorePreview or (n and (n.state=="not_started" or n.state=="calculating")) then return end
		terminal=not n or n.state~="ready"
	end
	self.referenceRestoreApproval=nil
	if not terminal and view.targets=="ready" and self.referenceTargetFixture.ok then
		local ok,status=pcall(trade.AIApproveReferenceTargets,trade,self.build,self.referenceImportedPath,remembered)
		if ok and status=="approved" then
			self.referencePersistenceNotice="Previous explicit target approval restored; exact evidence verified."
			self.referenceApprovalRestored=true
			return
		end
	end
	self.referenceApprovalRestored=nil
	if trade.aiReplicationReference and trade.aiReplicationReferenceState=="verified" then
		pcall(require("Modules.AIReferencePersistence").save,trade.aiReplicationReference,remembered.preview)
	else pcall(require("Modules.AIReferencePersistence").clear) end
	self.referencePersistenceNotice="Saved approval no longer valid; verify and Set targets."
end
-- Read-only reference analysis: never pass a live build to the calculator.
-- All native work goes through the same private session channel as import.
function AIOptimiserTabClass:ReferenceContributionContext()
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	local t=trade and trade.aiReplicationTargets
	local saved=trade and trade.aiReplicationReference
	if not t or not saved or trade.aiReplicationTargetState~="approved" or trade.aiReplicationReferenceState~="verified"
		or self.referenceImportedPath~=self.controls.reference_path.buf or saved.path~=self.referenceImportedPath
		or t.sourceCommit~=os.getenv("POB_AI_REFERENCE_COMMIT") then return nil end
	if self.build.buildFlag or trade.aiBridgeBusy
		or (trade.tradeQueryGenerator and trade.tradeQueryGenerator.calcContext and trade.tradeQueryGenerator.calcContext.co) then return nil,"busy" end
	local ref=require("Modules.AIReferenceReplication")
	local current=ref.verify(saved,self.build.dbFileName,liveTargetVersion,treeVersions)
	if not current then return nil end
	local hash=require("sha2").sha256
	if hash(current.raw)~=(t.referenceInputSHA256 or t.inputSHA256) then return nil end
	local snapshot,metrics=current,trade.aiReplicationProbeMetrics
	if t.normalisation then
		local preview=trade.aiReplicationNormalisation
		if not preview or preview.originalHash~=hash(current.raw) or preview.candidateHash~=t.inputSHA256 then return nil end
		snapshot,metrics=preview.snapshot,trade.aiReplicationNormalisationMetrics
	end
	if not snapshot or not metrics or hash(snapshot.raw)~=t.inputSHA256 then return nil end
	return t,snapshot,metrics
end

-- Explicit one-click development validation. The isolated worker, reference
-- verification, native receipts and target gates are unchanged.
function AIOptimiserTabClass:SelectReferencePage(id)
	if not referenceWorkspace.actions[id] then return end
	self.referencePage=id
	local c=self.controls.reference_view
	c:SelByValue(id,"id")
	local a=self.controls.reference_action
	a:ResetSearch();a:SetList(referenceWorkspace.actionList(id));a.selIndex=1
	self.controls.reference_scroll:SetOffset(0)
	local run=self.referenceContribution
	if id=="market" and run and run.state=="complete" and not run.validation and not run.marketView then
		self:OpenReferenceMarket() -- local inventory only; no trade dispatch
	end
end
function AIOptimiserTabClass:ReferenceWorkspaceActionEnabled()
	if not self.referenceWorkspaceFixture.ok then return false end
	local run=self.referenceContribution
	if run and run.validation then return false end
	local entry=self.controls.reference_action:GetSelValue()
	local id=entry and entry.id
	local allowed=false
	for _,v in ipairs(referenceWorkspace.actions[self.referencePage] or {}) do if id==v.id then allowed=true end end
	if not allowed then return false end
	local key=id=="scope" and "market" or id=="dependencies" and "modifiers" or id
	local control=self.controls["reference_"..key]
	if not control or not control:IsEnabled() then return false end
	if id=="dependencies" then
		local m=run and run.modifiers
		return m and m.state=="complete" and not m.compoundRows
			and require("Modules.AIReferenceModifiers").summary(m).pending==0
	end
	if id=="modifiers" and run and run.modifiers and run.modifiers.state=="complete"
		and require("Modules.AIReferenceModifiers").summary(run.modifiers).pending==0 then return false end
	return true
end
function AIOptimiserTabClass:ApplyReferenceWorkspaceAction()
	if not self:ReferenceWorkspaceActionEnabled() then return end
	local id=self.controls.reference_action:GetSelValue().id
	local run=self.referenceContribution
	if id=="scope" then self:ReferenceMarketScope()
	elseif id=="dependencies" or id=="modifiers" then
		run.modifierPage=run.modifiers~=nil
		self:OpenReferenceModifiers()
		self:SelectReferencePage(id=="dependencies" and "dependencies" or "modifiers")
	elseif id=="alternatives" then
		run.alternativePage=false;self:OpenReferenceAlternatives();self:SelectReferencePage("alternatives")
	elseif id=="contribution" then
		self:OpenReferenceContribution();self:SelectReferencePage("equipment")
	else
		-- Explicit click and the original control's enabled predicate are
		-- required; selecting or scrolling a menu never executes an action.
		local control=self.controls["reference_"..id]
		control.onClick()
		if id=="search" then self:SelectReferencePage(run.searchPage and "search" or "market") end
	end
end
function AIOptimiserTabClass:StartReferenceValidation()
	if not self.controls.reference_validation.enabled() then return end
	local prior=self.referenceContribution
	if prior and prior.validation then
		-- Leave the completed suite in memory; normal experiment pages remain usable.
		prior.validationResult=prior.validation;prior.validation=nil
		return
	end
	local ok,target,snapshot,metrics=pcall(self.ReferenceContributionContext,self)
	if not ok or not target then return end
	local made,run=pcall(require("Modules.AIReferenceContribution").start,snapshot,target,metrics,liveTargetVersion,treeVersions,require("Modules.AIReferenceReplacement").nativeControl)
	if not made then return end
	local valid,suite=pcall(require("Modules.AIReferenceValidation").start,run)
	if not valid then return end
	run.validation=suite;self.referenceContribution=run;self.referenceValidationUsed=true
	self.referenceContributionPage=true;self.referenceCompensationPage=false;self.referenceMarketPage=false
end
function AIOptimiserTabClass:DrawReferenceValidation(x,y,width,run)
	local v=run.validation or run.validationResult
	drawWrapped(x,y+108,width,"Automated native validation. Keep the AI Optimiser tab open; you can browse its result views. No saved-build changes or market requests.")
	drawRow(x,y+166,width,"Validation stage",v.stage)
	drawRow(x,y+176,width,"Local progress report",v.progressPublished and "Available" or "Not published yet")
	drawRow(x,y+186,width,"Equipment experiments",number(#run.results).."/"..number(#run.candidates))
	local mod=run.modifiers
	if mod then
		local s=require("Modules.AIReferenceModifiers").summary(mod)
		drawRow(x,y+206,width,"Modifier inventory / measured / pending",number(s.total).." / "..number(s.measured).." / "..number(s.pending))
		drawRow(x,y+226,width,"Compound scenarios",number(#(mod.compoundRows or {})))
	end
	local alt=run.alternatives
	if alt then drawRow(x,y+246,width,"Catalogue alternatives",number(#alt.results).."/"..number(#alt.candidates)) end
	local variants=run.validationVariants
	if variants then drawRow(x,y+266,width,"Related item variants",number(#variants.results).."/"..number(#variants.candidates)) end
	if v.stage=="complete" or v.stage=="blocked" then
		drawWrapped(x,y+306,width,v.published and "Final report saved to the private session; retrieve with the validation CLI." or "Final report unavailable; do not infer validation success.")
		if v.reason then drawRow(x,y+346,width,"Stop reason",v.reason) end
	else drawWrapped(x,y+306,width,"Automatically scheduling native experiments; exact-cache hits are reused. The validation CLI can retrieve current progress.") end
end
function AIOptimiserTabClass:OpenReferenceContribution()
	self.referenceContributionPage=true;self.referenceCompensationPage=false;self.referenceMarketPage=false
	if not self.referenceContributionFixture.ok then return end
	local ok,target,snapshot,metrics=pcall(self.ReferenceContributionContext,self)
	if not ok or not target then self.referenceContribution=nil;return end
	local prior=self.referenceContribution
	if prior and prior.target==target and prior.state~="blocked" then return end
	local made,run=pcall(require("Modules.AIReferenceContribution").start,snapshot,target,metrics,liveTargetVersion,treeVersions,require("Modules.AIReferenceReplacement").nativeControl)
	self.referenceContribution=made and run or nil
end
-- Discover acquisition requirements from the approved exact snapshot. Currency
-- collection is a separate, explicitly confirmed local session action.
function AIOptimiserTabClass:OpenReferenceMarket()
	local run=self.referenceContribution
	if not self.referenceMarketFixture.ok or not run or run.state~="complete" then return end
	local ok,t,snapshot=pcall(self.ReferenceContributionContext,self)
	if not ok or t~=run.target then return end
	local market=require("Modules.AIReferenceMarket")
	local league=self.replicationPreferences and self.replicationPreferences.league
	local context=run.marketContext
	if context and context.league~=league then context=nil;run.marketContext=nil;run.marketReceipt=nil end
	local valid,result
	if context and run.marketReceipt then
		valid,result=pcall(market.currencyPlan,run,snapshot,context,run.marketReceipt,os.time())
		if not valid then run.marketReceipt=nil;valid,result=pcall(market.plan,run,snapshot,context,nil,nil,os.time()) end
	elseif context then valid,result=pcall(market.plan,run,snapshot,context,nil,nil,os.time())
	else valid,result=pcall(market.inspect,run,snapshot,os.time()) end
	run.marketView=valid and result or nil
	run.economyHint=nil;run.economyNextPoll=nil
	self.referenceCompensationPage=false;self.referenceMarketPage=true;run.alternativePage=false;run.modifierPage=false;run.searchPage=false
end
function AIOptimiserTabClass:OpenReferenceAlternatives()
	local run=self.referenceContribution
	if not self.referenceAlternativesFixture.ok or not run or run.state~="complete" or run.marketJob
		or (run.modifiers and (run.modifiers.state=="ready" or run.modifiers.state=="calculating")) then return end
	local ok,target,snapshot=pcall(self.ReferenceContributionContext,self)
	if not ok or target~=run.target then return end
	if run.alternativePage then run.alternativePage=false;return end
	run.modifierPage=false;run.alternativePage=true;run.searchPage=false
	if run.alternatives and run.alternatives.modifierRequirements==run.modifierRequirements then return end
	local made,alternatives=pcall(require("Modules.AIReferenceAlternatives").nativeStart,snapshot,run,liveTargetVersion,treeVersions)
	run.alternatives=made and alternatives or nil
end
function AIOptimiserTabClass:DrawReferenceAlternatives(x,y,width,run)
	drawWrapped(x,y+108,width,"Local catalogue hypotheses; whole-build native evaluation. Prices, patch availability, item legality and sustained uptime are unverified.")
	local alt=run.alternatives
	if not alt then drawWrapped(x,y+166,width,"Catalogue discovery unavailable; no candidates evaluated.");return end
	local summary=require("Modules.AIReferenceAlternatives").summary(alt)
	drawRow(x,y+166,width,"Candidate evaluations",number(#alt.results).."/"..number(#alt.candidates).." | "..alt.state)
	drawRow(x,y+186,width,"Measured / both floors met / unavailable",number(summary.measured).." / "..number(summary.configuredEquivalent).." / "..number(summary.unavailable))
	drawRow(x,y+206,width,"Approved minimum DPS / EHP",string.format("%.2f / %.2f",alt.target.minimumDPS,alt.target.minimumEHP))
	drawRow(x,y+226,width,"Paired groups deferred",number(alt.pairedGroupsDeferred).." | joint evaluation required")
	drawWrapped(x,y+246,width,"No purchases, recommendations or savings confirmed. One catalogue hypothesis per independent slot; price unknown.")
	for i,c in ipairs(alt.candidates) do
		local yy=y+286+(i-1)*36
		local r=alt.results[i]
		local status=r and r.status or (i==alt.index and alt.state=="calculating" and "Calculating" or "Pending")
		if r and r.dps then status=string.format("DPS %+.2f%% / EHP %+.2f%% | %s",r.dpsPct,r.ehpPct,r.status) end
		drawRow(x,yy,width,(c.changes and "Ring pair" or c.slot).." | "..c.catalogueName,status)
		local e=c.mechanicalEvidence
		local detail=c.catalogueBase..(c.changes and " | atomic pair" or "")..(e and (" | native overlap "..number(e.matched).."/"..number(e.required).." | critical missing "..number(e.criticalMissing or 0).." | compound "..number(e.compoundMatched or 0)) or (" | role keyword matches "..number(c.roleMatches))).." | price unknown"
		if r and r.diagnostic then detail=detail.." | "..r.diagnostic end
		referenceText(x+8,yy+15,"LEFT",12,"VAR","^8"..fitText(detail,width-12))
	end
end
function AIOptimiserTabClass:OpenReferenceModifiers()
	local run=self.referenceContribution
	if not self.referenceModifierFixture.ok or not run or run.state~="complete" or run.marketJob
		or (run.alternatives and (run.alternatives.state=="ready" or run.alternatives.state=="calculating")) then return end
	local ok,target,snapshot=pcall(self.ReferenceContributionContext,self)
	if not ok or target~=run.target then return end
	local module=require("Modules.AIReferenceModifiers")
	local prior=run.modifierPage
	run.alternativePage=false;run.modifierPage=true;run.searchPage=false
	if not run.modifiers then
		local made,modifiers=pcall(module.nativeStart,snapshot,run,liveTargetVersion,treeVersions)
		run.modifiers=made and modifiers or nil
	elseif prior and run.modifiers.state=="complete" and module.summary(run.modifiers).pending>0 then
		local made=pcall(module.nativeNext,run.modifiers,snapshot,liveTargetVersion,treeVersions)
		if not made then run.modifiers.state="blocked" end
	elseif prior and run.modifiers.state=="complete" and not run.modifiers.compoundRows then
		local made=pcall(module.nativeCompounds,run.modifiers,snapshot,liveTargetVersion,treeVersions)
		if not made then run.modifiers.state="blocked"
		elseif run.modifiers.state=="complete" then run.modifierRequirements=module.requirements(run.modifiers) end
	elseif prior and run.modifiers.state=="complete" then
		local rows=module.deferred(run.modifiers)
		local page=math.max(1,math.floor((self.height-370)/28))
		local offset=(run.modifiers.reviewOffset or 0)
		run.modifiers.reviewOffset=offset==0 and 1 or (offset+page>#rows and 0 or offset+page)
	end
end
function AIOptimiserTabClass:DrawReferenceModifiers(x,y,width,run)
	drawWrapped(x,y+108,width,"Modifier-line counterfactuals only: exact saved roll data retained. No legal replacement, price, or sustained uptime inferred.")
	local mod=run.modifiers
	if not mod then drawWrapped(x,y+166,width,"Modifier inventory unavailable; no experiment dispatched.");return end
	local summary=require("Modules.AIReferenceModifiers").summary(mod)
	drawRow(x,y+166,width,mod.compoundActive and "Dependency experiments" or "Current batch",number(#mod.results).."/"..number(#mod.candidates).." | "..mod.state)
	drawRow(x,y+186,width,"Inventory / measured / deferred",number(summary.total).." / "..number(summary.measured).." / "..number(summary.deferred))
	drawRow(x,y+206,width,"Preserve or compensate / review / pending",number(summary.requirePreservation).." / "..number(summary.review).." / "..number(summary.pending))
	drawRow(x,y+226,width,"Unavailable items / verified zero DPS",number(summary.unavailableItems).." / "..number(summary.zeroDPS))
	drawWrapped(x,y+246,width,"Each row is a native line, not necessarily an affix. Linked dependencies and unmeasured effects require further testing.")
	if (mod.reviewOffset or 0)>0 then
		local rows=require("Modules.AIReferenceModifiers").deferred(mod)
		drawRow(x,y+266,width,"Unresolved rows",number(#rows).." | no unsupported edits")
		for i=mod.reviewOffset,#rows do
			local yy=y+286+(i-mod.reviewOffset)*28
			local row=rows[i]
			local special=require("Modules.AIReferenceModifiers").structural(row.line)
			drawRow(x,yy,width,row.slot.." | "..row.kind,special or (row.state=="evaluated" and "unmeasured" or row.state))
			local detail=row.line..(row.result and row.result.diagnostic and (" | "..row.result.diagnostic) or "")
			referenceText(x+8,yy+14,"LEFT",12,"VAR","^8"..fitText(detail,width-12))
		end
		return
	end
	if mod.compoundActive then
		for i,row in ipairs(mod.compoundRows) do
			local yy=y+286+(i-1)*28
			local r=row.result
			local status=row.requirement and row.requirement.classification or row.state
			if r and r.dps then status=string.format("DPS %+.2f%% / EHP %+.2f%% | %s",r.dpsPct,r.ehpPct,status) end
			drawRow(x,yy,width,row.line,status)
			local detail=number(#row.members).." isolated member(s) | "..(r and r.diagnostic or "native joint scenario")
			referenceText(x+8,yy+14,"LEFT",12,"VAR","^8"..fitText(detail,width-12))
		end
		return
	end
	for i,c in ipairs(mod.candidates) do
		local yy=y+286+(i-1)*28
		local row=mod.rows[c.rowIndex]
		local r=row.result
		local status=row.requirement and row.requirement.classification or (i==mod.index and mod.state=="calculating" and "Calculating" or "Pending")
		if r and r.dps then status=string.format("DPS %+.2f%% / EHP %+.2f%% | %s",r.dpsPct,r.ehpPct,status) end
		drawRow(x,yy,width,row.slot.." | "..row.kind,status)
		local text=row.line.." | "..table.concat(row.hints,", ")
		if r and r.diagnostic then text=text.." | "..r.diagnostic end
		referenceText(x+8,yy+14,"LEFT",12,"VAR","^8"..fitText(text,width-12))
	end
end
function AIOptimiserTabClass:ReferenceMarketScope()
	local run=self.referenceContribution
	if not run or run.state~="complete" or not self.referenceMarketFixture.ok then return end
	local league=self.replicationPreferences and self.replicationPreferences.league
	if not league or league=="" then run.marketNotice="Select the replication league in Settings first.";return end
	local controls={}
	local previous=run.marketContext
	local notice="Planning only; no network permission."
	controls.league=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,18,0,16},"Replication league: "..league)
	controls.realmLabel=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,48,0,16},"Realm (pc, xbox or sony)")
	controls.realm=new("EditControl"):EditControl({"TOPLEFT",nil,"TOPLEFT"},{260,44,170,workspaceFieldHeight},previous and previous.realm or "pc",nil,"%c",8)
	controls.patchLabel=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,80,0,16},"Market patch (3.x.y; not verified)")
	controls.patch=new("EditControl"):EditControl({"TOPLEFT",nil,"TOPLEFT"},{260,76,170,workspaceFieldHeight},previous and previous.patch or "",nil,"%c",16)
	controls.notice=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,118,0,16},function() return notice end)
	controls.apply=workspaceButton({"TOPLEFT",nil,"TOPLEFT"},{20,151,160,26},"Apply market scope",function()
		local ok,t,snapshot=pcall(self.ReferenceContributionContext,self)
		if not ok or t~=run.target or self.referenceContribution~=run
			or not self.replicationPreferences or self.replicationPreferences.league~=league then
			notice="Reference or league changed; reopen this panel.";return
		end
		local context={league=league,realm=controls.realm.buf,patch=controls.patch.buf}
		local valid,view=pcall(require("Modules.AIReferenceMarket").plan,run,snapshot,context,nil,nil,os.time())
		if not valid then notice="Invalid market scope; no changes applied.";return end
		run.marketContext=context;run.marketView=view;run.marketReceipt=nil;run.economyHint=nil;run.economyNextPoll=nil;run.marketNotice="Market scope selected; retrieval not authorised."
		main:ClosePopup()
	end)
	controls.cancel=workspaceButton({"TOPLEFT",nil,"TOPLEFT"},{190,151,120,26},"Cancel",function() main:ClosePopup() end)
	main:OpenPopup(math.min(660,math.max(450,self.width-24)),200,"Reference market scope",controls,nil,nil,"cancel")
end
function AIOptimiserTabClass:ConfirmReferenceCurrency()
	local channel=require("Modules.AIReferenceCurrencyChannel")
	local run=self.referenceContribution
	if not self.referenceCurrencyFixture.ok or not channel.ready() or not run or run.marketJob or not run.marketContext
		or (run.modifiers and (run.modifiers.state=="ready" or run.modifiers.state=="calculating"))
		or (run.alternatives and (run.alternatives.state=="ready" or run.alternatives.state=="calculating")) then return end
	local context=run.marketContext
	local ok,t,snapshot=pcall(self.ReferenceContributionContext,self)
	if not ok or t~=run.target or run.state~="complete" or not self.replicationPreferences
		or self.replicationPreferences.league~=context.league then return end
	local hour=math.floor(os.time()/3600)*3600-3600
	local controls={}
	local notice="One read-only public currency request."
	controls.info=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,18,0,16},notice)
	controls.privacy=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,40,0,16},"No item or account data transmitted.")
	controls.scope=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,62,0,16},context.league.." / "..context.realm.." / "..context.patch.." (unverified)")
	controls.hour=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,86,0,16},"GGG exchange UTC: "..os.date("!%Y-%m-%d %H:%M",hour))
	controls.error=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,108,0,16},function() return notice end)
	controls.confirm=workspaceButton({"TOPLEFT",nil,"TOPLEFT"},{20,145,170,26},"Authorise one fetch",function()
		local valid,target,current=pcall(self.ReferenceContributionContext,self)
		if not valid or target~=run.target or self.referenceContribution~=run or run.marketContext~=context
			or run.marketJob or (run.modifiers and (run.modifiers.state=="ready" or run.modifiers.state=="calculating"))
			or (run.alternatives and (run.alternatives.state=="ready" or run.alternatives.state=="calculating"))
			or not self.replicationPreferences or self.replicationPreferences.league~=context.league
			or hour~=math.floor(os.time()/3600)*3600-3600 then notice="Scope or hour changed; reopen this dialog.";return end
		local made,view=pcall(require("Modules.AIReferenceMarket").plan,run,current,context,nil,nil,os.time())
		if not made then notice="Approved reference cannot be verified.";return end
		local sent,job,reason=pcall(channel.submit,view.scope,hour,true)
		if not sent or not job then notice="No request queued: "..(sent and (reason or "unavailable") or "unavailable");return end
		run.marketJob=job;run.marketJobContext=context;run.marketReceipt=nil;run.marketView=view
		run.marketNotice="Currency request pending; equipment remains unpriced."
		main:ClosePopup()
	end)
	controls.cancel=workspaceButton({"TOPLEFT",nil,"TOPLEFT"},{205,145,120,26},"Cancel",function() main:ClosePopup() end)
	main:OpenPopup(math.min(760,math.max(450,self.width-24)),195,"Confirm historical currency retrieval",controls,nil,nil,"cancel")
end
function AIOptimiserTabClass:PollReferenceCurrency(run,snapshot)
	local market=require("Modules.AIReferenceMarket")
	local context=run.marketContext
	local job=run.marketJob
	if job then
		local ok,state,receipt,reason=pcall(require("Modules.AIReferenceCurrencyChannel").poll,job)
		if not ok or state~="pending" then
			local same=context and context==run.marketJobContext and self.replicationPreferences and self.replicationPreferences.league==context.league
			run.marketJob=nil;run.marketJobContext=nil
			if same then
				if ok and state=="returned" then
					local valid,view=pcall(market.currencyPlan,run,snapshot,context,receipt,os.time())
					if valid then run.marketReceipt=receipt;run.marketView=view;run.marketNotice="Currency evidence: "..receipt.status
					else run.marketNotice="Currency receipt rejected; no prices accepted." end
				else run.marketNotice="Currency retrieval unavailable: "..(ok and (reason or state) or "unavailable") end
			end
		end
	end
	local receipt=run.marketReceipt
	if receipt and (not context or os.time()<receipt.hour+3600 or os.time()-receipt.hour-3600>10800) then
		run.marketReceipt=nil;run.marketView=nil
		if context then
			local valid,view=pcall(market.plan,run,snapshot,context,nil,nil,os.time())
			run.marketView=valid and view or nil
		end
		run.marketNotice="Currency evidence expired; fresh approval required."
	end
end
function AIOptimiserTabClass:PollReferenceEconomy(run,view,league)
	local scope=view.scope
	if not self.referenceEconomyFixture.ok or not scope or scope.league~=league or scope.realm~="pc" then
		run.economyHint=nil;run.economyScope=nil;run.economyNextPoll=nil;run.acquisitionBatch=nil;return nil
	end
	local now=os.time()
	if run.economyScope~=scope or not run.economyNextPoll or GetTime()>=run.economyNextPoll
		or (run.economyHint and run.economyHint.viewIdentity~=view) then
		run.economyScope=scope;run.economyNextPoll=GetTime()+30000;run.economyHint=nil;run.acquisitionBatch=nil
		if self.referenceAcquisitionFixture.ok then
			local valid,batch=pcall(require("Modules.AIReferenceAcquisition").read)
			if valid then run.acquisitionBatch=batch else run.acquisitionBatch=false end
		end
		local adapter=require("Modules.AIReferenceEconomy")
		local ok,data=pcall(adapter.read)
		if ok and data then
			local valid,hints=pcall(adapter.plan,view,data,now)
			if valid then run.economyHint=hints end
		end
	end
	local hint=run.economyHint
	if hint and (now<hint.validatedAt or now-hint.validatedAt>1800) then run.economyHint=nil end
	return run.economyHint
end
function AIOptimiserTabClass:OpenReferenceSearch()
	local run=self.referenceContribution
	if not self.referenceSearchFixture.ok or not run or not run.marketView or not run.marketView.scope
		or not run.modifierRequirements or run.marketJob then return end
	local ok,target=pcall(self.ReferenceContributionContext,self)
	if not ok or target~=run.target then return end
	local scope=run.marketView.scope
	local league=self.replicationPreferences and self.replicationPreferences.league
	if scope.league~=league then return end
	local module=require("Modules.AIReferenceSearch")
	if run.searchPage and run.searchPlan and run.searchView==run.marketView and run.searchRequirements==run.modifierRequirements then
		run.searchIndex=run.searchIndex+1
		if run.searchIndex<=#run.searchRows then return end
		run.searchPage=false;return
	end
	run.searchPage=true;run.modifierPage=false;run.alternativePage=false
	run.searchPlan=nil;run.searchRows={};run.searchIndex=1;run.searchHistory=nil;run.searchContext=nil
	local made,plan=pcall(module.nativePlan,run.marketView,run.modifierRequirements)
	if not made then return end
	run.searchPlan=plan;run.searchView=run.marketView;run.searchRequirements=run.modifierRequirements
	for _,g in ipairs(plan.groups) do for _,q in ipairs(g.items) do
		run.searchRows[#run.searchRows+1]=q
	end end
	local now=os.time()
	local read,batch=pcall(module.read)
	if read and batch then
		local valid,h=pcall(module.priceResearch,plan,batch,now)
		if valid then run.searchHistory=h;run.searchHistoryAt=now else plan.historyStatus="rejected" end
	end
	local read2,data=pcall(require("Modules.AIReferenceEconomy").read)
	if read2 and data then
		local valid,h=pcall(module.variantContext,plan,data,now)
		if valid then run.searchContext=h end
	end
end
function AIOptimiserTabClass:DrawReferenceSearch(x,y,width,run)
	local plan=run.searchPlan
	local league=self.replicationPreferences and self.replicationPreferences.league
	drawWrapped(x,y+108,width,"Local search intents only. Stat IDs provisional; live provider not connected. No listing retrieval or recommendation.")
	if not plan or run.searchView~=run.marketView or run.searchRequirements~=run.modifierRequirements
		or not plan.scope or plan.scope.league~=league then
		drawWrapped(x,y+166,width,"Search plan unavailable or scope changed. Return to market results and reopen.");return
	end
	local q=run.searchRows[run.searchIndex]
	if not q then return end
	local now=os.time()
	local h=run.searchHistory
	local c=run.searchContext
	if h and (now<run.searchHistoryAt or now-run.searchHistoryAt>1800) then h=nil end
	if c and (not c.validatedAt or now<c.validatedAt or now-c.validatedAt>1800) then c=nil end
	drawRow(x,y+166,width,"Equipment search plan",number(run.searchIndex).."/"..number(#run.searchRows).." | "..q.slot.." | "..(q.name or q.base))
	drawRow(x,y+186,width,"Required / mapped (provisional) / critical",number(plan.filters).." / "..number(plan.mapped).." / "..number(plan.critical))
	local count,cheap=0,nil
	if h and now<h.leagueEnd then for _,o in ipairs(h.opportunities) do
		if o.slot==q.slot and now>=o.observedAt and now-o.observedAt<=1800 then
			count=count+1;if not cheap or o.askingChaos<cheap.askingChaos then cheap=o end
		end
	end end
	drawRow(x,y+206,width,"History / opportunity flags",h and (h.phase.." (manual dates) / "..number(count).." slot flags") or plan.historyStatus)
	drawRow(x,y+226,width,"Related variants / context bands",number(plan.variants).." / "..number(c and c.hinted or 0))
	drawRow(x,y+246,width,"Slot constraints",number(q.compound).." compound | "..number(q.construction).." construction | "..number(q.linked).." linked | "..number(q.conditional).." conditional")
	drawWrapped(x,y+266,width,"Exact fingerprint first; same item relaxed rolls second; functional alternatives third. Critical functions never relaxed; all require native retest.")
	local yy=y+306
	local history=h and h.history[q.fingerprint]
	if history then
		drawRow(x,yy,width,"Manual same-fingerprint history",string.format("%d days | median %.2fc | latest %.2fc",history.days,history.median,history.latest))
		yy=yy+28
	end
	if cheap then
		drawRow(x,yy,width,"Manual price anomaly (unverified)",string.format("%.2fc vs %.2fc peer median",cheap.askingChaos,cheap.peerMedianChaos))
		yy=yy+28
	end
	for _,v in ipairs(q.variants) do
		local e=v.evidence
		local hint=c and c.rows[v]
		local price=hint and string.format("context %.2f-%.2fc",hint.low,hint.high) or "price unknown"
		drawRow(x,yy,width,v.name,v.relation.." | "..price)
		referenceText(x+8,yy+14,"LEFT",12,"VAR","^8"..fitText(e and ("native overlap "..number(e.matched).."/"..number(e.required).." | critical missing "..number(e.criticalMissing or 0).." | premium reason unverified") or "native comparison unavailable",width-12))
		yy=yy+28
	end
	for _,f in ipairs(q.required) do
		drawRow(x,yy,width,fitText(f.line,math.floor(width*.60)),f.critical and "critical" or "preserve / compensate")
		local desc=f.provisionalId or "mapping required"
		if f.minimums then desc=desc.." | proposed floors "..table.concat(f.minimums," / ") end
		referenceText(x+8,yy+14,"LEFT",12,"VAR","^8"..fitText(desc,width-12))
		yy=yy+28
	end
end
function AIOptimiserTabClass:DrawReferenceMarket(x,y,width,run)
	if not run or run.state~="complete" or not self.referenceMarketFixture.ok then
		drawWrapped(x,y+108,width,"Market analysis unavailable; complete approved native experiments.");return
	end
	local league=self.replicationPreferences and self.replicationPreferences.league
	local view=run.marketView
	if not view then
		if run.marketNotice then drawWrapped(x,y+166,width,run.marketNotice) end
		drawWrapped(x,y+108,width,"Market inventory unavailable; reopen Equipment analysis and Market intelligence.");return
	end
	local source=view.sourcePlan
	local scope=view.scope
	local hints=self:PollReferenceEconomy(run,view,league)
	local priority
	if self.referenceEconomicPriorityFixture.ok then
		local ok,result=pcall(require("Modules.AIReferenceEconomy").prioritise,view,hints,os.time())
		if ok then priority=result end
	end
	drawWrapped(x,y+108,width,"Research order only: E=complete exact, P=partial exact, C=aggregate context, U=unpriced. F is independent functional rank. No replacements or savings confirmed.")
	drawRow(x,y+166,width,"Market scope",scope and scope.league==league and (scope.league.." / "..scope.realm.." / "..scope.patch) or "Not selected")
	drawRow(x,y+186,width,"Equipment planned / priced",number(#source.requests).." / "..number(view.priced).." | ordinary slots only")
	drawRow(x,y+206,width,"Aggregate unique hints",hints and (number(hints.hinted).." / "..number(#source.requests).." | age "..number(math.floor((os.time()-hints.validatedAt)/60)).."m; realm/patch unknown") or "Awaiting fresh snapshot / matching market scope")
	local currencyStatus=not self.referenceCurrencyFixture.ok and "Self-check failed" or not require("Modules.AIReferenceCurrencyChannel").ready() and "Provider identity / permission not configured" or "Ready for explicit approval"
	if run.marketJob then currencyStatus="Pending"
	elseif run.marketReceipt then currencyStatus=source.currency.status.." | historical, patch label unverified" end
	drawRow(x,y+226,width,"GGG historical exchange",currencyStatus)
	local rates={}
	if run.marketReceipt and os.time()>=run.marketReceipt.hour+3600 and os.time()-run.marketReceipt.hour-3600<=10800 then
		for _,c in ipairs({"divine","mirror"}) do local r=view.rateEvidence[c];if r and r.valid then rates[#rates+1]=string.format("%s: %.2f chaos",c,r.value) end end
	end
		if #rates==0 and hints then
		for _,c in ipairs({"divine","mirror"}) do if hints.currency[c] then rates[#rates+1]=string.format("%s: %.2f chaos",c,hints.currency[c]) end end
		drawRow(x,y+266,width,"Aggregate conversion hints",#rates>0 and table.concat(rates," | ") or "Unknown")
	else
		drawRow(x,y+266,width,"Historical traded-volume ratio",#rates>0 and table.concat(rates," | ") or "Unknown")
	end
	drawRow(x,y+246,width,"Investigation groups E / P / C / U",priority and (number(priority.lanes[1]).." / "..number(priority.lanes[2]).." / "..number(priority.lanes[3]).." / "..number(priority.lanes[4])) or "Unavailable; functional order retained")
	local acquisition
	if priority and scope and scope.league==league and self.referenceComparableFixture.ok and self.referenceAcquisitionFixture.ok then
		local ok,result=pcall(require("Modules.AIReferenceAcquisition").collect,view,hints,run.acquisitionBatch,os.time())
		if ok then acquisition=result end
	end
	local requests=source.requests
	if priority then
		local bySlot={};for _,r in ipairs(requests) do bySlot[r.slot]=r end
		requests={}
		for _,g in ipairs(priority.groups) do
			for _,r in ipairs(g.rows) do requests[#requests+1]=assert(bySlot[r.slot]) end
		end
		drawWrapped(x,y+286,width,acquisition and ("Evidence items exact/context/unknown: "..number(acquisition.exactItems).."/"..number(acquisition.contextItems).."/"..number(acquisition.unknownItems).."; manual complete groups "..number(acquisition.completeManualGroups).."/"..number(#acquisition.plan.groups).." ("..acquisition.manualStatus.."). No market-confirmed alternatives.") or "Acquisition research unavailable; C order is contextual, not summed cost. All groups need native retest.")
	elseif run.marketNotice then drawWrapped(x,y+286,width,run.marketNotice) end
	for i,r in ipairs(requests) do
		local yy=y+314+(i-1)*28
		local name=r.name or r.base
		local partners={};for p in pairs(r.partners) do partners[#partners+1]=p end;table.sort(partners)
		local text=r.rarity.." | "..name
		if #partners>0 then text=text.." | jointly with "..table.concat(partners,", ") end
		local function bound(s)
			if referenceCanvas then return s end
			if DrawStringWidth(12,"VAR",s)<=width-12 then return s end
			while #s>0 and DrawStringWidth(12,"VAR",s.."...")>width-12 do s=s:sub(1,-2) end
			return s.."..."
		end
				local hint=hints and hints.hints[r.slot]
		local value="unknown"
		local group=priority and priority.bySlot[r.slot]
		local exact
		if group then for _,row in ipairs(group.rows) do if row.slot==r.slot then exact=row.low and row or nil end end end
		if exact then
			value=string.format("exact listing band %.2f-%.2fc",exact.low,exact.high)
		elseif hint then
			local band=hint.low==hint.high and string.format("%.2fc",hint.low) or string.format("%.2f-%.2fc",hint.low,hint.high)
			value=(hint.contextOnly and "context " or "aggregate ")..band
			local limits=hint.kind=="corruption_unverified" and "corruption unknown" or hint.kind=="links_unmatched" and "links unmatched"
				or hint.kind=="corruption_and_links_unverified" and "corruption unknown; links unmatched" or "rolls unverified"
			local conversion=""
			if hint.divineLow then
				conversion=hint.divineLow==hint.divineHigh and string.format(" | ~%.2fd",hint.divineLow)
					or string.format(" | ~%.2f-%.2fd",hint.divineLow,hint.divineHigh)
			end
			text=text.." | "..limits..conversion.." | "..number(hint.variants).." rows; not exact"
		end
		if acquisition then
			for _,scenario in ipairs(acquisition.scenarios) do
				for _,cost in ipairs(scenario.items) do
					if cost.slot==r.slot then
						text=string.format("Manual %s %.2fc (unverified) | ",cost.kind,cost.scenarioChaos)..text
					end
				end
			end
		end
		local prefix=group and (group.label.." / F"..number(r.functionalRank)) or ("F"..number(r.functionalRank))
		if group and #group.rows>1 then
			text=text.." | "..number(group.exactCount+group.contextCount).."/"..number(#group.rows).." evidenced"
			if group.acquisition then text=text..string.format(" | group exact %.2f-%.2fc",group.acquisition.low,group.acquisition.high)
			else text=text.." | group cost unknown" end
		end
		if group and #group.roles>0 then text=text.." | needs "..table.concat(group.roles,", ") end
		drawRow(x,yy,width,prefix..". "..r.slot,r.classification:gsub("_"," ").." | "..value)
		referenceText(x+8,yy+14,"LEFT",12,"VAR","^8"..bound(text))
	end
end
function AIOptimiserTabClass:ReferencePriceEstimates()
	local run=self.referenceContribution
	local league=self.replicationPreferences and self.replicationPreferences.league
	if not run or run.state~="complete" then return end
	if not league or league=="" then
		run.priceNotice="Set and apply the replication league in Settings before entering estimates."
		return
	end
	local controls={}
	local current=run.manualPrices and run.manualPrices.league==league and run.manualPriceText or ""
	local notice="Use semicolons; blank clears estimates."
	controls.help=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,18,0,16},"Manual estimates only; league: "..league)
	controls.example=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,44,0,16},"Example: Weapon 1=12 divine; Ring 1=3 mirror")
	controls.entry=new("EditControl"):EditControl({"TOPLEFT",nil,"TOPLEFT"},{20,76,math.min(660,math.max(420,self.width-24))-40,workspaceFieldHeight},current,nil,"%c",2048)
	controls.notice=new("LabelControl"):LabelControl({"TOPLEFT",nil,"TOPLEFT"},{20,108,0,16},function() return notice end)
	controls.apply=workspaceButton({"TOPLEFT",nil,"TOPLEFT"},{20,144,140,26},"Apply estimates",function()
		local ok,t=pcall(self.ReferenceContributionContext,self)
		if not ok or t~=run.target or self.referenceContribution~=run
			or not self.replicationPreferences or self.replicationPreferences.league~=league then
			notice="Reference or league changed; close and reopen.";return
		end
		local valid,batch=pcall(require("Modules.AIReferenceCompensation").manualPrices,run,league,controls.entry.buf)
		if not valid then notice="Invalid slot, duplicate, amount or currency; no estimates changed.";return end
		run.manualPrices=batch;run.manualPriceText=controls.entry.buf;run.priceNotice="Manual estimates applied; market unverified."
		main:ClosePopup()
	end)
	controls.cancel=workspaceButton({"TOPLEFT",nil,"TOPLEFT"},{170,144,120,26},"Cancel",function() main:ClosePopup() end)
	main:OpenPopup(math.min(660,math.max(420,self.width-24)),190,"Reference price estimates",controls,nil,nil,"cancel")
end
function AIOptimiserTabClass:DrawReferenceCompensation(x,y,width,run)
	if not self.referenceCompensationFixture.ok or not run or run.state~="complete" then
		drawWrapped(x,y+108,width,"Compensation plan unavailable; complete native experiments first.");return
	end
	local league=self.replicationPreferences and self.replicationPreferences.league
	local ok,plan=pcall(require("Modules.AIReferenceCompensation").plan,run,league,run.manualPrices)
	if not ok then drawWrapped(x,y+108,width,"Compensation evidence unavailable.");return end
	local function bounded(s)
			if referenceCanvas then return s end
		if DrawStringWidth(12,"VAR",s)<=width-12 then return s end
		while #s>0 and DrawStringWidth(12,"VAR",s.."...")>width-12 do s=s:sub(1,-2) end
		return s.."..."
	end
	drawWrapped(x,y+108,width,"Compensation hypotheses: restore measured functions; test alternatives with native PoB. No purchase or build change.")
	drawRow(x,y+166,width,"Functional investigation / priced",number(#plan.rows).." / "..number(plan.priced).." | unverified estimates")
	drawRow(x,y+186,width,"Market league",league or "Not selected")
	drawRow(x,y+206,width,"Cost priority",plan.priced>0 and "Within currency only; no FX or savings claim" or "Unavailable: no estimates")
	drawRow(x,y+226,width,"Plan status","Hypotheses only; sustained and replacement viability unverified")
	if run.priceNotice then referenceText(x+8,y+247,"LEFT",12,"VAR","^8"..bounded(run.priceNotice)) end
	for i,p in ipairs(plan.investigation) do
		local yy=y+268+(i-1)*43
		local o=p.primary
		local price=p.price and (" | "..number(p.price.amount).." "..p.price.currency.." #"..number(p.priceRank)) or " | price unknown"
		drawRow(x,yy,width,number(p.investigationRank)..". "..p.slot,o.classification..price)
		local roles,actions,used,partners={},{},{},{}
		for _,q in ipairs(o.requirements) do
			roles[#roles+1]=q.role:gsub("_"," ")
			for _,route in ipairs(q.routes or {}) do
				if not used[route] then used[route]=true;actions[#actions+1]=route:gsub("_"," ") end
			end
		end
		for partner in pairs(p.partners) do partners[#partners+1]=partner end;table.sort(partners)
		local deficit=o.measured and string.format(" | deficits: DPS %.2f / EHP %.2f",o.dpsDeficit,o.ehpDeficit) or " | not measured"
		referenceText(x+8,yy+14,"LEFT",12,"VAR","^8"..bounded(o.kind..": "..table.concat(roles,", ")..deficit))
		referenceText(x+8,yy+27,"LEFT",12,"VAR","^8"..bounded("Investigate: "..table.concat(actions,", ")..(#partners>0 and (" | jointly with "..table.concat(partners,", ")) or "")))
	end
end
function AIOptimiserTabClass:PollReferenceExperiments()
	local run=self.referenceContribution
	-- Throttle exact-file checks to the established receipt polling cadence.
	if run and (not run.nextPoll or GetTime()>=run.nextPoll) then
		run.nextPoll=GetTime()+1000
		local ok,target,why=pcall(self.ReferenceContributionContext,self)
		if ok and not target and why=="busy" then
			-- Do not dispatch or accept while another native operation is busy.
		elseif not ok or target~=run.target then
			self.referenceContribution=nil;run=nil
		elseif run.validation then
			local module=require("Modules.AIReferenceValidation")
			local v=run.validation
			if v.stage~="complete" and v.stage~="blocked" then
				local advanced=pcall(module.tick,v,run,why,liveTargetVersion,treeVersions,require("Modules.AIReferenceChannel"))
				if not advanced then v.stage="blocked";v.reason="validation_exception" end
			end
			local terminal=v.stage=="complete" or v.stage=="blocked"
			if terminal or not v.nextProgress or GetTime()>=v.nextProgress then
				v.nextProgress=GetTime()+5000
				local wrote,valid=pcall(referenceWorkspace.publishProgress,v,run)
				v.progressPublished=wrote and valid or false
			end
			if terminal then
				v.publishAttempted=true;local wrote,valid=pcall(module.publish,v,run);v.published=wrote and valid or false
				run.validationResult=v;run.validation=nil
			end
		elseif run.state=="complete" then
			if run.marketJob or run.marketReceipt then self:PollReferenceCurrency(run,why) end
			local mod=run.modifiers
			local alt=run.alternatives
			if not run.marketJob and mod and mod.target==target and (mod.state=="ready" or mod.state=="calculating") then
				local advanced=pcall(require("Modules.AIReferenceModifiers").advance,mod,require("Modules.AIReferenceChannel"))
				if not advanced then mod.state="blocked" end
				if mod.state=="complete" then run.modifierRequirements=require("Modules.AIReferenceModifiers").requirements(mod) end
			elseif not run.marketJob and alt and alt.target==target and (alt.state=="ready" or alt.state=="calculating") then
				local advanced=pcall(require("Modules.AIReferenceAlternatives").advance,alt,require("Modules.AIReferenceChannel"))
				if not advanced then alt.state="blocked" end
			end
		elseif run.state=="ready" or run.state=="calculating" then
			local advanced=pcall(require("Modules.AIReferenceContribution").advance,run,require("Modules.AIReferenceChannel"))
			if not advanced then run.state="blocked" end
		end
	end
	return run
end
function AIOptimiserTabClass:DrawReferenceContribution(x,y,width)
	local run=self.referenceContribution
	drawWrapped(x,y+108,width,"Equipment contribution: removals and same-base weapon controls. No build changes, offers or recommendations.")
	if not run then
		drawWrapped(x,y+166,width,"Analysis unavailable. Confirm approved targets and equipment-analysis self-checks.")
		return
	end
	local measured,cached=0,0
	for _,row in ipairs(run.results) do if row.dps then measured=measured+1;if row.cached then cached=cached+1 end end end
	local priced=run.costPriority.known
	drawRow(x,y+166,width,"Native experiments",number(#run.results).."/"..number(#run.candidates).." | "..(run.state=="calculating" and "Checking cache / native" or run.state))
	drawRow(x,y+186,width,"Cached / fresh measured / unmeasured",number(cached).." / "..number(measured-cached).." / "..number(#run.results-measured))
	drawRow(x,y+206,width,"Approved minimum DPS / EHP",string.format("%.2f / %.2f",run.target.minimumDPS,run.target.minimumEHP))
	drawRow(x,y+226,width,"Weapon controls / skipped",number(run.controls).." / "..number(run.controlSkipped).." | diagnostic only")
	local costOrder={}
	for _,currency in ipairs({"chaos","divine","mirror"}) do
		local group=run.costPriority.groups[currency]
		if group and group[1] then costOrder[#costOrder+1]=currency..": "..group[1].slot end
	end
	drawRow(x,y+246,width,"Historical price hints (within currency)",#costOrder>0 and table.concat(costOrder," | ") or "No price ranking available")
	local names={mana_exception="mana activation",socket_quality="socket quality",scaling_evidence="scaling",
		defence_evidence="defence",ordinary_grant="passive grant",aura_flag="aura restriction",ring_reflection="ring reflection"}
	for i,candidate in ipairs(run.candidates) do
		local yy=y+272+(i-1)*42
		local row=run.results[i]
		local detail=row and row.status or (i==run.index and run.state=="calculating" and "Checking cache / native" or "Pending")
		if row and row.dps then detail=string.format("DPS %+.2f%% / EHP %+.2f%% | %s",row.dpsPct,row.ehpPct,row.status)..(row.cached and " | Cached" or " | Native") end
		drawRow(x,yy,width,candidate.slot..(candidate.replacementId and " (base control)" or ""),detail)
		local f={}
		for _,entry in ipairs(candidate.functions) do f[#f+1]=(names[entry.kind] or entry.kind).." ("..number(entry.count)..")" end
		local cost=candidate.replacementId and (candidate.baseName.." | Experimental, price unknown") or candidate.cost.status=="saved_note" and (number(candidate.cost.amount).." "..candidate.cost.currency.." (saved note)") or "Price unknown"
		local text=(#f>0 and table.concat(f,", ") or "No direct classified source links").." | "..cost
		if not referenceCanvas and DrawStringWidth(12,"VAR",text)>width-12 then
			while #text>0 and DrawStringWidth(12,"VAR",text.."...")>width-12 do text=text:sub(1,-2) end
			text=text.."..."
		end
		referenceText(x+8,yy+15,"LEFT",12,"VAR","^8"..text)
		if row then
			local names={AttributeRequirementsMet="attributes",MainSkillManaAffordable="mana activation",
				AIGemRequirementsMet="gem requirements",AIGemSocketsMet="sockets",AIGemSupportsMet="supports",
				AIGemActiveSkillsMet="active skills",AIGemTriggersMet="triggers",AIGemMainSkillMet="main skill",
				AIGemItemsMet="items",AIGemResourceActivationMet="resource activation",
				AIGemResourceReservationMet="reservation",AIGemResourceStatus="resource stress",
				AIProgressionPointCeilingMet="passive ceiling",resource_coverage="resource coverage"}
			local parts={}
			for _,k in ipairs(row.failed or {}) do parts[#parts+1]="Fail: "..(names[k] or k) end
			for _,k in ipairs(row.unknown or {}) do parts[#parts+1]="Unknown: "..(names[k] or k) end
			if row.contextSame==false then parts[#parts+1]="Configured context changed" end
			if row.skillCoverageChanged then parts[#parts+1]="Skill coverage changed" end
			if row.diagnostic then parts[#parts+1]=row.diagnostic end
			local reason=table.concat(parts," | ")
			if not referenceCanvas and DrawStringWidth(12,"VAR",reason)>width-12 then
				while #reason>0 and DrawStringWidth(12,"VAR",reason.."...")>width-12 do reason=reason:sub(1,-2) end
				reason=reason.."..."
			end
			referenceText(x+8,yy+28,"LEFT",12,"VAR","^8"..reason)
		end
	end
end
function AIOptimiserTabClass:DrawReferenceDetails(x,y,width)
	self:RestoreRememberedReference()
	local v=self:GetReferenceView()
	self:RestoreReferencePreview(v)
	self:RestoreReferenceApproval(v)
	local f=self.referenceFixture
	drawWrapped(x,y,width,"Reference and explicit approval restored only when exact cached evidence and engine match.")
	local messages={not_captured="No reference captured.",captured="Reference captured (session only).",
		verified="Reference bytes matched at last check.",changed="Reference changed; import again.",
		active_build="Select a separate reference file, not the active build.",path="Use an absolute local XML path.",
		game_version="Unsupported game version; no conversion performed.",tree_version="Unknown passive tree version.",
		selection="Unsupported or invalid saved selections.",format="Invalid saved XML.",sections="Missing or duplicate sections.",
		read="Cannot read reference file.",size="Reference exceeds file size limit or is empty.",level="Invalid saved character level.",
		preservation="Preservation failed; reference discarded.",identity="No matching reference.",unavailable="Reference action unavailable."}
	local draft=self.controls.reference_path.buf
	local state=referenceLoadState(v,draft,self.referenceImportedPath,self.referenceNotice)
	if v.state=="changed" and self.referenceImportedPath==draft then state="failed" end
	local loaded=state=="loaded" or state=="verified"
	local labels={loaded="XML file loaded",verified="XML file loaded",selected="XML file selected - not loaded",
		empty="No XML file loaded",failed="XML file not loaded - import failed",unavailable="XML file not loaded - unavailable"}
	-- Filename belongs to the exact imported draft, not a previous capture.
	-- Neutralize PoB colour markup; preserve UTF-8 character boundaries when fitting.
	local filename=draft:match("([^/\\]+)$") or ""
	filename=filename:gsub("[%c%^]","?")
	if filename=="" then filename="No file selected" end
	drawRow(x,y+108,width,"Reference file",filename)
	drawRow(x,y+137,width,"Import status",(loaded and "^2" or "^7")..labels[state])
	local detail
	if loaded then
		detail=state=="verified" and (v.probeDiagnostic=="cached_native_evidence" and "Exact cached native evidence reused." or (self.referencePersistenceNotice or "Automatically verified at import.")) or "Reference captured in this session; not the active build."
	elseif state=="selected" then detail="Click Import XML to load the selected reference."
	elseif state=="empty" then detail=self.referencePersistenceNotice or "Browse or enter an XML path to begin."
	else detail=messages[v.state=="changed" and v.state or self.referenceNotice or v.state] or "Reference action unavailable." end
	local n=v.normalisation
	if loaded and n and n.state~="not_started" then
		local stateText=n.state=="ready" and (v.targets=="approved" and "Approved configured correction." or "Validated; Set targets to approve.")
			or n.state=="calculating" and "Restoring / comparing socket positions..."
			or ("Preview: "..tostring(n.state)..(n.diagnostic and (" / "..n.diagnostic) or ""))
		if n.total then stateText=stateText.." "..number(n.completed).."/"..number(n.total).." checked, "..number(n.cached or 0).." cached, "..number(n.accepted).." pass." end
		if n.before and n.after then
			stateText=stateText.." Socket "..number(n.position)..": "..n.before.." -> "..n.after
		end
		drawWrapped(x,y+170,width,stateText)
		if n.dps and n.ehp then
			drawRow(x,y+198,width,"Preview DPS / EHP (original unchanged)",string.format("%.2f / %.2f",n.dps,n.ehp))
		end
	else
		drawWrapped(x,y+170,width,detail)
		if loaded then
			drawRow(x,y+198,width,"Normalisation checks",number(self.referenceNormalisationFixture.passed).."/22")
		end
	end
	drawRow(x,y+218,width,"Windows / fallback checks",number(self.referenceWindowsFixture.passed).."/10 | "..number(self.referenceBrowserFixture.passed).."/16")
	drawRow(x,y+238,width,"Reference checks",number(f.passed).."/"..number(f.total))
	drawRow(x,y+258,width,"Level / XML bytes",loaded and (number(v.level).." / "..number(v.bytes)) or "Unknown")
	drawRow(x,y+278,width,"Preservation (last action)",loaded and "7/7" or "Not established")
	local calc=loaded and v.probeState or "not_started"
	local metrics=loaded and calc=="calculated" and v.probeMetrics
	local calcLabels={not_started="Awaiting import",calculating="Checking cache / isolated native",calculated=v.probeDiagnostic=="cached_native_evidence" and "Restored from cache" or "Completed - native diagnostic",
		busy="Previous job busy; re-import later",unavailable="Calculator unavailable; use PoB AI Quiet",
		failed="Failed; re-import to retry",changed="Source changed; re-import",timeout="Timed out; restart if unresolved"}
	drawRow(x,y+298,width,"Native calculation",calcLabels[calc] or "Unavailable")
	if loaded and calc=="failed" and v.probeDiagnostic then
		drawWrapped(x,y+402,width,"Failure: "..v.probeDiagnostic)
	end
	drawRow(x,y+318,width,"Reference DPS (diagnostic)",metrics and string.format("%.2f",metrics.dps) or "Pending")
	drawRow(x,y+338,width,"Reference EHP (diagnostic)",metrics and string.format("%.2f",metrics.ehp) or "Pending")
	drawRow(x,y+358,width,"Physical / chaos max hit",metrics and (string.format("%.0f / %.0f",metrics.physical,metrics.chaos)) or "Pending")
	local c=metrics and metrics.context
	local ready=c and c.status=="captured"
	local targetState=loaded and v.targets or "context_required"
	local status=targetState=="approved" and "Set (configured only)" or targetState=="ready" and "Ready - Set targets"
		or targetState=="context_required" and "Not established" or ("Blocked: "..tostring(targetState))
	if n and n.state=="ready" and targetState=="ready" then status="Ready - approve corrected preview"
	elseif n and n.state=="ready" and targetState=="approved" then status="Set (normalised; configured only)" end
	if self.referenceApprovalRestored and targetState=="approved" then status="Restored previous explicit approval" end
	if not self.referenceTargetFixture.ok then status="Target self-check failed" end
	drawRow(x,y+378,width,"Targets ("..number(self.referenceTargetFixture.passed).."/12 checks)",status)
	-- Explicit configured target approval is not a sustained-performance claim.
	if ready then
		local r=metrics.resources
		local function resource(k)
			return r and type(r[k])=="number" and string.format("%.2f",r[k]) or "Unknown"
		end
		local mechanics=metrics.mechanics
		local main,blocked,exceptions,required,optional=nil,{},0,0,0
		local ratesKnown=mechanics and mechanics.complete==1
		for _,row in ipairs(mechanics and mechanics.rows or {}) do
			if row.main==1 then main=row end
			if row.activation~=1 then blocked[#blocked+1]=row end
			if row.manaException==1 and (row.ManaCost or 0)>0 then exceptions=exceptions+1 end
			if type(row.ManaPerSecondCost)~="number" or row.manaException==-1 then ratesKnown=false
			elseif row.manaException==1 then optional=optional+row.ManaPerSecondCost
			else required=required+row.ManaPerSecondCost end
		end
		local reason=main and main.manaReason
		if reason==2 and metrics.manaGate==1 then
			drawRow(x,y+458,width,"Mana activation: equipped weapon "..main.sourceSlot,
				"Allowed ("..resource("ManaCost").." / "..resource("ManaCostPayablePool")..")")
		else
			drawRow(x,y+458,width,"Mana cost / payable pool",resource("ManaCost").." / "..resource("ManaCostPayablePool"))
		end
		do
			local evidence=mechanics and (number(mechanics.fixturePassed).."/"..number(mechanics.fixtureTotal)) or "Unknown"
			drawRow(x,y+478,width,"Resource mechanic checks / eligible attacks",evidence.." / "..number(exceptions))
		end
		do
			drawRow(x,y+498,width,"Activation / nominal / mechanic-aware stress",gate(metrics.activationGate).." / "..gate(metrics.resourceGate).." / "..gate(r and r.AIReferenceConfiguredResourceStatus))
		end
		do
			drawRow(x,y+518,width,"Required / exception-eligible nominal mana/s",
				ratesKnown and string.format("%.2f / %.2f",required,optional) or "Unknown")
		end
		local diagnostics=require("Modules.AIReferenceDiagnostics")
		local socketRows={}
		for _,slot in ipairs(diagnostics.slots) do
			local prefix="AIRefSocket"..slot[1]
			local function v(k) return r and r[prefix..k] end
			if v("Status")~=nil and v("Status")~=1 then
				local detail=v("Capacity")==0 and "Capacity" or v("Links")==0 and "Links" or v("Colours")==0 and "Colours" or "Unknown"
				local have,need={},{}
				for _,colour in ipairs(diagnostics.colours) do
					have[#have+1]=number(v("Have"..colour))..colour
					need[#need+1]=number(v("Need"..colour))..colour
				end
				local from,to=diagnostics.colours[v("From") or 0],diagnostics.colours[v("To") or 0]
				local repair=from and to and ("; "..from.." -> "..to) or ""
				socketRows[#socketRows+1]={label=slot[2].." "..detail,detail=table.concat(have," ").." / "..table.concat(need," ")..repair}
			end
		end
		if r and (r.AIReferenceSocketUnassigned or 0)>0 then
			socketRows[#socketRows+1]={label="Unassigned gem groups",detail=number(r.AIReferenceSocketUnassigned)}
		end
		if r and (r.AIReferenceSocketOtherSlots or 0)>0 then
			socketRows[#socketRows+1]={label="Other socket slots",detail="Not projected: "..number(r.AIReferenceSocketOtherSlots)}
		end
		local extra=0
		for _,row in ipairs(socketRows) do
			drawRow(x,y+538+extra*20,width,row.label,row.detail)
			extra=extra+1
		end
		do
			drawRow(x,y+538+extra*20,width,"Sustained / burst uptime","Not validated")
			extra=extra+1
		end
		-- Only approved reference evidence, never the original invalid preview.
		if v.targets=="approved" then
			local d=v.dependencies
			local detail=d and d.status=="partial" and ("Partial: "..number(d.items).." items / "..number(d.skills).." skills") or "Unavailable"
			drawRow(x,y+538+extra*20,width,"Approved dependency inventory",detail)
			extra=extra+1
			if d and d.status=="partial" then
				drawRow(x,y+538+extra*20,width,"Applied mana / socket | unresolved",number(d.mana).." / "..number(d.socket).." | "..number(d.unresolved))
				extra=extra+1
			end
		end
		if v.targets=="approved" and v.dependencies and v.dependencies.status=="partial" then
			local q=v.dependencies.reconciliation
			local rows={{label="Unified graph (configured only)",detail=q and q.status=="partial" and (number(q.entities).." entities / "..number(q.edges).." evidence links") or "Unavailable"}}
			if q and q.status=="partial" then
				rows[#rows+1]={label="Unresolved links / conflicts / gaps",detail=number(q.unknown).." / "..number(q.conflicts).." / "..number(q.gaps)}
				rows[#rows+1]={label="Reconciled / applied mana / provisional",detail=number(q.reconciledMana).." / "..number(q.appliedMana).." / "..number(q.provisional)}
				rows[#rows+1]={label="Source / base / derived / conditional / unknown",detail=number(q.attributedRows).." / "..number(q.baseRows).." / "..number(q.aggregateRows).." / "..number(q.conditionalRows).." / "..number(q.unattributedRows)}
				local reasons={}
				for reason,count in pairs(q.socketReasons or {}) do reasons[#reasons+1]=reason..":"..number(count) end
				table.sort(reasons)
				local description=table.concat(reasons,", ",1,math.min(2,#reasons))
				if #reasons>2 then description=description.." +"..number(#reasons-2).." kinds" end
				rows[#rows+1]={label="Non-gem zero / unresolved sockets",detail=number(q.socketNonGemZero).." / "..number(q.socketUnknowns)..(#reasons>0 and (" ("..description..")") or "")}
				rows[#rows+1]={label="Grant / aura links | remaining gaps",detail=number(q.grantLinks).." / "..number(q.auraLinks).." | "..number(q.grantGaps).." / "..number(q.auraGaps)}
				rows[#rows+1]={label="Functional analysis readiness",detail=q.readiness=="configured_analysis" and "Configured evidence only" or q.readiness=="conditional_analysis" and "Conditional; unknown sources" or q.readiness=="review_required" and "Dependency review required" or "Unavailable"}
			end
			for _,row in ipairs(rows) do
				drawRow(x,y+538+extra*20,width,row.label,row.detail)
				extra=extra+1
			end
		end
		if v.targets=="approved" and v.dependencies and v.dependencies.status=="partial" then
			local s=v.dependencies.expansion
			do
				drawRow(x,y+538+extra*20,width,"Strength / native modifier evidence",s and s.status=="partial" and (number(s.strength).." / "..number(s.scaling)) or ("Unavailable ("..(s and s.reason or "not_captured")..")"))
				extra=extra+1
			end
			if s and s.status=="partial" then
				for _,row in ipairs({
					{label="Scaling capture diagnostics",detail=s.issues~="" and s.issues or "No section failures"},
					{label="Native ring-copy relationships",detail=number(s.links)},
					{label="Independent skill links / total",detail=number(s.resolved).." / "..number(s.skills)},
					{label="Independent mana exceptions / unresolved",detail=number(s.mana).." / "..number(s.unresolved)}
				}) do
					drawRow(x,y+538+extra*20,width,row.label,row.detail)
					extra=extra+1
				end
			end
		end
		if v.targets=="approved" and v.dependencies and v.dependencies.status=="partial" then
			local t=v.dependencies.treeDefence
			local rows={{label="Tree / defensive inventory",detail=t and t.status=="partial" and ("Partial: "..number(t.nodes).." nodes / "..number(t.jewels).." jewels") or ("Unavailable ("..(t and t.reason or "not_captured")..")")}}
			if t and t.status=="partial" then
				rows[#rows+1]={label="Primary / bloodline / granted nodes",detail=number(t.ascendancy).." / "..number(t.bloodline).." / "..number(t.granted)}
				rows[#rows+1]={label="Masteries / tattoos / runegrafts",detail=number(t.masteries).." / "..number(t.tattoos).." / "..number(t.runegrafts)}
				rows[#rows+1]={label="Cluster / conquered nodes",detail=number(t.cluster).." / "..number(t.conquered)}
				rows[#rows+1]={label="Cluster / conquest jewels",detail=number(t.clusterJewels).." / "..number(t.conquestJewels)}
				rows[#rows+1]={label="Defence modifiers / tree / jewel",detail=number(t.modifiers).." / "..number(t.treeMods).." / "..number(t.jewelMods)}
				rows[#rows+1]={label="Native hit / DoT damage shifts",detail=number(t.hitShifts).." / "..number(t.dotShifts)}
				rows[#rows+1]={label="Tree / defence diagnostics",detail=t.issues~="" and t.issues or "No section failures"}
			end
			for _,row in ipairs(rows) do
				drawRow(x,y+538+extra*20,width,row.label,row.detail)
				extra=extra+1
			end
		end
		if v.targets=="approved" and v.dependencies and v.dependencies.status=="partial" then
			local c=v.dependencies.conditions
			local rows={{label="Conditional mechanic inventory",detail=c and c.status=="partial" and "Partial; uptime unverified" or ("Unavailable ("..(c and c.reason or "not_captured")..")")}}
			if c and c.status=="partial" then
				rows[#rows+1]={label="Aura skills / self merge / disabled",detail=number(c.auras).." / "..number(c.merged).." / "..number(c.disabled)}
				rows[#rows+1]={label="Reserving skills / active conditions",detail=number(c.reserving).." / "..number(c.conditions)}
				rows[#rows+1]={label="Configured flasks / evaluated factors",detail=number(c.flasks).." / "..number(c.evaluated)}
				rows[#rows+1]={label="Forbidden pair / cluster / conquest links",detail=number(c.pairs).." / "..number(c.cluster).." / "..number(c.conquest)}
				rows[#rows+1]={label="Unlinked conquest nodes / diagnostics",detail=number(c.unlinkedConquest).." / "..(c.issues~="" and c.issues or "No section failures")}
			end
			for _,row in ipairs(rows) do
				drawRow(x,y+538+extra*20,width,row.label,row.detail)
				extra=extra+1
			end
		end
		-- Show individual candidate results when vertical space permits.
		for _,row in ipairs(n and n.results or {}) do
			local label="Socket "..number(row.position).." -> "..row.to.." ("..row.status..")"
			drawRow(x,y+538+extra*20,width,label,string.format("%.2f / %.2f",row.dps,row.ehp))
			extra=extra+1
		end
		-- Prioritise unresolved skill activations in the visible area. All native
		-- rows are retained in the bounded private session receipt.
		for i,row in ipairs(blocked) do
			if i>8 then break end
			local skill=row.skill:gsub("%^","?")
			if #skill>32 then skill=skill:sub(1,29).."..." end
			local detail=row.manaReason==0 and "Mana deficit" or row.unsupported==1 and "Unsupported costs"
				or (row.LifeCost and row.LifeUnreserved and row.LifeCost>0 and row.LifeCost>=row.LifeUnreserved) and "Life deficit"
				or "Activation unresolved"
			drawRow(x,y+538+(extra+i-1)*20,width,skill,detail)
		end
	end
	if ready then
		local name=c.skill:gsub("%^","?")
		if #name>42 then name=name:sub(1,39).."..." end
		drawRow(x,y+398,width,"Main skill / part",name.." / "..number(c.part))
		drawRow(x,y+418,width,"Enemy level / active flasks",number(c.enemyLevel).." / "..number(c.flasks))
		drawRow(x,y+438,width,"Power / frenzy / endurance / rage",
			number(c.power).." / "..number(c.frenzy).." / "..number(c.endurance).." / "..number(c.rage))
	end
	if not (loaded and calc=="failed" and v.probeDiagnostic) then
		if not ready then drawWrapped(x,y+402,width,"Native diagnostics only. Matched context required before setting targets.") end
	end
end
function AIOptimiserTabClass:DrawReferenceInventory(x,y,width,run,mode)
	local m=run and run.modifiers
	drawWrapped(x,y+108,width,"Native modifier evidence; unmeasured and deferred mechanics are not treated as equivalent.")
	if not m then drawWrapped(x,y+166,width,"No modifier evidence. Run analysis or select a diagnostic action.");return end
	local module=require("Modules.AIReferenceModifiers")
	local q=module.summary(m)
	drawRow(x,y+166,width,"Inventory / measured / deferred",number(q.total).." / "..number(q.measured).." / "..number(q.deferred))
	drawRow(x,y+186,width,"Preserve or compensate / review / pending",number(q.requirePreservation).." / "..number(q.review).." / "..number(q.pending))
	drawRow(x,y+206,width,"Unavailable items / verified zero DPS",number(q.unavailableItems).." / "..number(q.zeroDPS))
	local rows=mode=="dependencies" and (m.compoundRows or {}) or mode=="unresolved" and module.deferred(m) or m.rows
	for i,row in ipairs(rows) do
		local yy=y+242+(i-1)*42
		local r=row.result
		local status=row.requirement and row.requirement.classification or row.state
		if r and r.dps then status=string.format("DPS %+.2f%% / EHP %+.2f%% | %s",r.dpsPct,r.ehpPct,status) end
		drawRow(x,yy,width,(row.slot and row.slot.." | " or "")..(row.kind or "Compound"),status)
		referenceText(x+8,yy+15,"LEFT",12,"VAR","^8"..row.line)
		if r and r.diagnostic then referenceText(x+8,yy+28,"LEFT",12,"VAR","^8"..r.diagnostic) end
	end
end
function AIOptimiserTabClass:DrawReferenceVariants(x,y,width,run)
	drawWrapped(x,y+108,width,"Related unique variants: separate native counterfactuals, not proof of price or legality.")
	local v=run and run.validationVariants
	if not v then drawWrapped(x,y+166,width,"No variant evidence. Run analysis first.");return end
	drawRow(x,y+166,width,"Variant experiments",number(#v.results).."/"..number(#v.candidates).." | "..v.state)
	for i,c in ipairs(v.candidates) do
		local yy=y+206+(i-1)*42
		local r=v.results[i]
		local status=r and r.status or "Pending"
		if r and r.dps then status=string.format("DPS %+.2f%% / EHP %+.2f%% | %s",r.dpsPct,r.ehpPct,status) end
		drawRow(x,yy,width,c.slot.." | "..c.catalogueName,status)
		local e=c.mechanicalEvidence
		if e then referenceText(x+8,yy+15,"LEFT",12,"VAR","^8".."Required / matched / critical missing: "..number(e.required).." / "..number(e.matched).." / "..number(e.criticalMissing)) end
		if r and r.diagnostic then referenceText(x+8,yy+28,"LEFT",12,"VAR","^8"..r.diagnostic) end
	end
end
function AIOptimiserTabClass:DrawReferencePage(x,y,width)
	local run=self.referenceContribution
	local page=self.referencePage
	if page=="details" then self:DrawReferenceDetails(x,y,width)
	elseif page=="validation" then
		if run and (run.validation or run.validationResult) then self:DrawReferenceValidation(x,y,width,run)
		else drawWrapped(x,y+108,width,"No automated analysis started. Select Run analysis after targets are approved.") end
	elseif page=="equipment" then self:DrawReferenceContribution(x,y,width)
	elseif page=="compensation" then self:DrawReferenceCompensation(x,y,width,run)
	elseif page=="market" then self:DrawReferenceMarket(x,y,width,run)
	elseif page=="search" then
		if run then self:DrawReferenceSearch(x,y,width,run) else drawWrapped(x,y+108,width,"Run analysis and set market scope before preparing search plans.") end
	elseif page=="modifiers" or page=="dependencies" or page=="unresolved" then self:DrawReferenceInventory(x,y,width,run,page)
	elseif page=="alternatives" then
		if run then self:DrawReferenceAlternatives(x,y,width,run) else drawWrapped(x,y+108,width,"No alternative experiments yet.") end
	elseif page=="variants" then self:DrawReferenceVariants(x,y,width,run)
	else
		drawWrapped(x,y+108,width,"Advanced diagnostics: select an individual test or market action, then Apply action. Approval and provider confirmation remain explicit.")
		drawRow(x,y+166,width,"Layout / progress checks",self.referenceWorkspaceFixture.ok and "19/19" or "Failed")
		drawRow(x,y+186,width,"Validation runner checks",self.referenceValidationFixture.ok and "15/15" or "Failed")
		drawRow(x,y+206,width,"Modifier / alternative checks",self.referenceModifierFixture.ok and self.referenceAlternativesFixture.ok and "Passed" or "Failed")
		drawRow(x,y+226,width,"Search checks",self.referenceSearchFixture.ok and "27/27" or "Failed")
	end
end
local function referenceLines(text,size,width)
	local plain=StripEscapes(tostring(text or ""))
	local out,line={},""
	local function flush() if line~="" then out[#out+1]=line;line="" end end
	for word in plain:gmatch("%S+") do
		local nextLine=line=="" and word or line.." "..word
		if DrawStringWidth(size,"VAR",nextLine)<=width then line=nextLine
		else
			flush()
			while DrawStringWidth(size,"VAR",word)>width do
				local cut=1
				while cut<#word do
					local nextCut=cut+1
					while nextCut<=#word and word:byte(nextCut)>=128 and word:byte(nextCut)<192 do nextCut=nextCut+1 end
					if DrawStringWidth(size,"VAR",word:sub(1,nextCut-1))>width then break end
					cut=nextCut
				end
				local take=math.max(1,cut-1)
				while take<#word and word:byte(take+1)>=128 and word:byte(take+1)<192 do take=take+1 end
				out[#out+1]=word:sub(1,take);word=word:sub(take+1)
			end
			line=word
		end
	end
	flush();if #out==0 then out[1]="" end
	return out
end
function AIOptimiserTabClass:DrawReferenceWorkspace(layout,inputEvents)
	local body=layout.body
	local w,h=body[3],body[4]
	-- Capture text once; existing pure view builders retain their data and
	-- local planning behavior. Reset the scoped canvas even on exceptions.
	local rows={}
	referenceCanvas=rows
	local ok=pcall(self.DrawReferencePage,self,0,-108,w)
	referenceCanvas=nil
	if not ok then rows={{y=0,order=1,kind="text",text="Reference view unavailable. Return to Reference details or Advanced diagnostics.",size=16}} end
	table.sort(rows,function(a,b) return a.y==b.y and a.order<b.order or a.y<b.y end)
	local lines,cursor,previous={},4,nil
	local function emit(x,y,size,align,value) lines[#lines+1]={x=x,y=y,size=size,align=align,value=value} end
	local function wrap(text,size,indent)
		if DrawStringWidth(size,"VAR",tostring(text))<=w-indent-4 then
			emit(indent,cursor,size,"LEFT",text);cursor=cursor+size+3
		else
			for _,l in ipairs(referenceLines(text,size,w-indent-4)) do emit(indent,cursor,size,"LEFT",l);cursor=cursor+size+3 end
		end
	end
	for _,r in ipairs(rows) do
		if previous then cursor=cursor+math.max(1,math.min(10,r.y-previous-18)) end
		previous=r.y
		if r.kind=="row" then
			local label,value=tostring(r.text),tostring(r.value)
			if DrawStringWidth(14,"VAR",label)+DrawStringWidth(14,"VAR",value)+16<=w then
				emit(0,cursor,14,"LEFT","^7"..label);emit(w-4,cursor,14,"RIGHT_X","^7"..value);cursor=cursor+18
			else wrap("^7"..label,14,0);wrap("^8"..value,14,12) end
		else wrap(tostring(r.text),r.size or 16,0) end
	end
	local bar=self.controls.reference_scroll
	bar:SetContentDimension(cursor+8,h)
	local cx,cy=GetCursorPos()
	local dropdown=self.controls.reference_view.dropped or self.controls.reference_action.dropped
	if not dropdown and cx>=self.x+body[1] and cx<self.x+body[1]+w and cy>=self.y+body[2] and cy<self.y+body[2]+h then
		for id,e in pairs(inputEvents) do
			if e.type=="KeyUp" and (e.key=="WHEELDOWN" or e.key=="WHEELUP") then
				bar:Scroll(e.key=="WHEELDOWN" and 1 or -1);inputEvents[id]=nil
			end
		end
	end
	SetViewport(self.x+body[1],self.y+body[2],w,h)
	SetDrawColor(1,1,1)
	for _,l in ipairs(lines) do
		local y=l.y-bar.offset
		if y+l.size>=0 and y<h then DrawString(l.x,y,l.align,l.size,"VAR",l.value) end
	end
	SetViewport()
end
function AIOptimiserTabClass:GetRecoveryView()
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if trade then
		local ok,v=pcall(trade.AIGetRecoveryView,trade,self.build)
		if ok and type(v)=="table" then return v end
	end
	return {state="unavailable"}
end
function AIOptimiserTabClass:RecoveryAction(action)
	if not self.recoveryFixture.ok or ((action=="backup" or action=="verify_backup") and not self.backupFixture.ok) then self.recoveryNotice="fixture"; return end
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if not trade then self.recoveryNotice="unavailable"; return end
	local ok,result=pcall(trade.AIRecoveryAction,trade,self.build,action)
	self.recoveryNotice=ok and result or "unavailable"
end
function AIOptimiserTabClass:GetRecoveryPreviewView()
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if trade then
		local ok,v=pcall(trade.AIGetRecoveryPreviewView,trade,self.build)
		if ok and type(v)=="table" then return v end
	end
	return {state="not_previewed"}
end
function AIOptimiserTabClass:RecoveryPreviewAction(action)
	if not self.previewFixture.ok or not self.backupFixture.ok or not self.recoveryFixture.ok then self.previewNotice="fixture"; return end
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if not trade then self.previewNotice="unavailable"; return end
	local ok,result=pcall(trade.AIRecoveryPreviewAction,trade,self.build,action)
	self.previewNotice=ok and result or "unavailable"
end
function AIOptimiserTabClass:RecoveryCopyAction(action)
	if not self.copyFixture.ok or not self.previewFixture.ok or not self.backupFixture.ok or not self.recoveryFixture.ok then self.copyNotice="fixture"; return end
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	if not trade then self.copyNotice="unavailable"; return end
	local ok,result=pcall(trade.AIRecoveryCopyAction,trade,self.build,action)
	self.copyNotice=ok and result or "unavailable"
end
function AIOptimiserTabClass:DrawRecoveryCopy(x,y,width)
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	local v={state="not_verified"}
	if trade then
		local ok,result=pcall(trade.AIGetRecoveryCopyView,trade,self.build)
		if ok and type(result)=="table" then v=result end
	end
	local p=self:GetRecoveryPreviewView()
	local f=self.copyFixture
	drawRow(x,y,width,"Copy self-checks",(f.ok and "^2" or "^1")..number(f.passed).."/"..number(f.total))
	local messages={not_verified="No verified recovery copy in this session.",copy_verified="Recovery copy verified against backup.",
		copy_approval="Fresh copy-test approval required.",copy_exists="Destination exists; no replacement.",
		copy_temp="Publication stopped; temporary file may remain.",copy_invalid="Copy integrity rejected.",
		copy_missing="No recovery copy for this saved path.",copy_platform="Copy publication requires Windows.",
		copy_source_changed="Source or backup changed; verification rejected.",preservation="Preservation check failed; verification rejected.",
		fixture="Recovery self-check failed.",backup_io="Local storage unavailable.",backup_missing="No local backup.",
		backup_invalid="Backup integrity rejected.",unavailable="Copy test unavailable."}
	DrawString(x,y+22,"LEFT",14,"VAR","^7"..fitText(messages[self.copyNotice or v.state] or messages.unavailable,width))
	drawRow(x,y+46,width,"Copy approval",p.state=="acknowledged" and p.eligible and "^2Ready / "..number(p.remaining).."s" or "^8Not available")
	if v.name then
		DrawString(x,y+72,"LEFT",14,"VAR","^7"..fitText(v.name,width))
		drawRow(x,y+96,width,"Recovered level / XML bytes",number(v.level).." / "..number(v.bytes))
		drawRow(x,y+116,width,"Copy matches backup","^2Identical")
		drawRow(x,y+136,width,"Source and backup at last check",v.sourceMatch and "Identical" or "Different")
		drawRow(x,y+156,width,"Source / backup unchanged during check","^2Verified")
		drawRow(x,y+176,width,"Native preservation / check age","7/7 / "..number(v.age).."s")
	end
	drawWrapped(x,y+206,width,"^xFFD080Last verification only. Separate local XML; no build loaded or replaced.")
	drawWrapped(x,y+248,width,"^7Compare and approve on Preview, then create the copy here. Approval is single-use.")
	drawWrapped(x,y+290,width,"^7Location: %LOCALAPPDATA%/PoBTradeBridge. Verify again after restart.")
end

function AIOptimiserTabClass:DrawRecoveryPreview(x,y,width)
	local v=self:GetRecoveryPreviewView()
	local f=self.previewFixture
	drawRow(x,y,width,"Preview self-checks",(f.ok and "^2" or "^1")..number(f.passed).."/"..number(f.total))
	local messages={not_previewed="Compare the saved file and local backup first.",previewed="Saved XML comparison completed.",
		acknowledged="Copy-test preview acknowledged. No file written.",preview_cancelled="Preview cancelled.",
		preview_stale="Preview stale. Compare again.",preview_invalid="Saved XML comparison rejected.",
		backup_missing="No backup for this saved path.",backup_invalid="Backup integrity or identity rejected.",
		backup_io="Backup storage unavailable.",read="Saved file unavailable.",path="Saved XML path unavailable.",
		preservation="Native preservation check failed.",fixture="Recovery self-check failed.",
		unavailable="Preview unavailable.",format="Saved XML format rejected.",size="Saved XML size invalid.",
		sections="Saved XML sections invalid.",level="Saved level invalid.",identity="Saved path identity differs."}
	local notice=v.state=="preview_stale" and v.state or (v.state=="not_previewed" and (self.previewNotice=="acknowledged" or self.previewNotice=="previewed")) and v.state or self.previewNotice or v.state
	DrawString(x,y+22,"LEFT",14,"VAR","^7"..fitText(messages[notice] or messages.unavailable,width))
	if v.changes then
		drawRow(x,y+46,width,"Saved / backup level",number(v.currentLevel).." / "..number(v.backupLevel))
		drawRow(x,y+64,width,"Saved / backup XML bytes",number(v.currentBytes).." / "..number(v.backupBytes))
		drawRow(x,y+82,width,"Exact byte comparison",v.identical and "^2Identical" or "^xFFD080Different")
		local labels={Build="Build metadata / saved stats",Items="Equipment",Skills="Skill gems",Tree="Passive tree",Config="Configuration",Other="Other saved sections"}
		for i,key in ipairs({"Build","Items","Skills","Tree","Config","Other"}) do
			drawRow(x,y+82+i*18,width,labels[key],v.changes[key] and "^xFFD080Different" or "^7Same")
		end
		drawRow(x,y+208,width,"Native preservation / expires (s)","7/7 / "..number(v.remaining))
		drawRow(x,y+226,width,"Copy-test acknowledgement",v.dirty and "^xFFD080Unsaved changes - blocked"
			or v.state=="acknowledged" and "^2Acknowledged" or "^8Not acknowledged")
	end
	drawWrapped(x,y+256,width,"^xFFD080Saved XML structure only, not calculated build gains or live state.")
	drawWrapped(x,y+298,width,"^7Approval expires and is single-use. Only a separate recovery copy may be created.")
end

function AIOptimiserTabClass:DrawRecovery(x,y,width)
	local view=self:GetRecoveryView()
	local f,b=self.recoveryFixture,self.backupFixture
	drawRow(x,y,width,"Snapshot / backup self-checks",(f.ok and "^2" or "^1")..number(f.passed).."/"..number(f.total)
		.." ^7/ "..(b.ok and "^2" or "^1")..number(b.passed).."/"..number(b.total))
	local messages={not_captured="No saved-file snapshot in this session.",captured="Snapshot captured in memory.",
		identical="Saved file matches captured bytes.",changed="Saved file differs from captured bytes.",
		identity="Build identity changed; snapshot unavailable.",unavailable="Snapshot unavailable.",
		path="No supported saved XML path.",read="Saved file could not be read.",size="Saved file exceeds bounds or is empty.",
		format="Saved file XML format rejected.",sections="Required XML sections missing or duplicated.",
		level="Saved character level invalid.",fixture="Recovery self-check failed.",
		preservation="Preservation check failed; verification discarded.",already_captured="Existing snapshot retained.",
		backup_verified="Local backup integrity verified.",backup_missing="No backup for this saved path.",
		backup_invalid="Backup integrity or identity rejected.",backup_io="Backup storage unavailable.",
		backup_exists="Backup destination exists or is inaccessible; not replaced.",
		backup_temp="Temporary backup retained; inspect locally. No overwrite.",
		backup_platform="Backup publication supported on Windows only.",
		source_changed="Saved file changed after capture; backup not created."}
	DrawString(x,y+24,"LEFT",14,"VAR","^7"..fitText(messages[self.recoveryNotice or view.state] or messages.unavailable,width))
	if view.bytes then
		drawRow(x,y+48,width,"Snapshot level / bytes",number(view.level).." / "..number(view.bytes))
		drawRow(x,y+68,width,"Snapshot sections / preservation",number(view.sections).."/5 / "..number(view.categories).."/7")
	end
	if view.backup then
		local q=view.backup
		drawRow(x,y+98,width,"Verified backup level / bytes",number(q.level).." / "..number(q.bytes))
		drawRow(x,y+118,width,"Last backup verification preservation",number(q.categories).."/7")
		drawRow(x,y+138,width,"Saved file at last check",q.match=="identical" and "Identical" or q.match=="changed" and "Changed" or "Unknown")
		drawRow(x,y+158,width,"Backup check age (seconds)",number(os.time()-q.at))
	else
		DrawString(x,y+98,"LEFT",14,"VAR","^8No verified backup in this session.")
	end
	drawWrapped(x,y+190,width,"^xFFD080Saved file only - not proof of live or unsaved build state.")
	drawWrapped(x,y+232,width,"^7Local backup cannot replace the original. No restore or automatic changes.")
	drawWrapped(x,y+274,width,"^7Verify local backup after restart. Integrity checks detect corruption, not malicious tampering.")
end

function AIOptimiserTabClass:DrawWorkflow(x,y,width)
	local trade=self.build.itemsTab and self.build.itemsTab.tradeQuery
	local view={state="unavailable"}
	if trade then
		local ok,value=pcall(trade.AIGetWorkflowView,trade,self.build)
		if ok and type(value)=="table" then view=value end
	end
	local messages={not_observed="No workflow observation recorded yet.",paused="Local analysis opt-in missing.",
		invalid="Workflow display evidence invalid.",unavailable="Workflow status unavailable."}
	if messages[view.state] then
		drawWrapped(x,y,width,"^7"..messages[view.state])
		drawWrapped(x,y+52,width,"^7Use the existing locally approved offline workflow. This panel cannot dispatch requests or approve trade.")
		return
	end
	local historical=view.state=="returned"
	DrawString(x,y,"LEFT",14,"VAR",historical and "^xFFD080Historical workflow result - not current build proof"
		or view.state=="stale" and "^xFFD080Old observation - live status unknown" or "^7Last observed workflow progress")
	DrawString(x,y+20,"LEFT",14,"VAR","^7"..fitText("Workflow: "..view.id,width))
	drawRow(x,y+40,width,"Requested level / ceiling",number(view.expectedLevel).." / "..number(view.maxChaos).."c")
	drawRow(x,y+60,width,"Observation age (seconds)",number(view.age))
	if view.expectedLevel~=self.build.characterLevel then
		DrawString(x,y+80,"LEFT",14,"VAR","^xFFD080Current level differs from workflow scope")
	end
	local offset=y+104
	if not historical then
		local waiting={manual_approval="Local manual approval required",native_pending="Native child pending",
			other_pending="Different request outstanding",child_staged="Offline child staged",unknown="Unknown waiting state"}
		drawRow(x,offset,width,"Last observed state",waiting[view.waiting] or "Unknown")
		drawRow(x,offset+20,width,"Child engine",view.childKind or "Unknown")
		drawWrapped(x,offset+52,width,"^7Approval and cancellation remain in the existing local console workflow.")
		return
	end
	if view.status=="error" then
		DrawString(x,offset,"LEFT",14,"VAR","^1Workflow stopped: "..view.reason:gsub("_"," "))
		if view.diagnostic then
			local d=view.diagnostic
			drawRow(x,offset+22,width,"Phase / code",number(d.phase).." / "..number(d.code))
			drawRow(x,offset+42,width,"Preservation categories / affected",number(d.categories).." / "..number(d.category))
			drawRow(x,offset+62,width,"Native error line",number(d.errorLine))
		end
		drawWrapped(x,offset+92,width,"^7No validated workflow improvement. Inspect the existing local diagnostics.")
		return
	end
	DrawString(x,offset,"LEFT",14,"VAR","^7Previous workflow returned successfully")
	offset=offset+22
	drawRow(x,offset,width,"Evaluated / input required",number(view.evaluatedCount).." / "..number(view.inputRequiredCount))
	offset=offset+20
	for _,task in ipairs(view.tasks) do
		drawRow(x,offset,width,task.domain.." ("..task.engine..")",
			task.state=="evaluated" and "^7Evaluated" or "^xFFD080Input required")
		offset=offset+20
	end
	offset=offset+10
	drawRow(x,offset,width,"Allocated chaos","0")
	drawRow(x,offset+20,width,"Market / combined gain","Unconfirmed / unknown")
	drawRow(x,offset+40,width,"Dispatch / recommendation","Not authorized")
	drawWrapped(x,offset+68,width,"^7Historical observation only; no fresh build validation or execution authority.")
end

function AIOptimiserTabClass:Draw(viewPort,inputEvents)
	self.x,self.y = viewPort.x,viewPort.y
	self.width,self.height = viewPort.width,viewPort.height
	main:DrawBackground(viewPort)
	-- On very narrow viewports show a safe compact notice rather than
	-- overlapping buttons or clipping the native sidebar.
	local wide = self.width >= minWorkspaceWidth and self.height >= minWorkspaceHeight
	local layout=referenceWorkspace.layout(self.width,self.height)
	local refVisible=layout and self.panelId=="reference" and self.referenceWorkspaceFixture.ok
	local sidebar=wide or (refVisible and not layout.compact)
	for _, panel in ipairs(panels) do
		self.controls["panel_"..panel.id].shown = sidebar
	end
	local compactNav=self.controls.reference_compact_nav
	compactNav.shown=layout~=nil and not sidebar
	if compactNav.shown then
		compactNav.width=self.width-28;compactNav:CheckDroppedWidth(false);compactNav:SelByValue(self.panelId,"id")
	end
	if self.referenceContribution and (self.panelId=="reference" or self.referenceContribution.validation) then self:PollReferenceExperiments() end
	for _,id in ipairs({"overview","checks","integration"}) do
		self.controls["dashboard_"..id].shown=wide and self.panelId=="dashboard"
	end
	for _,id in ipairs({"budget","target","focus","apply","reset","replication_budget","replication_league","replication_apply"}) do
		self.controls["settings_"..id].shown=function() return wide and self.panelId=="settings" end
	end
	for _,id in ipairs({"results","approval","previous","next"}) do
		local key=id
		self.controls["equipment_"..id].shown=function()
			return wide and self.panelId=="equipment" and
				((key=="results" or key=="approval") or self.equipmentPage=="results")
		end
	end
	for _,id in ipairs({"results","changes","previous","next"}) do
		self.controls["passive_"..id].shown=function() return wide and self.panelId=="passives" end
	end
	for _,id in ipairs({"results","changes","checks","previous","next"}) do
		self.controls["gem_"..id].shown=function() return wide and self.panelId=="skills" and self.height>=440 end
	end
	for _,id in ipairs({"routes","steps","states","previous","next"}) do
		self.controls["progression_"..id].shown=function() return wide and self.panelId=="progression" and self.height>=580 and self.width>=600 end
	end
	for _,id in ipairs({"allocations","marginal","frontier","previous","next"}) do
		self.controls["budget_"..id].shown=function() return wide and self.panelId=="budget" and self.height>=540 and self.width>=640 end
	end
	for _,id in ipairs({"status","recovery","preview","copy"}) do
		self.controls["workflow_"..id].shown=function() return wide and self.panelId=="workflow" end
	end
	for _,id in ipairs({"capture","compare","backup","verify_backup"}) do
		self.controls["recovery_"..id].shown=function()
			return wide and self.panelId=="workflow" and self.workflowPage=="recovery"
		end
	end
	for _,id in ipairs({"preview","approve","cancel"}) do
		self.controls["preview_"..id].shown=function()
			return wide and self.panelId=="workflow" and self.workflowPage=="preview"
		end
	end
	for _,id in ipairs({"publish","verify"}) do
		self.controls["copy_"..id].shown=function()
			return wide and self.panelId=="workflow" and self.workflowPage=="copy"
		end
	end
	for _,id in ipairs({"capture","clear","targets","normalise","contribution","plan","prices","market","modifiers","alternatives","search","validation","currency","details"}) do
		self.controls["reference_"..id].shown=false
	end
	for _,id in ipairs({"path","browse","view","action","apply","primary","scroll"}) do self.controls["reference_"..id].shown=not not refVisible end
	if refVisible then
		local function place(control,rect)
			control.x,control.y,control.width,control.height=unpack(rect)
			if control.CheckDroppedWidth then control:CheckDroppedWidth(false) end
		end
		place(self.controls.reference_path,layout.path);place(self.controls.reference_browse,layout.browse)
		place(self.controls.reference_view,layout.page);place(self.controls.reference_primary,layout.run)
		place(self.controls.reference_action,layout.action);place(self.controls.reference_apply,layout.apply)
		place(self.controls.reference_scroll,layout.scroll)
	end
	-- Release a now-hidden control after a page or window size change.
	if self.selControl and not self.selControl:IsShown() then
		if self.selControl.dropped then self.selControl.dropped=false end
		self:SelectControl()
	end
	local previousPanel=self.panelId
	self:ProcessControlsInput(inputEvents,viewPort)
	if previousPanel~=self.panelId then return end
	SetDrawColor(1,1,1)
	if not wide and not refVisible then
		drawWrapped(self.x+8,self.y+12,math.max(1,self.width-16),
			"AI Optimiser: enlarge to 660 x 580 for other panels. Reference workspace supports 480 x 380.")
		self:DrawControls(viewPort)
		return
	end
	DrawString(self.x+12,self.y+12,"LEFT",22,"VAR","AI Optimiser")
	DrawString(self.x+12,self.y+40,"LEFT",16,"VAR","^8Read-only analysis / session preferences")
	SetDrawColor(0.22,0.22,0.22)
	if refVisible and layout.compact then DrawImage(nil,self.x+4,self.y+98,self.width-8,self.height-106)
	else DrawImage(nil,self.x+184,self.y+72,self.width-196,self.height-84) end
	SetDrawColor(1,1,1)
	local panel = self.panels[self.panelId] or self.panels.dashboard
	if not (refVisible and layout.compact) then DrawString(self.x+196,self.y+84,"LEFT",18,"VAR",panel.label) end
	if panel.id=="reference" then
		if refVisible then self:DrawReferenceWorkspace(layout,inputEvents)
		else drawWrapped(self.x+196,self.y+110,self.width-220,"Reference workspace self-check failed.") end
		self:DrawControls(viewPort)
		return
	end
	if panel.id=="workflow" then
		if self.height<560 or self.width<660 then drawWrapped(self.x+196,self.y+116,self.width-220,"Enlarge the window to view workflow status.")
		elseif self.workflowPage=="copy" then self:DrawRecoveryCopy(self.x+196,self.y+180,self.width-220)
		elseif self.workflowPage=="preview" then self:DrawRecoveryPreview(self.x+196,self.y+180,self.width-220)
		elseif self.workflowPage=="recovery" then self:DrawRecovery(self.x+196,self.y+214,self.width-220)
		else self:DrawWorkflow(self.x+196,self.y+140,self.width-220) end
		self:DrawControls(viewPort)
		return
	end
	if panel.id=="budget" then
		if self.height<540 or self.width<640 then drawWrapped(self.x+196,self.y+116,self.width-220,"Enlarge the window to view budget scenarios.")
		else self:DrawBudget(self.x+196,self.y+140,self.width-220) end
		self:DrawControls(viewPort)
		return
	end
	if panel.id=="progression" then
		if self.height<580 or self.width<600 then drawWrapped(self.x+196,self.y+116,self.width-220,"Enlarge the window to view progression scenarios.")
		else self:DrawProgression(self.x+196,self.y+140,self.width-220) end
		self:DrawControls(viewPort)
		return
	end
	if panel.id=="skills" then
		if self.height<440 then drawWrapped(self.x+196,self.y+116,self.width-220,"Enlarge the window to view gem comparisons.")
		else self:DrawGems(self.x+196,self.y+140,self.width-220) end
		self:DrawControls(viewPort)
		return
	end
	if panel.id=="passives" then
		self:DrawPassives(self.x+196,self.y+140,self.width-220)
		self:DrawControls(viewPort)
		return
	end
	if panel.id=="equipment" then
		self:DrawEquipment(self.x+196,self.y+140,self.width-220)
		self:DrawControls(viewPort)
		return
	end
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
