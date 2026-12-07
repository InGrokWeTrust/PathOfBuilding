-- Isolated reference calculation probe. Only the dedicated Lua DLL host
-- may run this module. No connection to the live UI or mailbox.
assert(AI_REFERENCE_ISOLATED_WORKER=="reference-probe-v1","isolated host required")
AI_NATIVE_SERVICE_V1=true
local phase="bootstrap"
local nativeModule,nativeLine
local function captureLocation(message)
	if type(message)~="string" then return end
	-- Only source filename/line, never raw errors, XML or local paths.
	local name,line=message:match("([%w_]+%.lua):(%d+):")
	if name and #name<=64 and tonumber(line)<=1000000 then
		nativeModule,nativeLine=name,tonumber(line)
	end
end
local function run()
	arg={}
	__callbackTable__={}
	dofile("_SimpleGraphic.def.lua")
	function GetVirtualScreenSize() return 1920,1080 end
	-- Settings and any generated cache remain in the disposable source copy.
	function GetScriptPath() return "../private" end
	function GetRuntimePath() return "../runtime" end
	function GetUserPath() return "../private" end
	function GetWorkDir() return "." end
	function GetTime() return math.floor(os.clock()*1000) end
	-- Only this worker redirects the jewel loader to exact, validated bytes
	-- inflated by the host from committed assets. No cross-language callback.
	-- Keep native LUT indexing, seeds, nodes and modifier calculations intact.
	local known={GloriousVanity=true,LethalPride=true,BrutalRestraint=true,
		MilitantFaith=true,ElegantHubris=true,HeroicTragedy=true,AbyssTecrod=true,
		AbyssUlaman=true,AbyssKurgal=true,AbyssAmanamu=true,AbyssZorath=true}
	package.loaded["Modules.DataJewelFileLoader"]=function(name)
		assert(known[name],"unsupported jewel table")
		local file=assert(io.open("../private/jewel-data/"..name..".bin","rb"),"staged jewel table unavailable")
		local size=file:seek("end")
		if not size or size<=0 or size>512*1024*1024 or not file:seek("set",0) then
			file:close(); error("invalid jewel table size")
		end
		local bytes=file:read(size)
		file:close()
		assert(type(bytes)=="string" and #bytes==size,"invalid jewel table")
		return bytes
	end
	function Inflate() error("unsupported isolated compression operation") end
	function Deflate() error("compression unavailable") end
	function LaunchSubScript() return nil end
	function SpawnProcess() error("process disabled") end
	function OpenURL() error("network disabled") end
	function Exit() error("exit disabled") end
	function Restart() error("restart disabled") end
	-- Disable all real environment access, including the live AI mailbox.
	os.getenv=function() return nil end
	os.execute=function() error("process disabled") end
	io.popen=function() error("process disabled") end
	local nativeRequire=require
	function require(name)
		if name=="lcurl.safe" then return nil end
		if name:match("^socket") or name:match("^lcurl") or name:match("^ssl") then
			error("network disabled")
		end
		return nativeRequire(name)
	end
	-- No external Lua search locations.
	package.path="./?.lua;./?/init.lua;../runtime/lua/?.lua;../runtime/lua/?/init.lua"
	package.cpath="../runtime/?.dll"
	function runCallback(name,...)
		if __callbackTable__[name] then return __callbackTable__[name](...) end
		if __mainObject__ and __mainObject__[name] then return __mainObject__[name](__mainObject__,...) end
	end
	dofile("Launch.lua")
	launch.CheckForUpdate=function() end
	launch.continuousIntegrationMode=true
	phase="engine_init"
	launch:OnInit()
	assert(launch.main and not launch.promptMsg)
	main.disableDevAutoSave=true
	main.allowTreeDownload=false
	assert(main.userPath and main.userPath:match("^%.%./private/"))
	-- User paths have already been established. Subsequent source asset
	-- reads (including compressed jewel tables) must resolve in copied src.
	function GetScriptPath() return "." end
	launch:OnFrame()
	assert(not launch.promptMsg and #main.popups==0)
	phase="input"
	local input=assert(io.open("../reference-input.xml","rb"))
	local raw=input:read(8*1024*1024+1)
	input:close()
	local replication=require("Modules.AIReferenceReplication")
	local meta=assert(replication.inspect(raw,liveTargetVersion,treeVersions))
	phase="load"
	main:SetMode("BUILD",false,"Isolated reference probe",raw)
	launch:OnFrame()
	local build=main.modes.BUILD
	if launch.promptMsg then
		phase="load_prompt"; captureLocation(launch.promptMsg); error("native prompt")
	end
	if main.mode~="BUILD" then phase="load_mode"; error("native mode") end
	if main.newMode then phase="load_transition"; error("native transition") end
	if #main.popups~=0 then phase="load_popup"; error("native popup") end
	assert(build and not build.dbFileName and not build.buildFlag and build.calcsTab.mainOutput)
	assert(build.characterLevel==meta.level and build.targetVersion==meta.targetVersion and build.spec.treeVersion==meta.treeVersion)
	assert(build.treeTab.activeSpec==meta.activeSpec and build.itemsTab.activeItemSetId==meta.itemSet)
	assert(build.skillsTab.activeSkillSetId==meta.skillSet and build.configTab.activeConfigSetId==meta.configSet)
	assert(build.mainSocketGroup==meta.mainGroup)
	phase="assessment"
	local report={}
	local trade=assert(build.itemsTab.tradeQuery)
	local ctx=require("Modules.AIReferenceContext")
	local passed,total=ctx.fixture()
	local mp,mt=require("Modules.AIResourceMechanics").fixture()
	assert(mp==28 and mt==28,"resource mechanic fixture failed")
	local np,nt=require("Modules.AIResourceMechanics").nativeFixture()
	assert(np==17 and nt==17,"native resource integration fixture failed")
	mp,mt=mp+np,mt+nt
	local dep=require("Modules.AIReferenceDependencyReceipt")
	local fixtureOK,dp,dt=pcall(function() return require("Modules.AIReferenceDependencies").fixture() end)
	local receiptOK,rp,rt=pcall(dep.fixture)
	local ready=fixtureOK and dp==34 and dt==34 and receiptOK and rp==16 and rt==16
	local dependencies=dep.unavailable(ready and "not_captured" or "fixture")
	local scaling=require("Modules.AIReferenceScaling")
	local sx,sp,st=pcall(scaling.fixture)
	local ax,ap,at=pcall(function() return require("Modules.AIReferenceAttribution").fixture() end)
	local scalingReady=sx and sp==36 and st==36 and ax and ap==14 and at==14
	local capturedScaling,captureReason
	local td=require("Modules.AIReferenceTreeDefence")
	local tx,tp,tt=pcall(td.fixture)
	local treeReady=tx and tp==24 and tt==24
	local conditions=require("Modules.AIReferenceConditions")
	local cx,cp,ct=pcall(conditions.fixture)
	local rx,rp2,rt2=pcall(function() return require("Modules.AIReferenceResidual").fixture() end)
	local conditionsReady=cx and cp==25 and ct==25 and rx and rp2==18 and rt2==18
	local function capture(build,env,uuid)
		local value=ctx.capture(build,env)
		dependencies=dep.capture(env,ready)
		if dependencies.status=="captured" then
			local evidence=td.unavailable("fixture")
			if treeReady then
				local ok,result=pcall(td.capture,build,env,dependencies.graph)
				if ok then evidence=result else evidence=td.unavailable("capture") end
			end
			local ok,valid=pcall(td.validate,evidence,dependencies.graph)
			dependencies.treeDefence=ok and valid and evidence or td.unavailable("validation")
			local c=conditions.unavailable("fixture")
			if conditionsReady then
				local ok,result=pcall(conditions.capture,build,env,dependencies.graph,dependencies.treeDefence,value)
				c=ok and result or conditions.unavailable("capture")
			end
			local checked,valid=pcall(conditions.validate,c,dependencies.graph,dependencies.treeDefence,value)
			dependencies.conditions=checked and valid and c or conditions.unavailable("validation")
		end
		if dependencies.status=="captured" and scalingReady then
			local ok,result,reason=pcall(scaling.capture,env,dependencies.graph,uuid,nil,build,dependencies.treeDefence)
			if ok then capturedScaling=result;captureReason=reason else captureReason="capture" end
		end
		return value
	end
	local assessed,assessmentError=pcall(trade.RunAIBuildAssessment,trade,build,
		{id="reference-probe",expectedLevel=meta.level},report,passed==total and capture or nil)
	if not assessed then
		local d=report.referenceDiagnostic
		if type(d)=="table" then
			if d.code==20 or d.code==22 or d.categories~=7 or d.unchanged~=1 then phase="assessment_preservation"
			elseif d.code==35 then phase="assessment_zero_dps"
			elseif d.code==32 then phase="assessment_native_mismatch"
			elseif d.code==34 then phase="assessment_missing_metrics"
			elseif d.code==21 then phase="assessment_native_exception" end
			if type(d.errorLine)=="number" and d.errorLine%1==0 and d.errorLine>0 and d.errorLine<=1000000 then
				nativeLine=d.errorLine
			end
			-- Do not attribute an inner error line to the outer assertion's module.
			error("bounded assessment failure",0)
		end
		error(assessmentError,0)
	end
	if not report.baseline then phase="assessment_no_baseline";error("native baseline unavailable") end
	local stats=report.baseline
	assert(stats.AIAssessmentPreservation==7 and stats.AIAssessmentReferenceMet==1)
	local keys={"CombinedDPS","TotalEHP","PhysicalMaximumHitTaken","ChaosMaximumHitTaken",
		"Life","LifeUnreserved","Mana","ManaUnreserved","AIAssessmentPreservation","AIAssessmentReferenceMet",
		"AIResourceSkillCount","AIResourceCalculatedCount","AttributeRequirementsMet","MainSkillManaAffordable",
		"AIGemRequirementsMet","AIGemSocketsMet","AIGemSupportsMet","AIGemActiveSkillsMet","AIGemTriggersMet",
		"AIGemMainSkillMet","AIGemItemsMet","AIGemResourceActivationMet","AIGemResourceReservationMet",
		"AIGemResourceStatus","AIProgressionPointCeilingMet"}
	local metrics={}
	for _,key in ipairs(keys) do
		local v=stats[key]
		if type(v)~="number" or v~=v or math.abs(v)>=math.huge then
			phase="assessment_missing_metrics";error("native metric unavailable")
		end
		metrics[key]=v
	end
	if metrics.CombinedDPS<=0 or metrics.TotalEHP<=0 then
		phase="assessment_nonpositive";error("nonpositive native performance")
	end
	-- Capture native assumptions independently; a missing context cannot
	-- invalidate otherwise valid diagnostics or turn them into targets.
	local context=report.referenceContext or {version=1,status="unavailable"}
	local mechanics=report.referenceMechanics or {version=1,complete=0,rows={}}
	mechanics.fixturePassed,mechanics.fixtureTotal=mp,mt
	local resources=report.referenceResources or {}
	local identities=mechanics.identities
	mechanics.identities=nil -- Never encode native UUIDs or their underlying strings.
	if dependencies.status=="captured" then
		local expansion=scaling.unavailable(scalingReady and (captureReason or "capture") or "fixture")
		if capturedScaling then
			local ok,value=pcall(scaling.finish,capturedScaling,identities,dependencies.graph,mechanics)
			if ok then
				local checked,valid=pcall(scaling.validate,value,dependencies.graph,mechanics,dependencies.treeDefence)
				if checked and valid then expansion=value else expansion=scaling.unavailable("validation") end
			else expansion=scaling.unavailable("reconciliation") end
		end
		dependencies.expansion=expansion
	end
	dependencies=dep.finish(dependencies,metrics,context,mechanics,resources)
	local serviceAssessment={version=1,status="probe_ok",mode="EFFECTIVE",level=meta.level,metrics=metrics,context=context,
		resources=resources,mechanics=mechanics,dependencies=dependencies}
	dofile("Modules/AINativeService.lua")(build,raw,serviceAssessment)
	return serviceAssessment
end
local ok,result=pcall(run)
if not ok then
	-- Resolve the originating module for assessment errors too, not only load prompts.
	if not nativeModule then captureLocation(result) end
	-- Bounded error phase and source line; never print raw build content or paths.
	local line=type(result)=="string" and tonumber(result:match(":(%d+):")) or 0
	result={version=1,status="probe_failed",phase=phase,line=nativeLine or line or 0}
	if nativeModule then result.module=nativeModule end
end
-- Encoding is available before main startup through the committed runtime.
package.path="./?.lua;./?/init.lua;../runtime/lua/?.lua;../runtime/lua/?/init.lua"
return require("dkjson").encode(result)
