-- Local historical display only. Never restores authority, current calculation
-- state, approvals, requests, equipment, or saved builds.
local json=require("dkjson")
local M={}
local kinds={"equipment","passive","assessment","gem","progression","budget"}
local baselineKeys={"CombinedDPS","TotalEHP","Life","Mana","LifeUnreserved","ManaUnreserved",
	"Str","Dex","Int","FireResist","ColdResist","LightningResist","ChaosResist","HitChance","CritChance"}
local metricKeys={"CombinedDPS","TotalEHP","Life","Mana","AIAssessmentPreservation","AIPassiveRank","AIPassiveGainPerChange"}
local maxBytes=131072
local function finite(v)
	return type(v)=="number" and v==v and math.abs(v)<math.huge
end
local function int(v,min,max)
	return finite(v) and v%1==0 and v>=min and v<=max
end
local function clean(v,max)
	if type(v)~="string" then return nil end
	return v:gsub("[^ -~]","?"):gsub("%^"," "):sub(1,max)
end
local function nums(source,keys)
	local out={}
	if type(source)=="table" then
		for _,key in ipairs(keys) do
			if finite(source[key]) then out[key]=source[key] end
		end
	end
	return out
end
function M.key(build)
	local path=build and build.dbFileName
	if type(path)~="string" or #path==0 or #path>4096 then return nil end
	return path
end
function M.baseline(build)
	return nums(build and build.calcsTab and build.calcsTab.mainOutput,baselineKeys)
end
function M.matches(record,build)
	if not record or M.key(build)~=record.buildKey or build.buildFlag
		or record.level~=build.characterLevel then return false end
	local old,current=record.baseline,M.baseline(build)
	for _,key in ipairs({"CombinedDPS","TotalEHP","Life"}) do
		if not finite(old[key]) or not finite(current[key]) then return false end
	end
	for _,key in ipairs(baselineKeys) do
		if old[key]~=current[key] then return false end
	end
	return true -- selected numeric baseline only; NEVER full identity proof
