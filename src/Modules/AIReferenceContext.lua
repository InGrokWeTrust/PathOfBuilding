-- Read-only native calculation context, not an equivalence or uptime claim.
local M={}
local function finite(n) return type(n)=="number" and n==n and math.abs(n)<math.huge end
local function canonical(value)
	local seen,parts,bytes,count={},{},0,0
	local function add(s)
		bytes=bytes+#s
		assert(bytes<=65536,"context size")
		parts[#parts+1]=s
	end
	local function scalar(v)
		local t=type(v)
		if t=="string" then return "s"..#v..":"..v
		elseif t=="boolean" then return v and "b1" or "b0"
		elseif finite(v) then return "n"..string.format("%.17g",v)..";" end
		error("context scalar")
	end
	local function walk(v,depth)
		count=count+1; assert(count<=8192 and depth<=12,"context depth")
		if type(v)~="table" then add(scalar(v));return end
		assert(not seen[v],"context cycle");seen[v]=true
		local keys={}
		for k in pairs(v) do keys[#keys+1]={key=k,order=scalar(k)} end
		table.sort(keys,function(a,b) return a.order<b.order end)
		add("{")
		for _,entry in ipairs(keys) do add(entry.order);walk(v[entry.key],depth+1) end
		add("}");seen[v]=nil
	end
	walk(value,0)
	return table.concat(parts)
end
M.canonical=canonical
local function text(v)
	assert(type(v)=="string" and #v>0 and #v<=160 and not v:find("[%c]"),"context label")
	return v
end
function M.capture(build,nativeEnv)
	local env=assert(nativeEnv or build.calcsTab.mainEnv)
	assert((env.mode=="MAIN" or env.mode=="CALCULATOR") and env.mode_buffs and env.mode_combat and env.mode_effective)
	local output=assert(env.player.output)
	local skill=assert(env.player.mainSkill)
	local effect=assert(skill.activeEffect)
	local granted=assert(effect.grantedEffect)
	local instance=effect.srcInstance or {}
	local group=assert(skill.socketGroup or build.skillsTab.socketGroupList[build.mainSocketGroup])
	local config=build.configTab
	local set=assert(config.configSets[config.activeConfigSetId])
	local selected={}
	for _,key in ipairs({"skillPart","skillStageCount","skillMineCount","skillMinion","skillMinionSkill","skillMinionItemSet",
		"skillMinionCount","skillTotemCount","skillTrapCount","skillProxyCount"}) do
		if instance[key]~=nil then selected[key]=instance[key] end
	end
	local charges={}
	for _,key in ipairs({"PowerCharges","FrenzyCharges","EnduranceCharges","Rage","BlitzCharges","InspirationCharges",
		"BrutalCharges","AfflictionCharges","AbsorptionCharges","SpiritCharges","SpiritInfusions","SiphoningCharges",
		"ChallengerCharges","BloodCharges","BrineCharges","GhostShrouds"}) do
		if output[key]~=nil then assert(finite(output[key]));charges[key]=output[key] end
	end
	local flasks,tinctures={},{}
	for item,active in pairs(env.flasks or {}) do
		if active then
			local slot=assert(env.flaskSlotMap and env.flaskSlotMap[item])
			flasks[slot]=text(item.baseName)
		end
	end
	for item,active in pairs(env.tinctures or {}) do
		if active then tinctures[#tinctures+1]=text(item.baseName) end
	end
	table.sort(tinctures)
	local count=0
	for _ in pairs(flasks) do count=count+1 end
	local skillName=text(granted.name)
	local boss=config.input.enemyIsBoss
	if boss==nil then boss="default" end
	boss=text(tostring(boss))
	local assumptions=canonical({gameVersion=build.targetVersion,treeVersion=build.spec.treeVersion,
		level=env.player.level,mode="EFFECTIVE",enemyLevel=env.enemyLevel,
		input=config.input,placeholder=config.placeholder,customMods=set.customModsList or {},
		skill={name=skillName,id=granted.id or skillName,group=build.mainSocketGroup,
			active=group.mainActiveSkill or 1,selection=selected},
		flasks=flasks,tinctures=tinctures,charges=charges})
	local part=selected.skillPart or 1
	assert(finite(part) and part%1==0 and part>=1)
	assert(finite(env.enemyLevel) and env.enemyLevel%1==0 and env.enemyLevel>=1 and env.enemyLevel<=100)
	return {version=1,status="captured",assumptions=assumptions,skill=skillName,part=part,
		enemyLevel=env.enemyLevel,enemyBoss=boss,flasks=count,power=charges.PowerCharges or 0,
		frenzy=charges.FrenzyCharges or 0,endurance=charges.EnduranceCharges or 0,rage=charges.Rage or 0}
end
function M.fixture()
	local a=M.canonical({x=1,y=true,z="a:b"})
	local b=M.canonical({z="a:b",y=true,x=1})
	local cyc={};cyc.self=cyc
	local checks={a==b,a~=M.canonical({x="1",y=true,z="a:b"}),
		M.canonical({a="x",b="y"})~=M.canonical({a="xb",b="y"}),
		not pcall(M.canonical,cyc),not pcall(M.canonical,{x=math.huge}),
		not pcall(M.canonical,string.rep("x",65537))}
	local n=0
	for _,v in ipairs(checks) do if v then n=n+1 end end
	return n,#checks
end
return M
