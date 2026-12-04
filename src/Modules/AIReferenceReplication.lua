-- Stage 4.5 reference intake. No build loader, file write, mailbox or trade access.
-- XML PlayerStat entries are deliberately ignored. Native target evidence must
-- come from a future isolated evaluator, not a user assertion or generic report.
local M={}
local recovery=require("Modules.AIRecoverySnapshot")
local function integer(n) return type(n)=="number" and n%1==0 and n>=1 and n<=1000000 end
local function finite(n) return type(n)=="number" and n==n and math.abs(n)<math.huge end
local function token(s) return type(s)=="string" and #s>0 and #s<=80 and not s:find("[^%w_.%-]") end
local function pathKey(path)
	if type(path)~="string" or #path>4096 or path:find("[%c]") then return nil end
	local p=path:gsub("\\","/")
	if not p:match("^%a:/") or p:sub(-4):lower()~=".xml" or p:sub(4):find("[:*?\"<>|]") or p:find("//",1,true) then return nil end
	for part in p:sub(4):gmatch("[^/]+") do
		if part=="." or part==".." or part:match("[%. ]$") then return nil end
	end
	return p:lower()
end
local function attrs(node)
	return type(node)=="table" and type(node.attrib)=="table" and node.attrib or {}
end
local function selected(section,tag,key)
	local id=tonumber(attrs(section)[key])
	if not integer(id) then return nil end
	local match,seen=nil,{}
	for _,node in ipairs(section) do
		if type(node)=="table" and node.elem==tag then
			local n=tonumber(attrs(node).id)
			if not integer(n) or seen[n] then return nil end
			seen[n]=true
			if n==id then match=node end
		end
	end
	return match,id
