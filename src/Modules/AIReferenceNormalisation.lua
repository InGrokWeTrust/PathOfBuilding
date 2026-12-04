-- A bounded, session-only normalisation of an immutable imported reference.
-- The only supported edit is one ordinary colour in one fully linked socket
-- group of an unshared active item. No serialization, save or active build edit.
local M={}
local colours={"R","G","B"}
local function hash(raw) return require("sha2").sha256(raw) end
local function parse(raw)
	local ok,xml,err=pcall(common.xml.ParseXML,raw)
	if not ok or err or type(xml)~="table" or type(xml[1])~="table" then return nil end
	return xml[1]
end
local function itemFor(root,meta,slot)
	local items
	for _,node in ipairs(root or {}) do
		if type(node)=="table" and node.elem=="Items" then
			if items then return nil end
			items=node
		end
	end
	if not items then return nil end
	local selected
	for _,node in ipairs(items) do
		if type(node)=="table" and node.elem=="ItemSet" and tonumber(node.attrib.id)==meta.itemSet then
			if selected then return nil end
			selected=node
		end
	end
	if not selected or selected.attrib.useSecondWeaponSet=="true" then return nil end
	local id
	for _,node in ipairs(selected) do
		if type(node)=="table" and node.elem=="Slot" and node.attrib.name==slot then
			if id then return nil end
			id=tonumber(node.attrib.itemId)
		end
	end
	if not id or id%1~=0 or id<1 then return nil end
	local refs=0
	local function walk(node)
		if type(node)~="table" then return end
		if node.attrib and tonumber(node.attrib.itemId)==id then refs=refs+1 end
		for _,child in ipairs(node) do walk(child) end
	end
	walk(root)
	if refs~=1 then return nil end
	local item
	for _,node in ipairs(items) do
		if type(node)=="table" and node.elem=="Item" and tonumber(node.attrib.id)==id then
			if item then return nil end
			item=node
		end
	end
	if not item then return nil end
	return id,item
end
local function socketLine(text)
	local first,last,value=text:find("Sockets: ([RGBW%-]+)")
	if not first or text:find("Sockets:",last+1,true)
		or (first>1 and text:sub(first-1,first-1)~="\n")
		or not text:sub(last+1,last+1):match("[\r\n]") then return nil end
	-- Exactly one fully linked group, at most six sockets.
	if not value:match("^[RGBW]") or not value:match("[RGBW]$") or #value>11 then return nil end
	for i=1,#value do
		if i%2==0 then if value:sub(i,i)~="-" then return nil end
		elseif not value:sub(i,i):match("[RGBW]") then return nil end
	end
	return value,first+#"Sockets: ",last
end
local function parsedSockets(item)
	local found
	for _,child in ipairs(item) do
		if type(child)=="string" then
			local value=socketLine(child)
			if value then if found then return nil end;found=value end
		end
	end
	return found
