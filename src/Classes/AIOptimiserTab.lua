-- Path of Building
--
-- Dedicated AI Optimiser workspace. Stage 4.3 architecture only.
-- Session-local navigation; no calculator, mailbox, network or save actions.
local AIOptimiserTabClass = newClass("AIOptimiserTab", "ControlHost", "Control")

-- Stable panel IDs for subsequent stages. Only navigation is implemented.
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

function AIOptimiserTabClass:AIOptimiserTab(build)
	self:ControlHost()
	self:Control()
	self.build = build
	self.panelId = "dashboard"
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
	return self
end

function AIOptimiserTabClass:SelectPanel(id)
	if type(id) ~= "string" or not self.panels[id] then return false end
	self.panelId = id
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

function AIOptimiserTabClass:Draw(viewPort,inputEvents)
	self.x,self.y = viewPort.x,viewPort.y
	self.width,self.height = viewPort.width,viewPort.height
	main:DrawBackground(viewPort)
	-- On very narrow viewports show a safe compact notice rather than
	-- overlapping buttons or clipping the native sidebar.
	local wide = self.width >= 520 and self.height >= 360
	for _, panel in ipairs(panels) do
		self.controls["panel_"..panel.id].shown = wide
	end
	self:ProcessControlsInput(inputEvents,viewPort)
	SetDrawColor(1,1,1)
	if not wide then
		drawWrapped(self.x+8,self.y+12,math.max(1,self.width-16),
			"AI Optimiser: enlarge the window to view the workspace.")
		return
	end
	DrawString(self.x+12,self.y+12,"LEFT",22,"VAR","AI Optimiser")
	DrawString(self.x+12,self.y+40,"LEFT",16,"VAR","^8Read-only workspace")
	SetDrawColor(0.22,0.22,0.22)
	DrawImage(nil,self.x+184,self.y+72,self.width-196,self.height-84)
	SetDrawColor(1,1,1)
	local panel = self.panels[self.panelId] or self.panels.dashboard
	DrawString(self.x+196,self.y+84,"LEFT",18,"VAR",panel.label)
	drawWrapped(self.x+196,self.y+116,self.width-208,panel.description)
	drawWrapped(self.x+196,self.y+176,self.width-208,
		"Panel planned. Native calculations and workflow actions are not enabled in this workspace yet.")
	drawWrapped(self.x+196,self.y+244,self.width-208,
		"Existing PoB tools and the local bridge continue to operate independently.")
	self:DrawControls(viewPort)
end
