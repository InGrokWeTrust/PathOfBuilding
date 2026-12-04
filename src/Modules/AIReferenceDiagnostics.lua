-- Local reference diagnostics. No build edits, trade actions or sustained claim.
local M={}
M.slots={{"Weapon1","Weapon 1"},{"Weapon2","Weapon 2"},{"BodyArmour","Body Armour"},
	{"Helmet","Helmet"},{"Gloves","Gloves"},{"Boots","Boots"},{"Ring1","Ring 1"},
	{"Ring2","Ring 2"},{"Ring3","Ring 3"},{"Amulet","Amulet"},{"Belt","Belt"}}
M.colours={"R","G","B","W"}
M.socketFields={"Status","Capacity","Links","Colours","NeedR","NeedG","NeedB","NeedW",
	"HaveR","HaveG","HaveB","HaveW","From","To"}
M.extraKeys={"AIManaOneUseEach","AIManaSumNativeRates","AILifeOneUseEach","AILifeSumNativeRates",
	"AIReferenceConfiguredResourceStatus","AIReferenceResourceFixturePassed","AIReferenceSocketFixturePassed",
	"AIReferenceSocketUnassigned","AIReferenceSocketOtherSlots","AIReferenceRequiredManaCost",
	"AIReferenceRequiredManaRate","AIReferenceEligibleManaCost","AIReferenceEligibleManaRate"}
function M.addAllowedKeys(allowed)
	for _,key in ipairs(M.extraKeys) do allowed[key]=true end
	for _,slot in ipairs(M.slots) do
		for _,field in ipairs(M.socketFields) do allowed["AIRefSocket"..slot[1]..field]=true end
	end
end
local function finite(v) return type(v)=="number" and v==v and math.abs(v)<1e12 end
local function nonnegative(v) return finite(v) and v>=0 end
local function close(a,b) return finite(a) and finite(b) and math.abs(a-b)<=1e-6*math.max(1,math.abs(a),math.abs(b)) end

-- Nominal stress remains unchanged. Only a fully covered, independently
-- affordable zero-mandatory-mana scenario can override a failed nominal
-- mana stress result for CONFIGURED reference targets. Mixed-cost builds
-- retain the conservative gate; no assumption about attack/spell ordering.
function M.combined(s,r,e)
	local nominal=s.AIGemResourceStatus
	if nominal~=0 and nominal~=1 then nominal=-1 end
	local function original() return nominal end
	if type(e)~="table" or e.complete~=1 or type(e.rows)~="table"
		or #e.rows<1 or #e.rows>24 or #e.rows~=s.AIResourceSkillCount
		or #e.rows~=s.AIResourceCalculatedCount then return original() end
	local required,rate,eligible,eligibleRate,life,lifeRate=0,0,0,0,0,0
	local mains=0
	for _,row in ipairs(e.rows) do
		if row.activation~=1 or row.unsupported~=0 or not nonnegative(row.ManaCost)
			or not nonnegative(row.ManaPerSecondCost) or not nonnegative(row.LifeCost)
			or not nonnegative(row.LifePerSecondCost) or row.ManaCostPayablePool~=s.ManaUnreserved
			or row.LifeUnreserved~=s.LifeUnreserved then return original() end
		if row.main==1 then mains=mains+1 end
		if row.manaException==1 and (row.sourceSlot==1 or row.sourceSlot==2) and row.triggered==0 then
			eligible=eligible+row.ManaCost; eligibleRate=eligibleRate+row.ManaPerSecondCost
		elseif row.manaException==0 and row.sourceSlot==0 then
			required=required+row.ManaCost; rate=rate+row.ManaPerSecondCost
		else return original() end
		life=life+row.LifeCost; lifeRate=lifeRate+row.LifePerSecondCost
	end
	if mains~=1 or not close(required+eligible,r.AIManaOneUseEach)
		or not close(rate+eligibleRate,r.AIManaSumNativeRates)
		or not close(life,r.AILifeOneUseEach) or not close(lifeRate,r.AILifeSumNativeRates) then return original() end
	local status=nominal
	if nominal==0 and required==0 and rate==0 and (eligible>0 or eligibleRate>0)
		and s.MainSkillManaAffordable==1 and s.AIGemResourceActivationMet==1 and s.AIGemResourceReservationMet==1
		and r.AIResourceManaComplete==1 and r.AIResourceLifeComplete==1
		and r.AIGemResourceUnsupportedCosts==0 and r.AIGemResourceUnaffordableSkills==0
		and nonnegative(s.ManaUnreserved) and nonnegative(s.LifeUnreserved)
		and finite(r.AIManaFullPoolBurstMargin) and finite(r.AIManaAllRatesCombatMargin)
		and (r.AIManaFullPoolBurstMargin<0 or r.AIManaAllRatesCombatMargin<0)
		and close(s.ManaUnreserved-(required+eligible),r.AIManaFullPoolBurstMargin)
		and close(s.LifeUnreserved-life,r.AIGemResourceLifeBurstMargin)
		and r.AIGemResourceLifeBurstMargin>0
		and finite(r.AIRecoveryLifeAllRatesCombatMargin) and r.AIRecoveryLifeAllRatesCombatMargin>=0 then
		status=1
	end
	return status,required,rate,eligible,eligibleRate
