-- Session-local exact-byte handoff to the quiet launcher's isolated calculator.
-- No remote mailbox, trade API, source path, or authoritative target publication.
local M={}
local maxJobs,maxXML,maxReport=128,8*1024*1024,512*1024
local pending,sequence=nil,0
local function finite(v) return type(v)=="number" and v==v and math.abs(v)<math.huge end
local function digest(v,n) return type(v)=="string" and #v==n and not v:find("[^0-9a-f]") end
local function session()
	local root=os.getenv("LOCALAPPDATA")
	local dir=os.getenv("POB_AI_REFERENCE_DIR")
	local commit=os.getenv("POB_AI_REFERENCE_COMMIT")
	if not root or not dir or not digest(commit,40) then return nil end
	root=root:gsub("\\","/"):gsub("/+$","").."/PoBTradeBridge/"
	dir=dir:gsub("\\","/")
	if dir:sub(1,#root):lower()~=root:lower() or not dir:sub(#root+1):match("^reference%-session%-[%w_%-]+$") then return nil end
	return dir.."/",commit
end
local keys={"CombinedDPS","TotalEHP","PhysicalMaximumHitTaken","ChaosMaximumHitTaken",
	"Life","LifeUnreserved","Mana","ManaUnreserved","AIAssessmentPreservation","AIAssessmentReferenceMet",
	"AIResourceSkillCount","AIResourceCalculatedCount","AttributeRequirementsMet","MainSkillManaAffordable",
	"AIGemRequirementsMet","AIGemSocketsMet","AIGemSupportsMet","AIGemActiveSkillsMet","AIGemTriggersMet",
	"AIGemMainSkillMet","AIGemItemsMet","AIGemResourceActivationMet","AIGemResourceReservationMet",
	"AIGemResourceStatus","AIProgressionPointCeilingMet"}
local function context(value)
	if type(value)~="table" or value.version~=1 then return nil end
	if value.status=="unavailable" then return {status="unavailable"} end
	if value.status~="captured" or type(value.assumptions)~="string" or #value.assumptions<1 or #value.assumptions>65536 then return nil end
	for _,k in ipairs({"skill","enemyBoss"}) do
		if type(value[k])~="string" or #value[k]<1 or #value[k]>160 or value[k]:find("[%c]") then return nil end
	end
	for _,k in ipairs({"part","enemyLevel","flasks","power","frenzy","endurance","rage"}) do
		if not finite(value[k]) or value[k]<0 or value[k]>1000000 then return nil end
	end
	if value.part%1~=0 or value.part<1 or value.part>1000 or value.enemyLevel%1~=0 or value.enemyLevel<1
		or value.enemyLevel>100 or value.flasks%1~=0 or value.flasks>5 then return nil end
	return value
end
-- Bounded local per-skill mechanic evidence. No raw XML, item text or paths.
local function mechanics(value,stats)
	if type(value)~="table" or value.version~=1 or (value.complete~=0 and value.complete~=1)
		or value.fixturePassed~=45 or value.fixtureTotal~=45 or type(value.rows)~="table" or #value.rows>24 then return nil end
	local root={version=true,complete=true,fixturePassed=true,fixtureTotal=true,rows=true}
	for k in pairs(value) do if not root[k] then return nil end end
	local count,main,status=0,0,1
	local required={skill=true,main=true,activation=true,manaReason=true,unsupported=true,manaException=true,sourceSlot=true,triggered=true}
	local optional={ManaCost=true,ManaCostPayablePool=true,ManaPerSecondCost=true,LifeCost=true,LifeUnreserved=true,LifePerSecondCost=true}
	local function state(v) return v==-1 or v==0 or v==1 end
	for index,row in pairs(value.rows) do
		count=count+1
		if type(index)~="number" or index%1~=0 or index<1 or index>#value.rows or type(row)~="table" then return nil end
		for k in pairs(required) do if row[k]==nil then return nil end end
		for k,v in pairs(row) do
			if not required[k] and not optional[k] then return nil end
			if optional[k] and (not finite(v) or v<0 or v>=1e12) then return nil end
		end
		if type(row.skill)~="string" or #row.skill<1 or #row.skill>160 or row.skill:find("[%c]")
			or (row.main~=0 and row.main~=1) or (row.triggered~=0 and row.triggered~=1)
			or (row.unsupported~=0 and row.unsupported~=1) or not state(row.activation)
			or not state(row.manaException) or (not state(row.manaReason) and row.manaReason~=2)
			or (row.manaException==1 and row.sourceSlot~=1 and row.sourceSlot~=2)
			or (row.manaException~=1 and row.sourceSlot~=0) then return nil end
		if row.manaReason~=-1 then
			if row.ManaCost==nil or row.ManaCostPayablePool==nil then return nil end
			if row.manaReason==1 and row.ManaCost>row.ManaCostPayablePool then return nil end
			if (row.manaReason==0 or row.manaReason==2) and row.ManaCost<=row.ManaCostPayablePool then return nil end
			if row.manaReason==2 and row.manaException~=1 then return nil end
			if row.manaReason==0 and row.manaException~=0 then return nil end
		end
		if row.activation==1 and (row.unsupported~=0 or (row.manaReason~=1 and row.manaReason~=2)
			or row.LifeCost==nil or row.LifeUnreserved==nil
			or (row.LifeCost>0 and row.LifeCost>=row.LifeUnreserved)) then return nil end
		if row.activation==0 then status=0 elseif row.activation==-1 and status~=0 then status=-1 end
		if row.main==1 then
			main=main+1
			if value.complete==1 and row.manaReason==2 and stats.MainSkillManaAffordable~=1 then return nil end
		end
	end
	if count~=#value.rows then return nil end
	if value.complete==1 then
		if count<1 or count~=stats.AIResourceSkillCount or count~=stats.AIResourceCalculatedCount
			or main~=1 or status~=stats.AIGemResourceActivationMet then return nil end
	elseif stats.AIGemResourceActivationMet==1 or stats.AIGemResourceStatus==1 then return nil end
	return value
end
local function cacheEvidence(cached,engine)
	if type(cached)~="table" or cached.version~=1 or not digest(engine,64)
		or cached.engine~=engine or not digest(cached.producerCommit,40) then return false end
	for k in pairs(cached) do if k~="version" and k~="engine" and k~="producerCommit" then return false end end
	return true
end
function M.cacheFixture()
	local n=0;local function check(v) assert(v,"cache evidence fixture "..(n+1));n=n+1 end
	local engine=string.rep("a",64)
	local c={version=1,engine=engine,producerCommit=string.rep("b",40)}
	check(cacheEvidence(c,engine))
	check(not cacheEvidence(c,nil))
	check(not cacheEvidence(c,string.rep("c",64)))
	check(not cacheEvidence(true,engine))
	c.producerCommit="bad";check(not cacheEvidence(c,engine));c.producerCommit=string.rep("b",40)
	c.version=2;check(not cacheEvidence(c,engine));c.version=1
	c.approved=true;check(not cacheEvidence(c,engine));c.approved=nil
	check(cacheEvidence(c,engine))
	return n,n
end
function M.validate(value,job)
	if type(value)~="table" or value.version~=1 or value.job~=job.id or value.status~="probe_ok"
		or value.sourceCommit~=job.commit or value.inputBytes~=job.bytes or value.inputSHA256~=job.hash
		or value.level~=job.level or value.mode~="EFFECTIVE" or value.authoritativeTargets~=false then return nil end
	local root={version=true,job=true,status=true,sourceCommit=true,inputBytes=true,inputSHA256=true,
		level=true,mode=true,authoritativeTargets=true,metrics=true,context=true,resources=true,mechanics=true,dependencies=true}
	for k in pairs(value) do if not root[k] and k~="cacheEvidence" then return nil end end
	for k in pairs(root) do if value[k]==nil then return nil end end
	local cached=value.cacheEvidence
	if cached~=nil and not cacheEvidence(cached,job.engine) then return nil end
	local stats=value.metrics
	if type(stats)~="table" then return nil end
	local count=0
	for _ in pairs(stats) do count=count+1 end
	if count~=#keys then return nil end
	for _,key in ipairs(keys) do if not finite(stats[key]) then return nil end end
	if stats.CombinedDPS<=0 or stats.TotalEHP<=0 or stats.AIAssessmentPreservation~=7
		or stats.AIAssessmentReferenceMet~=1 then return nil end
	for _,key in ipairs({"PhysicalMaximumHitTaken","ChaosMaximumHitTaken","Life","LifeUnreserved","Mana","ManaUnreserved"}) do
		if stats[key]<0 then return nil end
	end
	local captured=context(value.context)
	local allowed={}
	for _,key in ipairs({"ManaCost","ManaCostPayablePool","ManaUnreserved","ManaPerSecondCost","LifeCost","LifeUnreserved","ESCost","RageCost","SoulCost","AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin","AIGemResourceLifeBurstMargin","AIGemResourceUnsupportedCosts","AIGemResourceUnaffordableSkills","AIResourceManaComplete","AIResourceLifeComplete"}) do allowed[key]=true end
	require("Modules.AIReferenceDiagnostics").addAllowedKeys(allowed)
	local resources={}
	if type(value.resources)~="table" then return nil end
	for key,v in pairs(value.resources) do
		if not allowed[key] or not finite(v) or math.abs(v)>1e15 then return nil end
		resources[key]=v
	end
	local resourceMechanics=mechanics(value.mechanics,stats)
	if not captured or not resourceMechanics then return nil end
	local valid,accepted=pcall(function()
		return require("Modules.AIReferenceDependencyReceipt").validate(value.dependencies,stats,captured,resourceMechanics,resources)
	end)
	if not valid or not accepted then return nil end
	-- Diagnostic only. Keep context local, bound to the same job identity.
	return {dps=stats.CombinedDPS,ehp=stats.TotalEHP,physical=stats.PhysicalMaximumHitTaken,
		chaos=stats.ChaosMaximumHitTaken,mode=value.mode,context=captured,
		stats=stats,resources=resources,mechanics=resourceMechanics,dependencies=value.dependencies,sourceCommit=job.commit,hash=job.hash,bytes=job.bytes,level=job.level,cacheEvidence=cached}
end
local function reap()
	if not pending then return end
	local job=pending
	local now=GetTime()
	if job.nextPoll and now<job.nextPoll then return end
	job.nextPoll=now+1000
	local f=io.open(job.dir.."result-"..job.id..".json","rb")
	if not f then return end
	local ok,raw=pcall(f.read,f,maxReport+1)
	f:close()
	pending=nil
	job.state="failed"
	if not ok or type(raw)~="string" or #raw>maxReport then return end
	local decoded,value,pos,err=pcall(require("dkjson").decode,raw)
	if not decoded or err or type(value)~="table" or (pos and raw:sub(pos):find("%S")) then return end
	if value.version==1 and value.job==job.id and value.status=="failed" then
		local allowed={bootstrap=true,engine_init=true,input=true,load=true,assessment=true,
			load_prompt=true,load_mode=true,load_transition=true,load_popup=true,
			assessment_no_baseline=true,assessment_missing_metrics=true,assessment_nonpositive=true,
			assessment_preservation=true,assessment_zero_dps=true,assessment_native_mismatch=true,assessment_native_exception=true,
			source_dirty=true,source_commit=true,source_changed=true,scratch_space=true,worker_failed=true,
			report_schema=true,archive_limit=true,reference_input=true,runtime_missing=true,reference_path=true,
			host_unavailable=true,timeout=true,jewel_data=true}
		if type(value.phase)=="string" then
			local stage,code=value.phase:match("^worker_exit_(%a+)_([0-9a-f]+)$")
			if stage and #code==8 and (stage=="starting" or stage=="dll" or stage=="lua" or stage=="close" or stage=="report") then
				allowed[value.phase]=true
			end
		end
		if allowed[value.phase] and type(value.line)=="number" and value.line%1==0 and value.line>=0 and value.line<=1000000 then
			job.diagnostic=value.phase
			if type(value.module)=="string" and #value.module<=64 and value.module:match("^[%w_]+%.lua$") then
				job.diagnostic=job.diagnostic.." / "..value.module
			end
			if value.line>0 then job.diagnostic=job.diagnostic..":"..value.line end
		end
		return
	end
	job.metrics=M.validate(value,job)
	if job.metrics then
		job.state="calculated"
		if job.metrics.cacheEvidence then job.diagnostic="cached_native_evidence" end
	else job.diagnostic="receipt_validation" end
end
function M.submit(snapshot)
	reap()
	if pending then return nil,"busy" end
	local dir,commit=session()
	if not dir or sequence>=maxJobs then return nil,"unavailable" end
	if type(snapshot)~="table" or type(snapshot.raw)~="string" or #snapshot.raw<1 or #snapshot.raw>maxXML
		or type(snapshot.meta)~="table" or snapshot.meta.bytes~=#snapshot.raw then return nil,"failed" end
	local ok,hash=pcall(function() return require("sha2").sha256(snapshot.raw) end)
	if not ok or not digest(hash,64) then return nil,"failed" end
	local id=sequence+1
	local draft,final=dir.."job-"..id..".tmp",dir.."job-"..id..".xml"
	-- Fixed names in a fresh private session directory. Only publish complete bytes.
	local check=io.open(final,"rb")
	if check then check:close();return nil,"failed" end
	local f=io.open(draft,"wb")
	if not f then return nil,"failed" end
	local wrote,res=pcall(f.write,f,snapshot.raw)
	local closed,closeResult=pcall(f.close,f)
	if not wrote or not res or not closed or not closeResult or not os.rename(draft,final) then
		os.remove(draft)
		return nil,"failed"
	end
	sequence=id
	pending={id=id,dir=dir,commit=commit,bytes=#snapshot.raw,hash=hash,level=snapshot.meta.level,state="calculating",
		started=GetTime(),engine=os.getenv("POB_AI_REFERENCE_ENGINE")}
	return pending,"calculating"
end
function M.poll(job)
	if type(job)~="table" then return "unavailable" end
	reap()
	if job.state=="calculating" and GetTime()-job.started>900000 then
		return "timeout"
	end
	return job.state,job.metrics,job.diagnostic
end
return M
