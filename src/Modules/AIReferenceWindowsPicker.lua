-- Explicit, synchronous Windows Open dialog; no child process or file I/O.
-- Standard Windows DLLs only. A selected path is a draft, never an import.
local M={}
local browser=require("Modules.AIReferenceBrowser")
local capacity=32768
function M.validatePath(path)
	if type(path)~="string" or #path>4096 or path:find("[%c]") then return nil end
	local p=path:gsub("\\","/")
	local dir,name=p:match("^(.*[/])([^/]+)$")
	if not dir or not name then return nil end
	local result=browser.child(dir,name,false)
	if result~=p then return nil end
	return result
end
-- Validate only the return contract, never trust a dialog's filter alone.
function M.selectWith(native,start)
	local ok,path,why=pcall(native,start)
	if not ok then return nil,"unavailable" end
	if not path then
		if why=="cancelled" or why=="path" or why=="cwd" then return nil,why end
		return nil,"unavailable"
	end
	local validated=M.validatePath(path)
	if not validated then return nil,"path" end
	return validated
end
local api
local function bindings()
	if api then return api end
	local ffi=require("ffi")
	if ffi.os~="Windows" then return nil end
	-- OPENFILENAMEW layout, including the final reserved fields. Pointer
	-- fields and LPARAM are pointer-sized on both x86 and x64.
	ffi.cdef[[
	typedef struct {
		uint32_t lStructSize;
		void *hwndOwner;
		void *hInstance;
		const uint16_t *lpstrFilter;
		uint16_t *lpstrCustomFilter;
		uint32_t nMaxCustFilter;
		uint32_t nFilterIndex;
		uint16_t *lpstrFile;
		uint32_t nMaxFile;
		uint16_t *lpstrFileTitle;
		uint32_t nMaxFileTitle;
		const uint16_t *lpstrInitialDir;
		const uint16_t *lpstrTitle;
		uint32_t Flags;
		uint16_t nFileOffset;
		uint16_t nFileExtension;
		const uint16_t *lpstrDefExt;
		intptr_t lCustData;
		void *lpfnHook;
		const uint16_t *lpTemplateName;
		void *pvReserved;
		uint32_t dwReserved;
		uint32_t FlagsEx;
	} PoBAIReferenceOpenFilenameW;
	int __stdcall GetOpenFileNameW(PoBAIReferenceOpenFilenameW *);
	uint32_t __stdcall CommDlgExtendedError(void);
	void * __stdcall GetActiveWindow(void);
	int __stdcall MultiByteToWideChar(uint32_t, uint32_t, const char *, int, uint16_t *, int);
	int __stdcall WideCharToMultiByte(uint32_t, uint32_t, const uint16_t *, int, char *, int, const char *, int *);
	uint32_t __stdcall GetCurrentDirectoryW(uint32_t, uint16_t *);
	int __stdcall SetCurrentDirectoryW(const uint16_t *);
	uint32_t __stdcall GetDriveTypeW(const uint16_t *);
	]]
	local bytes=ffi.sizeof("PoBAIReferenceOpenFilenameW")
	if bytes~=(ffi.abi("64bit") and 152 or 88) then return nil end
	api={ffi=ffi,kernel=ffi.load("kernel32.dll"),user=ffi.load("user32.dll"),dialog=ffi.load("comdlg32.dll")}
	return api