end

-- Use the existing linked-cluster matcher for both the actual equipment
-- and disposable one-colour alternatives. Never edit the native item.
function M.socket(groups,item,fit)
	local f=fit(groups,item)
	local out={Status=f.AISocketRequirementsMet,Capacity=f.AISocketCapacityMet,
		Links=f.AISocketLinksMet,Colours=f.AISocketColoursMet,From=0,To=0}
	for _,c in ipairs(M.colours) do out["Need"..c]=0;out["Have"..c]=0 end
	for _,g in ipairs(groups) do for _,c in ipairs(g) do
		if out["Need"..c]~=nil then out["Need"..c]=out["Need"..c]+1 end
	end end
	if type(item)=="table" and type(item.sockets)=="table" then
		for _,v in ipairs(item.sockets) do
			if out["Have"..tostring(v.color)]~=nil then out["Have"..v.color]=out["Have"..v.color]+1 end
		end
		if #item.sockets<=12 and out.Status==0 and out.Capacity==1 and out.Links==1 and out.Colours==0 then
			local sockets={}
			for i,v in ipairs(item.sockets) do sockets[i]={color=v.color,group=v.group} end
			sockets.colourAlwaysMatches=item.sockets.colourAlwaysMatches
			for i,v in ipairs(sockets) do
				local from
				for j=1,3 do if M.colours[j]==v.color then from=j end end
				if from then
					for to=1,3 do if from~=to then
						v.color=M.colours[to]
						if fit(groups,{sockets=sockets}).AISocketRequirementsMet==1 then
							out.From,out.To=from,to
							return out
						end
					end end
					v.color=M.colours[from]
				end
			end
		end
	end
	return out
end

function M.fixture()
	local n=0
	local function check(ok) if not ok then error("configured resource fixture failed",2) end n=n+1 end
	local s={AIGemResourceStatus=0,AIResourceSkillCount=1,AIResourceCalculatedCount=1,
		ManaUnreserved=46,LifeUnreserved=100,MainSkillManaAffordable=1,
		AIGemResourceActivationMet=1,AIGemResourceReservationMet=1}
	local r={AIManaOneUseEach=73,AIManaSumNativeRates=259,AILifeOneUseEach=10,AILifeSumNativeRates=20,
		AIResourceManaComplete=1,AIResourceLifeComplete=1,AIGemResourceUnsupportedCosts=0,
		AIGemResourceUnaffordableSkills=0,AIManaFullPoolBurstMargin=-27,AIManaAllRatesCombatMargin=-200,
		AIGemResourceLifeBurstMargin=90,AIRecoveryLifeAllRatesCombatMargin=5}
	local row={main=1,activation=1,unsupported=0,ManaCost=73,ManaPerSecondCost=259,
		ManaCostPayablePool=46,LifeCost=10,LifePerSecondCost=20,LifeUnreserved=100,
		manaException=1,sourceSlot=2,triggered=0}
	local e={complete=1,rows={row}}
	local a,b,c,d,f=M.combined(s,r,e);check(a==1 and b==0 and c==0 and d==73 and f==259)
	local function reject(t,k,v) local old=t[k];t[k]=v;check(M.combined(s,r,e)~=1);t[k]=old end
	reject(row,"manaException",0);reject(row,"sourceSlot",0);reject(row,"triggered",1)
	reject(row,"unsupported",1);reject(e,"complete",0);reject(s,"AIResourceCalculatedCount",0)
	reject(s,"AIGemResourceReservationMet",0);reject(r,"AIRecoveryLifeAllRatesCombatMargin",-1)
	reject(r,"AIGemResourceLifeBurstMargin",0);reject(r,"AIResourceManaComplete",0)
	reject(r,"AIManaSumNativeRates",258)
	-- A positive mandatory cost cannot be assumed available after an attack.
	local spell={main=0,activation=1,unsupported=0,ManaCost=5,ManaPerSecondCost=1,
		ManaCostPayablePool=46,LifeCost=0,LifePerSecondCost=0,LifeUnreserved=100,
		manaException=0,sourceSlot=0,triggered=0}
	e.rows[2]=spell;s.AIResourceSkillCount=2;s.AIResourceCalculatedCount=2
	r.AIManaOneUseEach=78;r.AIManaSumNativeRates=260;r.AIManaFullPoolBurstMargin=-32
	check(M.combined(s,r,e)==0)
	return n
end
return M
