-- Immutable local saved-file backup. No loading, restoration, mailbox or source-file writes.
-- Adler-32 detects accidental corruption, not malicious tampering.
local json=require("dkjson")
local snapshot=require("Modules.AIRecoverySnapshot")
local M={}
local magic="POB-AI-BACKUP-1\n"
local maxHeader=32768
local maxRecord=8*1024*1024+maxHeader+#magic+1
local function integer(n,lo,hi)
	return type(n)=="number" and n%1==0 and n>=lo and n<=hi
end
local function validPath(path)
	return type(path)=="string" and #path>0 and #path<=4096
		and path:lower():sub(-4)==".xml" and not path:find("[%z\r\n]")
end
local function checksum(raw)
	local a,b=1,0
	for i=1,#raw do
		a=(a+raw:byte(i))%65521
		b=(b+a)%65521
	end
	return string.format("%.0f",b*65536+a)
end
local function signature(path,at,raw)
	return checksum(path.."\0"..string.format("%.0f",at).."\0"..raw)
end
function M.encode(s)
	if type(s)~="table" or not validPath(s.path) or not integer(s.capturedAt,1,9007199254740990) then return nil end
	local meta=snapshot.inspect(s.raw)
	if not meta then return nil end
	local header=json.encode({version=1,path=s.path,capturedAt=s.capturedAt,bytes=meta.bytes,
		checksum=signature(s.path,s.capturedAt,s.raw)})
	if type(header)~="string" or #header>maxHeader or header:find("\n",1,true) then return nil end
	return magic..header.."\n"..s.raw
end
function M.decode(record,path)
	if not validPath(path) or type(record)~="string" or #record>maxRecord
		or record:sub(1,#magic)~=magic then return nil,"backup_invalid" end
	local stop=record:find("\n",#magic+1,true)
	if not stop or stop-#magic-1>maxHeader then return nil,"backup_invalid" end
	local header=record:sub(#magic+1,stop-1)
	local ok,h,pos,err=pcall(json.decode,header)
	if not ok or err or type(h)~="table" or type(pos)~="number"
		or header:sub(pos):find("%S") or h.version~=1 or h.path~=path
		or not integer(h.capturedAt,1,9007199254740990) or not integer(h.bytes,1,8*1024*1024)
		or type(h.checksum)~="string" then return nil,"backup_invalid" end
	local fields={version=true,path=true,capturedAt=true,bytes=true,checksum=true}
	for k in pairs(h) do if not fields[k] then return nil,"backup_invalid" end end
	local raw=record:sub(stop+1)
	if #raw~=h.bytes or signature(path,h.capturedAt,raw)~=h.checksum then return nil,"backup_invalid" end
	local meta=snapshot.inspect(raw)
	if not meta then return nil,"backup_invalid" end
	return {path=path,raw=raw,meta=meta,capturedAt=h.capturedAt}
end
local function filename(dir,path)
	if type(dir)~="string" or not validPath(path) then return nil end
	local h=5381
	for i=1,#path do h=(h*33+path:byte(i))%4294967296 end
	-- Exact path is also stored and verified; collision never authorizes overwrite.
	return dir.."recovery-v1-"..string.format("%.0f",h)..".pobbackup"
end
local function readRecord(path)
	local f,_,code=io.open(path,"rb")
	if not f then return nil,code==2 and "backup_missing" or "backup_io" end
	local ok,raw=pcall(f.read,f,maxRecord+1)
	local closed=f:close()
	if not ok or not closed or type(raw)~="string" then return nil,"backup_io" end
	if #raw>maxRecord then return nil,"backup_invalid" end
	return raw
end
function M.load(dir,path)
	local target=filename(dir,path)
	if not target then return nil,"path" end
	local raw,why=readRecord(target)
	if not raw then return nil,why end
	return M.decode(raw,path)
end
function M.store(dir,s)
	-- Windows CRT rename refuses an existing destination. No replace/delete
	-- operation is used. Other platforms fail closed until separately tested.
	if package.config:sub(1,1)~="\\" then return nil,"backup_platform" end
	local target=filename(dir,s.path)
	if not target then return nil,"path" end
	local existing,why=readRecord(target)
	if existing or why~="backup_missing" then return nil,"backup_exists" end
	local temporary=target..".tmp"
	local temp,whyTemp=readRecord(temporary)
	if temp or whyTemp~="backup_missing" then return nil,"backup_temp" end
	local encoded=M.encode(s)
	if not encoded then return nil,"backup_invalid" end
	local file=io.open(temporary,"wb")
	if not file then return nil,"backup_io" end
	local wrote=file:write(encoded)
	local closed=file:close()
	if not wrote or not closed then return nil,"backup_temp" end
	local checked=readRecord(temporary)
	if checked~=encoded or not M.decode(checked,s.path) then return nil,"backup_temp" end
	local again,againWhy=readRecord(target)
	if again or againWhy~="backup_missing" then return nil,"backup_exists" end
	if not os.rename(temporary,target) then return nil,"backup_temp" end
	local final,finalWhy=M.load(dir,s.path)
	if not final or final.raw~=s.raw or final.capturedAt~=s.capturedAt then return nil,finalWhy or "backup_invalid" end
	return final
end
function M.fixture()
	local raw='<PathOfBuilding><Build level="78"/><Items/><Skills/><Tree/><Config/></PathOfBuilding>'
	local s={path="C:/sample.xml",capturedAt=12345,raw=raw}
	local encoded=M.encode(s)
	local decoded=encoded and M.decode(encoded,s.path)
	local checks={
		checksum("Wikipedia")=="300286872",
		type(encoded)=="string",
		decoded and decoded.raw==raw,
		decoded and decoded.capturedAt==s.capturedAt,
		decoded and decoded.meta.sections==5,
		M.decode(encoded,"C:/other.xml")==nil,
		M.decode(encoded:sub(1,-2),s.path)==nil,
		M.decode(encoded.." ",s.path)==nil,
		M.decode(encoded:gsub('level="78"','level="79"'),s.path)==nil,
		M.decode(encoded:gsub("12345","12346"),s.path)==nil,
		M.decode("invalid",s.path)==nil,
		M.encode({path=s.path,raw="<Other/>",capturedAt=1})==nil,
		M.encode({path="sample.txt",raw=raw,capturedAt=1})==nil,
		M.encode({path=s.path,raw=raw,capturedAt=0})==nil,
	}
	local passed=0
	for i=1,14 do if checks[i] then passed=passed+1 end end
	return passed,14
end
return M
