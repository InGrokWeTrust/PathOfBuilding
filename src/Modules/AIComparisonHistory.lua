-- Local historical display only. Never restores authority, current calculation
-- state, approvals, requests, equipment, or saved builds.
local json=require("dkjson")
local M={}
local kinds={"equipment","passive","assessment","gem"}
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
-- Project through the same bounded whitelist on write and read. Do not
-- serialise live objects, raw item text, or executable candidate inputs.
function M.project(kind,view)
	if type(view)~="table" then return nil end
	if kind=="assessment" then
		if type(view.stats)~="table" or view.stats.AIAssessmentPreservation~=7 then return nil end
		return {stats=nums(view.stats,metricKeys),preservation=7}
	end
	if kind=="gem" then return projectGem(view) end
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
	local data=M.project(kind,r.data)
	if not data then return nil end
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
return M