end
local function native(start)
	local b=bindings()
	if not b then return nil,"unavailable" end
	local ffi,k,u,d=b.ffi,b.kernel,b.user,b.dialog
	local function wide(s)
		local n=k.MultiByteToWideChar(65001,8,s,#s,nil,0)
		if n<=0 or n>=capacity then return nil end
		local buf=ffi.new("uint16_t[?]",n+1)
		if k.MultiByteToWideChar(65001,8,s,#s,buf,n)~=n then return nil end
		return buf
	end
	local function utf8(buf)
		local n=0
		while n<capacity and buf[n]~=0 do n=n+1 end
		if n==0 or n==capacity then return nil end
		local bytes=k.WideCharToMultiByte(65001,128,buf,n,nil,0,nil,nil)
		if bytes<=0 or bytes>4096 then return nil end
		local out=ffi.new("char[?]",bytes)
		if k.WideCharToMultiByte(65001,128,buf,n,out,bytes,nil,nil)~=bytes then return nil end
		return ffi.string(out,bytes)
	end
	local owner=u.GetActiveWindow()
	if owner==nil then return nil,"unavailable" end
	local filter=wide("PoB XML builds (*.xml)\0*.xml\0\0")
	local title=wide("Select reference PoB XML")
	local ext=wide("xml")
	local initial=browser.directory(start)
	local initialDir=initial and wide((initial:gsub("/","\\"))) or nil
	if not filter or not title or not ext then return nil,"unavailable" end
	local original=ffi.new("uint16_t[?]",capacity)
	local oldLen=k.GetCurrentDirectoryW(capacity,original)
	if oldLen==0 or oldLen>=capacity then return nil,"unavailable" end
	local file=ffi.new("uint16_t[?]",capacity)
	local ofn=ffi.new("PoBAIReferenceOpenFilenameW[1]")
	ofn[0].lStructSize=ffi.sizeof("PoBAIReferenceOpenFilenameW")
	ofn[0].hwndOwner=owner
	ofn[0].lpstrFilter=filter
	ofn[0].nFilterIndex=1
	ofn[0].lpstrFile=file
	ofn[0].nMaxFile=capacity
	ofn[0].lpstrInitialDir=initialDir
	ofn[0].lpstrTitle=title
	ofn[0].lpstrDefExt=ext
	-- Explorer, existing file/path, hide read-only, no CWD change,
	-- no recent-file entry and no shortcut dereference. Single selection.
	ofn[0].Flags=0x00080000+0x00001000+0x00000800+0x00000004+0x00000008+0x02000000+0x00100000
	local ok,chosen,code=pcall(function()
		local selected=d.GetOpenFileNameW(ofn)~=0
		return selected,selected and 0 or tonumber(d.CommDlgExtendedError())
	end)
	-- GetOpenFileName's NOCHANGEDIR flag is not reliable. Restore the
	-- previous process directory explicitly before returning any result.
	local after=ffi.new("uint16_t[?]",capacity)
	local newLen=k.GetCurrentDirectoryW(capacity,after)
	if newLen~=oldLen or ffi.string(original,oldLen*2)~=ffi.string(after,oldLen*2) then
		if k.SetCurrentDirectoryW(original)==0 then return nil,"cwd" end
		local restored=k.GetCurrentDirectoryW(capacity,after)
		if restored~=oldLen or ffi.string(original,oldLen*2)~=ffi.string(after,oldLen*2) then return nil,"cwd" end
	end
	if not ok then return nil,"unavailable" end
	if not chosen then return nil,code==0 and "cancelled" or "unavailable" end
	local path=M.validatePath(utf8(file))
	if not path then return nil,"path" end
	-- Refuse network-mapped drives as well as UNC paths for this picker.
	local root=wide(path:sub(1,3):gsub("/","\\"))
	local drive=root and tonumber(k.GetDriveTypeW(root))
	if drive~=2 and drive~=3 and drive~=5 and drive~=6 then return nil,"path" end
	return path
end
function M.pick(start)
	return M.selectWith(native,start)
end
function M.fixture()
	local function choose(path,reason)
		return M.selectWith(function() return path,reason end,"C:/Builds/")
	end
	local cancelled,why=choose(nil,"cancelled")
	local unavailable,why2=M.selectWith(function() error("fixture") end,"C:/")
	local bad,why3=choose("C:/bad.txt")
	local checks={
		M.validatePath("C:\\Builds\\Reference.xml")=="C:/Builds/Reference.xml",
		M.validatePath("D:/Downloads/Example.XML")=="D:/Downloads/Example.XML",
		M.validatePath("//server/share/x.xml")==nil,
		M.validatePath("C:/../x.xml")==nil,
		M.validatePath("C:/x.xml\0other")==nil,
		M.validatePath("relative.xml")==nil,
		choose("C:/Builds/Reference.xml")=="C:/Builds/Reference.xml",
		cancelled==nil and why=="cancelled",
		unavailable==nil and why2=="unavailable",
		bad==nil and why3=="path",
	}
	local passed=0
	for i=1,10 do if checks[i] then passed=passed+1 end end
	return passed,10
end
return M