end
function M.propose(snapshot,metrics,gameVersion,versions,position,destination)
	local ref=require("Modules.AIReferenceReplication")
	if type(snapshot)~="table" or type(snapshot.raw)~="string" or type(metrics)~="table"
		or type(metrics.stats)~="table" or type(metrics.resources)~="table"
		or metrics.mode~="EFFECTIVE" or metrics.stats.AIGemSocketsMet~=0 or metrics.hash~=hash(snapshot.raw)
		or metrics.bytes~=#snapshot.raw or metrics.stats.AIAssessmentPreservation~=7
		or metrics.stats.AIAssessmentReferenceMet~=1 then return nil,"evidence" end
	local r=metrics.resources
	if r.AIReferenceSocketFixturePassed~=6 or r.AIReferenceSocketUnassigned~=0
		or r.AIReferenceSocketOtherSlots~=0 then return nil,"socket_coverage" end
	local slot,from,to,prefix
	for _,entry in ipairs(require("Modules.AIReferenceDiagnostics").slots) do
		local p="AIRefSocket"..entry[1]
		if r[p.."Status"]~=nil and r[p.."Status"]~=1 then
			if slot or r[p.."Status"]~=0 or r[p.."Capacity"]~=1 or r[p.."Links"]~=1 or r[p.."Colours"]~=0 then
				return nil,"unsupported_socket_repair"
			end
			from,to=colours[r[p.."From"]],colours[r[p.."To"]]
			if not from or not to or from==to then return nil,"unsupported_socket_repair" end
			slot,prefix=entry[2],p
		end
	end
	if not slot then return nil,"no_repair" end
	local meta=ref.inspect(snapshot.raw,gameVersion,versions)
	if not meta then return nil,"identity" end
	local id,item=itemFor(parse(snapshot.raw),meta,slot)
	if not id then return nil,"shared_or_missing_item" end
	local old=parsedSockets(item)
	if not old then return nil,"unsupported_socket_layout" end
	local counts={R=0,G=0,B=0,W=0}
	for c in old:gmatch("[RGBW]") do counts[c]=counts[c]+1 end
	for c,n in pairs(counts) do if r[prefix.."Have"..c]~=n then return nil,"socket_identity" end end
	-- Match the exact saved item tag, not another occurrence of its socket text.
	local raw=snapshot.raw
	local cursor,opening,closing=1,nil,nil
	while true do
		local a,b=raw:find("<Item%s+[^<>]*>",cursor)
		if not a then break end
		if tonumber(raw:sub(a,b):match('%sid="(%d+)"'))==id then
			if opening then return nil,"socket_identity" end
			opening=b+1;closing=raw:find("</Item>",opening,true)
		end
		cursor=b+1
	end
	if not opening or not closing then return nil,"socket_identity" end
	local segment=raw:sub(opening,closing-1)
	local saved,start=socketLine(segment)
	if saved~=old then return nil,"socket_identity" end
	local pos
	if position~=nil then
		if type(position)~="number" or position%1~=0 or position<1 or position>(#old+1)/2 then
			return nil,"socket_position"
		end
		pos=position*2-1
		from=old:sub(pos,pos)
		to=destination
		if not from:match("^[RGB]$") or type(to)~="string" or not to:match("^[RGB]$") or from==to then
			return nil,"incompatible_colour"
		end
	else pos=old:find(from,1,true) end
	if not pos then return nil,"socket_identity" end
	-- In this bounded fully linked group, count deficits must fit the
	-- existing white sockets. Distinct positions are never collapsed.
	local needed,deficit=0,0
	counts[from]=counts[from]-1;counts[to]=counts[to]+1
	for _,c in ipairs(colours) do
		local n=r[prefix.."Need"..c]
		if type(n)~="number" or n%1~=0 or n<0 or n>6 then return nil,"socket_coverage" end
		needed=needed+n
		deficit=deficit+math.max(0,n-counts[c])
	end
	if r[prefix.."NeedW"]~=0 or needed<1 or needed>(#old+1)/2 then return nil,"socket_coverage" end
	if deficit>counts.W then return nil,"incompatible_colour" end
	local at=opening+start+pos-2
	if raw:sub(at,at)~=from then return nil,"socket_identity" end
	local candidate=raw:sub(1,at-1)..to..raw:sub(at+1)
	local candidateMeta=ref.inspect(candidate,gameVersion,versions)
	if not candidateMeta then return nil,"candidate_format" end
	for k,v in pairs(meta) do if candidateMeta[k]~=v then return nil,"candidate_identity" end end
	local cid,citem=itemFor(parse(candidate),candidateMeta,slot)
	local replacement=old:sub(1,pos-1)..to..old:sub(pos+1)
	if cid~=id or parsedSockets(citem)~=replacement or #candidate~=#raw then return nil,"candidate_identity" end
	return {snapshot={path=snapshot.path,raw=candidate,meta=candidateMeta},
		slot=slot,from=from,to=to,position=(pos+1)/2,before=old,after=replacement,
		originalHash=metrics.hash,candidateHash=hash(candidate)}
end
-- Enumerate all compatible ordinary one-colour edits in this one linked
-- group. The native worker evaluates each exact position, including PoB's
-- matching-socket gem quality bonus, gem-specific effects and all other mods.
function M.candidates(snapshot,metrics,gameVersion,versions)
	local first,why=M.propose(snapshot,metrics,gameVersion,versions)
	if not first then return nil,why end
	local rows={}
	for position=1,(#first.before+1)/2 do
		for _,colour in ipairs(colours) do
			local candidate,code=M.propose(snapshot,metrics,gameVersion,versions,position,colour)
			if candidate then rows[#rows+1]=candidate
			elseif code~="incompatible_colour" then return nil,code end
		end
	end
	if #rows<1 or #rows>12 then return nil,"candidate_limit" end
	return rows
end
-- Deterministic ranking after hard-gate validation: DPS, EHP, position, colour.
function M.better(target,preview,best,bestPreview)
	if not target then return false end
	if not best then return true end
	if target.minimumDPS~=best.minimumDPS then return target.minimumDPS>best.minimumDPS end
	if target.minimumEHP~=best.minimumEHP then return target.minimumEHP>best.minimumEHP end
	if preview.position~=bestPreview.position then return preview.position<bestPreview.position end
	return preview.to<bestPreview.to
end
function M.targets(original,current,originalMetrics,preview,metrics,commit,gameVersion,versions)
	local ref=require("Modules.AIReferenceReplication")
	if not ref.identity(original,current) or type(preview)~="table" or type(metrics)~="table"
		or type(originalMetrics)~="table" or originalMetrics.sourceCommit~=commit then return nil,"identity" end
	if type(preview.position)~="number" or type(preview.to)~="string" then return nil,"preview_changed" end
	local fresh,why=M.propose(current,originalMetrics,gameVersion,versions,preview.position,preview.to)
	if not fresh or fresh.originalHash~=preview.originalHash or fresh.candidateHash~=preview.candidateHash
		or not ref.identity(fresh.snapshot,preview.snapshot) then return nil,why or "preview_changed" end
	if type(originalMetrics.context)~="table" or type(metrics.context)~="table"
		or originalMetrics.context.status~="captured" or metrics.context.status~="captured"
		or originalMetrics.context.assumptions~=metrics.context.assumptions then return nil,"context_changed" end
	local target,reason=ref.configuredTargets(fresh.snapshot,preview.snapshot,metrics,commit)
	if not target then return nil,reason end
	-- Never lower either original performance floor. Other diagnostics stay
	-- visible; a successful configured preview is not a claim of uptime.
	if target.minimumDPS<originalMetrics.dps or target.minimumEHP<originalMetrics.ehp then return nil,"performance_loss" end
	target.referenceInputSHA256=fresh.originalHash
	target.normalisation={slot=fresh.slot,from=fresh.from,to=fresh.to,position=fresh.position,before=fresh.before,after=fresh.after}
	return target
end
function M.fixture()
	local raw='<PathOfBuilding><Build level="100" targetVersion="3_0" mainSocketGroup="1"/><Items activeItemSet="1"><Item id="2">\nRarity: UNIQUE\nSockets: R-B-R-G-R-W\nLevelReq: 59\n</Item><ItemSet id="1"><Slot name="Body Armour" itemId="2"/></ItemSet></Items><Skills activeSkillSet="1"><SkillSet id="1"><Skill/></SkillSet></Skills><Tree activeSpec="1"><Spec treeVersion="3_30"/></Tree><Config activeConfigSet="1"><ConfigSet id="1"/></Config></PathOfBuilding>'
	local versions={["3_30"]=true}
	local ref=require("Modules.AIReferenceReplication")
	local sha=string.rep("a",40)
	local r={AIReferenceSocketFixturePassed=6,AIReferenceSocketUnassigned=0,AIReferenceSocketOtherSlots=0}
	local prefix="AIRefSocketBodyArmour"
	for k,v in pairs({Status=0,Capacity=1,Links=1,Colours=0,From=1,To=2,HaveR=3,HaveG=1,HaveB=1,HaveW=1,NeedR=2,NeedG=3,NeedB=1,NeedW=0}) do r[prefix..k]=v end
	local function input(bytes)
		local snap={path="C:/fixture.xml",raw=bytes,meta=ref.inspect(bytes,"3_0",versions)}
		local e={mode="EFFECTIVE",hash=hash(bytes),bytes=#bytes,sourceCommit=sha,dps=100,ehp=200,
			stats={AIGemSocketsMet=0,AIAssessmentPreservation=7,AIAssessmentReferenceMet=1},resources=r,context={status="captured",assumptions="fixture"}}
		return snap,e
	end
	local snap,e=input(raw)
	local function plan(a,b) return M.propose(a,b,"3_0",versions) end
	local p=plan(snap,e)
	local n,total=0,0
	local function check(ok) total=total+1;if ok then n=n+1 end end
	check(p and p.before=="R-B-R-G-R-W" and p.after=="G-B-R-G-R-W")
	check(p and snap.raw==raw and p.snapshot.raw==(raw:gsub("Sockets: R%-B%-R%-G%-R%-W","Sockets: G-B-R-G-R-W")) and #p.snapshot.raw==#raw)
	check(p and p.originalHash==hash(raw) and p.candidateHash==hash(p.snapshot.raw))
	local shared,se=input((raw:gsub('</ItemSet>','</ItemSet><ItemSet id="2"><Slot name="Body Armour" itemId="2"/></ItemSet>')))
	check(plan(shared,se)==nil)
	local split,sp=input((raw:gsub('R%-B%-R%-G%-R%-W','R-B-R G-R-W')))
	check(plan(split,sp)==nil)
	local old=r[prefix.."HaveR"];r[prefix.."HaveR"]=2;check(plan(snap,e)==nil);r[prefix.."HaveR"]=old
	r.AIReferenceSocketUnassigned=1;check(plan(snap,e)==nil);r.AIReferenceSocketUnassigned=0
	r.AIRefSocketGlovesStatus=0;check(plan(snap,e)==nil);r.AIRefSocketGlovesStatus=nil
	local oldHash=e.hash;e.hash=string.rep("0",64);check(plan(snap,e)==nil);e.hash=oldHash
	if not p then return n,22 end
	local stats={AIAssessmentPreservation=7,AIAssessmentReferenceMet=1,CombinedDPS=100,TotalEHP=200,
		PhysicalMaximumHitTaken=10,ChaosMaximumHitTaken=20,Life=100,LifeUnreserved=50,Mana=100,ManaUnreserved=50,
		AIResourceSkillCount=2,AIResourceCalculatedCount=2}
	for _,key in ipairs({"AttributeRequirementsMet","MainSkillManaAffordable","AIGemRequirementsMet","AIGemSocketsMet",
		"AIGemSupportsMet","AIGemActiveSkillsMet","AIGemTriggersMet","AIGemMainSkillMet","AIGemItemsMet",
		"AIGemResourceActivationMet","AIGemResourceReservationMet","AIGemResourceStatus","AIProgressionPointCeilingMet"}) do stats[key]=1 end
	local ce={mode="EFFECTIVE",sourceCommit=sha,level=100,bytes=#p.snapshot.raw,hash=p.candidateHash,stats=stats,
		context={status="captured",assumptions="fixture"}}
	local function targets(current) return M.targets(snap,current or snap,e,p,ce,sha,"3_0",versions) end
	local t=targets()
	check(t and t.minimumDPS==100 and t.minimumEHP==200 and t.referenceInputSHA256==e.hash)
	stats.CombinedDPS=99;check(targets()==nil);stats.CombinedDPS=100
	stats.TotalEHP=199;check(targets()==nil);stats.TotalEHP=200
	stats.AIGemSocketsMet=0;check(targets()==nil);stats.AIGemSocketsMet=1
	ce.context.assumptions="changed";check(targets()==nil);ce.context.assumptions="fixture"
	check(targets({path=snap.path,raw=raw.." "})==nil)
	local candidates=M.candidates(snap,e,"3_0",versions)
	check(candidates and #candidates==3)
	check(candidates and candidates[1].position==1 and candidates[2].position==3 and candidates[3].position==5)
	check(candidates and candidates[3].after=="R-B-R-G-G-W" and candidates[1].candidateHash~=candidates[3].candidateHash)
	check(M.propose(snap,e,"3_0",versions,6,"G")==nil)
	check(M.propose(snap,e,"3_0",versions,1,"B")==nil)
	check(M.better({minimumDPS=101,minimumEHP=200},{position=5,to="G"},{minimumDPS=100,minimumEHP=201},{position=1,to="G"}))
	check(not M.better({minimumDPS=100,minimumEHP=200},{position=5,to="G"},{minimumDPS=100,minimumEHP=200},{position=1,to="G"}))
	return n,total
end
return M
