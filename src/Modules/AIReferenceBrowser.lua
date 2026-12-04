-- Native, nonrecursive, read-only directory enumeration for reference selection.
-- No file contents, shell, loader, network API, settings or mailbox access.
local M={}
local cap=200
local function nameOK(name)
	return type(name)=="string" and #name>0 and #name<=255 and name~="." and name~=".."
		and not name:find("[%c\\/:*?\"<>|]") and not name:match("[%. ]$")
end
function M.directory(path)
	if type(path)~="string" or #path>4096 or path:find("[%c]") then return nil end
	local p=path:gsub("\\","/")
	if not p:match("^%a:/") or p:find("//",1,true) then return nil end
	for part in p:sub(4):gmatch("[^/]+") do if not nameOK(part) then return nil end end
	if p:sub(-1)~="/" then p=p.."/" end
	if #p>4096 then return nil end
	return p
end
function M.parent(path)
	local p=M.directory(path)
	if not p or #p<=3 then return nil end
	return p:match("^(.*[/])[^/]+/$")
end
function M.child(path,name,folder)
	local p=M.directory(path)
	if not p or not nameOK(name) or (not folder and name:lower():sub(-4)~=".xml") then return nil end
	local result=p..name..(folder and "/" or "")
	if #result>4096 then return nil end
	return result
end
local function enumerate(search,path,folder)
	local handle
	local ok,rows,limited=pcall(function()
		handle=search(path..(folder and "*" or "*.xml"),folder)
		local entries,seen={},{}
		local count=0
		while handle do
			count=count+1
			local name=handle:GetFileName()
			local full=M.child(path,name,folder)
			if full and not seen[full:lower()] then
				seen[full:lower()]=true
				entries[#entries+1]={name=name,path=full,folder=folder}
			end
			local more=handle:NextFile()
			if not more then return entries,false end
			if count>=cap then return entries,true end
		end
		return entries,false
	end)
	if handle then
		local closed=pcall(function() if handle.Close then handle:Close() end end)
		if not closed then return nil,"unavailable" end
	end
	if not ok then return nil,"unavailable" end
	table.sort(rows,function(a,b) return a.name:lower()<b.name:lower() end)
	return rows,limited
end
function M.list(path,search)
	local p=M.directory(path)
	if not p or type(search)~="function" then return nil,"path" end
	local folders,fl=enumerate(search,p,true)
	if not folders then return nil,fl end
	local files,il=enumerate(search,p,false)
	if not files then return nil,il end
	local list={}
	for _,rows in ipairs({folders,files}) do
		for _,entry in ipairs(rows) do
			-- Numeric index disambiguates labels containing PoB colour escapes.
			entry.label=tostring(#list+1)..". "..(entry.folder and "[Folder] " or "")..entry.name:gsub("%^","?")
			list[#list+1]=entry
		end
	end
	return {directory=p,entries=list,limited=fl or il}
end
function M.fixture()
	local function mock(names,dirs)
		return function(_,folder)
			local a=folder and dirs or names
			if #a==0 then return nil end
			local i=1
			return {GetFileName=function() return a[i] end,NextFile=function() i=i+1;return i<=#a end}
		end
	end
	local list=M.list("C:/Builds",mock({"b.xml","A.XML","bad.txt","../bad.xml","a.xml"},{"Sub",".."}))
	local many={}
	for i=1,201 do many[i]=tostring(i)..".xml" end
	local bounded=M.list("C:/",mock(many,{}))
	local checks={
		M.directory("C:\\Builds")=="C:/Builds/",
		M.directory("C:/")=="C:/",
		M.directory("relative")==nil,
		M.directory("//server/share")==nil,
		M.directory("C:/../bad")==nil,
		M.directory("C:/wild*")==nil,
		M.parent("C:/Builds/Sub/")=="C:/Builds/",
		M.parent("C:/")==nil,
		M.child("C:/","Sub",true)=="C:/Sub/",
		M.child("C:/","A.XML",false)=="C:/A.XML",
		M.child("C:/","bad.txt",false)==nil,
		M.child("C:/","../bad.xml",false)==nil,
		list and #list.entries==3 and list.entries[1].folder and list.entries[2].name=="A.XML" and list.entries[3].name=="b.xml",
		bounded and bounded.limited and #bounded.entries==200,
		M.list("C:/",function() error("fixture") end)==nil,
		M.list("C:/",mock({},{})).directory=="C:/",
	}
	local passed=0
	for i=1,16 do if checks[i] then passed=passed+1 end end
	return passed,16
end
return M
