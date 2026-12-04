-- Read-only structural comparison of saved XML, not native calculation evidence.
-- Approval here is an expiring local acknowledgement for an isolated copy test.
-- No file writes, restoration, mailbox input, or live build mutation.
local snapshot=require("Modules.AIRecoverySnapshot")
local M={}
local sections={"Build","Items","Skills","Tree","Config","Other"}
local known={Build=true,Items=true,Skills=true,Tree=true,Config=true}
local function projection(raw)
	if not snapshot.inspect(raw) then return nil end
	local xml,err=common.xml.ParseXML(raw)
	if err or not xml or not xml[1] then return nil end
	local root=xml[1]
	local out={Other={attrib=root.attrib,children={}}}
	for _,node in ipairs(root) do
		if type(node)=="table" and known[node.elem] then out[node.elem]=node
		else out.Other.children[#out.Other.children+1]=node end
	end
	return out
end
local function equal(a,b,budget,depth)
	budget.left=budget.left-1
	if budget.left<0 or depth>64 then error("comparison bounds") end
	if type(a)~=type(b) then return false end
	if type(a)~="table" then return a==b end
	for k,v in pairs(a) do
		if not equal(v,b[k],budget,depth+1) then return false end
	end
	for k in pairs(b) do if a[k]==nil then return false end end
	return true
end
function M.preview(current,backup,revision,now)
	if type(current)~="table" or type(backup)~="table" or type(current.path)~="string"
		or current.path~=backup.path or type(revision)~="number" or type(now)~="number" then return nil,"identity" end
	local ok,p,q=pcall(function() return projection(current.raw),projection(backup.raw) end)
	if not ok or not p or not q then return nil,"preview_invalid" end
	local changes={}
	local budget={left=200000}
	local valid=pcall(function()
		for _,key in ipairs(sections) do changes[key]=not equal(p[key],q[key],budget,0) end
	end)
	if not valid then return nil,"preview_invalid" end
	return {path=current.path,currentRaw=current.raw,backupRaw=backup.raw,backupAt=backup.capturedAt,
		revision=revision,at=now,expires=now+120,changes=changes,
		currentLevel=current.meta.level,backupLevel=backup.meta.level,
		currentBytes=#current.raw,backupBytes=#backup.raw,identical=current.raw==backup.raw,
		state="previewed"}
end
function M.eligible(p,path,revision,now,dirty)
	return type(p)=="table" and (p.state=="previewed" or p.state=="acknowledged")
		and p.path==path and p.revision==revision and type(now)=="number"
		and now>=p.at and now<p.expires and dirty==false
end
-- A dirty or stale acknowledged preview cannot become usable again.
-- The caller must discard it; a fresh comparison and acknowledgement is required.
function M.revoked(p,path,revision,now,dirty)
	if type(p)~="table" then return true end
	return p.path~=path or p.revision~=revision or type(now)~="number"
		or now<p.at or now>=p.expires or (p.state=="acknowledged" and dirty~=false)
end
function M.approve(p,current,backup,revision,now,dirty)
	if type(current)~="table" or type(backup)~="table"
		or not M.eligible(p,current.path,revision,now,dirty) or p.state~="previewed"
		or current.path~=backup.path or p.currentRaw~=current.raw or p.backupRaw~=backup.raw
		or p.backupAt~=backup.capturedAt then return nil,"preview_stale" end
	-- Return a new record; never extend the original expiry.
	local approved={}
	for k,v in pairs(p) do approved[k]=v end
	approved.state="acknowledged"
	return approved
end
function M.fixture()
	local raw='<PathOfBuilding><Build level="78"/><Items/><Skills/><Tree/><Config/></PathOfBuilding>'
	local function record(r,path,at)
		return {raw=r,path=path or "test.xml",capturedAt=at or 10,meta=snapshot.inspect(r)}
	end
	local a,b=record(raw),record(raw)
	local p=M.preview(a,b,1,100)
	-- gsub returns both text and replacement count; keep only the text.
	local changed=record((raw:gsub("<Items/>",'<Items><Item id="1"/></Items>')))
	local d=M.preview(changed,b,1,100)
	local other=record((raw:gsub("</PathOfBuilding>","<Notes>new</Notes></PathOfBuilding>")))
	local e=M.preview(other,b,1,100)
	local approved=M.approve(p,a,b,1,101,false)
	local count=0
	for _,k in ipairs(sections) do if p and not p.changes[k] then count=count+1 end end
	local checks={
		p and p.identical and count==6,
		d and not d.identical and d.changes.Items and not d.changes.Skills and not d.changes.Other,
		e and e.changes.Other and not e.changes.Items,
		M.preview(a,record(raw,"other.xml"),1,100)==nil,
		M.preview(record("<Other/>"),b,1,100)==nil,
		approved and approved.state=="acknowledged" and approved.expires==220 and p.state=="previewed",
		M.approve(p,changed,b,1,101,false)==nil,
		M.approve(p,a,changed,1,101,false)==nil,
		M.approve(p,a,record(raw,nil,11),1,101,false)==nil,
		M.approve(p,a,b,2,101,false)==nil,
		M.approve(p,a,b,1,220,false)==nil,
		M.approve(p,a,b,1,99,false)==nil,
		M.approve(p,a,b,1,101,true)==nil,
		M.approve(approved,a,b,1,101,false)==nil,
		M.approve(nil,a,b,1,101,false)==nil,
		M.eligible(p,"other.xml",1,101,false)==false,
		approved and M.revoked(approved,a.path,1,101,true),
		approved and M.revoked(approved,a.path,1,220,false),
		approved and not M.revoked(approved,a.path,1,101,false),
	}
	local passed=0
	for i=1,19 do if checks[i] then passed=passed+1 end end
	return passed,19
end
return M