end
function M.inspect(raw,gameVersion,versions)
	local meta,why=recovery.inspect(raw)
	if not meta then return nil,why end
	local ok,xml,err=pcall(common.xml.ParseXML,raw)
	if not ok or err or type(xml)~="table" or type(xml[1])~="table" or xml[1].elem~="PathOfBuilding" then return nil,"format" end
	local sections={}
	for _,node in ipairs(xml[1]) do
		if type(node)=="table" then sections[node.elem]=node end
	end
	local build=attrs(sections.Build)
	if not token(gameVersion) or build.targetVersion~=gameVersion then return nil,"game_version" end
	local index=tonumber(attrs(sections.Tree).activeSpec)
	if not integer(index) then return nil,"selection" end
	local specs={}
	for _,node in ipairs(sections.Tree) do
		if type(node)=="table" and node.elem=="Spec" then specs[#specs+1]=node end
	end
	local treeVersion=attrs(specs[index]).treeVersion
	if not token(treeVersion) or type(versions)~="table" or not versions[treeVersion] then return nil,"tree_version" end
	local items,itemId=selected(sections.Items,"ItemSet","activeItemSet")
	local skills,skillId=selected(sections.Skills,"SkillSet","activeSkillSet")
	local config,configId=selected(sections.Config,"ConfigSet","activeConfigSet")
	local group=tonumber(build.mainSkillIndex or build.mainSocketGroup)
	if not items or not skills or not config or not integer(group) then return nil,"selection" end
	local count=0
	for _,node in ipairs(skills) do if type(node)=="table" and node.elem=="Skill" then count=count+1 end end
	if group>count then return nil,"selection" end
	-- Explicit modern saved selections only. No silent legacy conversion.
	return {bytes=meta.bytes,level=meta.level,targetVersion=gameVersion,treeVersion=treeVersion,
		activeSpec=index,itemSet=itemId,skillSet=skillId,configSet=configId,mainGroup=group}
end
function M.capture(path,activePath,gameVersion,versions)
	local key=pathKey(path)
	if not key then return nil,"path" end
	if key==pathKey(activePath) then return nil,"active_build" end
	local saved,why=recovery.read(path)
	if not saved then return nil,why end
	local meta,reason=M.inspect(saved.raw,gameVersion,versions)
	if not meta then return nil,reason end
	return {path=saved.path,raw=saved.raw,meta=meta,capturedAt=saved.capturedAt}
end
function M.identity(a,b)
	return type(a)=="table" and type(b)=="table" and type(a.raw)=="string" and a.raw==b.raw
		and type(a.path)=="string" and a.path==b.path
end
function M.verify(snapshot,activePath,gameVersion,versions)
	if type(snapshot)~="table" then return nil,"identity" end
	local current,why=M.capture(snapshot.path,activePath,gameVersion,versions)
	if not current then return nil,why end
	if not M.identity(snapshot,current) then return nil,"changed" end
	return current
end
-- Context assumptions must eventually be a canonical native evaluator
-- projection of skill/part, enemy, buffs, charges, flasks, resource assumptions
-- and calculation mode. No producer is connected in this milestone increment.
local contextKeys={"sourceCommit","targetVersion","treeVersion","league","mode","assumptions"}
local function validContext(c,meta)
	return type(c)=="table" and type(meta)=="table" and type(c.sourceCommit)=="string"
		and #c.sourceCommit==40 and not c.sourceCommit:find("[^0-9a-f]")
		and c.targetVersion==meta.targetVersion and c.treeVersion==meta.treeVersion
		and type(c.league)=="string" and #c.league>0 and #c.league<=80 and not c.league:find("[%c]")
		and (c.mode=="sustained" or c.mode=="burst")
		and type(c.assumptions)=="string" and #c.assumptions>0 and #c.assumptions<=65536
end
function M.sameContext(a,b)
	if type(a)~="table" or type(b)~="table" then return false end
	for _,key in ipairs(contextKeys) do if a[key]==nil or a[key]~=b[key] then return false end end
	return true
end
local gates={"AttributeRequirementsMet","MainSkillManaAffordable","AIGemRequirementsMet","AIGemSocketsMet",
	"AIGemSupportsMet","AIGemActiveSkillsMet","AIGemTriggersMet","AIGemMainSkillMet","AIGemItemsMet",
	"AIGemResourceActivationMet","AIGemResourceReservationMet","AIGemResourceStatus","AIProgressionPointCeilingMet"}
-- Internal contract only: the future trusted evaluator must bind exact input
-- bytes and current context to this report. This is not authentication of an
-- externally supplied report. No UI or mailbox route calls targets().
function M.targets(snapshot,current,evidence)
	if not M.identity(snapshot,current) then return nil,"identity" end
	if type(evidence)~="table" or not M.identity(snapshot,evidence.snapshot) or not validContext(evidence.context,snapshot.meta) then
		return nil,"native_evidence_required"
	end
	local r=evidence.report
	local s=type(r)=="table" and r.baseline
	if type(s)~="table" or r.version~=1 or r.kind~="assessment" or r.status~="ok"
		or r.league~=evidence.context.league or s.CharacterLevel~=snapshot.meta.level
		or s.AIAssessmentPreservation~=7 or s.AIAssessmentReferenceMet~=1 then return nil,"assessment" end
	for _,key in ipairs(gates) do if s[key]~=1 then return nil,"compatibility" end end
	if not integer(s.AIResourceSkillCount) or s.AIResourceCalculatedCount~=s.AIResourceSkillCount then return nil,"coverage" end
	for _,key in ipairs({"CombinedDPS","TotalEHP"}) do
		if not finite(s[key]) or s[key]<=0 then return nil,"metric" end
	end
	for _,key in ipairs({"PhysicalMaximumHitTaken","ChaosMaximumHitTaken","Life","LifeUnreserved","Mana","ManaUnreserved"}) do
		if not finite(s[key]) or s[key]<0 then return nil,"metric" end
	end
	local context={}
	for _,key in ipairs(contextKeys) do context[key]=evidence.context[key] end
	return {minimumDPS=s.CombinedDPS,minimumEHP=s.TotalEHP,physicalMaxHit=s.PhysicalMaximumHitTaken,
		chaosMaxHit=s.ChaosMaximumHitTaken,life=s.Life,freeLife=s.LifeUnreserved,mana=s.Mana,
		freeMana=s.ManaUnreserved,context=context}
end
function M.fixture()
	local raw='<PathOfBuilding><Build level="78" targetVersion="3_0" mainSocketGroup="1"><PlayerStat stat="CombinedDPS" value="999999999"/></Build><Items activeItemSet="1"><ItemSet id="1"/></Items><Skills activeSkillSet="1"><SkillSet id="1"><Skill/></SkillSet></Skills><Tree activeSpec="1"><Spec treeVersion="3_30"/></Tree><Config activeConfigSet="1"><ConfigSet id="1"/></Config></PathOfBuilding>'
	local versions={["3_30"]=true}
	local function inspect(value) return M.inspect(value,"3_0",versions) end
	local meta=inspect(raw)
	local a={path="C:/reference.xml",raw=raw,meta=meta}
	local b={path=a.path,raw=raw,meta=meta}
	local c={sourceCommit=string.rep("a",40),targetVersion="3_0",treeVersion="3_30",league="Fixture",mode="sustained",assumptions="fixture only"}
	-- Disposable contract test using prior native regression values, not a
	-- mirror-tier reference and not a fresh calculation.
	local s={CharacterLevel=78,AIAssessmentPreservation=7,AIAssessmentReferenceMet=1,
		CombinedDPS=268125.72807,TotalEHP=14534.774782901,PhysicalMaximumHitTaken=7038,ChaosMaximumHitTaken=2932,
		Life=4477,LifeUnreserved=4134,Mana=695,ManaUnreserved=249,AIResourceSkillCount=11,AIResourceCalculatedCount=11}
	for _,key in ipairs(gates) do s[key]=1 end
	local e={snapshot=a,context=c,report={version=1,kind="assessment",status="ok",league="Fixture",baseline=s}}
	local t=M.targets(a,b,e)
	local checks={}
	local function check(v) checks[#checks+1]=not not v end
	check(meta and meta.level==78 and meta.bytes==#raw and meta.treeVersion=="3_30" and meta.mainGroup==1)
	check(meta and meta.CombinedDPS==nil and meta.TotalEHP==nil)
	check(inspect("")==nil)
	check(inspect('<!DOCTYPE PathOfBuilding>'..raw)==nil)
	check(inspect((raw:gsub('targetVersion="3_0"','targetVersion="old"')))==nil)
	check(inspect((raw:gsub('treeVersion="3_30"','treeVersion="unknown"')))==nil)
	check(inspect((raw:gsub('activeSpec="1"','activeSpec="2"')))==nil)
	check(inspect((raw:gsub('activeItemSet="1"','activeItemSet="2"')))==nil)
	check(inspect((raw:gsub('<ItemSet id="1"/>','<ItemSet id="1"/><ItemSet id="1"/>')))==nil)
	check(inspect((raw:gsub('mainSocketGroup="1"','mainSocketGroup="2"')))==nil)
	check(pathKey("C:\\Ref.xml")==pathKey("c:/ref.xml"))
	check(pathKey("//server/ref.xml")==nil and pathKey("C:/../ref.xml")==nil and pathKey("relative.xml")==nil)
	local denied,why=M.capture("C:/ref.xml","c:\\REF.xml","3_0",versions)
	check(denied==nil and why=="active_build")
	check(M.identity(a,b))
	check(not M.identity(a,{path=b.path,raw=raw.." "}))
	check(not M.identity(a,{path="C:/other.xml",raw=raw}))
	check(M.targets(a,b,nil)==nil)
	check(t and t.minimumDPS==s.CombinedDPS and t.minimumEHP==s.TotalEHP and t.physicalMaxHit==7038)
	check(M.targets(a,{path=b.path,raw=raw.." "},e)==nil)
	s.AIAssessmentPreservation=6; check(M.targets(a,b,e)==nil); s.AIAssessmentPreservation=7
	s.AIGemResourceStatus=0; check(M.targets(a,b,e)==nil); s.AIGemResourceStatus=1
	s.AIResourceCalculatedCount=10; check(M.targets(a,b,e)==nil); s.AIResourceCalculatedCount=11
	s.TotalEHP=math.huge; check(M.targets(a,b,e)==nil); s.TotalEHP=14534.774782901
	s.CombinedDPS=0; check(M.targets(a,b,e)==nil); s.CombinedDPS=268125.72807
	check(t and M.sameContext(t.context,c))
	c.mode="burst"; check(t and not M.sameContext(t.context,c)); c.mode="sustained"
	c.assumptions=""; check(M.targets(a,b,e)==nil)
	local passed=0
	for _,v in ipairs(checks) do if v then passed=passed+1 end end
	return passed,#checks
end
return M
