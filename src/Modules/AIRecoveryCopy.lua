-- Isolated saved XML copy only. No original-file write, loader, automatic
-- switch, overwrite, delete, mailbox action or live build mutation.
local snapshot=require("Modules.AIRecoverySnapshot")
local preview=require("Modules.AIRecoveryPreview")
local M={}
local limit=8*1024*1024
local function nameFor(path)
	if type(path)~="string" or #path==0 or #path>4096 or path:lower():sub(-4)~=".xml"
		or path:find("[%z\r\n]") or path:lower():match("recovery%-copy%-v1%-%d+%.xml$") then return nil end
	local h=5381
	for i=1,#path do h=(h*33+path:byte(i))%4294967296 end
	return "recovery-copy-v1-"..string.format("%.0f",h)..".xml"
end
function M.authorize(p,current,backup,revision,now,dirty)
	if type(current)~="table" or type(backup)~="table" or not nameFor(current.path)
		or not preview.eligible(p,current.path,revision,now,dirty) or p.state~="acknowledged"
		or current.path~=backup.path or p.currentRaw~=current.raw or p.backupRaw~=backup.raw
		or p.backupAt~=backup.capturedAt or not snapshot.inspect(current.raw)
		or not snapshot.inspect(backup.raw) then return nil,"copy_approval" end
	return {path=current.path,name=nameFor(current.path),raw=backup.raw,currentRaw=current.raw,
		backupAt=backup.capturedAt,expires=p.expires,revision=revision}
end
local function read(path)
	local f,_,code=io.open(path,"rb")
	if not f then return nil,code==2 and "missing" or "io" end
	local ok,raw=pcall(f.read,f,limit+1)
	local closed=f:close()
	if not ok or not closed or type(raw)~="string" or #raw>limit then return nil,"io" end
	return raw
end
local function write(path,raw)
	local f=io.open(path,"wb")
	if not f then return false end
	local wrote=f:write(raw)
	local closed=f:close()
	return not not (wrote and closed)
end
local disk={read=read,write=write,rename=os.rename}
-- Recheck is internal only: re-read both protected files and approval
-- immediately before publication. Windows rename refuses replacement.
local function publish(dir,plan,recheck,fs)
	if type(dir)~="string" or type(plan)~="table" or nameFor(plan.path)~=plan.name
		or type(plan.name)~="string" or not snapshot.inspect(plan.raw) then return nil,"copy_invalid" end
	local target=dir..plan.name
	local temp=target..".tmp"
	local function absent(path)
		local raw,reason=fs.read(path)
		return raw==nil and reason=="missing"
	end
	if not absent(target) then return nil,"copy_exists" end
	if not absent(temp) then return nil,"copy_temp" end
	if not recheck() then return nil,"copy_approval" end
	if not fs.write(temp,plan.raw) then return nil,"copy_temp" end
	if fs.read(temp)~=plan.raw then return nil,"copy_temp" end
	if not recheck() then return nil,"copy_temp" end
	if not absent(target) then return nil,"copy_exists" end
	if not fs.rename(temp,target) then return nil,"copy_temp" end
	if fs.read(target)~=plan.raw then return nil,"copy_invalid" end
	return {name=plan.name,bytes=#plan.raw}
end
function M.publish(dir,plan,recheck)
	if package.config:sub(1,1)~="\\" then return nil,"copy_platform" end
	return publish(dir,plan,recheck,disk)
end
function M.verify(dir,backup)
	if type(dir)~="string" or type(backup)~="table" or not snapshot.inspect(backup.raw) then return nil,"copy_invalid" end
	local name=nameFor(backup.path)
	if not name then return nil,"copy_invalid" end
	local raw,why=read(dir..name)
	if not raw then return nil,why=="missing" and "copy_missing" or "copy_invalid" end
	if raw~=backup.raw then return nil,"copy_invalid" end
	return {name=name,bytes=#raw}
end
function M.fixture()
	local raw='<PathOfBuilding><Build level="78"/><Items/><Skills/><Tree/><Config/></PathOfBuilding>'
	local modified=(raw:gsub('level="78"','level="79"'))
	local function record(r,path,at)
		return {path=path or "test.xml",raw=r,capturedAt=at or 10,meta=snapshot.inspect(r)}
	end
	local current,backup=record(modified),record(raw)
	local p=preview.preview(current,backup,1,100)
	local a=preview.approve(p,current,backup,1,101,false)
	local plan=M.authorize(a,current,backup,1,102,false)
	local checks={
		plan and plan.raw==raw and plan.currentRaw==modified,
		M.authorize(p,current,backup,1,102,false)==nil,
		M.authorize(nil,current,backup,1,102,false)==nil,
		M.authorize(a,current,backup,1,220,false)==nil,
		M.authorize(a,current,backup,2,102,false)==nil,
		M.authorize(a,current,backup,1,102,true)==nil,
		M.authorize(a,record(raw),backup,1,102,false)==nil,
		M.authorize(a,current,record(modified),1,102,false)==nil,
		M.authorize(a,current,record(raw,nil,11),1,102,false)==nil,
		nameFor("recovery-copy-v1-123.xml")==nil,
	}
	local function simulation(mode)
		if not plan then return false end
		local target="test/"..plan.name
		local temp=target..".tmp"
		local data={["original"]=modified,["backup"]=raw}
		if mode=="exists" then data[target]="old" end
		if mode=="temp" then data[temp]="old" end
		local count=0
		local fs={
			read=function(path) if data[path]~=nil then return data[path] end return nil,"missing" end,
			write=function(path,v) if path~=temp or data[path]~=nil then return false end
				data[path]=mode=="corrupt" and v.." " or v; return true end,
			rename=function(from,to) if mode=="rename" or from~=temp or to~=target or data[to]~=nil then return false end
				data[to]=data[from]; data[from]=nil; return true end,
		}
		local result,why=publish("test/",plan,function()
			count=count+1
			return mode~="stale" or count==1
		end,fs)
		if data.original~=modified or data.backup~=raw then return false end
		if mode=="success" then return result and data[target]==raw and data[temp]==nil and result.bytes==#raw end
		if mode=="exists" then return not result and why=="copy_exists" and data[target]=="old" and data[temp]==nil end
		if mode=="temp" then return not result and why=="copy_temp" and data[temp]=="old" and data[target]==nil end
		return not result and why=="copy_temp" and data[target]==nil
	end
	for _,mode in ipairs({"success","exists","temp","corrupt","stale","rename"}) do
		checks[10+_]=not not simulation(mode)
	end
	local passed=0
	for i=1,16 do if checks[i] then passed=passed+1 end end
	return passed,16
end
return M