end
local function nodes(list)
	if type(list)~="table" or #list>64 then return nil end
	local out={}
	for _,node in ipairs(list) do
		if type(node)~="table" or not int(node.id,0,2147483647) then return nil end
		out[#out+1]={id=node.id,name=clean(node.name,80)}
	end
	return out
end
-- Gem history stores only the bounded display projection. Proposed saved
-- values are not proof of actual current gems after a restart or a rejection.
local gemMetrics={"CombinedDPS","TotalEHP","Life","ManaUnreserved","LifeUnreserved","CritChance",
	"AIGemRank","AIGemGainPerChange","AIGemCompatibility","AIGemResourceStatus",
	"AIGemRequirementsMet","AIGemSocketsMet","AIGemSupportsMet","AIGemTriggersMet",
	"AIGemMainSkillMet","AIGemActiveSkillsMet","AIGemItemsMet","AIGemAttributesMet",
	"AIGemResourceReservationMet","AIGemResourceActivationMet","AIResourceCalculatedCount",
	"AIResourceSkillCount","AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin",
	"AIGemResourceUnaffordableSkills","AIGemAppliedChangedSupports","AIGemChangedSupports"}
local function gemChanges(changes)
	if type(changes)~="table" or #changes>3 then return nil end
	local result={}
	for _,c in ipairs(changes) do
		if type(c)~="table" or not int(c.group,1,100) or not int(c.index,1,100)
			or not int(c.oldLevel,1,100) or not int(c.oldQuality,0,100)
			or not int(c.level,1,41) or not int(c.quality,0,23)
			or type(c.oldName)~="string" or type(c.name)~="string" then return nil end
		result[#result+1]={group=c.group,index=c.index,oldName=clean(c.oldName,160),
			name=clean(c.name,160),oldLevel=c.oldLevel,oldQuality=c.oldQuality,
			level=c.level,quality=c.quality}
	end
	return result
end
local function projectGem(view)
	if view.preservation~=7 or type(view.reference)~="table" or type(view.rows)~="table"
		or #view.rows<2 or #view.rows>5 or type(view.changes)~="table" then return nil end
	local out={preservation=7,reference=nums(view.reference,gemMetrics),rows={},changes={}}
	local seen={}
	for _,row in ipairs(view.rows) do
		if type(row)~="table" or type(row.id)~="string" or #row.id>64
			or not row.id:match("^[%w_-]+$") or seen[row.id]
			or (row.status~="evaluated" and row.status~="rejected") then return nil end
		seen[row.id]=true
		local changes=gemChanges(view.changes[row.id])
		if not changes or (row.id=="reference" and #changes~=0)
			or (row.id~="reference" and #changes<1) then return nil end
		local r={id=row.id,status=row.status,stats={}}
		if row.status=="evaluated" then
			if not finite(row.score) and row.score~=nil then return nil end
			r.score=row.score
			r.stats=nums(row.stats,gemMetrics)
		elseif int(row.code,0,999) then r.code=row.code end
		out.rows[#out.rows+1]=r
		out.changes[row.id]=changes
	end
	if not seen.reference then return nil end
	return out
end
-- Future-level scenarios are historical display data, never executable plans.
local progressionMetrics={"CombinedDPS","TotalEHP","Life","Mana","LifeReserved","ManaReserved",
	"LifeUnreserved","ManaUnreserved","score","compat","resources","structure","coverage",
	"levelGate","pointsMet","gemMet","referenceGate","skillCount","calculatedCount"}
local function progressionId(v,max)
	return type(v)=="string" and #v>0 and #v<=max and v:match("^[%w_-]+$")~=nil
end
local function progressionGate(v)
	return v==-1 or v==0 or v==1
end
local function projectProgression(view)
	if view.preservation~=7 or not int(view.expectedLevel,1,99)
		or not int(view.targetLevel,view.expectedLevel+1,math.min(100,view.expectedLevel+6))
		or not int(view.expectedPointsUsed,0,300) or not int(view.maxChaos,1,10000)
		or type(view.states)~="table" or #view.states<1 or #view.states>24
		or type(view.rows)~="table" or #view.rows<2 or #view.rows>9
		or type(view.labels)~="table" then return nil end
	local out={preservation=7,expectedLevel=view.expectedLevel,targetLevel=view.targetLevel,
		expectedPointsUsed=view.expectedPointsUsed,maxChaos=view.maxChaos,states={},rows={},labels={}}
	local catalog=0
	for id,label in pairs(view.labels) do
		if not progressionId(id,32) or type(label)~="string" then return nil end
		catalog=catalog+1
		if catalog>6 then return nil end
		out.labels[id]=clean(label,160)
	end
	local lookup={}
	for _,s in ipairs(view.states) do
		if type(s)~="table" or not int(s.level,view.expectedLevel+1,view.targetLevel)
			or type(s.key)~="string" or #s.key<1 or #s.key>197 or not s.key:match("^[%w_+%-]+$")
			or not progressionGate(s.gate) or s.preservation~=7 or (s.available~=0 and s.available~=1)
			or (s.available==0 and s.gate~=-1) then return nil end
		local key=s.level..":"..s.key
		if lookup[key] then return nil end
		local r=s.available==1 and nums(s,progressionMetrics) or {}
		if s.available==1 then
			for _,k in ipairs(progressionMetrics) do if not finite(r[k]) then return nil end end
		end
		r.key,r.level,r.gate,r.preservation,r.available=s.key,s.level,s.gate,7,s.available
		out.states[#out.states+1]=r
		lookup[key]=r
	end
	for level=view.expectedLevel+1,view.targetLevel do
		if not lookup[level..":reference"] then return nil end
	end
	local seen={}
	for i,row in ipairs(view.rows) do
		if type(row)~="table" or not progressionId(row.id,32) or seen[row.id] or row.rank~=i
			or not progressionGate(row.gate) or not progressionGate(row.affordable)
			or type(row.steps)~="table" or #row.steps>6 or row.actionCount~=#row.steps
			or type(row.checkpoints)~="table" or #row.checkpoints~=view.targetLevel-view.expectedLevel then return nil end
		seen[row.id]=true
		local r=nums(row,{"rank","gate","affordable","actionCount","earlyScore","finalScore","totalCost","remaining","frontier"})
		r.id,r.steps,r.checkpoints=row.id,{},{}
		local used={}
		for _,step in ipairs(row.steps) do
			if type(step)~="table" or not progressionId(step.id,32) or not out.labels[step.id] or used[step.id]
				or not int(step.level,view.expectedLevel+1,view.targetLevel) or not progressionGate(step.gate)
				or not progressionGate(step.nativeGate) or not progressionGate(step.affordable) then return nil end
			used[step.id]=true
			local p=nums(step,{"level","gate","nativeGate","affordable","totalCost","remaining","score","delta"})
			p.id=step.id
			r.steps[#r.steps+1]=p
		end
		for n,c in ipairs(row.checkpoints) do
			if type(c)~="table" or c.level~=view.expectedLevel+n or type(c.key)~="string"
				or not lookup[c.level..":"..c.key] or not progressionGate(c.gate) then return nil end
			local p=nums(c,{"level","gate","score"})
			p.key=c.key
			r.checkpoints[#r.checkpoints+1]=p
		end
		out.rows[#out.rows+1]=r
	end
	if not seen.reference then return nil end
	return out
end
-- Separate offline budget history: no raw items, market claims or eligibility.
local budgetMetrics={"CombinedDPS","TotalEHP","Life","ManaUnreserved","AIBudgetAffordable",
	"AIBudgetCompatibilityMet","AIBudgetResourceMet","AIBudgetReferenceMet",
	"AIBudgetPreservationMet","AIBudgetSkillsMet","AIBudgetItemsMet","AIResourceCalculatedCount",
	"AIResourceSkillCount","AttributeRequirementsMet","ElementalResistanceCapsMet"}
local budgetClasses={validated_scenario=true,retain_current=true,incompatible=true,unverified=true,
	no_improvement=true,unknown_price=true,slot_conflict=true,over_budget=true}
local function projectBudget(view)
	if view.preservation~=7 or not int(view.maxChaos,1,10000)
		or not progressionGate(view.referenceGate) or type(view.reference)~="table"
		or type(view.rows)~="table" or #view.rows<2 or #view.rows>8
		or type(view.marginal)~="table" or #view.marginal>12
		or type(view.labels)~="table" then return nil end
	local out={preservation=7,maxChaos=view.maxChaos,referenceGate=view.referenceGate,
		reference=nums(view.reference,budgetMetrics),rows={},marginal={},labels={},
		rawFrontier={},validatedFrontier={}}
	local count=0
	for id,label in pairs(view.labels) do
		if not progressionId(id,64) or type(label)~="string" then return nil end
		count=count+1
		if count>3 then return nil end
		out.labels[id]=clean(label,120)
	end
	local seen={}
	for i,row in ipairs(view.rows) do
		if type(row)~="table" or type(row.id)~="string" or #row.id<1 or #row.id>194
			or not row.id:match("^[%w_+%-]+$") or seen[row.id] or row.rank~=i
			or not budgetClasses[row.classification] or not progressionGate(row.validation) then return nil end
		local r=nums(row,{"rank","cost","remaining","gain","perChaos","validation"})
		r.id,r.classification=row.id,row.classification
		r.stats=nums(row.stats,budgetMetrics)
		out.rows[#out.rows+1]=r
		seen[row.id]=r
	end
	if not seen.current or not seen[view.best] or view.best~=out.rows[1].id then return nil end
	out.best=view.best
	local edges={}
	for _,e in ipairs(view.marginal) do
		if type(e)~="table" or not seen[e.from] or not seen[e.to] or not out.labels[e.added]
			or (e.known~=0 and e.known~=1) or (e.validated~=0 and e.validated~=1)
			or not finite(e.cost) or e.cost<=0 or not finite(e.remaining) then return nil end
		local key=e.from..":"..e.to
		if edges[key] then return nil end
		edges[key]=true
		local r=nums(e,{"cost","remaining","known","validated","gain","perChaos","returnStatus",
			"standaloneGain","interaction","interactionStatus","priorAverage","efficiencyChange","efficiencyStatus"})
		r.from,r.to,r.added=e.from,e.to,e.added
		out.marginal[#out.marginal+1]=r
	end
	for _,kind in ipairs({"rawFrontier","validatedFrontier"}) do
		local list=view[kind]
		if type(list)~="table" or #list>#out.rows then return nil end
		local used={}
		for _,id in ipairs(list) do
			if not seen[id] or used[id] or not finite(seen[id].gain) or not finite(seen[id].cost)
				or (kind=="validatedFrontier" and seen[id].validation~=1) then return nil end
			used[id]=true
			out[kind][#out[kind]+1]=id
		end
	end
	return out
end
-- Project through the same bounded whitelist on write and read. Do not
-- serialise live objects, raw item text, or executable candidate inputs.
function M.project(kind,view)
	if type(view)~="table" then return nil end
	if kind=="assessment" then
		if type(view.stats)~="table" or view.stats.AIAssessmentPreservation~=7 then return nil end
		return {stats=nums(view.stats,metricKeys),preservation=7}
	end
	if kind=="gem" then return projectGem(view) end
	if kind=="progression" then return projectProgression(view) end
	if kind=="budget" then return projectBudget(view) end
	if kind~="equipment" and kind~="passive" then return nil end
	if view.preservation~=7 or type(view.rows)~="table" or #view.rows<1 or #view.rows>32
		or type(view.reference)~="table" then return nil end
	local out={preservation=7,reference=nums(view.reference,metricKeys),rows={},changes={}}
	if kind=="equipment" then
		if view.kind~="budget" and view.kind~="trade_search" then return nil end
		out.kind=view.kind
		if finite(view.maxChaos) then out.maxChaos=view.maxChaos end
	end
	for _,row in ipairs(view.rows) do
		if type(row)~="table" or type(row.id)~="string" or #row.id>256 or #row.id==0 then return nil end
		local r=nums(row,{"score","gain","rank","cost","remaining","perChaos","pointsAdded","refundsRequired","pointsAfter"})
		r.id=clean(row.id,256)
		r.stats=nums(row.stats,metricKeys)
		r.status=clean(row.status,32)
		if kind=="equipment" then
			local labels={}
			for id in row.id:gmatch("[^+]+") do
				labels[#labels+1]=clean(type(view.labels)=="table" and view.labels[id],80) or clean(id,80)
			end
			r.label=clean(row.label,160) or clean(table.concat(labels," + "),160)
		else
			local change=type(view.changes)=="table" and view.changes[row.id]
			if not change and row.id=="reference" then change={add={},remove={}} end
			if type(change)~="table" then return nil end
			local add,remove=nodes(change.add),nodes(change.remove)
			if not add or not remove then return nil end
			out.changes[r.id]={add=add,remove=remove}
		end
		out.rows[#out.rows+1]=r
	end
	return out
end
local function pathFor(dir,key,kind,slot)
	-- Hash only for a bounded filename. Exact stored path equality prevents
	-- collisions from displaying another saved build's evidence.
	local h=5381
	for i=1,#key do h=(h*33+key:byte(i))%4294967296 end
	return dir.."ui-history-v1-"..string.format("%.0f",h).."-"..kind.."-"..slot..".json"
end
local function read(dir,key,kind,slot)
	local file=io.open(pathFor(dir,key,kind,slot),"rb")
	if not file then return nil end
	local raw=file:read(maxBytes+1)
	file:close()
	if not raw or #raw>maxBytes then return nil end
	local ok,r,pos,err=pcall(json.decode,raw)
	if not ok or err or type(r)~="table" or type(pos)~="number"
		or raw:sub(pos):find("%S") or r.version~=1 or r.buildKey~=key or r.kind~=kind
		or not int(r.serial,1,9007199254740990) or not int(r.level,1,100)
		or not int(r.observedAt,1,9007199254740990) or type(r.baseline)~="table"
		or type(r.id)~="string" or #r.id>64 or not r.id:match("^[%w_-]+$") then return nil end
	local projected,data=pcall(M.project,kind,r.data)
	if not projected or not data then return nil end
	return {version=1,buildKey=key,kind=kind,serial=r.serial,level=r.level,
		observedAt=r.observedAt,id=r.id,baseline=nums(r.baseline,baselineKeys),data=data}
end
local function latest(dir,key,kind)
	local a,b=read(dir,key,kind,1),read(dir,key,kind,2)
	if a and (not b or a.serial>=b.serial) then return a,2 end
	return b,1
end
function M.load(dir,build)
	local key=M.key(build)
	local records={}
	if key then
		for _,kind in ipairs(kinds) do records[kind]=latest(dir,key,kind) end
	end
	return records
end
function M.store(dir,build,kind,id,view,observedAt)
	local key=M.key(build)
	if not key or build.buildFlag or not int(build.characterLevel,1,100)
		or type(id)~="string" or #id>64 or not id:match("^[%w_-]+$")
		or not int(observedAt,1,9007199254740990) then return nil end
	local data=M.project(kind,view)
	if not data then return nil end
	local previous,slot=latest(dir,key,kind)
	local serial=previous and previous.serial+1 or 1
	if not int(serial,1,9007199254740990) then return nil end
	local record={version=1,buildKey=key,kind=kind,serial=serial,id=id,observedAt=observedAt,
		level=build.characterLevel,baseline=M.baseline(build),data=data}
	local ok,encoded=pcall(json.encode,record)
	if not ok or type(encoded)~="string" or #encoded>maxBytes then return nil end
	local path=pathFor(dir,key,kind,slot)
	local file=io.open(path..".tmp","wb")
	if not file then return nil end
	local wrote=file:write(encoded)
	local closed=file:close()
	if not wrote or not closed then os.remove(path..".tmp"); return nil end
	-- Replace only the older slot. Windows rename cannot reliably replace
	-- an existing file; newest complete slot survives a failed write.
	os.remove(path)
	if not os.rename(path..".tmp",path) then os.remove(path..".tmp"); return nil end
	return record
end
function M.fixture()
	local stats={CombinedDPS=100,TotalEHP=50,Life=10}
	local build={dbFileName="test.xml",characterLevel=78,calcsTab={mainOutput=stats}}
	local view={kind="budget",preservation=7,reference=stats,rows={{id="a",score=1,stats=stats}},labels={a="Test"}}
	local data=M.project("equipment",view)
	local record={buildKey="test.xml",level=78,baseline=M.baseline(build)}
	local checks={not not (data and data.rows[1].label=="Test"),M.project("equipment",data)~=nil,
		M.project("equipment",{preservation=6})==nil,M.matches(record,build)}
	build.characterLevel=79; checks[#checks+1]=not M.matches(record,build)
	build.characterLevel=78; stats.Life=11; checks[#checks+1]=not M.matches(record,build)
	stats.Life=10; build.dbFileName="other.xml"; checks[#checks+1]=not M.matches(record,build)
	local passed=0
	for _,check in ipairs(checks) do if check then passed=passed+1 end end
	return passed,7
end
-- Pure integration checks for newer display projections; no file or build writes.
function M.integrationFixture()
	local passed,total=0,0
	local function check(value) total=total+1; if value then passed=passed+1 end end
	local function project(kind,v)
		local ok,r=pcall(M.project,kind,v)
		return ok and r or nil
	end
	local stats={CombinedDPS=100,TotalEHP=50,Life=10}
	local assessment=project("assessment",{stats={CombinedDPS=100,AIAssessmentPreservation=7,secret="not display"}})
	check(assessment and assessment.stats.CombinedDPS==100 and assessment.stats.secret==nil)
	check(project("assessment",assessment)~=nil)
	check(project("assessment",{stats={AIAssessmentPreservation=6}})==nil)
	local passive={preservation=7,reference=stats,rows={{id="reference",score=0,stats=stats},{id="swap",score=1,stats=stats}},
		changes={swap={add={{id=1,name="A"}},remove={{id=2,name="B"}}}}}
	local p=project("passive",passive)
	check(p and #p.changes.swap.add==1 and project("passive",p)~=nil)
	passive.changes.swap.add[1].id=-1
	check(project("passive",passive)==nil)
	local gem={preservation=7,reference=stats,rows={{id="reference",status="evaluated",stats=stats},
		{id="quality",status="evaluated",score=1,stats={CombinedDPS=101,AIGemRecommendationEligible=1}}},
		changes={reference={},quality={{group=1,index=1,oldName="Gem",name="Gem",oldLevel=17,oldQuality=0,level=17,quality=20}}}}
	local g=project("gem",gem)
	check(g and g.rows[2].stats.AIGemRecommendationEligible==nil and g.changes.quality[1].quality==20)
	check(project("gem",g)~=nil)
	gem.rows[2].id="reference"
	check(project("gem",gem)==nil)
	local route={preservation=7,expectedLevel=78,targetLevel=79,expectedPointsUsed=101,maxChaos=1,
		labels={gem="Gem"},states={{key="reference",level=79,gate=-1,preservation=7,available=0},
		{key="gem",level=79,gate=-1,preservation=7,available=0}},rows={
		{id="reference",rank=1,gate=-1,affordable=1,actionCount=0,steps={},checkpoints={{level=79,key="reference",gate=-1}}},
		{id="upgrade",rank=2,gate=-1,affordable=1,actionCount=1,recommendationEligible=1,
		steps={{id="gem",level=79,gate=-1,nativeGate=-1,affordable=1}},checkpoints={{level=79,key="gem",gate=-1}}}}}
	local r=project("progression",route)
	check(r and r.rows[2].recommendationEligible==nil and r.states[2].score==nil)
	check(project("progression",r)~=nil)
	route.rows[2].checkpoints[1].key="missing"
	check(project("progression",route)==nil)
	local b={preservation=7,maxChaos=1,referenceGate=1,reference=stats,best="item",labels={item="Item"},
		rows={{id="item",rank=1,classification="validated_scenario",validation=1,gain=1,cost=0.4,eligible=1,marketConfirmed=0},
		{id="current",rank=2,classification="retain_current",validation=1,gain=0,cost=0}},
		marginal={{from="current",to="item",added="item",cost=0.4,remaining=0.6,known=1,validated=1,gain=1}},
		rawFrontier={"current","item"},validatedFrontier={"current","item"}}
	local v=project("budget",b)
	check(v and v.rows[1].eligible==nil and v.rows[1].marketConfirmed==nil)
	check(project("budget",v)~=nil)
	b.rows[1].validation=0
	check(project("budget",b)==nil)
	return passed,total
end
return M
