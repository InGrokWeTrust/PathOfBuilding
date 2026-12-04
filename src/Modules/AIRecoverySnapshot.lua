-- Local saved-file evidence; captured snapshots remain session-only. Never serialise the live build,
-- invoke loaders, save, export, dispatch, or restore from this module.
local M={}
local limit=8*1024*1024
local required={Build=true,Items=true,Skills=true,Tree=true,Config=true}
local function validPath(path)
	return type(path)=="string" and #path>0 and #path<=4096 and path:lower():sub(-4)==".xml"
		and not path:find("[%z\r\n]")
end
function M.inspect(raw)
	if type(raw)~="string" or #raw==0 or #raw>limit then return nil,"size" end
	-- Only the native saved-build format. No DTD/entity declarations.
	if raw:upper():find("<!DOCTYPE",1,true) or raw:upper():find("<!ENTITY",1,true) then return nil,"format" end
	local ok,xml,err=pcall(common.xml.ParseXML,raw)
	if not ok or err or type(xml)~="table" or type(xml[1])~="table" or xml[1].elem~="PathOfBuilding" then return nil,"format" end
	local seen,level={},nil
	for _,node in ipairs(xml[1]) do
		if type(node)=="table" and required[node.elem] then
			if seen[node.elem] then return nil,"sections" end
			seen[node.elem]=true
			if node.elem=="Build" then level=type(node.attrib)=="table" and tonumber(node.attrib.level) or nil end
		end
	end
	for name in pairs(required) do if not seen[name] then return nil,"sections" end end
	if type(level)~="number" or level%1~=0 or level<1 or level>100 then return nil,"level" end
	return {bytes=#raw,level=level,sections=5}
end
function M.read(path)
	if not validPath(path) then return nil,"path" end
	local file=io.open(path,"rb")
	if not file then return nil,"read" end
	local ok,raw=pcall(file.read,file,limit+1)
	local closed=file:close()
	if not ok or not closed or type(raw)~="string" then return nil,"read" end
	local meta,reason=M.inspect(raw)
	if not meta then return nil,reason end
	-- Keep exact bytes and identity private to the current build/session.
	return {path=path,raw=raw,meta=meta,capturedAt=os.time()}
end
function M.compare(snapshot,path,current)
	if type(snapshot)~="table" or not validPath(path) or snapshot.path~=path
		or type(current)~="table" or current.path~=path or type(snapshot.raw)~="string"
		or type(current.raw)~="string" then return nil,"identity" end
	return snapshot.raw==current.raw and "identical" or "changed"
end
function M.fixture()
	local valid='<PathOfBuilding><Build level="78"/><Items/><Skills/><Tree/><Config/></PathOfBuilding>'
	local meta=M.inspect(valid)
	local a={path="sample.xml",raw=valid}
	local b={path="sample.xml",raw=valid}
	local checks={
		meta and meta.bytes==#valid and meta.level==78 and meta.sections==5,
		M.inspect("")==nil,
		M.inspect(string.rep("x",limit+1))==nil,
		M.inspect("<Other/>")==nil,
		M.inspect(valid:gsub("<Items/>",""))==nil,
		M.inspect(valid:gsub("<Items/>","<Items/><Items/>"))==nil,
		M.inspect(valid:gsub('level="78"','level="101"'))==nil,
		M.inspect('<!DOCTYPE PathOfBuilding>'..valid)==nil,
		M.compare(a,"sample.xml",b)=="identical",
		M.compare(a,"sample.xml",{path="sample.xml",raw=valid.." "})=="changed",
		M.compare(a,"other.xml",b)==nil,
		M.compare(a,"sample.xml",{path="other.xml",raw=valid})==nil,
	}
	local passed=0
	for i=1,12 do if checks[i] then passed=passed+1 end end
	return passed,12
end
return M
