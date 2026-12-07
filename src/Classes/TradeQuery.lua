-- Path of Building
--
-- Module: Trade Query
-- Provides PoB Trader pane for interacting with PoE Trade
--


local dkjson = require "dkjson"
local comparisonHistory = require("Modules.AIComparisonHistory")
local itemSlotHelper = require("Modules.ItemSlotHelper")
local tradeHelpers = require("Classes.TradeHelpers")
local weightedRatioOutputs = require("Modules.TradeScore")

local get_time = os.time
local t_insert = table.insert
local t_remove = table.remove
local t_sort = table.sort
local m_max = math.max
local m_min = math.min
local m_ceil = math.ceil
local s_format = string.format

local baseSlots = { "Weapon 1", "Weapon 2", "Weapon 1 Swap", "Weapon 2 Swap", "Helmet", "Body Armour", "Gloves", "Boots", "Amulet", "Ring 1", "Ring 2", "Ring 3", "Belt", "Flask 1", "Flask 2", "Flask 3", "Flask 4", "Flask 5" }

---@class TradeQuery
local TradeQueryClass = newClass("TradeQuery")

---@param itemsTab ItemsTab
function TradeQueryClass:TradeQuery(itemsTab)
	self.itemsTab = itemsTab
	self.itemsTab.leagueDropList = { }
	self.totalPrice = { }
	self.controls = { }
	-- table of price results index by slot and number of fetched results
	self.resultTbl = { }
	self.sortedResultTbl = { }
	self.itemIndexTbl = { }
	-- tooltip acceleration tables
	self.onlyWeightedBaseOutput = { }
	self.lastComparedWeightList = { }

	-- default set of trade item sort selection
	---@type TradeQuerySlotTable[]
	self.slotTables = { }
	self.pbItemSortSelectionIndex = 1
	-- for each realm and league, a table of values of each currency in div
	--- @type table<string, table<string, table<string, number>>>
	self.pbCurrencyConversion = {}
	self.lastCurrencyFileTime = { }
	self.pbFileTimestampDiff = { }
	self.pbRealm = ""
	self.pbRealmIndex = 1
	self.pbLeagueIndex = 1
	-- table holding all realm/league pairs. (allLeagues[realm] = [league.id,...])
	self.allLeagues = {}
	-- realm id-text table to pair realm name with API parameter
	self.realmIds = {
		["PC"] = "pc",
		["Xbox"] = "xbox",
		["Sony"] = "sony"
	}
	--- @type integer?
	self.backoffFinish = nil
	-- last query for each row
	self.lastQueries = {}

	self.tradeQueryRequests = new("TradeQueryRequests"):TradeQueryRequests()
	if not main.api then
		main.api = new("PoEAPI"):PoEAPI(main.lastToken, main.lastRefreshToken, main.tokenExpiry)
	end

	self.hostName = "https://www.pathofexile.com/"
	-- www. optional
	self.hostNamePattern = "h?t?t?p?s?:?/?/?w?w?w?%.?pathofexile%.com/"
	return self
end



-- Method to pull down and interpret available leagues from PoE
function TradeQueryClass:PullLeagueList()
	launch:DownloadPage(
		self.hostName .. "api/leagues?type=main&compact=1",
		function(response, errMsg)
			if errMsg then
				self:SetNotice(self.controls.pbNotice, "Error: " .. tostring(errMsg))
				return "POE ERROR", "Error: "..errMsg
			else
				local json_data = dkjson.decode(response.body)
				if not json_data then
					self:SetNotice(self.controls.pbNotice, "Failed to Get PoE League List response")
					return
				end
				table.sort(json_data, function(a, b)
					if a.endAt == nil then return false end
					if b.endAt == nil then return true end
					return a.id < b.id
				end)
				self.itemsTab.leagueDropList = {}
				for _, league_data in pairs(json_data) do
					if not league_data.id:find("SSF") then
						t_insert(self.itemsTab.leagueDropList,league_data.id)
					end
				end
				self.controls.league:SetList(self.itemsTab.leagueDropList)
				self.controls.league.selIndex = 1
				self.pbLeague = self.itemsTab.leagueDropList[self.controls.league.selIndex]
			end
		end)
end

--- @param currencyId string
--- @param amount integer
--- @return number?
function TradeQueryClass:ConvertCurrencyToDivs(currencyId, amount)
	local map = self.pbCurrencyConversion[self.pbRealm] and self.pbCurrencyConversion[self.pbRealm][self.pbLeague]
	if map and map[currencyId] then
		return amount * map[currencyId]
	end
end

local generalCurrencies = {
	["Metadata/Items/Currency/CurrencyModValues"] = true,
	["Metadata/Items/Currency/CurrencyRerollRare"] = true
}

-- Method to pull down and interpret the Currency Exchange JSON endpoint data
function TradeQueryClass:PullCXData()
	local realm = self.pbRealm
	if realm == "" then
		return
	end
	local now = get_time()
	-- Limit Currency Conversion request to 1 per hour
	if self.pbCurrencyConversion[realm] and ((now - self.pbCurrencyConversion[realm].timestamp) < 61 * 60) then
		return
	end

	-- download json containing short names for each item id
	launch:DownloadPage("https://www.pathofexile.com/api/trade/data/static", function(response, errMsg)
		if errMsg then
			self:SetNotice(self.controls.pbNotice, "Error: " .. tostring(errMsg))
			return
		end

		local static = dkjson.decode(response.body)
		if not static then
			self:SetNotice(self.controls.pbNotice, "Could not decode static trade data")
			return
		end
		local url = "https://web.poecdn.com/api/currency-exchange"
		if realm ~= "pc" then
			url = url .. "/" .. realm
		end
		local hourSeconds = 60 * 60
		url = url .. "/" .. ((math.floor(now / hourSeconds) - 1) * hourSeconds)
		launch:DownloadPage(url, function(response, errMsg)
			if errMsg then
				self:SetNotice(self.controls.pbNotice, "Error: " .. tostring(errMsg))
				return
			end
			local json = dkjson.decode(response.body)
			if not json then
				self:SetNotice(self.controls.pbNotice, "Malformed CX API response")
				return
			end

			if json.error then
				self:SetNotice(self.controls.pbNotice, "CX error: " .. json.error.message)
				return
			end
			local success, result = pcall(function()
				-- short currency names for each base item type id
				local currencyNames = {}
				local currencyIdMap = {}
				for id, name in pairs(require("Data.CurrencyNames")) do
					currencyIdMap[name] = id
				end
				for _, entry in ipairs(static.result[1].entries) do
					if entry.id ~= "sep" then
						local itemID = currencyIdMap[entry.text]
						-- Not every bulk trade item is exported as currency.
						if itemID then
							currencyNames[itemID] = entry.id
						end
					end
				end

				local out = {}
				for _, entry in ipairs(json.markets) do
					local league = entry.league
					if not out[league] then
						out[league] = {}
					end
					local leagueOut = out[league]

					-- Base type IDs are in the form Metadata/Items/.../CurrencyModValues.
					local fromID = entry.market_pair[1]
					local toID = entry.market_pair[2]

					-- Normalize entries to price each currency in chaos or divines.
					if generalCurrencies[fromID] and toID ~= "Metadata/Items/Currency/CurrencyModValues" then
						fromID, toID = toID, fromID
					end

					local fromShort = currencyNames[fromID]
					local toShort = currencyNames[toID]
					if not fromShort or not generalCurrencies[toID] or entry.lowest_ratio[fromID] == 0 then
						goto CXContinue
					end

					local newEntry = {
						currency = toShort,
						price = entry.lowest_ratio[toID] / entry.lowest_ratio[fromID],
						stock = entry.highest_stock[fromID]
					}
					-- Only keep the most popular option.
					if not leagueOut[fromShort] or leagueOut[fromShort].stock < newEntry.stock then
						leagueOut[fromShort] = newEntry
					end
					::CXContinue::
				end

				-- Convert any chaos prices to divine equivalent prices.
				for leagueName, leagueEntries in pairs(out) do
					for from, to in pairs(leagueEntries) do
						if to.currency ~= "divine" then
							local divEntry = leagueEntries[to.currency]
							if not divEntry then
								leagueEntries[from] = nil
							else
								leagueEntries[from] = divEntry.price * to.price
							end
						end
					end
					for from, to in pairs(leagueEntries) do
						if type(to) == "table" then
							leagueEntries[from] = to.price
						end
					end
					if not next(leagueEntries) then
						out[leagueName] = nil
					else
						leagueEntries.divine = 1
					end
				end

				return out
			end)
			if not success then
				self:SetNotice(self.controls.pbNotice, "Failed to process CX response")
				ConPrintf("CX error: %s", result)
				return
			end
			result.timestamp = now
			self.pbCurrencyConversion[realm] = result
		end)
	end)
end

local function initStatSortSelectionList(list)
	t_insert(list,  {
		label = "Full DPS",
		stat = "FullDPS",
		weightMult = 1.0,
	})
	t_insert(list,  {
		label = "Effective Hit Pool",
		stat = "TotalEHP",
		weightMult = 0.5,
	})
end

-- we do not want to overwrite previous list if the new list is the default, e.g. hitting reset multiple times in a row
local function isSameAsDefaultList(list)
	return list and #list == 2
		and list[1].stat == "FullDPS" and list[1].weightMult == 1.0
		and list[2].stat == "TotalEHP" and list[2].weightMult == 0.5
end

-- Opens the item pricing popup
function TradeQueryClass:PriceItem()
	self.tradeQueryGenerator = new("TradeQueryGenerator"):TradeQueryGenerator(self)
	main.onFrameFuncs["TradeQueryGenerator"] = function()
		self.tradeQueryGenerator:OnFrame()
	end

	-- Set main Price Builder pane height and width
	local row_height = 20
	local row_vertical_padding = 4
	local top_pane_alignment_ref = nil
	local pane_margins_horizontal = 16
	local pane_margins_vertical = 16

	local newItemList = { }
	for index, itemSetId in ipairs(self.itemsTab.itemSetOrderList) do
		local itemSet = self.itemsTab.itemSets[itemSetId]
		t_insert(newItemList, itemSet.title or "Default")
	end
	self.controls.setSelect = new("DropDownControl"):DropDownControl({"TOPLEFT", nil, "TOPLEFT"}, {pane_margins_horizontal, pane_margins_vertical, 188, row_height}, newItemList, function(index, value)
		self.itemsTab:SetActiveItemSet(self.itemsTab.itemSetOrderList[index])
		self.itemsTab:AddUndoState()
	end)
	self.controls.setSelect.enableDroppedWidth = true
	self.controls.setSelect.enabled = function()
		return #self.itemsTab.itemSetOrderList > 1
	end

	self.loginStatus = function()
		if main.api.authToken then
			self.clickTime = nil
			return "Authenticated"
		elseif self.clickTime then
			local left = m_max(0,(self.clickTime + 60) - os.time())
			if left == 0 then
				self.clickTime = nil
				return "Not authenticated"
			else
				return "Logging in... (" .. left .. ")"
			end
		else
			return colorCodes.WARNING.."Not authenticated"
		end
	end

	if main.api.authToken then
		main.api:ValidateAuth(function(valid)
			if valid then
				return
			else
				main.api:ResetDetails()
			end
		end)
	end
	self.controls.tradeAuthButton = new("ButtonControl"):ButtonControl({"TOPLEFT", self.controls.setSelect, "TOPLEFT"}, {0, row_height + row_vertical_padding, 188, row_height}, self.loginStatus, function()
		-- LOGIN
		if not main.api.authToken then
			main.api:FetchAuthToken(function()
				if main.api.authToken then
					self.loginStatus = "Authenticated"

					main.lastToken = main.api.authToken
					main.lastRefreshToken = main.api.refreshToken
					main.tokenExpiry = main.api.tokenExpiry
					main:SaveSettings()

					TradeQueryClass:SetNotice(self.controls.pbNotice, "")
				else
					self.loginStatus = colorCodes.WARNING.."Not authenticated"
				end
			end)
			self.clickTime = os.time()
		-- LOGOUT
		else
			main.lastToken = nil
			main.api.authToken = nil
			main.lastRefreshToken = nil
			main.api.refreshToken = nil
			main.tokenExpiry = nil
			main.api.tokenExpiry = nil
			main:SaveSettings()
		end
	end)
	self.controls.tradeAuthButton.tooltipText = [[
The Trader feature supports two modes of operation depending on the authorization availability.
You can click this button to authorize PoB by logging in.

^2Session Mode^7
- Requires authorization on pathofexile.com.
- You can search, compare, and quickly import items without leaving Path of Building.
- You can select an item and search it directly.
- You can generate and perform searches for the private leagues you are participating.

^xFF9922No Session Mode^7
- Doesn't require authorization.
- You cannot search and compare items in Path of Building.
- You can generate weighted search URLs but have to visit the trade site and manually import items.
- You can only generate weighted searches for public leagues. (Generated searches can be modified
on trade site to work on other leagues and realms)]]

	-- Buyout selection
	self.tradeTypes = {
		"Instant buyout",
		"Instant buyout and in person",
		"In person (online in league)",
		"In person (online)",
		"Any (includes offline)"
	}

	self.controls.tradeTypeSelection = new("DropDownControl"):DropDownControl({ "TOPLEFT", self.controls.tradeAuthButton, "BOTTOMLEFT" },
		{ 0, row_vertical_padding, 188, row_height }, self.tradeTypes, function(index, value)
			self.tradeTypeIndex = index
		end)
	-- remember previous choice
	self.controls.tradeTypeSelection:SetSel(self.tradeTypeIndex or 1)

	-- Fetches Box
	self.maxFetchPerSearchDefault = 2
	self.controls.fetchCountEdit = new("EditControl"):EditControl({"TOPRIGHT", nil, "TOPRIGHT"}, {-12, 19, 150, row_height}, "", "Fetch Pages", "%D", 3, function(buf)
		self.maxFetchPages = m_min(m_max(tonumber(buf) or self.maxFetchPerSearchDefault, 1), 10)
		self.tradeQueryRequests.maxFetchPerSearch = 10 * self.maxFetchPages
		self.controls.fetchCountEdit.focusValue = self.maxFetchPages
	end)
	self.controls.fetchCountEdit.focusValue = self.maxFetchPerSearchDefault
	self.tradeQueryRequests.maxFetchPerSearch = 10 * self.maxFetchPerSearchDefault
	self.controls.fetchCountEdit:SetText(tostring(self.maxFetchPages or self.maxFetchPerSearchDefault))
	function self.controls.fetchCountEdit:OnFocusLost()
		self:SetText(tostring(self.focusValue))
	end
	self.controls.fetchCountEdit.tooltipFunc = function(tooltip)
		tooltip:Clear()
		tooltip:AddLine(16, "Specify maximum number of item pages to retrieve per search from PoE Trade.")
		tooltip:AddLine(16, "Each page fetches up to 10 items.")
		tooltip:AddLine(16, "Acceptable Range is: 1 to 10")
	end

	-- Stat sort popup button
	-- if the list is nil or empty, set default sorting, otherwise keep whatever was loaded from xml
	if not self.statSortSelectionList or (#self.statSortSelectionList) == 0 then
		self.statSortSelectionList = { }
		initStatSortSelectionList(self.statSortSelectionList)
	end
	self.controls.StatWeightMultipliersButton = new("ButtonControl"):ButtonControl({"TOPRIGHT", self.controls.fetchCountEdit, "BOTTOMRIGHT"}, {0, row_vertical_padding, 150, row_height}, "^7Adjust search weights", function()
		self.itemsTab.modFlag = true
		self:SetStatWeights()
	end)
	self.controls.StatWeightMultipliersButton.tooltipFunc = function(tooltip)
		tooltip:Clear()
		tooltip:AddLine(16, "Sorts the weights by the stats selected multiplied by a value")
		tooltip:AddLine(16, "Currently sorting by:")
		for _, stat in ipairs(self.statSortSelectionList) do
			tooltip:AddLine(16, s_format("%s: %.2f", stat.label, stat.weightMult))
		end
	end
	self.sortModes = {
		StatValue = "(Highest) Stat Value",
		StatValuePrice = "Stat Value / Price",
		Price = "(Lowest) Price",
		Weight = "(Highest) Weighted Sum",
	}
	-- Item sort dropdown
	self.itemSortSelectionList = {
		self.sortModes.StatValue,
		self.sortModes.StatValuePrice,
		self.sortModes.Price,
		self.sortModes.Weight,
	}
	self.controls.itemSortSelection = new("DropDownControl"):DropDownControl({"TOPRIGHT", self.controls.StatWeightMultipliersButton, "TOPLEFT"}, {-8, 0, 170, row_height}, self.itemSortSelectionList, function(index, value)
		self.pbItemSortSelectionIndex = index
		for row_idx, _ in pairs(self.resultTbl) do
			self:UpdateControlsWithItems(row_idx)
		end
	end)
	self.controls.itemSortSelection.tooltipText =
[[Weighted Sum searches will always sort using descending weighted sum
Additional post filtering options can be done these include:
Highest Stat Value - Sort from highest to lowest Stat Value change of equipping item
Highest Stat Value / Price - Sorts from highest to lowest by estimated Stat Value per currency
Lowest Price - Sorts from lowest to highest price of retrieved items
Highest Weight - Displays the order retrieved from trade]]
	-- avoid calling selFunc to avoid updating controls before they are initialised
	self.controls.itemSortSelection:SetSel(self.pbItemSortSelectionIndex, true)
	self.controls.itemSortSelectionLabel = new("LabelControl"):LabelControl({"TOPRIGHT", self.controls.itemSortSelection, "TOPLEFT"}, {-4, 0, 56, 16}, "^7Sort By:")

	-- Realm selection
	self.controls.realmLabel = new("LabelControl"):LabelControl({"LEFT", self.controls.setSelect, "RIGHT"}, {18, 0, 20, row_height - 4}, "^7Realm:")
	self.controls.realm = new("DropDownControl"):DropDownControl({"LEFT", self.controls.realmLabel, "RIGHT"}, {6, 0, 150, row_height}, self.realmDropList, function(index, value)
		self.pbRealmIndex = index
		if self.pbRealm ~= self.realmIds[value] then
			self.pbRealm = self.realmIds[value]
			self:PullCXData()
		end
		local function setLeagueDropList()
			self.itemsTab.leagueDropList = copyTable(self.allLeagues[self.pbRealm])
			self.controls.league:SetList(self.itemsTab.leagueDropList)
			-- invalidate selIndex to trigger select function call in the SetSel
			self.controls.league.selIndex = nil
			self.controls.league:SetSel(self.pbLeagueIndex)
		end
		if self.allLeagues[self.pbRealm] then
			setLeagueDropList()
		else
			self.tradeQueryRequests:FetchLeagues(self.pbRealm, function(leagues, errMsg)
				if errMsg then
					self:SetNotice(self.controls.pbNotice, "Error while fetching league list: "..errMsg)
					return
				end
				local sorted_leagues = { }
				for _, league in ipairs(leagues) do
					if league ~= "Standard" and  league ~= "Ruthless" and league ~= "Hardcore" and league ~= "Hardcore Ruthless" then
						t_insert(sorted_leagues, league)
					end
				end
				t_insert(sorted_leagues, "Standard")
				t_insert(sorted_leagues, "Hardcore")
				t_insert(sorted_leagues, "Ruthless")
				t_insert(sorted_leagues, "Hardcore Ruthless")
				self.allLeagues[self.pbRealm] = sorted_leagues
				setLeagueDropList()
			end)
		end
	end)
	self.controls.realm:SetSel(self.pbRealmIndex)
	self.controls.realm.enabled = function()
		return #self.controls.realm.list > 1
	end

	-- League selection
	self.controls.leagueLabel = new("LabelControl"):LabelControl({"TOPRIGHT", self.controls.realmLabel, "TOPRIGHT"}, {0, row_height + row_vertical_padding, 20, row_height - 4}, "^7League:")
	self.controls.league = new("DropDownControl"):DropDownControl({"LEFT", self.controls.leagueLabel, "RIGHT"}, {6, 0, 150, row_height}, self.itemsTab.leagueDropList, function(index, value)
		self.pbLeagueIndex = index
		self.pbLeague = value
	end)
	self.controls.league:SetSel(self.pbLeagueIndex)
	self.controls.league.enabled = function()
		return #self.controls.league.list > 1
	end

	if self.pbRealm == "" then
		self:UpdateRealms()
	end

	local activeAbyssalSockets = {
		["Weapon 1"] = { }, ["Weapon 2"] = { }, ["Helmet"] = { }, ["Body Armour"] = { }, ["Gloves"] = { }, ["Boots"] = { }, ["Belt"] = { },
	}
	-- loop all slots, set any active abyssal sockets
	for index, slot in pairs(self.itemsTab.slots) do
		if index:find("Abyssal") and slot.shown() then
			t_insert(activeAbyssalSockets[slot.parentSlot.slotName], slot)
		end
	end
	for _, abyssal in pairs(activeAbyssalSockets) do -- sort Abyssal #1 > Abyssal #2 etc
		t_sort(abyssal, function(a, b)
			return a.label < b.label
		end)
	end

	-- Individual slot rows
	---@class TradeQuerySlotTable
	---@field slotName string Display name of the row, also the slot name for regular slots
	---@field fullName string? Actual slot name for abyssal sockets, where slotName is the shortened label
	---@field nodeId number? Passive tree node id for jewel socket rows
	---@field unique boolean? Row targets a specific unique instead of a slot
	---@field alreadyCorrupted boolean? The targeted unique only drops corrupted
	---@field selectedJewelNodeId number? Jewel socket the unique row searches for
	---@field selectedSlotName string? A slot name which was selected in the TradeQueryGenerator popup

	---@type TradeQuerySlotTable[]
	local slotTables = {}
	for _, slotName in ipairs(baseSlots) do
		if self.itemsTab.slots[slotName].shown() then
			t_insert(slotTables, { slotName = slotName })
		end
		-- add abyssal sockets to slotTables if exist for this slot
		if activeAbyssalSockets[slotName] then
			for _, abyssalSocket in pairs(activeAbyssalSockets[slotName]) do
				t_insert(slotTables, { slotName = abyssalSocket.label, fullName = abyssalSocket.slotName }) -- actual slotName doesn't fit/excessive in slotName on popup but is needed for exact matching later
			end
		end
	end
	local activeSocketList = { }
	for nodeId, slot in pairs(self.itemsTab.sockets) do
		if not slot.inactive then
			t_insert(activeSocketList, nodeId)
		end
	end
	table.sort(activeSocketList)
	local activeUniqueJewelSocket
	for _, nodeId in ipairs(activeSocketList) do
		if not activeUniqueJewelSocket and not self.itemsTab.build.spec.nodes[nodeId].containJewelSocket then
			activeUniqueJewelSocket = nodeId
		end
		t_insert(slotTables, { slotName = self.itemsTab.sockets[nodeId].label, nodeId = nodeId })
	end

	self.controls.sectionAnchor = new("LabelControl"):LabelControl({"LEFT", self.controls.tradeTypeSelection, "LEFT"}, {0, row_vertical_padding, 0, 0}, "")
	top_pane_alignment_ref = {"TOPLEFT", self.controls.sectionAnchor, "TOPLEFT"}
	local scrollBarShown = #slotTables > 21 -- clipping starts beyond this
	-- dynamically hide rows that are above or below the scrollBar
	local hideRowFunc = function(self, index)
		if scrollBarShown then
			local rowWithPadding = row_height + row_vertical_padding
			-- this many items fit in the scrollBar "box" so as the offset moves, we need to dynamically show what is within the boundaries
			local maxItemsInView = math.floor(self.controls.scrollBar.height / rowWithPadding) - 2
			if (index <= maxItemsInView and (self.controls.scrollBar.offset < (rowWithPadding * (index - 1) + row_vertical_padding))) or
				-- the second and in this applies if we have more than 44 slots because we need to hide the next "page" of rows as they go above the line, e.g. #23 could be above or below the "box"
				(index >= maxItemsInView + 1 and (self.controls.scrollBar.offset > rowWithPadding * (index - maxItemsInView) and self.controls.scrollBar.offset < rowWithPadding * (index - 1))) then
				return true
			end
		else
			return true
		end
		return false
	end
	for index, slotTbl in pairs(slotTables) do
		self.slotTables[index] = slotTbl
		self:PriceItemRowDisplay(index, top_pane_alignment_ref, row_vertical_padding, row_height)
		self.controls["name"..index].shown = function()
			return hideRowFunc(self, index)
		end
	end

	self.controls.otherTradesLabel = new("LabelControl"):LabelControl(top_pane_alignment_ref, {0, (#slotTables+1)*(row_height + row_vertical_padding), 100, 16}, "^8Other trades:")
	self.controls.otherTradesLabel.shown = function()
		return hideRowFunc(self, #slotTables+1)
	end
	local row_count = #slotTables + 1
	self.slotTables[row_count] = { slotName = "Megalomaniac", unique = true, alreadyCorrupted = true, selectedJewelNodeId = activeUniqueJewelSocket }
	self:PriceItemRowDisplay(row_count, top_pane_alignment_ref, row_vertical_padding, row_height)
	self.controls["name"..row_count].y = self.controls["name"..row_count].y + (row_height + row_vertical_padding) -- Megalomaniac needs to drop an extra row for "Other Trades"
	self.controls["name"..row_count].shown = function()
		return hideRowFunc(self, row_count)
	end
	row_count = row_count + 1
	-- Watcher's Eye
	self.slotTables[row_count] = { slotName = "Watcher's Eye", unique = true, selectedJewelNodeId = activeUniqueJewelSocket }
	self:PriceItemRowDisplay(row_count, top_pane_alignment_ref, row_vertical_padding, row_height)
	self.controls["name"..row_count].y = self.controls["name"..row_count].y + (row_height + row_vertical_padding)
	self.controls["name"..row_count].shown = function()
		return hideRowFunc(self, row_count)
	end
	row_count = row_count + 1

	-- Pearl of Tsoatha
	self.slotTables[row_count] = { slotName = "Pearl of Tsoatha", unique = true }
	self:PriceItemRowDisplay(row_count, top_pane_alignment_ref, row_vertical_padding, row_height)
	self.controls["name" .. row_count].y = self.controls["name" .. row_count].y + (row_height + row_vertical_padding)
	self.controls["name" .. row_count].shown = function()
		return hideRowFunc(self, row_count)
	end
	-- fix case where the row count is reduced from the last time the popup was
	-- opened, which would leave extra row controls in the menu
	for k, v in pairs(self.controls) do
		local number = k:match("(%d+)")
		if number and tonumber(number) > row_count then
			self.controls[k] = nil
		end
	end

	row_count = row_count + 2

	local effective_row_count = row_count - ((scrollBarShown and #slotTables >= 19) and #slotTables-19 or 0) + 2 + 2 -- Two top menu rows, two bottom rows, slots after #19 overlap the other controls at the bottom of the pane
	self.effective_rows_height = row_height * (effective_row_count - #slotTables + (18 - (#slotTables > 37 and 3 or 0))) -- scrollBar height, "18 - slotTables > 37" logic is fine tuning whitespace after last row
	self.pane_height = (row_height + row_vertical_padding) * effective_row_count + 3 * pane_margins_vertical + row_height / 2
	local pane_width = 885 + (scrollBarShown and 25 or 0)

	self.controls.scrollBar = new("ScrollBarControl"):ScrollBarControl({"TOPRIGHT", self.controls["StatWeightMultipliersButton"],"TOPRIGHT"}, {0, 25, 18, 0}, 50, "VERTICAL", false)
	self.controls.scrollBar.shown = function() return scrollBarShown end

	self.controls.fullPrice = new("LabelControl"):LabelControl({"BOTTOM", nil, "BOTTOM"}, {0, -row_height - pane_margins_vertical - row_vertical_padding, pane_width - 2 * pane_margins_horizontal, row_height}, "")
	self.controls.aiSearch = new("ButtonControl"):ButtonControl({"BOTTOMLEFT", nil, "BOTTOMLEFT"}, {pane_margins_horizontal, -pane_margins_vertical, 125, row_height}, "AI Search (local)", function()
		self:RunAITradeRequest()
	end)
	self.controls.aiSearch.tooltipText = "Run one local request from %LOCALAPPDATA%/PoBTradeBridge/request.json. Results stay local. No equipment is purchased or equipped."
	self.controls.aiSearch.enabled = function() return not self.aiBridgeBusy end
	self.controls.close = new("ButtonControl"):ButtonControl({"BOTTOM", nil, "BOTTOM"}, {0, -pane_margins_vertical, 90, row_height}, "Done", function()
		main:ClosePopup()
	end)

	self.controls.pbNotice = new("LabelControl"):LabelControl({"BOTTOMRIGHT", nil, "BOTTOMRIGHT"}, {-row_height - pane_margins_vertical - row_vertical_padding, -pane_margins_vertical, 300, row_height}, "")

	-- used in PopupDialog:Draw()
	local function scrollBarFunc()
		self.controls.scrollBar.height = self.pane_height-100
		self.controls.scrollBar:SetContentDimension(self.pane_height-100, self.effective_rows_height)
		self.controls.sectionAnchor.y = -self.controls.scrollBar.offset
	end

	local function onRateLimit(backoff)
		self.backoffFinish = get_time() + backoff
		self.countDown = coroutine.create(function()
			while self.backoffFinish do
				local now = get_time()
				if self.backoffFinish < (now + 0.5) then
					self.backoffFinish = nil
					self:SetNotice(self.controls.pbNotice, "")
					return
				end
				local msg = s_format("Rate limited. Retrying after %s seconds...", self.backoffFinish - now)
				self:SetNotice(self.controls.pbNotice, colorCodes.WARNING .. msg)
				coroutine.yield()
			end
		end)
	end
	main.onFrameFuncs["TradeQueryRequests"] = function()
		self.tradeQueryRequests:ProcessQueue(onRateLimit)
		if self.countDown then
			coroutine.resume(self.countDown)
			if coroutine.status(self.countDown) == "dead" then
				self.countDown = nil
			end
		end
	end
	self:PullCXData()
	main:OpenPopup(pane_width, self.pane_height, "Trader", self.controls, nil, nil, "close", (scrollBarShown and scrollBarFunc or nil))
end

-- Popup to set stat weight multipliers for sorting
function TradeQueryClass:SetStatWeights(previousSelectionList)
	previousSelectionList = previousSelectionList or {}
	local controls = { }
	local statList = { }
	local sliderController = { index = 1 }
	local popupHeight = 500

	local listYOffset = 45
	-- account for top gap, bottom button size and gap, and a gap before buttons
	local listHeight = popupHeight - 45 - 30 - 10

	controls.ListControl = new("TradeStatWeightMultiplierListControl"):TradeStatWeightMultiplierListControl({ "TOPLEFT", nil, "TOPRIGHT" },
		{ -410, 45, 400, listHeight }, statList, sliderController)

	for _, stat in ipairs(data.powerStatList) do
		if not stat.ignoreForItems and stat.label ~= "Name" then
			t_insert(statList, {
				label = "0      :  "..stat.label,
				stat = {
					label = stat.label,
					stat = stat.stat,
					transform = stat.transform,
					weightMult = 0,
				}
			})
		end
	end

	controls.SliderLabel = new("LabelControl"):LabelControl({ "TOPLEFT", nil, "TOPRIGHT" }, {-410, 20, 0, 16}, "^7"..statList[1].stat.label..":")
	controls.Slider = new("SliderControl"):SliderControl({ "TOPLEFT", controls.SliderLabel, "TOPRIGHT" }, {20, 0, 150, 16}, function(value)
		if value == 0 then
			controls.SliderValue.label = "^7Disabled"
			statList[sliderController.index].stat.weightMult = 0
			statList[sliderController.index].label = s_format("%d      :  ", 0)..statList[sliderController.index].stat.label
		else
			controls.SliderValue.label = s_format("^7%.2f", 0.01 + value * 0.99)
			statList[sliderController.index].stat.weightMult = 0.01 + value * 0.99
			statList[sliderController.index].label = s_format("%.2f :  ", 0.01 + value * 0.99)..statList[sliderController.index].stat.label
		end
	end)
	controls.SliderValue = new("LabelControl"):LabelControl({ "TOPLEFT", controls.Slider, "TOPRIGHT" }, {20, 0, 0, 16}, "^7Disabled")
	controls.Slider.tooltip.realDraw = controls.Slider.tooltip.Draw
	controls.Slider.tooltip.Draw = function(self, x, y, width, height, viewPort)
		local sliderOffsetX = round(184 * (1 - controls.Slider.val))
		local tooltipWidth, tooltipHeight = self:GetSize()
		if main.screenW >= 1338 - sliderOffsetX then
			return controls[stat.label.."Slider"].tooltip.realDraw(self, x - 8 - sliderOffsetX, y - 4 - tooltipHeight, width, height, viewPort)
		end
		return controls.Slider.tooltip.realDraw(self, x, y, width, height, viewPort)
	end
	sliderController.SliderLabel = controls.SliderLabel
	sliderController.Slider = controls.Slider
	sliderController.SliderValue = controls.SliderValue

	for _, statBase in ipairs(self.statSortSelectionList) do
		for _, stat in ipairs(statList) do
			if stat.stat.stat == statBase.stat then
				stat.stat.weightMult = statBase.weightMult
				stat.label = s_format("%.2f :  ", statBase.weightMult)..statBase.label
				if statList[sliderController.index].stat.stat == statBase.stat then
					controls.Slider:SetVal(statBase.weightMult == 1 and 1 or statBase.weightMult - 0.01)
				end
			end
		end
	end

	controls.finalise = new("ButtonControl"):ButtonControl({ "BOTTOM", nil, "BOTTOM" }, {-90, -10, 80, 20}, "Save", function()
		main:ClosePopup()

		-- used in ItemsTab to save to xml under TradeSearchWeights node
		local statSortSelectionList = {}
		for stat, statTable in pairs(statList) do
			if statTable.stat.weightMult > 0 then
				t_insert(statSortSelectionList, statTable.stat)
			end
		end
		if (#statSortSelectionList) > 0 then
			--THIS SHOULD REALLY GIVE A WARNING NOT JUST USE PREVIOUS
			self.statSortSelectionList = statSortSelectionList
		end
		for row_idx in pairs(self.resultTbl) do
			self:UpdateControlsWithItems(row_idx)
		end
    end)
	controls.cancel = new("ButtonControl"):ButtonControl({ "BOTTOM", nil, "BOTTOM" }, { 0, -10, 80, 20 }, "Cancel", function()
		if previousSelectionList and #previousSelectionList > 0 then
			self.statSortSelectionList = copyTable(previousSelectionList, true)
		end
		main:ClosePopup()
	end)
	controls.reset = new("ButtonControl"):ButtonControl({ "BOTTOM", nil, "BOTTOM" }, { 90, -10, 80, 20 }, "Reset", function()
		local previousSelection = { }
		if isSameAsDefaultList(self.statSortSelectionList) then
			previousSelection = copyTable(previousSelectionList, true)
		else
			previousSelection = copyTable(self.statSortSelectionList, true) -- this is so we can revert if user hits Cancel after Reset
		end
		self.statSortSelectionList = { }
		initStatSortSelectionList(self.statSortSelectionList)
		main:ClosePopup()
		self:SetStatWeights(previousSelection)
	end)
	main:OpenPopup(420, popupHeight, "Stat Weight Multipliers", controls)
end

-- Method to set the notice message in upper right of PoB Trader pane
function TradeQueryClass:SetNotice(notice_control, msg)
	if msg:find("No Matching Results") then
		msg = colorCodes.WARNING .. msg
	elseif msg:find("Error") then
		msg = colorCodes.NEGATIVE .. msg
	end
	notice_control.label = msg
end

-- Method to reduce the full output to only the values that were 'weighted'
function TradeQueryClass:ReduceOutput(output)
	local smallOutput = {}
	for _, statTable in ipairs(self.statSortSelectionList) do
		smallOutput[statTable.stat] = data.powerStatList.GetFromOutput(output, statTable, true)
		if statTable.stat == "FullDPS" and not output.FullDPS then
			smallOutput.TotalDPS = data.powerStatList.GetFromOutput(output, { stat = "TotalDPS" })
			smallOutput.TotalDotDPS = data.powerStatList.GetFromOutput(output, { stat = "TotalDotDPS" })
			smallOutput.CombinedDPS = data.powerStatList.GetFromOutput(output, { stat = "CombinedDPS" })
		end
	end
	return smallOutput
end

local function getTradeStatValue(output, statTable, useFullDpsFallback)
	if useFullDpsFallback then
		return data.powerStatList.GetFromOutput(output, { stat = "TotalDPS" }, true) +
			data.powerStatList.GetFromOutput(output, { stat = "TotalDotDPS" }, true) +
			data.powerStatList.GetFromOutput(output, { stat = "CombinedDPS" }, true)
	end
	return data.powerStatList.GetFromOutput(output, statTable, true)
end

local function getTradeStatRatio(baseOutput, newOutput, statTable)
	local useFullDpsFallback = statTable.stat == "FullDPS" and not (baseOutput.FullDPS and newOutput.FullDPS)
	local baseStat = getTradeStatValue(baseOutput, statTable, useFullDpsFallback)
	local newStat = getTradeStatValue(newOutput, statTable, useFullDpsFallback)
	if baseStat == math.huge then
		return newStat == math.huge and 1 or 0
	elseif newStat == math.huge then
		return data.misc.maxStatIncrease
	elseif baseStat == 0 then
		if newStat == 0 then
			return 1
		end
		return newStat > 0 and data.misc.maxStatIncrease or 0
	end
	return m_min(newStat / ((baseStat ~= 0) and baseStat or 1), data.misc.maxStatIncrease)
end

function TradeQueryClass:ComputeStatDetails(baseOutput, newOutput)
	local details = {}
	for _, statTable in ipairs(self.statSortSelectionList) do
		local statRatio = getTradeStatRatio(baseOutput, newOutput, statTable)
		local percentChange = (statRatio - 1) * 100
		if statTable.transform then
			percentChange = (statTable.transform(statRatio) - statTable.transform(1)) * 100
		end
		t_insert(details, {
			label = statTable.label,
			stat = statTable.stat,
			percentChange = percentChange,
			weightMult = statTable.weightMult or 0,
		})
	end
	return details
end

function TradeQueryClass:GetResultScorePercent(evaluation)
	if not evaluation or not evaluation.statDetails then
		return nil
	end
	local totalWeight = 0
	local scorePercent = 0
	for _, detail in ipairs(evaluation.statDetails) do
		local weightMult = detail.weightMult or 0
		totalWeight = totalWeight + weightMult
		scorePercent = scorePercent + (detail.percentChange or 0) * weightMult
	end
	return totalWeight > 0 and scorePercent / totalWeight or nil
end

-- Method to evaluate a result by getting it's output and weight
function TradeQueryClass:GetResultEvaluation(row_idx, result_index, calcFunc, baseOutput)
	local result = self.resultTbl[row_idx][result_index]
	if not calcFunc then -- Always evaluate when calcFunc is given
		calcFunc, baseOutput = self.itemsTab.build.calcsTab:GetMiscCalculator()
		local onlyWeightedBaseOutput = self:ReduceOutput(baseOutput)
		if not self.onlyWeightedBaseOutput[row_idx] then
			self.onlyWeightedBaseOutput[row_idx] = { }
		end
		if not self.lastComparedWeightList[row_idx] then
			self.lastComparedWeightList[row_idx] = { }
		end
		-- If the interesting stats are the same (the build hasn't changed) and result has already been evaluated, then just return that
		if result.evaluation and tableDeepEquals(onlyWeightedBaseOutput, self.onlyWeightedBaseOutput[row_idx][result_index]) and tableDeepEquals(self.statSortSelectionList, self.lastComparedWeightList[row_idx][result_index]) then
			return result.evaluation
		end
		self.onlyWeightedBaseOutput[row_idx][result_index] = onlyWeightedBaseOutput
		self.lastComparedWeightList[row_idx][result_index] = self.statSortSelectionList
	end
	local slotTbl = self.slotTables[row_idx]
	local jewelNodeId = slotTbl.nodeId or slotTbl.selectedJewelNodeId
	if slotTbl.slotName == "Megalomaniac" then
		local addedNodes = {}
		for nodeName in (result.item_string.."\r\n"):gmatch("1 Added Passive Skill is (.-)\r?\n") do
			t_insert(addedNodes, self.itemsTab.build.spec.tree.clusterNodeMap[nodeName])
		end
		local fullOutput12  = calcFunc({ addNodes = { [addedNodes[1]] = true, [addedNodes[2]] = true } })
		local fullOutput13  = calcFunc({ addNodes = { [addedNodes[1]] = true, [addedNodes[3]] = true } })
		local fullOutput23  = calcFunc({ addNodes = { [addedNodes[2]] = true, [addedNodes[3]] = true } })
		local fullOutput123 = calcFunc({ addNodes = { [addedNodes[1]] = true, [addedNodes[2]] = true, [addedNodes[3]] = true } })
		local output12  = self:ReduceOutput(fullOutput12)
		local output13  = self:ReduceOutput(fullOutput13)
		local output23  = self:ReduceOutput(fullOutput23)
		local output123 = self:ReduceOutput(fullOutput123)
		-- Sometimes the third node is as powerful as a wet noodle, so use weight per point spent, including the jewel socket
		local weight12  = self.tradeQueryGenerator.WeightedRatioOutputs(baseOutput, output12,  self.statSortSelectionList) / 4
		local weight13  = self.tradeQueryGenerator.WeightedRatioOutputs(baseOutput, output13,  self.statSortSelectionList) / 4
		local weight23  = self.tradeQueryGenerator.WeightedRatioOutputs(baseOutput, output23,  self.statSortSelectionList) / 4
		local weight123 = self.tradeQueryGenerator.WeightedRatioOutputs(baseOutput, output123, self.statSortSelectionList) / 5
		result.evaluation = {
			{ output = output12,  weight = weight12,  DNs = { addedNodes[1].dn, addedNodes[2].dn }, statDetails = self:ComputeStatDetails(baseOutput, fullOutput12) },
			{ output = output13,  weight = weight13,  DNs = { addedNodes[1].dn, addedNodes[3].dn }, statDetails = self:ComputeStatDetails(baseOutput, fullOutput13) },
			{ output = output23,  weight = weight23,  DNs = { addedNodes[2].dn, addedNodes[3].dn }, statDetails = self:ComputeStatDetails(baseOutput, fullOutput23) },
			{ output = output123, weight = weight123, DNs = { addedNodes[1].dn, addedNodes[2].dn, addedNodes[3].dn }, statDetails = self:ComputeStatDetails(baseOutput, fullOutput123) },
		}
		table.sort(result.evaluation, function(a, b) return a.weight > b.weight end)
	else
		if slotTbl.slotName == "Pearl of Tsoatha" and not slotTbl.selectedSlotName then
			for index = 1, 3 do
				local ringSlot = self.itemsTab.slots["Ring " .. index]
				if ringSlot and ringSlot.shown() then
					slotTbl.selectedSlotName = ringSlot.slotName
					break
				end
			end
		end
		local slotName = jewelNodeId and "Jewel " .. tostring(jewelNodeId) or slotTbl.selectedSlotName or slotTbl.slotName
		local item = new("Item"):Item(result.item_string)

		local fullNewOutput = calcFunc({ repSlotName = slotName, repItem = item })
		local output = self:ReduceOutput(fullNewOutput)
		local weight = self.tradeQueryGenerator.WeightedRatioOutputs(baseOutput, output, self.statSortSelectionList)
		local statDetails = self:ComputeStatDetails(baseOutput, fullNewOutput)
		result.evaluation = {{ output = output, weight = weight, statDetails = statDetails }}
	end
	return result.evaluation
end

-- Method to update controls after a search is completed
function TradeQueryClass:UpdateDropdownList(row_idx)
	local dropdownLabels = {}
	local dropdown = self.controls["resultDropdown".. row_idx]

	if not dropdown or not self.resultTbl[row_idx] or not self.sortedResultTbl[row_idx] then return end

	for result_index = 1, #self.sortedResultTbl[row_idx] do
		local pb_index = self.sortedResultTbl[row_idx][result_index].index
		local result = self.resultTbl[row_idx][pb_index]
		if result then
			local price = s_format(" %s(%s %s)", colorCodes["CURRENCY"], tostring(result.amount), result.currency)
			local item = new("Item"):Item(result.item_string)
			local eval = result.evaluation
			if self.itemsTab.build then
				eval = self:GetResultEvaluation(row_idx, pb_index)
			end
			local scorePercent = eval and self:GetResultScorePercent(eval[1])
			local scoreDetail = scorePercent and s_format("%s%+.1f%%", scorePercent >= 0 and colorCodes.POSITIVE or colorCodes.NEGATIVE, scorePercent)
			t_insert(dropdownLabels, {
				label = colorCodes[item.rarity] .. item.name .. price,
				detail = scoreDetail,
				strikethrough = scorePercent and scorePercent < 0,
			})
		end
	end
	dropdown.selIndex = 1
	dropdown:SetList(dropdownLabels)
end
function TradeQueryClass:ResetResultRow(rowIdx)
	self.itemIndexTbl[rowIdx] = nil
	self.sortedResultTbl[rowIdx] = nil
	self.resultTbl[rowIdx] = nil
	self.totalPrice[rowIdx] = nil
	self:UpdateDropdownList(rowIdx)
	self.controls.fullPrice.label = "^7Total Price: " .. self:GetTotalPriceString()
end
function TradeQueryClass:UpdateControlsWithItems(row_idx)
	local sortMode = self.itemSortSelectionList[self.pbItemSortSelectionIndex]
	local sortedItems, errMsg = self:SortFetchResults(row_idx, sortMode)
	if errMsg == "MissingConversionRates" then
		self:SetNotice(self.controls.pbNotice, "^4Currency rates unavailable. Falling back to Stat Value sort.")
		sortedItems, errMsg = self:SortFetchResults(row_idx, self.sortModes.StatValue)
	elseif errMsg then
		self:SetNotice(self.controls.pbNotice, "Error: " .. errMsg)
		return
	else
		self:SetNotice(self.controls.pbNotice, "")
	end

	self.sortedResultTbl[row_idx] = sortedItems
	if not sortedItems[1] then
		self:ResetResultRow(row_idx)
		self:SetNotice(self.controls.pbNotice, "^4No compatible items found for this slot.")
		return
	end
	local pb_index = sortedItems[1].index
	self.itemIndexTbl[row_idx] = pb_index
	self.controls["priceButton".. row_idx].tooltipText = "Sorted by " .. self.itemSortSelectionList[self.pbItemSortSelectionIndex]
	self.totalPrice[row_idx] = {
		currency = self.resultTbl[row_idx][pb_index].currency,
		amount = self.resultTbl[row_idx][pb_index].amount,
	}
	self.controls.fullPrice.label = "^7Total Price: " .. self:GetTotalPriceString()
	self:UpdateDropdownList(row_idx)
end

-- Method to set the current result return in the pane based of an index
function TradeQueryClass:SetFetchResultReturn(row_idx, index)
	if self.resultTbl[row_idx] and self.resultTbl[row_idx][index] then
		self.totalPrice[row_idx] = {
			currency = self.resultTbl[row_idx][index].currency,
			amount = self.resultTbl[row_idx][index].amount,
		}
		self.controls.fullPrice.label = "^7Total Price: " .. self:GetTotalPriceString()
	end
end

-- Method to sort the fetched results
function TradeQueryClass:SortFetchResults(row_idx, mode)
	local calcFunc, baseOutput
	local function getResultWeight(result_index)
		if not calcFunc then
			calcFunc, baseOutput = self.itemsTab.build.calcsTab:GetMiscCalculator()
		end
		local sum = 0
		for _, eval in ipairs(self:GetResultEvaluation(row_idx, result_index)) do
			sum = sum + eval.weight
		end
		return sum
	end
	--- @return table<integer, number>?
	local function getPriceTable()
		--- @type table<integer, number>
		local divPrices = {}
		for idx, item in ipairs(self.resultTbl[row_idx]) do
			if item.currency and item.amount then
				local divs = self:ConvertCurrencyToDivs(item.currency, item.amount)
				if not divs then
					return nil
				end
				divPrices[idx] = divs
			else return nil end
		end
		return divPrices
	end
	local newTbl = {}
	if mode == self.sortModes.Weight then
		for index, _ in pairs(self.resultTbl[row_idx]) do
			t_insert(newTbl, { outputAttr = index, index = index })
		end
		return newTbl
	elseif mode == self.sortModes.StatValue  then
		for result_index = 1, #self.resultTbl[row_idx] do
			t_insert(newTbl, { outputAttr = getResultWeight(result_index), index = result_index })
		end
		table.sort(newTbl, function(a,b) return a.outputAttr > b.outputAttr end)
	elseif mode == self.sortModes.StatValuePrice then
		local priceTable = getPriceTable()
		if priceTable == nil then
			return nil, "MissingConversionRates"
		end
		for result_index = 1, #self.resultTbl[row_idx] do
			-- generally, because we are filtering our results to only the top
			-- contenders, we will end up with a small spread of result weights.
			-- this is however not true for prices as *decent* items might start
			-- at a couple of div while perfect items are worth hundreds of
			-- divs. I think the best option here is weight - k * log10(price)
			-- to prioritise good items while only slightly punishing high
			-- prices. another option would be weight / log10(price), but it
			-- still seems to overrate very cheap items that are bad

			-- scaling factor for price
			local k = 0.1
			t_insert(newTbl,
				{ outputAttr = getResultWeight(result_index) - k * math.log(priceTable[result_index], 10), index =
				result_index })
		end
		table.sort(newTbl, function(a,b) return a.outputAttr > b.outputAttr end)
	elseif mode == self.sortModes.Price then
		local priceTable = getPriceTable()
		if priceTable == nil then
			return nil, "MissingConversionRates"
		end
		for result_index, price in pairs(priceTable) do
			t_insert(newTbl, { outputAttr = price, index = result_index })
		end
		table.sort(newTbl, function(a,b) return a.outputAttr < b.outputAttr end)
	else
		return nil, "InvalidSort"
	end
	return newTbl
end

-- ensure we only take in items that parse properly to avoid crash issues and fit in the
-- provided slotName
---@param itemEntries table
---@param slotName string
function TradeQueryClass:FilterToSafeItems(itemEntries, slotName)
	local itemsSafe = {}
	for _, entry in ipairs(itemEntries) do
		local item = new("Item"):Item(entry.item_string)
		if item.base and ((not slotName) or self.itemsTab:IsItemValidForSlot(item, slotName)) then
			t_insert(itemsSafe, entry)
		end
	end
	return itemsSafe
end
-- Local, opt-in AI trade bridge. No network transport or credentials are added.
-- Uses the existing Trader's OAuth session, query generator and rate limiter.
local bridgeStats = {
	"CombinedDPS", "TotalDPS", "TotalEHP", "Life", "LifeUnreserved", "Str", "Dex", "Int",
	"FireResist", "ColdResist", "LightningResist", "ChaosResist", "Armour",
	"MissingFireResist", "MissingColdResist", "MissingLightningResist", "MissingChaosResist",
	"FireResistTotal", "ColdResistTotal", "LightningResistTotal", "ChaosResistTotal",
	"FireResistOverCap", "ColdResistOverCap", "LightningResistOverCap", "ChaosResistOverCap",
	"PhysicalMaximumHitTaken", "ChaosMaximumHitTaken", "CritChance", "HitChance",
	"Omni", "Mana", "ManaUnreserved", "ManaCost", "ManaCostPayablePool", "ManaPerSecondCost",
	"ManaRegenRecovery", "NetManaRegen", "ManaLeechRate", "ManaOnHitRate", "ManaLeechGainRate",
	"EnergyShield", "ESCost", "ESPerSecondCost", "LifeCost", "LifePerSecondCost", "Speed",
}
local bridgeSlots = { ["Weapon 2"] = true, ["Ring 1"] = true, ["Ring 2"] = true,
	Amulet = true, Belt = true, Gloves = true, ["Body Armour"] = true }
local bridgeResistanceIds = {
	fire = "pseudo.pseudo_total_fire_resistance",
	cold = "pseudo.pseudo_total_cold_resistance",
	lightning = "pseudo.pseudo_total_lightning_resistance",
	chaos = "pseudo.pseudo_total_chaos_resistance",
}
local function addResistanceValidation(result)
	-- Native Missing*Resist values already account for dynamic maximum resistance.
	local elementalStatus = 1
	for _, elem in ipairs({ "Fire", "Cold", "Lightning", "Chaos" }) do
		local missing = result["Missing" .. elem .. "Resist"]
		local status = -1
		if missing and missing >= 0 then
			status = missing == 0 and 1 or 0
		end
		result[elem .. "ResistanceCapMet"] = status
		if elem ~= "Chaos" then
			if status == 0 then
				elementalStatus = 0
			elseif status == -1 and elementalStatus ~= 0 then
				elementalStatus = -1
			end
		end
	end
	result.ElementalResistanceCapsMet = elementalStatus
end

local function bridgeSnapshot(output)
	local result = {}
	for _, stat in ipairs(bridgeStats) do
		local value = output[stat]
		if type(value) == "number" and value == value and math.abs(value) < math.huge then
			result[stat] = value
		end
	end
	-- Numeric-only diagnostics preserve compatibility with the private mailbox.
	-- Check PoB's aggregate requirements, not hardcoded character-specific floors.
	-- 1 = passes, 0 = fails, -1 = not established by this calculation.
	local attrStatus = 1
	for _, attr in ipairs({ "Str", "Dex", "Int", "Omni" }) do
		local reqKey = "Req" .. attr
		local req = output[reqKey]
		if req == nil and output[reqKey .. "String"] ~= nil then req = 0 end
		if type(req) == "number" and req == req and math.abs(req) < math.huge then
			result[reqKey] = req
			if req > 0 then
				if type(result[attr]) ~= "number" then
					if attrStatus ~= 0 then attrStatus = -1 end
				elseif result[attr] < req then
					attrStatus = 0
				end
			end
		elseif attr ~= "Omni" and attrStatus ~= 0 then
			attrStatus = -1
		end
	end
	result.AttributeRequirementsMet = attrStatus
	addResistanceValidation(result)
	-- These costs are for the selected main skill, not the sum of every skill.
	-- Do not treat missing calculations as zero-cost or proof of sustain.
	local manaCost = result.ManaCost
	if manaCost == nil and output.ManaHasCost == false then
		manaCost = 0
		result.ManaCost = 0
	end
	local pool = result.ManaCostPayablePool
	local manaStatus = require("Modules.AIResourceMechanics").manaActivation(manaCost,pool,
		output.AIManaActivationException,output.AIManaExceptionSlot)
	result.MainSkillManaAffordable = manaStatus
	-- On-hit/leech recovery is conditional on hitting enemies; expose both
	-- the regen-only and configured combat estimates as advisory margins.
	local regen = result.NetManaRegen or result.ManaRegenRecovery
	local perSecond = result.ManaPerSecondCost
	if regen and perSecond then
		result.MainSkillManaRegenMargin = regen - perSecond
		if result.ManaLeechGainRate then
			result.MainSkillManaCombatMargin = regen + result.ManaLeechGainRate - perSecond
		end
	end
	return result
end

-- Comprehensive character analysis is read-only and uses the native MAIN
-- output displayed by PoB. Preserve the CALCULATOR baseline for comparisons.
-- Keep finite numeric fields in the existing mailbox schema; absent stats are
-- unknown, not zero. Do not toggle configuration, equipment or skill groups.
local bridgeCharacterStats = {
	"FullDPS", "FullDotDPS", "TotalDotDPS", "AverageDamage", "HitSpeed", "Accuracy",
	"AccuracyHitChance", "CritMultiplier", "PreEffectiveCritChance", "DoubleDamageChance",
	"TripleDamageChance", "ActionSpeedMod", "MovementSpeedMod", "EffectiveMovementSpeedMod",
	"LifeReserved", "LifeReservedPercent", "ManaReserved", "ManaReservedPercent",
	"EnergyShieldRecoveryCap", "Evasion", "Ward", "BlockChance", "BlockChanceMax",
	"SpellBlockChance", "SpellBlockChanceMax", "EffectiveBlockChance",
	"EffectiveSpellBlockChance", "EvadeChance", "SpellSuppressionChance",
	"EffectiveSpellSuppressionChance", "SpellSuppressionEffect", "StunAvoidChance",
	"FireMaximumHitTaken", "ColdMaximumHitTaken", "LightningMaximumHitTaken",
	"SecondMinimalMaximumHitTaken", "LifeRegen", "NetLifeRegen", "LifeRegenRecovery",
	"NetEnergyShieldRegen", "EnergyShieldRegenRecovery", "LifeLeechGainRate",
	"LifeLeechRate", "MaxLifeLeechRate", "EnergyShieldLeechGainRate", "LifeOnBlock",
	"EnergyShieldOnBlock", "PowerCharges", "PowerChargesMax", "FrenzyCharges",
	"FrenzyChargesMax", "EnduranceCharges", "EnduranceChargesMax", "Rage",
	"MaximumRage", "RageEffect", "InherentRageLossDelay",
}
local function bridgeCharacterSnapshot(build, baseline)
	baseline.AICharacterSnapshotVersion = 1
	baseline.AICharacterMainAvailable = 0
	local tab = build.calcsTab
	local env = tab.mainEnv
	local output = env and env.player and env.player.output
	if type(output) ~= "table" or output ~= tab.mainOutput then return end
	local snapshot = bridgeSnapshot(output)
	for _, key in ipairs(bridgeCharacterStats) do
		local value = output[key]
		if type(value) == "number" and value == value and math.abs(value) < math.huge then
			snapshot[key] = value
		end
	end
	local count = 0
	for key, value in pairs(snapshot) do
		baseline["AICharacterMain" .. key] = value
		count = count + 1
	end
	baseline.AICharacterMainStatCount = count
	baseline.AICharacterMainAvailable = 1
	-- The native environment contains applied flask objects, including any
	-- automatic conditional effects. This is not a measured in-game uptime.
	if type(env.flasks) == "table" then
		local active = 0
		for _, applied in pairs(env.flasks) do
			if applied then active = active + 1 end
		end
		baseline.AICharacterMainActiveFlaskCount = active
	end
	-- Compare, never assume the displayed and candidate calculation modes
	-- are identical. Differences are surfaced, not treated as failed stats.
	local compared, matched = 0, 0
	for _, key in ipairs({ "CombinedDPS", "TotalDPS", "TotalEHP", "Life",
		"Armour", "ManaUnreserved", "CritChance", "Speed", "Str", "Dex", "Int" }) do
		local a, b = baseline[key], snapshot[key]
		if type(a) == "number" and type(b) == "number" then
			compared = compared + 1
			if math.abs(a - b) <= 1e-6 * math.max(1, math.abs(a), math.abs(b)) then
				matched = matched + 1
			end
		end
	end
	baseline.AICharacterMainComparedFields = compared
	baseline.AICharacterMainMatchingFields = matched
end

-- Socket fit is a separate physical constraint; the native calculator can
-- evaluate hypothetical gems even when the item cannot hold them.
-- Tri-state: 1 fits, 0 does not fit, -1 incomplete information.
local bridgeGemColours = { "R", "G", "B" }
local function bridgeSocketFit(groups, item, explicitSockets)
	local stats = { AISocketGroupsChecked = #groups, AISocketGemsRequired = 0,
		AISocketCapacityMet = -1, AISocketLinksMet = -1, AISocketColoursMet = -1,
		AISocketRequirementsMet = -1 }
	for _, group in ipairs(groups) do
		stats.AISocketGemsRequired = stats.AISocketGemsRequired + #group
	end
	if #groups == 0 then
		stats.AISocketCapacityMet, stats.AISocketLinksMet, stats.AISocketColoursMet = 1, 1, 1
		stats.AISocketRequirementsMet = 1
		return stats
	end
	if not item or type(item.sockets) ~= "table" or explicitSockets == false
		or #item.sockets > 12 or #groups > 12 then return stats end
	local clusters, byId, available, unknown = {}, {}, 0, false
	for _, socket in ipairs(item.sockets) do
		local colour = socket.color
		if colour == "R" or colour == "G" or colour == "B" or colour == "W" then
			if type(socket.group) ~= "number" then return stats end
			local cluster = byId[socket.group]
			if not cluster then
				cluster = {}
				byId[socket.group] = cluster
				t_insert(clusters, cluster)
			end
			t_insert(cluster, colour)
			available = available + 1
		elseif colour ~= "A" then unknown = true end
	end
	if unknown then return stats end
	stats.AISocketGemsAvailable = available
	stats.AISocketCapacityMet = available >= stats.AISocketGemsRequired and 1 or 0
	if stats.AISocketCapacityMet == 0 then
		stats.AISocketLinksMet, stats.AISocketColoursMet, stats.AISocketRequirementsMet = 0, 0, 0
		return stats
	end
	-- Assign each configured group to a distinct physical linked cluster.
	-- White and colour-independent sockets fit any ordinary gem. The bounded
	-- matching does not mutate the item's sockets or the configured gem order.
	local function fits(group, cluster, checkColours)
		if #group > #cluster then return false end
		if not checkColours or item.sockets.colourAlwaysMatches then return true end
		local have, need = { R = 0, G = 0, B = 0, W = 0 }, { R = 0, G = 0, B = 0 }
		for _, colour in ipairs(cluster) do have[colour] = have[colour] + 1 end
		for _, colour in ipairs(group) do
			if need[colour] == nil then return false end
			need[colour] = need[colour] + 1
		end
		local deficit = 0
		for colour, count in pairs(need) do deficit = deficit + math.max(0, count - have[colour]) end
		return deficit <= have.W
	end
	local function matching(checkColours)
		local assigned = {}
		local function visit(index, seen)
			for i, cluster in ipairs(clusters) do
				if not seen[i] and fits(groups[index], cluster, checkColours) then
					seen[i] = true
					if not assigned[i] or visit(assigned[i], seen) then
						assigned[i] = index
						return true
					end
				end
			end
			return false
		end
		for i = 1, #groups do if not visit(i, {}) then return false end end
		return true
	end
	stats.AISocketLinksMet = matching(false) and 1 or 0
	local knownColours = true
	for _, group in ipairs(groups) do
		for _, colour in ipairs(group) do if colour == "?" then knownColours = false end end
	end
	if knownColours or item.sockets.colourAlwaysMatches then
		stats.AISocketColoursMet = matching(true) and 1 or 0
	end
	if stats.AISocketLinksMet == 0 or stats.AISocketColoursMet == 0 then
		stats.AISocketRequirementsMet = 0
	elseif stats.AISocketLinksMet == 1 and stats.AISocketColoursMet == 1 then
		stats.AISocketRequirementsMet = 1
	end
	return stats
end

local function bridgeSocketGroups(build, skillGroups)
	local bySlot, unassigned = {}, 0
	local env = build.calcsTab.mainEnv
	local mainGroup = env and env.mainSocketGroup
	for i, group in ipairs(skillGroups or build.skillsTab.socketGroupList) do
		if not group.source and (i == mainGroup or (group.enabled and group.slotEnabled ~= false)) then
			local colours = {}
			for _, gem in ipairs(group.gemList) do
				if gem.gemData then
					local effect = gem.gemData.grantedEffect
					t_insert(colours, effect and bridgeGemColours[effect.color] or "?")
				elseif gem.enabled and gem.nameSpec and gem.nameSpec:match("%S") then
					t_insert(colours, "?")
				end
			end
			if #colours > 0 then
				if group.slot then
					local slotName = group.slot:gsub(" Swap", "")
					bySlot[slotName] = bySlot[slotName] or {}
					t_insert(bySlot[slotName], colours)
				else unassigned = unassigned + 1 end
			end
		end
	end
	return bySlot, unassigned
end

local function bridgeSocketSnapshot(build, stats)
	local bySlot, unassigned = bridgeSocketGroups(build)
	local env = build.calcsTab.mainEnv
	local items = env and env.player and env.player.itemList or {}
	stats.AISocketValidationVersion = 1
	stats.AISocketUnassignedGroups = unassigned
	stats.AISocketSlotsChecked, stats.AISocketSlotsFailed, stats.AISocketSlotsUnknown = 0, 0, 0
	stats.AISocketRequirementsMet = unassigned > 0 and -1 or 1
	for slot, groups in pairs(bySlot) do
		local fit = bridgeSocketFit(groups, items[slot])
		stats.AISocketSlotsChecked = stats.AISocketSlotsChecked + 1
		if fit.AISocketRequirementsMet == 0 then
			stats.AISocketSlotsFailed = stats.AISocketSlotsFailed + 1
			stats.AISocketRequirementsMet = 0
		elseif fit.AISocketRequirementsMet == -1 then
			stats.AISocketSlotsUnknown = stats.AISocketSlotsUnknown + 1
			if stats.AISocketRequirementsMet ~= 0 then stats.AISocketRequirementsMet = -1 end
		end
		-- Only emit known slot names, not user-entered labels.
		local prefix = ({ ["Weapon 1"] = "Weapon1", ["Weapon 2"] = "Weapon2",
			["Body Armour"] = "BodyArmour", Helmet = "Helmet", Gloves = "Gloves",
			Boots = "Boots", ["Ring 1"] = "Ring1", ["Ring 2"] = "Ring2",
			Amulet = "Amulet", Belt = "Belt" })[slot]
		if prefix then
			for key, value in pairs(fit) do stats["AISocket" .. prefix .. key:sub(9)] = value end
		end
	end
	-- Native effectList records supports actually applied to active skills.
	-- Unused physical supports are advisory (not necessarily a broken build).
	local applied, groupsSeen = {}, {}
	for _, skill in ipairs(env and env.player and env.player.activeSkillList or {}) do
		if skill.socketGroup then groupsSeen[skill.socketGroup] = true end
		for _, effect in ipairs(skill.effectList or {}) do
			if effect.grantedEffect and effect.grantedEffect.support and effect.srcInstance then
				applied[effect.srcInstance] = true
			end
		end
	end
	stats.AISocketSupportsChecked, stats.AISocketSupportsApplied, stats.AISocketSupportsUnused = 0, 0, 0
	for group in pairs(groupsSeen) do
		if not group.source then
			for _, gem in ipairs(group.gemList) do
				if gem.enabled and gem.gemData and gem.gemData.grantedEffect.support then
					stats.AISocketSupportsChecked = stats.AISocketSupportsChecked + 1
					if applied[gem] then stats.AISocketSupportsApplied = stats.AISocketSupportsApplied + 1
					else stats.AISocketSupportsUnused = stats.AISocketSupportsUnused + 1 end
				end
			end
		end
	end
end

-- Candidate socket evidence uses the detached gem list and effective native items.
-- The existing matcher allows rearrangement inside a linked cluster.
local function bridgeGemSocketEvidence(build, native)
	local bySlot, unassigned = bridgeSocketGroups(build, native.skillGroups)
	local result = {slotsChecked = 0, slotsFailed = 0, slotsUnknown = 0,
		requirementsMet = unassigned > 0 and -1 or 1, unassigned = unassigned}
	for slot, groups in pairs(bySlot) do
		local fit = bridgeSocketFit(groups, native.effectiveItems[slot])
		result.slotsChecked = result.slotsChecked + 1
		if fit.AISocketRequirementsMet == 0 then
			result.slotsFailed = result.slotsFailed + 1
			result.requirementsMet = 0
		elseif fit.AISocketRequirementsMet == -1 then
			result.slotsUnknown = result.slotsUnknown + 1
			if result.requirementsMet ~= 0 then result.requirementsMet = -1 end
		end
	end
	return result
end

-- Compatibility evidence for a completed detached calculation. Compare
-- physical gem instances, not effect names: superseded supports are unused.
-- 1 = established, 0 = incompatible, -1 = not established.
-- Reference-only slot diagnostics; use the same native socket matcher as ranking.
local function bridgeReferenceSocketDiagnostics(build,native,resources)
	local diagnostics=require("Modules.AIReferenceDiagnostics")
	local bySlot,unassigned=bridgeSocketGroups(build,native.skillGroups)
	local known={}
	resources.AIReferenceSocketUnassigned=unassigned
	resources.AIReferenceSocketOtherSlots=0
	for _,slot in ipairs(diagnostics.slots) do
		known[slot[2]]=true
		if bySlot[slot[2]] then
			local row=diagnostics.socket(bySlot[slot[2]],native.effectiveItems[slot[2]],bridgeSocketFit)
			for key,value in pairs(row) do resources["AIRefSocket"..slot[1]..key]=value end
		end
	end
	for slot in pairs(bySlot) do
		if not known[slot] then resources.AIReferenceSocketOtherSlots=resources.AIReferenceSocketOtherSlots+1 end
	end
	-- Native matcher regression, including verified one-recolour suggestions.
	local n=0
	local function check(ok) assert(ok,"reference socket diagnostic fixture failed");n=n+1 end
	local item={sockets={{color="R",group=1},{color="R",group=1},{color="B",group=1},{color="G",group=1},{color="R",group=1},{color="W",group=1}}}
	local groups={{"R","R","B","G","G","G"}}
	local row=diagnostics.socket(groups,item,bridgeSocketFit)
	check(row.Status==0 and row.Capacity==1 and row.Links==1 and row.Colours==0)
	check(row.NeedG==3 and row.HaveG==1 and row.HaveW==1 and row.HaveR==3)
	check(row.From==1 and row.To==2 and item.sockets[1].color=="R")
	row=diagnostics.socket({{"R","B"}},{sockets={{color="R",group=1},{color="B",group=2}}},bridgeSocketFit)
	check(row.Links==0 and row.From==0 and row.To==0)
	row=diagnostics.socket({{"R","B"}},{sockets={{color="W",group=1},{color="B",group=1}}},bridgeSocketFit)
	check(row.Status==1 and row.From==0)
	row=diagnostics.socket({{"R"}},nil,bridgeSocketFit)
	check(row.Status==-1 and row.From==0)
	resources.AIReferenceSocketFixturePassed=n
end

local function bridgeGemCompatibility(build, output, native, reference)
	local result = {requirementsMet = -1, attributesMet = -1, socketsMet = -1,
		supportsMet = -1, activeSkillsMet = -1, triggersMet = -1,
		unused = {}, changedSupports = 0, appliedChangedSupports = 0, lostSupports = 0,
		disabledSkills = 0, changedTriggerGroups = 0}
	if not output or not native or not reference or not native.skillGroups or not reference.skillGroups
		or not native.activeSkills or not reference.activeSkills then return result end
	local snapshot = bridgeSnapshot(output)
	result.attributesMet = snapshot.AttributeRequirementsMet
	result.sockets = bridgeGemSocketEvidence(build, native)
	result.socketsMet = result.sockets.requirementsMet
	local function inventory(view)
		local positions, applied, skills, seenGroups = {}, {}, {}, {}
		for i, group in ipairs(view.skillGroups) do
			for j, gem in ipairs(group.gemList) do positions[gem] = i .. ":" .. j end
		end
		for _, skill in ipairs(view.activeSkills) do
			local active = skill.activeEffect
			local position = active and positions[active.srcInstance]
			if skill.socketGroup then seenGroups[skill.socketGroup] = true end
			if position then
				skills[position] = skills[position] or {}
				skills[position][#skills[position]+1] = skill
			end
			if not skill.skillFlags.disable then
				for _, effect in ipairs(skill.effectList or {}) do
					if effect.grantedEffect.support and positions[effect.srcInstance] then
						applied[positions[effect.srcInstance]] = true
					end
				end
			end
		end
		return positions, applied, skills, seenGroups
	end
	local positions, applied, skills, seenGroups = inventory(native)
	local _, priorApplied, priorSkills = inventory(reference)
	local changed = {}
	for _, gem in ipairs(native.changedGems or {}) do
		local position = positions[gem]
		if not position then return result end
		changed[position] = true
	end
	local function isTriggerGem(gem)
		local data = gem.gemData
		local effect = data and data.grantedEffect or gem.grantedEffect
		return gem.triggered or (data and data.tags and data.tags.trigger) or (effect and effect.isTrigger)
	end
	local function signature(skill)
		local trigger = skill.triggeredBy
		-- Structural native linkage, not a claim about actual trigger rate.
		return table.concat({tostring(skill.activeEffect.grantedEffect.id),
			trigger and tostring(trigger.grantedEffect.id) or "",
			skill.skillFlags.disable and "disabled" or "enabled"}, "|")
	end
	result.supportsMet, result.activeSkillsMet, result.triggersMet = 1, 1, 1
	for i, group in ipairs(native.skillGroups) do
		local priorGroup = reference.skillGroups[i]
		local touched, triggerGroup = false, false
		if not priorGroup or #priorGroup.gemList ~= #group.gemList then return result end
		for j, gem in ipairs(group.gemList) do
			local position = i .. ":" .. j
			local old = priorGroup.gemList[j]
			local effect = gem.gemData and gem.gemData.grantedEffect
			if gem.enabled and effect and effect.support and not group.source and seenGroups[group] then
				if not applied[position] then
					result.unused[#result.unused+1] = {groupIndex=i, gemIndex=j, gemId=gem.gemId,
						name=gem.gemData.name}
				end
			end
			if changed[position] then
				if gem.gemId ~= old.gemId or gem.level ~= old.level or gem.quality ~= old.quality then touched = true end
				if effect and effect.support then
					result.changedSupports = result.changedSupports + 1
					if applied[position] then result.appliedChangedSupports = result.appliedChangedSupports + 1
					else result.supportsMet = 0 end
				else
					local found = false
					for _, skill in ipairs(skills[position] or {}) do
						if not skill.skillFlags.disable and skill.activeEffect.grantedEffect == effect then found = true end
					end
					if not found then result.activeSkillsMet = 0 end
				end
			elseif priorApplied[position] and not applied[position] then
				result.lostSupports = result.lostSupports + 1
				result.supportsMet = 0
			end
			if isTriggerGem(gem) or isTriggerGem(old) then triggerGroup = true end
			local oldSkills, newSkills = priorSkills[position] or {}, skills[position] or {}
			local oldEnabled, newEnabled = 0, 0
			for _, skill in ipairs(oldSkills) do if not skill.skillFlags.disable then oldEnabled = oldEnabled + 1 end end
			for _, skill in ipairs(newSkills) do if not skill.skillFlags.disable then newEnabled = newEnabled + 1 end end
			if newEnabled < oldEnabled then
				result.disabledSkills = result.disabledSkills + oldEnabled - newEnabled
				result.activeSkillsMet = 0
			end
			local oldLinks, newLinks = {}, {}
			for _, skill in ipairs(oldSkills) do
				if skill.triggeredBy then oldLinks[#oldLinks+1] = signature(skill); triggerGroup = true end
			end
			for _, skill in ipairs(newSkills) do
				if skill.triggeredBy then newLinks[#newLinks+1] = signature(skill); triggerGroup = true end
			end
			table.sort(oldLinks); table.sort(newLinks)
			if table.concat(oldLinks, ";") ~= table.concat(newLinks, ";") then result.triggersMet = 0 end
		end
		-- Changes inside a trigger group require separate per-skill trigger
		-- rate/level/source evidence. Do not infer that an applied trigger works.
		if touched and triggerGroup then
			result.changedTriggerGroups = result.changedTriggerGroups + 1
			if result.triggersMet == 1 then result.triggersMet = -1 end
		end
	end
	result.requirementsMet = 1
	for _, status in ipairs({result.attributesMet,result.socketsMet,result.supportsMet,result.activeSkillsMet,result.triggersMet}) do
		if status == 0 then result.requirementsMet = 0
		elseif status ~= 1 and result.requirementsMet ~= 0 then result.requirementsMet = -1 end
	end
	return result
end

local function bridgeSocketCandidate(build, slot, item, raw, stats)
	local bySlot, unassigned = bridgeSocketGroups(build)
	local fit = bridgeSocketFit(bySlot[slot] or {}, item, type(raw) == "string"
		and (raw:match("^Sockets:") or raw:match("\nSockets:")) ~= nil)
	-- Unassigned groups prevent a confident claim about a socketable replacement.
	if unassigned > 0 and item.base and item.base.socketLimit and fit.AISocketRequirementsMet == 1 then
		fit.AISocketRequirementsMet = -1
	end
	for key, value in pairs(fit) do stats[key] = value end
end

local function bridgeSocketFixture(stats)
	local function item(colours, ids, any)
		local sockets = { colourAlwaysMatches = any }
		for i, colour in ipairs(colours) do sockets[i] = { color = colour, group = ids[i] } end
		return { sockets = sockets }
	end
	local cases = {
		{ { {"R","B","G"} }, item({"R","B","G"},{0,0,0}), true, 1 },
		{ { {"R","B","G"} }, item({"R","B"},{0,0}), true, 0 },
		{ { {"R","B","G"} }, item({"R","B","G"},{0,0,1}), true, 0 },
		{ { {"R","B"} }, item({"R","G"},{0,0}), true, 0 },
		{ { {"R","B"} }, item({"R","W"},{0,0}), true, 1 },
		{ { {"R","B"} }, item({"R","G"},{0,0},true), true, 1 },
		{ { {"R","B"} }, item({"R","A"},{0,1}), true, 0 },
		{ { {"R"}, {"R","B"} }, item({"R","B","R"},{0,0,1}), true, 1 },
		{ { {"R","B"} }, item({"R","B"},{0,0}), false, -1 },
		{ { {"?"} }, item({"R"},{0}), true, -1 },
	}
	local passed = 0
	for _, case in ipairs(cases) do
		if bridgeSocketFit(case[1], case[2], case[3]).AISocketRequirementsMet == case[4] then passed = passed + 1 end
	end
	stats.AISocketFixtureCases = #cases
	stats.AISocketFixturePassed = passed
	stats.AISocketFixtureTest = passed == #cases and 1 or 0
end

-- Native recovery rates are scenario-specific. Never treat leech, recharge,
-- recoup or event gains as guaranteed passive recovery or sum unlike pools.
local bridgeRecoveryFields = {
	"TotalBuildDegen", "TotalDegen", "LifeRegenRecovery", "NetLifeRegen",
	"EnergyShieldRegenRecovery", "NetEnergyShieldRegen",
	"ComprehensiveNetLifeRegen", "ComprehensiveNetEnergyShieldRegen",
	"LifeLeechRate", "LifeOnHitRate", "LifeLeechGainRate", "MaxLifeLeechRate",
	"EnergyShieldLeechRate", "EnergyShieldOnHitRate", "EnergyShieldLeechGainRate",
	"MaxEnergyShieldLeechRate", "LifeOnKill", "EnergyShieldOnKill",
	"LifeOnBlock", "EnergyShieldOnBlock", "EnergyShieldOnSpellBlock",
	"LifeOnSuppress", "EnergyShieldOnSuppress", "LifeRecoupRecoveryAvg",
	"EnergyShieldRecoupRecoveryAvg", "LifeLossLostAvg",
	"EnergyShieldRecharge", "EnergyShieldRechargeDelay", "LifeRecharge",
	"LifeRecoveryRateMod", "EnergyShieldRecoveryRateMod",
}
local function bridgeRecoveryNumber(value)
	return type(value) == "number" and value == value and math.abs(value) < math.huge and value or nil
end
local function bridgeRecoverySnapshot(output, stats)
	stats.AIRecoveryVersion = 1
	for _, key in ipairs(bridgeRecoveryFields) do
		local value = bridgeRecoveryNumber(output[key])
		if value ~= nil then stats["AIRecovery" .. key] = value end
	end
	for _, pool in ipairs({ "Life", "EnergyShield" }) do
		local prefix = "AIRecovery" .. pool
		local net = bridgeRecoveryNumber(output["Net" .. pool .. "Regen"])
		-- CalcDefence explicitly clears TotalBuildDegen if no build degen
		-- exists. In that case Net*Regen is omitted and gross equals net.
		if net == nil and output.TotalBuildDegen == nil then
			net = bridgeRecoveryNumber(output[pool .. "RegenRecovery"])
		end
		local gain = bridgeRecoveryNumber(output[pool .. "LeechGainRate"])
		local costKey = pool == "Life" and "LifePerSecondCost" or "ESPerSecondCost"
		local cost = bridgeRecoveryNumber(output[costKey])
		stats[prefix .. "PassiveKnown"] = net ~= nil and 1 or 0
		stats[prefix .. "CombatKnown"] = net ~= nil and gain ~= nil and 1 or 0
		if net ~= nil then
			stats[prefix .. "PassiveRate"] = net
			if cost ~= nil and cost >= 0 then stats[prefix .. "MainCostPassiveMargin"] = net - cost end
			if gain ~= nil then
				-- LeechGainRate already includes gain on hit.
				stats[prefix .. "CombatRate"] = net + gain
				if cost ~= nil and cost >= 0 then stats[prefix .. "MainCostCombatMargin"] = net + gain - cost end
			end
		end
	end
	-- Worst-case all-native-rates expenditure is not an actual rotation.
	-- Only use the existing complete same-equipment resource probe.
	if stats.AIResourceLifeComplete == 1 then
		local cost = bridgeRecoveryNumber(stats.AILifeSumNativeRates)
		if cost ~= nil and cost >= 0 then
			if stats.AIRecoveryLifePassiveRate ~= nil then
				stats.AIRecoveryLifeAllRatesPassiveMargin = stats.AIRecoveryLifePassiveRate - cost
			end
			if stats.AIRecoveryLifeCombatRate ~= nil then
				stats.AIRecoveryLifeAllRatesCombatMargin = stats.AIRecoveryLifeCombatRate - cost
			end
		end
	end
end
local function bridgeRecoveryFixture(stats)
	local cases = {
		{ { LifeRegenRecovery = 100, LifeLeechGainRate = 200, LifeOnHitRate = 50,
			LifePerSecondCost = 20 }, {}, "AIRecoveryLifeMainCostCombatMargin", 280 },
		{ { LifeRegenRecovery = 100, NetLifeRegen = -30, TotalBuildDegen = 130,
			LifeLeechGainRate = 0, LifePerSecondCost = 10 }, {}, "AIRecoveryLifeMainCostPassiveMargin", -40 },
		{ { LifeRegenRecovery = 100, TotalBuildDegen = 50, LifeLeechGainRate = 200 },
			{}, "AIRecoveryLifePassiveKnown", 0 },
		{ { LifeRegenRecovery = 100, LifeLeechGainPerHit = 20 },
			{}, "AIRecoveryLifeCombatKnown", 0 },
		{ { EnergyShieldRegenRecovery = 10, EnergyShieldLeechGainRate = 20,
			EnergyShieldRecharge = 100, ESPerSecondCost = 5 }, {}, "AIRecoveryEnergyShieldMainCostCombatMargin", 25 },
		{ { LifeRegenRecovery = 100, LifeLeechGainRate = 200, LifeOnBlock = 50,
			LifeOnKill = 40, LifeRecoupRecoveryAvg = 30 }, {}, "AIRecoveryLifeCombatRate", 300 },
		{ { NetLifeRegen = 50, LifeLeechGainRate = 100 },
			{ AIResourceLifeComplete = 1, AILifeSumNativeRates = 80 }, "AIRecoveryLifeAllRatesPassiveMargin", -30 },
		{ { NetLifeRegen = 50, LifeLeechGainRate = 100 },
			{ AIResourceLifeComplete = 1, AILifeSumNativeRates = 80 }, "AIRecoveryLifeAllRatesCombatMargin", 70 },
		{ { NetLifeRegen = 50, LifeLeechGainRate = 100 },
			{ AIResourceLifeComplete = 0, AILifeSumNativeRates = 80 }, "AIRecoveryLifeAllRatesCombatMargin", nil },
		{ { LifeRegenRecovery = math.huge, LifeLeechGainRate = 0 },
			{}, "AIRecoveryLifePassiveKnown", 0 },
	}
	local passed = 0
	for _, case in ipairs(cases) do
		bridgeRecoverySnapshot(case[1], case[2])
		if case[2][case[3]] == case[4] then passed = passed + 1 end
	end
	stats.AIRecoveryFixtureCases = #cases
	stats.AIRecoveryFixturePassed = passed
	stats.AIRecoveryFixtureTest = passed == #cases and 1 or 0
end

-- Resource checks are advisory: sum of native rates is not a gameplay rotation.
local function bridgeResourceProbe(build, override, mainOutput, stats)
	local calcs = build.calcsTab.calcs
	local ok, values = pcall(function()
		return calcs.getAIResourceProbe(build, override, mainOutput)
	end)
	stats.AIResourceManaComplete, stats.AIResourceLifeComplete = 0, 0
	if ok and type(values) == "table" then
		for key, value in pairs(values) do
			if type(value) == "number" and value == value and math.abs(value) < math.huge then
				stats[key] = value
			end
		end
	end
end

local function bridgeResourceRank(stats)
	if stats.AIResourceManaComplete ~= 1 or stats.AIManaFullPoolBurstMargin == nil
		or stats.AIManaAllRatesCombatMargin == nil then return 1 end
	if stats.AIManaFullPoolBurstMargin < 0 or stats.AIManaAllRatesCombatMargin < 0 then return 0 end
	return 2
end

-- Shared production and offline validation path. Hard requirements take
-- precedence over advisory combined resource scenarios.
-- Passive candidates use the same native requirements and resource probes
-- as equipment candidates, but must preserve the current items and skills.
local function bridgePassiveCompatibility(stats)
	local unknown = false
	for _, key in ipairs({ "AttributeRequirementsMet", "ElementalResistanceCapsMet",
		"MainSkillManaAffordable", "AISocketRequirementsMet", "AIPassiveItemsMet",
		"AIPassiveSkillsMet", "AIPassiveMainSkillMet", "AIPassiveMainLifeAffordable" }) do
		if stats[key] == 0 then return 0 end
		if stats[key] ~= 1 then unknown = true end
	end
	return unknown and -1 or 1
end

local function bridgePassiveResourceStatus(stats)
	-- Combined native expenditure is a stress scenario, not an actual rotation.
	local unknown = false
	for _, key in ipairs({ "AIManaFullPoolBurstMargin", "AIManaAllRatesCombatMargin",
		"AIRecoveryLifeAllRatesCombatMargin" }) do
		local value = bridgeRecoveryNumber(stats[key])
		if value == nil then unknown = true
		elseif value < 0 then return 0 end
	end
	if stats.AIResourceManaComplete ~= 1 or stats.AIResourceLifeComplete ~= 1 then unknown = true end
	return unknown and -1 or 1
end

-- Gem resource assessment reuses the native all-skill stress probe, with
-- explicit per-skill affordability and reservation evidence. Negative
-- margins fail the conservative stress scenario, not a measured rotation.
local function bridgeGemResourceStatus(stats)
	local unknown = false
	for _, key in ipairs({"AIGemResourceActivationMet","AIGemResourceReservationMet"}) do
		if stats[key] == 0 then return 0 end
		if stats[key] ~= 1 then unknown = true end
	end
	local stress = bridgePassiveResourceStatus(stats)
	if stress == 0 then return 0 elseif stress ~= 1 then unknown = true end
	local lifeBurst = bridgeRecoveryNumber(stats.AIGemResourceLifeBurstMargin)
	if lifeBurst == nil then unknown = true
	elseif lifeBurst <= 0 then return 0 end
	if stats.AIResourceSkillCount == nil or stats.AIResourceSkillCount <= 0
		or stats.AIResourceCalculatedCount ~= stats.AIResourceSkillCount then unknown = true end
	return unknown and -1 or 1
end

local function bridgeGemResourceSnapshot(build, output, native, override, mechanicEvidence)
	local stats = bridgeSnapshot(output)
	-- Never probe the saved group list when evaluating a gem candidate.
	if not native or not override or override.aiSkillGroups ~= native.skillGroups then
		stats.AIGemResourceStatus = -1
		return stats
	end
	local calcs = build.calcsTab.calcs
	local ok, values = pcall(calcs.getAIResourceProbe, build, override, output, true, mechanicEvidence)
	stats.AIResourceManaComplete, stats.AIResourceLifeComplete = 0, 0
	if ok and type(values) == "table" then
		for key,value in pairs(values) do
			if bridgeRecoveryNumber(value) ~= nil then stats[key] = value end
		end
	end
	bridgeRecoverySnapshot(output, stats)
	local mana, life = bridgeRecoveryNumber(output.Mana), bridgeRecoveryNumber(output.Life)
	local freeMana, freeLife = bridgeRecoveryNumber(output.ManaUnreserved), bridgeRecoveryNumber(output.LifeUnreserved)
	local reservedMana, reservedLife = bridgeRecoveryNumber(output.ManaReserved), bridgeRecoveryNumber(output.LifeReserved)
	stats.AIGemResourceManaReserved, stats.AIGemResourceLifeReserved = reservedMana, reservedLife
	stats.AIGemResourceReservationMet = -1
	if mana and life and freeMana and freeLife and reservedMana and reservedLife then
		if freeMana < 0 or freeLife <= 0 or reservedMana > mana or reservedLife >= life then
			stats.AIGemResourceReservationMet = 0
		elseif mana >= 0 and life > 0 and reservedMana >= 0 and reservedLife >= 0
			and math.abs(mana - freeMana - reservedMana) <= 1e-6 * math.max(1,mana)
			and math.abs(life - freeLife - reservedLife) <= 1e-6 * math.max(1,life) then
			stats.AIGemResourceReservationMet = 1
		end
	end
	if stats.AIResourceLifeComplete == 1 and freeLife and bridgeRecoveryNumber(stats.AILifeOneUseEach) then
		stats.AIGemResourceLifeBurstMargin = freeLife - stats.AILifeOneUseEach
	end
	stats.AIGemResourceStatus = bridgeGemResourceStatus(stats)
	return stats
end

local function bridgePassiveSnapshot(build, output, native, override)
	local stats = bridgeSnapshot(output)
	local previous = build.calcsTab.mainEnv and build.calcsTab.mainEnv.player
	stats.AIPassiveItemsMet, stats.AIPassiveSkillsMet, stats.AIPassiveMainSkillMet = -1, -1, -1
	if previous and native and type(previous.itemList) == "table" and type(native.effectiveItems) == "table" then
		local changed, count = 0, 0
		for slot, item in pairs(previous.itemList) do
			count = count + 1
			if native.effectiveItems[slot] ~= item then changed = changed + 1 end
		end
		for slot in pairs(native.effectiveItems) do
			if not previous.itemList[slot] then changed = changed + 1 end
		end
		stats.AIPassiveItemsChecked, stats.AIPassiveItemsChanged = count, changed
		stats.AIPassiveItemsMet = changed == 0 and 1 or 0
		local groups, unassigned = bridgeSocketGroups(build)
		stats.AISocketRequirementsMet = unassigned > 0 and -1 or 1
		stats.AISocketSlotsChecked = 0
		for slot, slotGroups in pairs(groups) do
			local fit = bridgeSocketFit(slotGroups, native.effectiveItems[slot], true)
			stats.AISocketSlotsChecked = stats.AISocketSlotsChecked + 1
			if fit.AISocketRequirementsMet == 0 then stats.AISocketRequirementsMet = 0
			elseif fit.AISocketRequirementsMet ~= 1 and stats.AISocketRequirementsMet ~= 0 then
				stats.AISocketRequirementsMet = -1
			end
		end
	end
	-- Detached group objects deliberately have different identities. Match
	-- each clone to its original configured position, never by skill name.
	local groupOrigins={}
	if native and native.skillGroups then
		local original=build.skillsTab.socketGroupList
		for i,group in ipairs(native.skillGroups) do
			local source=original[i]
			if source and #group.gemList==#source.gemList then
				groupOrigins[group]=source
			end
		end
	end
	local function sameGroup(old,new)
		if not native or not native.skillGroups then return old==new end
		if old==nil or new==nil then return old==nil and new==nil end
		return groupOrigins[new]==old
	end
	local function skillId(skill)
		return skill and skill.activeEffect and skill.activeEffect.grantedEffect
			and skill.activeEffect.grantedEffect.id
	end
	local function enabled(skill)
		return skill and skill.skillFlags and not skill.skillFlags.disable
	end
	if previous and native and skillId(previous.mainSkill) and skillId(native.mainSkill) then
		stats.AIPassiveMainSkillMet = (sameGroup(previous.mainSkill.socketGroup,native.mainSkill.socketGroup)
			and skillId(previous.mainSkill) == skillId(native.mainSkill) and enabled(native.mainSkill)) and 1 or 0
	end
	if previous and native and type(previous.activeSkillList) == "table" and type(native.activeSkills) == "table" then
		-- Match each enabled baseline skill exactly once by configured group
		-- and effect ID; do not mistake an already disabled skill for a loss.
		local matched, missing, unknown, count = {}, 0, 0, 0
		for _, old in ipairs(previous.activeSkillList) do
			if enabled(old) then
				count = count + 1
				if not skillId(old) then unknown = unknown + 1
				else
					local found
					for i, candidate in ipairs(native.activeSkills) do
						if not matched[i] and enabled(candidate) and sameGroup(old.socketGroup,candidate.socketGroup)
							and skillId(old) == skillId(candidate) then found = i; break end
					end
					if found then matched[found] = true else missing = missing + 1 end
				end
			elseif not old.skillFlags then unknown = unknown + 1 end
		end
		stats.AIPassiveSkillsChecked, stats.AIPassiveSkillsMissing = count, missing
		stats.AIPassiveSkillsMet = missing > 0 and 0 or (unknown > 0 or count == 0) and -1 or 1
	end
	local lifeCost = bridgeRecoveryNumber(output.LifeCost)
	local lifePool = bridgeRecoveryNumber(output.LifeUnreserved)
	stats.AIPassiveMainLifeAffordable = -1
	if lifeCost == 0 then stats.AIPassiveMainLifeAffordable = 1
	elseif lifeCost and lifeCost > 0 and lifePool then stats.AIPassiveMainLifeAffordable = lifePool > lifeCost and 1 or 0 end
	-- Reference evidence formerly used the live groups during resource probes.
	-- That can update displayGemList and other derived skill fields in
	-- CALCULATOR mode. Candidates already carry their own detached override.
	if not override or not override.aiSkillGroups then
		override=build.calcsTab.calcs.getAIPassiveReferenceOverride(build)
	end
	bridgeResourceProbe(build, override, output, stats)
	bridgeRecoverySnapshot(output, stats)
	stats.AIPassiveCompatibility = bridgePassiveCompatibility(stats)
	stats.AIPassiveResourceStatus = bridgePassiveResourceStatus(stats)
	return stats
end

-- Local-only snapshots: values and object identities, never mailbox contents.
-- Avoid native save routines that rebuild item data or modify the build.
local function bridgePassivePreservationSnapshot(build)
	local spec, tab = build.spec, build.calcsTab
	local snapshot = { tree = {}, paths = {}, selections = {}, equipment = {}, skills = {}, config = {}, calculation = {} }
	local function fields(dst, prefix, source, keys)
		for _, key in ipairs(keys) do dst[prefix .. key] = source[key] end
	end
	local function map(dst, prefix, source)
		dst[prefix .. "@"] = source
		for key, value in pairs(source or {}) do dst[prefix .. tostring(key)] = value end
	end
	local tree, paths, selections = snapshot.tree, snapshot.paths, snapshot.selections
	tree.spec = spec
	fields(tree, "", spec, {"tree","treeVersion","curClassId","curAscendClassId","curSecondaryAscendClassId",
		"allocatedMasteryCount","allocatedMasteryTypeCount","allocatedNotableCount","allocatedKeystoneCount","clusterHashFormatVersion"})
	map(tree, "alloc:", spec.allocNodes)
	map(tree, "nodes:", spec.nodes)
	map(tree, "subgraph:", spec.subGraphs)
	map(tree, "subAlloc:", spec.allocSubgraphNodes)
	map(tree, "extended:", spec.allocExtendedNodes)
	for id, node in pairs(spec.nodes) do
		local prefix = tostring(id) .. ":"
		fields(tree, prefix, node, {"alloc","type","ascendancyName","isProxy","conqueredBy","overrideType","isTattoo"})
		fields(paths, prefix, node, {"pathDist","connectedToStart","visited"})
		map(paths, prefix .. "path:", node.path)
		map(paths, prefix .. "depends:", node.depends)
		map(paths, prefix .. "linked:", node.linked)
		map(paths, prefix .. "radius:", node.intuitiveLeapLikesAffecting)
	end
	for _, key in ipairs({"masterySelections","jewels","hashOverrides","allocatedMasteryTypes","allocatedTattooTypes","ignoredNodes"}) do
		map(selections, key .. ":", spec[key])
	end
	local items, equipment = build.itemsTab, snapshot.equipment
	fields(equipment, "", items, {"activeItemSetId","activeItemSet"})
	map(equipment, "items:", items.items)
	for slot, control in pairs(items.slots) do
		fields(equipment, "slot:" .. slot .. ":", control, {"selItemId","active","nodeId"})
	end
	for id, item in pairs(items.items) do
		fields(equipment, "item:" .. tostring(id) .. ":", item, {"raw","variant","variantAlt","variantAlt2","variantAlt3","variantAlt4","variantAlt5"})
		for i, socket in ipairs(item.sockets or {}) do
			fields(equipment, "socket:" .. tostring(id) .. ":" .. i .. ":", socket, {"color","group"})
		end
	end
	local skills, skillState = build.skillsTab, snapshot.skills
	fields(skillState, "", skills, {"activeSkillSetId","socketGroupList"})
	map(skillState, "groups:", skills.socketGroupList)
	for i, group in ipairs(skills.socketGroupList) do
		local prefix = tostring(i) .. ":"
		fields(skillState, prefix, group, {"enabled","includeInFullDPS","groupCount","slot","source","mainActiveSkill","mainActiveSkillCalcs","imbuedSupport"})
		map(skillState, prefix .. "gem:", group.gemList)
		for j, gem in ipairs(group.gemList) do
			fields(skillState, prefix .. j .. ":", gem, {"nameSpec","skillId","gemData","level","quality","enabled","enableGlobal1",
				"enableGlobal2","count","skillPart","skillPartCalcs","skillStageCount","skillStageCountCalcs",
				"skillMineCount","skillMineCountCalcs","skillMinion","skillMinionCalcs","skillMinionItemSet",
				"skillMinionItemSetCalcs","skillMinionSkill","skillMinionSkillCalcs"})
		end
	end
	local config, configState = build.configTab, snapshot.config
	fields(configState, "", config, {"activeConfigSetId","input"})
	map(configState, "input:", config.input)
	for id, set in pairs(config.configSets or {}) do
		local prefix = tostring(id) .. ":"
		map(configState, prefix .. "input:", set.input)
		for i, block in ipairs(set.customModsList or {}) do
			fields(configState, prefix .. "mod:" .. i .. ":", block, {"title","text","enabled"})
		end
	end
	local calc = snapshot.calculation
	fields(calc, "build:", build, {"characterLevel","characterLevelAutoMode","mainSocketGroup","buildFlag","unsaved"})
	fields(calc, "tab:", tab, {"mainEnv","mainOutput"})
	for key, value in pairs(tab.mainOutput or {}) do
		if type(value) == "number" or type(value) == "boolean" or type(value) == "string" then calc["output:" .. key] = value end
	end
	local cache = tab.calcs.getAIPassiveCacheSnapshot()
	for mode, row in pairs(cache) do
		calc["cache:" .. mode] = row.reference
		for key, value in pairs(row.entries) do calc["cache:" .. mode .. ":" .. tostring(key)] = value end
	end
	return snapshot
end

local function bridgePassivePreservationCompare(before, after)
	local categories = {"tree","paths","selections","equipment","skills","config","calculation"}
	local count, first = 0, 0
	local function equal(a, b)
		return a == b or (type(a) == "number" and type(b) == "number" and a ~= a and b ~= b)
	end
	for i, key in ipairs(categories) do
		local a, b = before[key], after[key]
		local same = true
		for field, value in pairs(a) do if not equal(value, b[field]) then same = false; break end end
		if same then for field in pairs(b) do if a[field] == nil then same = false; break end end end
		if same then count = count + 1 elseif first == 0 then first = i end
	end
	return count == #categories, count, first
end

local function bridgeEvaluatePassive(build, addIds, removeIds, confirmedFree, refundBudget)
	local before = bridgePassivePreservationSnapshot(build)
	local ok, candidate, reason = pcall(function()
		local output, details, override = build.calcsTab.calcs.getAIPassiveChangeOutput(build, addIds, removeIds, confirmedFree, refundBudget)
		if not output then return nil, details end
		local stats = bridgePassiveSnapshot(build, output, details.native, override)
		return { stats = stats, nativeOutput = output, points = details, override = override }
	end)
	local unchanged, count, category = bridgePassivePreservationCompare(before, bridgePassivePreservationSnapshot(build))
	-- Fail closed, never try to silently repair or overwrite the user's tree.
	if not unchanged then return nil, 16, category end
	if not ok then return nil, 17 end
	if candidate then candidate.stats.AIPassivePreservationCategories = count end
	return candidate, reason
end

-- Match the existing equipment performance weights. Ranking is offline and
-- does not allocate anything. Unknown evidence is never an improvement.
local bridgePassiveWeights = {
	{ label = "Combined DPS", stat = "CombinedDPS", weightMult = 1 },
	{ label = "Effective Hit Pool", stat = "TotalEHP", weightMult = 1 },
	{ label = "Life", stat = "Life", weightMult = 0.5 },
}
local function bridgePassiveScore(baseline, output)
	for _, weight in ipairs(bridgePassiveWeights) do
		local a, b = bridgeRecoveryNumber(baseline[weight.stat]), bridgeRecoveryNumber(output[weight.stat])
		if not a or a <= 0 or not b or b < 0 then return nil end
	end
	local base = weightedRatioOutputs(baseline, baseline, bridgePassiveWeights)
	local score = weightedRatioOutputs(baseline, output, bridgePassiveWeights)
	if not bridgeRecoveryNumber(base) or base <= 0 or not bridgeRecoveryNumber(score) then return nil end
	local improvement = (score / base - 1) * 100
	return bridgeRecoveryNumber(improvement)
end

local function bridgePassiveRankTier(value)
	return value == 1 and 2 or value == 0 and 0 or 1
end

local function bridgeRankPassives(baseline, reference, candidates)
	local referenceCompatibility = bridgePassiveCompatibility(reference.stats)
	local referenceResources = bridgePassiveResourceStatus(reference.stats)
	local rows = { reference }
	for _, candidate in ipairs(candidates) do rows[#rows + 1] = candidate end
	for _, row in ipairs(rows) do
		local stats = row.stats
		stats.AIPassiveCompatibility = bridgePassiveCompatibility(stats)
		stats.AIPassiveResourceStatus = bridgePassiveResourceStatus(stats)
		local score = bridgePassiveScore(baseline, row.nativeOutput)
		row.score = score
		local changes = row.points.pointsAdded + row.points.refundsRequired
		stats.AIPassiveScoreKnown = score ~= nil and 1 or 0
		stats.AIPassiveWeightedGain = score
		stats.AIPassiveGainPerChange = score and changes > 0 and score / changes or nil
		stats.AIPassiveRecommendationEligible = (row ~= reference and score and score > 1e-6
			and referenceCompatibility == 1 and stats.AIPassiveCompatibility == 1
			and stats.AIPassiveResourceStatus == 1 and referenceResources ~= -1) and 1 or 0
	end
	table.sort(rows, function(a, b)
		local ac, bc = bridgePassiveRankTier(a.stats.AIPassiveCompatibility), bridgePassiveRankTier(b.stats.AIPassiveCompatibility)
		if ac ~= bc then return ac > bc end
		local ar, br = bridgePassiveRankTier(a.stats.AIPassiveResourceStatus), bridgePassiveRankTier(b.stats.AIPassiveResourceStatus)
		if ar ~= br then return ar > br end
		if (a.score ~= nil) ~= (b.score ~= nil) then return a.score ~= nil end
		if a.score ~= b.score then return a.score > b.score end
		-- Equal gains prefer fewer changes, then fewer refunds, then stable ID.
		local an = a.points.pointsAdded + a.points.refundsRequired
		local bn = b.points.pointsAdded + b.points.refundsRequired
		if an ~= bn then return an < bn end
		if a.points.refundsRequired ~= b.points.refundsRequired then return a.points.refundsRequired < b.points.refundsRequired end
		return a.id < b.id
	end)
	for i, row in ipairs(rows) do row.stats.AIPassiveRank = i end
	return rows
end

-- Gem ranking uses exactly the existing equipment/passive performance weights.
-- Hard compatibility and resource evidence take precedence over numeric gains.
local function bridgeGemRankCompatibility(stats)
	local unknown = false
	for _, key in ipairs({"AIGemRequirementsMet","AttributeRequirementsMet","ElementalResistanceCapsMet",
		"AIGemItemsMet","AIGemMainSkillMet"}) do
		if stats[key] == 0 then return 0 end
		if stats[key] ~= 1 then unknown = true end
	end
	return unknown and -1 or 1
end

local function bridgeGemRankSnapshot(build, output, native, override, reference, mechanicEvidence)
	local stats = bridgeGemResourceSnapshot(build, output, native, override, mechanicEvidence)
	local compatibility = bridgeGemCompatibility(build, output, native, reference)
	for _, key in ipairs({"requirementsMet","attributesMet","socketsMet","supportsMet","activeSkillsMet","triggersMet",
		"changedSupports","appliedChangedSupports","lostSupports","disabledSkills","changedTriggerGroups"}) do
		stats["AIGem" .. key:sub(1,1):upper() .. key:sub(2)] = compatibility[key]
	end
	stats.AIGemUnusedCount = #compatibility.unused
	stats.AIGemItemsMet, stats.AIGemMainSkillMet = -1, -1
	if type(native.effectiveItems) == "table" and type(reference.effectiveItems) == "table" then
		local same = true
		for slot,item in pairs(reference.effectiveItems) do
			if native.effectiveItems[slot] ~= item then same = false end
		end
		for slot,item in pairs(native.effectiveItems) do
			if reference.effectiveItems[slot] ~= item then same = false end
		end
		stats.AIGemItemsMet = same and 1 or 0
	end
	-- Explicit main skill replacement is allowed by the native API. Require
	-- an enabled mapped main instance, not the same effect ID as reference.
	if native.mainSkill and native.mainSkill.activeEffect and native.mainSkill.skillFlags then
		stats.AIGemMainSkillMet = not native.mainSkill.skillFlags.disable and 1 or 0
	end
	-- Count actual edits, not submitted no-op entries, for deterministic ties.
	local changes = 0
	if #native.skillGroups == #reference.skillGroups then
		for i,group in ipairs(native.skillGroups) do
			local original = reference.skillGroups[i]
			if #group.gemList ~= #original.gemList then changes = nil; break end
			for j,gem in ipairs(group.gemList) do
				local old = original.gemList[j]
				if gem.gemId ~= old.gemId or gem.level ~= old.level or gem.quality ~= old.quality then
					changes = changes + 1
				end
			end
		end
	else changes = nil end
	stats.AIGemChanges = changes
	stats.AIGemCompatibility = bridgeGemRankCompatibility(stats)
	return {stats=stats,nativeOutput=output,changes=changes}
end

local function bridgeRankGems(reference, candidates)
	local rows = {reference}
	for _,row in ipairs(candidates) do rows[#rows+1] = row end
	local referenceCompatibility = bridgeGemRankCompatibility(reference.stats)
	local referenceResources = bridgeGemResourceStatus(reference.stats)
	local referenceScore = bridgePassiveScore(reference.nativeOutput, reference.nativeOutput)
	for _,row in ipairs(rows) do
		local stats = row.stats
		stats.AIGemCompatibility = bridgeGemRankCompatibility(stats)
		stats.AIGemResourceStatus = bridgeGemResourceStatus(stats)
		row.score = bridgePassiveScore(reference.nativeOutput, row.nativeOutput)
		stats.AIGemScoreKnown = row.score ~= nil and 1 or 0
		stats.AIGemWeightedGain = row.score
		stats.AIGemGainPerChange = row.score and row.changes and row.changes > 0 and row.score / row.changes or nil
		-- Retain full native life/available-life evidence separately from the
		-- agreed performance weights. No invented reservation penalty.
		for _,key in ipairs({"CombinedDPS","TotalEHP","Life","LifeUnreserved","ManaUnreserved"}) do
			local a,b = bridgeRecoveryNumber(reference.nativeOutput[key]),bridgeRecoveryNumber(row.nativeOutput[key])
			if a ~= nil and b ~= nil then stats["AIGemDelta" .. key] = b-a end
		end
		stats.AIGemRecommendationEligible = (row ~= reference and referenceScore ~= nil
			and referenceCompatibility == 1 and referenceResources == 1
			and reference.changes == 0 and row.changes and row.changes > 0
			and row.score and row.score > 1e-6
			and stats.AIGemCompatibility == 1 and stats.AIGemResourceStatus == 1) and 1 or 0
	end
	table.sort(rows,function(a,b)
		local ac,bc = bridgePassiveRankTier(a.stats.AIGemCompatibility),bridgePassiveRankTier(b.stats.AIGemCompatibility)
		if ac ~= bc then return ac > bc end
		local ar,br = bridgePassiveRankTier(a.stats.AIGemResourceStatus),bridgePassiveRankTier(b.stats.AIGemResourceStatus)
		if ar ~= br then return ar > br end
		if (a.score ~= nil) ~= (b.score ~= nil) then return a.score ~= nil end
		if a.score ~= b.score then return a.score > b.score end
		local an,bn = a.changes or math.huge,b.changes or math.huge
		if an ~= bn then return an < bn end
		if a == reference or b == reference then return a == reference and b ~= reference end
		return a.id < b.id
	end)
	for i,row in ipairs(rows) do row.stats.AIGemRank = i end
	return rows
end

-- Extend the seven validated preservation categories with all saved sets,
-- full shallow skill-instance fields, display lists and CALCS state. Native
-- immutable gem definitions and arbitrary shared engine graphs are not cloned.
local function bridgeGemPreservationSnapshot(build)
	local snapshot = bridgePassivePreservationSnapshot(build)
	local objects = {equipment={},skills={},config={},calculation={}}
	snapshot.objects = objects
	local function capture(category, object, depth)
		if type(object) ~= "table" or objects[category][object] then return end
		local fields = {}
		objects[category][object] = fields
		for key,value in pairs(object) do
			fields[key] = value
			if depth > 0 and type(value) == "table" then capture(category,value,depth-1) end
		end
	end
	local function root(category, owner, key, depth)
		local object = owner[key]
		snapshot[category]["gemAudit:" .. key] = object
		capture(category,object,depth)
	end
	local function skillGroups(groups)
		capture("skills",groups,0)
		for _,group in ipairs(groups or {}) do
			capture("skills",group,0)
			capture("skills",group.gemList,0)
			for _,gem in ipairs(group.gemList or {}) do capture("skills",gem,0) end
			for _,key in ipairs({"displayGemList","displaySkillList","displaySkillListCalcs"}) do
				capture("skills",group[key],1)
			end
		end
	end
	local skills,items,config,tab = build.skillsTab,build.itemsTab,build.configTab,build.calcsTab
	root("skills",skills,"skillSets",0)
	root("skills",skills,"skillSetOrderList",0)
	skillGroups(skills.socketGroupList)
	for _,set in pairs(skills.skillSets or {}) do
		capture("skills",set,0)
		skillGroups(set.socketGroupList)
	end
	root("equipment",items,"itemSets",2)
	root("equipment",items,"itemSetOrderList",0)
	for _,item in pairs(items.items or {}) do
		capture("equipment",item,0)
		capture("equipment",item.sockets,1)
	end
	root("config",config,"configSets",0)
	root("config",config,"configSetOrderList",0)
	root("config",config,"input",1)
	for _,set in pairs(config.configSets or {}) do
		capture("config",set,0)
		capture("config",set.input,1)
		capture("config",set.placeholder,1)
		capture("config",set.customModsList,1)
	end
	root("calculation",tab,"mainOutput",0)
	root("calculation",tab,"calcsOutput",0)
	root("calculation",tab,"calcsEnv",0)
	root("calculation",tab,"miscCalculator",0)
	for _,env in ipairs({tab.mainEnv,tab.calcsEnv}) do
		if env and env.player then
			capture("calculation",env.player,0)
			capture("calculation",env.player.activeSkillList,0)
			for _,skill in ipairs(env.player.activeSkillList or {}) do
				capture("calculation",skill,0)
				capture("calculation",skill.skillFlags,0)
				capture("calculation",skill.activeEffect,0)
				capture("calculation",skill.effectList,1)
			end
		end
	end
	local cache = tab.calcs.getAIPassiveCacheSnapshot(true)
	for mode,row in pairs(cache) do
		snapshot.calculation["gemAudit:cache:" .. mode] = row.reference
		for key,value in pairs(row.entries) do snapshot.calculation["gemAudit:cache:" .. mode .. ":" .. tostring(key)] = value end
	end
	return snapshot
end

local function bridgeGemPreservationCompare(before, after)
	local same,count,category = bridgePassivePreservationCompare(before,after)
	local failures = {}
	local categories = {"tree","paths","selections","equipment","skills","config","calculation"}
	local function equal(a,b)
		return a == b or (type(a) == "number" and type(b) == "number" and a ~= a and b ~= b)
	end
	-- Count categories once even when both the base and extended audit differ.
	for i,key in ipairs(categories) do
		local a,b = before[key],after[key]
		for field,value in pairs(a) do if not equal(value,b[field]) then failures[i] = true; break end end
		for field in pairs(b) do if a[field] == nil then failures[i] = true; break end end
		local objectsA,objectsB = before.objects[key] or {},after.objects[key] or {}
		for object,fields in pairs(objectsA) do
			local other = objectsB[object]
			if not other then failures[i] = true; break end
			for field,value in pairs(fields) do if not equal(value,other[field]) then failures[i] = true; break end end
			for field in pairs(other) do if fields[field] == nil then failures[i] = true; break end end
			if failures[i] then break end
		end
		for object in pairs(objectsB) do if not objectsA[object] then failures[i] = true; break end end
	end
	count,category = 0,0
	for i=1,#categories do
		if not failures[i] then count = count+1 elseif category == 0 then category = i end
	end
	return same and count == 7,count,category
end

-- The callback is internal only. Never expose callbacks or arbitrary overrides
-- to mailbox input. Check the saved build even when the calculation rejects or
-- throws. A preservation failure invalidates the whole batch; do not repair it.
local function bridgeGuardGemEvaluation(build, expected, evaluate, snapshotFunction)
	local snapshot = snapshotFunction or bridgeGemPreservationSnapshot
	local audit = {categories=0,category=0,unchanged=0}
	local beforeOK,before = pcall(snapshot,build)
	if not beforeOK then return nil,22,audit end
	if expected then
		local same,count,category = bridgeGemPreservationCompare(expected,before)
		audit.categories,audit.category = count,category
		if not same then return nil,20,audit end
	end
	local ok,result,reason = pcall(evaluate)
	local afterOK,after = pcall(snapshot,build)
	if not afterOK then return nil,22,audit end
	local same,count,category = bridgeGemPreservationCompare(before,after)
	audit.categories,audit.category,audit.unchanged = count,category,same and 1 or 0
	if not same then return nil,20,audit end
	if not ok then
		-- Numeric source line only: never send arbitrary exception text or
		-- local paths through the mailbox.
		audit.errorLine = tonumber(tostring(result):match(":(%d+):")) or 0
		return nil,21,audit
	end
	if not result then return nil,reason or 99,audit end
	return result,nil,audit
end

local function bridgeGemReference(build)
	local ok,expected = pcall(bridgeGemPreservationSnapshot,build)
	if not ok then return nil,22,{categories=0,category=0,unchanged=0} end
	local reference,reason,audit = bridgeGuardGemEvaluation(build,expected,function()
		local output,native = build.calcsTab.calcs.getAIGemBaseline(build)
		if not output then return nil,native end
		local row = bridgeGemRankSnapshot(build,output,native,{aiSkillGroups=native.skillGroups},native)
		row.id,row.native = "reference",native
		return row
	end)
	if reference then
		reference.stats.AIGemPreservationCategories = audit.categories
		reference.stats.AIGemPreservationMet = audit.unchanged
		reference.expected = expected
	end
	return reference,reason,audit
end

local function bridgeEvaluateGem(build, reference, id, groupIndex, changes)
	if not reference or not reference.expected or reference.stats.AIGemPreservationMet ~= 1 then
		return nil,22,{categories=0,category=0,unchanged=0}
	end
	local row,reason,audit = bridgeGuardGemEvaluation(build,reference.expected,function()
		local output,native,override
		local calcs = build.calcsTab.calcs
		if type(changes) ~= "table" then return nil,11 end
		if #changes == 1 then
			local change = changes[1]
			if type(change) ~= "table" then return nil,11 end
			for key in pairs(changes) do if key ~= 1 then return nil,11 end end
			for key in pairs(change) do
				if key ~= "gemIndex" and key ~= "expectedGemId" and key ~= "gemId"
					and key ~= "level" and key ~= "quality" then return nil,11 end
			end
			output,native,override = calcs.getAIGemChangeOutput(build,groupIndex,change.gemIndex,
				change.expectedGemId,change.gemId,change.level,change.quality)
		else
			output,native,override = calcs.getAIGemCombinationOutput(build,groupIndex,changes)
		end
		if not output then return nil,native end
		local result = bridgeGemRankSnapshot(build,output,native,override,reference.native)
		result.id = id
		return result
	end)
	if row then
		row.stats.AIGemPreservationCategories = audit.categories
		row.stats.AIGemPreservationMet = audit.unchanged
	end
	return row,reason,audit
end

-- Reservation-specific gate. A proven failure takes precedence over missing
-- evidence. Unknown is never a recommendation pass; ranking is separate.
local function bridgeReservationAll(statuses)
	local unknown = false
	for _,status in ipairs(statuses) do
		if status == 0 then return 0 end
		if status ~= 1 then unknown = true end
	end
	return unknown and -1 or 1
end

local function bridgeReservationPoolStatus(pool, row)
	if type(row) ~= "table" then return -1,-1 end
	local reconciled = bridgeReservationAll({row.contributionsMet or -1,row.accountingMet or -1,
		row.poolKnown == 1 and 1 or -1})
	local raw,free,max = bridgeRecoveryNumber(row.nativeRawReserved),bridgeRecoveryNumber(row.nativeUnreserved),bridgeRecoveryNumber(row.max)
	local feasible = -1
	if row.poolKnown == 1 and raw ~= nil and free ~= nil and max ~= nil then
		if row.overreserved == 1 or raw > max or free < 0 or (pool == "Life" and free <= 0) then feasible = 0
		elseif row.overreserved == 0 and max > 0 and raw >= 0 then feasible = 1 end
	end
	return reconciled,feasible
end

local function bridgeReservationGate(stats, accounting, coverage, audit)
	local lifeAccount,lifeFit = bridgeReservationPoolStatus("Life",accounting and accounting.Life)
	local manaAccount,manaFit = bridgeReservationPoolStatus("Mana",accounting and accounting.Mana)
	local preservation = -1
	if audit then
		if audit.unchanged == 0 then preservation = 0
		elseif audit.unchanged == 1 and audit.categories == 7 then preservation = 1 end
	end
	stats.AIReservationAccountingMet = bridgeReservationAll({lifeAccount,manaAccount})
	stats.AIReservationPoolFit = bridgeReservationAll({lifeFit,manaFit})
	stats.AIReservationCoverageMet = coverage or -1
	stats.AIReservationCompatibilityMet = bridgeGemRankCompatibility(stats)
	stats.AIReservationSustainabilityMet = bridgeGemResourceStatus(stats)
	stats.AIReservationPreservationMet = preservation
	stats.AIReservationValidationStatus = bridgeReservationAll({
		stats.AIReservationAccountingMet,stats.AIReservationPoolFit,stats.AIReservationCoverageMet,
		stats.AIReservationCompatibilityMet,stats.AIReservationSustainabilityMet,preservation})
	return stats.AIReservationValidationStatus
end

-- Require one captured row per native active skill identity, not merely a
-- matching count. Also require a native resource probe of the same population.
local function bridgeReservationCoverage(native, stats)
	if type(native) ~= "table" or type(native.activeSkills) ~= "table"
		or not native.reservation or type(native.reservation.skills) ~= "table" then return -1 end
	local expected,seen,count = {},{},0
	for _,skill in ipairs(native.activeSkills) do
		if expected[skill] then return 0 end
		expected[skill] = true
		count = count + 1
	end
	if count == 0 then return -1 end
	for _,row in ipairs(native.reservation.skills) do
		if not expected[row.skill] or seen[row.skill] then return 0 end
		seen[row.skill] = true
	end
	for skill in pairs(expected) do if not seen[skill] then return -1 end end
	if stats.AIResourceSkillCount ~= count or stats.AIResourceCalculatedCount ~= count then return -1 end
	return 1
end

-- Reuse the native gem compatibility/probe and seven-category preservation
-- guards. The same path serves the reference and all reservation candidates.
local function bridgeEvaluateReservation(build, reference, evaluate)
	local expected = reference and reference.expected
	if reference and (not expected or reference.stats.AIReservationPreservationMet ~= 1) then
		return nil,22,{categories=0,category=0,unchanged=0}
	end
	if not expected then
		local ok,snapshot = pcall(bridgeGemPreservationSnapshot,build)
		if not ok then return nil,22,{categories=0,category=0,unchanged=0} end
		expected = snapshot
	end
	local row,reason,audit = bridgeGuardGemEvaluation(build,expected,function()
		local output,native,override = evaluate()
		if not output then return nil,native end
		override = override or {aiSkillGroups=native.skillGroups}
		local accounting = build.calcsTab.calcs.getAIReservationAccounting(output,native.reservation)
		local result = bridgeGemRankSnapshot(build,output,native,override,reference and reference.native or native)
		result.native,result.accounting,result.expected = native,accounting,expected
		result.coverage = bridgeReservationCoverage(native,result.stats)
		result.hypothetical = override.aiReservationEfficiency ~= nil and 1 or 0
		return result
	end)
	if row then
		row.stats.AIReservationPreservationCategories = audit.categories
		bridgeReservationGate(row.stats,row.accounting,row.coverage,audit)
	end
	return row,reason,audit
end

-- Existing performance weights only. Reservation deltas and hypothetical
-- modifier sourcing are separate evidence; never invent an acquisition cost.
local function bridgeRankReservations(reference,candidates)
	local rows,ids = {reference},{}
	for _,row in ipairs(candidates) do rows[#rows+1] = row end
	for _,row in ipairs(rows) do
		if type(row.id) ~= "string" or row.id == "" or ids[row.id] then return nil,11 end
		ids[row.id] = true
	end
	for _,row in ipairs(rows) do
		local stats = row.stats
		local validated = bridgeReservationAll({
			stats.AIReservationAccountingMet or -1,stats.AIReservationPoolFit or -1,
			stats.AIReservationCoverageMet or -1,stats.AIReservationCompatibilityMet or -1,
			stats.AIReservationSustainabilityMet or -1,stats.AIReservationPreservationMet or -1})
		stats.AIReservationValidationStatus = validated
		row.score = bridgePassiveScore(reference.nativeOutput,row.nativeOutput)
		stats.AIReservationScoreKnown = row.score ~= nil and 1 or 0
		stats.AIReservationWeightedGain = row.score
		stats.AIReservationHypotheticalModifier = row.hypothetical
		local count = row.changes
		if type(count) ~= "number" or count < 0 or count % 1 ~= 0 or
			(row.hypothetical ~= 0 and row.hypothetical ~= 1) then count = nil
		else count = count + row.hypothetical end
		row.reservationChanges = count
		stats.AIReservationChanges = count
		stats.AIReservationGainPerChange = row.score and count and count > 0 and row.score/count or nil
		for _,key in ipairs({"CombinedDPS","TotalEHP","Life","LifeUnreserved","ManaUnreserved"}) do
			local a,b = bridgeRecoveryNumber(reference.nativeOutput[key]),bridgeRecoveryNumber(row.nativeOutput[key])
			stats["AIReservationDelta"..key] = a ~= nil and b ~= nil and b-a or nil
		end
	end
	local baselineOK = reference.stats.AIReservationValidationStatus == 1
		and reference.score ~= nil and math.abs(reference.score) <= 1e-6 and reference.reservationChanges == 0
	for _,row in ipairs(rows) do
		local stats = row.stats
		local eligible = row ~= reference and baselineOK and stats.AIReservationValidationStatus == 1
			and row.reservationChanges and row.reservationChanges > 0 and row.score and row.score > 1e-6
		stats.AIReservationScenarioEligible = eligible and 1 or 0
		-- A hypothetical modifier is useful for sensitivity ranking but is not
		-- an actionable gem-only recommendation without a verified source.
		stats.AIReservationRecommendationEligible = eligible and row.hypothetical == 0 and 1 or 0
	end
	table.sort(rows,function(a,b)
		local at,bt = bridgePassiveRankTier(a.stats.AIReservationValidationStatus),bridgePassiveRankTier(b.stats.AIReservationValidationStatus)
		if at ~= bt then return at > bt end
		if (a.score ~= nil) ~= (b.score ~= nil) then return a.score ~= nil end
		if a.score ~= b.score then return a.score > b.score end
		local ac,bc = a.reservationChanges or math.huge,b.reservationChanges or math.huge
		if ac ~= bc then return ac < bc end
		if a == reference or b == reference then return a == reference and b ~= reference end
		return a.id < b.id
	end)
	for i,row in ipairs(rows) do row.stats.AIReservationRank = i end
	return rows
end

local function bridgeRankPreservedReservations(build,reference,candidates)
	if not reference or not reference.expected or reference.stats.AIReservationPreservationMet ~= 1
		or reference.stats.AIReservationPreservationCategories ~= 7 then
		return nil,22,{categories=0,category=0,unchanged=0}
	end
	return bridgeGuardGemEvaluation(build,reference.expected,function()
		for _,row in ipairs(candidates) do
			if row.expected ~= reference.expected or row.stats.AIReservationPreservationMet ~= 1
				or row.stats.AIReservationPreservationCategories ~= 7 then return nil,22 end
		end
		return bridgeRankReservations(reference,candidates)
	end)
end

local function bridgeRankPreservedGems(build, reference, candidates)
	if not reference or not reference.expected or reference.stats.AIGemPreservationMet ~= 1 then
		return nil,22,{categories=0,category=0,unchanged=0}
	end
	return bridgeGuardGemEvaluation(build,reference.expected,function()
		for _,row in ipairs(candidates) do
			if row.stats.AIGemPreservationMet ~= 1 or row.stats.AIGemPreservationCategories ~= 7 then return nil,22 end
		end
		return bridgeRankGems(reference,candidates)
	end)
end

local function bridgeValidationRank(candidate)
	local attr = candidate.stats.AttributeRequirementsMet
	local mana = candidate.stats.MainSkillManaAffordable
	local resist = candidate.stats.ElementalResistanceCapsMet
	local sockets = candidate.stats.AISocketRequirementsMet
	local skills = candidate.stats.AICombinationMainSkillMet
	local displaced = candidate.stats.AICombinationDisplacedItems or 0
	if attr == 0 or mana == 0 or resist == 0 or sockets == 0 or skills == 0 or displaced > 0 then return 0 end
	if attr == 1 and mana == 1 and resist == 1 and sockets == 1 and skills ~= -1 then return 2 end
	return 1
end

local function bridgeBaseRank(a, b)
	local ar, br = bridgeValidationRank(a), bridgeValidationRank(b)
	if ar ~= br then return ar > br end
	if a.score == b.score then return a.amount < b.amount end
	return a.score > b.score
end

local function bridgeSortCandidates(candidates, probe)
	t_sort(candidates, bridgeBaseRank)
	local probed = 0
	for _, candidate in ipairs(candidates) do
		candidate.stats.AIResourceProbeAttempted = 0
		if probed < 8 and bridgeValidationRank(candidate) == 2 then
			probed = probed + 1
			candidate.stats.AIResourceProbeAttempted = 1
			probe(candidate)
		end
		candidate.stats.AIResourceScenarioRank = bridgeResourceRank(candidate.stats)
	end
	t_sort(candidates, function(a, b)
		local ar, br = bridgeValidationRank(a), bridgeValidationRank(b)
		if ar ~= br then return ar > br end
		local ra, rb = a.stats.AIResourceScenarioRank, b.stats.AIResourceScenarioRank
		if ra ~= rb then return ra > rb end
		return bridgeBaseRank(a, b)
	end)
end

-- Fixed offline fixture covers hard validation, budget of eight probes,
-- good/unknown/negative resource outcomes, score and price tie breaking.
local function bridgeCandidateSortFixture(stats)
	local rows, expectedProbes = {}, { "burst", "sustain", "unknown", "goodCheap",
		"goodDear", "goodLower", "badLower", "probeUnknown" }
	local function add(id, score, amount, attr, mana, resist, scenario, sockets)
		t_insert(rows, { id = id, score = score, amount = amount, scenario = scenario,
			stats = { AttributeRequirementsMet = attr, MainSkillManaAffordable = mana,
				ElementalResistanceCapsMet = resist, AISocketRequirementsMet = sockets == nil and 1 or sockets } })
	end
	add("invalidAttr", 1000, 1, 0, 1, 1)
	add("unprobedLow", 10, 1, 1, 1, 1)
	add("goodDear", 70, 5, 1, 1, 1, "good")
	add("unknownHard", 999, 1, -1, 1, 1)
	add("sustain", 90, 1, 1, 1, 1, "sustain")
	add("goodLower", 60, 1, 1, 1, 1, "good")
	add("invalidMana", 900, 1, 1, 0, 1)
	add("probeUnknown", 40, 1, 1, 1, 1)
	add("burst", 100, 1, 1, 1, 1, "burst")
	add("unprobedHigh", 30, 1, 1, 1, 1)
	add("invalidResist", 800, 1, 1, 1, 0)
	add("invalidSockets", 700, 1, 1, 1, 1, nil, 0)
	add("unknownSockets", 998, 1, 1, 1, 1, nil, -1)
	add("goodCheap", 70, 2, 1, 1, 1, "good")
	add("badLower", 50, 1, 1, 1, 1, "burst")
	add("unknown", 80, 1, 1, 1, 1)
	local actualProbes = {}
	bridgeSortCandidates(rows, function(row)
		t_insert(actualProbes, row.id)
		local kind = row.scenario
		if kind then
			row.stats.AIResourceManaComplete = 1
			row.stats.AIManaFullPoolBurstMargin = kind == "burst" and -1 or 1
			row.stats.AIManaAllRatesCombatMargin = kind == "sustain" and -1 or 1
		end
	end)
	local expected = { "goodCheap", "goodDear", "goodLower", "unknown",
		"probeUnknown", "unprobedHigh", "unprobedLow", "burst", "sustain",
		"badLower", "unknownHard", "unknownSockets", "invalidAttr", "invalidMana", "invalidResist", "invalidSockets" }
	local orderOK, flagsOK = #rows == #expected, true
	local probeSet = {}
	for _, id in ipairs(expectedProbes) do probeSet[id] = true end
	for i, row in ipairs(rows) do
		if row.id ~= expected[i] then orderOK = false end
		if row.stats.AIResourceProbeAttempted ~= (probeSet[row.id] and 1 or 0)
			or row.stats.AIResourceScenarioRank ~= (row.scenario == "good" and 2
				or row.scenario and 0 or 1) then flagsOK = false end
	end
	local probeOK = #actualProbes == #expectedProbes
	for i, id in ipairs(actualProbes) do
		if id ~= expectedProbes[i] then probeOK = false end
	end
	stats.AICandidateSortRowsChecked = #rows
	stats.AICandidateSortProbeCount = #actualProbes
	stats.AICandidateSortOrderPassed = orderOK and 1 or 0
	stats.AICandidateSortProbePassed = probeOK and 1 or 0
	stats.AICandidateSortFlagsPassed = flagsOK and 1 or 0
	stats.AICandidateSortTest = orderOK and probeOK and flagsOK and 1 or 0
end

-- Read-only offline analysis. Explicit local opt-in; never calls trade APIs.
-- Native combination smoke test: no live trade, no equipment assignment.
local function bridgeCombinationFixture(build, baseline, stats)
	stats.AICombinationFixtureTest = -1
	local calcs = build.calcsTab.calcs
	local itemsTab = build.itemsTab
	local amuletSlot, ringSlot = itemsTab.slots["Amulet"], itemsTab.slots["Ring 1"]
	local amulet = amuletSlot and itemsTab.items[amuletSlot.selItemId]
	local ring = ringSlot and itemsTab.items[ringSlot.selItemId]
	if not amulet or not ring then return end
	local amuletId, ringId = amuletSlot.selItemId, ringSlot.selItemId
	local function close(a,b)
		return type(a) == "number" and type(b) == "number"
			and math.abs(a-b) <= 1e-6 * math.max(1, math.abs(a), math.abs(b))
	end
	local function equivalent(a,b)
		local checked, matched = 0, true
		for _, key in ipairs({"Life","Mana","ManaUnreserved","Str","Dex","Int",
			"CombinedDPS","TotalEHP","Armour","FireResist","ColdResist","LightningResist","ChaosResist"}) do
			if a[key] ~= nil or b[key] ~= nil then
				checked = checked + 1
				if not close(a[key],b[key]) then matched = false end
			end
		end
		return checked, checked >= 10 and matched
	end
	local same = calcs.getAICombinationOutput(build, { Amulet = amulet, ["Ring 1"] = ring })
	assert(same, "same-item combination unavailable")
	local checked, matched = equivalent(baseline, same)
	stats.AICombinationSamePairFields = checked
	stats.AICombinationSamePairMatches = matched and 1 or 0
	local function fixture(base, mod)
		return new("Item"):Item(table.concat({"Rarity: RARE","AI Combination Fixture",base,
			"--------","Item Level: 75","--------",mod}, "\n"))
	end
	local lowA, highA = fixture("Amber Amulet","+100 to maximum Mana"), fixture("Amber Amulet","+200 to maximum Mana")
	local lowR, highR = fixture("Coral Ring","10% increased maximum Mana"), fixture("Coral Ring","110% increased maximum Mana")
	local calcFunc = build.calcsTab:GetMiscCalculator()
	local single = calcs.getAICombinationOutput(build, { Amulet = highA })
	local legacy = calcFunc({ repSlotName = "Amulet", repItem = highA })
	assert(single and legacy, "single-item regression unavailable")
	local singleCount, singleMatch = equivalent(legacy, single)
	stats.AICombinationSingleFields = singleCount
	stats.AICombinationSingleMatches = singleMatch and 1 or 0
	local function pair(a,b)
		local out = calcs.getAICombinationOutput(build, { Amulet = a, ["Ring 1"] = b })
		assert(out and type(out.Mana) == "number", "missing pair mana")
		return out
	end
	local ll, hl, lh, hh = pair(lowA,lowR), pair(highA,lowR), pair(lowA,highR), pair(highA,highR)
	stats.AICombinationLowLowMana, stats.AICombinationHighLowMana = ll.Mana, hl.Mana
	stats.AICombinationLowHighMana, stats.AICombinationHighHighMana = lh.Mana, hh.Mana
	local interaction = hh.Mana - lh.Mana - hl.Mana + ll.Mana
	stats.AICombinationManaInteraction = interaction
	local interacts = hl.Mana > ll.Mana and lh.Mana > ll.Mana
		and hh.Mana > hl.Mana and hh.Mana > lh.Mana and interaction > 0
	stats.AICombinationInteractionPassed = interacts and 1 or 0
	local invalid = calcs.getAICombinationOutput(build, { ["Ring 1"] = highA }) == nil
		and calcs.getAICombinationOutput(build, { ["Weapon 1"] = highA }) == nil
	stats.AICombinationInvalidSlotRejected = invalid and 1 or 0
	local restored = amuletSlot.selItemId == amuletId and ringSlot.selItemId == ringId
		and itemsTab.items[amuletId] == amulet and itemsTab.items[ringId] == ring
	stats.AICombinationEquipmentUnchanged = restored and 1 or 0
	local _, after = build.calcsTab:GetMiscCalculator()
	local _, unchanged = equivalent(baseline, after)
	stats.AICombinationBaselineUnchanged = unchanged and 1 or 0
	stats.AICombinationFixtureTest = matched and singleMatch and interacts and invalid
		and restored and unchanged and 1 or 0
end

-- Shared offline combination evaluation. Physical socket fit is evaluated
-- against the entire effective item set, not independent item deltas.
-- Socket evidence is explicit for each changed item; missing evidence is unknown.
local function bridgeEvaluateCombination(build, baseline, replacements, socketEvidence, amount, diagnostic, detached, futureLevel)
	local function phase(value)
		if diagnostic then diagnostic.AICombinationEvalPhase = value end
	end
	phase(1)
	local output, details, failure, line = build.calcsTab.calcs.getAICombinationOutput(build, replacements, detached, futureLevel)
	if not output or not details then
		if diagnostic then
			diagnostic.AICombinationNativeFailure = failure or 99
			diagnostic.AICombinationNativeErrorLine = line or 0
		end
		return nil
	end
	phase(2)
	local stats = bridgeSnapshot(output)
	phase(3)
	local groups, unassigned = bridgeSocketGroups(build)
	local result = unassigned > 0 and -1 or 1
	local checked, failed, unknown = 0, 0, 0
	for slot, slotGroups in pairs(groups) do
		local evidence = not replacements[slot] or socketEvidence[slot] == true
		local fit = bridgeSocketFit(slotGroups, details.effectiveItems[slot], evidence)
		checked = checked + 1
		if fit.AISocketRequirementsMet == 0 then
			failed = failed + 1
			result = 0
		elseif fit.AISocketRequirementsMet ~= 1 then
			unknown = unknown + 1
			if result ~= 0 then result = -1 end
		end
	end
	stats.AISocketRequirementsMet = result
	stats.AISocketSlotsChecked, stats.AISocketSlotsFailed, stats.AISocketSlotsUnknown = checked, failed, unknown
	phase(4)
	local mainEnv = build.calcsTab.mainEnv
	local previous = mainEnv and mainEnv.player
	local main = details.mainSkill
	stats.AICombinationMainSkillMet = -1
	if previous and previous.mainSkill and previous.mainSkill.activeEffect and main and main.activeEffect then
		local old = previous.mainSkill
		local sameGroup = old.socketGroup == main.socketGroup
		if detached then
			sameGroup = false
			for index, group in ipairs(build.skillsTab.socketGroupList) do
				if group == old.socketGroup then
					local clone = details.skillGroups and details.skillGroups[index]
					if clone and main.socketGroup == clone then
						for gemIndex, gem in ipairs(group.gemList or {}) do
							if gem == old.activeEffect.srcInstance
								and clone.gemList[gemIndex] == main.activeEffect.srcInstance then
								sameGroup = true
								break
							end
						end
					end
					break
				end
			end
		end
		stats.AICombinationMainSkillMet = (sameGroup
			and old.activeEffect.grantedEffect.id == main.activeEffect.grantedEffect.id
			and main.skillFlags and not main.skillFlags.disable) and 1 or 0
	end
	local disabled, displaced = 0, 0
	for _, skill in ipairs(details.activeSkills or {}) do
		if skill.skillFlags and skill.skillFlags.disable then disabled = disabled + 1 end
	end
	for slot in pairs(previous and previous.itemList or {}) do
		if not replacements[slot] and not details.effectiveItems[slot] then displaced = displaced + 1 end
	end
	stats.AICombinationDisabledSkills = disabled
	stats.AICombinationDisplacedItems = displaced
	phase(5)
	bridgeRecoverySnapshot(output, stats)
	phase(6)
	local score = weightedRatioOutputs(baseline, output, {
		{ label = "Combined DPS", stat = "CombinedDPS", weightMult = 1 },
		{ label = "Effective Hit Pool", stat = "TotalEHP", weightMult = 1 },
		{ label = "Life", stat = "Life", weightMult = 0.5 },
	})
	if type(score) ~= "number" or score ~= score or math.abs(score) >= math.huge then return nil end
	-- Keep the legacy score and ordering. Budget value is separate evidence.
	local value = require("Modules.AIBudget").value(bridgePassiveScore(baseline, output), amount)
	stats.AIBudgetScoreKnown, stats.AIBudgetCostKnown, stats.AIBudgetValueKnown = value.scoreKnown, value.costKnown, value.valueKnown
	stats.AIBudgetWeightedGain, stats.AIBudgetGainPerChaos = value.gain, value.perChaos
	phase(7)
	return { stats = stats, score = score, amount = amount, nativeOutput = output,
		repItems = details.repItems, budgetNative = detached and details or nil }
end

local function bridgeRankCombinations(build, candidates)
	bridgeSortCandidates(candidates, function(candidate)
		bridgeResourceProbe(build, { repItems = candidate.repItems }, candidate.nativeOutput, candidate.stats)
		bridgeRecoverySnapshot(candidate.nativeOutput, candidate.stats)
	end)
end

-- Offline native weapon-pair and combined-ranking fixture for the current
-- equipped weapon and shield. Test items are never equipped or searched.
local function bridgeCombinationRankingFixture(build, baseline, stats)
	stats.AICombinationRankingTest = -1
	local calcs, tab = build.calcsTab.calcs, build.itemsTab
	local suffix = tab.activeItemSet.useSecondWeaponSet and " Swap" or ""
	local wSlot, oSlot = tab.slots["Weapon 1" .. suffix], tab.slots["Weapon 2" .. suffix]
	local aSlot = tab.slots.Amulet
	local w = wSlot and tab.items[wSlot.selItemId]
	local o = oSlot and tab.items[oSlot.selItemId]
	local a = aSlot and tab.items[aSlot.selItemId]
	if not w or not o or o.type ~= "Shield" or not a then return end
	local wid, oid, aid = wSlot.selItemId, oSlot.selItemId, aSlot.selItemId
	local info = build.data.weaponTypeInfo
	local function fake(kind, weapon)
		return { type = kind, base = { type = kind, weapon = weapon and true or nil } }
	end
	local mace, wand, bow, staff = fake("One Handed Mace", true), fake("Wand", true),
		fake("Bow", true), fake("Staff", true)
	local shield, quiver = fake("Shield", false), fake("Quiver", false)
	local cases = {
		{ mace, shield, true }, { mace, wand, false }, { wand, mace, false },
		{ wand, wand, true }, { bow, quiver, true }, { bow, shield, false },
		{ staff, shield, false }, { staff, nil, true }, { nil, shield, true },
		{ shield, mace, false },
	}
	local passed = 0
	for _, case in ipairs(cases) do
		if calcs.isAIWeaponPairValid(info, case[1], case[2]) == case[3] then passed = passed + 1 end
	end
	stats.AICombinationWeaponCases, stats.AICombinationWeaponPassed = #cases, passed
	local rejected = calcs.getAICombinationOutput(build, { ["Weapon 1"] = o, ["Weapon 2"] = w }) == nil
	stats.AICombinationBadWeaponRejected = rejected and 1 or 0
	local pair = { ["Weapon 1"] = w, ["Weapon 2"] = o }
	local triple = { ["Weapon 1"] = w, ["Weapon 2"] = o, Amulet = a }
	local evidence = { ["Weapon 1"] = true, ["Weapon 2"] = true, Amulet = true }
	stats.AICombinationActualPairCompatible = calcs.isAIWeaponPairValid(info, w, o) and 1 or 0
	local function evaluate(index, items, known, price)
		stats.AICombinationFixturePhase = index
		stats.AICombinationEvalPhase = 0
		local row = bridgeEvaluateCombination(build, baseline, items, known, price, stats)
		assert(row, "combination evaluation unavailable")
		stats["AICombinationRow" .. index .. "ValidationRank"] = bridgeValidationRank(row)
		stats["AICombinationRow" .. index .. "MainSkillMet"] = row.stats.AICombinationMainSkillMet
		stats["AICombinationRow" .. index .. "SocketStatus"] = row.stats.AISocketRequirementsMet
		stats["AICombinationRow" .. index .. "DisplacedItems"] = row.stats.AICombinationDisplacedItems
		return row
	end
	local cheap = evaluate(1, pair, evidence, 1)
	local dear = evaluate(2, pair, evidence, 2)
	local third = evaluate(3, triple, evidence, 3)
	local unknown = evaluate(4, pair, { ["Weapon 1"] = true, ["Weapon 2"] = false }, 1)
	stats.AICombinationFixturePhase = 5
	local raw = table.concat({ "Rarity: RARE", "AI Socket Fixture", o.baseName,
		"--------", "Sockets: R", "--------", "Item Level: 75" }, "\n")
	local badShield = new("Item"):Item(raw)
	local bad = evaluate(6, { ["Weapon 1"] = w, ["Weapon 2"] = badShield }, evidence, 1)
	local rows = { unknown, dear, bad, third, cheap }
	stats.AICombinationRankingRows = #rows
	stats.AICombinationPairValidationRank = bridgeValidationRank(cheap)
	stats.AICombinationTripleValidationRank = bridgeValidationRank(third)
	stats.AICombinationUnknownSocketRank = bridgeValidationRank(unknown)
	stats.AICombinationBadSocketRank = bridgeValidationRank(bad)
	stats.AICombinationUnknownSocketStatus = unknown.stats.AISocketRequirementsMet
	stats.AICombinationBadSocketStatus = bad.stats.AISocketRequirementsMet
	stats.AICombinationFixturePhase = 7
	bridgeRankCombinations(build, rows)
	stats.AICombinationFixturePhase = 8
	local ranked = rows[1] == cheap and rows[2] == dear and rows[3] == third
		and rows[4] == unknown and rows[5] == bad
	stats.AICombinationRankingOrderPassed = ranked and 1 or 0
	local probed = 0
	for _, row in ipairs(rows) do probed = probed + row.stats.AIResourceProbeAttempted end
	stats.AICombinationRankingProbeCount = probed
	stats.AICombinationRankingResourceComplete = (cheap.stats.AIResourceManaComplete == 1
		and dear.stats.AIResourceManaComplete == 1 and third.stats.AIResourceManaComplete == 1) and 1 or 0
	local compared, matched = 0, true
	for _, key in ipairs({ "CombinedDPS", "TotalEHP", "Life", "Mana", "ManaUnreserved", "Str", "Dex",
		"Int", "Armour", "FireResist", "ColdResist", "LightningResist", "ChaosResist" }) do
		local original = baseline[key]
		local x, y = cheap.nativeOutput[key], third.nativeOutput[key]
		if type(original) == "number" and type(x) == "number" and type(y) == "number" then
			compared = compared + 1
			if math.abs(x-original) > 1e-6 * math.max(1,math.abs(original))
				or math.abs(y-original) > 1e-6 * math.max(1,math.abs(original)) then matched = false end
		else matched = false end
	end
	stats.AICombinationWeaponPairFields = compared
	stats.AICombinationWeaponPairMatches = matched and 1 or 0
	local unchanged = wSlot.selItemId == wid and oSlot.selItemId == oid and aSlot.selItemId == aid
		and tab.items[wid] == w and tab.items[oid] == o and tab.items[aid] == a
	stats.AICombinationRankingEquipmentUnchanged = unchanged and 1 or 0
	stats.AICombinationFixturePhase = 9
	stats.AICombinationRankingTest = (passed == #cases and rejected and matched and unchanged
		and stats.AICombinationPairValidationRank == 2 and stats.AICombinationTripleValidationRank == 2
		and stats.AICombinationUnknownSocketStatus == -1 and stats.AICombinationBadSocketStatus == 0
		and ranked and probed == 3 and stats.AICombinationRankingResourceComplete == 1) and 1 or 0
end

-- General offline requests contain explicit candidate combinations, never
-- trade queries. Keep the same tight bounds as the private mailbox.
local bridgeCombinationSlots = { ["Weapon 1"] = true, ["Weapon 2"] = true,
	Amulet = true, Belt = true, ["Ring 1"] = true, ["Ring 2"] = true,
	Helmet = true, Gloves = true, Boots = true, ["Body Armour"] = true }
local function bridgeExactFields(row, keys)
	if type(row) ~= "table" then return false end
	for key in pairs(row) do if not keys[key] then return false end end
	for key in pairs(keys) do if row[key] == nil then return false end end
	return true
end
local function bridgeArraySize(rows, min, max)
	if type(rows) ~= "table" or #rows < min or #rows > max then return false end
	local count = 0
	for key in pairs(rows) do
		if type(key) ~= "number" or key % 1 ~= 0 or key < 1 or key > #rows then return false end
		count = count + 1
	end
	return count == #rows
end
local function bridgeCombinationRequestValid(request)
	if not bridgeExactFields(request, { version = true, kind = true, id = true,
		league = true, maxChaos = true, combinations = true }) then return false end
	local budget = request.maxChaos
	if type(budget) ~= "number" or budget ~= budget or budget < 1 or budget > 10000
		or budget % 1 ~= 0 or not bridgeArraySize(request.combinations, 1, 8) then return false end
	local seen = {}
	for _, row in ipairs(request.combinations) do
		if not bridgeExactFields(row, { id = true, items = true }) or type(row.id) ~= "string"
			or #row.id < 1 or #row.id > 64 or not row.id:match("^[%w_-]+$")
			or seen[row.id] or not bridgeArraySize(row.items, 2, 3) then return false end
		seen[row.id] = true
		local slots = {}
		for _, item in ipairs(row.items) do
			if type(item) ~= "table" then return false end
			local equipped = item.equipped ~= nil
			local fields = equipped and { slot = true, amount = true, equipped = true }
				or { slot = true, amount = true, itemText = true }
			if not bridgeExactFields(item, fields) or type(item.slot) ~= "string"
				or not bridgeCombinationSlots[item.slot] or slots[item.slot]
				or type(item.amount) ~= "number" or item.amount ~= item.amount
				or item.amount < 0 or item.amount > budget then return false end
			slots[item.slot] = true
			if equipped then
				if item.equipped ~= true or item.amount ~= 0 then return false end
			elseif type(item.itemText) ~= "string" or #item.itemText < 1
				or #item.itemText > 4096 or item.itemText:find("%z") or item.amount <= 0 then return false end
		end
		local accounting = require("Modules.AIBudget").account(budget, row.items)
		if not accounting or not accounting.affordable then return false end
	end
	return true
end

local function bridgeProcessCombinationRequest(build, output, request, report)
	local tab = build.itemsTab
	local setAtStart = tab.activeItemSet
	local suffix = setAtStart.useSecondWeaponSet and " Swap" or ""
	local before = {}
	for name, slot in pairs(tab.slots) do
		before[name] = { slot = slot, id = slot.selItemId, item = tab.items[slot.selItemId] }
	end
	local baseline = bridgeSnapshot(output)
	baseline.CharacterLevel = build.characterLevel
	bridgeSocketSnapshot(build, baseline)
	bridgeResourceProbe(build, {}, output, baseline)
	bridgeRecoverySnapshot(output, baseline)
	local evaluated, rejected = {}, {}
	for _, row in ipairs(request.combinations) do
		local accounting = require("Modules.AIBudget").account(request.maxChaos, row.items)
		assert(accounting and accounting.affordable, "combination budget mismatch")
		local total = accounting.totalChaos
		local ok, candidate = pcall(function()
			local replacements, evidence = {}, {}
			for _, input in ipairs(row.items) do
				local slot = input.slot
				local actual = (slot == "Weapon 1" or slot == "Weapon 2") and slot .. suffix or slot
				local original = before[actual]
				if not original then return nil end
				local item
				if input.equipped then
					item = original.item
					evidence[slot] = true
				else
					item = new("Item"):Item(input.itemText)
					evidence[slot] = (input.itemText:match("^Sockets:") or input.itemText:match("\nSockets:")) ~= nil
				end
				if not item or not item.base then return nil end
				replacements[slot] = item
			end
			return bridgeEvaluateCombination(build, output, replacements, evidence, total)
		end)
		if ok and candidate then
			candidate.id = row.id
			t_insert(evaluated, candidate)
		else
			t_insert(rejected, { id = row.id, amount = total, status = "rejected", reason = "combination unavailable" })
		end
	end
	bridgeRankCombinations(build, evaluated)
	local unchanged = tab.activeItemSet == setAtStart
	for name, original in pairs(before) do
		local slot = tab.slots[name]
		if slot ~= original.slot or slot.selItemId ~= original.id
			or tab.items[slot.selItemId] ~= original.item then unchanged = false end
	end
	for name in pairs(tab.slots) do if not before[name] then unchanged = false end end
	assert(unchanged, "combination equipment changed")
	baseline.AICombinationEquipmentUnchanged = 1
	report.baseline = baseline
	report.combinations = setmetatable({}, { __jsontype = "array" })
	for _, row in ipairs(evaluated) do
		t_insert(report.combinations, { id = row.id, amount = row.amount, status = "evaluated",
			score = row.score, validationRank = bridgeValidationRank(row), stats = row.stats })
	end
	for _, row in ipairs(rejected) do t_insert(report.combinations, row) end
end

-- Budget-specific native evidence. Use the exact detached view and equipment
-- override for the all-skill resource probe, never the saved skill objects.
local function bridgeBudgetCompatibility(build,row,replacements,reference)
	local budget = require("Modules.AIBudget")
	local stats,native = row.stats,row.budgetNative
	if not native or not native.skillGroups or not reference or not reference.native then return end
	local output = row.nativeOutput
	local compatibility = bridgeGemCompatibility(build,output,native,reference.native)
	stats.AIBudgetSupportsMet = compatibility.supportsMet
	stats.AIBudgetActiveSkillsMet = compatibility.activeSkillsMet
	stats.AIBudgetTriggersMet = compatibility.triggersMet
	stats.AIBudgetSkillsMet = compatibility.requirementsMet
	-- The ordinary gem check can infer sockets from the parsed item. Preserve
	-- the explicit socket evidence from the equipment check as well.
	stats.AISocketRequirementsMet = budget.allEvidence({a=stats.AISocketRequirementsMet,b=compatibility.socketsMet},{"a","b"})
	local previous = reference.native.effectiveItems
	local effective = native.effectiveItems
	stats.AIBudgetItemsMet = -1
	if type(previous) == "table" and type(effective) == "table" then
		local same = true
		for slot,item in pairs(previous) do
			if effective[slot] ~= (replacements[slot] or item) then same = false end
		end
		for slot,item in pairs(effective) do
			if item ~= (replacements[slot] or previous[slot]) then same = false end
		end
		for slot,item in pairs(replacements) do
			if effective[slot] ~= item then same = false end
		end
		stats.AIBudgetItemsMet = same and 1 or 0
	end
	-- Item-granted group source changes are not certified from gem positions.
	for _,group in ipairs(reference.native.skillGroups) do
		local slot = type(group.slot) == "string" and group.slot:gsub(" Swap","")
		if group.source and slot and replacements[slot] and stats.AIBudgetSkillsMet ~= 0 then
			stats.AIBudgetSkillsMet = -1
		end
	end
	local resource = bridgeGemResourceSnapshot(build,output,native,
		native.override or {repItems=row.repItems,aiSkillGroups=native.skillGroups})
	for key,value in pairs(resource) do
		if key:match("^AIResource") or key:match("^AIGemResource") or key:match("^AIMana")
			or key:match("^AILife") or key:match("^AIRecovery") then stats[key] = value end
	end
end

-- Internal bounded allocation evaluator. Explicit offline offers only.
-- Do not call legacy trade search or rank/resource probes from this path.
local function bridgeBudgetAllocation(build, baseline, maxChaos, offers, diagnostic, validate)
	local budget = require("Modules.AIBudget")
	local plan = budget.plan(maxChaos,offers)
	if not plan then return nil,1 end
	local expected = bridgeGemPreservationSnapshot(build)
	local reference,referenceMet
	if validate then
		local why,audit
		reference,why,audit = bridgeGemReference(build)
		if diagnostic then
			diagnostic.AIBudgetValidationReferenceReason = why or 0
			diagnostic.AIBudgetValidationReferenceCategories = audit.categories
		end
		if audit.categories ~= 7 or audit.unchanged ~= 1 then return nil,20 end
		referenceMet = -1
		if reference then
			local score = bridgePassiveScore(baseline,reference.nativeOutput)
			local match = score ~= nil and (math.abs(score) <= 1e-6 and 1 or 0) or -1
			referenceMet = budget.allEvidence({compatibility=reference.stats.AIGemCompatibility,
				resource=reference.stats.AIGemResourceStatus,match=match},{"compatibility","resource","match"})
			if diagnostic then
				diagnostic.AIBudgetValidationReferenceMatch = match
				diagnostic.AIBudgetValidationReferenceResource = reference.stats.AIGemResourceStatus
				diagnostic.AIBudgetValidationReferenceCompatibility = reference.stats.AIGemCompatibility
			end
		end
	end
	local byId, gains, rows, statuses = {},{},{},{}
	for _,offer in ipairs(offers) do byId[offer.id] = offer end
	for index,scenario in ipairs(plan.plans) do
		if diagnostic then diagnostic.AIBudgetAllocationPhase = index end
		local row,reason,audit = bridgeGuardGemEvaluation(build,expected,function()
			local replacements,evidence = {},{}
			for _,entry in ipairs(scenario.items) do
				local offer = byId[entry.id]
				if type(offer.itemText) ~= "string" or #offer.itemText < 1 or #offer.itemText > 4096
					or offer.itemText:find("%z") then return nil,2 end
				local item = new("Item"):Item(offer.itemText)
				if not item or not item.base then return nil,3 end
				replacements[entry.slot] = item
				evidence[entry.slot] = (offer.itemText:match("^Sockets:") or offer.itemText:match("\nSockets:")) ~= nil
			end
			local candidate = bridgeEvaluateCombination(build,baseline,replacements,evidence,scenario.totalChaos,diagnostic,true)
			if candidate and validate then bridgeBudgetCompatibility(build,candidate,replacements,reference) end
			return candidate
		end)
		if diagnostic then
			diagnostic.AIBudgetAllocationInnerReason = reason or 0
			diagnostic.AIBudgetAllocationInnerCategory = audit.category
			diagnostic.AIBudgetAllocationInnerCategories = audit.categories
		end
		-- Do not proceed after any failed preservation audit.
		if audit.categories ~= 7 or audit.unchanged ~= 1 then return nil,20 end
		if row then
			rows[scenario.id] = row
			if row.stats.AIBudgetScoreKnown == 1 then gains[scenario.id] = row.stats.AIBudgetWeightedGain end
			if validate then
				row.stats.AIBudgetPreservationMet = audit.unchanged
				row.stats.AIBudgetAffordable = 1 -- plan includes only exactly accounted affordable rows
				row.stats.AIBudgetReferenceMet = referenceMet
				for key,value in pairs(budget.validation(row.stats)) do row.stats[key] = value end
				statuses[scenario.id] = row.stats.AIBudgetValidationStatus
			end
		elseif validate then statuses[scenario.id] = -1 end
	end
	local recommendations=validate and budget.recommend(plan,rows,referenceMet) or nil
	return {plan=plan,gains=gains,rows=rows,statuses=statuses,referenceMet=referenceMet,leader=budget.leader(plan,gains),
		recommendations=recommendations,marginal=budget.marginal(plan,gains,recommendations)}
end

-- General offline budget protocol. Unknown prices must be explicit and
-- omitted, not zero or converted from another currency.
local function bridgeBudgetRequestValid(request)
	local function integer(v,lo,hi)
		return type(v)=="number" and v>=lo and v<=hi and v%1==0
	end
	if not bridgeExactFields(request,{version=true,kind=true,id=true,league=true,expectedLevel=true,maxChaos=true,offers=true})
		or request.kind~="budget" or request.version~=1 or not integer(request.expectedLevel,1,100)
		or type(request.id)~="string" or #request.id<1 or #request.id>64 or not request.id:match("^[A-Za-z0-9_-]+$")
		or type(request.league)~="string" or #request.league<1 or #request.league>100
		or not integer(request.maxChaos,1,10000) or not bridgeArraySize(request.offers,1,3)
		or (getmetatable(request.offers) and getmetatable(request.offers).__jsontype=="object") then return false end
	local budget=require("Modules.AIBudget")
	for _,offer in ipairs(request.offers) do
		if type(offer)~="table" then return false end
		local fields={id=true,slot=true,currency=true,itemText=true}
		if offer.currency=="chaos" then fields.amount=true
		elseif offer.currency~="unknown" then return false end
		if not bridgeExactFields(offer,fields) or type(offer.id)~="string" or not offer.id:match("^[A-Za-z0-9_-]+$")
			or type(offer.itemText)~="string" or #offer.itemText<1 or #offer.itemText>4096 or offer.itemText:find("%z") then return false end
		if offer.currency=="chaos" then
			local units=budget.units(offer.amount)
			if not units or units<=0 then return false end
		end
	end
	return budget.plan(request.maxChaos,request.offers)~=nil
end

-- Budget-only whole-request extension. Record selected saved-state objects
-- and bounded shallow fields, not arbitrary engine graphs or immutable data.
-- Nothing is serialized or written back to the character.
local function bridgeBudgetPreservationSnapshot(build)
	local snapshot=bridgeGemPreservationSnapshot(build)
	local visited={}
	local function capture(category,object,depth)
		if type(object)~="table" then return end
		local objects=snapshot.objects[category]
		if not objects then objects={}; snapshot.objects[category]=objects end
		visited[category]=visited[category] or {}
		local seen=visited[category]
		if seen[object] and seen[object]>=depth then return end
		seen[object]=depth
		local fields={}
		objects[object]=fields
		for key,value in pairs(object) do
			fields[key]=value
			if depth>0 and type(value)=="table" then capture(category,value,depth-1) end
		end
	end
	local function root(category,owner,key,depth)
		local value=owner[key]
		snapshot[category]["budgetAudit:"..key]=value
		capture(category,value,depth)
	end
	local tree=build.treeTab
	root("tree",tree,"specList",0)
	snapshot.tree["budgetAudit:activeSpec"]=tree.activeSpec
	snapshot.tree["budgetAudit:activeCompareSpec"]=tree.activeCompareSpec
	snapshot.tree["budgetAudit:isComparing"]=tree.isComparing
	for _,spec in pairs(tree.specList or {}) do
		capture("tree",spec,0)
		for _,key in ipairs({"allocNodes","nodes","subGraphs","allocSubgraphNodes","allocExtendedNodes"}) do
			capture("tree",spec[key],0)
		end
		for _,node in pairs(spec.nodes or {}) do
			-- Shallow node fields and path containers; static mod databases
			-- remain shared and are not traversed.
			capture("tree",node,0)
			for _,key in ipairs({"path","depends","linked","intuitiveLeapLikesAffecting"}) do
				capture("paths",node[key],0)
			end
		end
		for _,key in ipairs({"masterySelections","jewels","hashOverrides","allocatedMasteryTypes","allocatedTattooTypes","ignoredNodes"}) do
			capture("selections",spec[key],0)
		end
	end
	local items=build.itemsTab
	root("equipment",items,"slots",0)
	for _,control in pairs(items.slots or {}) do
		-- Slot identity is captured by the map; do not traverse UI controls.
		capture("equipment",control,0)
	end
	for _,item in pairs(items.items or {}) do
		for _,key in ipairs({"requirements","weaponData","armourData","enchantModLines","implicitModLines",
			"explicitModLines","scourgeModLines","crucibleModLines","classRequirementModLines"}) do
			capture("equipment",item[key],1)
		end
	end
	local tab=build.calcsTab
	root("calculation",tab,"input",1)
	root("calculation",tab,"miscCalculator",0)
	local misc=tab.miscCalculator
	if misc then capture("calculation",misc[2],1) end
	for _,key in ipairs({"mainEnv","calcsEnv"}) do
		local env=tab[key]
		if env and env.player then
			capture("calculation",env.player.output,1)
			capture("calculation",env.player.itemList,0)
		end
	end
	snapshot.calculation["budgetAudit:modFlag"]=build.modFlag
	return snapshot
end

local function bridgeBuildBudgetReport(build,output,request,report)
	assert(build.characterLevel==request.expectedLevel,"budget request character level mismatch")
	local result,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
		return bridgeBudgetAllocation(build,output,request.maxChaos,request.offers,nil,true)
	end)
	assert(result and audit.categories==7 and audit.unchanged==1,"budget preservation or calculation unavailable")
	local function array() return setmetatable({},{__jsontype="array"}) end
	local baseline=bridgeSnapshot(output)
	baseline.CharacterLevel=build.characterLevel
	baseline.AIBudgetPreservationCategories=audit.categories
	baseline.AIBudgetPreservationMet=audit.unchanged
	baseline.AIBudgetReferenceMet=result.referenceMet
	report.baseline=baseline
	report.maxChaos=request.maxChaos
	report.best=result.recommendations.best
	report.allocations=array()
	local keys={"CombinedDPS","TotalEHP","Life","Mana","LifeUnreserved","ManaUnreserved",
		"AttributeRequirementsMet","ElementalResistanceCapsMet","MainSkillManaAffordable","AISocketRequirementsMet",
		"AICombinationMainSkillMet","AIBudgetItemsMet","AIBudgetSkillsMet","AIGemResourceStatus",
		"AIBudgetPreservationMet","AIBudgetAffordable","AIBudgetReferenceMet","AIBudgetScoreKnown",
		"AIBudgetWeightedGain","AIBudgetValidationStatus","AIBudgetCompatibilityMet","AIBudgetResourceMet",
		"AIGemResourceActivationMet","AIGemResourceReservationMet","AIGemResourceLifeBurstMargin",
		"AIResourceManaComplete","AIResourceLifeComplete","AIResourceSkillCount","AIResourceCalculatedCount",
		"AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin"}
	for _,row in ipairs(result.recommendations.rows) do
		local candidate=result.rows[row.id]
		local entry={id=row.id,rank=row.rank,classification=row.classification,validation=row.validation,
			eligible=row.eligible,marketConfirmed=0,cost=row.cost,remaining=row.remaining,gain=row.gain,perChaos=row.perChaos}
		if candidate then
			entry.stats={}
			for _,key in ipairs(keys) do entry.stats[key]=bridgeRecoveryNumber(candidate.stats[key]) end
		end
		report.allocations[#report.allocations+1]=entry
	end
	report.marginal=array()
	for _,edge in ipairs(result.marginal.edges) do report.marginal[#report.marginal+1]=edge end
	report.rawFrontier=array()
	for _,row in ipairs(result.marginal.rawFrontier) do report.rawFrontier[#report.rawFrontier+1]=row.id end
	report.validatedFrontier=array()
	for _,row in ipairs(result.marginal.validatedFrontier) do report.validatedFrontier[#report.validatedFrontier+1]=row.id end
end

-- Guard baseline access, validation, native calculation and report assembly.
-- Publish no partially assembled success payload on any failure.
local function bridgeProcessBudgetRequest(build,request,report)
	local payload,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
		if not bridgeBudgetRequestValid(request) then return nil,1 end
		if build.characterLevel~=request.expectedLevel then return nil,12 end
		local _,output=build.calcsTab:GetMiscCalculator()
		if type(output)~="table" or type(output.Life)~="number" then return nil,2 end
		local result={}
		bridgeBuildBudgetReport(build,output,request,result)
		return result
	end,bridgeBudgetPreservationSnapshot)
	if not payload or audit.categories~=7 or audit.unchanged~=1 then return nil,reason,audit end
	payload.baseline.AIBudgetPreservationCategories=audit.categories
	payload.baseline.AIBudgetPreservationMet=audit.unchanged
	for key,value in pairs(payload) do report[key]=value end
	return true,nil,audit
end

-- Explicit bounded offline candidate batch. No tree edits or trade calls.
local function bridgePassiveRequestValid(request)
	local function array(rows, low, high)
		if not bridgeArraySize(rows, low, high) then return false end
		local mt = getmetatable(rows)
		return not mt or mt.__jsontype ~= "object"
	end
	local function integer(v, low, high)
		return type(v) == "number" and v >= low and v <= high and v % 1 == 0
	end
	if not bridgeExactFields(request, {version = true, kind = true, id = true, league = true,
		expectedLevel = true, expectedPointsUsed = true, confirmedFree = true, refundBudget = true, candidates = true})
		or request.version ~= 1 or request.kind ~= "passive"
		or type(request.id) ~= "string" or #request.id < 1 or #request.id > 64 or not request.id:match("^[%w_-]+$")
		or type(request.league) ~= "string" or #request.league < 1 or #request.league > 100
		or not integer(request.expectedLevel, 1, 100) or not integer(request.expectedPointsUsed, 0, 300)
		or not integer(request.confirmedFree, 0, 6) or not integer(request.refundBudget, 0, 6)
		or not array(request.candidates, 1, 4) then return false end
	local seen = { reference = true }
	for _, row in ipairs(request.candidates) do
		if not bridgeExactFields(row, {id = true, add = true, remove = true})
			or type(row.id) ~= "string" or #row.id < 1 or #row.id > 64 or not row.id:match("^[%w_-]+$")
			or seen[row.id] or not array(row.add, 0, 6) or not array(row.remove, 0, 6)
			or #row.add + #row.remove < 1 or #row.add + #row.remove > 6 then return false end
		seen[row.id] = true
		local nodes = {}
		for _, ids in ipairs({row.add, row.remove}) do
			for _, id in ipairs(ids) do
				if not integer(id, 1, 2147483647) or nodes[id] then return false end
				nodes[id] = true
			end
		end
	end
	return true
end

local function bridgePassiveBaselineValid(request, level, used, ceiling)
	return level == request.expectedLevel and used == request.expectedPointsUsed
		and type(ceiling) == "number" and ceiling >= used and ceiling <= 300
		and ceiling % 1 == 0 and request.confirmedFree <= ceiling - used
end

local function bridgeProcessPassiveRequest(build, output, request, report)
	local used = build.spec:CountAllocNodes()
	local ceiling = build:GetAIPassivePointCeiling()
	assert(bridgePassiveBaselineValid(request, build.characterLevel, used, ceiling), "passive request baseline or budget mismatch")
	local original = bridgePassivePreservationSnapshot(build)
	local previous = build.calcsTab.mainEnv.player
	local reference = {id = "reference", nativeOutput = output,
		stats = bridgePassiveSnapshot(build, output, {effectiveItems = previous.itemList,
			mainSkill = previous.mainSkill, activeSkills = previous.activeSkillList}, {}),
		points = {pointsAdded = 0, refundsRequired = 0}}
	local same = bridgePassivePreservationCompare(original, bridgePassivePreservationSnapshot(build))
	assert(same, "passive reference state changed")
	local evaluated, rejected = {}, {}
	for _, row in ipairs(request.candidates) do
		local candidate, reason = bridgeEvaluatePassive(build, row.add, row.remove, request.confirmedFree, request.refundBudget)
		-- Stop the entire batch if the preservation guard fails.
		assert(reason ~= 16, "passive candidate state changed")
		if candidate then
			candidate.id = row.id
			t_insert(evaluated, candidate)
		else
			t_insert(rejected, {id = row.id, status = "rejected", reason = "passive unavailable",
				code = type(reason) == "number" and reason or 99})
		end
	end
	local ranked = bridgeRankPassives(output, reference, evaluated)
	local unchanged, categories = bridgePassivePreservationCompare(original, bridgePassivePreservationSnapshot(build))
	assert(unchanged and categories == 7, "passive batch state changed")
	local baseline = bridgeSnapshot(output)
	baseline.CharacterLevel = build.characterLevel
	baseline.AIPassivePointsUsed = used
	baseline.AIPassivePointCeiling = ceiling
	baseline.AIPassivePreservationCategories = categories
	report.baseline = baseline
	report.candidates = setmetatable({}, {__jsontype = "array"})
	for _, row in ipairs(ranked) do
		t_insert(report.candidates, {id = row.id, status = "evaluated", score = row.score, stats = row.stats,
			pointsAdded = row.points.pointsAdded, refundsRequired = row.points.refundsRequired,
			pointsAfter = used + row.points.pointsAdded - row.points.refundsRequired})
	end
	for _, row in ipairs(rejected) do t_insert(report.candidates, row) end
end

-- Bounded offline gem protocol. All coordinates are one-based saved-group
-- indices; canonical IDs and expected base level/quality guard stale targets.
local function bridgeGemRequestValid(request)
	local function integer(v,lo,hi)
		return type(v) == "number" and v >= lo and v <= hi and v % 1 == 0
	end
	local function id(v)
		return type(v) == "string" and #v >= 1 and #v <= 64 and v:match("^[A-Za-z0-9_-]+$")
	end
	local function gemId(v)
		return type(v) == "string" and #v <= 160 and v:match("^Metadata/Items/Gems/[A-Za-z0-9_]+$")
	end
	local function array(v,lo,hi)
		return bridgeArraySize(v,lo,hi) and (not getmetatable(v) or getmetatable(v).__jsontype ~= "object")
	end
	if not bridgeExactFields(request,{version=true,kind=true,id=true,league=true,expectedLevel=true,candidates=true})
		or request.version ~= 1 or request.kind ~= "gem" or not id(request.id)
		or type(request.league) ~= "string" or #request.league < 1 or #request.league > 100
		or not integer(request.expectedLevel,1,100) or not array(request.candidates,1,4) then return false end
	local seen = {reference=true}
	for _,row in ipairs(request.candidates) do
		if not bridgeExactFields(row,{id=true,groupIndex=true,changes=true}) or not id(row.id) or seen[row.id]
			or not integer(row.groupIndex,1,100) or not array(row.changes,1,3) then return false end
		seen[row.id] = true
		local targets = {}
		for _,change in ipairs(row.changes) do
			if not bridgeExactFields(change,{gemIndex=true,expectedGemId=true,expectedLevel=true,expectedQuality=true,
				gemId=true,level=true,quality=true}) or not integer(change.gemIndex,1,100) or targets[change.gemIndex]
				or not gemId(change.expectedGemId) or not gemId(change.gemId)
				or not integer(change.expectedLevel,1,100) or not integer(change.expectedQuality,0,100)
				or not integer(change.level,1,41) or not integer(change.quality,0,23) then return false end
			targets[change.gemIndex] = true
			if change.expectedGemId == change.gemId and change.expectedLevel == change.level
				and change.expectedQuality == change.quality then return false end
		end
	end
	return true
end

local function bridgeProcessGemRequest(build, output, request, report)
	assert(build.characterLevel == request.expectedLevel,"gem request character level mismatch")
	local reference,reason,audit = bridgeGemReference(build)
	assert(reference and audit.unchanged == 1 and audit.categories == 7,"gem reference unavailable")
	-- Establish that the detached reference actually matches the current
	-- native calculator, rather than merely comparing candidates to itself.
	for _,key in ipairs({"CombinedDPS","TotalEHP","Life","LifeUnreserved","Mana","ManaUnreserved",
		"Str","Dex","Int","FireResist","ColdResist","LightningResist","ChaosResist","ManaCost"}) do
		local a,b = bridgeRecoveryNumber(output[key]),bridgeRecoveryNumber(reference.nativeOutput[key])
		assert(a ~= nil and b ~= nil and math.abs(a-b) <= 1e-6*math.max(1,math.abs(a),math.abs(b)),
			"gem reference statistics mismatch")
	end
	local evaluated,rejected = {},{}
	local groups = build.skillsTab.socketGroupList
	for _,row in ipairs(request.candidates) do
		local group = groups[row.groupIndex]
		local changes,stale = {},false
		for _,change in ipairs(row.changes) do
			local gem = group and group.gemList[change.gemIndex]
			if not gem or gem.gemId ~= change.expectedGemId or gem.level ~= change.expectedLevel
				or gem.quality ~= change.expectedQuality then stale = true end
			changes[#changes+1] = {gemIndex=change.gemIndex,expectedGemId=change.expectedGemId,
				gemId=change.gemId,level=change.level,quality=change.quality}
		end
		local candidate,code,candidateAudit
		if stale then
			candidate,code,candidateAudit = bridgeGuardGemEvaluation(build,reference.expected,function() return nil,12 end)
		else
			candidate,code,candidateAudit = bridgeEvaluateGem(build,reference,row.id,row.groupIndex,changes)
		end
		assert(candidateAudit and candidateAudit.unchanged == 1 and candidateAudit.categories == 7
			and code ~= 20 and code ~= 22,"gem candidate preservation unverified")
		if candidate then
			assert(candidate.changes == #changes,"gem change accounting mismatch")
			t_insert(evaluated,candidate)
		else
			t_insert(rejected,{id=row.id,status="rejected",reason="gem unavailable",code=code or 99,
				preservationCategories=candidateAudit.categories})
		end
	end
	local ranked,rankReason,rankAudit = bridgeRankPreservedGems(build,reference,evaluated)
	assert(ranked and rankAudit.unchanged == 1 and rankAudit.categories == 7,"gem batch preservation unverified")
	report.baseline = bridgeSnapshot(reference.nativeOutput)
	report.baseline.CharacterLevel = build.characterLevel
	report.baseline.AIGemPreservationCategories = rankAudit.categories
	report.candidates = setmetatable({}, {__jsontype="array"})
	for _,row in ipairs(ranked) do
		t_insert(report.candidates,{id=row.id,status="evaluated",score=row.score,stats=row.stats,changes=row.changes})
	end
	for _,row in ipairs(rejected) do t_insert(report.candidates,row) end
end

-- Offline reservation requests accept only explicit socketed aura edits
-- and one optional scoped integer efficiency sensitivity per candidate.
local function bridgeReservationRequestValid(request)
	local function integer(v,lo,hi)
		return type(v) == "number" and v >= lo and v <= hi and v % 1 == 0
	end
	local function id(v)
		return type(v) == "string" and #v >= 1 and #v <= 64 and v:match("^[A-Za-z0-9_-]+$")
	end
	local function gemId(v)
		return type(v) == "string" and #v <= 160 and v:match("^Metadata/Items/Gems/[A-Za-z0-9_]+$")
	end
	local function array(v,lo,hi)
		return bridgeArraySize(v,lo,hi) and (not getmetatable(v) or getmetatable(v).__jsontype ~= "object")
	end
	if not bridgeExactFields(request,{version=true,kind=true,id=true,league=true,expectedLevel=true,candidates=true})
		or request.version ~= 1 or request.kind ~= "reservation" or not id(request.id)
		or type(request.league) ~= "string" or #request.league < 1 or #request.league > 100
		or not integer(request.expectedLevel,1,100) or not array(request.candidates,1,4) then return false end
	local seen = {reference=true}
	for _,row in ipairs(request.candidates) do
		if type(row) ~= "table" then return false end
		local has = row.efficiency ~= nil
		local fields = {id=true,changes=true}
		if has then fields.efficiency = true end
		if not bridgeExactFields(row,fields) or not id(row.id) or seen[row.id]
			or not array(row.changes,has and 0 or 1,4) then return false end
		seen[row.id] = true
		if has then
			local e = row.efficiency
			if not bridgeExactFields(e,{scope=true,delta=true})
				or (e.scope ~= "All" and e.scope ~= "Life" and e.scope ~= "Mana")
				or not integer(e.delta,-50,100) or e.delta == 0 then return false end
		end
		local targets = {}
		for _,c in ipairs(row.changes) do
			if not bridgeExactFields(c,{groupIndex=true,gemIndex=true,expectedGemId=true,expectedLevel=true,
				expectedQuality=true,gemId=true,level=true,quality=true})
				or not integer(c.groupIndex,1,100) or not integer(c.gemIndex,1,100)
				or not gemId(c.expectedGemId) or not gemId(c.gemId)
				or not integer(c.expectedLevel,1,100) or not integer(c.expectedQuality,0,100)
				or not integer(c.level,1,41) or not integer(c.quality,0,23) then return false end
			local key = c.groupIndex..":"..c.gemIndex
			if targets[key] then return false end
			targets[key] = true
			if c.expectedGemId == c.gemId and c.expectedLevel == c.level and c.expectedQuality == c.quality then return false end
		end
	end
	return true
end

local function bridgeProcessReservationRequest(build,output,request,report)
	assert(build.characterLevel == request.expectedLevel,"reservation request character level mismatch")
	local calcs = build.calcsTab.calcs
	local reference,reason,audit = bridgeEvaluateReservation(build,nil,function() return calcs.getAIReservationBaseline(build) end)
	assert(reference and audit.unchanged == 1 and audit.categories == 7,"reservation reference unavailable")
	reference.id = "reference"
	for _,key in ipairs({"CombinedDPS","TotalEHP","Life","LifeUnreserved","LifeReserved","Mana","ManaUnreserved","ManaReserved",
		"Str","Dex","Int","FireResist","ColdResist","LightningResist","ChaosResist","ManaCost"}) do
		local a,b = bridgeRecoveryNumber(output[key]),bridgeRecoveryNumber(reference.nativeOutput[key])
		assert(a ~= nil and b ~= nil and math.abs(a-b) <= 1e-6*math.max(1,math.abs(a),math.abs(b)),"reservation reference mismatch")
	end
	local evaluated,rejected = {},{}
	for _,row in ipairs(request.candidates) do
		local changes,stale = {},false
		for _,c in ipairs(row.changes) do
			local group = build.skillsTab.socketGroupList[c.groupIndex]
			local gem = group and group.gemList[c.gemIndex]
			if not gem or gem.gemId ~= c.expectedGemId or gem.level ~= c.expectedLevel or gem.quality ~= c.expectedQuality then stale = true end
			changes[#changes+1] = {groupIndex=c.groupIndex,gemIndex=c.gemIndex,expectedGemId=c.expectedGemId,
				gemId=c.gemId,level=c.level,quality=c.quality}
		end
		local candidate,code,ca
		if stale then
			candidate,code,ca = bridgeGuardGemEvaluation(build,reference.expected,function() return nil,12 end)
		else
			candidate,code,ca = bridgeEvaluateReservation(build,reference,function()
				local e = row.efficiency
				if #changes == 0 then return calcs.getAIReservationEfficiencyOutput(build,e.scope,e.delta) end
				if #changes == 1 and not e then
					local c = changes[1]
					return calcs.getAIAuraChangeOutput(build,c.groupIndex,c.gemIndex,c.expectedGemId,c.gemId,c.level,c.quality)
				end
				return calcs.getAIAuraCombinationOutput(build,changes,e and e.scope,e and e.delta)
			end)
		end
		assert(ca and ca.unchanged == 1 and ca.categories == 7 and code ~= 20 and code ~= 22,"reservation candidate preservation unverified")
		if candidate then
			assert(candidate.changes == #changes and candidate.hypothetical == (row.efficiency and 1 or 0),"reservation change accounting mismatch")
			candidate.id = row.id
			t_insert(evaluated,candidate)
		else
			t_insert(rejected,{id=row.id,status="rejected",reason="reservation unavailable",code=code or 99,preservationCategories=ca.categories})
		end
	end
	local ranked,rr,ra = bridgeRankPreservedReservations(build,reference,evaluated)
	assert(ranked and ra.unchanged == 1 and ra.categories == 7,"reservation batch preservation unverified")
	report.baseline = bridgeSnapshot(reference.nativeOutput)
	report.baseline.CharacterLevel = build.characterLevel
	report.baseline.AIReservationPreservationCategories = ra.categories
	for _,pool in ipairs({"Life","Mana"}) do
		local v = bridgeRecoveryNumber(reference.nativeOutput[pool.."Reserved"])
		if v ~= nil then report.baseline[pool.."Reserved"] = v end
	end
	report.candidates = setmetatable({}, {__jsontype="array"})
	for _,row in ipairs(ranked) do
		local stats = row.stats
		for _,pool in ipairs({"Life","Mana"}) do
			local v = bridgeRecoveryNumber(row.nativeOutput[pool.."Reserved"])
			if v ~= nil then stats[pool.."Reserved"] = v end
			local a = row.accounting and row.accounting[pool]
			if a then
				for _,key in ipairs({"max","nativeRawReserved","nativeUnreserved","nativeReserved","poolKnown","accountingMet","contributionsMet","overreserved"}) do
					local v = bridgeRecoveryNumber(a[key])
					if v ~= nil then stats["AIReservation"..pool..key:sub(1,1):upper()..key:sub(2)] = v end
				end
			end
		end
		t_insert(report.candidates,{id=row.id,status="evaluated",score=row.score,stats=stats,changes=row.reservationChanges})
	end
	for _,row in ipairs(rejected) do t_insert(report.candidates,row) end
end

-- Keep progression fixtures out of the legacy calculation callback: Lua 5.1
-- has a hard limit of 60 upvalues per function. Dispatch with explicit arguments.
-- Include the contents and identities of any existing node-local
-- generated-skill lists, in addition to the extended saved-state guard.
function TradeQueryClass.AIProgressionPreservationSnapshot(target)
	local snapshot = bridgeBudgetPreservationSnapshot(target)
	local objects = snapshot.objects.tree
	local function capture(object)
		if type(object) ~= "table" then return end
		local fields = {}
		for key,value in pairs(object) do fields[key] = value end
		objects[object] = fields
	end
	for _,spec in pairs(target.treeTab.specList or {}) do
		for _,node in pairs(spec.nodes or {}) do
			local grants = node.grantedSkills
			if type(grants) == "table" then
				capture(grants)
				for _,skill in pairs(grants) do capture(skill) end
			end
		end
	end
	return snapshot
end

-- Current-level, independent equipment alternatives. Accept only the narrow
-- calculation projection of listing evidence; never claim market provenance.
-- Production transport and approval consumption are separate boundaries.
function TradeQueryClass:AIEvaluateTradeEquipment(build,slot,expectedLevel,maxLevel,maxChaos,candidates)
	local budget = require("Modules.AIBudget")
	local progression = require("Modules.AIProgression")
	local snapshot = self.AIProgressionPreservationSnapshot
	local function integer(v,lo,hi)
		return type(v) == "number" and v >= lo and v <= hi and v % 1 == 0
	end
	local function array() return setmetatable({},{__jsontype="array"}) end
	local payload,reason,audit = bridgeGuardGemEvaluation(build,nil,function()
		if type(slot) ~= "string" or not bridgeSlots[slot]
			or not integer(expectedLevel,1,100) or build.characterLevel ~= expectedLevel
			or not integer(maxLevel,1,expectedLevel) or not integer(maxChaos,1,10)
			or not bridgeArraySize(candidates,0,10) then return nil,12 end
		local tab = build.itemsTab
		-- Initial scope excludes swap weapons and all equipped unique/relic slots.
		if slot == "Weapon 2" and tab.activeItemSet.useSecondWeaponSet then return nil,31 end
		local control = tab.slots[slot]
		local original = control and tab.items[control.selItemId]
		if not original or not original.base or original.isUnique
			or original.rarity == "UNIQUE" or original.rarity == "RELIC" then return nil,31 end
		local seen = {}
		for _,entry in ipairs(candidates) do
			if not bridgeExactFields(entry,{id=true,itemText=true,amount=true})
				or type(entry.id) ~= "string" or #entry.id < 1 or #entry.id > 64
				or not entry.id:match("^[%w_-]+$") or (entry.id == "reference" or entry.id == "current") or seen[entry.id]
				or type(entry.itemText) ~= "string" or #entry.itemText < 1 or #entry.itemText > 4096
				or entry.itemText:find("%z")
				or budget.individual(maxChaos,entry.amount,"chaos").AIBudgetAffordable ~= 1 then return nil,13 end
			seen[entry.id] = true
		end
		local expected = snapshot(build)
		local reference,why,refAudit = bridgeGuardGemEvaluation(build,expected,function()
			local _,base = build.calcsTab:GetMiscCalculator()
			local out,native,override = build.calcsTab.calcs.getAIProgressionLevelOutput(build,expectedLevel)
			if not out or type(base) ~= "table" then return nil,32 end
			local score = bridgePassiveScore(base,out)
			local match = progression.reference(base,out,score)
			if match.AIProgressionReferenceMet ~= 1 or native.effectiveItems[slot] ~= original then return nil,32 end
			local row = bridgeGemRankSnapshot(build,out,native,override,native)
			row.native,row.score = native,score
			return row
		end,snapshot)
		if not reference or refAudit.categories ~= 7 or refAudit.unchanged ~= 1 then return nil,why or 20 end
		local function metrics(output)
			local stats = {}
			for _,key in ipairs({"CombinedDPS","TotalEHP","Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved"}) do
				stats[key] = bridgeRecoveryNumber(output[key])
				if stats[key] == nil then return nil end
			end
			return stats
		end
		local baseStats = metrics(reference.nativeOutput)
		if not baseStats then return nil,34 end
		local referenceCompatibility = bridgeGemRankCompatibility(reference.stats)
		local referenceResources = bridgeGemResourceStatus(reference.stats)
		local refCount = reference.stats.AIResourceSkillCount
		local refCoverage = type(refCount) == "number" and refCount > 0
			and reference.stats.AIResourceCalculatedCount == refCount and 1 or -1
		local referenceGate = budget.allEvidence({compat=referenceCompatibility,resources=referenceResources,
			coverage=refCoverage},{"compat","resources","coverage"})
		local result = {reference=baseStats,rows=array(),preservation=7,
			referenceCompatibility=referenceCompatibility,referenceResources=referenceResources,
			referenceCoverage=refCoverage,referenceGate=referenceGate,referenceSkillCount=refCount}
		local rawOriginal = original:BuildRaw()
		for _,entry in ipairs(candidates) do
			local row,code,rowAudit = bridgeGuardGemEvaluation(build,expected,function()
				local item = new("Item"):Item(entry.itemText)
				if not item or not item.base or item.corrupted or item.mirrored then return nil,33 end
				local replacement = {[slot]=item}
				local sockets = {[slot]=(entry.itemText:match("^Sockets:") or entry.itemText:match("\nSockets:")) ~= nil}
				local candidate = bridgeEvaluateCombination(build,reference.nativeOutput,replacement,sockets,entry.amount,nil,true,expectedLevel)
				if not candidate then return nil,34 end
				local native = candidate.budgetNative
				if not native or native.playerLevel ~= expectedLevel
					or native.enemyLevel ~= reference.native.enemyLevel or native.extraPoints ~= reference.native.extraPoints
					or native.effectiveItems[slot] ~= item or native.skillGroups == build.skillsTab.socketGroupList
					or not native.override or native.override.aiSkillGroups ~= native.skillGroups then return nil,35 end
				for other,old in pairs(reference.native.effectiveItems) do
					if other ~= slot and native.effectiveItems[other] ~= old then return nil,35 end
				end
				for other,effective in pairs(native.effectiveItems) do
					if other ~= slot and reference.native.effectiveItems[other] ~= effective then return nil,35 end
				end
				local stats = metrics(candidate.nativeOutput)
				local score = bridgePassiveScore(reference.nativeOutput,candidate.nativeOutput)
				if not stats or score == nil then return nil,34 end
				local required = item.requirements and item.requirements.level
				local declared = tonumber(entry.itemText:match("\nLevelReq: (%d+)")
					or entry.itemText:match("\nRequires Level: (%d+)") or entry.itemText:match("\nLevel: (%d+)"))
				local levelGate = progression.equipmentLevel(item,maxLevel,declared ~= nil and declared == required)
				bridgeBudgetCompatibility(build,candidate,replacement,reference)
				local v = candidate.stats
				local compatibility = budget.allEvidence(v,{"AttributeRequirementsMet","ElementalResistanceCapsMet",
					"MainSkillManaAffordable","AISocketRequirementsMet","AICombinationMainSkillMet",
					"AIBudgetItemsMet","AIBudgetSkillsMet","AIBudgetSupportsMet","AIBudgetActiveSkillsMet","AIBudgetTriggersMet"})
				local resources = bridgeGemResourceStatus(v)
				local coverage = -1
				if type(refCount) == "number" and refCount > 0 and type(v.AIResourceSkillCount) == "number"
					and type(v.AIResourceCalculatedCount) == "number" then
					coverage = v.AIResourceSkillCount == refCount and v.AIResourceCalculatedCount == refCount and 1 or 0
				end
				local gate = budget.allEvidence({reference=referenceGate,level=levelGate,compat=compatibility,
					resources=resources,coverage=coverage},{"reference","level","compat","resources","coverage"})
				local evidence = {}
				for _,key in ipairs({"AttributeRequirementsMet","ElementalResistanceCapsMet","MainSkillManaAffordable",
					"AISocketRequirementsMet","AICombinationMainSkillMet","AIBudgetItemsMet","AIBudgetSkillsMet",
					"AIBudgetSupportsMet","AIBudgetActiveSkillsMet","AIBudgetTriggersMet","AIResourceSkillCount",
					"AIResourceCalculatedCount","AIResourceManaComplete","AIResourceLifeComplete",
					"AIGemResourceActivationMet","AIGemResourceReservationMet","AIGemResourceLifeBurstMargin",
					"AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin",
					"Str","Dex","Int","ReqStr","ReqDex","ReqInt","FireResist","ColdResist","LightningResist","ChaosResist",
					"MissingFireResist","MissingColdResist","MissingLightningResist","MissingChaosResist"}) do
					evidence[key] = bridgeRecoveryNumber(v[key])
				end
				-- Gate is technical evidence only, not purchase eligibility.
				return {id=entry.id,available=1,score=score,stats=stats,levelGate=levelGate,
					compatibility=compatibility,resources=resources,coverage=coverage,gate=gate,evidence=evidence,
					requiredLevel=bridgeRecoveryNumber(required),sameItem=item:BuildRaw()==rawOriginal and 1 or 0,
					marketConfirmed=0,recommendationEligible=0}
			end,snapshot)
			if rowAudit.categories ~= 7 or rowAudit.unchanged ~= 1 or not row and code == 21 then return nil,code or 20 end
			row = row or {id=entry.id,available=0,reason=code or 99,gate=-1,marketConfirmed=0,recommendationEligible=0}
			row.preservation = rowAudit.categories
			result.rows[#result.rows+1] = row
		end
		-- Each listing is an alternative for the same slot, not a subset of
		-- purchases. Build singleton scenarios and reuse the established
		-- exact accounting and recommendation ordering without its 3-item
		-- combination enumeration limit.
		local plan = {limit=maxChaos,plans={},excluded={}}
		local rankRows = {}
		for i,row in ipairs(result.rows) do
			local entry = candidates[i]
			local account = budget.account(maxChaos,{{amount=entry.amount}})
			if not account or not account.affordable then return nil,36 end
			plan.plans[#plan.plans+1] = {id=row.id,totalChaos=account.totalChaos,
				totalUnits=account.totalUnits,remainingChaos=account.remainingChaos}
			local v = {}
			for key,value in pairs(row.evidence or {}) do v[key] = value end
			v.AIBudgetWeightedGain = row.score
			v.AIBudgetScoreKnown = row.available == 1 and 1 or 0
			v.AIGemResourceStatus = row.resources
			v.AIBudgetPreservationMet = row.preservation == 7 and 1 or 0
			v.AIBudgetAffordable = 1
			-- Carry the stricter level, full skill coverage and reference
			-- gates into the existing budget validation, never bypass them.
			v.AIBudgetReferenceMet = budget.allEvidence({reference=referenceGate,gate=row.gate},
				{"reference","gate"})
			v.AIBudgetValidationStatus = budget.validation(v).AIBudgetValidationStatus
			rankRows[row.id] = {stats=v,amount=account.totalChaos}
		end
		local ranking = budget.recommend(plan,rankRows,referenceGate)
		local bestValue
		for _,ranked in ipairs(ranking.rows) do
			ranked.scenarioEligible = ranked.eligible
			ranked.eligible = nil
			ranked.recommendationEligible = 0
			if ranked.scenarioEligible == 1 then
				if not bestValue or ranked.perChaos > bestValue.perChaos
					or (ranked.perChaos == bestValue.perChaos and (ranked.gain > bestValue.gain
						or (ranked.gain == bestValue.gain and (ranked.cost < bestValue.cost
							or (ranked.cost == bestValue.cost and ranked.id < bestValue.id))))) then
					bestValue = ranked
				end
			end
		end
		result.ranking = ranking
		result.bestPerformance = ranking.best
		result.bestValue = bestValue and bestValue.id or "current"
		return result
	end,snapshot)
	if not payload or audit.categories ~= 7 or audit.unchanged ~= 1 then return nil,reason or 20 end
	return payload
end

-- A small native fixture exercises the actual adapter at the saved level.
-- Copies of equipped items are synthetic, not observed listings or offers.
function TradeQueryClass:RunAITradeEquipmentFixture(build,request,report)
	local snapshot = self.AIProgressionPreservationSnapshot
	local payload,reason,audit = bridgeGuardGemEvaluation(build,nil,function()
		local tab = build.itemsTab
		local control = tab.slots.Amulet
		local original = control and tab.items[control.selItemId]
		if not original or original.rarity ~= "RARE" then return nil,31 end
		local raw = original:BuildRaw()
		local level = build.characterLevel
		local high,count = raw:gsub("\nLevelReq: [^\n\r]+","\nLevelReq: "..(level+1))
		if count ~= 1 or level >= 100 then return nil,32 end
		local rows = {{id="same",itemText=raw,amount=1},
			{id="enhanced",itemText=raw.."\n+100 to maximum Life",amount=1},
			{id="locked",itemText=high,amount=1}}
		local rankingFixture = request.id == "jug-trade-ranking-20261203-01"
		local compatibilityFixture = rankingFixture or request.id == "jug-trade-compatibility-20261203-01"
		if compatibilityFixture then
			rows[#rows+1] = {id="incompatible",amount=1,itemText=table.concat({
				"Rarity: RARE","AI Compatibility Amulet","Amber Amulet","--------",
				"Item Level: 75","--------","Requires Level: 60","--------",
				"+100 to maximum Life","+100 to Strength"},"\n")}
			rows[#rows+1] = {id="resource_stress",amount=1,
				itemText=raw.."\n1000% increased Mana Cost of Skills"}
		end
		if rankingFixture then
			rows[2].amount = 0.4
			rows[4].amount = 0.1
			rows[#rows+1] = {id="larger",itemText=raw.."\n+200 to maximum Life",amount=8}
		end
		local result,why = self:AIEvaluateTradeEquipment(build,"Amulet",level,level,10,rows)
		if not result then return nil,why end
		local stats = {}
		-- The detached baseline is authoritative for these fixture metrics.
		for key,value in pairs(result.reference) do stats[key] = value end
		stats.CharacterLevel = level
		local checks,passed = 0,0
		local function check(value)
			checks = checks+1
			if value then passed=passed+1 end
		end
		check(#result.rows == #rows and result.preservation == 7)
		if compatibilityFixture then
			stats.AITradeEquipmentReferenceGate = result.referenceGate
			stats.AITradeEquipmentReferenceCompatibility = result.referenceCompatibility
			stats.AITradeEquipmentReferenceResources = result.referenceResources
			stats.AITradeEquipmentReferenceCoverage = result.referenceCoverage
			stats.AITradeEquipmentReferenceSkillCount = result.referenceSkillCount
			check(result.referenceGate == 1 and result.referenceCoverage == 1)
		end
		for i,row in ipairs(result.rows) do
			check(row.id == rows[i].id and row.available == 1)
			check(row.preservation == 7 and row.marketConfirmed == 0 and row.recommendationEligible == 0)
			local prefix = "AITradeEquipmentRow"..i
			stats[prefix.."Available"],stats[prefix.."Preservation"] = row.available,row.preservation
			stats[prefix.."Reason"] = row.reason
			if row.available == 1 then
				stats[prefix.."Score"],stats[prefix.."LevelGate"] = row.score,row.levelGate
				stats[prefix.."RequiredLevel"] = row.requiredLevel
				for key,value in pairs(row.stats) do stats[prefix..key] = value end
				if i == 1 then
					check(math.abs(row.score) <= 1e-6 and row.sameItem == 1)
					check(require("Modules.AIProgression").reference(result.reference,row.stats,row.score).AIProgressionReferenceMet == 1)
				elseif i == 2 then check(row.score > 1e-6 and row.stats.Life > result.reference.Life and row.levelGate == 1)
				elseif i == 3 then check(row.levelGate == 0) end
				if compatibilityFixture then
					stats[prefix.."Gate"],stats[prefix.."Compatibility"] = row.gate,row.compatibility
					stats[prefix.."Resources"],stats[prefix.."Coverage"] = row.resources,row.coverage
					for key,value in pairs(row.evidence) do stats[prefix..key] = value end
					if i == 1 or i == 2 then
						check(row.compatibility == 1 and row.resources == 1 and row.coverage == 1 and row.gate == 1)
					elseif i == 3 then check(row.gate == 0)
					elseif i == 4 then check(row.compatibility == 0 and row.gate == 0)
					elseif i == 5 then check(row.resources == 0 and row.gate == 0) end
				end
			end
		end
		if rankingFixture then
			local budget = require("Modules.AIBudget")
			local ranks = {}
			for _,row in ipairs(result.ranking.rows) do
				ranks[row.id] = row
				check(row.marketConfirmed == 0 and row.recommendationEligible == 0)
			end
			check(#result.ranking.rows == #rows+1 and result.ranking.eligible == 2)
			check(result.bestPerformance == "larger" and result.bestValue == "enhanced")
			check(ranks.larger.rank == 1 and ranks.enhanced.rank == 2 and ranks.current.rank == 3)
			check(ranks.current.cost == 0 and ranks.current.remaining == 10)
			check(ranks.same.scenarioEligible == 0 and ranks.same.classification == "no_improvement")
			check(ranks.locked.validation == 0 and ranks.incompatible.validation == 0 and ranks.resource_stress.validation == 0)
			check(ranks.incompatible.perChaos > ranks.enhanced.perChaos and ranks.incompatible.scenarioEligible == 0)
			check(budget.units(ranks.enhanced.cost) == 400000 and budget.units(ranks.enhanced.remaining) == 9600000)
			check(budget.units(ranks.larger.cost) == 8000000 and budget.units(ranks.larger.remaining) == 2000000)
			check(math.abs(ranks.enhanced.perChaos-ranks.enhanced.gain/0.4) <= 1e-6)
			stats.AITradeRankingEligible = result.ranking.eligible
			for i,entry in ipairs(rows) do
				local row = ranks[entry.id]
				local prefix = "AITradeRankingRow"..i
				stats[prefix.."Rank"],stats[prefix.."Cost"],stats[prefix.."Remaining"] = row.rank,row.cost,row.remaining
				stats[prefix.."Gain"],stats[prefix.."PerChaos"] = row.gain,row.perChaos
				stats[prefix.."Validation"],stats[prefix.."ScenarioEligible"] = row.validation,row.scenarioEligible
				if result.bestPerformance == entry.id then stats.AITradeRankingBestPerformance = i end
				if result.bestValue == entry.id then stats.AITradeRankingBestValue = i end
			end
		end
		stats.AITradeEquipmentChecks,stats.AITradeEquipmentPassed,stats.AITradeEquipmentFailed = checks,passed,checks-passed
		stats.AITradeEquipmentTest = checks == passed and 1 or 0
		return stats
	end,snapshot)
	assert(payload and audit.categories==7 and audit.unchanged==1,"trade equipment fixture unavailable: "..tostring(reason))
	payload.AITradeEquipmentPreservationCategories = audit.categories
	payload.AITradeEquipmentPreservationMet = audit.unchanged
	report.baseline = payload
end

-- Future equipment progression: isolated native item scenarios, no prices
-- or trade lookup. Use the strengthened equipment/tree/skill audit.
function TradeQueryClass:RunAIEquipmentProgressionFixture(build, request, report)
	local d = {stage=1,reason=0,errorLine=0,categories=0,category=0}
	report.diagnostic = d
	local snapshot = self.AIProgressionPreservationSnapshot
	local function record(reason,audit)
		if d.reason == 0 then
			d.reason,d.errorLine = reason or 0,audit.errorLine or 0
			d.categories,d.category = audit.categories,audit.category
		end
	end
	local result,reason,audit = bridgeGuardGemEvaluation(build,nil,function()
		local calcs = build.calcsTab.calcs
		local progression = require("Modules.AIProgression")
		local budget = require("Modules.AIBudget")
		local _,base = build.calcsTab:GetMiscCalculator()
		local level = build.characterLevel
		if type(base) ~= "table" or type(base.Life) ~= "number" or level >= 99 then return nil,12 end
		local target = level+1
		local stats = bridgeSnapshot(base)
		stats.CharacterLevel,stats.AIProgressionEquipmentTargetLevel = level,target
		local prefix = "AIProgressionEquipment"
		local checks,failed = 0,0
		local function check(value)
			checks = checks+1
			if not value then
				failed = failed+1
				if failed <= 16 then stats[prefix.."FailedCheck"..failed] = checks end
			end
		end
		d.stage = 2
		local expected = snapshot(build)
		local tab = build.itemsTab
		local control = tab.slots["Amulet"]
		local original = control and tab.items[control.selItemId]
		if not original or original.rarity ~= "RARE" or not original.requirements
			or progression.equipmentLevel(original,level,true) ~= 1 then return nil,31 end
		local raw = original:BuildRaw()
		local highRaw,count = raw:gsub("\nLevelReq: [^\n\r]+","\nLevelReq: "..(target+1))
		if count ~= 1 then return nil,32 end
		local enhanced = raw.."\n+100 to maximum Life"
		-- Same previously verified synthetic incompatibility pattern. The
		-- enhanced and high-level copies share modifiers; only level differs.
		local incompatible = table.concat({"Rarity: RARE","AI Progression Amulet","Amber Amulet",
			"--------","Item Level: 75","--------","Requires Level: 60",
			"--------","+100 to maximum Life","+100 to Strength"},"\n")
		local proposals = {
			{id="enhanced",raw=enhanced,confirmed=true,levelGate=1},
			{id="no_op",raw=raw,confirmed=true,levelGate=1},
			{id="level_locked",raw=highRaw.."\n+100 to maximum Life",confirmed=true,levelGate=0},
			{id="unknown_level",raw=enhanced,confirmed=false,levelGate=-1},
			{id="incompatible",raw=incompatible,confirmed=true,levelGate=1},
		}
		d.stage = 3
		local reference,why,refAudit = bridgeGuardGemEvaluation(build,expected,function()
			local out,native,override = calcs.getAIProgressionLevelOutput(build,target)
			if not out then return nil,native end
			local row = bridgeGemRankSnapshot(build,out,native,override,native)
			row.id,row.native,row.level,row.score = "reference",native,target,bridgePassiveScore(out,out)
			row.gate = budget.allEvidence({c=bridgeGemRankCompatibility(row.stats),
				r=bridgeGemResourceStatus(row.stats)},{"c","r"})
			return row
		end,snapshot)
		if not reference or refAudit.categories ~= 7 or refAudit.unchanged ~= 1 then
			record(why or 20,refAudit); return nil,why or 20
		end
		check(reference.native.playerLevel == target and reference.changes == 0 and reference.score == 0)
		check(reference.gate == 1)
		check(reference.native.effectiveItems.Amulet == original)
		check(reference.stats.AIResourceSkillCount > 0
			and reference.stats.AIResourceCalculatedCount == reference.stats.AIResourceSkillCount)
		stats[prefix.."ReferencePreservation"] = refAudit.categories
		stats[prefix.."ReferenceGate"] = reference.gate
		stats[prefix.."ReferenceSkillCount"] = reference.stats.AIResourceSkillCount
		for _,key in ipairs({"CombinedDPS","TotalEHP","Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved"}) do
			stats[prefix.."Reference"..key] = bridgeRecoveryNumber(reference.nativeOutput[key])
			check(stats[prefix.."Reference"..key] ~= nil)
		end
		d.stage = 4
		-- Invalid plans must fail before native computation; these calls are
		-- inside the same transaction guard, with no saved items replaced.
		local clone = new("Item"):Item(raw)
		if not clone or not clone.base then return nil,33 end
		for _,bad in ipairs({level-1,101,level+0.5,"79"}) do
			local out,_,code = calcs.getAICombinationOutput(build,{Amulet=clone},true,bad)
			check(not out and code == 9)
		end
		local out,_,code = calcs.getAICombinationOutput(build,{Amulet=clone},false,target)
		check(not out and code == 9)
		out,_,code = calcs.getAICombinationOutput(build,{Helmet=clone},true,target)
		check(not out and code == 3)
		out,_,code = calcs.getAICombinationOutput(build,{["Weapon 1"]=clone},true,target)
		check(not out and code == 5)
		-- Unknown evidence is not rescued by a high item level.
		check(progression.equipmentLevel({base={req={level=1}},itemLevel=100,requirements={}},target,true) == -1)
		check(progression.equipmentLevel({base={req={level=target+1}},requirements={level=1}},target,true) == 0)
		local candidates = {}
		for i,p in ipairs(proposals) do
			d.stage = 10+i
			local row,why,rowAudit = bridgeGuardGemEvaluation(build,expected,function()
				local item = new("Item"):Item(p.raw)
				if not item or not item.base then return nil,33 end
				local replacements = {Amulet=item}
				local candidate = bridgeEvaluateCombination(build,reference.nativeOutput,replacements,{},nil,nil,true,target)
				if not candidate then return nil,34 end
				bridgeBudgetCompatibility(build,candidate,replacements,reference)
				candidate.item = item
				candidate.id,candidate.level,candidate.changes = p.id,target,1
				candidate.score = bridgePassiveScore(reference.nativeOutput,candidate.nativeOutput)
				return candidate
			end,snapshot)
			if not row or rowAudit.categories ~= 7 or rowAudit.unchanged ~= 1 then
				record(why or 20,rowAudit); return nil,why or 20
			end
			local v,n = row.stats,row.budgetNative
			local q = prefix.."Row"..i
			local structure = n and n.playerLevel == target and n.enemyLevel == reference.native.enemyLevel
				and n.extraPoints == reference.native.extraPoints and n.override
				and n.override.aiCharacterLevel == target and n.override.aiSkillGroups == n.skillGroups
				and n.effectiveItems.Amulet == row.item and row.item ~= original
				and n.skillGroups ~= build.skillsTab.socketGroupList
			local itemLevelGate = progression.equipmentLevel(row.item,target,p.confirmed)
			local compat = budget.allEvidence(v,{"AttributeRequirementsMet","ElementalResistanceCapsMet",
				"MainSkillManaAffordable","AISocketRequirementsMet","AICombinationMainSkillMet",
				"AIBudgetItemsMet","AIBudgetSkillsMet","AIBudgetSupportsMet","AIBudgetActiveSkillsMet","AIBudgetTriggersMet"})
			local resources = bridgeGemResourceStatus(v)
			local coverage = v.AIResourceSkillCount == reference.stats.AIResourceSkillCount
				and v.AIResourceCalculatedCount == v.AIResourceSkillCount and 1 or 0
			row.gate = budget.allEvidence({structure=structure and 1 or 0,level=itemLevelGate,
				compat=compat,resources=resources,coverage=coverage,preserved=rowAudit.unchanged,
				score=row.score ~= nil and 1 or -1},{"structure","level","compat","resources","coverage","preserved","score"})
			check(structure)
			check(itemLevelGate == p.levelGate)
			check(v.AIBudgetItemsMet == 1 and v.AICombinationMainSkillMet == 1)
			check(coverage == 1)
			check(v.AIBudgetCostKnown == 0 and v.AIBudgetValueKnown == 0)
			check(row.score ~= nil and v.AIBudgetWeightedGain == row.score)
			stats[q.."RequiredLevel"] = row.item.requirements.level
			stats[q.."ItemLevel"] = bridgeRecoveryNumber(row.item.itemLevel)
			stats[q.."LevelGate"],stats[q.."Compatibility"],stats[q.."Resources"] = itemLevelGate,compat,resources
			stats[q.."StructureMet"],stats[q.."Preservation"],stats[q.."Gate"] = structure and 1 or 0,rowAudit.categories,row.gate
			stats[q.."Score"],stats[q.."CostKnown"] = row.score,v.AIBudgetCostKnown
			for _,key in ipairs({"CombinedDPS","TotalEHP","Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved"}) do
				stats[q..key] = bridgeRecoveryNumber(row.nativeOutput[key])
				check(stats[q..key] ~= nil)
			end
			for _,key in ipairs({"AttributeRequirementsMet","ElementalResistanceCapsMet","AISocketRequirementsMet",
				"AICombinationMainSkillMet","AIBudgetItemsMet","AIBudgetSkillsMet","AIBudgetSupportsMet","AIBudgetActiveSkillsMet",
				"AIBudgetTriggersMet","AIResourceSkillCount","AIResourceCalculatedCount","AIManaFullPoolBurstMargin",
				"AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin"}) do
				stats[q..key] = bridgeRecoveryNumber(v[key])
			end
			if i == 1 then check(row.gate == 1 and row.score > 1e-6)
			elseif i == 2 then
				local match = progression.reference(reference.nativeOutput,row.nativeOutput,row.score)
				check(match.AIProgressionReferenceMet == 1 and match.AIProgressionReferenceMatched == 8)
				check(row.gate == 1)
			elseif i == 3 then check(row.gate == 0 and row.item.requirements.level == target+1)
			elseif i == 4 then check(row.gate == -1)
			elseif i == 5 then check(compat == 0 and row.gate == 0) end
			candidates[i] = row
		end
		d.stage = 40
		local ranked = progression.rankEquipment(reference,candidates)
		if not ranked then return nil,35 end
		check(#ranked == 6 and ranked[1] == candidates[1] and reference.rank < candidates[2].rank)
		check(candidates[1].eligible == 1)
		check(candidates[2].eligible == 0 and candidates[3].eligible == 0
			and candidates[4].eligible == 0 and candidates[5].eligible == 0)
		check(candidates[4].rank < candidates[3].rank and candidates[4].rank < candidates[5].rank)
		local eligible = 0
		for i,row in ipairs(candidates) do
			local q = prefix.."Row"..i
			stats[q.."Rank"],stats[q.."ScenarioEligible"] = row.rank,row.eligible
			stats[q.."MarketConfirmed"],stats[q.."RecommendationEligible"] = row.marketConfirmed,row.recommendationEligible
			check(row.marketConfirmed == 0 and row.recommendationEligible == 0)
			eligible = eligible+row.eligible
		end
		check(not progression.rankEquipment(reference,{{id="wrong-level",level=target+1,changes=1}}))
		check(not progression.rankEquipment(reference,{{id="duplicate",level=target,changes=1},{id="duplicate",level=target,changes=1}}))
		stats[prefix.."ReferenceRank"] = reference.rank
		stats[prefix.."Evaluated"],stats[prefix.."Eligible"] = #candidates,eligible
		stats[prefix.."Checks"],stats[prefix.."Passed"],stats[prefix.."Failed"] = checks,checks-failed,failed
		stats[prefix.."Test"] = failed == 0 and eligible == 1 and 1 or 0
		d.stage = 50
		return stats
	end,snapshot)
	record(reason,audit)
	assert(result and audit.categories == 7 and audit.unchanged == 1,
		"equipment progression fixture unavailable: "..tostring(reason))
	result.AIProgressionEquipmentPreservationCategories = audit.categories
	result.AIProgressionEquipmentPreservationMet = audit.unchanged
	report.baseline = result
end

-- Same-slot budget sequencing. The carried intermediate equipment is
-- recalculated at the next level before a replacement is compared to it.
-- All prices are explicit synthetic chaos amounts, not trade quotes.
function TradeQueryClass:RunAIBudgetProgressionFixture(build, request, report)
	local d = {stage=1,reason=0,errorLine=0,categories=0,category=0}
	report.diagnostic = d
	local snapshot = self.AIProgressionPreservationSnapshot
	local function record(reason,audit)
		if d.reason == 0 then
			d.reason,d.errorLine = reason or 0,audit.errorLine or 0
			d.categories,d.category = audit.categories,audit.category
		end
	end
	local result,reason,audit = bridgeGuardGemEvaluation(build,nil,function()
		local calcs = build.calcsTab.calcs
		local progression = require("Modules.AIProgression")
		local budget = require("Modules.AIBudget")
		local level = build.characterLevel
		local _,base = build.calcsTab:GetMiscCalculator()
		if type(base) ~= "table" or type(base.Life) ~= "number" or level > 98 then return nil,12 end
		local stats = bridgeSnapshot(base)
		local prefix = "AIProgressionBudget"
		stats.CharacterLevel,stats[prefix.."FirstLevel"],stats[prefix.."SecondLevel"] = level,level+1,level+2
		stats[prefix.."MaxChaos"] = 1
		local checks,failed = 0,0
		local function check(value)
			checks = checks+1
			if not value then
				failed = failed+1
				if failed <= 16 then stats[prefix.."FailedCheck"..failed] = checks end
			end
		end
		local expected = snapshot(build)
		local function guarded(fn)
			local row,why,a = bridgeGuardGemEvaluation(build,expected,fn,snapshot)
			if not row or a.categories ~= 7 or a.unchanged ~= 1 then
				record(why or 20,a); return nil,why or 20
			end
			row.preservation = a.categories
			return row
		end
		d.stage = 2
		local tab = build.itemsTab
		local control = tab.slots.Amulet
		local original = control and tab.items[control.selItemId]
		if not original or original.rarity ~= "RARE"
			or progression.equipmentLevel(original,level,true) ~= 1 then return nil,31 end
		local raw = original:BuildRaw()
		local high,count = raw:gsub("\nLevelReq: [^\n\r]+","\nLevelReq: "..(level+2))
		if count ~= 1 then return nil,32 end
		local earlyRaw,lateRaw = raw.."\n+50 to maximum Life",high.."\n+100 to maximum Life"
		local function reference(target)
			return guarded(function()
				local out,native,override = calcs.getAIProgressionLevelOutput(build,target)
				if not out then return nil,native end
				local row = bridgeGemRankSnapshot(build,out,native,override,native)
				row.native,row.level,row.id = native,target,"reference"
				row.gate = budget.allEvidence({c=bridgeGemRankCompatibility(row.stats),
					r=bridgeGemResourceStatus(row.stats),
					s= native.playerLevel == target and native.effectiveItems.Amulet == original
						and row.changes == 0 and bridgePassiveScore(out,out) == 0 and 1 or 0},
					{"c","r","s"})
				return row
			end)
		end
		local function evaluate(ref,id,text)
			return guarded(function()
				local item = new("Item"):Item(text)
				if not item or not item.base then return nil,33 end
				local replacements = {Amulet=item}
				local row = bridgeEvaluateCombination(build,ref.nativeOutput,replacements,{},nil,nil,true,ref.level)
				if not row then return nil,34 end
				bridgeBudgetCompatibility(build,row,replacements,ref)
				local n,v = row.budgetNative,row.stats
				row.level,row.id,row.item = ref.level,id,item
				row.levelGate = progression.equipmentLevel(item,ref.level,true)
				row.compat = budget.allEvidence(v,{"AttributeRequirementsMet","ElementalResistanceCapsMet",
					"MainSkillManaAffordable","AISocketRequirementsMet","AICombinationMainSkillMet",
					"AIBudgetItemsMet","AIBudgetSkillsMet","AIBudgetSupportsMet","AIBudgetActiveSkillsMet","AIBudgetTriggersMet"})
				row.resources = bridgeGemResourceStatus(v)
				row.coverage = v.AIResourceSkillCount == ref.stats.AIResourceSkillCount
					and v.AIResourceCalculatedCount == v.AIResourceSkillCount and 1 or 0
				row.structure = n and n.playerLevel == ref.level and n.enemyLevel == ref.native.enemyLevel
					and n.extraPoints == ref.native.extraPoints and n.override
					and n.override.aiCharacterLevel == ref.level and n.override.aiSkillGroups == n.skillGroups
					and n.effectiveItems.Amulet == item and item ~= original and 1 or 0
				row.score = bridgePassiveScore(ref.nativeOutput,row.nativeOutput)
				row.gate = budget.allEvidence({ref=ref.gate,level=row.levelGate,compat=row.compat,
					resources=row.resources,coverage=row.coverage,structure=row.structure,
					score=row.score ~= nil and 1 or -1},{"ref","level","compat","resources","coverage","structure","score"})
				return row
			end)
		end
		d.stage = 3
		local ref1,why = reference(level+1)
		if not ref1 then return nil,why end
		local ref2,why = reference(level+2)
		if not ref2 then return nil,why end
		d.stage = 4
		local early1,why = evaluate(ref1,"early",earlyRaw)
		if not early1 then return nil,why end
		local late1,why = evaluate(ref1,"late",lateRaw)
		if not late1 then return nil,why end
		d.stage = 5
		local early2,why = evaluate(ref2,"early",earlyRaw)
		if not early2 then return nil,why end
		local late2,why = evaluate(ref2,"late",lateRaw)
		if not late2 then return nil,why end
		local rows = {ref1,ref2,early1,late1,early2,late2}
		for i,row in ipairs(rows) do
			local q = prefix.."Native"..i
			local v = row.stats
			stats[q.."Level"],stats[q.."Gate"],stats[q.."Preservation"] = row.level,row.gate,row.preservation
			stats[q.."RequiredLevel"] = row.item and row.item.requirements.level or nil
			stats[q.."LevelGate"],stats[q.."Compatibility"],stats[q.."Resources"] = row.levelGate,row.compat,row.resources
			stats[q.."Score"] = row.score or (row.id == "reference" and 0 or nil)
			stats[q.."SkillCount"],stats[q.."CalculatedCount"] = v.AIResourceSkillCount,v.AIResourceCalculatedCount
			check(row.preservation == 7)
			check(v.AIResourceSkillCount > 0 and v.AIResourceCalculatedCount == v.AIResourceSkillCount)
			for _,key in ipairs({"CombinedDPS","TotalEHP","Life","Mana","LifeUnreserved","ManaUnreserved"}) do
				stats[q..key] = bridgeRecoveryNumber(row.nativeOutput[key])
				check(stats[q..key] ~= nil)
			end
			if row.item then
				check(row.structure == 1 and row.coverage == 1)
				check(row.compat == 1 and row.resources == 1)
				check(row.score and row.score > 1e-6)
			end
		end
		check(ref1.gate == 1 and ref2.gate == 1)
		check(early1.gate == 1 and early2.gate == 1 and late2.gate == 1)
		check(late1.gate == 0 and late1.levelGate == 0 and late2.levelGate == 1)
		check(late1.item.requirements.level == level+2 and late2.item.requirements.level == level+2)
		d.stage = 10
		-- Marginal score is a fresh native-output comparison at the SAME
		-- level, not a sum or subtraction of gains from different levels.
		local function step(ref,before,after,amount,currency)
			assert(before.level == ref.level and after.level == ref.level)
			return {id=after.id,slot="Amulet",level=after.level,fromLevel=before.level,fromId=before.id,
				fromGate=before.gate,toGate=after.gate,referenceGate=ref.gate,
				marginalScore=bridgePassiveScore(before.nativeOutput,after.nativeOutput),
				amount=amount,currency=currency or "chaos"}
		end
		local first = step(ref1,ref1,early1,0.4)
		local second = step(ref2,early2,late2,0.6)
		local direct = step(ref2,ref2,late2,0.6)
		local locked = step(ref1,ref1,late1,0.6)
		local function copy(row,changes)
			local result = {}
			for k,v in pairs(row) do result[k] = v end
			for k,v in pairs(changes or {}) do result[k] = v end
			return result
		end
		local function seq(steps) return progression.budgetSequence(1,level,steps) end
		local function route(index,steps)
			local result = seq(steps)
			if not result then return nil end
			local q = prefix.."Route"..index
			stats[q.."Gate"],stats[q.."Eligible"] = result.gate,result.scenarioEligible
			check(result.marketConfirmed == 0 and result.recommendationEligible == 0)
			for i,row in ipairs(result.steps) do
				local p = q.."Step"..i
				for _,key in ipairs({"level","gate","priceKnown","affordable","cost","totalCost","remaining",
					"marginalScore","perChaos","scenarioEligible","marketConfirmed","recommendationEligible"}) do
					stats[p..key:sub(1,1):upper()..key:sub(2)] = row[key]
				end
				check(row.marketConfirmed == 0 and row.recommendationEligible == 0)
			end
			return result
		end
		local staged = route(1,{first,second})
		local waited = route(2,{direct})
		local over = route(3,{first,copy(second,{amount=0.7})})
		local unknownPrice = copy(second); unknownPrice.amount = nil
		local unknown = route(4,{first,unknownPrice})
		local premature = route(5,{locked})
		if not staged or not waited or not over or not unknown or not premature then return nil,35 end
		check(staged.gate == 1 and staged.steps[1].totalCost == 0.4 and staged.steps[1].remaining == 0.6)
		check(staged.steps[2].totalCost == 1 and staged.steps[2].remaining == 0)
		check(waited.gate == 1 and waited.steps[1].totalCost == 0.6 and waited.steps[1].remaining == 0.4)
		check(staged.steps[2].marginalScore == bridgePassiveScore(early2.nativeOutput,late2.nativeOutput))
		check(waited.steps[1].marginalScore == late2.score and staged.steps[2].marginalScore > 1e-6)
		check(staged.steps[2].marginalScore < waited.steps[1].marginalScore)
		check(over.gate == 0 and over.steps[2].affordable == 0
			and over.steps[2].totalCost == 1.1 and over.steps[2].remaining == -0.1)
		check(unknown.gate == -1 and unknown.steps[2].priceKnown == 0 and unknown.steps[2].affordable == -1
			and unknown.steps[2].totalCost == nil and unknown.steps[2].remaining == nil)
		check(premature.gate == 0 and premature.steps[1].affordable == 1)
		d.stage = 20
		-- Exercise route guards without another native calculation.
		check(not seq({second}))
		check(not seq({first,copy(second,{fromLevel=level+1})}))
		check(not seq({first,copy(second,{level=level,fromLevel=level})}))
		check(not seq({first,copy(second,{slot="Ring 1"})}))
		check(not seq({first,copy(second,{id="early"})}))
		check(not progression.budgetSequence(0,level,{first}))
		check(not progression.budgetSequence(1,0,{first}))
		check(not seq({[1]=first,[3]=second}))
		check(seq({copy(first,{toGate=0}),second}).gate == 0)
		check(seq({copy(first,{fromGate=-1}),second}).gate == -1)
		check(seq({copy(first,{referenceGate=0}),second}).gate == 0)
		check(seq({copy(first,{marginalScore=0}),second}).gate == 0)
		check(seq({copy(first,{marginalScore=-1}),second}).gate == 0)
		check(seq({copy(first,{currency="divine"}),second}).gate == -1)
		check(seq({copy(first,{amount=0}),second}).gate == -1)
		check(seq({copy(first,{amount=0.0000001}),second}).gate == -1)
		local unknownFirst = copy(first); unknownFirst.amount = nil
		check(seq({unknownFirst,copy(second,{amount=1.1})}).gate == 0)
		check(seq({copy(first,{amount=0.400001}),second}).gate == 0)
		stats[prefix.."NativeEvaluated"] = #rows
		stats[prefix.."RoutesEvaluated"] = 5
		stats[prefix.."Checks"],stats[prefix.."Passed"],stats[prefix.."Failed"] = checks,checks-failed,failed
		stats[prefix.."Test"] = failed == 0 and 1 or 0
		d.stage = 50
		return stats
	end,snapshot)
	record(reason,audit)
	assert(result and audit.categories == 7 and audit.unchanged == 1,
		"budget progression fixture unavailable: "..tostring(reason))
	result.AIProgressionBudgetPreservationCategories = audit.categories
	result.AIProgressionBudgetPreservationMet = audit.unchanged
	report.baseline = result
end

-- Evaluate a complete joint native scenario against an unchanged same-level
-- reference. Call only inside the strengthened progression preservation guard.
function TradeQueryClass.AIEvaluateProgressionCombined(build,reference,addIds,gem,replacements,levelEvidence)
	local budget = require("Modules.AIBudget")
	local progression = require("Modules.AIProgression")
	local out,native,override = build.calcsTab.calcs.getAIProgressionCombinedOutput(
		build,reference.level,addIds,gem,replacements)
	if not out then return nil,native end
	local stats = bridgeSnapshot(out)
	local row = {stats=stats,nativeOutput=out,budgetNative=native,repItems=native.repItems}
	stats.AISocketRequirementsMet = bridgeGemSocketEvidence(build,native).requirementsMet
	local main,old = native.mainSkill,reference.native.mainSkill
	stats.AICombinationMainSkillMet = main and old and main.activeEffect and old.activeEffect
		and main.activeEffect.grantedEffect.id == old.activeEffect.grantedEffect.id
		and main.skillFlags and not main.skillFlags.disable and 1 or 0
	bridgeBudgetCompatibility(build,row,replacements,reference)
	local levels,items = {},0
	for slot,item in pairs(replacements) do
		levels[slot] = progression.equipmentLevel(item,reference.level,levelEvidence[slot])
		items = items+1
	end
	local levelGate = 1
	for _,status in pairs(levels) do
		if status == 0 then levelGate = 0
		elseif status ~= 1 and levelGate ~= 0 then levelGate = -1 end
	end
	local points = native.points
	local pointsMet = (#addIds == 0 and points == nil or points and points.pointsAdded == #addIds
		and points.refundsRequired == 0 and points.pointsAfter <= points.pointCeiling
		and points.levelPointsRemaining >= 0) and 1 or 0
	local changed = native.changedGems or {}
	local gemMet = 1
	if gem then
		local g = native.skillGroups[gem.groupIndex] and native.skillGroups[gem.groupIndex].gemList[gem.gemIndex]
		gemMet = #changed == 1 and g and changed[1] == g and g.gemId == gem.expectedGemId
			and g.level == gem.level and g.quality == gem.quality and g.reqLevel <= reference.level and 1 or 0
	elseif #changed ~= 0 then gemMet = 0 end
	local structure = native.playerLevel == reference.level and native.enemyLevel == reference.native.enemyLevel
		and native.extraPoints == reference.native.extraPoints and native.override == override
		and override.aiCharacterLevel == reference.level and override.aiSkillGroups == native.skillGroups
		and native.skillGroups ~= build.skillsTab.socketGroupList
		and native.itemCount == items and native.gemCount == (gem and 1 or 0) and 1 or 0
	local compat = budget.allEvidence(stats,{"AttributeRequirementsMet","ElementalResistanceCapsMet",
		"MainSkillManaAffordable","AISocketRequirementsMet","AICombinationMainSkillMet",
		"AIBudgetItemsMet","AIBudgetSkillsMet","AIBudgetSupportsMet","AIBudgetActiveSkillsMet","AIBudgetTriggersMet"})
	local resources = bridgeGemResourceStatus(stats)
	local coverage = stats.AIResourceSkillCount == reference.stats.AIResourceSkillCount
		and stats.AIResourceCalculatedCount == stats.AIResourceSkillCount and 1 or 0
	local score = bridgePassiveScore(reference.nativeOutput,out)
	row.score,row.level,row.compat,row.resources,row.coverage = score,reference.level,compat,resources,coverage
	row.levelGate,row.pointsMet,row.gemMet,row.structure = levelGate,pointsMet,gemMet,structure
	row.points,row.gems,row.items = #addIds,gem and 1 or 0,items
	row.gate = budget.allEvidence({ref=reference.gate,level=levelGate,compat=compat,resources=resources,
		coverage=coverage,structure=structure,points=pointsMet,gem=gemMet,score=score ~= nil and 1 or -1},
		{"ref","level","compat","resources","coverage","structure","points","gem","score"})
	return row
end

-- Bounded dependency fixture: isolated equipment failures, an attribute/
-- resistance rescue, and a joint level/passive/gem/equipment calculation.
function TradeQueryClass:RunAICombinedProgressionFixture(build,request,report)
	local d = {stage=1,reason=0,errorLine=0,categories=0,category=0}
	report.diagnostic = d
	local snapshot = self.AIProgressionPreservationSnapshot
	local function record(reason,audit)
		if d.reason == 0 then
			d.reason,d.errorLine = reason or 0,audit.errorLine or 0
			d.categories,d.category = audit.categories,audit.category
		end
	end
	local result,reason,audit = bridgeGuardGemEvaluation(build,nil,function()
		local calcs = build.calcsTab.calcs
		local budget = require("Modules.AIBudget")
		local progression = require("Modules.AIProgression")
		local _,base = build.calcsTab:GetMiscCalculator()
		local level = build.characterLevel
		if type(base) ~= "table" or type(base.Life) ~= "number" or level >= 100 then return nil,12 end
		local target = level+1
		local prefix = "AIProgressionCombined"
		local stats = bridgeSnapshot(base)
		stats.CharacterLevel,stats[prefix.."TargetLevel"] = level,target
		local checks,failed = 0,0
		local function check(value)
			checks = checks+1
			if not value then
				failed = failed+1
				if failed <= 16 then stats[prefix.."FailedCheck"..failed] = checks end
			end
		end
		local expected = snapshot(build)
		local function guarded(fn)
			local row,why,a = bridgeGuardGemEvaluation(build,expected,fn,snapshot)
			if not row or a.categories ~= 7 or a.unchanged ~= 1 then
				record(why or 20,a); return nil,why or 20
			end
			row.preservation = a.categories
			return row
		end
		d.stage = 2
		local tab = build.itemsTab
		local function equipped(slot)
			local control = tab.slots[slot]
			return control and tab.items[control.selItemId]
		end
		local amulet,ring = equipped("Amulet"),equipped("Ring 1")
		if not amulet or not ring or amulet.rarity ~= "RARE" or ring.rarity ~= "RARE"
			or progression.equipmentLevel(amulet,level,true) ~= 1
			or progression.equipmentLevel(ring,level,true) ~= 1 then return nil,31 end
		local badRaw = table.concat({"Rarity: RARE","AI Progression Amulet","Amber Amulet",
			"--------","Item Level: 75","--------","Requires Level: 60",
			"--------","+100 to maximum Life","+100 to Strength"},"\n")
		local rescueRaw = ring:BuildRaw().."\n+100 to Dexterity\n+100 to Intelligence\n+100% to all Elemental Resistances"
		local main = build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.mainSkill
		if not main or not main.activeEffect or main.activeEffect.grantedEffect.id ~= "Sunder" then return nil,15 end
		local gem
		for i,group in ipairs(build.skillsTab.socketGroupList) do
			for j,g in ipairs(group.gemList) do
				if group == main.socketGroup and g == main.activeEffect.srcInstance then
					gem = {groupIndex=i,gemIndex=j,expectedGemId=g.gemId,level=g.level+1,quality=g.quality}
				end
			end
		end
		if not gem then return nil,15 end
		-- Reuse a previously validated ordinary one-point path when still
		-- available; reject a stale tree rather than assume an allocation.
		local add,details = calcs.getAIProgressionPassivePath(build,target,420)
		if not add or #add ~= 1 then return nil,14 end
		stats[prefix.."Node"],stats[prefix.."GemLevel"] = add[1],gem.level
		d.stage = 3
		local reference,why = guarded(function()
			local out,native,override = calcs.getAIProgressionLevelOutput(build,target)
			if not out then return nil,native end
			local row = bridgeGemRankSnapshot(build,out,native,override,native)
			row.native,row.level,row.score = native,target,bridgePassiveScore(out,out)
			row.gate = budget.allEvidence({c=bridgeGemRankCompatibility(row.stats),r=bridgeGemResourceStatus(row.stats),
				s=native.playerLevel == target and row.changes == 0 and row.score == 0 and 1 or 0},{"c","r","s"})
			return row
		end)
		if not reference then return nil,why end
		check(reference.gate == 1 and reference.preservation == 7)
		check(reference.stats.AIResourceSkillCount > 0
			and reference.stats.AIResourceCalculatedCount == reference.stats.AIResourceSkillCount)
		stats[prefix.."ReferenceSkillCount"] = reference.stats.AIResourceSkillCount
		stats[prefix.."ReferencePreservation"] = reference.preservation
		for _,key in ipairs({"CombinedDPS","TotalEHP","Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved"}) do
			stats[prefix.."Reference"..key] = bridgeRecoveryNumber(reference.nativeOutput[key])
			check(stats[prefix.."Reference"..key] ~= nil)
		end
		local proposals = {
			{id="passive",nodes=add},
			{id="gem",gem=gem},
			{id="incompatible",bad=true},
			{id="rescue",rescue=true},
			{id="pair",bad=true,rescue=true},
			{id="joint",nodes=add,gem=gem,bad=true,rescue=true},
			{id="unknown",nodes=add,gem=gem,bad=true,rescue=true,unknown=true},
		}
		local rows = {}
		for i,p in ipairs(proposals) do
			d.stage = 10+i
			local row,why = guarded(function()
				local replacements,evidence = {},{}
				if p.bad then
					replacements.Amulet = new("Item"):Item(badRaw)
					if not replacements.Amulet or not replacements.Amulet.base then return nil,33 end
					evidence.Amulet = true
				end
				if p.rescue then
					replacements["Ring 1"] = new("Item"):Item(rescueRaw)
					if not replacements["Ring 1"] or not replacements["Ring 1"].base then return nil,33 end
					evidence["Ring 1"] = not p.unknown
				end
				local candidate,reason = self.AIEvaluateProgressionCombined(build,reference,p.nodes or {},p.gem,replacements,evidence)
				if not candidate then return nil,reason end
				candidate.id = p.id
				return candidate
			end)
			if not row then return nil,why end
			local q = prefix.."Row"..i
			local v = row.stats
			stats[q.."Score"],stats[q.."Gate"],stats[q.."Preservation"] = row.score,row.gate,row.preservation
			stats[q.."Compatibility"],stats[q.."Resources"],stats[q.."Coverage"] = row.compat,row.resources,row.coverage
			stats[q.."LevelGate"],stats[q.."PointsMet"],stats[q.."GemMet"],stats[q.."StructureMet"] =
				row.levelGate,row.pointsMet,row.gemMet,row.structure
			stats[q.."Points"],stats[q.."Gems"],stats[q.."Items"] = row.points,row.gems,row.items
			stats[q.."MarketConfirmed"],stats[q.."RecommendationEligible"] = 0,0
			check(row.preservation == 7 and row.structure == 1 and row.pointsMet == 1 and row.gemMet == 1)
			check(row.points == (p.nodes and #p.nodes or 0) and row.gems == (p.gem and 1 or 0)
				and row.items == ((p.bad and 1 or 0)+(p.rescue and 1 or 0)))
			check(row.coverage == 1 and row.score ~= nil)
			check(v.AIBudgetItemsMet == 1 and v.AICombinationMainSkillMet == 1)
			for _,key in ipairs({"CombinedDPS","TotalEHP","Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved"}) do
				stats[q..key] = bridgeRecoveryNumber(row.nativeOutput[key])
				check(stats[q..key] ~= nil)
			end
			for _,key in ipairs({"AttributeRequirementsMet","ElementalResistanceCapsMet","AISocketRequirementsMet",
				"AIBudgetItemsMet","AIBudgetSkillsMet","AIBudgetSupportsMet","AIBudgetActiveSkillsMet","AIBudgetTriggersMet",
				"AICombinationMainSkillMet","AIResourceSkillCount","AIResourceCalculatedCount","AIManaFullPoolBurstMargin",
				"AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin"}) do
				stats[q..key] = bridgeRecoveryNumber(v[key])
			end
			rows[i] = row
		end
		d.stage = 30
		check(rows[1].gate == 1 and rows[1].score > 1e-6)
		check(rows[2].gate == 1 and rows[2].score > 1e-6)
		check(rows[3].gate == 0 and rows[3].stats.AttributeRequirementsMet == 0
			and rows[3].stats.ElementalResistanceCapsMet == 0)
		check(rows[4].gate == 1)
		check(rows[5].gate == 1 and rows[5].stats.AttributeRequirementsMet == 1
			and rows[5].stats.ElementalResistanceCapsMet == 1)
		check(rows[6].gate == 1 and rows[6].score > rows[5].score)
		check(rows[7].gate == -1 and rows[7].levelGate == -1)
		local same = progression.reference(rows[6].nativeOutput,rows[7].nativeOutput,
			bridgePassiveScore(rows[6].nativeOutput,rows[7].nativeOutput))
		check(same.AIProgressionReferenceMet == 1 and same.AIProgressionReferenceMatched == 8)
		stats[prefix.."DependencyRescued"] = rows[3].gate == 0 and rows[5].gate == 1 and 1 or 0
		stats[prefix.."JointMarginalGain"] = bridgePassiveScore(rows[5].nativeOutput,rows[6].nativeOutput)
		check(stats[prefix.."JointMarginalGain"] and stats[prefix.."JointMarginalGain"] > 1e-6)
		-- Report the independently calculated joint gain. A sum is only a
		-- diagnostic counterexample, never the source of the joint score.
		stats[prefix.."IndependentScoreSum"] = rows[1].score+rows[2].score+rows[3].score+rows[4].score
		stats[prefix.."JointScore"] = rows[6].score
		stats[prefix.."Interaction"] = rows[6].score-stats[prefix.."IndependentScoreSum"]
		d.stage = 40
		local function reject(t,n,g,items,code)
			local out,why = calcs.getAIProgressionCombinedOutput(build,t,n,g,items)
			check(not out and why == code)
		end
		reject(level-1,add,gem,{},10)
		reject(target,{},nil,{},11)
		reject(level,add,gem,{},13)
		reject(target,{add[1],add[1]},gem,{},11)
		local stale = {}
		for k,v in pairs(gem) do stale[k]=v end
		stale.expectedGemId = "invalid-gem"
		reject(target,add,stale,{},12)
		reject(target,add,gem,{Helmet=amulet},33)
		local body = equipped("Body Armour")
		if not body then return nil,31 end
		reject(target,add,gem,{["Body Armour"]=body},38)
		stats[prefix.."Evaluated"] = #rows
		stats[prefix.."Checks"],stats[prefix.."Passed"],stats[prefix.."Failed"] = checks,checks-failed,failed
		stats[prefix.."Test"] = failed == 0 and 1 or 0
		d.stage = 50
		return stats
	end,snapshot)
	record(reason,audit)
	assert(result and audit.categories == 7 and audit.unchanged == 1,
		"combined progression fixture unavailable: "..tostring(reason))
	result.AIProgressionCombinedPreservationCategories = audit.categories
	result.AIProgressionCombinedPreservationMet = audit.unchanged
	report.baseline = result
end

-- Rank complete bounded routes from native state evidence, including
-- carry-forward at the next level and every intermediate purchase order.
function TradeQueryClass:RunAIRoadmapProgressionFixture(build,request,report)
	local d = {stage=1,reason=0,errorLine=0,categories=0,category=0}
	report.diagnostic = d
	local snapshot = self.AIProgressionPreservationSnapshot
	local function record(reason,audit)
		if d.reason == 0 then
			d.reason,d.errorLine = reason or 0,audit.errorLine or 0
			d.categories,d.category = audit.categories,audit.category
		end
	end
	local result,reason,audit = bridgeGuardGemEvaluation(build,nil,function()
		local calcs = build.calcsTab.calcs
		local budget = require("Modules.AIBudget")
		local progression = require("Modules.AIProgression")
		local level = build.characterLevel
		local _,base = build.calcsTab:GetMiscCalculator()
		if type(base) ~= "table" or type(base.Life) ~= "number" or level > 98 then return nil,12 end
		local first,last = level+1,level+2
		local prefix = "AIProgressionRoadmap"
		local stats = bridgeSnapshot(base)
		stats.CharacterLevel,stats[prefix.."FirstLevel"],stats[prefix.."LastLevel"] = level,first,last
		stats[prefix.."MaxChaos"] = 1
		local checks,failed = 0,0
		local function check(value)
			checks = checks+1
			if not value then
				failed = failed+1
				if failed <= 16 then stats[prefix.."FailedCheck"..failed] = checks end
			end
		end
		local expected = snapshot(build)
		local function guarded(fn)
			local row,why,a = bridgeGuardGemEvaluation(build,expected,fn,snapshot)
			if not row or a.categories ~= 7 or a.unchanged ~= 1 then
				record(why or 20,a); return nil,why or 20
			end
			row.preservation = a.categories
			return row
		end
		d.stage = 2
		local tab = build.itemsTab
		local control = tab.slots["Ring 1"]
		local ring = control and tab.items[control.selItemId]
		if not ring or ring.rarity ~= "RARE" or progression.equipmentLevel(ring,level,true) ~= 1 then return nil,31 end
		local badRaw = table.concat({"Rarity: RARE","AI Progression Amulet","Amber Amulet",
			"--------","Item Level: 75","--------","Requires Level: 60",
			"--------","+100 to maximum Life","+100 to Strength"},"\n")
		local rescueRaw = ring:BuildRaw().."\n+100 to Dexterity\n+100 to Intelligence\n+100% to all Elemental Resistances"
		local main = build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.mainSkill
		if not main or not main.activeEffect or main.activeEffect.grantedEffect.id ~= "Sunder" then return nil,15 end
		local gem
		for i,group in ipairs(build.skillsTab.socketGroupList) do
			for j,g in ipairs(group.gemList) do
				if group == main.socketGroup and g == main.activeEffect.srcInstance then
					gem = {groupIndex=i,gemIndex=j,expectedGemId=g.gemId,level=g.level+1,quality=g.quality}
				end
			end
		end
		if not gem then return nil,15 end
		local add = calcs.getAIProgressionPassivePath(build,first,420)
		if not add or #add ~= 1 then return nil,14 end
		local actions = {
			{id="ring",kind="item",slot="Ring 1",earliest=first,amount=0.4,currency="chaos"},
			{id="amulet",kind="item",slot="Amulet",earliest=first,amount=0.6,currency="chaos"},
			{id="gem",kind="natural_gem",earliest=first},
			{id="passive",kind="passive",earliest=first},
		}
		local states,refs = {},{}
		local evaluated = 0
		local function publish(row,key)
			evaluated=evaluated+1
			row.key=key
			states[row.level][key]=row
			local q=prefix.."Native"..evaluated
			stats[q.."Level"],stats[q.."Gate"],stats[q.."Score"],stats[q.."Preservation"] =
				row.level,row.gate,row.score,row.preservation
			stats[q.."SkillCount"],stats[q.."CalculatedCount"] = row.stats.AIResourceSkillCount,row.stats.AIResourceCalculatedCount
			check(row.preservation == 7 and row.score ~= nil)
			check(row.stats.AIResourceSkillCount > 0 and row.stats.AIResourceCalculatedCount == row.stats.AIResourceSkillCount)
			for _,k in ipairs({"CombinedDPS","TotalEHP","Life","ManaUnreserved"}) do
				stats[q..k]=bridgeRecoveryNumber(row.nativeOutput[k])
				check(stats[q..k] ~= nil)
			end
		end
		for target=first,last do
			d.stage=3+target-first
			states[target]={}
			local row,why=guarded(function()
				local out,native,override=calcs.getAIProgressionLevelOutput(build,target)
				if not out then return nil,native end
				local ref=bridgeGemRankSnapshot(build,out,native,override,native)
				ref.native,ref.level,ref.score=native,target,bridgePassiveScore(out,out)
				ref.gate=budget.allEvidence({c=bridgeGemRankCompatibility(ref.stats),r=bridgeGemResourceStatus(ref.stats),
					s=native.playerLevel == target and ref.changes == 0 and ref.score == 0 and 1 or 0},{"c","r","s"})
				return ref
			end)
			if not row then return nil,why end
			refs[target]=row
			check(row.gate == 1)
			publish(row,"reference")
		end
		-- Each key is derived from the actual retained action set, never from
		-- a caller's claimed final score. Reuse a state across competing routes.
		local proposals={
			{level=first,ids={"ring"}},{level=first,ids={"gem"}},
			{level=last,ids={"ring"}},{level=last,ids={"amulet"}},
			{level=last,ids={"amulet","ring"}},{level=last,ids={"amulet","gem","ring"}},
			{level=last,ids={"amulet","gem","passive","ring"}},{level=last,ids={"gem"}},
		}
		for i,p in ipairs(proposals) do
			d.stage=10+i
			local row,why=guarded(function()
				local selected,replacements,evidence={},{},{}
				for _,id in ipairs(p.ids) do selected[id]=true end
				if selected.amulet then
					replacements.Amulet=new("Item"):Item(badRaw)
					if not replacements.Amulet or not replacements.Amulet.base then return nil,33 end
					evidence.Amulet=true
				end
				if selected.ring then
					replacements["Ring 1"]=new("Item"):Item(rescueRaw)
					if not replacements["Ring 1"] or not replacements["Ring 1"].base then return nil,33 end
					evidence["Ring 1"]=true
				end
				return self.AIEvaluateProgressionCombined(build,refs[p.level],selected.passive and add or {},
					selected.gem and gem or nil,replacements,evidence)
			end)
			if not row then return nil,why end
			check(row.structure == 1 and row.coverage == 1 and row.pointsMet == 1 and row.gemMet == 1)
			check(row.gate == (i == 4 and 0 or 1))
			publish(row,table.concat(p.ids,"+"))
		end
		d.stage=30
		local function route(id,a,b)
			return {id=id,checkpoints={{level=first,actions=a},{level=last,actions=b}}}
		end
		local full={"ring","amulet","gem","passive"}
		local routes={
			route("early",{"ring"},{"amulet","gem","passive"}),
			route("deferred",{},full),
			route("wrong_order",{},{"amulet","ring","gem","passive"}),
			route("natural_early",{"gem"},{}),
			route("natural_late",{},{"gem"}),
			route("missing",{"passive"},{}),
			route("ring_only",{"ring"},{}),
		}
		local function rank(a,s,r)
			return progression.rankRoadmaps(1,level,last,a or actions,s or states,r or routes)
		end
		local ranked=rank()
		if not ranked then return nil,35 end
		local byId={}
		for _,row in ipairs(ranked.rows) do byId[row.id]=row end
		local early,late,bad=byId.early,byId.deferred,byId.wrong_order
		local natural,wait=byId.natural_early,byId.natural_late
		check(ranked.best == "early" and ranked.eligible == 5 and #ranked.rows == 8)
		check(early.rank == 1 and late.rank == 2 and early.gate == 1 and late.gate == 1)
		check(early.finalScore == late.finalScore and early.totalCost == 1 and late.totalCost == 1)
		check(early.earlyScore > late.earlyScore and early.frontier == 1 and late.frontier == 0)
		check(bad.gate == 0 and bad.finalScore == early.finalScore and bad.steps[1].nativeGate == 0
			and bad.steps[2].nativeGate == 1 and bad.steps[4].gate == 0 and bad.scenarioEligible == 0)
		check(natural.gate == 1 and natural.totalCost == 0 and natural.remaining == 1
			and natural.finalScore == wait.finalScore and natural.rank < wait.rank)
		check(natural.frontier == 1 and wait.frontier == 0)
		check(byId.missing.gate == -1 and byId.missing.finalScore == nil)
		check(byId.reference.totalCost == 0 and byId.reference.finalScore == 0 and byId.reference.gate == 1)
		check(byId.reference.rank < bad.rank and byId.reference.rank < byId.missing.rank)
		check(early.steps[1].totalCost == 0.4 and early.steps[1].remaining == 0.6
			and early.steps[2].totalCost == 1 and early.steps[2].remaining == 0)
		check(early.steps[2].delta == states[last]["amulet+ring"].score-states[last].ring.score)
		check(early.checkpoints[1].score == states[first].ring.score
			and early.finalScore == states[last]["amulet+gem+passive+ring"].score)
		stats[prefix.."BestCode"],stats[prefix.."Eligible"] = 1,ranked.eligible
		stats[prefix.."BestCode"] = ranked.best == "early" and 1 or 0
		local order={"early","deferred","wrong_order","natural_early","natural_late","missing","ring_only","reference"}
		for i,id in ipairs(order) do
			local row=byId[id]
			local q=prefix.."Route"..i
			for _,k in ipairs({"rank","gate","finalScore","earlyScore","totalCost","remaining","affordable",
				"frontier","scenarioEligible","marketConfirmed","recommendationEligible","actionCount"}) do
				stats[q..k:sub(1,1):upper()..k:sub(2)]=row[k]
			end
			check(row.marketConfirmed == 0 and row.recommendationEligible == 0)
			for j,step in ipairs(row.steps) do
				local p=q.."Step"..j
				for _,k in ipairs({"level","gate","nativeGate","totalCost","remaining","affordable","score","delta"}) do
					stats[p..k:sub(1,1):upper()..k:sub(2)]=step[k]
				end
			end
		end
		check(ranked.marketConfirmed == 0 and ranked.recommendationEligible == 0)
		d.stage=40
		local function copy(t)
			local v={}
			for k,x in pairs(t) do v[k]=x end
			return v
		end
		local function changedAction(index,field,value)
			local a=copy(actions); a[index]=copy(a[index]); a[index][field]=value; return a
		end
		local function firstRoute(a,s)
			local result=rank(a,s,{routes[1]})
			if not result then return nil end
			for _,row in ipairs(result.rows) do if row.id == "early" then return row end end
		end
		local over=firstRoute(changedAction(2,"amount",0.600001))
		check(over and over.gate == 0 and over.totalCost == 1.000001 and over.remaining == -0.000001)
		local unknown=firstRoute(changedAction(2,"amount",nil))
		check(unknown and unknown.gate == -1 and unknown.totalCost == nil and unknown.remaining == nil)
		local premature=firstRoute(changedAction(1,"earliest",last))
		check(premature and premature.gate == 0)
		local incomplete=copy(states); incomplete[last]=copy(states[last]); incomplete[last].ring=nil
		local missingCarry=firstRoute(nil,incomplete)
		check(missingCarry and missingCarry.gate == -1 and missingCarry.finalScore == early.finalScore)
		local mismatch=copy(states); mismatch[last]=copy(states[last]); mismatch[last].ring=copy(states[last].ring)
		mismatch[last].ring.key="gem"
		check(firstRoute(nil,mismatch).gate == -1)
		mismatch[last].ring.key="ring"; mismatch[last].ring.preservation=6
		check(firstRoute(nil,mismatch).gate == -1)
		check(not rank(changedAction(2,"slot","Ring 1")))
		check(not rank(nil,nil,{route("duplicate",{"ring"},{"ring"})}))
		check(not rank(nil,nil,{route("unknown_action",{"bogus"},{})}))
		check(not rank(nil,nil,{routes[1],routes[1]}))
		check(not rank(nil,nil,{{id="gap",checkpoints={{level=last,actions=full}}}}))
		check(not rank(nil,nil,{route("sparse",{[2]="ring"},{})}))
		check(not progression.rankRoadmaps(0,level,last,actions,states,routes))
		check(not progression.rankRoadmaps(1,level,level+7,actions,states,routes))
		stats[prefix.."NativeEvaluated"],stats[prefix.."RoutesEvaluated"]=evaluated,#ranked.rows
		stats[prefix.."Checks"],stats[prefix.."Passed"],stats[prefix.."Failed"]=checks,checks-failed,failed
		stats[prefix.."Test"]=failed == 0 and 1 or 0
		d.stage=50
		return stats
	end,snapshot)
	record(reason,audit)
	assert(result and audit.categories == 7 and audit.unchanged == 1,
		"roadmap progression fixture unavailable: "..tostring(reason))
	result.AIProgressionRoadmapPreservationCategories=audit.categories
	result.AIProgressionRoadmapPreservationMet=audit.unchanged
	report.baseline=result
end

-- Public offline progression request. All native state prefixes are
-- generated locally from the catalog; raw items never leave in reports.
function TradeQueryClass:RunAIProgressionRequest(build,request,report)
	local progression=require("Modules.AIProgression")
	local budget=require("Modules.AIBudget")
	local snapshot=self.AIProgressionPreservationSnapshot
	local payload,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
		local plan,catalog=progression.requestPlan(request)
		if not plan or build.characterLevel~=request.expectedLevel
			or build.spec:CountAllocNodes()~=request.expectedPointsUsed then return nil,12 end
		local calcs=build.calcsTab.calcs
		local expected=snapshot(build)
		local states,refs,rows={},{},{}
		local function guarded(fn)
			local row,why,a=bridgeGuardGemEvaluation(build,expected,fn,snapshot)
			if a.categories~=7 or a.unchanged~=1 or not row and why==21 then return nil,why or 20 end
			if not row then return {gate=-1,preservation=7} end
			row.preservation=a.categories
			return row
		end
		for _,p in ipairs(plan) do
			local row,why=guarded(function()
				if p.key=="reference" then
					local out,native,override=calcs.getAIProgressionLevelOutput(build,p.level)
					if not out then return nil,native end
					local ref=bridgeGemRankSnapshot(build,out,native,override,native)
					ref.native,ref.level,ref.score=native,p.level,bridgePassiveScore(out,out)
					ref.compat=bridgeGemRankCompatibility(ref.stats)
					ref.resources=bridgeGemResourceStatus(ref.stats)
					ref.structure=native.playerLevel==p.level and ref.changes==0 and ref.score==0 and 1 or 0
					ref.coverage=ref.stats.AIResourceSkillCount>0
						and ref.stats.AIResourceCalculatedCount==ref.stats.AIResourceSkillCount and 1 or 0
					ref.levelGate,ref.pointsMet,ref.gemMet=1,1,1
					ref.gate=budget.allEvidence({c=ref.compat,r=ref.resources,s=ref.structure,v=ref.coverage},{"c","r","s","v"})
					return ref
				end
				local ref=refs[p.level]
				if not ref or not ref.native then return nil,12 end
				local nodes,gem,replacements,evidence={},nil,{},{}
				for _,id in ipairs(p.ids) do
					local a=catalog[id]
					if a.kind=="passive" then nodes[#nodes+1]=a.nodeId
					elseif a.kind=="natural_gem" then gem=a
					else
						local item=new("Item"):Item(a.itemText)
						if not item or not item.base then return nil,33 end
						replacements[a.slot]=item
						evidence[a.slot]=item.requirements and item.requirements.level==a.requiredLevel or false
					end
				end
				table.sort(nodes)
				return self.AIEvaluateProgressionCombined(build,ref,nodes,gem,replacements,evidence)
			end)
			if not row then return nil,why end
			row.key,row.level=p.key,p.level
			if p.key=="reference" then refs[p.level]=row; states[p.level]={} end
			local public={key=p.key,level=p.level,gate=row.gate,preservation=row.preservation,available=0}
			if row.nativeOutput and row.score~=nil then
				public.available=1
				public.score=row.score
				public.compat,public.resources,public.structure,public.coverage=row.compat,row.resources,row.structure,row.coverage
				public.levelGate,public.pointsMet,public.gemMet=row.levelGate,row.pointsMet,row.gemMet
				public.referenceGate=p.key=="reference" and 1 or refs[p.level].gate
				public.skillCount,public.calculatedCount=row.stats.AIResourceSkillCount,row.stats.AIResourceCalculatedCount
				for _,key in ipairs({"CombinedDPS","TotalEHP","Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved"}) do
					public[key]=bridgeRecoveryNumber(row.nativeOutput[key])
					if public[key]==nil then return nil,34 end
				end
				if public.skillCount==nil or public.calculatedCount==nil then return nil,34 end
			else
				-- Missing native evidence cannot authorize a route.
				public.gate=-1
			end
			states[p.level][p.key]=public
			rows[#rows+1]=public
		end
		local ranked=progression.rankRoadmaps(request.maxChaos,request.expectedLevel,request.targetLevel,
			request.actions,states,request.routes)
		if not ranked then return nil,35 end
		return {expectedLevel=request.expectedLevel,expectedPointsUsed=request.expectedPointsUsed,
			targetLevel=request.targetLevel,maxChaos=request.maxChaos,states=rows,roadmaps=ranked}
	end,snapshot)
	assert(payload and audit.categories==7 and audit.unchanged==1,"progression transaction unavailable: "..tostring(reason))
	payload.preservation=audit.categories
	for k,v in pairs(payload) do report[k]=v end
end

-- Future-level same-gem progression, using the existing native gem ranking.
-- All candidates are independent alternatives at the same target level.
function TradeQueryClass:RunAIGemProgressionFixture(build, request, report)
	local d = {stage=1,reason=0,errorLine=0,categories=0,category=0}
	report.diagnostic = d
	local snapshot = self.AIProgressionPreservationSnapshot
	local function recordAudit(reason,audit)
		if d.reason == 0 then
			d.reason = reason or 0
			d.errorLine = audit.errorLine or 0
			d.categories = audit.categories
			d.category = audit.category
		end
	end
	local result,reason,audit = bridgeGuardGemEvaluation(build,nil,function()
		d.stage = 2
		local calcs = build.calcsTab.calcs
		local _,base = build.calcsTab:GetMiscCalculator()
		local level = build.characterLevel
		if type(base) ~= "table" or type(base.Life) ~= "number" or level >= 100 then return nil,12 end
		local target = level+1
		local stats = bridgeSnapshot(base)
		stats.CharacterLevel = level
		stats.AIProgressionGemTargetLevel = target
		local checks,failed = 0,0
		local function check(value)
			checks = checks+1
			if not value then
				failed = failed+1
				if failed <= 16 then stats["AIProgressionGemFailedCheck"..failed] = checks end
			end
		end
		local expected = snapshot(build)
		local main = build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.mainSkill
		if not main then return nil,15 end
		local active,crit,aura
		for i,group in ipairs(build.skillsTab.socketGroupList) do
			for j,gem in ipairs(group.gemList) do
				local id = gem.gemData and gem.gemData.grantedEffectId
				local row = {group=i,index=j,gem=gem}
				if group == main.socketGroup and gem == main.activeEffect.srcInstance and id == "Sunder" then active = row end
				if group == main.socketGroup and id == "SupportIncreasedCriticalStrikes" then crit = row end
				if id == "FleshAndStone" and gem.enabled then
					if aura then return nil,12 end
					aura = row
				end
			end
		end
		if not active or not crit or not aura then return nil,12 end
		d.stage = 3
		local function plan(t,row,l,q,id)
			return calcs.getAIProgressionGemPlan(build,t,row.group,row.index,id or row.gem.gemId,l,q)
		end
		local old = crit.gem
		local quality = math.min(20,old.quality+5)
		if quality <= old.quality or old.level >= old.gemData.naturalMaxLevel
			or active.gem.level >= active.gem.gemData.naturalMaxLevel
			or aura.gem.level >= aura.gem.gemData.naturalMaxLevel then return nil,14 end
		local proposals = {
			{id="support_level",row=crit,level=old.level+1,quality=old.quality},
			{id="support_quality",row=crit,level=old.level,quality=quality},
			{id="support_both",row=crit,level=old.level+1,quality=quality},
			{id="active_level",row=active,level=active.gem.level+1,quality=active.gem.quality},
			{id="aura_level",row=aura,level=aura.gem.level+1,quality=aura.gem.quality},
		}
		local function reject(t,row,l,q,code,id)
			local p,why = plan(t,row,l,q,id)
			check(not p and why == code)
		end
		reject(level-1,crit,old.level+1,old.quality,10)
		reject(101,crit,old.level+1,old.quality,10)
		reject(level+0.5,crit,old.level+1,old.quality,10)
		reject("79",crit,old.level+1,old.quality,10)
		reject(target,{group=0,index=crit.index,gem=old},old.level+1,old.quality,11)
		reject(target,{group=crit.group,index=0,gem=old},old.level+1,old.quality,11)
		reject(target,crit,old.level+1,old.quality,12,"invalid-gem")
		reject(target,crit,old.level-1,old.quality,14)
		reject(target,crit,old.level,old.quality-1,14)
		reject(target,crit,old.gemData.naturalMaxLevel+1,old.quality,14)
		reject(target,crit,old.level,21,14)
		reject(target,crit,old.level+0.5,old.quality,14)
		reject(target,crit,old.level,old.quality,17)
		for _,p in ipairs(proposals) do
			local prepared = plan(target,p.row,p.level,p.quality)
			check(prepared and prepared.changed ~= p.row.gem and prepared.groups ~= build.skillsTab.socketGroupList
				and prepared.changed.gemId == p.row.gem.gemId and prepared.changed.level == p.level
				and prepared.changed.quality == p.quality and prepared.changed.reqLevel <= target)
		end
		d.stage = 5
		local reference,why,refAudit = bridgeGuardGemEvaluation(build,expected,function()
			local out,native,override = calcs.getAIProgressionLevelOutput(build,target)
			if not out then return nil,native end
			local row = bridgeGemRankSnapshot(build,out,native,override,native)
			row.id,row.native = "reference",native
			return row
		end,snapshot)
		if not reference or refAudit.categories ~= 7 or refAudit.unchanged ~= 1 then
			recordAudit(why or 20,refAudit); return nil,why or 20
		end
		check(reference.native.playerLevel == target)
		check(reference.changes == 0 and bridgeGemRankCompatibility(reference.stats) == 1)
		check(bridgeGemResourceStatus(reference.stats) == 1)
		check(reference.stats.AIResourceSkillCount > 0
			and reference.stats.AIResourceCalculatedCount == reference.stats.AIResourceSkillCount)
		stats.AIProgressionGemReferencePreservation = refAudit.categories
		for _,key in ipairs({"CombinedDPS","TotalEHP","Life","LifeUnreserved","ManaUnreserved"}) do
			stats["AIProgressionGemReference"..key] = bridgeRecoveryNumber(reference.nativeOutput[key])
		end
		local candidates = {}
		for i,p in ipairs(proposals) do
			d.stage = 10+i
			local prefix = "AIProgressionGemRow"..i
			local original = p.row.gem
			local row,why,rowAudit = bridgeGuardGemEvaluation(build,expected,function()
				local out,native,override = calcs.getAIProgressionGemOutput(build,target,p.row.group,p.row.index,
					original.gemId,p.level,p.quality)
				if not out then return nil,native end
				local evidence = bridgeGemRankSnapshot(build,out,native,override,reference.native)
				evidence.id,evidence.native,evidence.prefix = p.id,native,prefix
				return evidence
			end,snapshot)
			if not row or rowAudit.categories ~= 7 or rowAudit.unchanged ~= 1 then
				recordAudit(why or 20,rowAudit); return nil,why or 20
			end
			local n,s = row.native,row.stats
			local changed = n.changedGem
			local oldMain,newMain = reference.native.mainSkill,n.mainSkill
			local structure = n.playerLevel == target and n.enemyLevel == reference.native.enemyLevel
				and n.extraPoints == reference.native.extraPoints
				and oldMain and newMain and oldMain.activeEffect.grantedEffect.id == newMain.activeEffect.grantedEffect.id
				and row.changes == 1 and s.AIGemItemsMet == 1
			check(structure)
			check(changed and changed ~= original and changed.gemId == original.gemId
				and changed.level == p.level and changed.quality == p.quality)
			check(changed.reqLevel == original.gemData.grantedEffect.levels[p.level].levelRequirement
				and changed.reqLevel <= target)
			check(n.progressionGem.oldLevel == original.level and n.progressionGem.oldQuality == original.quality)
			check(s.AIResourceSkillCount == reference.stats.AIResourceSkillCount
				and s.AIResourceCalculatedCount == s.AIResourceSkillCount)
			check(s.AIGemRequirementsMet == 1 or s.AIGemRequirementsMet == 0 or s.AIGemRequirementsMet == -1)
			check(bridgeGemResourceStatus(s) == 1 or bridgeGemResourceStatus(s) == 0 or bridgeGemResourceStatus(s) == -1)
			stats[prefix.."Group"] = p.row.group
			stats[prefix.."Gem"] = p.row.index
			stats[prefix.."OldLevel"] = original.level
			stats[prefix.."OldQuality"] = original.quality
			stats[prefix.."Level"] = p.level
			stats[prefix.."Quality"] = p.quality
			stats[prefix.."RequiredLevel"] = changed.reqLevel
			stats[prefix.."ReqStr"] = changed.reqStr
			stats[prefix.."ReqDex"] = changed.reqDex
			stats[prefix.."ReqInt"] = changed.reqInt
			stats[prefix.."Preservation"] = rowAudit.categories
			stats[prefix.."StructureMet"] = structure and 1 or 0
			-- A native structural mismatch can never enter the ranker.
			if not structure then return nil,15 end
			for _,key in ipairs({"CombinedDPS","TotalEHP","Life","LifeUnreserved","ManaUnreserved"}) do
				stats[prefix..key] = bridgeRecoveryNumber(row.nativeOutput[key])
				check(stats[prefix..key] ~= nil)
			end
			for _,key in ipairs({"AttributeRequirementsMet","AIGemRequirementsMet","AIGemSocketsMet",
				"AIGemSupportsMet","AIGemActiveSkillsMet","AIGemTriggersMet","AIResourceSkillCount",
				"AIResourceCalculatedCount","AIGemResourceReservationMet","AIManaFullPoolBurstMargin",
				"AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin"}) do
				stats[prefix..key] = bridgeRecoveryNumber(s[key])
			end
			candidates[#candidates+1] = row
		end
		d.stage = 40
		-- Reuse the established weights and gem ranker, with the future-level
		-- reference instead of the current-level baseline.
		local ranked = bridgeRankGems(reference,candidates)
		check(#ranked == #proposals+1 and reference.score == 0)
		local eligible = 0
		for _,row in ipairs(candidates) do
			local s = row.stats
			for _,key in ipairs({"AIGemRank","AIGemCompatibility","AIGemResourceStatus","AIGemWeightedGain",
				"AIGemRecommendationEligible","AIGemScoreKnown","AIGemChanges"}) do
				stats[row.prefix..key] = bridgeRecoveryNumber(s[key])
			end
			check(s.AIGemScoreKnown == 1 and s.AIGemChanges == 1)
			local expectedEligible = s.AIGemCompatibility == 1 and s.AIGemResourceStatus == 1
				and row.score and row.score > 1e-6 and 1 or 0
			check(s.AIGemRecommendationEligible == expectedEligible)
			if s.AIGemRecommendationEligible == 1 then eligible = eligible+1 end
		end
		stats.AIProgressionGemReferenceRank = reference.stats.AIGemRank
		for _,row in ipairs(ranked) do
			if row.stats.AIGemRecommendationEligible == 1 then
				for i,p in ipairs(proposals) do if p.id == row.id then stats.AIProgressionGemBestRow = i end end
				break
			end
		end
		stats.AIProgressionGemEvaluated = #candidates
		stats.AIProgressionGemEligible = eligible
		stats.AIProgressionGemChecks = checks
		stats.AIProgressionGemPassed = checks-failed
		stats.AIProgressionGemFailed = failed
		stats.AIProgressionGemTest = failed == 0 and #candidates == #proposals and 1 or 0
		d.stage = 50
		return stats
	end,snapshot)
	recordAudit(reason,audit)
	assert(result and audit.categories == 7 and audit.unchanged == 1,
		"gem progression fixture unavailable: "..tostring(reason))
	result.AIProgressionGemPreservationCategories = audit.categories
	result.AIProgressionGemPreservationMet = audit.unchanged
	report.baseline = result
end

function TradeQueryClass:RunAIProgressionFixture(build, request, report)
	-- Compare a bounded sample of native shortest paths at future levels.
	-- The unchanged build at each target level is the marginal reference.
	if request.kind == "analysis" and request.id == "jug-progression-passive-20261203-04" then
		-- Fixed numeric error-only payload: no character stats or raw errors.
		local passiveFailureDiagnostic = {stage=1,reason=0,errorLine=0,categories=0,category=0}
		report.diagnostic = passiveFailureDiagnostic
		local progression = require("Modules.AIProgression")
		local diagnostic = {AIProgressionPassiveStage=1}
		local function stage(n)
			diagnostic.AIProgressionPassiveStage = n
			passiveFailureDiagnostic.stage = n
		end
		local function record(key,value)
			if type(value) == "number" and value == value and math.abs(value) < math.huge then
				diagnostic["AIProgressionPassive"..key] = value
			end
		end
		local progressionSnapshot = self.AIProgressionPreservationSnapshot
		local stats, reason, audit = bridgeGuardGemEvaluation(build,nil,function()
			stage(2)
			local _, output = build.calcsTab:GetMiscCalculator()
			if type(output) ~= "table" or type(output.Life) ~= "number" then return nil,2 end
			local calcs, spec, level = build.calcsTab.calcs, build.spec, build.characterLevel
			if level > 98 then return nil,12 end
			local used,ceiling = spec:CountAllocNodes(),build:GetAIPassivePointCeiling()
			if not ceiling or used > ceiling then return nil,12 end
			stage(3)
			local result = bridgeSnapshot(output)
			result.CharacterLevel = level
			result.AIProgressionPassiveUsed = used
			result.AIProgressionPassiveCeiling = ceiling
			local checks,failed = 0,0
			local function check(value)
				checks = checks+1
				if not value then
					failed = failed+1
					if failed <= 16 then result["AIProgressionPassiveFailedCheck"..failed] = checks end
				end
			end
			stage(4)
			local expected = progressionSnapshot(build)
			-- Deterministic test sample, not a claim of exhaustive optimisation.
			local ids = {}
			for id,node in pairs(spec.nodes) do
				if not node.alloc and (node.pathDist == 1 or node.pathDist == 2) then ids[#ids+1] = id end
			end
			table.sort(ids)
			stage(5)
			record("PathNodesScanned",#ids)
			local paths = {{},{}}
			for _,id in ipairs(ids) do
				local distance = spec.nodes[id].pathDist
				if #paths[distance] < 2 then
					local add,details = calcs.getAIProgressionPassivePath(build,level+distance,id)
					record("PathLastNode",id)
					record("PathLastDistance",distance)
					if not add then
						local code = type(details) == "number" and details or 99
						local key = "AIProgressionPassivePathReject"..distance.."Code"..code
						diagnostic[key] = (diagnostic[key] or 0)+1
					end
					if add and #add == distance then
						paths[distance][#paths[distance]+1] = {target=id,add=add}
					end
				end
				if #paths[1] == 2 and #paths[2] == 2 then break end
			end
			record("PathCount1",#paths[1]); record("PathCount2",#paths[2])
			if #paths[1] ~= 2 or #paths[2] ~= 2 then return nil,14 end
			stage(6)
			local function reject(target,add,code)
				local out,why = calcs.getAIProgressionPassiveOverride(build,target,add)
				if out or why ~= code then
					record("RejectExpected"..(checks+1),code)
					record("RejectActual"..(checks+1),out and 0 or why or 99)
				end
				check(not out and why == code)
			end
			local one,two = paths[1][1],paths[2][1]
			reject(level,one.add,13)
			reject(level+1,two.add,13)
			reject(level+2,{two.target},14)
			reject(level+2,{one.target,one.target},11)
			reject(level+2,{},11)
			reject(level+2,{[2]=one.target},11)
			reject(level-1,one.add,10)
			reject(101,one.add,10)
			reject(level+0.5,one.add,10)
			reject(level+2,{spec.curClass.startNodeId},11)
			local evaluated = 0
			for distance=1,2 do
				stage(10+distance)
				local targetLevel = level+distance
				local group = "AIProgressionPassiveGroup"..distance
				result[group.."Level"] = targetLevel
				local reference,why,refAudit = bridgeGuardGemEvaluation(build,expected,function()
					local out,native,override = calcs.getAIProgressionLevelOutput(build,targetLevel)
					if not out then return nil,native end
					local evidence = bridgeGemRankSnapshot(build,out,native,override,native)
					local score = bridgePassiveScore(out,out)
					local gate = bridgeReservationAll({bridgeGemRankCompatibility(evidence.stats),
						bridgeGemResourceStatus(evidence.stats), score == 0 and 1 or -1})
					return {id="reference",level=targetLevel,points=0,score=score,
						gate=gate,output=out,native=native,stats=evidence.stats}
				end,progressionSnapshot)
				record("ReferenceReason"..distance,why or 0)
				record("ReferenceErrorLine"..distance,refAudit.errorLine or 0)
				record("ReferenceAudit"..distance,refAudit.unchanged)
				if not reference or refAudit.categories ~= 7 or refAudit.unchanged ~= 1 then
					passiveFailureDiagnostic.reason = why or 20
					passiveFailureDiagnostic.errorLine = refAudit.errorLine or 0
					passiveFailureDiagnostic.categories = refAudit.categories
					passiveFailureDiagnostic.category = refAudit.category
					return nil,why or 20
				end
				check(reference.gate == 1)
				result[group.."ReferenceGate"] = reference.gate
				result[group.."ReferenceDPS"] = reference.output.CombinedDPS
				result[group.."ReferenceEHP"] = reference.output.TotalEHP
				result[group.."ReferenceLife"] = reference.output.Life
				local candidates = {}
				for i,proposal in ipairs(paths[distance]) do
					stage(20+distance*2+i)
					local prefix = group.."Candidate"..i
					result[prefix.."TargetNode"] = proposal.target
					for j,id in ipairs(proposal.add) do result[prefix.."Node"..j] = id end
					local row,why,rowAudit = bridgeGuardGemEvaluation(build,expected,function()
						local out,details,override = calcs.getAIProgressionPassiveOutput(build,targetLevel,proposal.add)
						if not out then return nil,details end
						local native = details.native
						local evidence = bridgeGemRankSnapshot(build,out,native,override,reference.native)
						local score = bridgePassiveScore(reference.output,out)
						local main,old = native.mainSkill,reference.native.mainSkill
						local sameMain = main and old and main.activeEffect.grantedEffect.id == old.activeEffect.grantedEffect.id
						local structure = native.playerLevel == targetLevel and native.enemyLevel == reference.native.enemyLevel
							and sameMain and evidence.changes == 0 and evidence.stats.AIGemItemsMet == 1
						local gate = bridgeReservationAll({bridgeGemRankCompatibility(evidence.stats),
							bridgeGemResourceStatus(evidence.stats),structure and 1 or 0})
						return {id=tostring(proposal.target),level=targetLevel,points=details.pointsAdded,
							score=score,gate=gate,output=out,details=details,stats=evidence.stats,
							structure=structure,prefix=prefix}
					end,progressionSnapshot)
					record("CandidateReason"..distance..i,why or 0)
					record("CandidateErrorLine"..distance..i,rowAudit.errorLine or 0)
					record("CandidateAudit"..distance..i,rowAudit.unchanged)
					if rowAudit.categories ~= 7 or rowAudit.unchanged ~= 1 then
						passiveFailureDiagnostic.reason = why or 20
						passiveFailureDiagnostic.errorLine = rowAudit.errorLine or 0
						passiveFailureDiagnostic.categories = rowAudit.categories
						passiveFailureDiagnostic.category = rowAudit.category
						return nil,20
					end
					result[prefix.."Preservation"] = rowAudit.categories
					check(row ~= nil)
					if not row then result[prefix.."Reason"] = why or 99
					else
						evaluated = evaluated+1
						local d,s = row.details,row.stats
						result[prefix.."Points"] = row.points
						result[prefix.."PointsAfter"] = d.pointsAfter
						result[prefix.."PointCeiling"] = d.pointCeiling
						result[prefix.."LevelPointsRemaining"] = d.levelPointsRemaining
						result[prefix.."Score"] = row.score
						result[prefix.."Gate"] = row.gate
						result[prefix.."Compatibility"] = bridgeGemRankCompatibility(s)
						result[prefix.."Resources"] = bridgeGemResourceStatus(s)
						result[prefix.."StructureMet"] = row.structure and 1 or 0
						result[prefix.."SkillCount"] = s.AIResourceSkillCount
						result[prefix.."CalculatedCount"] = s.AIResourceCalculatedCount
						for _,key in ipairs({"CombinedDPS","TotalEHP","Life","ManaUnreserved"}) do
							result[prefix..key] = bridgeRecoveryNumber(row.output[key])
							check(result[prefix..key] ~= nil)
						end
						check(row.points == distance and d.pointsAfter == used+distance)
						check(d.pointCeiling == ceiling+distance and d.levelPointsRemaining == 0 and d.refundsRequired == 0)
						check(d.baselineNativeExtra == d.candidateNativeExtra)
						check(row.structure)
						check(s.AIResourceSkillCount == reference.stats.AIResourceSkillCount
							and s.AIResourceCalculatedCount == s.AIResourceSkillCount)
						check(row.score ~= nil)
						candidates[#candidates+1] = row
					end
				end
				stage(30+distance)
				local ranked = progression.rankPassives(reference,candidates)
				check(ranked and #ranked == #candidates+1)
				if ranked then
					result[group.."ReferenceRank"] = reference.rank
					for _,row in ipairs(candidates) do
						result[row.prefix.."Rank"] = row.rank
						result[row.prefix.."Eligible"] = row.eligible
						result[row.prefix.."PerPoint"] = row.perPoint
						check(row.eligible == ((row.gate == 1 and reference.gate == 1 and row.score and row.score > 1e-6) and 1 or 0))
					end
					for _,row in ipairs(ranked) do
						if row.eligible == 1 then result[group.."BestNode"] = tonumber(row.id); break end
					end
				end
			end
			stage(40)
			check(evaluated == 4)
			-- Verify ranking rejects mixed target levels and duplicate identities;
			-- missing/failed native evidence cannot beat a valid reference.
			local ref = {id="reference",level=79,points=0,score=0,gate=1}
			local good = {id="a",level=79,points=1,score=2,gate=1}
			local bad = {id="b",level=79,points=1,score=100,gate=0}
			local unknown = {id="c",level=79,points=1,gate=-1}
			local ranked = progression.rankPassives(ref,{bad,good,unknown})
			check(ranked and ranked[1] == good and ranked[2] == ref and good.eligible == 1 and bad.eligible == 0 and unknown.eligible == 0)
			check(not progression.rankPassives(ref,{good,good}))
			check(not progression.rankPassives(ref,{{id="d",level=80,points=1,score=1,gate=1}}))
			result.AIProgressionPassiveEvaluated = evaluated
			result.AIProgressionPassiveChecks = checks
			result.AIProgressionPassiveFailed = failed
			result.AIProgressionPassivePassed = checks-failed
			result.AIProgressionPassiveTest = failed == 0 and 1 or 0
			stage(50)
			return result
		end,progressionSnapshot)
		-- If preservation fails, keep the existing hard error and never
		-- publish a candidate or baseline. If preserved, a diagnostic-only
		-- analysis can report the reason without certifying a calculation.
		if passiveFailureDiagnostic.reason == 0 then
			passiveFailureDiagnostic.reason = reason or 0
			passiveFailureDiagnostic.errorLine = audit.errorLine or 0
			passiveFailureDiagnostic.categories = audit.categories
			passiveFailureDiagnostic.category = audit.category
		end
		assert(audit.categories == 7 and audit.unchanged == 1,
			"progression passive preservation unavailable: "..tostring(reason)
			.." stage "..diagnostic.AIProgressionPassiveStage.." category "..tostring(audit.category))
		if not stats then
			stats = {CharacterLevel=build.characterLevel, AIProgressionPassiveTest=-1,
				AIProgressionPassiveDiagnosticOnly=1, AIProgressionPassiveChecks=0,
				AIProgressionPassivePassed=0, AIProgressionPassiveFailed=0}
		end
		record("Reason",reason or 0)
		record("ErrorLine",audit.errorLine or 0)
		for key,value in pairs(diagnostic) do stats[key] = value end
		stats.AIProgressionPassivePreservationCategories = audit.categories
		stats.AIProgressionPassivePreservationMet = audit.unchanged
		report.baseline = stats
		return
	end
	-- Level-only progression fixture. All native passes use detached groups
	-- and the same calculator-only player level; never update the saved build.
	if request.kind == "analysis" and request.id == "jug-progression-level-20261203-01" then
		local progression = require("Modules.AIProgression")
		local stats, reason, audit = bridgeGuardGemEvaluation(build,nil,function()
			local _, output = build.calcsTab:GetMiscCalculator()
			if type(output) ~= "table" or type(output.Life) ~= "number" then return nil,2 end
			local reference, why, refAudit = bridgeGemReference(build)
			if not reference or refAudit.categories ~= 7 or refAudit.unchanged ~= 1 then return nil,why or 20 end
			local calcs = build.calcsTab.calcs
			local level = build.characterLevel
			local used, asc, secondary = build.spec:CountAllocNodes()
			local ceiling = build:GetAIPassivePointCeiling()
			local extra = build.calcsTab.mainOutput.ExtraPoints or 0
			local nativeExtra = build.calcsTab.mainEnv.modDB:Sum("BASE",nil,"ExtraPoints")
			local result = bridgeSnapshot(output)
			result.CharacterLevel = level
			local checks, failed = 0, 0
			local function check(value)
				checks = checks + 1
				if not value then
					failed = failed + 1
					if failed <= 16 then result["AIProgressionLevelFailedCheck"..failed] = checks end
				end
			end
			local basePoints = progression.points(level,used,asc,secondary,ceiling,extra,nativeExtra)
			local baseMatch = progression.reference(output,reference.nativeOutput,bridgePassiveScore(output,reference.nativeOutput))
			check(basePoints.AIProgressionPointCeilingMet == 1)
			check(baseMatch.AIProgressionReferenceMet == 1)
			check(bridgeGemRankCompatibility(reference.stats) == 1)
			check(bridgeGemResourceStatus(reference.stats) == 1)
			result.AIProgressionLevelReferenceMet = baseMatch.AIProgressionReferenceMet
			result.AIProgressionLevelReferenceCeiling = ceiling
			result.AIProgressionLevelReferenceUsed = used
			result.AIProgressionLevelReferenceEnemy = reference.native.enemyLevel
			if not ceiling then return nil,12 end
			local expected = bridgeBudgetPreservationSnapshot(build)
			local count, seen = 0, {}
			for _, target in ipairs({level,math.min(100,level+1),math.min(100,level+5),100}) do
				if not seen[target] then
					seen[target] = true
					count = count + 1
					local prefix = "AIProgressionLevelRow"..count
					result[prefix.."Target"] = target
					local row, why, rowAudit = bridgeGuardGemEvaluation(build,expected,function()
						local out,native,override = calcs.getAIProgressionLevelOutput(build,target)
						if not out then return nil,native end
						local evaluated = bridgeGemRankSnapshot(build,out,native,override,reference.native)
						local points = progression.points(target,used,asc,secondary,ceiling+target-level,extra,native.extraPoints)
						return {output=out,native=native,stats=evaluated.stats,points=points,
							changes=evaluated.changes,score=bridgePassiveScore(reference.nativeOutput,out)}
					end,bridgeBudgetPreservationSnapshot)
					if rowAudit.categories ~= 7 or rowAudit.unchanged ~= 1 then return nil,20 end
					result[prefix.."Preservation"] = rowAudit.categories
					check(row ~= nil)
					if not row then result[prefix.."Reason"] = why or 99
					else
						local n,s,p = row.native,row.stats,row.points
						result[prefix.."NativeLevel"] = n.playerLevel
						result[prefix.."EnemyLevel"] = n.enemyLevel
						result[prefix.."PointCeiling"] = p.AIProgressionPointCeiling
						result[prefix.."PointHeadroom"] = p.AIProgressionPointHeadroom
						result[prefix.."NewLevelPoints"] = target-level
						result[prefix.."ExtraPoints"] = n.extraPoints
						result[prefix.."Score"] = row.score
						result[prefix.."Compatibility"] = bridgeGemRankCompatibility(s)
						result[prefix.."Resources"] = bridgeGemResourceStatus(s)
						result[prefix.."GemChanges"] = row.changes
						local originalMain = reference.native.mainSkill
						local main = n.mainSkill
						local mainMet = main and originalMain and main.activeEffect.grantedEffect.id == originalMain.activeEffect.grantedEffect.id
						result[prefix.."MainSkillMet"] = mainMet and 1 or 0
						check(n.playerLevel == target)
						check(n.enemyLevel == reference.native.enemyLevel)
						check(p.AIProgressionPointContextKnown == 1 and p.AIProgressionPointCeilingMet == 1)
						check(p.AIProgressionPointHeadroom == ceiling-used+target-level)
						check(p.AIProgressionPointsUsed == used and n.extraPoints == nativeExtra)
						check(s.AIGemItemsMet == 1 and row.changes == 0)
						check(mainMet)
						check(result[prefix.."Compatibility"] == 1)
						check(result[prefix.."Resources"] == 1)
						check(s.AIResourceSkillCount == reference.stats.AIResourceSkillCount
							and s.AIResourceCalculatedCount == s.AIResourceSkillCount and s.AIResourceSkillCount > 0)
						check(row.score ~= nil)
						for _,key in ipairs({"CombinedDPS","TotalEHP","Life","Mana","LifeReserved","ManaReserved",
							"LifeUnreserved","ManaUnreserved"}) do
							local value = bridgeRecoveryNumber(row.output[key])
							result[prefix..key] = value
							check(value ~= nil)
						end
						for _,key in ipairs({"AIResourceSkillCount","AIResourceCalculatedCount","AIManaFullPoolBurstMargin",
							"AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin"}) do
							result[prefix..key] = bridgeRecoveryNumber(s[key])
						end
						if target == level then
							local matched = progression.reference(reference.nativeOutput,row.output,row.score)
							result[prefix.."SameLevelMatch"] = matched.AIProgressionReferenceMatched
							check(matched.AIProgressionReferenceMet == 1)
						end
					end
				end
			end
			for _,bad in ipairs({level-1,101,level+0.5,"90",math.huge,0/0,false}) do
				local rejected, code = calcs.getAIProgressionLevelOutput(build,bad)
				check(rejected == nil and code == 11)
			end
			local rejected, code = calcs.getAIProgressionLevelOutput(build,nil)
			check(rejected == nil and code == 11)
			result.AIProgressionLevelRows = count
			result.AIProgressionLevelChecks = checks
			result.AIProgressionLevelFailed = failed
			result.AIProgressionLevelPassed = checks-failed
			result.AIProgressionLevelTest = failed == 0 and 1 or 0
			return result
		end,bridgeBudgetPreservationSnapshot)
		assert(stats and audit.categories == 7 and audit.unchanged == 1,
			"progression level fixture unavailable: "..tostring(reason))
		stats.AIProgressionLevelPreservationCategories = audit.categories
		stats.AIProgressionLevelPreservationMet = audit.unchanged
		report.baseline = stats
		return
	end
	-- First progression fixture: guarded native starting state only.
	-- No legacy analysis fixtures, level changes, allocations or trade calls.
	if request.kind == "analysis" and request.id == "jug-progression-baseline-20261203-01" then
		local progression = require("Modules.AIProgression")
		local stats, reason, audit = bridgeGuardGemEvaluation(build,nil,function()
			local _, output = build.calcsTab:GetMiscCalculator()
			if type(output) ~= "table" or type(output.Life) ~= "number" then return nil,2 end
			local reference, why, refAudit = bridgeGemReference(build)
			if not reference or refAudit.categories ~= 7 or refAudit.unchanged ~= 1 then return nil,why or 20 end
			local result = bridgeSnapshot(output)
			result.CharacterLevel = build.characterLevel
			local used, ascUsed, secondaryUsed = build.spec:CountAllocNodes()
			local mainOutput, mainEnv = build.calcsTab.mainOutput, build.calcsTab.mainEnv
			if not mainOutput or not mainEnv or not mainEnv.modDB then return nil,2 end
			local nativeExtra = mainEnv.modDB:Sum("BASE",nil,"ExtraPoints")
			for key,value in pairs(progression.points(build.characterLevel,used,ascUsed,secondaryUsed,
				build:GetAIPassivePointCeiling(),mainOutput.ExtraPoints or 0,nativeExtra)) do result[key] = value end
			for key,value in pairs(progression.reference(output,reference.nativeOutput,
				bridgePassiveScore(output,reference.nativeOutput))) do result[key] = value end
			result.AIProgressionCompatibility = bridgeGemRankCompatibility(reference.stats)
			result.AIProgressionResources = bridgeGemResourceStatus(reference.stats)
			for _,key in ipairs({"LifeReserved","ManaReserved"}) do result[key] = bridgeRecoveryNumber(output[key]) end
			for _,key in ipairs({"AIResourceSkillCount","AIResourceCalculatedCount","AIResourceManaComplete",
				"AIResourceLifeComplete","AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin",
				"AIRecoveryLifeAllRatesCombatMargin","AIGemResourceLifeBurstMargin","AIGemResourceActivationMet",
				"AIGemResourceReservationMet"}) do result[key] = bridgeRecoveryNumber(reference.stats[key]) end
			return result
		end,bridgeBudgetPreservationSnapshot)
		assert(stats and audit.categories == 7 and audit.unchanged == 1,
			"progression baseline unavailable: "..tostring(reason))
		stats.AIProgressionPreservationCategories = audit.categories
		stats.AIProgressionPreservationMet = audit.unchanged
		stats.AIProgressionBaselineGate = progression.gate(stats)
		local checks, failed = 0, 0
		local function check(value)
			checks = checks + 1
			if not value then
				failed = failed + 1
				if failed <= 16 then stats["AIProgressionFailedCheck"..failed] = checks end
			end
		end
		check(stats.AIProgressionPointContextKnown == 1)
		check(stats.AIProgressionLevel == stats.CharacterLevel)
		check(stats.AIProgressionPointCeilingMet == 1)
		check(stats.AIProgressionPointHeadroom == stats.AIProgressionPointCeiling - stats.AIProgressionPointsUsed)
		check(stats.AIProgressionReferenceKnown == 1)
		check(stats.AIProgressionReferenceCompared == 8 and stats.AIProgressionReferenceMatched == 8)
		check(stats.AIProgressionReferenceMet == 1)
		check(stats.AIProgressionPreservationMet == 1 and stats.AIProgressionPreservationCategories == 7)
		check(stats.AIProgressionBaselineGate == 1)
		-- Disposable evidence tables exercise the new accounting and gate,
		-- not the previously completed native candidate calculators.
		local function points(...) return progression.points(...) end
		local exact = points(78,100,8,0,100,0,0)
		check(exact.AIProgressionPointContextKnown == 1 and exact.AIProgressionPointHeadroom == 0 and exact.AIProgressionPointCeilingMet == 1)
		local over = points(78,101,8,0,100,0,0)
		check(over.AIProgressionPointContextKnown == 1 and over.AIProgressionPointHeadroom == -1 and over.AIProgressionPointCeilingMet == 0)
		for _,row in ipairs({points(0,0,0,0,23,0,0),points(78,100,8,9,100,0,0),
			points(78,100,8,0,100,1,0),points(78,100,8,0,76,0,0),
			points(78,99.5,8,0,100,0,0),points(78,100,8,0,nil,0,0),
			points(78,100,8,0,100,0,math.huge)}) do
			check(row.AIProgressionPointContextKnown == 0 and row.AIProgressionPointCeilingMet == -1 and row.AIProgressionPointHeadroom == nil)
		end
		local a,b = {},{}
		for _,key in ipairs({"CombinedDPS","TotalEHP","Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved"}) do
			a[key],b[key] = 100,100
		end
		check(progression.reference(a,b,0).AIProgressionReferenceMet == 1)
		b.Life = 101
		check(progression.reference(a,b,0).AIProgressionReferenceMet == 0)
		b.Mana = nil
		check(progression.reference(a,b,nil).AIProgressionReferenceMet == 0)
		b.Life = 100
		check(progression.reference(a,b,0).AIProgressionReferenceMet == -1)
		b.Mana = 100
		check(progression.reference(a,b,nil).AIProgressionReferenceMet == -1)
		check(progression.reference(a,b,1).AIProgressionReferenceMet == 0)
		local gates = {AIProgressionPointCeilingMet=1,AIProgressionReferenceMet=1,
			AIProgressionCompatibility=1,AIProgressionResources=1,AIProgressionPreservationMet=1}
		check(progression.gate(gates) == 1)
		gates.AIProgressionResources = -1
		check(progression.gate(gates) == -1)
		gates.AIProgressionPreservationMet = 0
		check(progression.gate(gates) == 0)
		stats.AIProgressionChecks = checks
		stats.AIProgressionFailed = failed
		stats.AIProgressionPassed = checks - failed
		stats.AIProgressionTest = failed == 0 and 1 or 0
		report.baseline = stats
		return
	end
	error("unknown progression fixture")
end

-- A remote plan is never executable evidence. Only the locally collected
-- batch (published after explicit one-use consent) enters this offline path.
local function bridgeManualTradePlanValid(request)
	if not bridgeExactFields(request,{version=true,kind=true,id=true,realm=true,league=true,slot=true,
		expectedLevel=true,maxLevel=true,maxChaos=true,maxCandidates=true,currency=true,source=true,minResistance=true}) then return false end
	local function integer(v,lo,hi) return type(v)=="number" and v>=lo and v<=hi and v%1==0 end
	return request.version==1 and request.kind=="trade_search" and request.realm=="pc"
		and request.source=="manual" and request.currency=="chaos" and bridgeSlots[request.slot]
		and integer(request.expectedLevel,1,100) and integer(request.maxLevel,1,request.expectedLevel)
		and integer(request.maxChaos,1,10) and integer(request.maxCandidates,1,10)
		and type(request.minResistance)=="table" and next(request.minResistance)==nil
end

local function bridgeReadManualBatch(dir,request)
	local file = io.open(dir.."manual-"..request.id..".json","r")
	if not file then return nil,"missing" end
	local raw=file:read(65537)
	file:close()
	if not raw or #raw>65536 then return nil,"invalid" end
	local ok,batch=pcall(dkjson.decode,raw)
	if not ok or not bridgeExactFields(batch,{version=true,plan=true,issuedAt=true,expiresAt=true,rows=true})
		or batch.version~=1 or not bridgeManualTradePlanValid(batch.plan)
		or type(batch.issuedAt)~="number" or batch.issuedAt<=0 or batch.issuedAt%1~=0
		or batch.expiresAt~=batch.issuedAt+300
		or not bridgeArraySize(batch.rows,0,request.maxCandidates) then return nil,"invalid" end
	for key,value in pairs(request) do
		if key~="minResistance" and batch.plan[key]~=value then return nil,"invalid" end
	end
	local budget=require("Modules.AIBudget")
	local candidates=setmetatable({},{__jsontype="array"})
	local seen={}
	for _,row in ipairs(batch.rows) do
		if type(row)~="table" or type(row.id)~="string" or #row.id~=64 or not row.id:match("^[0-9a-f]+$")
			or seen[row.id] or row.source~="manual" or row.realm~=request.realm or row.league~=request.league
			or row.slot~=request.slot or row.currency~="chaos" or row.manualObserved~=1
			or row.marketConfirmed~=0 or row.recommendationEligible~=0
			or type(row.observedAt)~="number" or row.observedAt%1~=0 or row.observedAt<batch.issuedAt
			or row.observedAt>=batch.expiresAt or row.observedAt>os.time()
			or type(row.itemText)~="string" or #row.itemText<1 or #row.itemText>4096
			or budget.individual(request.maxChaos,row.amount,"chaos").AIBudgetAffordable~=1
			or budget.units(row.amount)~=row.priceUnits then return nil,"invalid" end
		seen[row.id]=true
		candidates[#candidates+1]={id=row.id,itemText=row.itemText,amount=row.amount}
	end
	return {issuedAt=batch.issuedAt,expiresAt=batch.expiresAt,candidates=candidates}
end

function TradeQueryClass:RunAIManualTradeEvaluation(build,request,report,batch)
	assert(batch and os.time()>=batch.issuedAt and os.time()<batch.expiresAt,"manual approval expired")
	local result,reason=self:AIEvaluateTradeEquipment(build,request.slot,request.expectedLevel,
		request.maxLevel,request.maxChaos,batch.candidates)
	assert(result and result.preservation==7,"manual evaluation unavailable: "..tostring(reason))
	assert(os.time()>=batch.issuedAt and os.time()<batch.expiresAt,"manual evaluation expired")
	local ranking={}
	for _,row in ipairs(result.ranking.rows) do ranking[row.id]=row end
	local evaluation={reference=result.reference,referenceGate=result.referenceGate,preservation=result.preservation,
		rows=setmetatable({},{__jsontype="array"}),bestPerformance=result.bestPerformance,bestValue=result.bestValue}
	for _,row in ipairs(result.rows) do
		local rank=ranking[row.id]
		assert(rank and (row.available==0 or row.gate==rank.validation),"manual ranking mismatch")
		local out={id=row.id,available=row.available,gate=rank.validation,preservation=row.preservation,
			cost=rank.cost,remaining=rank.remaining,rank=rank.rank,validation=rank.validation,
			scenarioEligible=rank.scenarioEligible,marketConfirmed=0,recommendationEligible=0}
		if row.available==1 then
			out.score,out.perChaos,out.stats=row.score,rank.perChaos,row.stats
			out.levelGate,out.compatibility,out.resources,out.coverage=row.levelGate,row.compatibility,row.resources,row.coverage
		end
		evaluation.rows[#evaluation.rows+1]=out
	end
	-- Only fingerprints and finite native metrics leave the local machine.
	report.evaluation=evaluation
end

-- Bounded current-build assessment: reuse native reference, resource and
-- compatibility evidence. Numeric diagnostics only, no candidate changes.
-- UI reads only the current MAIN output and the latest successful guarded
-- assessment from this build session. Never invoke a calculator from Draw.
-- Current equipment presentation remains session-bound. The request/result transport remains
-- the sole authority for manual approval, validation and publication.
function TradeQueryClass:AIStoreEquipmentResult(build,request,report,batch)
	local view={build=build,revision=build.outputRevision,output=build.calcsTab.mainOutput,
		level=build.characterLevel,id=request.id,kind=request.kind,maxChaos=request.maxChaos,
		slot=request.slot,status=report.status,rows={},labels={}}
	local function label(text)
		-- Item names are local display text, not a shell argument or a command.
		local name=type(text)=="string" and text:match("^[^\r\n]+\r?\n([^\r\n]+)") or nil
		return name and name:gsub("[%c%^]"," "):sub(1,80) or nil
	end
	for _,entry in ipairs(request.offers or (batch and batch.candidates) or {}) do
		view.labels[entry.id]=label(entry.itemText)
	end
	if report.status=="ok" then
		if request.kind=="trade_search" then
			local e=report.evaluation
			if type(e)=="table" and e.preservation==7 then
				view.reference,view.referenceGate,view.preservation=e.reference,e.referenceGate,e.preservation
				view.bestPerformance,view.bestValue=e.bestPerformance,e.bestValue
				view.rows=e.rows
			else view.status="error" end
		elseif request.kind=="budget" then
			local s=report.baseline
			if type(s)=="table" and s.AIBudgetPreservationCategories==7 and s.AIBudgetPreservationMet==1 then
				view.reference,view.referenceGate,view.preservation=s,s.AIBudgetReferenceMet,7
				view.bestPerformance=report.best
				view.rows=report.allocations
			else view.status="error" end
		end
	end
	if type(view.rows)~="table" or #view.rows>16 then view.status="error"; view.rows={} end
	self.aiEquipmentResult=view
end

-- Local archive is separate from current evidence. Load in the opted-in
-- analysis poll, never from Draw; a restart never grants authority.
function TradeQueryClass:AILoadComparisonHistory(dir,build)
	local key=comparisonHistory.key(build)
	if self.aiHistoryLoaded and self.aiHistoryKey==key then return end
	self.aiHistoryLoaded=true
	self.aiHistoryKey=key
	local ok,records=pcall(comparisonHistory.load,dir,build)
	self.aiComparisonHistory=ok and records or {}
end
function TradeQueryClass:AIHistoricalComparison(build,kind)
	if self.aiHistoryKey~=comparisonHistory.key(build) or not self.aiComparisonHistory then return nil end
	local record=self.aiComparisonHistory[kind]
	if record then return record,comparisonHistory.matches(record,build) end
end
function TradeQueryClass:AIRecordComparisonHistory(dir,build,request,report)
	if report.status~="ok" then return end
	local kind,view
	if request.kind=="assessment" then kind,view="assessment",self.aiDashboardAssessment
	elseif request.kind=="budget" or request.kind=="trade_search" then kind,view="equipment",self.aiEquipmentResult
	elseif request.kind=="passive" then kind,view="passive",self.aiPassiveResult
	elseif request.kind=="gem" then kind,view="gem",self.aiGemResult
	elseif request.kind=="progression" then kind,view="progression",self.aiProgressionResult end
	if not kind or not view or view.status=="error" then return end
	self:AILoadComparisonHistory(dir,build)
	local record=comparisonHistory.store(dir,build,kind,request.id,view,report.generatedAt)
	if record then self.aiComparisonHistory[kind]=record end
end

function TradeQueryClass:AIGetEquipmentView(build)
	local view={state="not_evaluated"}
	if self.itemsTab.build~=build then return view end
	view.history,view.historyMatch=self:AIHistoricalComparison(build,"equipment")
	local pending=self.aiEquipmentPending
	if pending and pending.build==build then
		view.pending=pending
	end
	local result=self.aiEquipmentResult
	if result then
		if result.build~=build or build.buildFlag or result.revision~=build.outputRevision
			or result.level~=build.characterLevel or result.output~=build.calcsTab.mainOutput then
			view.state="stale"
		elseif result.status~="ok" then view.state="failed"
		else view.state="current"; view.result=result end
	end
	return view
end

-- Passive UI evidence comes only from the fully guarded native mailbox batch.
-- Retain proposed node identities separately from actual evaluated outcomes.
function TradeQueryClass:AIStorePassiveResult(build,request,report)
	local view={build=build,revision=build.outputRevision,output=build.calcsTab.mainOutput,
		spec=build.spec,level=build.characterLevel,id=request.id,status=report.status,
		confirmedFree=request.confirmedFree,refundBudget=request.refundBudget,rows={},changes={}}
	local function names(ids)
		local result={}
		for _,id in ipairs(ids) do
			local node=build.spec.nodes[id]
			local name=node and (node.dn or node.name)
			result[#result+1]={id=id,name=type(name)=="string" and name or nil}
		end
		return result
	end
	for _,row in ipairs(request.candidates) do
		view.changes[row.id]={add=names(row.add),remove=names(row.remove)}
	end
	if report.status=="ok" then
		local s=report.baseline
		if type(s)=="table" and s.AIPassivePreservationCategories==7
			and s.CharacterLevel==build.characterLevel and type(report.candidates)=="table"
			and #report.candidates==#request.candidates+1 then
			view.reference=s
			view.rows=report.candidates
			view.preservation=7
		else view.status="error" end
	end
	self.aiPassiveResult=view
end

function TradeQueryClass:AIGetPassiveView(build)
	local view={state="not_evaluated"}
	if self.itemsTab.build~=build or not build.spec or not build.calcsTab or build.buildFlag then
		view.state="unavailable"; return view
	end
	view.history,view.historyMatch=self:AIHistoricalComparison(build,"passive")
	view.used=build.spec:CountAllocNodes()
	view.ceiling=build:GetAIPassivePointCeiling()
	local result=self.aiPassiveResult
	if result then
		if result.build~=build or result.spec~=build.spec or result.revision~=build.outputRevision
			or result.level~=build.characterLevel or result.output~=build.calcsTab.mainOutput
			or (result.reference and result.reference.AIPassivePointsUsed~=view.used) then
			view.state="stale"
		elseif result.status~="ok" then view.state="failed"
		else view.state="current"; view.result=result end
	end
	return view
end

-- Gem UI consumes only the completed guarded report and its validated request.
-- Keep request identities separate from native metrics, especially for stale targets.
function TradeQueryClass:AIStoreGemResult(build,request,report)
	local view={build=build,revision=build.outputRevision,output=build.calcsTab.mainOutput,
		groups=build.skillsTab.socketGroupList,level=build.characterLevel,id=request.id,
		status="error",rows={},changes={}}
	self.aiGemResult=view
	if report.status~="ok" or report.id~=request.id or report.kind~="gem"
		or type(report.baseline)~="table" or report.baseline.AIGemPreservationCategories~=7
		or report.baseline.CharacterLevel~=build.characterLevel
		or type(report.candidates)~="table" or #report.candidates~=#request.candidates+1 then return end
	local function gemName(id)
		local g=build.data.gems[id]
		return (g and type(g.name)=="string" and g.name or id):gsub("[%c%^]"," "):sub(1,160)
	end
	view.changes.reference={}
	for _,row in ipairs(request.candidates) do
		local changes={}
		for _,c in ipairs(row.changes) do
			changes[#changes+1]={group=row.groupIndex,index=c.gemIndex,
				oldName=gemName(c.expectedGemId),name=gemName(c.gemId),
				oldLevel=c.expectedLevel,oldQuality=c.expectedQuality,level=c.level,quality=c.quality}
		end
		view.changes[row.id]=changes
	end
	local seen={}
	for _,row in ipairs(report.candidates) do
		local changes=view.changes[row.id]
		if not changes or seen[row.id] then return end
		seen[row.id]=true
		if row.status=="evaluated" then
			local s=row.stats
			if type(s)~="table" or s.AIGemPreservationCategories~=7 or s.AIGemPreservationMet~=1
				or row.changes~=#changes then return end
		elseif row.status~="rejected" or row.id=="reference" or row.preservationCategories~=7 then return end
	end
	if not seen.reference then return end
	view.reference,view.rows,view.preservation=report.baseline,report.candidates,7
	if not comparisonHistory.project("gem",view) then return end
	view.status="ok"
end

function TradeQueryClass:AIGetGemView(build)
	local view={state="not_evaluated"}
	if self.itemsTab.build~=build or not build.skillsTab or not build.calcsTab then
		view.state="unavailable"; return view
	end
	view.history,view.historyMatch=self:AIHistoricalComparison(build,"gem")
	local result=self.aiGemResult
	if result then
		if result.build~=build or build.buildFlag or result.revision~=build.outputRevision
			or result.level~=build.characterLevel or result.output~=build.calcsTab.mainOutput
			or result.groups~=build.skillsTab.socketGroupList then view.state="stale"
		elseif result.status~="ok" then view.state="failed"
		else view.state="current"; view.result=result end
	end
	return view
end

-- Present guarded future-level results without restoring calculator state or
-- treating an offline price scenario as a market-confirmed recommendation.
function TradeQueryClass:AIStoreProgressionResult(build,request,report)
	local view={build=build,revision=build.outputRevision,output=build.calcsTab.mainOutput,
		spec=build.spec,groups=build.skillsTab.socketGroupList,level=build.characterLevel,
		id=request.id,status="error"}
	self.aiProgressionResult=view
	if report.status~="ok" or report.kind~="progression" or report.id~=request.id
		or report.preservation~=7 or report.expectedLevel~=build.characterLevel
		or report.expectedPointsUsed~=build.spec:CountAllocNodes()
		or type(report.roadmaps)~="table" or report.roadmaps.marketConfirmed~=0
		or report.roadmaps.recommendationEligible~=0 or type(report.roadmaps.rows)~="table"
		or #report.roadmaps.rows~=#request.routes+1 then return end
	for _,key in ipairs({"expectedLevel","expectedPointsUsed","targetLevel","maxChaos"}) do
		if report[key]~=request[key] then return end
	end
	local labels={}
	for _,a in ipairs(request.actions) do
		if a.kind=="item" then labels[a.id]=a.slot.." (offline item scenario)"
		elseif a.kind=="passive" then
			local node=build.spec.nodes[a.nodeId]
			labels[a.id]="Node "..a.nodeId..": "..(node and (node.dn or node.name) or "Unknown node")
		elseif a.kind=="natural_gem" then
			local gem=build.data.gems[a.expectedGemId]
			labels[a.id]=(gem and gem.name or a.expectedGemId).." L"..a.level.." Q"..a.quality.."%"
		else return end
	end
	local eligible={}
	for _,row in ipairs(report.roadmaps.rows) do
		if row.marketConfirmed~=0 or row.recommendationEligible~=0 then return end
		eligible[row.id]=row.scenarioEligible==1 and row.gate==1 and row.affordable==1
	end
	local display=comparisonHistory.project("progression",{preservation=7,expectedLevel=report.expectedLevel,
		expectedPointsUsed=report.expectedPointsUsed,targetLevel=report.targetLevel,maxChaos=report.maxChaos,
		states=report.states,rows=report.roadmaps.rows,labels=labels})
	if not display then return end
	for k,v in pairs(display) do view[k]=v end
	view.eligible=eligible
	view.status="ok"
end

function TradeQueryClass:AIGetProgressionView(build)
	local view={state="not_evaluated"}
	if self.itemsTab.build~=build or not build.spec or not build.skillsTab or not build.calcsTab then
		view.state="unavailable"; return view
	end
	view.history,view.historyMatch=self:AIHistoricalComparison(build,"progression")
	local result=self.aiProgressionResult
	if result then
		if result.build~=build or build.buildFlag or result.revision~=build.outputRevision
			or result.level~=build.characterLevel or result.output~=build.calcsTab.mainOutput
			or result.spec~=build.spec or result.groups~=build.skillsTab.socketGroupList
			or (result.expectedPointsUsed and result.expectedPointsUsed~=build.spec:CountAllocNodes()) then view.state="stale"
		elseif result.status~="ok" then view.state="failed"
		else view.state="current"; view.result=result end
	end
	return view
end

-- The budget panel keeps its own native evidence; a later manual trade
-- comparison must not replace an offline allocation or frontier.
function TradeQueryClass:AIStoreBudgetResult(build,request,report)
	local view={build=build,revision=build.outputRevision,output=build.calcsTab.mainOutput,
		spec=build.spec,groups=build.skillsTab.socketGroupList,level=build.characterLevel,
		id=request.id,status="error"}
	self.aiBudgetResult=view
	local s=report.baseline
	if report.status~="ok" or report.id~=request.id or report.kind~="budget"
		or report.maxChaos~=request.maxChaos or request.expectedLevel~=build.characterLevel
		or type(s)~="table" or s.CharacterLevel~=build.characterLevel
		or s.AIBudgetPreservationCategories~=7 or s.AIBudgetPreservationMet~=1
		or type(report.allocations)~="table" then return end
	local labels={}
	for _,offer in ipairs(request.offers) do
		local name=offer.itemText:match("^[^\r\n]+\r?\n([^\r\n]+)")
		labels[offer.id]=offer.slot..": "..(name or offer.id)
	end
	local eligible={}
	for _,row in ipairs(report.allocations) do
		if row.marketConfirmed~=0 then return end
		eligible[row.id]=row.eligible==1 and row.validation==1 and row.classification=="validated_scenario"
	end
	local display=comparisonHistory.project("budget",{preservation=7,maxChaos=report.maxChaos,
		referenceGate=s.AIBudgetReferenceMet,reference=s,rows=report.allocations,
		marginal=report.marginal,best=report.best,rawFrontier=report.rawFrontier,
		validatedFrontier=report.validatedFrontier,labels=labels})
	if not display then return end
	for k,v in pairs(display) do view[k]=v end
	view.eligible=eligible
	view.status="ok"
end

function TradeQueryClass:AIGetBudgetView(build)
	local view={state="not_evaluated"}
	if self.itemsTab.build~=build or not build.spec or not build.skillsTab or not build.calcsTab then
		view.state="unavailable"; return view
	end
	view.history,view.historyMatch=self:AIHistoricalComparison(build,"budget")
	local result=self.aiBudgetResult
	if result then
		if result.build~=build or build.buildFlag or result.revision~=build.outputRevision
			or result.level~=build.characterLevel or result.output~=build.calcsTab.mainOutput
			or result.spec~=build.spec or result.groups~=build.skillsTab.socketGroupList then view.state="stale"
		elseif result.status~="ok" then view.state="failed"
		else view.state="current"; view.result=result end
	end
	return view
end

-- Read bounded local observations only. No status file can authorize a
-- calculation, approval, dispatch, saved-build change or recommendation.
-- Explicit local UI action only, with the existing seven-category guard.
-- A saved-file snapshot is NOT proof of matching live/unsaved build state.
-- Include the actual component flags, not just the cached unsaved indicator.
local function bridgeRecoveryDirty(build)
	if build.unsaved or build.modFlag or build.buildFlag then return true end
	for _,key in ipairs({"notesTab","partyTab","configTab","treeTab","spec","skillsTab","itemsTab","calcsTab"}) do
		local component=build[key]
		if not component or component.modFlag then return true end
	end
	return not not build.treeTab.searchFlag
end
-- Explicit local read only. Every import/verify attempt revokes old evidence.
function TradeQueryClass:AIReferenceAction(build,action,path)
	self:AIRevokeReferenceTargets(true)
	local old=self.aiReplicationReference
	self.aiReplicationReference=nil
	self.aiReplicationReferenceJob=nil
	self.aiReplicationProbeState=nil
	self.aiReplicationProbeDiagnostic=nil
	self.aiReplicationProbeMetrics=nil
	self.aiReplicationTargets=nil
	self.aiReplicationTargetState=nil
	self.aiReplicationReferenceState="unavailable"
	if self.itemsTab.build~=build or build.buildFlag or self.aiBridgeBusy
		or not build.calcsTab or not build.calcsTab.mainOutput
		or (self.tradeQueryGenerator and self.tradeQueryGenerator.calcContext
			and self.tradeQueryGenerator.calcContext.co) then return "unavailable" end
	if action=="clear" then self.aiReplicationReferenceState="not_captured"; return "not_captured" end
	if action~="capture" and action~="verify" then return "unavailable" end
	local reference=require("Modules.AIReferenceReplication")
	local failure
	local result,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
		local value,why
		if action=="capture" then
			value,why=reference.capture(path,build.dbFileName,liveTargetVersion,treeVersions)
		else
			value,why=reference.verify(old,build.dbFileName,liveTargetVersion,treeVersions)
		end
		if not value then failure=why; return nil,99 end
		return value
	end,self.AIProgressionPreservationSnapshot)
	if not audit or audit.categories~=7 or audit.unchanged~=1 then
		self.aiReplicationReferenceState="preservation"; return "preservation"
	end
	if not result then
		self.aiReplicationReferenceState=failure or "unavailable"
		return self.aiReplicationReferenceState
	end
	self.aiReplicationReference=result
	self.aiReplicationReferenceState=action=="capture" and "captured" or "verified"
	return self.aiReplicationReferenceState
end
-- The import action already performed guarded exact-byte verification.
-- Recheck after the isolated calculation before displaying diagnostic metrics.
function TradeQueryClass:AIStartReferenceCalculation(build)
	if self.itemsTab.build~=build or self.aiReplicationReferenceState~="verified"
		or not self.aiReplicationReference then return "unavailable" end
	self:AIRevokeReferenceTargets(true)
	local channel=require("Modules.AIReferenceChannel")
	local ok,job,state=pcall(channel.submit,self.aiReplicationReference)
	self.aiReplicationReferenceJob=ok and job or nil
	self.aiReplicationProbeState=ok and state or "failed"
	self.aiReplicationProbeMetrics=nil
	self.aiReplicationTargets=nil
	self.aiReplicationTargetState=nil
	return self.aiReplicationProbeState
end
function TradeQueryClass:AIReferenceCalculationView(build)
	local job=self.aiReplicationReferenceJob
	if job then
		local ok,state,metrics,diagnostic=pcall(require("Modules.AIReferenceChannel").poll,job)
		self.aiReplicationProbeDiagnostic=ok and diagnostic or nil
		if not ok then state="failed" end
		if state=="calculated" then
			if build.buildFlag or self.aiBridgeBusy or not build.calcsTab or not build.calcsTab.mainOutput
				or (self.tradeQueryGenerator and self.tradeQueryGenerator.calcContext
					and self.tradeQueryGenerator.calcContext.co) then return "calculating" end
			local ref=require("Modules.AIReferenceReplication")
			local saved=self.aiReplicationReference
			local current,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
				return ref.verify(saved,build.dbFileName,liveTargetVersion,treeVersions)
			end,self.AIProgressionPreservationSnapshot)
			if current and audit and audit.categories==7 and audit.unchanged==1 and ref.identity(saved,current) then
				self.aiReplicationProbeMetrics=metrics
				local target,why=ref.configuredTargets(saved,current,metrics,os.getenv("POB_AI_REFERENCE_COMMIT"))
				self.aiReplicationTargetState=target and "ready" or why
			else
				state="changed"
				self.aiReplicationReference=nil
				self.aiReplicationReferenceState="changed"
			end
			self.aiReplicationReferenceJob=nil
		elseif state~="calculating" and state~="timeout" then
			self.aiReplicationReferenceJob=nil
		end
		self.aiReplicationProbeState=state
	end
	return self.aiReplicationProbeState or "not_started",self.aiReplicationProbeMetrics
end
function TradeQueryClass:AIRevokeReferenceTargets(discardPreview)
	self.aiReplicationTargets=nil
	if self.aiReplicationTargetState=="approved" then self.aiReplicationTargetState="ready" end
	if discardPreview then
		if self.aiReplicationNormalisationState then self.aiReplicationTargetState="context_required" end
		self.aiReplicationNormalisation=nil
		self.aiReplicationNormalisationJob=nil
		self.aiReplicationNormalisationMetrics=nil
		self.aiReplicationNormalisationState=nil
		self.aiReplicationNormalisationDiagnostic=nil
		self.aiReplicationNormalisationSearch=nil
	end
end
-- Separate private calculation job: original reference evidence is immutable.
function TradeQueryClass:AIStartReferenceNormalisation(build,path)
	local saved=self.aiReplicationReference
	if self.itemsTab.build~=build or not saved or saved.path~=path
		or self.aiReplicationReferenceState~="verified" or self.aiReplicationProbeState~="calculated"
		or self.aiReplicationNormalisationJob or build.buildFlag or self.aiBridgeBusy
		or not build.calcsTab or not build.calcsTab.mainOutput
		or (self.tradeQueryGenerator and self.tradeQueryGenerator.calcContext and self.tradeQueryGenerator.calcContext.co) then
		return "unavailable"
	end
	self:AIRevokeReferenceTargets(true)
	local ref=require("Modules.AIReferenceReplication")
	local normal=require("Modules.AIReferenceNormalisation")
	local failure
	local preview,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
		local current,why=ref.verify(saved,build.dbFileName,liveTargetVersion,treeVersions)
		if not current then failure=why;return nil,99 end
		local value,code=normal.candidates(current,self.aiReplicationProbeMetrics,liveTargetVersion,treeVersions)
		if not value then failure=code;return nil,99 end
		return value
	end,self.AIProgressionPreservationSnapshot)
	if not audit or audit.categories~=7 or audit.unchanged~=1 then
		self.aiReplicationNormalisationState="preservation"
	elseif not preview then self.aiReplicationNormalisationState=failure or "unavailable"
	else
		local search={candidates=preview,index=1,completed=0,accepted=0,results={}}
		self.aiReplicationNormalisationSearch=search
		local candidate=preview[1]
		local ok,job,state=pcall(require("Modules.AIReferenceChannel").submit,candidate.snapshot)
		self.aiReplicationNormalisation=candidate
		self.aiReplicationNormalisationJob=ok and job or nil
		self.aiReplicationNormalisationState=ok and state or "failed"
	end
	return self.aiReplicationNormalisationState
end
function TradeQueryClass:AIReferenceNormalisationView(build)
	local job=self.aiReplicationNormalisationJob
	local search=self.aiReplicationNormalisationSearch
	if not job or not search then return end
	local channel=require("Modules.AIReferenceChannel")
	local ok,state,metrics,diagnostic=pcall(channel.poll,job)
	if not ok then state="failed" end
	if state=="calculated" then
		if build.buildFlag or self.aiBridgeBusy or not build.calcsTab or not build.calcsTab.mainOutput
			or (self.tradeQueryGenerator and self.tradeQueryGenerator.calcContext and self.tradeQueryGenerator.calcContext.co) then return end
		local ref=require("Modules.AIReferenceReplication")
		local normal=require("Modules.AIReferenceNormalisation")
		local saved=self.aiReplicationReference
		local candidate=search.candidates[search.index]
		local failure
		local result,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
			local current,why=ref.verify(saved,build.dbFileName,liveTargetVersion,treeVersions)
			if not current then failure=why;return nil,99 end
			if not candidate or metrics.hash~=candidate.candidateHash then failure="identity";return nil,99 end
			local target,code=normal.targets(saved,current,self.aiReplicationProbeMetrics,candidate,metrics,
				os.getenv("POB_AI_REFERENCE_COMMIT"),liveTargetVersion,treeVersions)
			-- A valid calculation can fail a hard gate without aborting the
			-- remaining search. Technical/identity errors cannot be skipped.
			if not target and (code=="identity" or code=="preview_changed" or code=="evidence"
				or code=="assessment" or code=="context_changed" or code=="context"
				or code=="coverage" or code=="metric" or not code) then failure=code or "unavailable";return nil,99 end
			return {target=target,code=code}
		end,self.AIProgressionPreservationSnapshot)
		self.aiReplicationNormalisationJob=nil
		if not audit or audit.categories~=7 or audit.unchanged~=1 then state="preservation"
		elseif not result then state=failure or "unavailable"
		else
			search.completed=search.completed+1
			if metrics.cacheEvidence then search.cached=(search.cached or 0)+1 end
			search.results[search.index]={position=candidate.position,to=candidate.to,dps=metrics.dps,ehp=metrics.ehp,
				status=result.target and "pass" or result.code}
			if result.target then
				search.accepted=search.accepted+1
				if normal.better(result.target,candidate,search.bestTarget,search.bestPreview) then
					search.bestTarget=result.target;search.bestPreview=candidate;search.bestMetrics=metrics
				end
			end
			self.aiReplicationNormalisationMetrics=metrics
			if search.index<#search.candidates then
				search.index=search.index+1
				local nextCandidate=search.candidates[search.index]
				local submitted,nextJob,nextState=pcall(channel.submit,nextCandidate.snapshot)
				self.aiReplicationNormalisation=nextCandidate
				self.aiReplicationNormalisationMetrics=nil
				self.aiReplicationNormalisationJob=submitted and nextJob or nil
				state=submitted and nextState or "failed"
			elseif search.bestPreview and search.completed==#search.candidates then
				self.aiReplicationNormalisation=search.bestPreview
				self.aiReplicationNormalisationMetrics=search.bestMetrics
				search.complete=true
				state="ready";self.aiReplicationTargetState="ready"
			else
				search.complete=true
				state="no_feasible_candidate"
			end
		end
	elseif state~="calculating" then self.aiReplicationNormalisationJob=nil end
	self.aiReplicationNormalisationDiagnostic=diagnostic
	self.aiReplicationNormalisationState=state
end
function TradeQueryClass:AIApproveReferenceTargets(build,path,remembered)
	self:AIRevokeReferenceTargets()
	local saved=self.aiReplicationReference
	if self.itemsTab.build~=build or not saved or path~=saved.path or self.aiReplicationReferenceState~="verified"
		or self.aiReplicationProbeState~="calculated" or build.buildFlag or self.aiBridgeBusy
		or not build.calcsTab or not build.calcsTab.mainOutput
		or (self.tradeQueryGenerator and self.tradeQueryGenerator.calcContext and self.tradeQueryGenerator.calcContext.co) then
		return "unavailable"
	end
	local ref=require("Modules.AIReferenceReplication")
	local failure
	local result,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
		local current,why=ref.verify(saved,build.dbFileName,liveTargetVersion,treeVersions)
		if not current then failure=why;return nil,99 end
		local target,code
		if self.aiReplicationNormalisationState=="ready" then
			local search=self.aiReplicationNormalisationSearch
			if not search or not search.complete or search.completed~=#search.candidates
				or search.bestPreview~=self.aiReplicationNormalisation or search.bestMetrics~=self.aiReplicationNormalisationMetrics then
				failure="preview_incomplete";return nil,99
			end
			target,code=require("Modules.AIReferenceNormalisation").targets(saved,current,self.aiReplicationProbeMetrics,
				self.aiReplicationNormalisation,self.aiReplicationNormalisationMetrics,
				os.getenv("POB_AI_REFERENCE_COMMIT"),liveTargetVersion,treeVersions)
		else
			target,code=ref.configuredTargets(saved,current,self.aiReplicationProbeMetrics,os.getenv("POB_AI_REFERENCE_COMMIT"))
		end
		if not target then failure=code;return nil,99 end
		if remembered~=nil then
			local persistence=require("Modules.AIReferencePersistence")
			local engine=os.getenv("POB_AI_REFERENCE_ENGINE")
			local commit=os.getenv("POB_AI_REFERENCE_COMMIT")
			local original=self.aiReplicationProbeMetrics
			local search=self.aiReplicationNormalisationSearch
			local cached=original and original.cacheEvidence and original.cacheEvidence.engine==engine
			local normal=target.normalisation~=nil
			if normal then cached=cached and search and search.complete and search.cached==#search.candidates
				and self.aiReplicationNormalisationMetrics and self.aiReplicationNormalisationMetrics.cacheEvidence
				and self.aiReplicationNormalisationMetrics.cacheEvidence.engine==engine end
			if not cached or not persistence.matches(remembered,current) or remembered.preview~=normal
				or not persistence.approvalMatches(remembered.approval,target,engine,commit) then
				failure="ready";return nil,99
			end
		end
		-- The inventory belongs to the exact candidate being explicitly approved,
		-- not to the original preview or the active character. Diagnostic only.
		local evidence=target.normalisation and self.aiReplicationNormalisationMetrics or self.aiReplicationProbeMetrics
		local ok,association=pcall(function()
			return require("Modules.AIReferenceDependencyReceipt").associate(target,evidence)
		end)
		if ok then target.dependencyEvidence=association end
		return target
	end,self.AIProgressionPreservationSnapshot)
	if not audit or audit.categories~=7 or audit.unchanged~=1 then
		self.aiReplicationTargetState="preservation"
	elseif not result then
		self.aiReplicationTargetState=failure or "unavailable"
	else
		self.aiReplicationTargets=result
		self.aiReplicationTargetState="approved"
	end
	return self.aiReplicationTargetState
end
function TradeQueryClass:AIGetReferenceView(build)
	if self.itemsTab.build~=build then return {state="unavailable"} end
	local probeState,probeMetrics=self:AIReferenceCalculationView(build)
	self:AIReferenceNormalisationView(build)
	local saved=self.aiReplicationReference
	local v={state=self.aiReplicationReferenceState or "not_captured",targets=self.aiReplicationTargetState or "context_required",
		probeState=probeState,probeDiagnostic=self.aiReplicationProbeDiagnostic}
	local p,m=self.aiReplicationNormalisation,self.aiReplicationNormalisationMetrics
	v.normalisation={state=self.aiReplicationNormalisationState or "not_started",
		diagnostic=self.aiReplicationNormalisationDiagnostic,
		eligible=probeState=="calculated" and probeMetrics and probeMetrics.stats.AIGemSocketsMet==0
			and not self.aiReplicationNormalisationJob and self.aiReplicationTargetState~="approved"}
	local search=self.aiReplicationNormalisationSearch
	if search then
		v.normalisation.total=#search.candidates
		v.normalisation.completed=search.completed
		v.normalisation.accepted=search.accepted
		v.normalisation.cached=search.cached or 0
		v.normalisation.results=copyTable(search.results)
	end
	if p then
		v.normalisation.slot=p.slot;v.normalisation.before=p.before;v.normalisation.after=p.after
		v.normalisation.position=p.position
	end
	if m then
		v.normalisation.dps=m.dps;v.normalisation.ehp=m.ehp
		v.normalisation.preservation=m.stats.AIAssessmentPreservation
		v.normalisation.sockets=m.stats.AIGemSocketsMet
	end
	-- Only an approved session target may expose the bounded dependency summary.
	if v.targets=="approved" and self.aiReplicationTargets then
		local ok,summary=pcall(function()
			return require("Modules.AIReferenceDependencyReceipt").summary(self.aiReplicationTargets)
		end)
		v.dependencies=ok and summary or {status="unavailable"}
	end
	-- UI gets the display projection only, not the canonical record or receipt.
	if probeMetrics then
		local c=probeMetrics.context
		v.probeMetrics={dps=probeMetrics.dps,ehp=probeMetrics.ehp,physical=probeMetrics.physical,chaos=probeMetrics.chaos,
			resources=probeMetrics.resources and copyTable(probeMetrics.resources),
			mechanics=probeMetrics.mechanics and copyTable(probeMetrics.mechanics),
			manaGate=probeMetrics.stats and probeMetrics.stats.MainSkillManaAffordable,
			activationGate=probeMetrics.stats and probeMetrics.stats.AIGemResourceActivationMet,
			resourceGate=probeMetrics.stats and probeMetrics.stats.AIGemResourceStatus}
		if c then v.probeMetrics.context={status=c.status,skill=c.skill,part=c.part,enemyLevel=c.enemyLevel,
			enemyBoss=c.enemyBoss,flasks=c.flasks,power=c.power,frenzy=c.frenzy,endurance=c.endurance,rage=c.rage} end
	end
	if saved then
		v.level=saved.meta.level; v.bytes=saved.meta.bytes; v.categories=7
		v.treeVersion=saved.meta.treeVersion; v.targetVersion=saved.meta.targetVersion
		v.mainGroup=saved.meta.mainGroup; v.activeSpec=saved.meta.activeSpec
	end
	return v
end
function TradeQueryClass:AIRecoveryCopyAction(build,action)
	local approval=self.aiRecoveryPreview
	-- Consume approval on every copy action, including rejected attempts.
	self.aiRecoveryPreview=nil
	self.aiRecoveryPreviewRevoked=nil
	self.aiRecoveryCopyCheck=nil
	if action~="publish" and action~="verify" then return "unavailable" end
	if self.itemsTab.build~=build or build.buildFlag or self.aiBridgeBusy
		or not build.calcsTab or not build.calcsTab.mainOutput
		or (self.tradeQueryGenerator and self.tradeQueryGenerator.calcContext
			and self.tradeQueryGenerator.calcContext.co) then return "unavailable" end
	local copy=require("Modules.AIRecoveryCopy")
	local snapshot=require("Modules.AIRecoverySnapshot")
	local backup=require("Modules.AIRecoveryBackup")
	local root=os.getenv("LOCALAPPDATA")
	if not root or root=="" then return "backup_io" end
	local dir=root.."/PoBTradeBridge/"
	local failure
	local result,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
		local current,why=snapshot.read(build.dbFileName)
		if not current then failure=why; return nil,99 end
		local saved,bwhy=backup.load(dir,build.dbFileName)
		if not saved then failure=bwhy; return nil,99 end
		local verified,err
		if action=="publish" then
			local plan,planWhy=copy.authorize(approval,current,saved,build.outputRevision,os.time(),bridgeRecoveryDirty(build))
			if not plan then failure=planWhy; return nil,99 end
			verified,err=copy.publish(dir,plan,function()
				local c=snapshot.read(build.dbFileName)
				local b=backup.load(dir,build.dbFileName)
				return copy.authorize(approval,c,b,build.outputRevision,os.time(),bridgeRecoveryDirty(build))~=nil
			end)
		else
			verified,err=copy.verify(dir,saved)
		end
		if not verified then failure=err; return nil,99 end
		local after=snapshot.read(build.dbFileName)
		local afterBackup=backup.load(dir,build.dbFileName)
		if not after or not afterBackup or after.raw~=current.raw or after.path~=current.path
			or afterBackup.raw~=saved.raw or afterBackup.capturedAt~=saved.capturedAt then
			failure="copy_source_changed"; return nil,99
		end
		verified.path=current.path
		verified.level=saved.meta.level
		verified.sourceMatch=current.raw==saved.raw
		return verified
	end,self.AIProgressionPreservationSnapshot)
	if not audit or audit.categories~=7 or audit.unchanged~=1 then return "preservation" end
	if not result then return failure or "unavailable" end
	self.aiRecoveryCopyCheck={path=result.path,name=result.name,bytes=result.bytes,level=result.level,
		sourceMatch=result.sourceMatch,at=os.time(),categories=7}
	return "copy_verified"
end
function TradeQueryClass:AIGetRecoveryCopyView(build)
	local c=self.aiRecoveryCopyCheck
	if self.itemsTab.build~=build or not c or c.path~=build.dbFileName then return {state="not_verified"} end
	return {state="copy_verified",name=c.name,bytes=c.bytes,level=c.level,sourceMatch=c.sourceMatch,
		age=math.max(0,os.time()-c.at),categories=c.categories}
end

function TradeQueryClass:AIRecoveryPreviewAction(build,action)
	local old=self.aiRecoveryPreview
	-- Every failed action/cancellation revokes the session acknowledgement.
	self.aiRecoveryPreview=nil
	self.aiRecoveryPreviewRevoked=nil
	if action=="cancel" then return "preview_cancelled" end
	if action~="preview" and action~="approve" then return "unavailable" end
	if self.itemsTab.build~=build or build.buildFlag or self.aiBridgeBusy
		or not build.calcsTab or not build.calcsTab.mainOutput
		or (self.tradeQueryGenerator and self.tradeQueryGenerator.calcContext
			and self.tradeQueryGenerator.calcContext.co) then return "unavailable" end
	local preview=require("Modules.AIRecoveryPreview")
	local recovery=require("Modules.AIRecoverySnapshot")
	local backup=require("Modules.AIRecoveryBackup")
	local failure
	local result,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
		local root=os.getenv("LOCALAPPDATA")
		if not root or root=="" then failure="backup_io"; return nil,99 end
		local current,why=recovery.read(build.dbFileName)
		if not current then failure=why; return nil,99 end
		local saved,backupWhy=backup.load(root.."/PoBTradeBridge/",build.dbFileName)
		if not saved then failure=backupWhy; return nil,99 end
		local value,err
		if action=="preview" then
			value,err=preview.preview(current,saved,build.outputRevision,os.time())
		else
			value,err=preview.approve(old,current,saved,build.outputRevision,os.time(),bridgeRecoveryDirty(build))
		end
		if not value then failure=err; return nil,99 end
		return value
	end,self.AIProgressionPreservationSnapshot)
	if not audit or audit.categories~=7 or audit.unchanged~=1 then return "preservation" end
	if not result then return failure or "unavailable" end
	self.aiRecoveryPreview=result
	return result.state
end

function TradeQueryClass:AIGetRecoveryPreviewView(build)
	local p=self.aiRecoveryPreview
	if self.itemsTab.build~=build then return {state="not_previewed"} end
	if not p then return {state=self.aiRecoveryPreviewRevoked and "preview_stale" or "not_previewed"} end
	local now=os.time()
	local preview=require("Modules.AIRecoveryPreview")
	local dirty=bridgeRecoveryDirty(build)
	if preview.revoked(p,build.dbFileName,build.outputRevision,now,dirty) then
		self.aiRecoveryPreview=nil
		self.aiRecoveryPreviewRevoked=true
		return {state="preview_stale"}
	end
	local eligible=preview.eligible(p,build.dbFileName,build.outputRevision,now,dirty)
	-- Display evidence only; never return raw XML or approval capability to UI.
	local changes={}
	for _,key in ipairs({"Build","Items","Skills","Tree","Config","Other"}) do changes[key]=p.changes[key] end
	return {state=p.state,eligible=eligible,dirty=dirty,
		remaining=math.max(0,p.expires-now),changes=changes,identical=p.identical,
		currentLevel=p.currentLevel,backupLevel=p.backupLevel,currentBytes=p.currentBytes,backupBytes=p.backupBytes}
end

function TradeQueryClass:AIRecoveryAction(build,action)
	self.aiRecoveryPreview=nil
	self.aiRecoveryPreviewRevoked=nil
	if self.itemsTab.build~=build or build.buildFlag or self.aiBridgeBusy
		or not build.calcsTab or not build.calcsTab.mainOutput
		or (self.tradeQueryGenerator and self.tradeQueryGenerator.calcContext
			and self.tradeQueryGenerator.calcContext.co) then return "unavailable" end
	if action~="capture" and action~="compare" and action~="backup" and action~="verify_backup" then return "unavailable" end
	local recovery=require("Modules.AIRecoverySnapshot")
	local old=self.aiRecoverySnapshot
	if action=="capture" and old then return "already_captured" end
	if (action=="compare" or action=="backup") and (not old or old.path~=build.dbFileName) then return "identity" end
	local backupAction=action=="backup" or action=="verify_backup"
	if backupAction then self.aiRecoveryBackupCheck=nil end
	local failure
	local result,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
		if backupAction then
			local root=os.getenv("LOCALAPPDATA")
			if not root or root=="" then failure="backup_io"; return nil,99 end
			local backup=require("Modules.AIRecoveryBackup")
			local dir=root.."/PoBTradeBridge/"
			local verified,why
			if action=="backup" then
				local saved,readWhy=recovery.read(build.dbFileName)
				if not saved then failure=readWhy; return nil,99 end
				if recovery.compare(old,build.dbFileName,saved)~="identical" then failure="source_changed"; return nil,99 end
				verified,why=backup.store(dir,old)
			else
				verified,why=backup.load(dir,build.dbFileName)
			end
			if not verified then failure=why; return nil,99 end
			local current=recovery.read(build.dbFileName)
			local match=current and recovery.compare(verified,build.dbFileName,current) or "unknown"
			return {path=verified.path,level=verified.meta.level,bytes=verified.meta.bytes,
				capturedAt=verified.capturedAt,match=match}
		end
		local saved,why=recovery.read(build.dbFileName)
		if not saved then failure=why; return nil,99 end
		if action=="capture" then return saved end
		local comparison,compareReason=recovery.compare(old,build.dbFileName,saved)
		if not comparison then failure=compareReason; return nil,99 end
		return comparison
	end,self.AIProgressionPreservationSnapshot)
	if not result or not audit or audit.categories~=7 or audit.unchanged~=1 then
		if not audit or audit.categories~=7 or audit.unchanged~=1 then
			self.aiRecoverySnapshot=nil; self.aiRecoveryCheck=nil; self.aiRecoveryBackupCheck=nil
			return "preservation"
		end
		return failure or "unavailable"
	end
	if backupAction then
		self.aiRecoveryBackupCheck={state="backup_verified",path=result.path,level=result.level,bytes=result.bytes,
			capturedAt=result.capturedAt,match=result.match,at=os.time(),categories=7}
		return "backup_verified"
	end
	if action=="capture" then
		self.aiRecoverySnapshot=result
		self.aiRecoveryCheck={state="captured",at=os.time(),categories=7}
	else
		self.aiRecoveryCheck={state=result,at=os.time(),categories=7}
	end
	return self.aiRecoveryCheck.state
end

function TradeQueryClass:AIGetRecoveryView(build)
	if self.itemsTab.build~=build then return {state="unavailable"} end
	local snapshot=self.aiRecoverySnapshot
	local view={state="not_captured"}
	if snapshot then
		if snapshot.path~=build.dbFileName then view.state="identity"
		else
			local check=self.aiRecoveryCheck
			view={state=check.state,level=snapshot.meta.level,bytes=snapshot.meta.bytes,
				sections=snapshot.meta.sections,at=check.at,categories=check.categories}
		end
	end
	local backup=self.aiRecoveryBackupCheck
	if backup and backup.path==build.dbFileName then
		view.backup={state=backup.state,level=backup.level,bytes=backup.bytes,match=backup.match,
			at=backup.at,capturedAt=backup.capturedAt,categories=backup.categories}
	end
	return view
end

function TradeQueryClass:AIGetWorkflowView(build)
	if self.itemsTab.build~=build then return {state="unavailable"} end
	local root=os.getenv("LOCALAPPDATA")
	if not root or root=="" then return {state="unavailable"} end
	local dir=root.."/PoBTradeBridge/"
	local enabled=io.open(dir.."auto-analysis.enabled","r")
	if not enabled then return {state="paused"} end
	enabled:close()
	local now=os.time()
	if self.aiWorkflowUIReadAt and now>=self.aiWorkflowUIReadAt and now-self.aiWorkflowUIReadAt<2 then
		return self.aiWorkflowUIView
	end
	local function read()
		local file=io.open(dir.."workflow-ui-status.json","r")
		if not file then return {state="not_observed"} end
		local raw=file:read(8193)
		file:close()
		if not raw or #raw>8192 then return {state="invalid"} end
		local s=dkjson.decode(raw)
		local function int(v,min,max)
			return type(v)=="number" and v%1==0 and v>=min and v<=max
		end
		local function invalid() return {state="invalid"} end
		if type(s)~="table" or s.version~=1 or type(s.id)~="string" or #s.id<1 or #s.id>64
			or not s.id:match("^[%w_-]+$") or not int(s.observedAt,1,now)
			or not int(s.expectedLevel,1,100) or not int(s.maxChaos,1,10000) then return invalid() end
		local view={state=s.phase,id=s.id,observedAt=s.observedAt,expectedLevel=s.expectedLevel,
			maxChaos=s.maxChaos,age=now-s.observedAt}
		if s.phase=="waiting" then
			local waits={manual_approval=true,native_pending=true,other_pending=true,child_staged=true,unknown=true}
			local kinds={assessment=true,trade_search=true,gem=true,passive=true,reservation=true}
			if not waits[s.waiting] or (s.childKind~=nil and not kinds[s.childKind]) then return invalid() end
			view.waiting,view.childKind=s.waiting,s.childKind
			-- An observation is never proof that the bridge is still running.
			if view.age>30 then view.state="stale" end
		elseif s.phase=="returned" then
			if not int(s.generatedAt,1,s.observedAt) then return invalid() end
			view.status,view.generatedAt=s.status,s.generatedAt
			if s.status=="ok" then
				if s.marketConfirmed~=0 or s.recommendationEligible~=0 or s.allocatedChaos~=0
					or s.combinedGainKnown~=0 or s.dispatchAuthorized~=0 or type(s.tasks)~="table"
					or #s.tasks>4 or not int(s.evaluatedCount,0,4) or not int(s.inputRequiredCount,0,4) then return invalid() end
				local kinds={equipment="trade_search",gems="gem",passives="passive",resources="reservation"}
				local seen,evaluated,missing={},0,0
				view.tasks={}
				for _,t in ipairs(s.tasks) do
					if type(t)~="table" or not kinds[t.domain] or seen[t.domain]
						or t.engine~=kinds[t.domain] or (t.state~="evaluated" and t.state~="input_required") then return invalid() end
					seen[t.domain]=true
					if t.state=="evaluated" then evaluated=evaluated+1 else missing=missing+1 end
					view.tasks[#view.tasks+1]={domain=t.domain,engine=t.engine,state=t.state}
				end
				if evaluated~=s.evaluatedCount or missing~=s.inputRequiredCount then return invalid() end
				view.evaluatedCount,view.inputRequiredCount=evaluated,missing
			elseif s.status=="error" then
				local reasons={child_failed=true,child_timestamp_mismatch=true,workflow_expired=true,
					reference_blocked=true,reference_changed=true,invalid_workflow_evidence=true}
				if not reasons[s.reason] then return invalid() end
				view.reason=s.reason
				if s.diagnostic~=nil then
					local d=s.diagnostic
					if type(d)~="table" or not int(d.phase,1,3) or not int(d.code,1,99)
						or not int(d.categories,0,7) or not int(d.category,0,7)
						or not int(d.errorLine,0,1000000) or ((d.phase==1 or d.phase==3) and d.code>8) then return invalid() end
					view.diagnostic={phase=d.phase,code=d.code,categories=d.categories,
						category=d.category,errorLine=d.errorLine}
				end
			else return invalid() end
		else return invalid() end
		return view
	end
	local ok,view=pcall(read)
	self.aiWorkflowUIView=ok and view or {state="invalid"}
	self.aiWorkflowUIReadAt=now
	return self.aiWorkflowUIView
end

function TradeQueryClass:AIGetDashboardSnapshot(build)
	if self.itemsTab.build~=build or build.buildFlag or not build.calcsTab
		or type(build.calcsTab.mainOutput)~="table" then return nil end
	local output=build.calcsTab.mainOutput
	local stats=bridgeSnapshot(output)
	for _,key in ipairs({"LifeReserved","ManaReserved"}) do
		stats[key]=bridgeRecoveryNumber(output[key])
	end
	local view={level=build.characterLevel,revision=build.outputRevision,stats=stats,assessmentState="not_assessed"}
	view.history,view.historyMatch=self:AIHistoricalComparison(build,"assessment")
	local cached=self.aiDashboardAssessment
	if cached then
		if cached.build~=build or cached.revision~=build.outputRevision or cached.output~=output
			or cached.level~=build.characterLevel then
			view.assessmentState="stale"
		elseif cached.stats then
			view.assessmentState="current"
			view.assessment={}
			for key,value in pairs(cached.stats) do view.assessment[key]=value end
		else
			view.assessmentState="failed"
		end
	end
	return view
end

function TradeQueryClass:AIStoreDashboardAssessment(build,report)
	local cached={build=build,revision=build.outputRevision,output=build.calcsTab.mainOutput,
		level=build.characterLevel}
	local stats=report.baseline
	if report.status=="ok" and type(stats)=="table" and stats.AIAssessmentPreservation==7
		and stats.AIAssessmentReferenceMet==1 and stats.CharacterLevel==build.characterLevel then
		cached.stats={}
		for key,value in pairs(stats) do
			local number=bridgeRecoveryNumber(value)
			if number~=nil then cached.stats[key]=number end
		end
	end
	self.aiDashboardAssessment=cached
end

-- Native service only. Preserve all seven categories against the original context.
function TradeQueryClass:AIN2ProbeGuard(build, evaluate, expected)
    assert(AI_NATIVE_SERVICE_V1==true)
    return bridgeGuardGemEvaluation(build,expected,evaluate,TradeQueryClass.AIProgressionPreservationSnapshot)
end
-- Reuse the complete existing gem compatibility and native resource probe.
function TradeQueryClass:AIN2GemEvidence(build, output, native, override, reference)
    assert(AI_NATIVE_SERVICE_V1==true)
    local mechanics={version=1,complete=0,rows={}}
    local stats=bridgeGemRankSnapshot(build,output,native,override,reference,mechanics).stats
    -- Process-local identity keys must never enter the sidecar.
    mechanics.identities=nil
    return stats,mechanics
end
function TradeQueryClass:RunAIBuildAssessment(build,request,report,captureReferenceContext)
	local progression=require("Modules.AIProgression")
	local referenceContext,referenceResources,referenceMechanics
	local result,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
		if build.characterLevel~=request.expectedLevel then return nil,12 end
		local _,base=build.calcsTab:GetMiscCalculator()
		local out,native,override=build.calcsTab.calcs.getAIProgressionLevelOutput(build,request.expectedLevel,captureReferenceContext)
		if not out or not native or type(base)~="table" then return nil,32 end
		if captureReferenceContext then referenceContext=native.referenceContext end
		local score=bridgePassiveScore(base,out)
		local match=progression.reference(base,out,score)
		if match.AIProgressionReferenceMet~=1 then
			-- A zero-DPS isolated ablation cannot be ratio-scored. Confirm all
			-- eight native metrics independently, but NEVER emit a successful
			-- baseline or target from this diagnostic path.
			if request.id=="reference-probe" and base.CombinedDPS==0 and out.CombinedDPS==0
				and bridgeRecoveryNumber(base.TotalEHP) and base.TotalEHP>0
				and bridgeRecoveryNumber(base.Life) and base.Life>0
				and progression.reference(base,out,0).AIProgressionReferenceMet==1 then return nil,35 end
			return nil,32
		end
		if captureReferenceContext then referenceMechanics={version=1,complete=0,rows={}} end
		local ref=bridgeGemRankSnapshot(build,out,native,override,native,referenceMechanics)
		local source=ref.stats
		if captureReferenceContext then
			-- Match the main-skill exception to an independent native per-skill pass.
			local main,count=nil,0
			for _,row in ipairs(referenceMechanics.rows) do
				if row.main==1 then main=row; count=count+1 end
			end
			local _,reason=require("Modules.AIResourceMechanics").manaActivation(source.ManaCost,
				source.ManaCostPayablePool,out.AIManaActivationException,out.AIManaExceptionSlot)
			if count~=1 or referenceMechanics.complete~=1 or #referenceMechanics.rows~=source.AIResourceCalculatedCount
				or source.AIResourceCalculatedCount~=source.AIResourceSkillCount then referenceMechanics.complete=0 end
			if reason==2 and (referenceMechanics.complete~=1 or not main or main.manaReason~=2
				or main.manaException~=1 or main.sourceSlot~=out.AIManaExceptionSlot
				or main.ManaCost~=source.ManaCost or main.ManaCostPayablePool~=source.ManaCostPayablePool) then
				source.MainSkillManaAffordable=-1
				referenceMechanics.complete=0
			end
			if referenceMechanics.complete~=1 then
				if source.AIGemResourceActivationMet~=0 then source.AIGemResourceActivationMet=-1 end
				if source.AIGemResourceStatus~=0 then source.AIGemResourceStatus=-1 end
			end
			-- Local isolated reference diagnostic only; do not extend mailbox baseline.
			referenceResources={}
			for _,key in ipairs({"ManaCost","ManaCostPayablePool","ManaUnreserved","ManaPerSecondCost","LifeCost","LifeUnreserved","ESCost","RageCost","SoulCost","AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin","AIGemResourceLifeBurstMargin","AIGemResourceUnsupportedCosts","AIGemResourceUnaffordableSkills","AIResourceManaComplete","AIResourceLifeComplete"}) do
				local v=bridgeRecoveryNumber(source[key])
				if v==nil then v=bridgeRecoveryNumber(out[key]) end
				if v~=nil then referenceResources[key]=v end
			end
			local diagnostics=require("Modules.AIReferenceDiagnostics")
			for _,key in ipairs({"AIManaOneUseEach","AIManaSumNativeRates","AILifeOneUseEach","AILifeSumNativeRates"}) do
				referenceResources[key]=bridgeRecoveryNumber(source[key])
			end
			referenceResources.AIReferenceResourceFixturePassed=diagnostics.fixture()
			assert(referenceResources.AIReferenceResourceFixturePassed==13,"configured resource fixture count")
			bridgeReferenceSocketDiagnostics(build,native,referenceResources)
			local status,required,rate,eligible,eligibleRate=diagnostics.combined(source,referenceResources,referenceMechanics)
			referenceResources.AIReferenceConfiguredResourceStatus=status
			referenceResources.AIReferenceRequiredManaCost=required
			referenceResources.AIReferenceRequiredManaRate=rate
			referenceResources.AIReferenceEligibleManaCost=eligible
			referenceResources.AIReferenceEligibleManaRate=eligibleRate
		end
		local used,asc,secondary=build.spec:CountAllocNodes()
		local points=progression.points(build.characterLevel,used,asc,secondary,build:GetAIPassivePointCeiling(),
			build.calcsTab.mainOutput.ExtraPoints or 0,native.extraPoints)
		local stats={CharacterLevel=build.characterLevel,AIAssessmentReferenceMet=1}
		for _,key in ipairs({"CombinedDPS","TotalEHP","Life","Mana","ManaReserved","LifeReserved","ManaUnreserved","LifeUnreserved"}) do
			stats[key]=bridgeRecoveryNumber(out[key])
			if stats[key]==nil then return nil,34 end
		end
		for _,key in ipairs({"AttributeRequirementsMet","ElementalResistanceCapsMet","ChaosResistanceCapMet",
			"MainSkillManaAffordable","AIGemRequirementsMet","AIGemSocketsMet","AIGemSupportsMet",
			"AIGemActiveSkillsMet","AIGemTriggersMet","AIGemMainSkillMet","AIGemItemsMet",
			"AIGemResourceActivationMet","AIGemResourceReservationMet","AIGemResourceStatus"}) do
			local v=source[key]
			stats[key]=(v==0 or v==1) and v or -1
		end
		for _,key in ipairs({"AIGemUnusedCount","AIResourceSkillCount","AIResourceCalculatedCount",
			"Str","Dex","Int","ReqStr","ReqDex","ReqInt","FireResist","ColdResist","LightningResist","ChaosResist",
			"MissingFireResist","MissingColdResist","MissingLightningResist","MissingChaosResist",
			"AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin",
			"AIGemResourceLifeBurstMargin","CritChance","HitChance","PhysicalMaximumHitTaken","ChaosMaximumHitTaken"}) do
			stats[key]=bridgeRecoveryNumber(source[key])
		end
		for _,key in ipairs({"AIProgressionPointCeilingMet","AIProgressionPointsUsed",
			"AIProgressionPointCeiling","AIProgressionPointHeadroom"}) do
			stats[key]=points[key]
		end
		return stats
	end,self.AIProgressionPreservationSnapshot)
	if request.id:match("^wf%-") and (not result or audit.categories~=7 or audit.unchanged~=1) then
		report.workflowDiagnostic={phase=2,code=reason or 99,categories=audit.categories or 0,
			category=audit.category or 0,errorLine=audit.errorLine or 0}
	end
	if request.id=="reference-probe" and (not result or audit.categories~=7 or audit.unchanged~=1) then
		-- Local worker only: fixed reason and preservation audit, no raw exception.
		report.referenceDiagnostic={code=reason or 99,categories=audit.categories or 0,
			unchanged=audit.unchanged or 0,errorLine=audit.errorLine or 0}
	end
	assert(result and audit.categories==7 and audit.unchanged==1,"assessment unavailable: "..tostring(reason))
	result.AIAssessmentPreservation=audit.categories
	report.baseline=result
	if captureReferenceContext then
		report.referenceContext=referenceContext
		report.referenceResources=referenceResources
		report.referenceMechanics=referenceMechanics
	end
end

-- Cross-request guard for locally staged workflow children. The snapshot
-- never leaves PoB memory. Restarting or changing the saved build invalidates
-- later children instead of silently rebasing an approved workflow.
-- Across UI frames, dropdown drawing/search/focus fields can change without
-- changing any item. Project only those explicitly identified UI fields out
-- of slot-control copies. Do not remove the slot, selected item, activation,
-- item/set data, socket contents or other categories from the comparison.
-- Within a native transaction the original unprojected audit still applies.
function TradeQueryClass.AIWorkflowFrameSnapshot(snapshot,slots,skillSets,activeGroups,revision)
	assert(type(revision)=="number","workflow output revision unavailable")
	local projected={}
	for key,value in pairs(snapshot) do projected[key]=value end
	projected.objects={}
	for key,value in pairs(snapshot.objects) do projected.objects[key]=value end
	projected.objects.equipment={}
	for object,fields in pairs(snapshot.objects.equipment) do
		projected.objects.equipment[object]=fields
	end
	local ui={dropHeight=true,dropUp=true,hoverSelDrop=true,hoverSel=true,
		dropped=true,selControl=true,hasFocus=true,searchTerm=true,
		searchInfos=true,matchCount=true,droppedWidth=true}
	for _,control in pairs(slots) do
		local fields=snapshot.objects.equipment[control]
		if not fields then error("workflow slot snapshot unavailable") end
		local copy={}
		for key,value in pairs(fields) do
			if not ui[key] then copy[key]=value end
		end
		projected.objects.equipment[control]=copy
	end
	-- Native calculator/tooltip work may replace derived skill display
	-- instances between frames. Keep every configured group, gem, set and
	-- list identity and all their other fields, including gem IDs and levels.
	local groups,gems,protected,derived={},{},{},{}
	local function protectGroups(list)
		if not list then return end
		protected[list]=true
		for _,group in ipairs(list) do
			groups[group],protected[group],protected[group.gemList]=true,true,true
			for _,gem in ipairs(group.gemList) do gems[gem],protected[gem]=true,true end
			local fields=assert(snapshot.objects.skills[group],"workflow group snapshot unavailable")
			for _,key in ipairs({"displayGemList","displaySkillList","displaySkillListCalcs"}) do
				local display=fields[key]
				if type(display)=="table" then
					derived[display]=true
					local displayFields=snapshot.objects.skills[display] or {}
					for _,value in pairs(displayFields) do
						if type(value)=="table" then derived[value]=true end
					end
				end
			end
		end
	end
	protected[skillSets]=true
	for _,set in pairs(skillSets) do
		protected[set]=true
		protectGroups(set.socketGroupList)
	end
	protectGroups(activeGroups)
	local groupDisplay={displayGemList=true,displaySkillList=true,displaySkillListCalcs=true,displayLabel=true}
	local gemDisplay={displayEffect=true,supportEffect=true,matchesSocket=true}
	projected.objects.skills={}
	for object,fields in pairs(snapshot.objects.skills or {}) do
		if not derived[object] or protected[object] then
			local omit=groups[object] and groupDisplay or gems[object] and gemDisplay
			if omit then
				local copy={}
				for key,value in pairs(fields) do if not omit[key] then copy[key]=value end end
				projected.objects.skills[object]=copy
			else
				projected.objects.skills[object]=fields
			end
		end
	end
	-- Frame-local caches/derived native active skill objects are not saved
	-- build inputs. Keep calculator identity, all existing scalar main output,
	-- the complete input tree, character level and rebuild revision. Exact
	-- native reassessments still compare the original baseline after each task.
	projected.calculation={}
	for key,value in pairs(snapshot.calculation) do
		if not key:match("^cache:") and not key:match("^gemAudit:cache:") then
			projected.calculation[key]=value
		end
	end
	projected.calculation["workflow:outputRevision"]=revision
	projected.objects.calculation={}
	local input=snapshot.calculation["budgetAudit:input"]
	local source=snapshot.objects.calculation or {}
	if input then
		local fields=assert(source[input],"workflow calculator input unavailable")
		projected.objects.calculation[input]=fields
		for _,value in pairs(fields) do
			if type(value)=="table" then
				projected.objects.calculation[value]=assert(source[value],"workflow nested input unavailable")
			end
		end
	end
	return projected
end

-- Disposable regression checks both audits without touching the live build.
function TradeQueryClass.AIWorkflowFrameFixture()
	local slot,item,group,gem,list,sets,input={},{},{},{},{},{},{}
	group.gemList={gem}
	list[1]=group
	local display,displayEntry,cache,computed={},{},{},{}
	local function sample()
		return {tree={},paths={},selections={},equipment={selected=1},skills={},config={},
			calculation={["budgetAudit:input"]=input,["cache:CALCULATOR"]=cache,["output:Life"]=100},
			objects={equipment={[slot]={selItemId=1,active=true,nodeId=12,weaponSet=1,dropHeight=20,
				dropUp=false,searchTerm=""},[item]={raw="fixture",variant=1}},
				skills={[group]={gemList=group.gemList,displayGemList=display,mainActiveSkill=1},
					[gem]={gemId="fixture",level=18,quality=0,enabled=true,displayEffect=displayEntry},
					[display]={[1]=displayEntry},[displayEntry]={text="derived"}},
				calculation={[input]={skill=1},[computed]={derived=1}}}}
	end
	local a,b=sample(),sample()
	if not bridgeGemPreservationCompare(a,b) then return false end
	b.objects.equipment[slot].dropHeight=40
	b.objects.equipment[slot].searchTerm="fixture"
	b.objects.skills[displayEntry].text="redrawn"
	b.objects.skills[gem].displayEffect={}
	b.calculation["cache:CALCULATOR"]={}
	b.objects.calculation[computed].derived=2
	if bridgeGemPreservationCompare(a,b) then return false end
	local pa=TradeQueryClass.AIWorkflowFrameSnapshot(a,{slot},sets,list,1)
	local function matches(revision)
		return bridgeGemPreservationCompare(pa,TradeQueryClass.AIWorkflowFrameSnapshot(b,{slot},sets,list,revision or 1))
	end
	if not matches() or matches(2) or a.objects.equipment[slot].dropHeight~=20 then return false end
	for _,key in ipairs({"selItemId","active","nodeId","weaponSet"}) do
		local saved=b.objects.equipment[slot][key]
		b.objects.equipment[slot][key]=nil
		if matches() then return false end
		b.objects.equipment[slot][key]=saved
	end
	for _,key in ipairs({"gemId","level","quality","enabled"}) do
		local saved=b.objects.skills[gem][key]
		b.objects.skills[gem][key]=nil
		if matches() then return false end
		b.objects.skills[gem][key]=saved
	end
	b.objects.skills[group].mainActiveSkill=2
	if matches() then return false end
	b.objects.skills[group].mainActiveSkill=1
	b.objects.equipment[item].raw="changed fixture"
	if matches() then return false end
	b.objects.equipment[item].raw="fixture"
	b.objects.calculation[input].skill=2
	if matches() then return false end
	b.objects.calculation[input].skill=1
	b.calculation["output:Life"]=101
	if matches() then return false end
	b.calculation["output:Life"]=100
	b.config.changed=true
	if matches() then return false end
	b.config.changed=nil
	b.tree.changed=true
	return not matches()
end

function TradeQueryClass:AIWorkflowContextValid(dir,request,build,now,before)
	if not request.id:match("^wf%-") then
		self.aiWorkflowContext=nil
		return true
	end
	local file=io.open(dir.."workflow-child.json","r")
	if not file then return false,1 end
	local raw=file:read(1025)
	file:close()
	if not raw or #raw>1024 then return false,2 end
	local ok,marker=pcall(dkjson.decode,raw)
	if not ok or not bridgeExactFields(marker,{version=true,parentId=true,childId=true,initial=true,expiresAt=true})
		or marker.version~=1 or marker.childId~=request.id
		or type(marker.parentId)~="string" or #marker.parentId<1 or #marker.parentId>64
		or not marker.parentId:match("^[%w_-]+$")
		or (marker.initial~=0 and marker.initial~=1)
		or type(marker.expiresAt)~="number" or marker.expiresAt%1~=0 then return false,3 end
	if now>=marker.expiresAt or marker.expiresAt-now>900 then return false,4 end
	if marker.initial==1 then
		if request.kind~="assessment" then return false,3 end
		if before then
			self.aiWorkflowContext=nil
			return true
		end
		-- Initial assessment has already passed its full native transaction
		-- guard. Run the disposable projection regression before accepting it.
		local fixtureOK,passed=pcall(self.AIWorkflowFrameFixture)
		if not fixtureOK or not passed then return false,5 end
		local captured,snapshot=pcall(self.AIProgressionPreservationSnapshot,build)
		if not captured then return false,5 end
		local projected,frame=pcall(self.AIWorkflowFrameSnapshot,snapshot,build.itemsTab.slots,
			build.skillsTab.skillSets,build.skillsTab.socketGroupList,build.outputRevision)
		if not projected then return false,5 end
		self.aiWorkflowContext={parentId=marker.parentId,build=build,snapshot=frame}
		return true
	end
	local context=self.aiWorkflowContext
	if not context or context.parentId~=marker.parentId or context.build~=build then return false,6 end
	local captured,snapshot=pcall(self.AIProgressionPreservationSnapshot,build)
	if not captured then return false,5 end
	local compared,same,count,category
	if before then
		local projected,frame=pcall(self.AIWorkflowFrameSnapshot,snapshot,build.itemsTab.slots,
			build.skillsTab.skillSets,build.skillsTab.socketGroupList,build.outputRevision)
		if not projected then return false,5 end
		compared,same,count,category=pcall(bridgeGemPreservationCompare,context.snapshot,frame)
		if not compared then return false,7 end
		if not same or count~=7 then return false,8,count,category end
		-- Keep the unfiltered audit for this synchronous calculation.
		context.transaction=snapshot
		context.childId=request.id
	else
		if not context.transaction or context.childId~=request.id then return false,6 end
		local baseline=context.transaction
		context.transaction,context.childId=nil,nil
		compared,same,count,category=pcall(bridgeGemPreservationCompare,baseline,snapshot)
		if not compared then return false,7 end
		if not same or count~=7 then return false,8,count,category end
	end
	return true
end

function TradeQueryClass:PollAIBuildAnalysis()
	local now = os.time()
	if self.aiAnalysisPollAt and now >= self.aiAnalysisPollAt and now - self.aiAnalysisPollAt < (self.aiAnalysisPollInterval or 5) then return end
	self.aiAnalysisPollAt = now
	self.aiEquipmentPending=nil
	self.aiAnalysisPollInterval = 5 -- idle, invalid or completed request
	local root = os.getenv("LOCALAPPDATA")
	if not root or root == "" then return end
	local dir = root .. "/PoBTradeBridge/"
	-- Local-only, bounded diagnostic: refresh unchanged state every 15 seconds.
	-- Its file timestamp distinguishes an inactive build frame loop from a busy calculation gate.
	local function state(message)
		message = tostring(message):gsub("[\r\n]", " "):sub(1, 512)
		if self.aiAnalysisState == message and self.aiAnalysisStateWrittenAt
			and now >= self.aiAnalysisStateWrittenAt and now - self.aiAnalysisStateWrittenAt < 15 then return end
		local log = io.open(dir .. "analysis-status.txt", "w")
		if log then
			log:write(os.date("%Y-%m-%d %H:%M:%S") .. " " .. message .. "\n")
			log:close()
			self.aiAnalysisState = message
			self.aiAnalysisStateWrittenAt = now
		end
	end
	if self.aiBridgeBusy or (self.tradeQueryGenerator and self.tradeQueryGenerator.calcContext
		and self.tradeQueryGenerator.calcContext.co) then state("Waiting: trade calculation busy"); return end
	local enabled = io.open(dir .. "auto-analysis.enabled", "r")
	if not enabled then
		self.aiHistoryLoaded=false; self.aiComparisonHistory=nil
		state("Waiting: local analysis opt-in missing"); return
	end
	enabled:close()
	self:AILoadComparisonHistory(dir,self.itemsTab.build)
	local file = io.open(dir .. "request.json", "r")
	if not file then state("Waiting: request missing or unreadable"); return end
	local raw = file:read(16385)
	file:close()
	if not raw or #raw > 16384 then state("Rejected: request size"); return end
	local ok, request = pcall(dkjson.decode, raw)
	if not ok or type(request) ~= "table" or request.version ~= 1 or (request.kind ~= "analysis" and request.kind ~= "combination" and request.kind ~= "passive" and request.kind ~= "gem" and request.kind ~= "reservation" and request.kind ~= "budget" and request.kind ~= "progression" and request.kind ~= "trade_search" and request.kind ~= "assessment")
		or type(request.id) ~= "string" or #request.id < 1 or #request.id > 64
		or not request.id:match("^[%w_-]+$") or type(request.league) ~= "string"
		or #request.league < 1 or #request.league > 100 then state("Waiting: request is not a valid offline analysis"); return end
	local manualBatch
	if request.kind == "assessment" then
		if type(request.expectedLevel)~="number" or request.expectedLevel%1~=0
			or request.expectedLevel<1 or request.expectedLevel>100 then state("Rejected: invalid assessment request"); return end
		for key in pairs(request) do
			if key~="version" and key~="kind" and key~="id" and key~="league" and key~="expectedLevel" then
				state("Rejected: invalid assessment request"); return
			end
		end
	elseif request.kind == "trade_search" then
		if not bridgeManualTradePlanValid(request) then state("Rejected: invalid manual trade plan"); return end
	elseif request.kind == "combination" then
		if not bridgeCombinationRequestValid(request) then state("Rejected: invalid combination request"); return end
	elseif request.kind == "passive" then
		if not bridgePassiveRequestValid(request) then state("Rejected: invalid passive request"); return end
	elseif request.kind == "gem" then
		if not bridgeGemRequestValid(request) then state("Rejected: invalid gem request"); return end
	elseif request.kind == "reservation" then
		if not bridgeReservationRequestValid(request) then state("Rejected: invalid reservation request"); return end
	elseif request.kind == "budget" then
		if not bridgeBudgetRequestValid(request) then state("Rejected: invalid budget request"); return end
	elseif request.kind == "progression" then
		if not require("Modules.AIProgression").requestPlan(request) then state("Rejected: invalid progression request"); return end
	else
		for key in pairs(request) do
			if key ~= "version" and key ~= "kind" and key ~= "id" and key ~= "league" then state("Rejected: unexpected request field"); return end
		end
	end
	local path = dir .. "result-" .. request.id .. ".json"
	local existing = io.open(path, "r")
	if existing then existing:close(); state("Result exists: " .. request.id); return end
	self.aiAnalysisPollInterval = 1 -- active local request, no network calls
	if request.kind == "trade_search" then
		local reason
		manualBatch,reason=bridgeReadManualBatch(dir,request)
		if not manualBatch then
			self.aiEquipmentPending={build=self.itemsTab.build,id=request.id,slot=request.slot,
				level=request.expectedLevel,maxChaos=request.maxChaos,maxCandidates=request.maxCandidates,
				state=reason=="missing" and "approval_required" or "invalid_evidence"}
			state(reason=="missing" and "Waiting: local manual approval and evidence" or "Rejected: invalid local manual evidence")
			return
		end
	end
	local build = self.itemsTab.build
	if not build or build.buildFlag or not build.calcsTab or not build.calcsTab.miscCalculator then
		state("Waiting: build calculations not ready"); return
	end
	state("Calculating: " .. request.id)
	local report = { version = 1, kind = request.kind, id = request.id, league = request.league, generatedAt = now }
	local success, calcError
	local contextOK,contextCode,contextCount,contextCategory=self:AIWorkflowContextValid(dir,request,build,now,true)
	if not contextOK then
		report.workflowDiagnostic={phase=1,code=contextCode,categories=contextCount or 0,
			category=contextCategory or 0,errorLine=0}
		success,calcError=false,"workflow context unavailable or changed"
	elseif request.kind == "assessment" then
		success, calcError = pcall(self.RunAIBuildAssessment,self,build,request,report)
	elseif request.kind == "trade_search" then
		success, calcError = pcall(self.RunAIManualTradeEvaluation,self,build,request,report,manualBatch)
	elseif request.kind == "progression" then
		success, calcError = pcall(self.RunAIProgressionRequest,self,build,request,report)
	elseif request.kind == "analysis" and (request.id == "jug-trade-equipment-native-20261203-01"
		or request.id == "jug-trade-compatibility-20261203-01"
		or request.id == "jug-trade-ranking-20261203-01") then
		success, calcError = pcall(self.RunAITradeEquipmentFixture,self,build,request,report)
	elseif request.kind == "analysis" and request.id == "jug-progression-roadmap-20261203-01" then
		success, calcError = pcall(self.RunAIRoadmapProgressionFixture,self,build,request,report)
	elseif request.kind == "analysis" and request.id == "jug-progression-combined-20261203-01" then
		success, calcError = pcall(self.RunAICombinedProgressionFixture,self,build,request,report)
	elseif request.kind == "analysis" and request.id == "jug-progression-budget-20261203-01" then
		success, calcError = pcall(self.RunAIBudgetProgressionFixture,self,build,request,report)
	elseif request.kind == "analysis" and request.id == "jug-progression-equipment-20261203-01" then
		success, calcError = pcall(self.RunAIEquipmentProgressionFixture,self,build,request,report)
	elseif request.kind == "analysis" and request.id == "jug-progression-gem-20261203-01" then
		success, calcError = pcall(self.RunAIGemProgressionFixture,self,build,request,report)
	elseif request.kind == "analysis" and (request.id == "jug-progression-passive-20261203-04"
		or request.id == "jug-progression-level-20261203-01"
		or request.id == "jug-progression-baseline-20261203-01") then
		success, calcError = pcall(self.RunAIProgressionFixture,self,build,request,report)
	else
		success, calcError = pcall(function()
		if request.kind == "budget" then
			local processed,reason,audit=bridgeProcessBudgetRequest(build,request,report)
			assert(processed and audit.categories==7 and audit.unchanged==1,"budget transaction unavailable: "..tostring(reason))
			return
		end
		local _, output = build.calcsTab:GetMiscCalculator()
		assert(type(output) == "table" and type(output.Life) == "number", "missing baseline")
		if request.kind == "combination" then
			bridgeProcessCombinationRequest(build, output, request, report)
			return
		elseif request.kind == "passive" then
			-- Apply the complete seven-category audit even to a rejected
			-- candidate or reference-only batch, not merely tree allocation.
			local processed,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
				bridgeProcessPassiveRequest(build,output,request,report)
				return true
			end,self.AIProgressionPreservationSnapshot)
			if request.id:match("^wf%-") and (not processed or audit.categories~=7 or audit.unchanged~=1) then
				report.workflowDiagnostic={phase=2,code=reason or 99,categories=audit.categories or 0,
					category=audit.category or 0,errorLine=audit.errorLine or 0}
			end
			assert(processed and audit.categories==7 and audit.unchanged==1,"passive batch preservation unavailable")
			return
		elseif request.kind == "gem" then
			bridgeProcessGemRequest(build, output, request, report)
			return
		elseif request.kind == "reservation" then
			bridgeProcessReservationRequest(build, output, request, report)
			return
		end
		report.baseline = bridgeSnapshot(output)
		report.baseline.CharacterLevel = build.characterLevel
		bridgeCharacterSnapshot(build, report.baseline)
		bridgeSocketSnapshot(build, report.baseline)
		-- Read native individual reservation contributions from a detached view.
		-- The saved build, all selected sets and calculator caches must survive.
		if request.id == "jug-reservation-baseline-20261202-01" or request.id == "jug-reservation-baseline-20261202-02" or request.id == "jug-reservation-baseline-20261202-03" then
			local stats = report.baseline
			stats.AIReservationBaselineTest = -1
			local checks, passed, failed = 0, 0, 0
			local function check(value)
				checks = checks + 1
				if value then
					passed = passed + 1
				else
					failed = failed + 1
					-- Bound exported diagnostics, with numeric assertion ordinals only.
					if failed <= 16 then stats["AIReservationBaselineFailedCheck"..failed] = checks end
				end
			end
			local function finite(value)
				return type(value) == "number" and value == value and math.abs(value) < 1e12
			end
			local function equal(a,b)
				return finite(a) and finite(b) and math.abs(a-b) <= 1e-6 * math.max(1,math.abs(a),math.abs(b))
			end
			local evidence, reason, audit = bridgeGuardGemEvaluation(build,nil,function()
				local out,native = build.calcsTab.calcs.getAIReservationBaseline(build)
				if not out then return nil,native end
				return {output=out,native=native}
			end)
			stats.AIReservationBaselinePreservationCategories = audit.categories
			stats.AIReservationBaselinePreservationMet = audit.unchanged
			if not evidence then
				stats.AIReservationBaselineReason = reason or 0
			else
				local ok,err = pcall(function()
					local out,native = evidence.output,evidence.native
					check(audit.categories == 7 and audit.unchanged == 1)
					-- Use the same native CombinedDPS field as the validated gem reference.
					-- FullDPS is optional when no full-DPS skill list is configured.
					for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
						local prefix = "AIReservationBaselineCompare"..key
						local actual, expected = out[key], output[key]
						local matches = equal(actual,expected)
						stats[prefix.."Met"] = matches and 1 or 0
						stats[prefix.."ActualKnown"] = finite(actual) and 1 or 0
						stats[prefix.."ExpectedKnown"] = finite(expected) and 1 or 0
						if finite(actual) then stats[prefix.."Actual"] = actual end
						if finite(expected) then stats[prefix.."Expected"] = expected end
						check(matches)
					end
					local rows = native.reservation.skills
					local seen, active = {}, {}
					for _,skill in ipairs(native.activeSkills) do active[skill] = true end
					local names = {["Precision"]="Precision",["Clarity"]="Clarity",
						["Flesh and Stone"]="FleshAndStone",["Purity of Elements"]="PurityOfElements"}
					local found = {}
					local eligible,reserving,disabled = 0,0,0
					check(#rows == #native.activeSkills and #rows > 0)
					for _,row in ipairs(rows) do
						check(active[row.skill] and not seen[row.skill])
						seen[row.skill] = true
						check(row.status == 1 or row.status == 0 or row.status == -1)
						if row.status == 1 then
							eligible = eligible + 1
							local nonzero = false
							local skill = row.skill
							local name = skill.activeEffect.grantedEffect.name
							local label = names[name]
							for _,pool in ipairs({"Life","Mana"}) do
								local r = row[pool]
								check(type(r) == "table")
								if type(r) == "table" then
									for _,key in ipairs({"baseFlat","basePercent","reservedFlat","reservedPercent","efficiency","efficiencyMore","supportMultiplier"}) do
										check(finite(r[key]))
									end
									check(finite(r.reservedFlat) and r.reservedFlat >= 0 and finite(r.reservedPercent) and r.reservedPercent >= 0)
									if r.reservedPercent > 0 then
										check(equal(skill.skillData[pool.."ReservedPercent"],r.reservedPercent))
									elseif r.reservedFlat > 0 then
										check(equal(skill.skillData[pool.."ReservedBase"],r.reservedFlat))
									end
									nonzero = nonzero or r.reservedFlat > 0 or r.reservedPercent > 0
									if label then
										local prefix = "AIReservation"..label..pool
										stats[prefix.."Flat"],stats[prefix.."Percent"] = r.reservedFlat,r.reservedPercent
										stats[prefix.."Efficiency"],stats[prefix.."EfficiencyMore"] = r.efficiency,r.efficiencyMore
									end
								end
							end
							if nonzero then reserving = reserving + 1 end
							if label then
								check(not found[label] and nonzero)
								found[label] = row
							end
						else
							check(row.Life == nil and row.Mana == nil)
							if row.status == -1 then disabled = disabled + 1 end
						end
					end
					for _,label in pairs(names) do check(found[label] ~= nil) end
					local function positive(row,pool)
						return row and row[pool] and (row[pool].reservedFlat > 0 or row[pool].reservedPercent > 0)
					end
					check(positive(found.Clarity,"Life") and not positive(found.Clarity,"Mana"))
					check(positive(found.FleshAndStone,"Mana"))
					check(positive(found.PurityOfElements,"Mana"))
					stats.AIReservationBaselineSkillCount = #rows
					stats.AIReservationBaselineEligibleCount = eligible
					stats.AIReservationBaselineReservingCount = reserving
					stats.AIReservationBaselineDisabledCount = disabled
					stats.AIReservationBaselineLifeReserved = out.LifeReserved
					stats.AIReservationBaselineManaReserved = out.ManaReserved
				end)
				if not ok then
					stats.AIReservationBaselineErrorLine = tonumber(tostring(err):match(":(%d+):")) or 0
				else
					stats.AIReservationBaselineTest = checks == passed and 1 or 0
				end
			end
			stats.AIReservationBaselineChecks,stats.AIReservationBaselinePassed = checks,passed
			stats.AIReservationBaselineFailedCount = failed
		end
		-- Native reservation accounting fixture, including isolated synthetic pools.
		if request.id == "jug-reservation-accounting-20261202-01" then
			local stats = report.baseline
			stats.AIReservationAccountingTest = -1
			local checks, passed, failed = 0,0,0
			local function check(value)
				checks = checks + 1
				if value then passed = passed + 1 else
					failed = failed + 1
					if failed <= 16 then stats["AIReservationAccountingFailedCheck"..failed] = checks end
				end
			end
			local function equal(a,b)
				return type(a) == "number" and type(b) == "number"
					and math.abs(a-b) <= 1e-9 * math.max(1,math.abs(a),math.abs(b))
			end
			local calcs = build.calcsTab.calcs
			local evidence,reason,audit = bridgeGuardGemEvaluation(build,nil,function()
				local out,native = calcs.getAIReservationBaseline(build)
				if not out then return nil,native end
				local accounting,why = calcs.getAIReservationAccounting(out,native.reservation)
				if not accounting then return nil,why end
				return {output=out,accounting=accounting}
			end)
			stats.AIReservationAccountingPreservationCategories = audit.categories
			stats.AIReservationAccountingPreservationMet = audit.unchanged
			if not evidence then stats.AIReservationAccountingReason = reason or 0 else
				local ok,err = pcall(function()
					check(audit.categories == 7 and audit.unchanged == 1)
					for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
						check(equal(evidence.output[key],output[key]))
					end
					for _,pool in ipairs({"Life","Mana"}) do
						local row = evidence.accounting[pool]
						check(row.contributionsMet == 1)
						check(row.accountingMet == 1)
						check(row.poolKnown == 1)
						check(row.overreserved == 0)
						for key,value in pairs(row) do
							if type(value) == "number" and value == value and math.abs(value) < 1e12 then
								stats["AIReservationAccounting"..pool..key:sub(1,1):upper()..key:sub(2)] = value
							end
						end
					end
					-- Exercise the native aggregation function on disposable pools only.
					-- No build, gear, skill group or configuration is modified.
					local synthetic = {
						initial = {
							Life = {base=0,percent=25,uncancellablePercent=25},
							Mana = {base=0,percent=0,uncancellablePercent=7},
						},
						skills = {
							{status=1,Life={reservedFlat=90,reservedPercent=0},Mana={reservedFlat=0,reservedPercent=25}},
							{status=1,Life={reservedFlat=0,reservedPercent=0},Mana={reservedFlat=0,reservedPercent=25}},
							{status=0}, {status=-1},
						},
					}
					local actor = {
						output={Life=100,Mana=101},
						modDB={conditions={},Sum=function() return 0 end},
						reserved_LifeBase=90,reserved_LifePercent=25,
						reserved_ManaBase=0,reserved_ManaPercent=50,
						uncancellable_LifeReservation=25,uncancellable_ManaReservation=7,
					}
					doActorLifeManaReservation(actor,false,synthetic)
					local edge = assert(calcs.getAIReservationAccounting(actor.output,synthetic))
					check(edge.Life.contributionsMet == 1 and edge.Life.accountingMet == 1)
					check(edge.Life.nonSkillPercent == 25)
					check(edge.Life.nativeRawReserved == 115 and edge.Life.nativeReserved == 100)
					check(edge.Life.nativeUnreserved == -15 and edge.Life.overreserved == 1)
					check(edge.Mana.contributionsMet == 1 and edge.Mana.accountingMet == 1)
					check(edge.Mana.nativeRawReserved == 51 and edge.Mana.nativeUnreserved == 50)
					check(edge.Mana.individualRounded == 52 and edge.Mana.roundingDifference == 1)
					check(edge.Mana.nonSkillPercent == 0 and edge.Mana.nativeUncancellablePercent == 7)
					check(edge.Mana.overreserved == 0)
					-- Recalculate with a different maximum; prior evidence must be replaced.
					actor.output = {Life=100,Mana=200}
					doActorLifeManaReservation(actor,false,synthetic)
					local changed = assert(calcs.getAIReservationAccounting(actor.output,synthetic))
					check(changed.Mana.max == 200 and changed.Mana.nativeRawReserved == 100)
					check(changed.Mana.accountingMet == 1 and changed.Mana.roundingDifference == 0)
					actor.output = {Life=100,Mana=0}
					doActorLifeManaReservation(actor,false,synthetic)
					local zero = assert(calcs.getAIReservationAccounting(actor.output,synthetic))
					check(zero.Mana.poolKnown == 0 and zero.Mana.accountingMet == -1 and zero.Mana.overreserved == -1)
					check(zero.Mana.nativeReserved == nil and zero.Mana.nativeUnreserved == nil)
					check(zero.Mana.contributionsMet == 1 and zero.Mana.nativePercent == 50)
					-- Reject incomplete evidence and flag inconsistent aggregate contributions.
					synthetic.pools.Life.base = 91
					local inconsistent = assert(calcs.getAIReservationAccounting(actor.output,synthetic))
					check(inconsistent.Life.contributionsMet == 0 and inconsistent.Life.accountingMet == 0)
					synthetic.skills[1].Life = nil
					local incomplete,why = calcs.getAIReservationAccounting(actor.output,synthetic)
					check(incomplete == nil and why == 4)
				end)
				if not ok then
					stats.AIReservationAccountingErrorLine = tonumber(tostring(err):match(":(%d+):")) or 0
				else
					stats.AIReservationAccountingTest = checks == passed and 1 or 0
				end
			end
			stats.AIReservationAccountingChecks,stats.AIReservationAccountingPassed = checks,passed
			stats.AIReservationAccountingFailedCount = failed
		end
		-- Hypothetical global efficiency sensitivity; not an item recommendation.
		if request.id == "jug-reservation-efficiency-20261202-01" then
			local stats = report.baseline
			stats.AIReservationEfficiencyTest = -1
			local checks,passed,failed = 0,0,0
			local function check(value)
				checks = checks + 1
				if value then passed = passed + 1 else
					failed = failed + 1
					if failed <= 16 then stats["AIReservationEfficiencyFailedCheck"..failed] = checks end
				end
			end
			local function equal(a,b)
				return type(a) == "number" and type(b) == "number"
					and math.abs(a-b) <= 1e-9 * math.max(1,math.abs(a),math.abs(b))
			end
			local calcs = build.calcsTab.calcs
			local ok,err = pcall(function()
				local expected = bridgeGemPreservationSnapshot(build)
				local function evaluate(scope,delta)
					local result,reason,audit = bridgeGuardGemEvaluation(build,expected,function()
						local out,native
						if scope then out,native = calcs.getAIReservationEfficiencyOutput(build,scope,delta)
						else out,native = calcs.getAIReservationBaseline(build) end
						if not out then return nil,native end
						local accounting,why = calcs.getAIReservationAccounting(out,native.reservation)
						if not accounting then return nil,why end
						return {output=out,native=native,accounting=accounting}
					end)
					check(audit.categories == 7 and audit.unchanged == 1)
					return result,reason
				end
				local reference,why = evaluate()
				if not reference then stats.AIReservationEfficiencyReason = why or 0; error("baseline unavailable") end
				for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
					check(equal(reference.output[key],output[key]))
				end
				local function index(result)
					local rows = {}
					for _,row in ipairs(result.native.reservation.skills) do
						if row.status == 1 then
							local id = row.skill.activeEffect.grantedEffect.id
							assert(id and not rows[id],"ambiguous fixture skill identity")
							rows[id] = row
						end
					end
					return rows
				end
				local baseRows = index(reference)
				local cases = {
					{"ManaGain","Mana",20},{"LifeGain","Life",20},
					{"AllGain","All",20},{"ManaLoss","Mana",-20},
					{"ManaRepeat","Mana",20},
				}
				local first
				for i,case in ipairs(cases) do
					local label,scope,delta = case[1],case[2],case[3]
					local prefix = "AIReservationEfficiency"..label
					local result,reason = evaluate(scope,delta)
					check(result ~= nil)
					if not result then stats[prefix.."Reason"] = reason or 0
					else
						local rows = index(result)
						local count = 0
						for id,base in pairs(baseRows) do
							local row = rows[id]
							check(row ~= nil)
							if row then
								count = count + 1
								for _,pool in ipairs({"Life","Mana"}) do
									local r,b = row[pool],base[pool]
									local applies = scope == "All" or scope == pool
									check(equal(r.efficiency,b.efficiency+(applies and delta or 0)))
									check(equal(r.efficiencyMore,b.efficiencyMore))
									check(equal(r.supportMultiplier,b.supportMultiplier))
									if not applies then
										check(equal(r.reservedFlat,b.reservedFlat) and equal(r.reservedPercent,b.reservedPercent))
									elseif delta > 0 then
										check(r.reservedFlat <= b.reservedFlat and r.reservedPercent <= b.reservedPercent)
									else
										check(r.reservedFlat >= b.reservedFlat and r.reservedPercent >= b.reservedPercent)
									end
								end
							end
						end
						local actualCount = 0
						for _ in pairs(rows) do actualCount = actualCount + 1 end
						check(count == actualCount and count == 4)
						check(#result.native.reservation.skills == #reference.native.reservation.skills)
						for _,pool in ipairs({"Life","Mana"}) do
							local r,b = result.accounting[pool],reference.accounting[pool]
							check(r.accountingMet == 1 and r.poolKnown == 1 and r.overreserved == 0)
							check(equal(r.max,b.max))
							local applies = scope == "All" or scope == pool
							if not applies then check(equal(r.nativeRawReserved,b.nativeRawReserved))
							elseif delta > 0 then check(r.nativeRawReserved < b.nativeRawReserved)
							else check(r.nativeRawReserved > b.nativeRawReserved) end
							stats[prefix..pool.."Reserved"] = r.nativeReserved
							stats[prefix..pool.."Unreserved"] = r.nativeUnreserved
							stats[prefix..pool.."Freed"] = r.nativeUnreserved-b.nativeUnreserved
						end
						for _,key in ipairs({"CombinedDPS","TotalEHP","ManaCost"}) do
							local value = result.output[key]
							check(type(value) == "number" and value == value and math.abs(value) < 1e12)
							stats[prefix..key] = value
						end
						if i == 1 then first = result
						elseif i == #cases then
							check(first ~= nil)
							if first then
								for _,key in ipairs({"LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","CombinedDPS","TotalEHP"}) do
									check(equal(first.output[key],result.output[key]))
								end
							end
						end
					end
				end
				for _,case in ipairs({{"Unknown",20},{"Mana",0},{"Mana",101},{"Life",-51},{"All",1.5},{"Life","20"}}) do
					local result,reason = evaluate(case[1],case[2])
					check(result == nil and reason == 11)
				end
				local after = evaluate()
				check(after ~= nil)
				if after then
					for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
						check(equal(after.output[key],reference.output[key]))
					end
				end
			end)
			if not ok then stats.AIReservationEfficiencyErrorLine = tonumber(tostring(err):match(":(%d+):")) or 0
			else stats.AIReservationEfficiencyTest = checks == passed and 1 or 0 end
			stats.AIReservationEfficiencyChecks,stats.AIReservationEfficiencyPassed = checks,passed
			stats.AIReservationEfficiencyFailedCount = failed
		end
		-- Native single-aura changes: real socketed instances, never saved changes.
		if request.id == "jug-reservation-aura-20261202-01" then
			local stats = report.baseline
			stats.AIReservationAuraTest = -1
			local checks,passed,failed = 0,0,0
			local function check(value)
				checks = checks + 1
				if value then passed = passed + 1 else
					failed = failed + 1
					if failed <= 16 then stats["AIReservationAuraFailedCheck"..failed] = checks end
				end
			end
			local function equal(a,b)
				return type(a) == "number" and type(b) == "number"
					and math.abs(a-b) <= 1e-9 * math.max(1,math.abs(a),math.abs(b))
			end
			local calcs = build.calcsTab.calcs
			local ok,err = pcall(function()
				local expected = bridgeGemPreservationSnapshot(build)
				local function guarded(fn)
					local result,reason,audit = bridgeGuardGemEvaluation(build,expected,fn)
					check(audit.categories == 7 and audit.unchanged == 1)
					stats.AIReservationAuraPreservationCategories = audit.categories
					stats.AIReservationAuraPreservationMet = audit.unchanged
					return result,reason
				end
				local reference,why = guarded(function()
					local out,native = calcs.getAIReservationBaseline(build)
					if not out then return nil,native end
					local accounting,reason = calcs.getAIReservationAccounting(out,native.reservation)
					if not accounting then return nil,reason end
					local rank = bridgeGemRankSnapshot(build,out,native,{aiSkillGroups=native.skillGroups},native)
					return {output=out,native=native,accounting=accounting,stats=rank.stats}
				end)
				if not reference then stats.AIReservationAuraReason = why or 0; error("reference unavailable") end
				for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
					check(equal(reference.output[key],output[key]))
				end
				check(reference.stats.AIGemResourceStatus == 1)
				local groups = build.skillsTab.socketGroupList
				local function find(id)
					local gi,gj,gem
					for i,group in ipairs(groups) do
						for j,g in ipairs(group.gemList) do
							if g.gemId == id and g.enabled and group.enabled then
								assert(not gem,"ambiguous fixture target")
								gi,gj,gem = i,j,g
							end
						end
					end
					assert(gem,"fixture target absent")
					return gi,gj,gem
				end
				local root = "Metadata/Items/Gems/SkillGem"
				local ci,cj,clarity = find(root.."Clarity")
				local pi,pj,precision = find(root.."Precision")
				local fi,fj,flesh = find(root.."FleshAndStone")
				assert(clarity.level < 20 and precision.level > 1,"fixture level targets unavailable")
				local function evaluate(i,j,old,id,level,quality)
					return guarded(function()
						local out,native,override = calcs.getAIAuraChangeOutput(build,i,j,old,id,level,quality)
						if not out then return nil,native end
						local rank = bridgeGemRankSnapshot(build,out,native,override,reference.native)
						return {output=out,native=native,stats=rank.stats,accounting=native.accounting}
					end)
				end
				local cases = {
					{"Clarity20",ci,cj,clarity,clarity.gemId,20},
					{"Precision1",pi,pj,precision,precision.gemId,1},
					{"Determination",fi,fj,flesh,root.."Determination",flesh.level},
					{"ClarityRepeat",ci,cj,clarity,clarity.gemId,20},
				}
				local first
				for k,case in ipairs(cases) do
					local label,i,j,gem,id,level = unpack(case)
					local prefix = "AIReservationAura"..label
					local row,reason = evaluate(i,j,gem.gemId,id,level,gem.quality)
					check(row ~= nil)
					if not row then stats[prefix.."Reason"] = reason or 0
					else
						local n,out,r = row.native,row.output,row.stats
						check(n.changedGem == n.skillGroups[i].gemList[j])
						check(n.changedReservation.skill.activeEffect.srcInstance == n.changedGem)
						check(n.changedReservation.status == 1 and n.changedGem.gemId == id and n.changedGem.level == level)
						check(#n.activeSkills == #reference.native.activeSkills)
						check(r.AIGemChanges == 1 and r.AIGemItemsMet == 1 and r.AIGemMainSkillMet == 1)
						check(n.mainSkill.activeEffect.grantedEffect == reference.native.mainSkill.activeEffect.grantedEffect)
						for _,pool in ipairs({"Life","Mana"}) do
							local a,b = row.accounting[pool],reference.accounting[pool]
							check(a.accountingMet == 1 and a.poolKnown == 1 and a.overreserved == 0)
							check(equal(a.max,b.max))
							stats[prefix..pool.."Reserved"] = a.nativeReserved
							stats[prefix..pool.."Unreserved"] = a.nativeUnreserved
							stats[prefix..pool.."Freed"] = a.nativeUnreserved-b.nativeUnreserved
							stats[prefix..pool.."SkillFlat"] = n.changedReservation[pool].reservedFlat
							stats[prefix..pool.."SkillPercent"] = n.changedReservation[pool].reservedPercent
						end
						for _,key in ipairs({"CombinedDPS","TotalEHP","ManaCost","AIGemResourceStatus","AIGemResourceActivationMet",
							"AIGemResourceReservationMet","AIGemCompatibility","AIGemRequirementsMet","AIManaFullPoolBurstMargin",
							"AIManaAllRatesCombatMargin","AIResourceCalculatedCount","AIResourceSkillCount"}) do
							local value = r[key]
							check(type(value) == "number" and value == value and math.abs(value) < 1e12)
							if type(value) == "number" and value == value and math.abs(value) < 1e12 then stats[prefix..key] = value end
						end
						check(r.AIResourceCalculatedCount == r.AIResourceSkillCount and r.AIResourceSkillCount == 11)
						if label == "Clarity20" or label == "ClarityRepeat" then
							check(out.LifeUnreserved < reference.output.LifeUnreserved)
							check(equal(out.ManaUnreserved,reference.output.ManaUnreserved))
							check(r.AIManaAllRatesCombatMargin > reference.stats.AIManaAllRatesCombatMargin)
							check(r.AIGemResourceStatus == 1)
						elseif label == "Precision1" then
							check(out.LifeUnreserved > reference.output.LifeUnreserved)
							check(equal(out.ManaUnreserved,reference.output.ManaUnreserved))
							check(out.CombinedDPS < reference.output.CombinedDPS)
						else
							check(out.ManaUnreserved < reference.output.ManaUnreserved)
							check(equal(out.LifeUnreserved,reference.output.LifeUnreserved))
							check(r.AIGemResourceStatus == 0 and r.AIGemResourceActivationMet == 0)
							check(r.AIManaFullPoolBurstMargin < 0)
						end
						if k == 1 then first = row elseif k == #cases then
							check(first ~= nil)
							if first then
								for _,key in ipairs({"LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","CombinedDPS","TotalEHP"}) do
									check(equal(first.output[key],out[key]))
								end
							end
						end
					end
				end
				local invalid = {
					{ci,cj,clarity.gemId,clarity.gemId,clarity.level,clarity.quality,18},
					{ci,cj,root.."Precision",clarity.gemId,20,clarity.quality,12},
					{ci,cj,clarity.gemId,root.."Sunder",18,clarity.quality,17},
					{ci,cj,clarity.gemId,clarity.gemId,100,clarity.quality,14},
				}
				for _,case in ipairs(invalid) do
					local row,reason = evaluate(unpack(case,1,6))
					check(row == nil and reason == case[7])
				end
				local after = guarded(function()
					local out,native = calcs.getAIReservationBaseline(build)
					if not out then return nil,native end
					return {output=out}
				end)
				check(after ~= nil)
				if after then
					for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
						check(equal(after.output[key],reference.output[key]))
					end
				end
			end)
			if not ok then stats.AIReservationAuraErrorLine = tonumber(tostring(err):match(":(%d+):")) or 0
			else stats.AIReservationAuraTest = checks == passed and 1 or 0 end
			stats.AIReservationAuraChecks,stats.AIReservationAuraPassed = checks,passed
			stats.AIReservationAuraFailedCount = failed
		end
		-- Simultaneous reservation changes, calculated as one final native view.
		if request.id == "jug-reservation-combination-20261202-01" then
			local stats = report.baseline
			stats.AIReservationCombinationTest = -1
			local checks,passed,failed = 0,0,0
			local function check(value)
				checks = checks + 1
				if value then passed = passed + 1 else
					failed = failed + 1
					if failed <= 16 then stats["AIReservationCombinationFailedCheck"..failed] = checks end
				end
			end
			local function equal(a,b)
				return type(a) == "number" and type(b) == "number"
					and math.abs(a-b) <= 1e-9 * math.max(1,math.abs(a),math.abs(b))
			end
			local calcs = build.calcsTab.calcs
			local ok,err = pcall(function()
				local expected = bridgeGemPreservationSnapshot(build)
				local function guarded(fn)
					local result,reason,audit = bridgeGuardGemEvaluation(build,expected,fn)
					check(audit.categories == 7 and audit.unchanged == 1)
					stats.AIReservationCombinationPreservationCategories = audit.categories
					stats.AIReservationCombinationPreservationMet = audit.unchanged
					return result,reason
				end
				local reference,why = guarded(function()
					local out,native = calcs.getAIReservationBaseline(build)
					if not out then return nil,native end
					local accounting,reason = calcs.getAIReservationAccounting(out,native.reservation)
					if not accounting then return nil,reason end
					local rank = bridgeGemRankSnapshot(build,out,native,{aiSkillGroups=native.skillGroups},native)
					return {output=out,native=native,accounting=accounting,stats=rank.stats}
				end)
				if not reference then stats.AIReservationCombinationReason = why or 0; error("reference unavailable") end
				for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
					check(equal(reference.output[key],output[key]))
				end
				check(reference.stats.AIGemResourceStatus == 1)
				local root = "Metadata/Items/Gems/SkillGem"
				local function change(oldId,newId,level)
					local found
					for i,group in ipairs(build.skillsTab.socketGroupList) do
						for j,g in ipairs(group.gemList) do
							if g.gemId == root..oldId and g.enabled and group.enabled then
								assert(not found,"ambiguous fixture target")
								found = {groupIndex=i,gemIndex=j,expectedGemId=g.gemId,
									gemId=root..newId,level=level or g.level,quality=g.quality}
							end
						end
					end
					assert(found,"fixture target absent")
					return found
				end
				local clarity = change("Clarity","Clarity",20)
				local precision = change("Precision","Precision",1)
				local determination = change("FleshAndStone","Determination")
				local duplicate = change("Clarity","Precision",1)
				local function evaluate(changes,scope,delta)
					return guarded(function()
						local out,native,override = calcs.getAIAuraCombinationOutput(build,changes,scope,delta)
						if not out then return nil,native end
						local rank = bridgeGemRankSnapshot(build,out,native,override,reference.native)
						return {output=out,native=native,stats=rank.stats,accounting=native.accounting}
					end)
				end
				local cases = {
					{"Levels",{clarity,precision}},
					{"Expensive",{precision,determination}},
					{"Efficiency",{precision,determination},"Mana",100},
					{"Triple",{clarity,precision,determination},"All",100},
					{"Repeat",{determination,precision},"Mana",100},
				}
				local results = {}
				for _,case in ipairs(cases) do
					local label,changes,scope,delta = unpack(case)
					local prefix = "AIReservationCombination"..label
					local row,reason = evaluate(changes,scope,delta)
					check(row ~= nil)
					if not row then stats[prefix.."Reason"] = reason or 0
					else
						results[label] = row
						local n,out,r = row.native,row.output,row.stats
						check(#n.changedGems == #changes and #n.changedReservations == #changes)
						check(r.AIGemChanges == #changes and r.AIGemItemsMet == 1 and r.AIGemMainSkillMet == 1)
						check(n.mainSkill.activeEffect.grantedEffect == reference.native.mainSkill.activeEffect.grantedEffect)
						check(#n.activeSkills == #reference.native.activeSkills)
						for i,c in ipairs(changes) do
							local gem,reservation = n.changedGems[i],n.changedReservations[i]
							check(gem == n.skillGroups[c.groupIndex].gemList[c.gemIndex])
							check(gem.gemId == c.gemId and gem.level == c.level and gem.quality == c.quality)
							check(reservation.status == 1 and reservation.skill.activeEffect.srcInstance == gem)
							for _,pool in ipairs({"Life","Mana"}) do
								local v = reservation[pool]
								check(type(v.reservedFlat) == "number" and type(v.reservedPercent) == "number")
								stats[prefix.."Skill"..i..pool.."Flat"] = v.reservedFlat
								stats[prefix.."Skill"..i..pool.."Percent"] = v.reservedPercent
							end
						end
						for _,pool in ipairs({"Life","Mana"}) do
							local a,b = row.accounting[pool],reference.accounting[pool]
							check(a.accountingMet == 1 and a.poolKnown == 1 and a.overreserved == 0)
							check(equal(a.max,b.max))
							stats[prefix..pool.."Reserved"] = a.nativeReserved
							stats[prefix..pool.."Unreserved"] = a.nativeUnreserved
							stats[prefix..pool.."Freed"] = a.nativeUnreserved-b.nativeUnreserved
						end
						for _,key in ipairs({"CombinedDPS","TotalEHP","ManaCost","AIGemResourceStatus","AIGemResourceActivationMet",
							"AIGemResourceReservationMet","AIGemCompatibility","AIGemRequirementsMet","AIManaFullPoolBurstMargin",
							"AIManaAllRatesCombatMargin","AIResourceCalculatedCount","AIResourceSkillCount"}) do
							local value = r[key]
							check(type(value) == "number" and value == value and math.abs(value) < 1e12)
							if type(value) == "number" and value == value and math.abs(value) < 1e12 then stats[prefix..key] = value end
						end
						check(r.AIResourceCalculatedCount == r.AIResourceSkillCount and r.AIResourceSkillCount == 11)
						if label == "Levels" then
							check(equal(out.ManaUnreserved,reference.output.ManaUnreserved))
							check(out.LifeUnreserved < reference.output.LifeUnreserved)
							check(out.CombinedDPS < reference.output.CombinedDPS)
							check(r.AIGemResourceStatus == 1)
						elseif label == "Expensive" then
							check(out.ManaUnreserved < reference.output.ManaUnreserved)
							check(out.LifeUnreserved > reference.output.LifeUnreserved)
							check(r.AIGemResourceStatus == 0 and r.AIGemResourceActivationMet == 0)
							check(r.AIManaFullPoolBurstMargin < 0)
						elseif label == "Efficiency" then
							local prior = results.Expensive
							check(prior ~= nil)
							if prior then
								check(out.ManaUnreserved > prior.output.ManaUnreserved)
								check(equal(out.LifeUnreserved,prior.output.LifeUnreserved))
								check(equal(out.CombinedDPS,prior.output.CombinedDPS))
							end
							check(r.AIGemResourceStatus == 1 and r.AIGemResourceActivationMet == 1)
							check(r.AIManaFullPoolBurstMargin > 0)
						elseif label == "Triple" then
							check(out.ManaUnreserved > reference.output.ManaUnreserved)
							check(r.AIGemResourceStatus == 1)
						elseif label == "Repeat" then
							local prior = results.Efficiency
							check(prior ~= nil)
							if prior then
								for _,key in ipairs({"LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","CombinedDPS","TotalEHP"}) do
									check(equal(prior.output[key],out[key]))
								end
							end
						end
					end
				end
				local invalid = {
					{{clarity},nil,nil,11},
					{{clarity,clarity},nil,nil,11},
					{{duplicate,precision},nil,nil,16},
					{{clarity,precision},"Invalid",20,11},
					{{clarity,precision},"Mana",101,11},
					{{clarity,precision},"Life",0,11},
					{{clarity,precision},"Mana",nil,11},
				}
				for _,case in ipairs(invalid) do
					local row,reason = evaluate(case[1],case[2],case[3])
					check(row == nil and reason == case[4])
				end
				local after = guarded(function()
					local out,native = calcs.getAIReservationBaseline(build)
					if not out then return nil,native end
					return {output=out}
				end)
				check(after ~= nil)
				if after then
					for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
						check(equal(after.output[key],reference.output[key]))
					end
				end
			end)
			if not ok then stats.AIReservationCombinationErrorLine = tonumber(tostring(err):match(":(%d+):")) or 0
			else stats.AIReservationCombinationTest = checks == passed and 1 or 0 end
			stats.AIReservationCombinationChecks,stats.AIReservationCombinationPassed = checks,passed
			stats.AIReservationCombinationFailedCount = failed
		end
		-- Reservation-specific validation gate, shared with future ranking.
		if request.id == "jug-reservation-sustainability-20261203-01" then
			local stats = report.baseline
			stats.AIReservationSustainabilityTest = -1
			local checks,passed,failed = 0,0,0
			local function check(value)
				checks = checks + 1
				if value then passed = passed + 1 else
					failed = failed + 1
					if failed <= 16 then stats["AIReservationSustainabilityFailedCheck"..failed] = checks end
				end
			end
			local calcs = build.calcsTab.calcs
			local function equal(a,b)
				return type(a) == "number" and type(b) == "number"
					and math.abs(a-b) <= 1e-9 * math.max(1,math.abs(a),math.abs(b))
			end
			local ok,err = pcall(function()
				local reference,why,audit = bridgeEvaluateReservation(build,nil,function()
					return calcs.getAIReservationBaseline(build)
				end)
				check(audit.categories == 7 and audit.unchanged == 1)
				if not reference then stats.AIReservationSustainabilityReason = why or 0; error("reference unavailable") end
				check(reference.stats.AIReservationValidationStatus == 1)
				for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
					check(equal(reference.nativeOutput[key],output[key]))
				end
				local root = "Metadata/Items/Gems/SkillGem"
				local function change(oldId,newId,level,quality)
					local found
					for i,group in ipairs(build.skillsTab.socketGroupList) do
						for j,g in ipairs(group.gemList) do
							if g.gemId == root..oldId and g.enabled and group.enabled then
								assert(not found,"ambiguous fixture target")
								found = {groupIndex=i,gemIndex=j,expectedGemId=g.gemId,gemId=root..newId,
									level=level or g.level,quality=quality or g.quality}
							end
						end
					end
					assert(found,"fixture target absent")
					return found
				end
				local precision = change("Precision","Precision",1)
				local clarity = change("Clarity","Clarity",20)
				local determination = change("FleshAndStone","Determination")
				local purity = change("PurityOfElements","PurityOfElements",17)
				local function record(label,row)
					local prefix = "AIReservationSustainability"..label
					for _,key in ipairs({"AIReservationValidationStatus","AIReservationAccountingMet","AIReservationPoolFit",
						"AIReservationCoverageMet","AIReservationCompatibilityMet","AIReservationSustainabilityMet",
						"AIReservationPreservationMet","AIGemChanges","AIResourceCalculatedCount","AIGemResourceActivationMet",
						"AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin",
						"AIGemResourceLifeBurstMargin","CombinedDPS","TotalEHP","LifeUnreserved","ManaUnreserved"}) do
						local v = row.stats[key]
						if bridgeRecoveryNumber(v) ~= nil then stats[prefix..key] = v end
					end
				end
				record("Reference",reference)
				local cases = {
					{"Expensive",{precision,determination},nil,nil,0},
					{"Restored",{precision,determination},"Mana",100,1},
					{"Four",{precision,clarity,determination,purity},"All",100},
				}
				for _,case in ipairs(cases) do
					local label,changes,scope,delta,wanted = unpack(case,1,5)
					local row,reason,a = bridgeEvaluateReservation(build,reference,function()
						return calcs.getAIAuraCombinationOutput(build,changes,scope,delta)
					end)
					check(a.categories == 7 and a.unchanged == 1)
					check(row ~= nil)
					if not row then stats["AIReservationSustainability"..label.."Reason"] = reason or 0
					else
						record(label,row)
						local v = row.stats
						check(v.AIReservationAccountingMet == 1)
						check(v.AIReservationPoolFit == 1)
						check(v.AIReservationCoverageMet == 1)
						check(v.AIReservationPreservationMet == 1)
						check(v.AIGemChanges == #changes and #row.native.changedReservations == #changes)
						if wanted ~= nil then check(v.AIReservationValidationStatus == wanted)
						else
							-- Lower Purity may change resistance caps: verify the
							-- gate reflects native evidence, not a forced pass.
							check(v.AIReservationValidationStatus == bridgeReservationAll({
								v.AIReservationCompatibilityMet,v.AIReservationSustainabilityMet}))
							check(v.AIReservationSustainabilityMet == 1)
						end
					end
				end
				-- Pure gate regression cases use copied native baseline evidence,
				-- not fabricated claims about the actual character.
				local function clone(t)
					local c = {}; for k,v in pairs(t) do c[k] = v end; return c
				end
				local function gate(mutate,want)
					local v = clone(reference.stats)
					local accounting = {Life=clone(reference.accounting.Life),Mana=clone(reference.accounting.Mana)}
					local state = {coverage=1,audit={categories=7,unchanged=1},accounting=accounting}
					mutate(v,state)
					check(bridgeReservationGate(v,state.accounting,state.coverage,state.audit) == want)
				end
				gate(function() end,1)
				gate(function(v,x) x.accounting = nil end,-1)
				gate(function(v,x) x.accounting.Mana.accountingMet = 0 end,0)
				gate(function(v,x) x.accounting.Mana.contributionsMet = 0 end,0)
				gate(function(v,x) x.accounting.Mana.poolKnown = 0; x.accounting.Mana.accountingMet = -1 end,-1)
				gate(function(v,x) x.accounting.Mana.overreserved = 1; x.accounting.Mana.nativeRawReserved = 700; x.accounting.Mana.nativeUnreserved = -5 end,0)
				gate(function(v,x) x.accounting.Life.nativeRawReserved = x.accounting.Life.max; x.accounting.Life.nativeUnreserved = 0 end,0)
				gate(function(v,x) x.accounting.Mana.nativeUnreserved = nil end,-1)
				gate(function(v,x) x.coverage = -1 end,-1)
				gate(function(v,x) x.coverage = 0 end,0)
				gate(function(v,x) v.AIGemRequirementsMet = 0 end,0)
				gate(function(v,x) v.AIGemRequirementsMet = -1 end,-1)
				gate(function(v,x) v.ElementalResistanceCapsMet = 0 end,0)
				gate(function(v,x) v.AIGemResourceActivationMet = 0 end,0)
				gate(function(v,x) v.AIGemResourceReservationMet = 0 end,0)
				gate(function(v,x) v.AIManaFullPoolBurstMargin = -1 end,0)
				gate(function(v,x) v.AIManaAllRatesCombatMargin = -1 end,0)
				gate(function(v,x) v.AIRecoveryLifeAllRatesCombatMargin = -1 end,0)
				gate(function(v,x) v.AIGemResourceLifeBurstMargin = 0 end,0)
				gate(function(v,x) v.AIManaAllRatesCombatMargin = nil end,-1)
				gate(function(v,x) v.AIResourceCalculatedCount = 0 end,-1)
				gate(function(v,x) x.audit = nil end,-1)
				gate(function(v,x) x.audit = {categories=6,unchanged=0} end,0)
				gate(function(v,x) x.audit = {categories=6,unchanged=1} end,-1)
				gate(function(v,x) x.accounting = nil; v.AIGemRequirementsMet = 0 end,0)
				-- Coverage checks distinguish absent rows from duplicated identities.
				local original = reference.native
				local capture = original.reservation
				local view = {activeSkills=original.activeSkills,reservation={skills={}}}
				for i,row in ipairs(capture.skills) do view.reservation.skills[i] = row end
				check(bridgeReservationCoverage(view,reference.stats) == 1)
				table.remove(view.reservation.skills)
				check(bridgeReservationCoverage(view,reference.stats) == -1)
				view.reservation.skills[#view.reservation.skills+1] = view.reservation.skills[1]
				check(bridgeReservationCoverage(view,reference.stats) == 0)
				local after,reason,a = bridgeEvaluateReservation(build,reference,function() return calcs.getAIReservationBaseline(build) end)
				check(a.categories == 7 and a.unchanged == 1)
				check(after ~= nil)
				if after then
					check(after.stats.AIReservationValidationStatus == 1)
					for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
						check(equal(after.nativeOutput[key],reference.nativeOutput[key]))
					end
				end
				stats.AIReservationSustainabilityPreservationCategories = a.categories
				stats.AIReservationSustainabilityPreservationMet = a.unchanged
			end)
			if not ok then stats.AIReservationSustainabilityErrorLine = tonumber(tostring(err):match(":(%d+):")) or 0
			else stats.AIReservationSustainabilityTest = checks == passed and 1 or 0 end
			stats.AIReservationSustainabilityChecks,stats.AIReservationSustainabilityPassed = checks,passed
			stats.AIReservationSustainabilityFailedCount = failed
		end
		-- Weighted reservation ranking: native scenarios plus isolated policy tests.
		if request.id == "jug-reservation-ranking-20261203-01" then
			local stats = report.baseline
			stats.AIReservationRankingTest = -1
			local checks,passed,failed = 0,0,0
			local function check(value)
				checks = checks + 1
				if value then passed = passed + 1 else
					failed = failed + 1
					if failed <= 16 then stats["AIReservationRankingFailedCheck"..failed] = checks end
				end
			end
			local function equal(a,b)
				return type(a) == "number" and type(b) == "number"
					and math.abs(a-b) <= 1e-9 * math.max(1,math.abs(a),math.abs(b))
			end
			local calcs = build.calcsTab.calcs
			local ok,err = pcall(function()
				local reference,why,audit = bridgeEvaluateReservation(build,nil,function()
					return calcs.getAIReservationBaseline(build)
				end)
				check(audit.categories == 7 and audit.unchanged == 1)
				if not reference then stats.AIReservationRankingReason = why or 0; error("reference unavailable") end
				reference.id = "Reference"
				check(reference.stats.AIReservationValidationStatus == 1)
				for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
					check(equal(reference.nativeOutput[key],output[key]))
				end
				local function evaluate(id,fn)
					local row,reason,a = bridgeEvaluateReservation(build,reference,fn)
					check(a.categories == 7 and a.unchanged == 1)
					check(row ~= nil)
					if not row then stats["AIReservationRanking"..id.."Reason"] = reason or 0; error("candidate unavailable") end
					row.id = id
					return row
				end
				local root = "Metadata/Items/Gems/SkillGem"
				local function change(oldId,newId,level)
					local found
					for i,group in ipairs(build.skillsTab.socketGroupList) do
						for j,g in ipairs(group.gemList) do
							if g.gemId == root..oldId and g.enabled and group.enabled then
								assert(not found,"ambiguous fixture target")
								found = {groupIndex=i,gemIndex=j,expectedGemId=g.gemId,gemId=root..newId,
									level=level or g.level,quality=g.quality}
							end
						end
					end
					assert(found,"fixture target absent")
					return found
				end
				local clarity = change("Clarity","Clarity",20)
				local flesh = change("FleshAndStone","Determination")
				local function single(c)
					return calcs.getAIAuraChangeOutput(build,c.groupIndex,c.gemIndex,c.expectedGemId,c.gemId,c.level,c.quality)
				end
				local global = evaluate("Global",function() return calcs.getAIReservationEfficiencyOutput(build,"All",20) end)
				local mana = evaluate("Mana",function() return calcs.getAIReservationEfficiencyOutput(build,"Mana",20) end)
				local high = evaluate("Clarity",function() return single(clarity) end)
				local expensive = evaluate("Expensive",function() return single(flesh) end)
				local candidates = {expensive,high,mana,global}
				local ranked,reason,a = bridgeRankPreservedReservations(build,reference,candidates)
				check(a.categories == 7 and a.unchanged == 1)
				if not ranked then stats.AIReservationRankingRankReason = reason or 0; error("ranking unavailable") end
				check(#ranked == 5)
				check(ranked[1] == global and ranked[2] == reference and ranked[3] == mana and ranked[4] == high and ranked[5] == expensive)
				local function record(row)
					local prefix = "AIReservationRanking"..row.id
					for _,key in ipairs({"AIReservationRank","AIReservationValidationStatus","AIReservationScoreKnown",
						"AIReservationWeightedGain","AIReservationChanges","AIReservationGainPerChange",
						"AIReservationHypotheticalModifier","AIReservationScenarioEligible","AIReservationRecommendationEligible",
						"AIReservationDeltaCombinedDPS","AIReservationDeltaTotalEHP","AIReservationDeltaLife",
						"AIReservationDeltaLifeUnreserved","AIReservationDeltaManaUnreserved",
						"CombinedDPS","TotalEHP","LifeUnreserved","ManaUnreserved"}) do
						local v = row.stats[key]
						if bridgeRecoveryNumber(v) ~= nil then stats[prefix..key] = v end
					end
				end
				for i,row in ipairs(ranked) do
					check(row.stats.AIReservationRank == i)
					check(row.stats.AIReservationScoreKnown == 1)
					check(equal(row.score,bridgePassiveScore(reference.nativeOutput,row.nativeOutput)))
					record(row)
				end
				check(global.score > 0 and global.stats.AIReservationScenarioEligible == 1)
				check(global.stats.AIReservationRecommendationEligible == 0 and global.reservationChanges == 1)
				check(equal(mana.score,0) and mana.stats.AIReservationScenarioEligible == 0)
				check(equal(reference.score,0) and reference.reservationChanges == 0)
				check(high.score < 0 and high.stats.AIReservationRecommendationEligible == 0)
				check(expensive.score > 0 and expensive.stats.AIReservationValidationStatus == 0
					and expensive.stats.AIReservationScenarioEligible == 0)
				local reversed,_,ra = bridgeRankPreservedReservations(build,reference,{global,mana,high,expensive})
				check(ra.categories == 7 and ra.unchanged == 1)
				check(reversed ~= nil)
				if reversed then for i,row in ipairs(ranked) do check(reversed[i] == row) end end
				-- Policy regression on copies only. These are not actual gem upgrades.
				local function clone(t)
					local c = {}; for k,v in pairs(t) do c[k] = v end; return c
				end
				local function synthetic(id,changes,modifier)
					return {id=id,changes=changes,hypothetical=modifier,expected=reference.expected,
						stats=clone(global.stats),nativeOutput=clone(global.nativeOutput)}
				end
				local first = synthetic("A",1,0)
				local second = synthetic("B",1,0)
				local more = synthetic("More",2,0)
				local missing = synthetic("Missing",1,0)
				missing.nativeOutput.TotalEHP = nil
				local unknown = synthetic("Unknown",1,0)
				unknown.stats.AIReservationCoverageMet = -1
				local failedRow = synthetic("Failed",1,0)
				failedRow.stats.AIReservationSustainabilityMet = 0
				local policy = assert(bridgeRankPreservedReservations(build,reference,{more,second,missing,unknown,failedRow,first}))
				check(policy[1] == first and policy[2] == second and policy[3] == more)
				check(policy[4] == reference and policy[5] == missing and policy[6] == unknown and policy[7] == failedRow)
				check(first.stats.AIReservationRecommendationEligible == 1 and second.stats.AIReservationRecommendationEligible == 1)
				check(first.stats.AIReservationGainPerChange > more.stats.AIReservationGainPerChange)
				check(missing.stats.AIReservationScoreKnown == 0 and missing.stats.AIReservationWeightedGain == nil
					and missing.stats.AIReservationRecommendationEligible == 0)
				check(unknown.stats.AIReservationValidationStatus == -1 and unknown.stats.AIReservationRecommendationEligible == 0)
				check(failedRow.stats.AIReservationValidationStatus == 0 and failedRow.stats.AIReservationRecommendationEligible == 0)
				local badRef = clone(reference); badRef.stats = clone(reference.stats)
				badRef.stats.AIReservationCoverageMet = -1
				assert(bridgeRankPreservedReservations(build,badRef,{first}))
				check(first.stats.AIReservationRecommendationEligible == 0)
				local rejected,code,pa = bridgeRankPreservedReservations(build,reference,{first,first})
				check(rejected == nil and code == 11 and pa.unchanged == 1)
				local bad = synthetic("BadPreservation",1,0)
				bad.stats.AIReservationPreservationMet = 0
				rejected,code,pa = bridgeRankPreservedReservations(build,reference,{bad})
				check(rejected == nil and code == 22 and pa.unchanged == 1)
				bad = synthetic("BadSnapshot",1,0); bad.expected = {}
				rejected,code,pa = bridgeRankPreservedReservations(build,reference,{bad})
				check(rejected == nil and code == 22 and pa.unchanged == 1)
				local after,_,finalAudit = bridgeEvaluateReservation(build,reference,function()
					return calcs.getAIReservationBaseline(build)
				end)
				check(finalAudit.categories == 7 and finalAudit.unchanged == 1)
				check(after ~= nil)
				if after then
					for _,key in ipairs({"Life","Mana","LifeReserved","ManaReserved","LifeUnreserved","ManaUnreserved","TotalEHP","CombinedDPS"}) do
						check(equal(after.nativeOutput[key],reference.nativeOutput[key]))
					end
				end
				stats.AIReservationRankingPreservationCategories = finalAudit.categories
				stats.AIReservationRankingPreservationMet = finalAudit.unchanged
			end)
			if not ok then stats.AIReservationRankingErrorLine = tonumber(tostring(err):match(":(%d+):")) or 0
			else stats.AIReservationRankingTest = checks == passed and 1 or 0 end
			stats.AIReservationRankingChecks,stats.AIReservationRankingPassed = checks,passed
			stats.AIReservationRankingFailedCount = failed
		end
		-- Fixed offline baseline fixture; no actual gem or configuration changes.
		if request.id == "jug-gem-baseline-20261201-01" then
			local stats = report.baseline
			stats.AIGemBaselineTest = -1
			local fixtureOK, fixtureError = pcall(function()
				local groups = build.skillsTab.socketGroupList
				local before = bridgePassivePreservationSnapshot(build)
				local originals = {}
				local function capture(object)
					local fields = {}
					for key, value in pairs(object) do fields[key] = value end
					originals[object] = fields
				end
				capture(groups)
				local gemCount = 0
				for _, group in ipairs(groups) do
					capture(group)
					capture(group.gemList)
					for _, gem in ipairs(group.gemList) do capture(gem); gemCount = gemCount + 1 end
				end
				local nativeOutput, native, phase, errorLine = build.calcsTab.calcs.getAIGemBaseline(build)
				if not nativeOutput then
					stats.AIGemBaselinePhase = phase or 0
					stats.AIGemBaselineNativeErrorLine = errorLine or 0
					return
				end
				local same, categories = bridgePassivePreservationCompare(before, bridgePassivePreservationSnapshot(build))
				stats.AIGemBaselinePreservationCategories = categories
				local function equal(a, b)
					return a == b or (type(a) == "number" and type(b) == "number" and a ~= a and b ~= b)
				end
				local unchanged, objects, matchedObjects = build.skillsTab.socketGroupList == groups, 0, 0
				for object, fields in pairs(originals) do
					objects = objects + 1
					local identical = true
					for key, value in pairs(fields) do if not equal(value, object[key]) then identical = false; break end end
					if identical then for key in pairs(object) do if fields[key] == nil then identical = false; break end end end
					if identical then matchedObjects = matchedObjects + 1 else unchanged = false end
				end
				stats.AIGemBaselineObjects = objects
				stats.AIGemBaselineObjectsMatched = matchedObjects
				local detached = native.skillGroups ~= groups and #native.skillGroups == #groups
				for i, group in ipairs(groups) do
					local other = native.skillGroups[i]
					if not other or other == group or other.gemList == group.gemList or #other.gemList ~= #group.gemList then
						detached = false
					else
						for j, gem in ipairs(group.gemList) do
							local clone = other.gemList[j]
							if clone == gem or clone.gemData ~= gem.gemData or clone.grantedEffect ~= gem.grantedEffect
								or clone.gemId ~= gem.gemId or clone.level ~= gem.level or clone.quality ~= gem.quality
								or clone.enabled ~= gem.enabled then detached = false end
						end
					end
				end
				stats.AIGemBaselineGroups = #groups
				stats.AIGemBaselineGems = gemCount
				stats.AIGemBaselineDetached = detached and 1 or 0
				local keys = {"Life","Mana","ManaUnreserved","Str","Dex","Int","CombinedDPS",
					"TotalEHP","Armour","FireResist","ColdResist","LightningResist","ChaosResist"}
				local function compare(reference)
					local matched = 0
					for _, key in ipairs(keys) do
						local a, b = reference[key], nativeOutput[key]
						if type(a) == "number" and type(b) == "number" and
							math.abs(a - b) <= 1e-6 * math.max(1, math.abs(a), math.abs(b)) then matched = matched + 1 end
					end
					return matched
				end
				local mainEnv = build.calcsTab.mainEnv
				local calcMatches = compare(output)
				local mainMatches = compare(build.calcsTab.mainOutput or {})
				stats.AIGemBaselineStatFields = #keys
				stats.AIGemBaselineCalculatorMatches = calcMatches
				stats.AIGemBaselineMainMatches = mainMatches
				-- Compare all active skills by originating group/gem and native
				-- applied effects, not just by the displayed name or list index.
				local function signature(skill, list)
					local groupIndex, gemIndex = 0, 0
					for i, group in ipairs(list) do
						if group == skill.socketGroup then
							groupIndex = i
							for j, gem in ipairs(group.gemList) do
								if gem == skill.activeEffect.srcInstance then gemIndex = j; break end
							end
							break
						end
					end
					local effects = {}
					for _, effect in ipairs(skill.effectList or {}) do
						effects[#effects + 1] = table.concat({tostring(effect.grantedEffect.id),
							tostring(effect.level), tostring(effect.quality)}, ":")
					end
					table.sort(effects)
					return table.concat({groupIndex, gemIndex, tostring(skill.activeEffect.grantedEffect.id),
						tostring(skill.activeEffect.level), tostring(skill.activeEffect.quality),
						skill.skillFlags.disable and "disabled" or "enabled", table.concat(effects, ",")}, "|")
				end
				local mainSkills = mainEnv.player.activeSkillList
				local expected = {}
				for _, skill in ipairs(mainSkills) do
					local key = signature(skill, groups)
					expected[key] = (expected[key] or 0) + 1
				end
				local skillMatches = 0
				for _, skill in ipairs(native.activeSkills) do
					local key = signature(skill, native.skillGroups)
					if (expected[key] or 0) > 0 then
						expected[key] = expected[key] - 1
						skillMatches = skillMatches + 1
					end
				end
				local mainSkillSame = signature(mainEnv.player.mainSkill, groups) == signature(native.mainSkill, native.skillGroups)
				stats.AIGemBaselineMainSkills = #mainSkills
				stats.AIGemBaselineNativeSkills = #native.activeSkills
				stats.AIGemBaselineSkillMatches = skillMatches
				stats.AIGemBaselineMainSkillMatches = mainSkillSame and 1 or 0
				stats.AIGemBaselineTest = same and unchanged and detached and calcMatches == #keys and mainMatches == #keys
					and #mainSkills > 0 and #mainSkills == #native.activeSkills and skillMatches == #mainSkills
					and mainSkillSame and 1 or 0
			end)
			if not fixtureOK then
				stats.AIGemBaselineTest = -1
				stats.AIGemBaselineErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		-- Fixed single-gem runtime fixture. All alternatives are hypothetical.
		if request.id == "jug-gem-single-20261202-01" then
			local stats = report.baseline
			stats.AIGemSingleTest = -1
			local fixtureOK, fixtureError = pcall(function()
				local calcs = build.calcsTab.calcs
				local groups = build.skillsTab.socketGroupList
				local main = build.calcsTab.mainEnv.player.mainSkill
				local groupIndex, activeIndex, supportIndex
				for i, group in ipairs(groups) do
					if main.socketGroup == group then
						groupIndex = i
						for j, gem in ipairs(group.gemList) do
							if gem == main.activeEffect.srcInstance then activeIndex = j end
							if gem.gemData and gem.gemData.grantedEffectId == "SupportIncreasedCriticalStrikes" then supportIndex = j end
						end
						break
					end
				end
				assert(groupIndex and activeIndex and supportIndex, "fixture requires current Sunder and critical strikes")
				local active = groups[groupIndex].gemList[activeIndex]
				local support = groups[groupIndex].gemList[supportIndex]
				assert(active.gemData.grantedEffectId == "Sunder", "fixture requires Sunder")
				local before = bridgePassivePreservationSnapshot(build)
				local originals = {}
				local function capture(object)
					local fields = {}
					for key, value in pairs(object) do fields[key] = value end
					originals[object] = fields
				end
				capture(groups)
				for _, group in ipairs(groups) do
					capture(group); capture(group.gemList)
					for _, gem in ipairs(group.gemList) do capture(gem) end
				end
				local checks, passed, preservationChecks, preservationPassed = 0, 0, 0, 0
				local function check(value)
					checks = checks + 1
					if value then passed = passed + 1 end
					stats.AIGemSingleChecks, stats.AIGemSinglePassed = checks, passed
				end
				local function equal(a, b)
					return a == b or (type(a) == "number" and type(b) == "number" and a ~= a and b ~= b)
				end
				local function close(a, b)
					return type(a) == "number" and type(b) == "number"
						and math.abs(a - b) <= 1e-6 * math.max(1, math.abs(a), math.abs(b))
				end
				local function preserved()
					local same, categories = bridgePassivePreservationCompare(before, bridgePassivePreservationSnapshot(build))
					local identical = true
					for object, fields in pairs(originals) do
						for key, value in pairs(fields) do if not equal(value, object[key]) then identical = false end end
						for key in pairs(object) do if fields[key] == nil then identical = false end end
					end
					preservationChecks = preservationChecks + 1
					if same and identical then preservationPassed = preservationPassed + 1 end
					stats.AIGemSinglePreservationChecks = preservationChecks
					stats.AIGemSinglePreservationPassed = preservationPassed
					stats.AIGemSinglePreservationCategories = categories
					check(same and identical)
					assert(same and identical, "gem fixture preservation failure")
				end
				local keys = {"Life","Mana","ManaUnreserved","Str","Dex","Int","CombinedDPS",
					"TotalEHP","Armour","FireResist","ColdResist","LightningResist","ChaosResist"}
				local matches = 0
				local function evaluate(index, original, id, level, quality, prefix)
					local out, native, phase, errorLine = calcs.getAIGemChangeOutput(build,
						groupIndex, index, original.gemId, id, level, quality)
					preserved()
					if not out then
						stats[prefix .. "Error"] = native or 0
						stats[prefix .. "Phase"] = type(phase) == "number" and phase or 0
						stats[prefix .. "ErrorLine"] = errorLine or 0
						return nil
					end
					stats[prefix .. "DPS"] = out.CombinedDPS
					stats[prefix .. "ManaCost"] = out.ManaCost
					local gem = native.changedGem
					check(gem ~= original and gem == native.skillGroups[groupIndex].gemList[index])
					check(gem.gemId == id and gem.level == level and gem.quality == quality)
					check(gem.gemData == build.data.gems[id] and gem.reqLevel == gem.gemData.grantedEffect.levels[level].levelRequirement)
					check(#native.skillGroups == #groups and #native.skillGroups[groupIndex].gemList == #groups[groupIndex].gemList)
					return out, native
				end
				local function effect(skill, id)
					for _, entry in ipairs(skill.effectList or {}) do
						if entry.grantedEffect.id == id then return entry end
					end
				end
				local sameActive, nativeActive = evaluate(activeIndex, active, active.gemId, active.level, active.quality, "AIGemSingleSameActive")
				assert(sameActive, "same active calculation unavailable")
				check(nativeActive.mainSkill.activeEffect.grantedEffect.id == "Sunder")
				for _, key in ipairs(keys) do
					local same = close(output[key], sameActive[key])
					check(same); if same then matches = matches + 1 end
				end
				stats.AIGemSingleSameActiveMatches = matches
				local sameSupport, nativeSupport = evaluate(supportIndex, support, support.gemId, support.level, support.quality, "AIGemSingleSameSupport")
				assert(sameSupport, "same support calculation unavailable")
				check(nativeSupport.mainSkill.activeEffect.grantedEffect.id == "Sunder")
				check(effect(nativeSupport.mainSkill, support.gemData.grantedEffectId) ~= nil)
				local supportMatches = 0
				for _, key in ipairs(keys) do
					local same = close(output[key], sameSupport[key])
					check(same); if same then supportMatches = supportMatches + 1 end
				end
				stats.AIGemSingleSameSupportMatches = supportMatches
				local lowerLevel = active.level > 1 and 1 or 2
				local levelOut, levelNative = evaluate(activeIndex, active, active.gemId, lowerLevel, active.quality, "AIGemSingleLevel")
				assert(levelOut, "active level calculation unavailable")
				stats.AIGemSingleLevelBefore, stats.AIGemSingleLevelAfter = nativeActive.mainSkill.activeEffect.level, levelNative.mainSkill.activeEffect.level
				check(levelNative.mainSkill.activeEffect.grantedEffect.id == "Sunder")
				check(levelNative.mainSkill.activeEffect.level ~= nativeActive.mainSkill.activeEffect.level)
				check(not close(levelOut.CombinedDPS, sameActive.CombinedDPS))
				local newQuality = support.quality == 0 and 20 or 0
				local qualityOut, qualityNative = evaluate(supportIndex, support, support.gemId, support.level, newQuality, "AIGemSingleQuality")
				assert(qualityOut, "support quality calculation unavailable")
				local oldEffect = effect(nativeSupport.mainSkill, support.gemData.grantedEffectId)
				local newEffect = effect(qualityNative.mainSkill, support.gemData.grantedEffectId)
				assert(oldEffect and newEffect, "quality support missing")
				stats.AIGemSingleQualityBefore, stats.AIGemSingleQualityAfter = oldEffect.quality, newEffect.quality
				check(qualityNative.mainSkill.activeEffect.grantedEffect.id == "Sunder")
				check(newEffect.quality ~= oldEffect.quality)
				check(not close(qualityOut.CombinedDPS, sameSupport.CombinedDPS))
				local replacement = "Metadata/Items/Gems/SkillGemSupportPulverise"
				local replaceOut, replaceNative = evaluate(supportIndex, support, replacement, support.level, support.quality, "AIGemSingleReplacement")
				assert(replaceOut, "support replacement unavailable")
				check(replaceNative.mainSkill.activeEffect.grantedEffect.id == "Sunder")
				check(effect(replaceNative.mainSkill, "SupportPulverise") ~= nil)
				check(effect(replaceNative.mainSkill, support.gemData.grantedEffectId) == nil)
				check(not close(replaceOut.CombinedDPS, sameSupport.CombinedDPS))
				local alternate = "Metadata/Items/Gems/SkillGemGroundSlam"
				local altOut, altNative = evaluate(activeIndex, active, alternate, active.level, active.quality, "AIGemSingleAlternate")
				assert(altOut, "explicit active alternative unavailable")
				check(altNative.mainSkill.activeEffect.grantedEffect.id == "GroundSlam")
				check(not close(altOut.CombinedDPS, sameActive.CombinedDPS))
				local invalids = {
					{0, activeIndex, active.gemId, active.gemId, active.level, active.quality, 11},
					{groupIndex, 999, active.gemId, active.gemId, active.level, active.quality, 11},
					{groupIndex, activeIndex, "stale", active.gemId, active.level, active.quality, 12},
					{groupIndex, activeIndex, active.gemId, "invalid-gem", active.level, active.quality, 11},
					{groupIndex, activeIndex, active.gemId, support.gemId, active.level, active.quality, 13},
					{groupIndex, activeIndex, active.gemId, active.gemId, 999, active.quality, 14},
					{groupIndex, activeIndex, active.gemId, active.gemId, active.level, 24, 14},
					{groupIndex, activeIndex, active.gemId, active.gemId, 1.5, active.quality, 14},
				}
				local rejected = 0
				for _, row in ipairs(invalids) do
					local out, reason = calcs.getAIGemChangeOutput(build, unpack(row, 1, 6))
					local correct = out == nil and reason == row[7]
					if correct then rejected = rejected + 1 end
					check(correct); preserved()
				end
				stats.AIGemSingleInvalidCases, stats.AIGemSingleInvalidRejected = #invalids, rejected
				stats.AIGemSingleTest = checks == passed and matches == #keys and supportMatches == #keys
					and rejected == #invalids and preservationChecks == preservationPassed and 1 or 0
			end)
			if not fixtureOK then
				stats.AIGemSingleTest = -1
				stats.AIGemSingleErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		-- Native linked support combination fixture, not an equip operation.
		if request.id == "jug-gem-combination-20261202-01" then
			local stats = report.baseline
			stats.AIGemCombinationTest = -1
			local fixtureOK, fixtureError = pcall(function()
				local calcs = build.calcsTab.calcs
				local groups = build.skillsTab.socketGroupList
				local main = build.calcsTab.mainEnv.player.mainSkill
				local groupIndex, activeIndex, critIndex, damageIndex, fireIndex
				for i, group in ipairs(groups) do
					if group == main.socketGroup then
						groupIndex = i
						for j, gem in ipairs(group.gemList) do
							if gem == main.activeEffect.srcInstance then activeIndex = j end
							local id = gem.gemData and gem.gemData.grantedEffectId
							if id == "SupportIncreasedCriticalStrikes" then critIndex = j
							elseif id == "SupportIncreasedCriticalDamage" then damageIndex = j
							elseif id == "SupportFirePenetration" then fireIndex = j end
						end
						break
					end
				end
				assert(groupIndex and activeIndex and critIndex and damageIndex and fireIndex, "fixture requires Sunder supports")
				assert(main.activeEffect.grantedEffect.id == "Sunder", "fixture requires Sunder")
				local group = groups[groupIndex]
				local before = bridgePassivePreservationSnapshot(build)
				local originals = {}
				local function capture(object)
					local fields = {}
					for key, value in pairs(object) do fields[key] = value end
					originals[object] = fields
				end
				capture(groups)
				for _, g in ipairs(groups) do
					capture(g); capture(g.gemList)
					for _, gem in ipairs(g.gemList) do capture(gem) end
				end
				local checks, passed, preservationChecks, preservationPassed = 0, 0, 0, 0
				local function check(value)
					checks = checks + 1
					if value then passed = passed + 1 end
					stats.AIGemCombinationChecks, stats.AIGemCombinationPassed = checks, passed
				end
				local function equal(a, b)
					return a == b or (type(a) == "number" and type(b) == "number" and a ~= a and b ~= b)
				end
				local function close(a, b)
					return type(a) == "number" and type(b) == "number"
						and math.abs(a - b) <= 1e-6 * math.max(1, math.abs(a), math.abs(b))
				end
				local function preserved()
					local same, categories = bridgePassivePreservationCompare(before, bridgePassivePreservationSnapshot(build))
					local identical = true
					for object, fields in pairs(originals) do
						for key, value in pairs(fields) do if not equal(value, object[key]) then identical = false end end
						for key in pairs(object) do if fields[key] == nil then identical = false end end
					end
					preservationChecks = preservationChecks + 1
					if same and identical then preservationPassed = preservationPassed + 1 end
					stats.AIGemCombinationPreservationChecks = preservationChecks
					stats.AIGemCombinationPreservationPassed = preservationPassed
					stats.AIGemCombinationPreservationCategories = categories
					check(same and identical)
					assert(same and identical, "gem combination preservation failure")
				end
				local function change(index, id, level, quality)
					local gem = group.gemList[index]
					return {gemIndex = index, expectedGemId = gem.gemId, gemId = id or gem.gemId,
						level = level or gem.level, quality = quality or gem.quality}
				end
				local function qualityChange(index)
					local gem = group.gemList[index]
					return change(index, nil, nil, gem.quality == 0 and 20 or 0)
				end
				local a, b = qualityChange(critIndex), qualityChange(damageIndex)
				local c = change(fireIndex, "Metadata/Items/Gems/SkillGemSupportPulverise")
				local keys = {"Life","Mana","ManaUnreserved","Str","Dex","Int","CombinedDPS",
					"TotalEHP","Armour","FireResist","ColdResist","LightningResist","ChaosResist"}
				local function compare(x, y)
					local matched = 0
					for _, key in ipairs(keys) do
						local same = close(x[key], y[key])
						check(same); if same then matched = matched + 1 end
					end
					return matched
				end
				local function evaluate(changes, prefix)
					local out, native, phase, errorLine = calcs.getAIGemCombinationOutput(build, groupIndex, changes)
					preserved()
					if not out then
						stats[prefix .. "Error"] = native or 0
						stats[prefix .. "Phase"] = type(phase) == "number" and phase or 0
						stats[prefix .. "ErrorLine"] = errorLine or 0
						return nil
					end
					stats[prefix .. "DPS"], stats[prefix .. "ManaCost"] = out.CombinedDPS, out.ManaCost
					check(native.mainSkill.activeEffect.grantedEffect.id == "Sunder"
						and native.mainSkill.socketGroup == native.skillGroups[groupIndex])
					check(native.mainSkill.activeEffect.srcInstance == native.skillGroups[groupIndex].gemList[activeIndex])
					check(#native.skillGroups == #groups and #native.skillGroups[groupIndex].gemList == #group.gemList)
					check(#native.changedGems == #changes)
					local applied = 0
					for i, row in ipairs(changes) do
						local gem = native.changedGems[i]
						check(gem == native.skillGroups[groupIndex].gemList[row.gemIndex] and gem ~= group.gemList[row.gemIndex])
						check(gem.gemId == row.gemId and gem.level == row.level and gem.quality == row.quality)
						local found
						for _, entry in ipairs(native.mainSkill.effectList) do
							if entry.grantedEffect == gem.gemData.grantedEffect then found = entry; break end
						end
						if found then applied = applied + 1 end
						check(found ~= nil)
					end
					stats[prefix .. "Applied"] = applied
					local fit = bridgeGemSocketEvidence(build, native)
					stats[prefix .. "SocketFit"] = fit.requirementsMet
					stats[prefix .. "SocketSlots"] = fit.slotsChecked
					check(fit.requirementsMet == 1 and fit.slotsChecked > 0 and fit.slotsFailed == 0 and fit.slotsUnknown == 0)
					return out, native
				end
				local reference = evaluate({change(critIndex), change(damageIndex)}, "AIGemCombinationReference")
				assert(reference, "reference unavailable")
				stats.AIGemCombinationReferenceMatches = compare(output, reference)
				local function single(row)
					local out = calcs.getAIGemChangeOutput(build, groupIndex, row.gemIndex, row.expectedGemId, row.gemId, row.level, row.quality)
					preserved()
					assert(out, "single regression unavailable")
					return out
				end
				local onlyA, onlyB = single(a), single(b)
				local pair, pairNative = evaluate({a,b}, "AIGemCombinationPair")
				assert(pair, "pair unavailable")
				stats.AIGemCombinationSingleADPS, stats.AIGemCombinationSingleBDPS = onlyA.CombinedDPS, onlyB.CombinedDPS
				local additive = onlyA.CombinedDPS + onlyB.CombinedDPS - reference.CombinedDPS
				stats.AIGemCombinationAdditiveDPS = additive
				stats.AIGemCombinationInteractionDPS = pair.CombinedDPS - additive
				check(not close(pair.CombinedDPS, additive))
				check(not close(pair.CombinedDPS, reference.CombinedDPS))
				local reversed = evaluate({b,a}, "AIGemCombinationReverse")
				assert(reversed, "reverse unavailable")
				stats.AIGemCombinationReverseMatches = compare(pair, reversed)
				local triple, tripleNative = evaluate({a,b,c}, "AIGemCombinationTriple")
				assert(triple, "triple unavailable")
				local oldAbsent = true
				for _, entry in ipairs(tripleNative.mainSkill.effectList) do
					if entry.grantedEffect.id == "SupportFirePenetration" then oldAbsent = false end
				end
				check(oldAbsent)
				check(not close(triple.CombinedDPS, pair.CombinedDPS))
				-- A simultaneous exchange of two different support identities is
				-- valid in the final group, even though intermediate duplicates would not be.
				local crit, damage = group.gemList[critIndex], group.gemList[damageIndex]
				local swapped = evaluate({change(critIndex, damage.gemId, damage.level, damage.quality),
					change(damageIndex, crit.gemId, crit.level, crit.quality)}, "AIGemCombinationSwap")
				assert(swapped, "swap unavailable")
				stats.AIGemCombinationSwapMatches = compare(reference, swapped)
				local stale = change(damageIndex); stale.expectedGemId = "stale"
				local bad = change(damageIndex); bad.level = 999
				local badField = change(damageIndex); badField.extra = true
				local invalids = {
					{groupIndex, {a}, 11},
					{groupIndex, {a,b,c,change(activeIndex)}, 11},
					{groupIndex, {a,a}, 11},
					{groupIndex, {a,change(activeIndex)}, 13},
					{groupIndex, {a,stale}, 12},
					{groupIndex, {a,bad}, 14},
					{groupIndex, {a,badField}, 11},
					{groupIndex, {a,change(damageIndex,crit.gemId)}, 16},
					{0, {a,b}, 11},
				}
				local rejected = 0
				for _, row in ipairs(invalids) do
					local out, reason = calcs.getAIGemCombinationOutput(build, row[1], row[2])
					local correct = out == nil and reason == row[3]
					if correct then rejected = rejected + 1 end
					check(correct); preserved()
				end
				stats.AIGemCombinationInvalidCases, stats.AIGemCombinationInvalidRejected = #invalids, rejected
				stats.AIGemCombinationTest = checks == passed and rejected == #invalids
					and preservationChecks == preservationPassed and 1 or 0
			end)
			if not fixtureOK then
				stats.AIGemCombinationTest = -1
				stats.AIGemCombinationErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		-- Compatibility policy fixture: native results plus separately labelled
		-- synthetic negative input checks for the requirement classifiers.
		if request.id == "jug-gem-compatibility-20261202-01" then
			local stats = report.baseline
			stats.AIGemCompatibilityTest = -1
			local fixtureOK, fixtureError = pcall(function()
				local calcs = build.calcsTab.calcs
				local groups = build.skillsTab.socketGroupList
				local main = build.calcsTab.mainEnv.player.mainSkill
				local groupIndex, critIndex, damageIndex, triggerGroup, triggerIndex
				for i, group in ipairs(groups) do
					for j, gem in ipairs(group.gemList) do
						local id = gem.gemData and gem.gemData.grantedEffectId
						if group == main.socketGroup then
							groupIndex = i
							if id == "SupportIncreasedCriticalStrikes" then critIndex = j
							elseif id == "SupportIncreasedCriticalDamage" then damageIndex = j end
						end
						if id == "SupportCastWhenDamageTaken" and gem.enabled then triggerGroup, triggerIndex = i,j end
					end
				end
				assert(groupIndex and critIndex and damageIndex and triggerGroup and triggerIndex, "fixture requires current Sunder and trigger setup")
				local before = bridgePassivePreservationSnapshot(build)
				local originals = {}
				local function capture(object)
					local fields = {}
					for key,value in pairs(object) do fields[key] = value end
					originals[object] = fields
				end
				capture(groups)
				for _,group in ipairs(groups) do
					capture(group); capture(group.gemList)
					for _,gem in ipairs(group.gemList) do capture(gem) end
				end
				local checks, passed, preserves, preservedCount = 0,0,0,0
				local function check(value)
					checks = checks + 1
					if value then passed = passed + 1 end
					stats.AIGemCompatibilityChecks, stats.AIGemCompatibilityPassed = checks,passed
				end
				local function equal(a,b)
					return a == b or (type(a) == "number" and type(b) == "number" and a ~= a and b ~= b)
				end
				local function preserve()
					local same,categories = bridgePassivePreservationCompare(before,bridgePassivePreservationSnapshot(build))
					local identical = true
					for object, fields in pairs(originals) do
						for key,value in pairs(fields) do if not equal(value,object[key]) then identical = false end end
						for key in pairs(object) do if fields[key] == nil then identical = false end end
					end
					preserves = preserves + 1
					if same and identical then preservedCount = preservedCount + 1 end
					stats.AIGemCompatibilityPreservationChecks = preserves
					stats.AIGemCompatibilityPreservationPassed = preservedCount
					stats.AIGemCompatibilityPreservationCategories = categories
					check(same and identical)
					assert(same and identical,"preservation failed")
				end
				local base,reference,phase,errorLine = calcs.getAIGemBaseline(build)
				preserve()
				if not base then
					stats.AIGemCompatibilityBaselinePhase = phase or 0
					stats.AIGemCompatibilityBaselineErrorLine = errorLine or 0
					return
				end
				local function record(prefix,out,native)
					local evidence = bridgeGemCompatibility(build,out,native,reference)
					for _,key in ipairs({"requirementsMet","attributesMet","socketsMet","supportsMet","activeSkillsMet","triggersMet",
						"changedSupports","appliedChangedSupports","lostSupports","disabledSkills","changedTriggerGroups"}) do
						stats[prefix .. key:sub(1,1):upper() .. key:sub(2)] = evidence[key]
					end
					stats[prefix .. "UnusedCount"] = #evidence.unused
					stats[prefix .. "DPS"] = out.CombinedDPS
					preserve()
					return evidence
				end
				local baseline = record("AIGemCompatibilityBaseline",base,reference)
				check(baseline.requirementsMet == 1)
				check(baseline.socketsMet == 1 and baseline.attributesMet == 1)
				-- Diagnostic positions refer to the saved skill group/gem list.
				-- No free-form strings are added to the numeric mailbox schema.
				for i,unused in ipairs(baseline.unused) do
					if i <= 12 then
						stats["AIGemCompatibilityUnused" .. i .. "Group"] = unused.groupIndex
						stats["AIGemCompatibilityUnused" .. i .. "Gem"] = unused.gemIndex
						local known = {SupportCastWhenDamageTaken=1,SupportMoreDuration=2,SupportIncreasedDuration=2,
							SupportLifeTap=3,SupportFasterAttacks=4,SupportMarkOnHit=5,SupportCullingStrike=6,
							SupportFasterCasting=7,SupportIncreasedCriticalStrikes=8,SupportIncreasedCriticalDamage=9,
							SupportFirePenetration=10,SupportRuthless=11,SupportElementalDamageWithAttacks=12}
						local effect = groups[unused.groupIndex].gemList[unused.gemIndex].gemData.grantedEffectId
						stats["AIGemCompatibilityUnused" .. i .. "KnownId"] = known[effect] or 0
					end
				end
				check(#baseline.unused == (stats.AISocketSupportsUnused or -1))
				local function evaluate(i,j,id,level,quality,prefix)
					local gem = groups[i].gemList[j]
					local out,native,p,line = calcs.getAIGemChangeOutput(build,i,j,gem.gemId,id,level,quality)
					if not out then
						stats[prefix .. "Error"] = native or 0
						stats[prefix .. "Phase"] = p or 0
						stats[prefix .. "ErrorLine"] = line or 0
						preserve()
						return nil
					end
					return record(prefix,out,native)
				end
				local crit,damage = groups[groupIndex].gemList[critIndex],groups[groupIndex].gemList[damageIndex]
				local positive = evaluate(groupIndex,critIndex,crit.gemId,crit.level,crit.quality == 0 and 20 or 0,"AIGemCompatibilityQuality")
				assert(positive,"quality candidate unavailable")
				check(positive.requirementsMet == 1 and positive.appliedChangedSupports == 1)
				local incompatible = evaluate(groupIndex,critIndex,"Metadata/Items/Gems/SkillGemSupportSpellEcho",crit.level,crit.quality,"AIGemCompatibilitySpellEcho")
				assert(incompatible,"incompatible candidate unavailable")
				check(incompatible.requirementsMet == 0 and incompatible.supportsMet == 0 and incompatible.appliedChangedSupports == 0)
				local duplicate = evaluate(groupIndex,critIndex,damage.gemId,damage.level,damage.quality,"AIGemCompatibilityDuplicate")
				assert(duplicate,"duplicate candidate unavailable")
				check(duplicate.requirementsMet == 0 and duplicate.supportsMet == 0)
				local trigger = groups[triggerGroup].gemList[triggerIndex]
				local alteredTrigger = evaluate(triggerGroup,triggerIndex,trigger.gemId,trigger.level,trigger.quality == 0 and 20 or 0,"AIGemCompatibilityTrigger")
				assert(alteredTrigger,"trigger candidate unavailable")
				check(alteredTrigger.changedTriggerGroups == 1 and alteredTrigger.triggersMet ~= 1 and alteredTrigger.requirementsMet ~= 1)
				-- Classifier-only checks: these are not native character predictions.
				local fake = {}
				for key,value in pairs(base) do fake[key] = value end
				fake.Str,fake.ReqStr = 0,100
				local attrFail = bridgeGemCompatibility(build,fake,reference,reference)
				stats.AIGemCompatibilitySyntheticAttributeFail = attrFail.attributesMet
				check(attrFail.attributesMet == 0 and attrFail.requirementsMet == 0)
				fake.ReqStr,fake.ReqStrString = nil,nil
				local attrUnknown = bridgeGemCompatibility(build,fake,reference,reference)
				stats.AIGemCompatibilitySyntheticAttributeUnknown = attrUnknown.attributesMet
				check(attrUnknown.attributesMet == -1 and attrUnknown.requirementsMet ~= 1)
				local colourFail = bridgeSocketFit({{"B","B"}},{sockets={{color="R",group=1},{color="R",group=1}}})
				local linkFail = bridgeSocketFit({{"B","B"}},{sockets={{color="B",group=1},{color="B",group=2}}})
				local whitePass = bridgeSocketFit({{"B","R"}},{sockets={{color="W",group=1},{color="R",group=1}}})
				local unknownFit = bridgeSocketFit({{"B"}},nil)
				stats.AIGemCompatibilitySyntheticColourFail = colourFail.AISocketColoursMet
				stats.AIGemCompatibilitySyntheticLinkFail = linkFail.AISocketLinksMet
				stats.AIGemCompatibilitySyntheticWhitePass = whitePass.AISocketRequirementsMet
				stats.AIGemCompatibilitySyntheticUnknownFit = unknownFit.AISocketRequirementsMet
				check(colourFail.AISocketRequirementsMet == 0 and colourFail.AISocketColoursMet == 0)
				check(linkFail.AISocketRequirementsMet == 0 and linkFail.AISocketLinksMet == 0)
				check(whitePass.AISocketRequirementsMet == 1)
				check(unknownFit.AISocketRequirementsMet == -1)
				preserve()
				stats.AIGemCompatibilityTest = checks == passed and preserves == preservedCount and 1 or 0
			end)
			if not fixtureOK then
				stats.AIGemCompatibilityTest = -1
				stats.AIGemCompatibilityErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		if request.id == "jug-passive-baseline-20261201-01" then
			local stats, spec = report.baseline, build.spec
			stats.AIPassiveBaselineTest = -1
			local fixtureOK = pcall(function()
				local original = {}
				for id, node in pairs(spec.allocNodes) do original[id] = node end
				local used, asc, secondary, sockets = spec:CountAllocNodes()
				local native = build.calcsTab.calcs.getAIPassiveBaseline(build)
				assert(native, "native passive baseline unavailable")
				local checked, matches = 0, 0
				for _, key in ipairs({"Life","Mana","ManaUnreserved","Str","Dex","Int",
					"CombinedDPS","TotalEHP","Armour","FireResist","ColdResist","LightningResist","ChaosResist"}) do
					if type(output[key]) == "number" and type(native[key]) == "number" then
						checked = checked + 1
						if math.abs(output[key] - native[key]) <= 1e-6 * math.max(1, math.abs(output[key]), math.abs(native[key])) then
							matches = matches + 1
						end
					end
				end
				local unchanged = build.spec == spec
				for id, node in pairs(original) do
					if spec.allocNodes[id] ~= node or not node.alloc then unchanged = false end
				end
				for id, node in pairs(spec.allocNodes) do
					if original[id] ~= node then unchanged = false end
				end
				local afterUsed, afterAsc, afterSecondary, afterSockets = spec:CountAllocNodes()
				unchanged = unchanged and used == afterUsed and asc == afterAsc
					and secondary == afterSecondary and sockets == afterSockets
				stats.AIPassivePointsUsed = used
				stats.AIPassiveAscendancyUsed = asc
				stats.AIPassiveBaselineFields = checked
				stats.AIPassiveBaselineMatches = matches
				stats.AIPassiveAllocationsUnchanged = unchanged and 1 or 0
				stats.AIPassiveBaselineTest = checked == 13 and matches == checked and unchanged and 1 or 0
			end)
			if not fixtureOK then stats.AIPassiveBaselineTest = -1 end
		end
		if request.id == "jug-passive-single-20261201-01" then
			local stats, spec, calcs = report.baseline, build.spec, build.calcsTab.calcs
			stats.AIPassiveSingleTest = -1
			local fixtureOK = pcall(function()
				local original, ids = {}, {}
				for id, node in pairs(spec.allocNodes) do original[id] = node end
				for id in pairs(spec.nodes) do ids[#ids + 1] = id end
				table.sort(ids)
				local add, remove
				for _, id in ipairs(ids) do
					local node = spec.nodes[id]
					if not node.alloc and node.pathDist == 1 then
						local candidate = calcs.getAIPassiveNodeOutput(build, id, "add")
						if candidate then add = id; break end
					end
				end
				for _, id in ipairs(ids) do
					local node = spec.nodes[id]
					if node.alloc and node.depends and #node.depends == 1 then
						local candidate = calcs.getAIPassiveNodeOutput(build, id, "remove")
						if candidate then remove = id; break end
					end
				end
				local function compare(id, action, prefix)
					if not id then return false end
					stats[prefix .. "NodeId"] = id
					local actual = calcs.getAIPassiveNodeOutput(build, id, action)
					assert(actual)
					local calcFunc = build.calcsTab:GetMiscCalculator()
					local expected = calcFunc({ [action == "add" and "addNodes" or "removeNodes"] = { [spec.nodes[id]] = true } })
					local checked, matches = 0, 0
					for _, key in ipairs({"Life","Mana","ManaUnreserved","Str","Dex","Int","CombinedDPS","TotalEHP","Armour","FireResist","ColdResist","LightningResist","ChaosResist"}) do
						if type(actual[key]) == "number" and type(expected[key]) == "number" then
							checked = checked + 1
							if math.abs(actual[key] - expected[key]) <= 1e-6 * math.max(1, math.abs(actual[key]), math.abs(expected[key])) then matches = matches + 1 end
						end
					end
					stats[prefix .. "Fields"], stats[prefix .. "Matches"] = checked, matches
					stats[prefix .. "DPS"] = actual.CombinedDPS
					return checked == 13 and matches == checked
				end
				local addOK = compare(add, "add", "AIPassiveAdd")
				local removeOK = compare(remove, "remove", "AIPassiveRemove")
				local rejected = calcs.getAIPassiveNodeOutput(build, -1, "add") == nil
					and (not add or calcs.getAIPassiveNodeOutput(build, add, "remove") == nil)
					and (not remove or calcs.getAIPassiveNodeOutput(build, remove, "add") == nil)
				local unchanged = build.spec == spec
				for id, node in pairs(spec.nodes) do
					if (not not node.alloc) ~= (original[id] ~= nil) or spec.allocNodes[id] ~= original[id] then unchanged = false end
				end
				stats.AIPassiveSingleRejected = rejected and 1 or 0
				stats.AIPassiveSingleUnchanged = unchanged and 1 or 0
				stats.AIPassiveSingleTest = addOK and removeOK and rejected and unchanged and 1 or 0
			end)
			if not fixtureOK then stats.AIPassiveSingleTest = -1 end
		end
		if request.id == "jug-passive-path-20261201-01" then
			local stats, spec, calcs = report.baseline, build.spec, build.calcsTab.calcs
			stats.AIPassivePathTest = -1
			local fixtureOK, fixtureError = pcall(function()
				local original, ids, targets = {}, {}, {}
				for id, node in pairs(spec.allocNodes) do original[id] = node end
				for id in pairs(spec.nodes) do ids[#ids + 1] = id end
				table.sort(ids)
				local allocated, distant
				for _, id in ipairs(ids) do
					local node = spec.nodes[id]
					if node.alloc then allocated = allocated or id end
					if not node.alloc and node.pathDist and node.pathDist > 6 then distant = distant or id end
					if not node.alloc and node.pathDist and node.pathDist >= 1 and node.pathDist <= 3 and not targets[node.pathDist] then
						local override, count = calcs.getAIPassivePathOverride(build, id)
						if override and count == node.pathDist then targets[count] = id end
					end
				end
				local function compare(actual, expected, prefix)
					local checked, matches = 0, 0
					for _, key in ipairs({"Life","Mana","ManaUnreserved","Str","Dex","Int","CombinedDPS","TotalEHP","Armour","FireResist","ColdResist","LightningResist","ChaosResist"}) do
						if type(actual[key]) == "number" and type(expected[key]) == "number" then
							checked = checked + 1
							if math.abs(actual[key] - expected[key]) <= 1e-6 * math.max(1, math.abs(actual[key]), math.abs(expected[key])) then matches = matches + 1 end
						end
					end
					stats[prefix .. "Fields"], stats[prefix .. "Matches"] = checked, matches
					return checked == 13 and matches == checked
				end
				local allMatch = true
				for size = 1, 3 do
					local id, prefix = targets[size], "AIPassivePath" .. size
					if id then
						local actual, count = calcs.getAIPassivePathOutput(build, id)
						assert(actual, "path calculation unavailable")
						local nodes = {}
						for _, node in ipairs(spec.nodes[id].path) do
							if not node.alloc then nodes[node] = true end
						end
						local calcFunc = build.calcsTab:GetMiscCalculator()
						local expected = calcFunc({ addNodes = nodes })
						stats[prefix .. "NodeId"], stats[prefix .. "Points"] = id, count
						stats[prefix .. "DPS"] = actual.CombinedDPS
						stats[prefix .. "Life"] = actual.Life
						local matches = compare(actual, expected, prefix)
						allMatch = allMatch and matches and count == size
						if size == 1 then
							local single = calcs.getAIPassiveNodeOutput(build, id, "add")
							local regression = single and compare(actual, single, "AIPassivePathSingle")
							stats.AIPassivePathSingleRegression = regression and 1 or 0
							allMatch = allMatch and regression
						end
					else
						allMatch = false
					end
				end
				local rejected = calcs.getAIPassivePathOverride(build, -1) == nil
					and allocated and calcs.getAIPassivePathOverride(build, allocated) == nil
					and distant and calcs.getAIPassivePathOverride(build, distant) == nil
				stats.AIPassivePathRejected = rejected and 1 or 0
				local unchanged = build.spec == spec
				for id, node in pairs(spec.nodes) do
					if (not not node.alloc) ~= (original[id] ~= nil) or spec.allocNodes[id] ~= original[id] then unchanged = false end
				end
				for id, node in pairs(original) do
					if spec.allocNodes[id] ~= node then unchanged = false end
				end
				stats.AIPassivePathUnchanged = unchanged and 1 or 0
				local after = calcs.getAIPassiveBaseline(build)
				local baselineOK = after and compare(after, output, "AIPassivePathBaseline")
				stats.AIPassivePathTest = allMatch and rejected and unchanged and baselineOK and 1 or 0
			end)
			if not fixtureOK then
				stats.AIPassivePathTest = -1
				stats.AIPassivePathErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		if request.id == "jug-passive-budget-20261201-01" or request.id == "jug-passive-budget-20261201-02"
			or request.id == "jug-passive-budget-20261201-03" then
			local stats, spec, calcs = report.baseline, build.spec, build.calcsTab.calcs
			stats.AIPassiveBudgetTest = -1
			local fixtureOK, fixtureError = pcall(function()
				local ids, original = {}, {}
				for id in pairs(spec.nodes) do ids[#ids + 1] = id end
				for id, node in pairs(spec.allocNodes) do original[id] = node end
				table.sort(ids)
				local used, ceiling = spec:CountAllocNodes(), build:GetAIPassivePointCeiling()
				stats.AIPassiveBudgetUsed, stats.AIPassiveBudgetCeiling = used, ceiling
				assert(ceiling and ceiling >= used, "point ceiling unavailable")
				local remove, add, disconnected, dependent
				for _, id in ipairs(ids) do
					local node = spec.nodes[id]
					if node.alloc then
						local override, reason = calcs.getAIPassiveChangeOverride(build, {}, {id}, 0, 1)
						if override then remove = remove or id
						elseif reason == 14 and node.depends and #node.depends > 1 then dependent = dependent or id end
					end
				end
				if not remove then stats.AIPassiveBudgetTest = 0; return end
				for _, id in ipairs(ids) do
					local node = spec.nodes[id]
					if not node.alloc then
						if not add and node.pathDist == 1 then
							if calcs.getAIPassiveChangeOverride(build, {id}, {remove}, 0, 1) then add = id end
						elseif not disconnected and node.pathDist == 2 then
							local path = calcs.getAIPassivePathOverride(build, id)
							if path then
								local _, reason = calcs.getAIPassiveChangeOverride(build, {id}, {remove}, 0, 1)
								if reason == 14 then disconnected = id end
							end
						end
					end
				end
				if not add then stats.AIPassiveBudgetTest = 0; return end
				stats.AIPassiveBudgetAddId, stats.AIPassiveBudgetRemoveId = add, remove
				local passed, checked = 0, 0
				local function check(value)
					checked = checked + 1
					if value then passed = passed + 1 end
				end
				local function rejection(adds, removes, free, refunds, expected)
					local override, reason = calcs.getAIPassiveChangeOverride(build, adds, removes, free, refunds)
					check(not override and reason == expected)
				end
				rejection({add}, {}, 0, 0, 13)
				rejection({}, {remove}, 0, 0, 13)
				rejection({add, add}, {}, 0, 0, 11)
				rejection({add}, {add}, 0, 1, 11)
				rejection({-1}, {}, 0, 0, 11)
				rejection({}, {}, 0, 0, 11)
				rejection({add}, {remove}, -1, 1, 10)
				rejection({add}, {remove}, 0, 7, 10)
				rejection({[2] = add}, {remove}, 0, 1, 11)
				rejection({add, add, add, add, add, add, add}, {}, 0, 0, 11)
				if ceiling - used < 6 then
					rejection({add}, {}, ceiling - used + 1, 0, 13)
				end
				if disconnected then rejection({disconnected}, {remove}, 0, 1, 14)
				else check(false) end
				if dependent then rejection({}, {dependent}, 0, 1, 14)
				else check(false) end
				local refundOnly, refundDetails = calcs.getAIPassiveChangeOverride(build, {}, {remove}, 0, 1)
				check(refundOnly and refundDetails.pointsAfter == used - 1 and refundDetails.refundsRequired == 1)
				local function compare(a, b, prefix)
					local fields, matches = 0, 0
					for _, key in ipairs({"Life","Mana","ManaUnreserved","Str","Dex","Int","CombinedDPS","TotalEHP","Armour","FireResist","ColdResist","LightningResist","ChaosResist"}) do
						if type(a[key]) == "number" and type(b[key]) == "number" then
							fields = fields + 1
							if math.abs(a[key] - b[key]) <= 1e-6 * math.max(1, math.abs(a[key]), math.abs(b[key])) then matches = matches + 1 end
						end
					end
					stats[prefix .. "Fields"], stats[prefix .. "Matches"] = fields, matches
					return fields == 13 and matches == fields
				end
				local actual, details, diagnostic, errorLine = calcs.getAIPassiveChangeOutput(build, {add}, {remove}, 0, 1)
				stats.AIPassiveBudgetPreChecks, stats.AIPassiveBudgetPrePassed = checked, passed
				if not actual then
					stats.AIPassiveBudgetMixedReason = type(details) == "number" and details or 0
					if type(diagnostic) == "number" then
						stats.AIPassiveBudgetNativePhase = diagnostic
						stats.AIPassiveBudgetNativeErrorLine = errorLine or 0
					elseif type(diagnostic) == "table" then
						stats.AIPassiveBudgetCandidateExtraPresent = type(diagnostic.candidateExtra) == "number" and 1 or 0
						for _, key in ipairs({"candidateExtra", "candidateNativeExtra", "baselineExtra", "baselineNativeExtra"}) do
							local v = diagnostic[key]
							if type(v) == "number" and v == v and math.abs(v) < math.huge then stats["AIPassiveBudget_" .. key] = v end
						end
					end
					check(false)
				else
					check(details.pointsAfter == used and details.pointsAdded == 1 and details.refundsRequired == 1)
					stats.AIPassiveBudgetPointsAfter = details.pointsAfter
					stats.AIPassiveBudgetRefunds = details.refundsRequired
					stats.AIPassiveBudgetMixedDPS = actual.CombinedDPS
					stats.AIPassiveBudgetCandidateExtraPresent = type(actual.ExtraPoints) == "number" and 1 or 0
					stats.AIPassiveBudget_baselineNativeExtra = details.baselineNativeExtra
					stats.AIPassiveBudget_candidateNativeExtra = details.candidateNativeExtra
					check(type(details.baselineNativeExtra) == "number" and details.baselineNativeExtra == details.candidateNativeExtra
						and details.baselineNativeExtra == (build.calcsTab.mainOutput.ExtraPoints or 0))
					local calcFunc = build.calcsTab:GetMiscCalculator()
					local expected = calcFunc({ addNodes = { [spec.nodes[add]] = true }, removeNodes = { [spec.nodes[remove]] = true } })
					check(compare(actual, expected, "AIPassiveBudgetMixed"))
				end

				local unchanged = build.spec == spec and spec:CountAllocNodes() == used
				for id, node in pairs(spec.nodes) do
					if (not not node.alloc) ~= (original[id] ~= nil) or spec.allocNodes[id] ~= original[id] then unchanged = false end
				end
				for id, node in pairs(original) do if spec.allocNodes[id] ~= node then unchanged = false end end
				stats.AIPassiveBudgetUnchanged = unchanged and 1 or 0
				check(unchanged)
				local after = calcs.getAIPassiveBaseline(build)
				check(after and compare(after, output, "AIPassiveBudgetBaseline"))
				stats.AIPassiveBudgetChecks, stats.AIPassiveBudgetPassed = checked, passed
				stats.AIPassiveBudgetTest = checked == passed and 1 or 0
			end)
			if not fixtureOK then
				stats.AIPassiveBudgetTest = -1
				stats.AIPassiveBudgetErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		if request.id == "jug-passive-compatibility-20261201-01" then
			local stats, spec, calcs = report.baseline, build.spec, build.calcsTab.calcs
			stats.AIPassiveCompatibilityTest = -1
			local fixtureOK, fixtureError = pcall(function()
				local original = {}
				for id, node in pairs(spec.allocNodes) do original[id] = node end
				local used = spec:CountAllocNodes()
				local passed, checked = 0, 0
				local function check(value)
					checked = checked + 1
					if value then passed = passed + 1 end
				end
				local function copy(source)
					local dest = {}
					for k, v in pairs(source) do dest[k] = v end
					return dest
				end
				local good = {}
				for _, key in ipairs({"AttributeRequirementsMet","ElementalResistanceCapsMet","MainSkillManaAffordable",
					"AISocketRequirementsMet","AIPassiveItemsMet","AIPassiveSkillsMet","AIPassiveMainSkillMet","AIPassiveMainLifeAffordable"}) do
					good[key] = 1
				end
				check(bridgePassiveCompatibility(good) == 1)
				for key in pairs(good) do
					local bad = copy(good)
					bad[key] = 0
					check(bridgePassiveCompatibility(bad) == 0)
					bad[key] = nil
					check(bridgePassiveCompatibility(bad) == -1)
				end
				local resource = { AIResourceManaComplete = 1, AIResourceLifeComplete = 1,
					AIManaFullPoolBurstMargin = 10, AIManaAllRatesCombatMargin = 10, AIRecoveryLifeAllRatesCombatMargin = 10 }
				check(bridgePassiveResourceStatus(resource) == 1)
				for _, key in ipairs({"AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin"}) do
					local bad = copy(resource)
					bad[key] = -1
					check(bridgePassiveResourceStatus(bad) == 0)
					bad[key] = nil
					check(bridgePassiveResourceStatus(bad) == -1)
				end
				local incomplete = copy(resource)
				incomplete.AIResourceManaComplete = 0
				check(bridgePassiveResourceStatus(incomplete) == -1)
				incomplete = copy(resource)
				incomplete.AIResourceLifeComplete = 0
				check(bridgePassiveResourceStatus(incomplete) == -1)
				stats.AIPassiveCompatibilityPolicyChecks, stats.AIPassiveCompatibilityPolicyPassed = checked, passed
				-- Repeat the exact previously validated point-neutral scenario.
				local candidate, reason = bridgeEvaluatePassive(build, {223}, {2225}, 0, 1)
				if not candidate then
					stats.AIPassiveCompatibilityNativeReason = type(reason) == "number" and reason or 0
					stats.AIPassiveCompatibilityTest = 0
					return
				end
				local actual = candidate.stats
				for key, value in pairs(actual) do
					if type(value) == "number" and value == value and math.abs(value) < math.huge then
						stats["AIPassiveCandidate_" .. key] = value
					end
				end
				check(candidate.points.pointsAfter == used and candidate.points.refundsRequired == 1)
				check(actual.AIPassiveCompatibility == 1)
				check(actual.AIPassiveItemsChecked and actual.AIPassiveItemsChecked > 0 and actual.AIPassiveItemsChanged == 0)
				check(actual.AIPassiveSkillsChecked and actual.AIPassiveSkillsChecked > 0 and actual.AIPassiveSkillsMissing == 0)
				check(actual.AIResourceManaComplete == 1 and actual.AIResourceLifeComplete == 1
					and actual.AIResourceSkillCount > 0 and actual.AIResourceCalculatedCount == actual.AIResourceSkillCount)
				check(actual.AIPassiveResourceStatus == 1)
				local calcFunc = build.calcsTab:GetMiscCalculator()
				local override = { addNodes = { [spec.nodes[223]] = true }, removeNodes = { [spec.nodes[2225]] = true } }
				local expected = calcFunc(override)
				local expectedStats = bridgeSnapshot(expected)
				bridgeResourceProbe(build, override, expected, expectedStats)
				bridgeRecoverySnapshot(expected, expectedStats)
				local fields, matches = 0, 0
				for _, key in ipairs({"Life","Mana","ManaUnreserved","Str","Dex","Int","CombinedDPS","TotalEHP",
					"Armour","FireResist","ColdResist","LightningResist","ChaosResist","AttributeRequirementsMet",
					"ElementalResistanceCapsMet","MainSkillManaAffordable","AIResourceManaComplete","AIResourceLifeComplete",
					"AIResourceSkillCount","AIResourceCalculatedCount","AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin",
					"AILifeSumNativeRates","AIRecoveryLifeAllRatesCombatMargin"}) do
					if type(actual[key]) == "number" and type(expectedStats[key]) == "number" then
						fields = fields + 1
						if math.abs(actual[key] - expectedStats[key]) <= 1e-6 * math.max(1, math.abs(actual[key]), math.abs(expectedStats[key])) then matches = matches + 1 end
					end
				end
				stats.AIPassiveCompatibilityFields, stats.AIPassiveCompatibilityMatches = fields, matches
				check(fields == 24 and matches == fields)
				local unchanged = build.spec == spec and spec:CountAllocNodes() == used
				for id, node in pairs(spec.nodes) do
					if (not not node.alloc) ~= (original[id] ~= nil) or spec.allocNodes[id] ~= original[id] then unchanged = false end
				end
				for id, node in pairs(original) do if spec.allocNodes[id] ~= node then unchanged = false end end
				stats.AIPassiveCompatibilityUnchanged = unchanged and 1 or 0
				check(unchanged)
				stats.AIPassiveCompatibilityChecks, stats.AIPassiveCompatibilityPassed = checked, passed
				stats.AIPassiveCompatibilityTest = checked == passed and 1 or 0
			end)
			if not fixtureOK then
				stats.AIPassiveCompatibilityTest = -1
				stats.AIPassiveCompatibilityErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		if request.id == "jug-passive-ranking-20261201-01" then
			local stats, spec = report.baseline, build.spec
			stats.AIPassiveRankingTest = -1
			local fixtureOK, fixtureError = pcall(function()
				local original, used = {}, spec:CountAllocNodes()
				for id, node in pairs(spec.allocNodes) do original[id] = node end
				local checks, passed = 0, 0
				local function check(value)
					checks = checks + 1
					if value then passed = passed + 1 end
				end
				local base = { CombinedDPS = 100, TotalEHP = 100, Life = 100 }
				local function row(id, dps, changes, refunds, compatibility, resources)
					local s = {}
					for _, key in ipairs({"AttributeRequirementsMet","ElementalResistanceCapsMet","MainSkillManaAffordable",
						"AISocketRequirementsMet","AIPassiveItemsMet","AIPassiveSkillsMet","AIPassiveMainSkillMet","AIPassiveMainLifeAffordable"}) do s[key] = 1 end
					s.AttributeRequirementsMet = compatibility
					s.AIResourceManaComplete, s.AIResourceLifeComplete = 1, 1
					s.AIManaFullPoolBurstMargin, s.AIRecoveryLifeAllRatesCombatMargin = 1, 1
					s.AIManaAllRatesCombatMargin = resources == 1 and 1 or resources == 0 and -1 or nil
					return { id = id, stats = s, nativeOutput = { CombinedDPS = dps, TotalEHP = 100, Life = 100 },
						points = { pointsAdded = changes - refunds, refundsRequired = refunds } }
				end
				local ref = row("reference", 100, 0, 0, 1, 1)
				local candidates = {
					row("failedHard", 900, 2, 1, 0, 1), row("unknownHard", 800, 2, 1, -1, 1),
					row("failedResource", 700, 2, 1, 1, 0), row("unknownResource", 600, 2, 1, 1, -1),
					row("gainB", 120, 2, 1, 1, 1), row("gainA", 120, 2, 1, 1, 1),
					row("gainEfficient", 120, 1, 0, 1, 1), row("gainMoreRefund", 120, 2, 2, 1, 1),
					row("loss", 90, 2, 1, 1, 1), row("missing", nil, 2, 1, 1, 1),
					row("neutral", 100, 2, 1, 1, 1),
				}
				local ordered = bridgeRankPassives(base, ref, candidates)
				local expected = {"gainEfficient","gainA","gainB","gainMoreRefund","reference","neutral","loss","missing",
					"unknownResource","failedResource","unknownHard","failedHard"}
				for i, id in ipairs(expected) do
					local r = ordered[i]
					check(r and r.id == id and r.stats.AIPassiveRank == i)
					check(r and r.stats.AIPassiveRecommendationEligible == (i <= 4 and 1 or 0))
				end
				check(math.abs(ordered[1].score - 8) < 1e-6)
				check(math.abs(ordered[2].stats.AIPassiveGainPerChange - 4) < 1e-6)
				check(ref.score == 0)
				check(bridgePassiveScore({CombinedDPS = 0, TotalEHP = 100, Life = 100}, base) == nil)
				check(bridgePassiveScore(base, {CombinedDPS = math.huge, TotalEHP = 100, Life = 100}) == nil)
				stats.AIPassiveRankingPolicyChecks, stats.AIPassiveRankingPolicyPassed = checks, passed
				-- Real native candidates: the previously validated swap and refund-only.
				local previous = build.calcsTab.mainEnv.player
				local reference = { id = "reference", nativeOutput = output,
					stats = bridgePassiveSnapshot(build, output, {effectiveItems = previous.itemList,
						mainSkill = previous.mainSkill, activeSkills = previous.activeSkillList}, {}),
					points = {pointsAdded = 0, refundsRequired = 0} }
				local swap, reason = bridgeEvaluatePassive(build, {223}, {2225}, 0, 1)
				if not swap then stats.AIPassiveRankingNativeReason = type(reason) == "number" and reason or 0; stats.AIPassiveRankingTest = 0; return end
				local refund, refundReason = bridgeEvaluatePassive(build, {}, {2225}, 0, 1)
				if not refund then stats.AIPassiveRankingNativeReason = type(refundReason) == "number" and refundReason or 0; stats.AIPassiveRankingTest = 0; return end
				swap.id, refund.id = "swap", "refund"
				local nativeRows = bridgeRankPassives(output, reference, {swap, refund})
				stats.AIPassiveRankingNativeRows = #nativeRows
				for _, r in ipairs(nativeRows) do
					local prefix = "AIPassiveRanking_" .. r.id .. "_"
					stats[prefix .. "Score"] = r.score
					stats[prefix .. "Rank"] = r.stats.AIPassiveRank
					stats[prefix .. "Eligible"] = r.stats.AIPassiveRecommendationEligible
					stats[prefix .. "Compatibility"] = r.stats.AIPassiveCompatibility
					stats[prefix .. "Resources"] = r.stats.AIPassiveResourceStatus
					stats[prefix .. "DPS"] = r.nativeOutput.CombinedDPS
					stats[prefix .. "EHP"] = r.nativeOutput.TotalEHP
					stats[prefix .. "Life"] = r.nativeOutput.Life
				end
				check(#nativeRows == 3)
				check(reference.stats.AIPassiveCompatibility == 1 and reference.stats.AIPassiveResourceStatus == 1)
				check(reference.score == 0 and reference.stats.AIPassiveRecommendationEligible == 0)
				check(swap.stats.AIPassiveCompatibility == 1 and swap.stats.AIPassiveResourceStatus == 1)
				check(swap.score and swap.score < 0 and swap.stats.AIPassiveRecommendationEligible == 0)
				check(reference.stats.AIPassiveRank < swap.stats.AIPassiveRank)
				local expectedGain = ((swap.nativeOutput.CombinedDPS / output.CombinedDPS
					+ swap.nativeOutput.TotalEHP / output.TotalEHP
					+ 0.5 * swap.nativeOutput.Life / output.Life) / 2.5 - 1) * 100
				check(swap.score and math.abs(swap.score - expectedGain) < 1e-6)
				check(refund.score ~= nil and refund.points.refundsRequired == 1 and refund.points.pointsAdded == 0)
				local unchanged = build.spec == spec and spec:CountAllocNodes() == used
				for id, node in pairs(spec.nodes) do
					if (not not node.alloc) ~= (original[id] ~= nil) or spec.allocNodes[id] ~= original[id] then unchanged = false end
				end
				for id, node in pairs(original) do if spec.allocNodes[id] ~= node then unchanged = false end end
				stats.AIPassiveRankingUnchanged = unchanged and 1 or 0
				check(unchanged)
				stats.AIPassiveRankingChecks, stats.AIPassiveRankingPassed = checks, passed
				stats.AIPassiveRankingTest = checks == passed and 1 or 0
			end)
			if not fixtureOK then
				stats.AIPassiveRankingTest = -1
				stats.AIPassiveRankingErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		if request.id == "jug-passive-preservation-20261201-01" then
			local stats, spec, calcs = report.baseline, build.spec, build.calcsTab.calcs
			stats.AIPassivePreservationTest = -1
			local fixtureOK, fixtureError = pcall(function()
				local original = bridgePassivePreservationSnapshot(build)
				local checked, passed = 0, 0
				local function check(value)
					checked = checked + 1
					if value then passed = passed + 1 end
				end
				local categories = {"tree","paths","selections","equipment","skills","config","calculation"}
				-- Test detection using detached snapshot records, never live state.
				local a, b = {}, {}
				for _, key in ipairs(categories) do a[key] = { test = 1 }; b[key] = { test = 1 } end
				local same, count, first = bridgePassivePreservationCompare(a, b)
				check(same and count == 7 and first == 0)
				for i, key in ipairs(categories) do
					b[key].test = 2
					same, count, first = bridgePassivePreservationCompare(a, b)
					check(not same and count == 6 and first == i)
					b[key].test = nil
					same, count, first = bridgePassivePreservationCompare(a, b)
					check(not same and count == 6 and first == i)
					b[key].test = 1
					b[key].extra = true
					same, count, first = bridgePassivePreservationCompare(a, b)
					check(not same and count == 6 and first == i)
					b[key].extra = nil
				end
				stats.AIPassivePreservationPolicyChecks, stats.AIPassivePreservationPolicyPassed = checked, passed
				local steps, categoryMatches = 0, 0
				local function verify()
					steps = steps + 1
					local unchanged, matched, failed = bridgePassivePreservationCompare(original, bridgePassivePreservationSnapshot(build))
					categoryMatches = categoryMatches + matched
					stats.AIPassivePreservationSteps = steps
					stats.AIPassivePreservationCategoryMatches = categoryMatches
					stats.AIPassivePreservationFailedCategory = failed
					check(unchanged)
					return unchanged
				end
				local function compare(actual, expected)
					local fields, matches = 0, 0
					for _, key in ipairs({"Life","Mana","ManaUnreserved","Str","Dex","Int","CombinedDPS","TotalEHP","Armour","FireResist","ColdResist","LightningResist","ChaosResist"}) do
						if actual and expected and type(actual[key]) == "number" and type(expected[key]) == "number" then
							fields = fields + 1
							if math.abs(actual[key] - expected[key]) <= 1e-6 * math.max(1, math.abs(actual[key]), math.abs(expected[key])) then matches = matches + 1 end
						end
					end
					return fields == 13 and matches == fields, matches
				end
				local baseline = calcs.getAIPassiveBaseline(build)
				local baselineOK, baselineMatches = compare(baseline, output)
				check(baselineOK)
				if not verify() then stats.AIPassivePreservationTest = 0; return end
				local firstSwap, firstRefund
				for repeatIndex = 1, 2 do
					local swap, reason, category = bridgeEvaluatePassive(build, {223}, {2225}, 0, 1)
					if not swap then
						stats.AIPassivePreservationNativeReason = reason or 0
						stats.AIPassivePreservationFailedCategory = category or 0
						stats.AIPassivePreservationTest = 0
						return
					end
					check(swap.stats.AIPassivePreservationCategories == 7)
					if not verify() then stats.AIPassivePreservationTest = 0; return end
					local refund, refundReason, refundCategory = bridgeEvaluatePassive(build, {}, {2225}, 0, 1)
					if not refund then
						stats.AIPassivePreservationNativeReason = refundReason or 0
						stats.AIPassivePreservationFailedCategory = refundCategory or 0
						stats.AIPassivePreservationTest = 0
						return
					end
					check(refund.stats.AIPassivePreservationCategories == 7)
					if not verify() then stats.AIPassivePreservationTest = 0; return end
					if repeatIndex == 1 then firstSwap, firstRefund = swap, refund
					else
						local swapOK, swapMatches = compare(swap.nativeOutput, firstSwap.nativeOutput)
						local refundOK, refundMatches = compare(refund.nativeOutput, firstRefund.nativeOutput)
						check(swapOK); check(refundOK)
						stats.AIPassivePreservationRepeatMatches = swapMatches + refundMatches
					end
					local rejected, rejectedReason = bridgeEvaluatePassive(build, {223}, {}, 0, 0)
					check(not rejected and rejectedReason == 13)
					if not verify() then stats.AIPassivePreservationTest = 0; return end
				end
				local after = calcs.getAIPassiveBaseline(build)
				local afterOK, afterMatches = compare(after, baseline)
				check(afterOK)
				if not verify() then stats.AIPassivePreservationTest = 0; return end
				stats.AIPassivePreservationBaselineMatches = baselineMatches + afterMatches
				stats.AIPassivePreservationNodes = 0
				for _ in pairs(spec.nodes) do stats.AIPassivePreservationNodes = stats.AIPassivePreservationNodes + 1 end
				stats.AIPassivePreservationChecks, stats.AIPassivePreservationPassed = checked, passed
				stats.AIPassivePreservationTest = checked == passed and 1 or 0
			end)
			if not fixtureOK then
				stats.AIPassivePreservationTest = -1
				stats.AIPassivePreservationErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		if request.id == "jug-gem-schema-20261202-01" then
			local stats = report.baseline
			stats.AIGemSchemaTest = -1
			local fixtureOK,fixtureError = pcall(function()
				local original = bridgeGemPreservationSnapshot(build)
				local checks,passed = 0,0
				local function check(value)
					checks = checks+1
					if value then passed = passed+1 end
					stats.AIGemSchemaChecks,stats.AIGemSchemaPassed = checks,passed
				end
				local function valid()
					return dkjson.decode('{"version":1,"kind":"gem","id":"test","league":"Covens","expectedLevel":78,"candidates":[{"id":"quality","groupIndex":1,"changes":[{"gemIndex":2,"expectedGemId":"Metadata/Items/Gems/SkillGemSupportIncreasedCriticalStrikes","expectedLevel":18,"expectedQuality":0,"gemId":"Metadata/Items/Gems/SkillGemSupportIncreasedCriticalStrikes","level":18,"quality":20}]}]}')
				end
				check(bridgeGemRequestValid(valid()))
				local invalid = {
					function(r) r.version = true end,
					function(r) r.kind = "analysis" end,
					function(r) r.id = "../unsafe" end,
					function(r) r.league = "" end,
					function(r) r.expectedLevel = 0 end,
					function(r) r.expectedLevel = 78.5 end,
					function(r) r.extra = true end,
					function(r) r.candidates = {} end,
					function(r) r.candidates = dkjson.decode("{}") end,
					function(r) r.candidates[2] = r.candidates[1] end,
					function(r) r.candidates[1].id = "reference" end,
					function(r) r.candidates[1].groupIndex = 0 end,
					function(r) r.candidates[1].groupIndex = 1.5 end,
					function(r) r.candidates[1].changes = {} end,
					function(r) r.candidates[1].changes[2] = r.candidates[1].changes[1] end,
					function(r) r.candidates[1].changes[1].expectedGemId = "Sunder" end,
					function(r) r.candidates[1].changes[1].gemId = "../unsafe" end,
					function(r) r.candidates[1].changes[1].expectedLevel = nil end,
					function(r) r.candidates[1].changes[1].expectedQuality = -1 end,
					function(r) r.candidates[1].changes[1].level = 42 end,
					function(r) r.candidates[1].changes[1].quality = 24 end,
					function(r) r.candidates[1].changes[1].gemIndex = true end,
					function(r) r.candidates[1].changes[1].extra = true end,
					function(r) r.candidates[1].changes[1].quality = 0 end,
					function(r) for i=2,5 do local row=valid().candidates[1]; row.id="row"..i; r.candidates[i]=row end end,
					function(r) for i=2,4 do local row=valid().candidates[1].changes[1]; row.gemIndex=i+1; r.candidates[1].changes[i]=row end end,
				}
				for _,mutate in ipairs(invalid) do local r=valid(); mutate(r); check(not bridgeGemRequestValid(r)) end
				stats.AIGemSchemaShapeChecks,stats.AIGemSchemaShapePassed = checks,passed
				local r=valid(); r.expectedLevel=build.characterLevel+1
				local denied={}
				check(not pcall(bridgeProcessGemRequest,build,output,r,denied) and next(denied)==nil)
				-- Return exact saved gem coordinates to support the next explicit
				-- end-to-end test, numeric evidence only in analysis reports.
				local groups=build.skillsTab.socketGroupList
				local main=build.calcsTab.mainEnv.player.mainSkill
				local found=0
				for i,group in ipairs(groups) do
					for j,gem in ipairs(group.gemList) do
						local id=gem.gemData and gem.gemData.grantedEffectId
						local label
						if group==main.socketGroup and id=="SupportIncreasedCriticalStrikes" then label="Crit"
						elseif group==main.socketGroup and id=="SupportIncreasedCriticalDamage" then label="Damage"
						elseif id=="FleshAndStone" and gem.enabled then label="Aura" end
						if label then
							local prefix="AIGemSchema"..label
							stats[prefix.."GroupIndex"],stats[prefix.."GemIndex"]=i,j
							stats[prefix.."Level"],stats[prefix.."Quality"]=gem.level,gem.quality
							found=found+1
						end
					end
				end
				check(found==3)
				local same,count=bridgeGemPreservationCompare(original,bridgeGemPreservationSnapshot(build))
				stats.AIGemSchemaPreservationCategories=count
				check(same and count==7)
				stats.AIGemSchemaTest=checks==passed and 1 or 0
			end)
			if not fixtureOK then
				stats.AIGemSchemaTest=-1
				stats.AIGemSchemaErrorLine=tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		if request.id == "jug-passive-schema-20261201-01" then
			local stats = report.baseline
			stats.AIPassiveSchemaTest = -1
			local fixtureOK, fixtureError = pcall(function()
				local before = bridgePassivePreservationSnapshot(build)
				local checked, passed = 0, 0
				local function check(value)
					checked = checked + 1
					if value then passed = passed + 1 end
				end
				local function valid()
					return dkjson.decode('{"version":1,"kind":"passive","id":"test","league":"Covens","expectedLevel":78,"expectedPointsUsed":101,"confirmedFree":0,"refundBudget":1,"candidates":[{"id":"swap","add":[223],"remove":[2225]}]}')
				end
				check(bridgePassiveRequestValid(valid()))
				local invalid = {
					function(r) r.version = 2 end,
					function(r) r.kind = "analysis" end,
					function(r) r.id = "../test" end,
					function(r) r.league = "" end,
					function(r) r.expectedLevel = 101 end,
					function(r) r.expectedLevel = 78.5 end,
					function(r) r.expectedPointsUsed = -1 end,
					function(r) r.confirmedFree = 7 end,
					function(r) r.refundBudget = true end,
					function(r) r.extra = true end,
					function(r) r.candidates = {} end,
					function(r) r.candidates[2] = r.candidates[1] end,
					function(r) r.candidates[1].id = "reference" end,
					function(r) r.candidates[1].extra = true end,
					function(r) r.candidates[1].add = {223,223} end,
					function(r) r.candidates[1].remove = {223} end,
					function(r) r.candidates[1].add = {0} end,
					function(r) r.candidates[1].add = {223.5} end,
					function(r) r.candidates[1].add = {true} end,
					function(r) r.candidates[1].add = {[2] = 223} end,
					function(r) r.candidates[1].add = {1,2,3,4,5,6} end,
					function(r) r.candidates[1].add = {}; r.candidates[1].remove = {} end,
					function(r) r.candidates[1].add = dkjson.decode("{}") end,
					function(r) r.candidates[1].add = "223" end,
					function(r) for i = 2, 5 do r.candidates[i] = {id = "row" .. i, add = {i}, remove = {}} end end,
				}
				for _, mutate in ipairs(invalid) do
					local r = valid()
					mutate(r)
					check(not bridgePassiveRequestValid(r))
				end
				stats.AIPassiveSchemaShapeChecks, stats.AIPassiveSchemaShapePassed = checked, passed
				local r = valid()
				local used = build.spec:CountAllocNodes()
				local ceiling = build:GetAIPassivePointCeiling()
				r.expectedLevel, r.expectedPointsUsed = build.characterLevel, used
				check(bridgePassiveBaselineValid(r, build.characterLevel, used, ceiling))
				check(not bridgePassiveBaselineValid(r, build.characterLevel + 1, used, ceiling))
				check(not bridgePassiveBaselineValid(r, build.characterLevel, used + 1, ceiling))
				check(not bridgePassiveBaselineValid(r, build.characterLevel, used, nil))
				check(not bridgePassiveBaselineValid(r, build.characterLevel, used, used - 1))
				r.confirmedFree = 1
				check(not bridgePassiveBaselineValid(r, build.characterLevel, used, used))
				r.confirmedFree = 0
				-- Invalid live baseline must stop before any native candidate calculation.
				r.expectedLevel = build.characterLevel + 1
				local rejected = {}
				local ok = pcall(bridgeProcessPassiveRequest, build, output, r, rejected)
				check(not ok and next(rejected) == nil)
				local unchanged, count = bridgePassivePreservationCompare(before, bridgePassivePreservationSnapshot(build))
				check(unchanged and count == 7)
				stats.AIPassiveSchemaPreservation = count
				stats.AIPassiveSchemaChecks, stats.AIPassiveSchemaPassed = checked, passed
				stats.AIPassiveSchemaTest = checked == passed and 1 or 0
			end)
			if not fixtureOK then
				stats.AIPassiveSchemaTest = -1
				stats.AIPassiveSchemaErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		if request.id == "jug-socket-validation-20261130-01" then
			bridgeSocketFixture(report.baseline)
		end
		-- Exercise the same candidate probe offline without changing equipped gear.
		bridgeResourceProbe(build, {}, output, report.baseline)
		bridgeRecoverySnapshot(output, report.baseline)
		-- Fixed native gem resource fixture. No reservation or gem edits are saved.
		-- Native and policy-only ranking validation, never a saved gem edit.
		-- Full guarded pipeline fixture, including rejected and exceptional exits.
		if request.id == "jug-gem-preservation-20261202-01" then
			local stats = report.baseline
			stats.AIGemPreservationTest = -1
			local fixtureOK,fixtureError = pcall(function()
				local calcs = build.calcsTab.calcs
				local groups = build.skillsTab.socketGroupList
				local main = build.calcsTab.mainEnv.player.mainSkill
				local groupIndex,critIndex,damageIndex
				for i,group in ipairs(groups) do
					if group == main.socketGroup then
						groupIndex = i
						for j,gem in ipairs(group.gemList) do
							local id = gem.gemData and gem.gemData.grantedEffectId
							if id == "SupportIncreasedCriticalStrikes" then critIndex = j
							elseif id == "SupportIncreasedCriticalDamage" then damageIndex = j end
						end
					end
				end
				assert(groupIndex and critIndex and damageIndex,"fixture requires critical Sunder group")
				local checks,passed,audits,auditPassed = 0,0,0,0
				local function check(value)
					checks = checks+1
					if value then passed = passed+1 end
					stats.AIGemPreservationChecks,stats.AIGemPreservationPassed = checks,passed
				end
				local function auditOK(audit)
					audits = audits+1
					local good = audit and audit.unchanged == 1 and audit.categories == 7 and audit.category == 0
					if good then auditPassed = auditPassed+1 end
					stats.AIGemPreservationAuditChecks,stats.AIGemPreservationAuditPassed = audits,auditPassed
					check(good)
					if not good then
						stats.AIGemPreservationFailedCategory = audit and audit.category or 0
						error("guard preservation failed")
					end
				end
				local original = bridgeGemPreservationSnapshot(build)
				local reference,reason,audit = bridgeGemReference(build)
				stats.AIGemPreservationReferenceReason = reason or 0
				auditOK(audit)
				assert(reference,"reference unavailable")
				check(reference.stats.AIGemPreservationMet == 1 and reference.changes == 0)
				local objectCount = 0
				for category,objects in pairs(original.objects) do
					local count = 0
					for _ in pairs(objects) do count = count+1 end
					stats["AIGemPreservationObjects_" .. category] = count
					objectCount = objectCount+count
				end
				stats.AIGemPreservationObjectCount = objectCount
				local function copy(source)
					local out = {}; for key,value in pairs(source) do out[key] = value end; return out
				end
				local function quality(index)
					local gem = groups[groupIndex].gemList[index]
					return {gemIndex=index,expectedGemId=gem.gemId,gemId=gem.gemId,level=gem.level,
						quality=gem.quality == 0 and 20 or 0}
				end
				local function evaluate(id,changes)
					local row,code,a = bridgeEvaluateGem(build,reference,id,groupIndex,changes)
					stats["AIGemPreservation" .. id .. "Reason"] = code or 0
					auditOK(a)
					return row,code
				end
				local a,b = quality(critIndex),quality(damageIndex)
				local single = evaluate("Single",{a})
				assert(single,"single unavailable")
				check(single.stats.AIGemPreservationMet == 1 and single.changes == 1)
				local pair = evaluate("Pair",{a,b})
				assert(pair,"pair unavailable")
				check(pair.stats.AIGemPreservationMet == 1 and pair.changes == 2)
				local incompatible = copy(a); incompatible.gemId = "Metadata/Items/Gems/SkillGemSupportSpellEcho"
				local bad = evaluate("Incompatible",{incompatible})
				assert(bad,"incompatible native result unavailable")
				check(bad.stats.AIGemCompatibility == 0 and bad.stats.AIGemPreservationMet == 1)
				local stale = copy(a); stale.expectedGemId = "stale"
				local level = copy(a); level.level = 0
				local role = copy(a); role.gemId = "Metadata/Items/Gems/SkillGemSunder"
				local extra = copy(a); extra.unexpected = true
				local invalids = {{id="Stale",changes={stale},code=12},{id="Level",changes={level},code=14},
					{id="Role",changes={role},code=13},{id="Duplicate",changes={a,a},code=11},
					{id="Extra",changes={extra},code=11}}
				local rejected = 0
				for _,case in ipairs(invalids) do
					local row,code = evaluate(case.id,case.changes)
					local good = row == nil and code == case.code
					check(good); if good then rejected = rejected+1 end
				end
				stats.AIGemPreservationRejectedCount = rejected
				-- Controlled exception after a successful native call. Never
				-- monkeypatch the calculator or mutate a live build to test it.
				local reached = false
				local row,code,faultAudit = bridgeGuardGemEvaluation(build,reference.expected,function()
					local out = calcs.getAIGemChangeOutput(build,groupIndex,a.gemIndex,a.expectedGemId,a.gemId,a.level,a.quality)
					assert(out,"controlled exception setup failed")
					reached = true
					error("controlled post-calculation exception")
				end)
				auditOK(faultAudit)
				check(reached and row == nil and code == 21)
				stats.AIGemPreservationControlledException = reached and row == nil and code == 21 and 1 or 0
				-- Compare synthetic snapshot copies, not mutations of live objects.
				local categories = {"tree","paths","selections","equipment","skills","config","calculation"}
				local detectionCount = 0
				for i,key in ipairs(categories) do
					local changed = copy(original); changed[key] = copy(original[key]); changed[key].auditFixtureOnly = true
					local same,count,category = bridgeGemPreservationCompare(original,changed)
					local good = not same and count == 6 and category == i
					check(good); if good then detectionCount = detectionCount+1 end
				end
				stats.AIGemPreservationSyntheticCategories = detectionCount
				local objectDetection = 0
				for _,key in ipairs({"equipment","skills","config","calculation"}) do
					local changed = copy(original)
					changed.objects = copy(original.objects)
					changed.objects[key] = copy(original.objects[key])
					local object,fields = next(changed.objects[key])
					assert(object,"missing audit object")
					changed.objects[key][object] = copy(fields)
					changed.objects[key][object].auditFixtureOnly = true
					local same,count = bridgeGemPreservationCompare(original,changed)
					check(not same and count == 6)
					if not same and count == 6 then objectDetection = objectDetection+1 end
				end
				stats.AIGemPreservationSyntheticObjects = objectDetection
				local staleSnapshot = copy(original); staleSnapshot.config = copy(original.config)
				staleSnapshot.config.auditFixtureOnly = true
				local entered = false
				local denied,denial,denialAudit = bridgeGuardGemEvaluation(build,staleSnapshot,function() entered = true; return {} end)
				check(not entered and denied == nil and denial == 20 and denialAudit.category == 6)
				stats.AIGemPreservationStaleBlocked = not entered and denied == nil and denial == 20 and 1 or 0
				local unverified = copy(single); unverified.stats = copy(single.stats); unverified.stats.AIGemPreservationMet = nil
				local blocked,blockedCode,blockedAudit = bridgeRankPreservedGems(build,reference,{unverified})
				auditOK(blockedAudit)
				check(blocked == nil and blockedCode == 22)
				local ranked,rankCode,rankAudit = bridgeRankPreservedGems(build,reference,{bad,single,pair})
				auditOK(rankAudit)
				check(rankCode == nil and ranked and #ranked == 4 and ranked[1] == pair and ranked[2] == single and ranked[3] == reference)
				check(pair.stats.AIGemRecommendationEligible == 1 and single.stats.AIGemRecommendationEligible == 1
					and bad.stats.AIGemRecommendationEligible == 0)
				local same,count = bridgeGemPreservationCompare(original,bridgeGemPreservationSnapshot(build))
				stats.AIGemPreservationFinalCategories = count
				check(same and count == 7)
				stats.AIGemPreservationTest = checks == passed and audits == auditPassed and 1 or 0
			end)
			if not fixtureOK then
				stats.AIGemPreservationTest = -1
				stats.AIGemPreservationErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		if request.id == "jug-gem-ranking-20261202-01" then
			local stats = report.baseline
			stats.AIGemRankingTest = -1
			local fixtureOK,fixtureError = pcall(function()
				local calcs = build.calcsTab.calcs
				local groups = build.skillsTab.socketGroupList
				local main = build.calcsTab.mainEnv.player.mainSkill
				local groupIndex,mainIndex,critIndex,damageIndex,auraGroup,auraIndex,triggerGroup,triggerIndex
				for i,group in ipairs(groups) do
					for j,gem in ipairs(group.gemList) do
						local id = gem.gemData and gem.gemData.grantedEffectId
						if group == main.socketGroup then
							groupIndex = i
							if gem == main.activeEffect.srcInstance then mainIndex = j
							elseif id == "SupportIncreasedCriticalStrikes" then critIndex = j
							elseif id == "SupportIncreasedCriticalDamage" then damageIndex = j end
						end
						if id == "FleshAndStone" and gem.enabled then auraGroup,auraIndex = i,j end
						if id == "SupportCastWhenDamageTaken" and gem.enabled then triggerGroup,triggerIndex = i,j end
					end
				end
				assert(groupIndex and mainIndex and critIndex and damageIndex and auraGroup and auraIndex and triggerGroup and triggerIndex,
					"fixture requires current Sunder, aura and trigger groups")
				local original = bridgePassivePreservationSnapshot(build)
				local originals = {}
				local function copy(source)
					local result = {}
					for key,value in pairs(source) do result[key] = value end
					return result
				end
				originals[groups] = copy(groups)
				for _,group in ipairs(groups) do
					originals[group] = copy(group)
					originals[group.gemList] = copy(group.gemList)
					for _,gem in ipairs(group.gemList) do originals[gem] = copy(gem) end
				end
				local checks,passed,preserves,preservedCount = 0,0,0,0
				local function check(value)
					checks = checks + 1
					if value then passed = passed + 1 end
					stats.AIGemRankingChecks,stats.AIGemRankingPassed = checks,passed
				end
				local function equal(a,b)
					return a == b or (type(a) == "number" and type(b) == "number" and a ~= a and b ~= b)
				end
				local function preserve()
					local same,categories = bridgePassivePreservationCompare(original,bridgePassivePreservationSnapshot(build))
					local identical = true
					for object,fields in pairs(originals) do
						for key,value in pairs(fields) do if not equal(value,object[key]) then identical = false end end
						for key in pairs(object) do if fields[key] == nil then identical = false end end
					end
					preserves = preserves + 1
					if same and identical then preservedCount = preservedCount + 1 end
					stats.AIGemRankingPreservationChecks = preserves
					stats.AIGemRankingPreservationPassed = preservedCount
					stats.AIGemRankingPreservationCategories = categories
					check(same and identical)
					assert(same and identical,"preservation failed")
				end
				local base,native,phase,line = calcs.getAIGemBaseline(build)
				preserve()
				if not base then
					stats.AIGemRankingBaselinePhase = phase or 0
					stats.AIGemRankingBaselineErrorLine = line or 0
					return
				end
				local reference = bridgeGemRankSnapshot(build,base,native,{aiSkillGroups=native.skillGroups},native)
				reference.id = "reference"
				preserve()
				local fields,matches = 0,0
				for _,key in ipairs({"CombinedDPS","TotalEHP","Life","LifeUnreserved","ManaUnreserved","Str","Dex","Int",
					"FireResist","ColdResist","LightningResist","ChaosResist","ManaCost"}) do
					local a,b = output[key],base[key]
					fields = fields + 1
					local same = type(a) == "number" and type(b) == "number" and math.abs(a-b) <= 1e-6*math.max(1,math.abs(a),math.abs(b))
					check(same); if same then matches = matches+1 end
				end
				stats.AIGemRankingReferenceFields,stats.AIGemRankingReferenceMatches = fields,matches
				check(reference.changes == 0 and reference.stats.AIGemCompatibility == 1 and reference.stats.AIGemResourceStatus == 1)
				local function candidate(id,out,view,override)
					if not out then
						stats["AIGemRanking" .. id .. "Error"] = view or 0
						stats["AIGemRanking" .. id .. "Phase"] = override or 0
						preserve()
						error("native candidate unavailable: " .. id)
					end
					local row = bridgeGemRankSnapshot(build,out,view,override,native)
					row.id = id
					preserve()
					return row
				end
				local function single(id,i,j,gemId,level,quality)
					local old = groups[i].gemList[j]
					return candidate(id,calcs.getAIGemChangeOutput(build,i,j,old.gemId,gemId or old.gemId,level or old.level,quality or old.quality))
				end
				local function quality(index)
					local gem = groups[groupIndex].gemList[index]
					return {gemIndex=index,expectedGemId=gem.gemId,gemId=gem.gemId,level=gem.level,quality=gem.quality == 0 and 20 or 0}
				end
				local crit = groups[groupIndex].gemList[critIndex]
				local trigger = groups[triggerGroup].gemList[triggerIndex]
				local pair = candidate("Pair",calcs.getAIGemCombinationOutput(build,groupIndex,{quality(critIndex),quality(damageIndex)}))
				local one = single("Single",groupIndex,critIndex,nil,nil,crit.quality == 0 and 20 or 0)
				local lower = single("Lower",groupIndex,mainIndex,nil,1,nil)
				local spell = single("SpellEcho",groupIndex,critIndex,"Metadata/Items/Gems/SkillGemSupportSpellEcho")
				local reserve = single("Determination",auraGroup,auraIndex,"Metadata/Items/Gems/SkillGemDetermination")
				local uncertain = single("Trigger",triggerGroup,triggerIndex,nil,nil,trigger.quality == 0 and 20 or 0)
				local candidates = {reserve,spell,lower,one,uncertain,pair}
				local ranked = bridgeRankGems(reference,candidates)
				local eligible = 0
				for _,row in ipairs(ranked) do
					local prefix = "AIGemRanking" .. row.id .. "_"
					for _,key in ipairs({"AIGemRank","AIGemScoreKnown","AIGemWeightedGain","AIGemGainPerChange","AIGemChanges",
						"AIGemCompatibility","AIGemRequirementsMet","AIGemItemsMet","AIGemMainSkillMet","AIGemResourceStatus",
						"AIGemRecommendationEligible","AIGemDeltaCombinedDPS","AIGemDeltaTotalEHP","AIGemDeltaLife",
						"AIGemDeltaLifeUnreserved","AIGemDeltaManaUnreserved","CombinedDPS","TotalEHP","Life",
						"AIManaFullPoolBurstMargin","AIRecoveryLifeAllRatesCombatMargin"}) do
						stats[prefix .. key] = row.stats[key]
					end
					eligible = eligible + row.stats.AIGemRecommendationEligible
				end
				stats.AIGemRankingNativeCandidates = #candidates
				stats.AIGemRankingNativeEligible = eligible
				check(#ranked == 7 and ranked[1] == pair and ranked[2] == one and ranked[3] == reference)
				check(reference.score == 0 and reference.stats.AIGemRecommendationEligible == 0)
				check(pair.score > one.score and one.score > 0)
				check(pair.changes == 2 and one.changes == 1)
				check(pair.stats.AIGemRecommendationEligible == 1 and one.stats.AIGemRecommendationEligible == 1)
				check(lower.score < 0 and lower.stats.AIGemRecommendationEligible == 0)
				check(spell.stats.AIGemCompatibility == 0 and spell.stats.AIGemRecommendationEligible == 0)
				check(reserve.stats.AIGemResourceStatus == 0 and reserve.stats.AIGemRecommendationEligible == 0)
				check(uncertain.stats.AIGemCompatibility == -1 and uncertain.stats.AIGemRecommendationEligible == 0)
				check(eligible == 2)
				-- Verify the shared weights independently for ordinary uncapped
				-- native ratios, rather than just checking the ranking order.
				local expected = ((pair.nativeOutput.CombinedDPS/base.CombinedDPS
					+ pair.nativeOutput.TotalEHP/base.TotalEHP + 0.5*pair.nativeOutput.Life/base.Life)/2.5-1)*100
				stats.AIGemRankingPairExpectedScore = expected
				check(math.abs(pair.score-expected) <= 1e-6)
				local reranked = bridgeRankGems(reference,{pair,uncertain,one,lower,spell,reserve})
				local stable = true
				for i,row in ipairs(ranked) do if reranked[i] ~= row then stable = false end end
				check(stable)
				preserve()
				-- Policy-only synthetic rows: intentionally inflated scores cannot
				-- override missing or failed native evidence.
				local policyChecks,policyPassed = 0,0
				local function policy(value)
					policyChecks = policyChecks+1
					if value then policyPassed = policyPassed+1 end
					check(value)
				end
				local function fake(id,multiplier,changes)
					local row = {id=id,stats=copy(reference.stats),nativeOutput=copy(base),changes=changes}
					row.nativeOutput.CombinedDPS = base.CombinedDPS*multiplier
					return row
				end
				local safe = fake("safe",1.1,1)
				local tieA,tieB,tieLong = fake("a",1.1,1),fake("b",1.1,1),fake("long",1.1,2)
				local failed = fake("failed",2,1); failed.stats.AIGemRequirementsMet = 0
				local missing = fake("missing",2,1); missing.stats.AIGemRequirementsMet = nil
				local unaffordable = fake("unaffordable",2,1); unaffordable.stats.AIGemResourceActivationMet = 0
				local unknown = fake("unknown",2,1); unknown.stats.AIGemResourceActivationMet = nil
				local noScore = fake("noScore",2,1); noScore.nativeOutput.TotalEHP = nil
				local noOp = fake("noOp",1,0)
				local synthetic = bridgeRankGems(reference,{failed,tieLong,missing,unknown,noScore,tieB,noOp,unaffordable,safe,tieA})
				policy(synthetic[1] == tieA and synthetic[2] == tieB and synthetic[3] == safe and synthetic[4] == tieLong)
				policy(tieA.stats.AIGemGainPerChange == tieA.score and tieLong.stats.AIGemGainPerChange == tieLong.score/2)
				policy(reference.stats.AIGemRank < noOp.stats.AIGemRank and noOp.stats.AIGemRecommendationEligible == 0)
				policy(failed.score > safe.score and failed.stats.AIGemRecommendationEligible == 0)
				policy(missing.stats.AIGemCompatibility == -1 and missing.stats.AIGemRecommendationEligible == 0)
				policy(unaffordable.stats.AIGemResourceStatus == 0 and unaffordable.stats.AIGemRecommendationEligible == 0)
				policy(unknown.stats.AIGemResourceStatus == -1 and unknown.stats.AIGemRecommendationEligible == 0)
				policy(noScore.score == nil and noScore.stats.AIGemRecommendationEligible == 0)
				local badRef = fake("reference",1,0); badRef.stats.AIGemResourceActivationMet = nil
				bridgeRankGems(badRef,{safe})
				policy(safe.stats.AIGemRecommendationEligible == 0)
				local unknownRef = fake("reference",1,0); unknownRef.nativeOutput.TotalEHP = nil
				bridgeRankGems(unknownRef,{safe})
				policy(safe.stats.AIGemRecommendationEligible == 0 and safe.score == nil)
				stats.AIGemRankingPolicyChecks,stats.AIGemRankingPolicyPassed = policyChecks,policyPassed
				preserve()
				stats.AIGemRankingTest = checks == passed and preserves == preservedCount and 1 or 0
			end)
			if not fixtureOK then
				stats.AIGemRankingTest = -1
				stats.AIGemRankingErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		if request.id == "jug-gem-resource-20261202-02" then
			local stats = report.baseline
			stats.AIGemResourceTest = -1
			local fixtureOK, fixtureError = pcall(function()
				local calcs = build.calcsTab.calcs
				local groups = build.skillsTab.socketGroupList
				local main = build.calcsTab.mainEnv.player.mainSkill
				local groupIndex, critIndex, damageIndex, clarityGroup, clarityIndex, auraGroup, auraIndex
				for i,group in ipairs(groups) do
					for j,gem in ipairs(group.gemList) do
						local id = gem.gemData and gem.gemData.grantedEffectId
						if group == main.socketGroup then
							groupIndex = i
							if id == "SupportIncreasedCriticalStrikes" then critIndex = j
							elseif id == "SupportIncreasedCriticalDamage" then damageIndex = j end
						end
						if id == "Clarity" and gem.enabled then clarityGroup, clarityIndex = i,j end
						if id == "FleshAndStone" and gem.enabled then auraGroup, auraIndex = i,j end
					end
				end
				assert(groupIndex and critIndex and damageIndex and clarityGroup and clarityIndex and auraGroup and auraIndex,
					"fixture requires current Sunder, Clarity and Flesh and Stone")
				local before = bridgePassivePreservationSnapshot(build)
				local originals = {}
				local function capture(object)
					local fields = {}
					for key,value in pairs(object) do fields[key] = value end
					originals[object] = fields
				end
				capture(groups)
				for _,group in ipairs(groups) do
					capture(group); capture(group.gemList)
					for _,gem in ipairs(group.gemList) do capture(gem) end
				end
				local checks,passed,preserves,preservedCount = 0,0,0,0
				local function check(value)
					checks = checks + 1
					if value then passed = passed + 1 end
					stats.AIGemResourceChecks,stats.AIGemResourcePassed = checks,passed
				end
				local function equal(a,b)
					return a == b or (type(a) == "number" and type(b) == "number" and a ~= a and b ~= b)
				end
				local function preserve()
					local same,categories = bridgePassivePreservationCompare(before,bridgePassivePreservationSnapshot(build))
					local identical = true
					for object,fields in pairs(originals) do
						for key,value in pairs(fields) do if not equal(value,object[key]) then identical = false end end
						for key in pairs(object) do if fields[key] == nil then identical = false end end
					end
					preserves = preserves + 1
					if same and identical then preservedCount = preservedCount + 1 end
					stats.AIGemResourcePreservationChecks = preserves
					stats.AIGemResourcePreservationPassed = preservedCount
					stats.AIGemResourcePreservationCategories = categories
					check(same and identical)
					assert(same and identical,"preservation failed")
				end
				local base,native,phase,line = calcs.getAIGemBaseline(build)
				preserve()
				if not base then
					stats.AIGemResourceBaselinePhase = phase or 0
					stats.AIGemResourceBaselineErrorLine = line or 0
					return
				end
				local keys = {"Mana","ManaUnreserved","Life","LifeUnreserved","ManaCost","ManaPerSecondCost",
					"AIResourceSkillCount","AIResourceCalculatedCount","AIResourceManaComplete","AIResourceLifeComplete",
					"AIManaOneUseEach","AIManaSumNativeRates","AIManaFullPoolBurstMargin","AIManaAllRatesRegenOnlyMargin",
					"AIManaAllRatesCombatMargin","AILifeOneUseEach","AILifeSumNativeRates","AIRecoveryLifeAllRatesPassiveMargin",
					"AIRecoveryLifeAllRatesCombatMargin"}
				local function record(prefix,out,view,override)
					local result = bridgeGemResourceSnapshot(build,out,view,override)
					result.AIGemResourceDPS = out.CombinedDPS
					for key,value in pairs(result) do
						if key:match("^AIGemResource") or key:match("^AIResource") or key:match("^AIMana")
							or key:match("^AILife") or key:match("^AIRecoveryLife") or key == "ManaUnreserved"
							or key == "LifeUnreserved" or key == "ManaCost" or key == "ManaPerSecondCost" then
							stats[prefix .. "_" .. key] = value
						end
					end
					preserve()
					return result
				end
				local reference = record("AIGemResourceBaseline",base,native,{aiSkillGroups=native.skillGroups})
				local matches = 0
				for _,key in ipairs(keys) do
					local a,b = stats[key],reference[key]
					local same = type(a) == "number" and type(b) == "number" and math.abs(a-b) <= 1e-6 * math.max(1,math.abs(a),math.abs(b))
					check(same); if same then matches = matches + 1 end
				end
				stats.AIGemResourceBaselineMatches = matches
				stats.AIGemResourceBaselineFields = #keys
				check(reference.AIGemResourceStatus == 1)
				check(reference.AIGemResourceActivationMet == 1 and reference.AIGemResourceReservationMet == 1)
				local function quality(index)
					local gem = groups[groupIndex].gemList[index]
					return {gemIndex=index,expectedGemId=gem.gemId,gemId=gem.gemId,level=gem.level,quality=gem.quality == 0 and 20 or 0}
				end
				local pair,pairNative,pairOverride = calcs.getAIGemCombinationOutput(build,groupIndex,{quality(critIndex),quality(damageIndex)})
				assert(pair,"pair unavailable")
				local good = record("AIGemResourcePair",pair,pairNative,pairOverride)
				check(good.AIGemResourceStatus == 1 and good.AIGemResourceActivationMet == 1)
				check(good.ManaCost == reference.ManaCost and good.ManaUnreserved == reference.ManaUnreserved)
				check(pair.CombinedDPS > base.CombinedDPS)
				local clarity = groups[clarityGroup].gemList[clarityIndex]
				assert(clarity.level < 20,"fixture requires low-level Clarity")
				local high,highNative,highOverride = calcs.getAIGemChangeOutput(build,clarityGroup,clarityIndex,clarity.gemId,clarity.gemId,20,clarity.quality)
				assert(high,"high reservation candidate unavailable")
				-- Clarity is supported by life reservation in this saved build.
				-- Verify both pools and improved recovery without assuming a
				-- resource pass means a defensive upgrade.
				local highClarity = record("AIGemResourceClarity20",high,highNative,highOverride)
				check(highClarity.LifeUnreserved < reference.LifeUnreserved)
				check(highClarity.AIGemResourceLifeReserved > reference.AIGemResourceLifeReserved)
				check(highClarity.ManaUnreserved == reference.ManaUnreserved
					and highClarity.AIGemResourceManaReserved == reference.AIGemResourceManaReserved)
				check(highClarity.AIGemResourceStatus == 1)
				check(highClarity.AIManaFullPoolBurstMargin == reference.AIManaFullPoolBurstMargin)
				check(highClarity.AIManaAllRatesCombatMargin > reference.AIManaAllRatesCombatMargin)
				check(highClarity.AIGemResourceLifeBurstMargin < reference.AIGemResourceLifeBurstMargin)
				-- Separate negative native fixture: replace the existing 25%
				-- reservation aura with a 50% aura in its original socket group.
				-- No equipment, configuration or saved gem changes are made.
				local aura = groups[auraGroup].gemList[auraIndex]
				local expensive,expensiveNative,expensiveOverride = calcs.getAIGemChangeOutput(build,auraGroup,auraIndex,
					aura.gemId,"Metadata/Items/Gems/SkillGemDetermination",aura.level,aura.quality)
				if not expensive then
					stats.AIGemResourceDeterminationError = expensiveNative or 0
					stats.AIGemResourceDeterminationPhase = expensiveOverride or 0
					preserve()
					return
				end
				local bad = record("AIGemResourceDetermination",expensive,expensiveNative,expensiveOverride)
				local auraFound = false
				for _,skill in ipairs(expensiveNative.activeSkills) do
					if skill.activeEffect.srcInstance == expensiveNative.changedGem
						and skill.activeEffect.grantedEffect.id == "Determination" and not skill.skillFlags.disable then auraFound = true end
				end
				check(auraFound)
				check(bad.AIResourceCalculatedCount == reference.AIResourceSkillCount
					and bad.AIResourceSkillCount == reference.AIResourceSkillCount)
				check(bad.AIResourceManaComplete == 1 and bad.AIResourceLifeComplete == 1)
				check(bad.ManaUnreserved < reference.ManaUnreserved
					and bad.AIGemResourceManaReserved > reference.AIGemResourceManaReserved)
				check(bad.LifeUnreserved == reference.LifeUnreserved)
				check(bad.AIManaFullPoolBurstMargin ~= nil and bad.AIManaFullPoolBurstMargin < 0)
				check(bad.AIGemResourceStatus == 0)
				local missing = bridgeGemResourceSnapshot(build,base,native,{})
				check(missing.AIGemResourceStatus == -1)
				-- Policy-only negative and incomplete inputs, not native predictions.
				local function copy(source)
					local result = {}; for key,value in pairs(source) do result[key] = value end; return result
				end
				local policyChecks,policyPassed = 0,0
				local function policy(value)
					policyChecks = policyChecks + 1
					if value then policyPassed = policyPassed + 1 end
					check(value)
				end
				local safe = {AIGemResourceActivationMet=1,AIGemResourceReservationMet=1,AIGemResourceLifeBurstMargin=1,
					AIResourceSkillCount=1,AIResourceCalculatedCount=1,AIResourceManaComplete=1,AIResourceLifeComplete=1,
					AIManaFullPoolBurstMargin=1,AIManaAllRatesCombatMargin=1,AIRecoveryLifeAllRatesCombatMargin=1}
				policy(bridgeGemResourceStatus(safe) == 1)
				for _,key in ipairs({"AIGemResourceActivationMet","AIGemResourceReservationMet","AIGemResourceLifeBurstMargin",
					"AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin"}) do
					local fail = copy(safe)
					fail[key] = key:match("Met$") and 0 or -1
					policy(bridgeGemResourceStatus(fail) == 0)
					fail[key] = nil
					policy(bridgeGemResourceStatus(fail) == -1)
				end
				local partial = copy(safe); partial.AIResourceCalculatedCount = 0
				policy(bridgeGemResourceStatus(partial) == -1)
				stats.AIGemResourcePolicyChecks,stats.AIGemResourcePolicyPassed = policyChecks,policyPassed
				preserve()
				stats.AIGemResourceTest = checks == passed and preserves == preservedCount and 1 or 0
			end)
			if not fixtureOK then
				stats.AIGemResourceTest = -1
				stats.AIGemResourceErrorLine = tonumber(tostring(fixtureError):match(":(%d+):")) or 0
			end
		end
		if request.id == "jug-budget-preservation-20261203-01" then
			local stats=report.baseline
			stats.AIBudgetPreservationTest=-1
			local result,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
				local checked,passed=0,0
				local function check(v)
					checked=checked+1
					if v then passed=passed+1
					elseif checked<=100 then stats["AIBudgetPreservationFailedCheck"..checked]=1 end
				end
				local function preserved(a)
					return a and a.categories==7 and a.unchanged==1 and a.category==0
				end
				local before=bridgeBudgetPreservationSnapshot(build)
				local after=bridgeBudgetPreservationSnapshot(build)
				local same,count,category=bridgeGemPreservationCompare(before,after)
				check(same and count==7 and category==0)
				-- Fault injection touches only the audit snapshots, never live
				-- build objects. Verify each category independently detects drift.
				local cats={"tree","paths","selections","equipment","skills","config","calculation"}
				for index,name in ipairs(cats) do
					after[name]["budgetFixture:sentinel"]=true
					local ok,n,cat=bridgeGemPreservationCompare(before,after)
					check(not ok and n==6 and cat==index)
					after[name]["budgetFixture:sentinel"]=nil
				end
				local tab=build.itemsTab
				local control=tab.slots["Amulet"]
				local original=control and tab.items[control.selItemId]
				if not original or original.rarity~="RARE" then return nil,31 end
				local function objectCheck(name,object,index)
					local fields=after.objects[name] and after.objects[name][object]
					check(type(fields)=="table")
					if fields then
						fields["budgetFixture:sentinel"]=true
						local ok,n,cat=bridgeGemPreservationCompare(before,after)
						check(not ok and n==6 and cat==index)
						fields["budgetFixture:sentinel"]=nil
					else check(false) end
				end
				objectCheck("tree",build.treeTab.specList,1)
				objectCheck("equipment",control,4)
				objectCheck("equipment",original.explicitModLines,4)
				objectCheck("skills",build.skillsTab.socketGroupList,5)
				objectCheck("config",build.configTab.input,6)
				objectCheck("calculation",build.calcsTab.input,7)
				objectCheck("calculation",build.calcsTab.miscCalculator[2],7)
				local function countMap(map)
					local n=0
					for _ in pairs(map or {}) do n=n+1 end
					return n
				end
				stats.AIBudgetPreservationTreeSets=countMap(build.treeTab.specList)
				stats.AIBudgetPreservationItemSets=countMap(tab.itemSets)
				stats.AIBudgetPreservationSkillSets=countMap(build.skillsTab.skillSets)
				stats.AIBudgetPreservationConfigSets=countMap(build.configTab.configSets)
				local callbackCalled=false
				after.calculation["budgetFixture:sentinel"]=true
				local rejected,code,guard=bridgeGuardGemEvaluation(build,after,function()
					callbackCalled=true
					return true
				end,bridgeBudgetPreservationSnapshot)
				after.calculation["budgetFixture:sentinel"]=nil
				check(not rejected and code==20 and guard.categories==6 and guard.category==7 and not callbackCalled)
				local thrown,throwCode,throwAudit=bridgeGuardGemEvaluation(build,before,function()
					error("budget preservation synthetic exception")
				end,bridgeBudgetPreservationSnapshot)
				check(not thrown and throwCode==21 and preserved(throwAudit))
				local unavailable,unavailableCode,unavailableAudit=bridgeGuardGemEvaluation(build,before,function()
					return nil,3
				end,bridgeBudgetPreservationSnapshot)
				check(not unavailable and unavailableCode==3 and preserved(unavailableAudit))
				local function offer(id,slot,currency,amount,itemText)
					return {id=id,slot=slot,currency=currency,amount=amount,itemText=itemText}
				end
				local function job(offers,level)
					return {version=1,kind="budget",id="budget-preservation-internal",league=request.league,
						expectedLevel=level or build.characterLevel,maxChaos=1,offers=offers}
				end
				local function lookup(result,id)
					for _,row in ipairs(result.allocations or {}) do if row.id==id then return row end end
				end
				local good=offer("enhanced","Amulet","chaos",0.2,original:BuildRaw().."\n+100 to maximum Life")
				local bad=offer("incompatible","Amulet","chaos",0.3,table.concat({"Rarity: RARE","AI Budget Amulet",
					"Amber Amulet","--------","Item Level: 75","--------","+100 to maximum Life","+100 to Strength"},"\n"))
				-- A ring is deliberately supplied for Helmet. Native slot
				-- validation must reject it without equipping or calculating it.
				local wrong=offer("unavailable","Helmet","chaos",0.4,table.concat({"Rarity: RARE","AI Budget Wrong Slot",
					"Coral Ring","--------","Item Level: 75","--------","+100 to maximum Life"},"\n"))
				local payload={}
				local ok,why,whole=bridgeProcessBudgetRequest(build,job({good,bad,wrong}),payload)
				check(ok and preserved(whole))
				if not ok then return nil,why end
				check(payload.baseline.AIBudgetPreservationCategories==7 and payload.baseline.AIBudgetPreservationMet==1)
				local a,b,c=lookup(payload,"enhanced"),lookup(payload,"incompatible"),lookup(payload,"unavailable")
				check(a and a.eligible==1 and a.validation==1 and a.stats.AIBudgetPreservationMet==1 and a.gain>1e-6)
				check(b and b.eligible==0 and b.validation==0 and b.stats.AIBudgetPreservationMet==1)
				check(c and c.classification=="unverified" and c.stats==nil and c.eligible==0)
				check(lookup(payload,"enhanced+unavailable").classification=="unverified")
				check(lookup(payload,"incompatible+unavailable").classification=="unverified")
				check(lookup(payload,"enhanced+incompatible").classification=="slot_conflict")
				check(lookup(payload,"enhanced+incompatible+unavailable").classification=="slot_conflict")
				check(payload.best=="enhanced" and #payload.allocations==8 and #payload.marginal==7)
				stats.AIBudgetPreservationNativePositive=a and a.eligible
				stats.AIBudgetPreservationNativeIncompatible=b and b.validation==0 and 1 or 0
				stats.AIBudgetPreservationNativeUnavailable=c and c.stats==nil and 1 or 0
				stats.AIBudgetPreservationNativeRows=#payload.allocations
				stats.AIBudgetPreservationNativeEdges=#payload.marginal
				stats.AIBudgetPreservationNativeGain=a and a.gain
				local exclusions={}
				local over=offer("expensive","Amulet","chaos",2,good.itemText)
				local unknown=offer("unknown","Ring 1","unknown",nil,wrong.itemText)
				local excluded,exWhy,exAudit=bridgeProcessBudgetRequest(build,job({over,unknown}),exclusions)
				check(excluded and preserved(exAudit))
				if not excluded then return nil,exWhy end
				check(exclusions.best=="current" and #exclusions.allocations==3 and #exclusions.marginal==0)
				check(lookup(exclusions,"expensive").classification=="over_budget" and lookup(exclusions,"unknown").classification=="unknown_price")
				stats.AIBudgetPreservationExcludedRows=#exclusions.allocations
				local stale={}
				local staleLevel=build.characterLevel==100 and 99 or build.characterLevel+1
				local staleOk,staleCode,staleAudit=bridgeProcessBudgetRequest(build,job({good},staleLevel),stale)
				check(not staleOk and staleCode==12 and preserved(staleAudit) and next(stale)==nil)
				local invalid={}
				local invalidJob=job({good})
				invalidJob.offers={}
				local invalidOk,invalidCode,invalidAudit=bridgeProcessBudgetRequest(build,invalidJob,invalid)
				check(not invalidOk and invalidCode==1 and preserved(invalidAudit) and next(invalid)==nil)
				local unchanged,categories,first=bridgeGemPreservationCompare(before,bridgeBudgetPreservationSnapshot(build))
				check(unchanged and categories==7 and first==0)
				return {checked=checked,passed=passed}
			end,bridgeBudgetPreservationSnapshot)
			stats.AIBudgetPreservationFixtureCategories=audit.categories
			stats.AIBudgetPreservationFixtureMet=audit.unchanged
			if audit.categories~=7 or audit.unchanged~=1 then
				local log=io.open(dir.."budget-preservation-diagnostic.txt","w")
				if log then
					log:write(string.format("reason=%d category=%d categories=%d\n",reason or 0,audit.category,audit.categories))
					log:close()
				end
				error("budget preservation fixture unverified")
			end
			if result then
				stats.AIBudgetPreservationChecks,stats.AIBudgetPreservationPassed=result.checked,result.passed
				stats.AIBudgetPreservationTest=result.checked==result.passed and 1 or 0
			else stats.AIBudgetPreservationReason=reason or 0 end
		end
		if request.id == "jug-budget-marginal-20261203-01" then
			local stats=report.baseline
			stats.AIBudgetMarginalTest=-1
			local result,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
				local budget=require("Modules.AIBudget")
				local checked,passed=0,0
				local function check(v)
					checked=checked+1
					if v then passed=passed+1 end
				end
				local function close(a,b)
					return type(a)=="number" and type(b)=="number" and math.abs(a-b)<=1e-8*math.max(1,math.abs(a),math.abs(b))
				end
				local function offer(id,slot,amount)
					return {id=id,slot=slot,amount=amount,currency="chaos"}
				end
				local function edge(result,from,to)
					for _,row in ipairs(result.edges) do if row.from==from and row.to==to then return row end end
				end
				local function point(front,id)
					for _,row in ipairs(front) do if row.id==id then return row end end
				end
				local a,b,c=offer("a","Amulet",2.5),offer("b","Ring 1",1.5),offer("c","Belt",1)
				local plan=budget.plan(5,{a,b,c})
				local gains={a=4,b=-1,c=-0.1,["a+b"]=3,["a+c"]=4.5,["b+c"]=-0.5,["a+b+c"]=4.2}
				local function candidate(gain,cost,valid)
					local v={AIBudgetScoreKnown=1,AIBudgetWeightedGain=gain,AIBudgetValidationStatus=valid}
					for _,key in ipairs({"AttributeRequirementsMet","ElementalResistanceCapsMet","MainSkillManaAffordable",
						"AISocketRequirementsMet","AICombinationMainSkillMet","AIBudgetItemsMet","AIBudgetSkillsMet",
						"AIGemResourceStatus","AIBudgetPreservationMet","AIBudgetAffordable","AIBudgetReferenceMet"}) do v[key]=1 end
					v.AISocketRequirementsMet=valid
					return {amount=cost,stats=v}
				end
				local rows={}
				for _,row in ipairs(plan.plans) do
					local valid=(row.id=="a" or row.id=="c" or row.id=="a+c") and 1 or 0
					rows[row.id]=candidate(gains[row.id],row.totalChaos,valid)
				end
				local m=budget.marginal(plan,gains,budget.recommend(plan,rows,1))
				check(#m.edges==12 and m.known==12 and m.unknown==0 and m.validated==4)
				check(#m.rawFrontier==3 and #m.validatedFrontier==3)
				check(m.rawFrontier[1].id=="current" and m.rawFrontier[2].id=="a" and m.rawFrontier[3].id=="a+c")
				check(m.validatedFrontier[1].id=="current" and m.validatedFrontier[3].id=="a+c")
				local e=edge(m,"a","a+c")
				check(e.added=="c" and e.cost==1 and e.remaining==1.5)
				check(e.known==1 and e.validated==1 and close(e.gain,0.5) and close(e.perChaos,0.5))
				check(close(e.interaction,0.6) and e.interactionStatus==1)
				check(close(e.priorAverage,1.6) and close(e.efficiencyChange,-1.1) and e.efficiencyStatus==-1)
				e=edge(m,"a+c","a+b+c")
				check(close(e.gain,-0.3) and close(e.perChaos,-0.2) and e.returnStatus==-1 and e.validated==0)
				check(m.rawDominated["a+b+c"]=="a+c" and m.rawDominated.b=="current")
				check(m.validatedDominated.c=="current" and m.validatedDominated.b==nil)
				check(edge(m,"a","b")==nil and edge(m,"a+c","a")==nil and edge(m,"current","a+c")==nil)
				check(edge(m,"current","a").priorAverage==nil and edge(m,"current","a").interactionStatus==0)
				local un=budget.marginal(plan,{a=4},nil)
				check(un.known==1 and un.unknown==11 and un.validated==0 and #un.validatedFrontier==0)
				check(edge(un,"a","a+c").known==0 and edge(un,"a","a+c").gain==nil)
				local mismatch=budget.marginal(plan,{a=5},budget.recommend(plan,rows,1))
				check(edge(mismatch,"current","a").validated==0)
				local noRef=budget.marginal(plan,gains,budget.recommend(plan,rows,-1))
				check(noRef.validated==0 and #noRef.validatedFrontier==0)
				local fractional=budget.plan(1,{offer("x","Amulet",0.33),offer("y","Ring 1",0.56),offer("z","Belt",0.11)})
				local fm=budget.marginal(fractional,{x=1,y=2,z=3,["x+y"]=3,["x+z"]=4,["y+z"]=5,["x+y+z"]=6})
				check(edge(fm,"x+y","x+y+z").cost==0.11 and edge(fm,"x+y","x+y+z").remaining==0)
				local limited=budget.plan(4,{a,b,c})
				check(#budget.marginal(limited,gains).edges==9)
				local conflict=budget.plan(5,{a,offer("d","Amulet",1),c})
				check(edge(budget.marginal(conflict,gains),"a","a+d")==nil)
				local bad=budget.marginal(plan,{a=0/0,b=math.huge,c=-math.huge})
				check(bad.known==0 and bad.unknown==12 and #bad.rawFrontier==1)
				-- New native marginal comparisons: one enhanced current amulet,
				-- plus synthetic ring and belt. Every subset is independently
				-- calculated on the same detached original character.
				local tab=build.itemsTab
				local control=tab.slots["Amulet"]
				local original=control and tab.items[control.selItemId]
				if not original or original.rarity~="RARE" then return nil,31 end
				a.itemText=original:BuildRaw().."\n+100 to maximum Life"
				b.itemText=table.concat({"Rarity: RARE","AI Budget Ring","Coral Ring","--------","Item Level: 75","--------","+100 to maximum Life","+80 to Strength"},"\n")
				c.itemText=table.concat({"Rarity: RARE","AI Budget Belt","Leather Belt","--------","Item Level: 75","--------","+100 to maximum Life","+80 to Strength"},"\n")
				local native,why=bridgeBudgetAllocation(build,output,5,{a,b,c},stats,true)
				if not native then return nil,why end
				local nm=native.marginal
				stats.AIBudgetMarginalNativeEvaluated=native.leader.evaluated
				stats.AIBudgetMarginalNativeReference=native.referenceMet
				stats.AIBudgetMarginalNativeEdges=#nm.edges
				stats.AIBudgetMarginalNativeKnown=nm.known
				stats.AIBudgetMarginalNativeValidated=nm.validated
				stats.AIBudgetMarginalNativeUnknown=nm.unknown
				stats.AIBudgetMarginalRawFrontier=#nm.rawFrontier
				stats.AIBudgetMarginalValidatedFrontier=#nm.validatedFrontier
				check(native.leader.evaluated==7 and native.referenceMet==1)
				check(#nm.edges==12 and nm.known==12 and nm.unknown==0)
				local lookup={current={gain=0,validation=native.referenceMet}}
				for _,row in ipairs(native.recommendations.rows) do lookup[row.id]=row end
				local nativeGain={current=0}
				for _,scenario in ipairs(native.plan.plans) do
					local row=native.rows[scenario.id]
					if not row then return nil,30 end
					nativeGain[scenario.id]=bridgePassiveScore(output,row.nativeOutput)
				end
				local validCount=0
				for _,row in ipairs(nm.edges) do
					local expected=nativeGain[row.to]-nativeGain[row.from]
					check(close(row.gain,expected) and close(row.perChaos,expected/row.cost))
					check(close(row.interaction,expected-nativeGain[row.added]))
					local valid=lookup[row.from].validation==1 and lookup[row.to].validation==1 and 1 or 0
					check(row.validated==valid)
					validCount=validCount+valid
				end
				check(validCount==nm.validated)
				check(edge(nm,"current","a").validated==1 and native.gains.a>1e-6)
				check(point(nm.validatedFrontier,"current")~=nil)
				for _,row in ipairs(nm.validatedFrontier) do
					check(lookup[row.id].validation==1 and close(row.gain,nativeGain[row.id]))
				end
				-- Publish only numeric summaries. No actual acquisition path
				-- or market confirmation is inferred from these offline edges.
				local ac=edge(nm,"a","a+c")
				local abc=edge(nm,"a+c","a+b+c")
				stats.AIBudgetMarginalAmuletGain=native.gains.a
				stats.AIBudgetMarginalBeltGain=native.gains.c
				stats.AIBudgetMarginalRingGain=native.gains.b
				stats.AIBudgetMarginalAmuletBeltGain=native.gains["a+c"]
				stats.AIBudgetMarginalTripleGain=native.gains["a+b+c"]
				stats.AIBudgetMarginalBeltAfterAmulet=ac.gain
				stats.AIBudgetMarginalBeltPerChaos=ac.perChaos
				stats.AIBudgetMarginalBeltInteraction=ac.interaction
				stats.AIBudgetMarginalBeltEfficiencyStatus=ac.efficiencyStatus
				stats.AIBudgetMarginalBeltValidated=ac.validated
				stats.AIBudgetMarginalRingAfterPair=abc.gain
				stats.AIBudgetMarginalRingPerChaos=abc.perChaos
				stats.AIBudgetMarginalRingValidated=abc.validated
				stats.AIBudgetMarginalTripleDominated=nm.rawDominated["a+b+c"] and 1 or 0
				return {checked=checked,passed=passed}
			end)
			stats.AIBudgetMarginalPreservationCategories=audit.categories
			stats.AIBudgetMarginalPreservationMet=audit.unchanged
			if audit.categories~=7 or audit.unchanged~=1 then
				local log=io.open(dir.."budget-marginal-diagnostic.txt","w")
				if log then
					log:write(string.format("reason=%d category=%d categories=%d phase=%d innerReason=%d innerCategory=%d\n",
						reason or 0,audit.category,audit.categories,stats.AIBudgetAllocationPhase or 0,
						stats.AIBudgetAllocationInnerReason or 0,stats.AIBudgetAllocationInnerCategory or 0))
					log:close()
				end
				error("budget marginal preservation unverified")
			end
			if result then
				stats.AIBudgetMarginalChecks,stats.AIBudgetMarginalPassed=result.checked,result.passed
				stats.AIBudgetMarginalTest=result.checked==result.passed and 1 or 0
			else stats.AIBudgetMarginalReason=reason or 0 end
		end
		if request.id == "jug-budget-recommendation-20261203-01" then
			local stats=report.baseline
			stats.AIBudgetRecommendationTest=-1
			local result,reason,audit=bridgeGuardGemEvaluation(build,nil,function()
				local budget=require("Modules.AIBudget")
				local checked,passed=0,0
				local function check(v)
					checked=checked+1
					if v then passed=passed+1 end
				end
				local function offer(id,slot,amount,currency)
					return {id=id,slot=slot,amount=amount,currency=currency or "chaos"}
				end
				local function candidate(gain,cost)
					local v={AIBudgetScoreKnown=1,AIBudgetWeightedGain=gain,AIBudgetValidationStatus=1}
					for _,key in ipairs({"AttributeRequirementsMet","ElementalResistanceCapsMet","MainSkillManaAffordable",
						"AISocketRequirementsMet","AICombinationMainSkillMet","AIBudgetItemsMet","AIBudgetSkillsMet",
						"AIGemResourceStatus","AIBudgetPreservationMet","AIBudgetAffordable","AIBudgetReferenceMet"}) do v[key]=1 end
					return {amount=cost,stats=v}
				end
				local function lookup(result,id)
					for _,row in ipairs(result.rows) do if row.id==id then return row end end
				end
				local plan=budget.plan(5,{offer("a","Amulet",2),offer("b","Ring 1",1),offer("c","Belt",2)})
				local rows={a=candidate(3,2),b=candidate(3,1),c=candidate(99,2),
					["a+b"]=candidate(4,3),["a+c"]=candidate(5,4),["b+c"]=candidate(0,3),["a+b+c"]=candidate(-1,5)}
				rows.c.stats.AISocketRequirementsMet=0
				rows["a+c"].stats.AIGemResourceStatus=-1
				local ranked=budget.recommend(plan,rows,1)
				check(ranked.best=="a+b" and ranked.eligible==3 and ranked.unknown==1 and ranked.rejected==1 and ranked.noImprovement==2)
				check(ranked.rows[1].id=="a+b" and ranked.rows[2].id=="b" and ranked.rows[3].id=="a")
				check(ranked.rows[4].id=="current" and ranked.rows[5].id=="a+c")
				check(lookup(ranked,"c").classification=="incompatible" and lookup(ranked,"c").eligible==0)
				check(lookup(ranked,"b+c").classification=="no_improvement")
				check(lookup(ranked,"a+b+c").classification=="no_improvement")
				check(lookup(ranked,"a+c").classification=="unverified")
				check(lookup(ranked,"a+b").perChaos==4/3 and lookup(ranked,"a+b").remaining==2)
				for i,v in ipairs(ranked.rows) do check(v.rank==i and v.marketConfirmed==0) end
				check(budget.recommend(plan,rows,-1).best=="current")
				check(budget.recommend(plan,{},1).best=="current")
				local single=budget.plan(3,{offer("a","Amulet",2)})
				local bad=candidate(100,1)
				check(budget.recommend(single,{a=bad},1).best=="current")
				bad=candidate(100,2); bad.stats.AIBudgetPreservationMet=0
				check(lookup(budget.recommend(single,{a=bad},1),"a").classification=="incompatible")
				bad=candidate(100,2); bad.stats.AIBudgetValidationStatus=-1
				check(lookup(budget.recommend(single,{a=bad},1),"a").classification=="unverified")
				bad=candidate(0/0,2)
				check(budget.recommend(single,{a=bad},1).best=="current")
				bad=candidate(1e-6,2)
				check(budget.recommend(single,{a=bad},1).best=="current")
				local tie=budget.plan(2,{offer("z","Amulet",1),offer("y","Ring 1",1)})
				check(budget.recommend(tie,{z=candidate(1,1),y=candidate(1,1)},1).best=="y")
				local excluded=budget.plan(2,{offer("u","Belt",nil),offer("v","Ring 1",3),offer("a","Amulet",2)})
				local ex=budget.recommend(excluded,{},1)
				check(ex.excluded==2 and lookup(ex,"u").classification=="unknown_price" and lookup(ex,"v").classification=="over_budget")
				local conflict=budget.plan(2,{offer("a","Amulet",1),offer("b","Amulet",1),offer("c","Belt",2)})
				local cx=budget.recommend(conflict,{},1)
				check(lookup(cx,"a+b").classification=="slot_conflict" and lookup(cx,"a+c").classification=="over_budget")
				-- Native positive fixture: detached text clone of the current rare
				-- amulet, plus synthetic life. Not a legal-affix or market claim.
				local tab=build.itemsTab
				local control=tab.slots["Amulet"]
				local original=control and tab.items[control.selItemId]
				if not original or original.rarity~="RARE" then return nil,31 end
				local raw=original:BuildRaw()
				local a=offer("enhanced","Amulet",2.5)
				a.itemText=raw.."\n+100 to maximum Life"
				local b=offer("incompatible","Amulet",1)
				b.itemText=table.concat({"Rarity: RARE","AI Budget Amulet","Amber Amulet","--------","Item Level: 75","--------","+100 to maximum Life","+100 to Strength"},"\n")
				local u=offer("unknown","Ring 1",nil)
				local native,why=bridgeBudgetAllocation(build,output,4,{a,b,u},stats,true)
				if not native then return nil,why end
				local rec=native.recommendations
				local good,badRow=lookup(rec,"enhanced"),lookup(rec,"incompatible")
				local goodNative=native.rows.enhanced
				stats.AIBudgetRecommendationNativeEvaluated=native.leader.evaluated
				stats.AIBudgetRecommendationNativeReference=native.referenceMet
				stats.AIBudgetRecommendationNativeEligible=rec.eligible
				stats.AIBudgetRecommendationNativeRejected=rec.rejected
				stats.AIBudgetRecommendationNativeExcluded=rec.excluded
				stats.AIBudgetRecommendationNativeBest=rec.best=="enhanced" and 1 or 0
				stats.AIBudgetRecommendationNativeGain=good and good.gain
				stats.AIBudgetRecommendationNativeCost=good and good.cost
				stats.AIBudgetRecommendationNativePerChaos=good and good.perChaos
				stats.AIBudgetRecommendationNativeValidation=good and good.validation
				stats.AIBudgetRecommendationNativeMarketConfirmed=good and good.marketConfirmed
				stats.AIBudgetRecommendationBadGain=badRow and badRow.gain
				stats.AIBudgetRecommendationBadValidation=badRow and badRow.validation
				if goodNative then
					for _,key in ipairs({"AIBudgetCompatibilityMet","AIBudgetResourceMet","AIBudgetItemsMet","AIBudgetSkillsMet",
						"AttributeRequirementsMet","ElementalResistanceCapsMet","AISocketRequirementsMet","AIBudgetPreservationMet",
						"CombinedDPS","TotalEHP","Life"}) do stats["AIBudgetRecommendationGood"..key]=goodNative.stats[key] end
				end
				check(#native.plan.plans==2 and native.leader.evaluated==2 and native.referenceMet==1)
				check(good and good.validation==1 and good.gain and good.gain>1e-6 and good.eligible==1)
				check(goodNative and goodNative.stats.Life>output.Life)
				check(badRow and badRow.validation==0 and badRow.eligible==0)
				check(rec.best=="enhanced" and rec.eligible==1 and rec.rejected==1 and rec.excluded==2)
				check(rec.rows[1].id=="enhanced" and rec.rows[2].id=="current")
				check(lookup(rec,"unknown").classification=="unknown_price")
				check(lookup(rec,"enhanced+incompatible").classification=="slot_conflict")
				check(good and good.marketConfirmed==0 and good.cost==2.5 and good.remaining==1.5)
				check(budget.recommend(native.plan,native.rows,-1).best=="current")
				return {checked=checked,passed=passed}
			end)
			stats.AIBudgetRecommendationPreservationCategories=audit.categories
			stats.AIBudgetRecommendationPreservationMet=audit.unchanged
			if audit.categories~=7 or audit.unchanged~=1 then
				local log=io.open(dir.."budget-recommendation-diagnostic.txt","w")
				if log then
					log:write(string.format("reason=%d category=%d categories=%d phase=%d innerReason=%d innerCategory=%d\n",
						reason or 0,audit.category,audit.categories,stats.AIBudgetAllocationPhase or 0,
						stats.AIBudgetAllocationInnerReason or 0,stats.AIBudgetAllocationInnerCategory or 0))
					log:close()
				end
				error("budget recommendation preservation unverified")
			end
			if result then
				stats.AIBudgetRecommendationChecks,stats.AIBudgetRecommendationPassed=result.checked,result.passed
				stats.AIBudgetRecommendationTest=result.checked==result.passed and 1 or 0
			else stats.AIBudgetRecommendationReason=reason or 0 end
		end
		if request.id == "jug-budget-validation-20261203-01" then
			local stats = report.baseline
			stats.AIBudgetValidationTest = -1
			local result,reason,audit = bridgeGuardGemEvaluation(build,nil,function()
				local budget = require("Modules.AIBudget")
				local checked,passed = 0,0
				local function check(v)
					checked = checked + 1
					if v then passed = passed + 1 end
				end
				local keys = {"AttributeRequirementsMet","ElementalResistanceCapsMet","MainSkillManaAffordable",
					"AISocketRequirementsMet","AICombinationMainSkillMet","AIBudgetItemsMet","AIBudgetSkillsMet",
					"AIGemResourceStatus","AIBudgetPreservationMet","AIBudgetAffordable","AIBudgetReferenceMet"}
				local function base()
					local row = {AIBudgetScoreKnown=1,AIBudgetWeightedGain=5}
					for _,key in ipairs(keys) do row[key]=1 end
					return row
				end
				check(budget.validation(base()).AIBudgetValidationStatus == 1)
				for _,key in ipairs(keys) do
					local row = base(); row[key] = 0
					check(budget.validation(row).AIBudgetValidationStatus == 0)
					row[key] = -1
					check(budget.validation(row).AIBudgetValidationStatus == -1)
					row[key] = nil
					check(budget.validation(row).AIBudgetValidationStatus == -1)
				end
				for _,gain in ipairs({0/0,math.huge,-math.huge,true,"5"}) do
					local row=base(); row.AIBudgetWeightedGain=gain
					check(budget.validation(row).AIBudgetValidationStatus == -1)
				end
				local row=base(); row.AIBudgetScoreKnown=0
				check(budget.validation(row).AIBudgetValidationStatus == -1)
				row=base(); row.AIBudgetWeightedGain=-5
				check(budget.validation(row).AIBudgetValidationStatus == 1) -- compatibility is not gain ranking
				row=base(); row.AIBudgetReferenceMet=-1; row.AISocketRequirementsMet=0
				check(budget.validation(row).AIBudgetValidationStatus == 0)
				row=base(); row.AIGemResourceStatus=true
				check(budget.validation(row).AIBudgetValidationStatus == -1)
				local tab = build.itemsTab
				local suffix = tab.activeItemSet.useSecondWeaponSet and " Swap" or ""
				local control = tab.slots["Weapon 2"..suffix]
				local shield = control and tab.items[control.selItemId]
				assert(shield and shield.type == "Shield","budget validation shield unavailable")
				local a={id="amulet",slot="Amulet",currency="chaos",amount=2.5,
					itemText=table.concat({"Rarity: RARE","AI Budget Amulet","Amber Amulet","--------","Item Level: 75","--------","+100 to maximum Life","+100 to Strength"},"\n")}
				local b={id="shield",slot="Weapon 2",currency="chaos",amount=1,
					itemText=table.concat({"Rarity: RARE","AI Budget Socket Fixture",shield.baseName,"--------","Sockets: R","--------","Item Level: 75"},"\n")}
				local native,why=bridgeBudgetAllocation(build,output,4,{a,b},stats,true)
				if not native then return nil,why end
				check(#native.plan.plans == 3 and native.leader.evaluated == 3)
				check(stats.AIBudgetValidationReferenceMatch == 1 and stats.AIBudgetValidationReferenceCategories == 7)
				local nPass,nFail,nUnknown=0,0,0
				for _,scenario in ipairs(native.plan.plans) do
					local candidate=native.rows[scenario.id]
					if not candidate then return nil,30 end
					local v=candidate.stats
					check(v.AIBudgetPreservationMet == 1 and v.AIBudgetAffordable == 1 and v.AIBudgetPerformanceKnown == 1)
					check(v.AIBudgetItemsMet == 1 and v.AICombinationMainSkillMet == 1)
					check(v.AIResourceSkillCount and v.AIResourceSkillCount > 0 and v.AIResourceCalculatedCount == v.AIResourceSkillCount)
					check(v.AIBudgetResourceMet == bridgeGemResourceStatus(v))
					check(v.AIBudgetReferenceMet == native.referenceMet)
					check(v.AIBudgetValidationStatus == budget.validation(v).AIBudgetValidationStatus)
					if v.AIBudgetValidationStatus == 1 then nPass=nPass+1
					elseif v.AIBudgetValidationStatus == 0 then nFail=nFail+1 else nUnknown=nUnknown+1 end
					local prefix=({amulet="Amulet",shield="Shield",["amulet+shield"]="Pair"})[scenario.id]
					for _,key in ipairs({"AIBudgetValidationStatus","AIBudgetCompatibilityMet","AIBudgetResourceMet",
						"AISocketRequirementsMet","AIBudgetSkillsMet","AttributeRequirementsMet","ElementalResistanceCapsMet",
						"AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin",
						"AIGemResourceActivationMet","AIGemResourceReservationMet","AIBudgetWeightedGain"}) do
						stats["AIBudgetValidation"..prefix..key]=v[key]
					end
				end
				check(native.rows.shield.stats.AISocketRequirementsMet == 0 and native.statuses.shield == 0)
				check(native.rows["amulet+shield"].stats.AISocketRequirementsMet == 0 and native.statuses["amulet+shield"] == 0)
				check(nFail >= 2 and nPass+nFail+nUnknown == 3)
				return {checked=checked,passed=passed,valid=nPass,failed=nFail,unknown=nUnknown}
			end)
			stats.AIBudgetValidationPreservationCategories=audit.categories
			stats.AIBudgetValidationPreservationMet=audit.unchanged
			if audit.categories ~= 7 or audit.unchanged ~= 1 then
				local log=io.open(dir.."budget-validation-diagnostic.txt","w")
				if log then
					log:write(string.format("reason=%d category=%d categories=%d phase=%d innerReason=%d innerCategory=%d\n",
						reason or 0,audit.category,audit.categories,stats.AIBudgetAllocationPhase or 0,
						stats.AIBudgetAllocationInnerReason or 0,stats.AIBudgetAllocationInnerCategory or 0))
					log:close()
				end
				error("budget validation preservation unverified")
			end
			if result then
				stats.AIBudgetValidationChecks,stats.AIBudgetValidationPassed=result.checked,result.passed
				stats.AIBudgetValidationValid,stats.AIBudgetValidationFailed,stats.AIBudgetValidationUnknown=result.valid,result.failed,result.unknown
				stats.AIBudgetValidationTest=result.checked == result.passed and 1 or 0
			else stats.AIBudgetValidationReason=reason or 0 end
		end
		if request.id == "jug-budget-allocation-20261203-01" then
			local stats = report.baseline
			stats.AIBudgetAllocationTest = -1
			stats.AIBudgetAllocationPhase = 0
			local result,reason,audit = bridgeGuardGemEvaluation(build,nil,function()
				local budget = require("Modules.AIBudget")
				local checked,passed = 0,0
				local function check(v)
					checked = checked + 1
					if v then passed = passed + 1 end
				end
				local function close(a,b)
					return type(a) == "number" and type(b) == "number"
						and math.abs(a-b) <= 1e-8 * math.max(1,math.abs(a),math.abs(b))
				end
				local function offer(id,slot,amount,currency)
					return {id=id,slot=slot,amount=amount,currency=currency or "chaos"}
				end
				local a,b,c = offer("a","Amulet",2.5),offer("b","Ring 1",1.5),offer("c","Belt",1)
				local all = budget.plan(5,{a,b,c})
				assert(all,"allocation fixture unavailable")
				check(#all.plans == 7 and all.overBudget == 0 and all.conflicts == 0)
				check(all.plans[7].id == "a+b+c" and all.plans[7].totalChaos == 5 and all.plans[7].remainingChaos == 0)
				local limited = budget.plan(4,{a,b,c})
				check(#limited.plans == 6 and limited.overBudget == 1)
				local reverse = budget.plan(5,{c,b,a})
				for i,row in ipairs(all.plans) do
					check(reverse.plans[i].id == row.id and reverse.plans[i].totalUnits == row.totalUnits)
				end
				local competing = budget.plan(5,{a,offer("d","Amulet",1),b})
				check(#competing.plans == 5 and competing.conflicts == 2)
				for _,row in ipairs(competing.plans) do check(not row.id:find("a+d",1,true)) end
				local partial = budget.plan(3,{a,offer("u","Belt",nil),offer("v","Ring 1",4)})
				check(#partial.plans == 1 and partial.unknown == 1 and partial.unaffordable == 1)
				local foreign = budget.plan(3,{offer("u","Belt",1,"divine")})
				check(#foreign.plans == 0 and foreign.unknown == 1)
				local fractional = budget.plan(1,{offer("a","Amulet",0.33),offer("b","Ring 1",0.56),offer("c","Belt",0.11)})
				check(#fractional.plans == 7 and fractional.plans[7].totalUnits == 1000000 and fractional.plans[7].remainingChaos == 0)
				check(budget.plan(0,{a}) == nil)
				check(budget.plan(5,{}) == nil)
				check(budget.plan(5,{a,b,c,offer("d","Ring 2",1)}) == nil)
				check(budget.plan(5,{a,a}) == nil)
				check(budget.plan(5,{offer("current","Amulet",1)}) == nil)
				check(budget.plan(5,{offer("x","Flask 1",1)}) == nil)
				check(budget.plan(5,{a,extra=true}) == nil)
				local leader = budget.leader(all,{a=4,b=4,c=-1,["a+b"]=7,["a+c"]=3,["b+c"]=6,["a+b+c"]=5})
				check(leader.id == "a+b" and leader.gain == 7 and leader.cost == 4 and leader.remaining == 1 and leader.evaluated == 7)
				local tie = budget.leader(all,{a=4,b=4})
				check(tie.id == "b" and tie.unknown == 5)
				local none = budget.leader(all,{a=-1,b=0,c=0/0})
				check(none.id == "current" and none.cost == 0 and none.remaining == 5 and none.evaluated == 2 and none.unknown == 5)
				local lexical = budget.leader(budget.plan(2,{offer("z","Amulet",1),offer("y","Ring 1",1)}),{z=1,y=1})
				check(lexical.id == "y")
				-- Synthetic items and explicit fixture-only prices. Never equip or search.
				a.itemText = table.concat({"Rarity: RARE","AI Budget Amulet","Amber Amulet","--------","Item Level: 75","--------","+100 to maximum Life","+100 to Strength"},"\n")
				b.itemText = table.concat({"Rarity: RARE","AI Budget Ring","Coral Ring","--------","Item Level: 75","--------","+100 to maximum Life","+80 to Strength"},"\n")
				c.itemText = table.concat({"Rarity: RARE","AI Budget Belt","Leather Belt","--------","Item Level: 75","--------","+100 to maximum Life","+80 to Strength"},"\n")
				local native,why = bridgeBudgetAllocation(build,output,5,{a,b,c},stats)
				if not native then return nil,why end
				local plan,gains,rows,best = native.plan,native.gains,native.rows,native.leader
				check(#plan.plans == 7 and best.evaluated == 7 and best.unknown == 0)
				local base = weightedRatioOutputs(output,output,bridgePassiveWeights)
				for _,scenario in ipairs(plan.plans) do
					local row = rows[scenario.id]
					check(row and row.amount == scenario.totalChaos and row.stats.AIBudgetValueKnown == 1)
					if row then
						local raw = weightedRatioOutputs(output,row.nativeOutput,bridgePassiveWeights)
						check(close(gains[scenario.id],(raw/base-1)*100))
						check(close(row.stats.AIBudgetGainPerChaos,gains[scenario.id] and gains[scenario.id]/scenario.totalChaos))
						check(row.stats.AICombinationMainSkillMet == 1)
					else check(false); check(false); check(false) end
				end
				local triple = rows["a+b+c"]
				check(triple and triple.amount == 5 and gains["a+b+c"] ~= nil)
				check(best.gain > 0 and best.cost <= 5 and best.remaining == 5-best.cost)
				for _,gain in pairs(gains) do check(best.gain >= gain) end
				local winningRow = rows[best.id]
				check(winningRow and close(best.gain,winningRow.stats.AIBudgetWeightedGain))
				local winningMask = 0
				for index,scenario in ipairs(plan.plans) do if scenario.id == best.id then winningMask = index end end
				return {checked=checked,passed=passed,plans=#plan.plans,evaluated=best.evaluated,
					unknown=best.unknown,gain=best.gain,cost=best.cost,remaining=best.remaining,
					mask=winningMask,tripleGain=gains["a+b+c"],singleA=gains.a,singleB=gains.b,singleC=gains.c,
					pairAB=gains["a+b"],pairAC=gains["a+c"],pairBC=gains["b+c"]}
			end)
			stats.AIBudgetAllocationPreservationCategories = audit.categories
			stats.AIBudgetAllocationPreservationMet = audit.unchanged
			if audit.categories ~= 7 or audit.unchanged ~= 1 then
				local log = io.open(dir .. "budget-allocation-diagnostic.txt","w")
				if log then
					log:write(string.format("phase=%d reason=%d categories=%d category=%d innerReason=%d innerCategory=%d nativePhase=%d nativeFailure=%d\n",
						stats.AIBudgetAllocationPhase,reason or 0,audit.categories,audit.category,
						stats.AIBudgetAllocationInnerReason or 0,stats.AIBudgetAllocationInnerCategory or 0,
						stats.AICombinationEvalPhase or 0,stats.AICombinationNativeFailure or 0))
					log:close()
				end
				error("budget allocation preservation unverified")
			end
			if result then
				stats.AIBudgetAllocationChecks,stats.AIBudgetAllocationPassed = result.checked,result.passed
				stats.AIBudgetAllocationPlans,stats.AIBudgetAllocationEvaluated = result.plans,result.evaluated
				stats.AIBudgetAllocationUnknown,stats.AIBudgetAllocationLeaderGain = result.unknown,result.gain
				stats.AIBudgetAllocationLeaderCost,stats.AIBudgetAllocationRemaining = result.cost,result.remaining
				stats.AIBudgetAllocationLeaderMask = result.mask
				stats.AIBudgetAllocationTripleGain = result.tripleGain
				stats.AIBudgetAllocationSingleA,stats.AIBudgetAllocationSingleB,stats.AIBudgetAllocationSingleC = result.singleA,result.singleB,result.singleC
				stats.AIBudgetAllocationPairAB,stats.AIBudgetAllocationPairAC,stats.AIBudgetAllocationPairBC = result.pairAB,result.pairAC,result.pairBC
				stats.AIBudgetAllocationTest = result.checked == result.passed and 1 or 0
			else stats.AIBudgetAllocationReason = reason or 0 end
		end
		if request.id == "jug-budget-affordability-20261203-01" then
			local stats = report.baseline
			stats.AIBudgetAffordabilityTest = -1
			local result, reason, audit = bridgeGuardGemEvaluation(build,nil,function()
				local budget = require("Modules.AIBudget")
				local checked, passed = 0, 0
				local function check(v)
					checked = checked + 1
					if v then passed = passed + 1 end
				end
				local function case(limit,price,currency,equipped,status,knownPrice,remaining,knownLimit,reference)
					local row = budget.individual(limit,price,currency,equipped)
					check(row.AIBudgetAffordable == status
						and row.AIBudgetLimitKnown == (knownLimit ~= nil and 1 or 0)
						and row.AIBudgetLimitChaos == knownLimit
						and row.AIBudgetPriceKnown == (knownPrice ~= nil and 1 or 0)
						and row.AIBudgetPriceChaos == knownPrice
						and row.AIBudgetRemainingChaos == remaining
						and row.AIBudgetEquippedReference == (reference and 1 or 0))
				end
				case(10,2.5,"chaos",nil,1,2.5,7.5,10)
				case(10,10,"chaos",nil,1,10,0,10)
				case(10,10.000001,"chaos",nil,0,10.000001,-0.000001,10)
				case(10,9.999999,"chaos",nil,1,9.999999,0.000001,10)
				case(1,0.000001,"chaos",nil,1,0.000001,0.999999,1)
				case(1,10000,"chaos",nil,0,10000,-9999,1)
				case(10000,10000,"chaos",nil,1,10000,0,10000)
				case(10,0,"chaos",true,1,0,10,10,true)
				case(nil,0,"chaos",true,-1,0,nil,nil,true)
				case(10,0,"chaos",nil,-1,nil,nil,10)
				case(10,1,"chaos",true,-1,nil,nil,10)
				case(10,1,"chaos",false,-1,nil,nil,10)
				case(10,1,"chaos",1,-1,nil,nil,10)
				case(10,nil,"chaos",nil,-1,nil,nil,10)
				case(10,1,nil,nil,-1,nil,nil,10)
				case(10,1,"divine",nil,-1,nil,nil,10)
				case(10,1,"Chaos",nil,-1,nil,nil,10)
				for _,price in ipairs({-1,0.0000001,1.0000001,10001,true,"1",0/0,math.huge,-math.huge}) do
					case(10,price,"chaos",nil,-1,nil,nil,10)
				end
				case(nil,1,"chaos",nil,-1,1,nil,nil)
				for _,limit in ipairs({0,-1,1.5,10001,true,"10",0/0,math.huge,-math.huge}) do
					case(limit,1,"chaos",nil,-1,1,nil,nil)
				end
				for _,price in ipairs({0.1,0.33,0.56,0.11,1,1.000001,10000}) do
					local a = budget.account(1,{{amount=price}})
					local row = budget.individual(1,price,"chaos")
					check(a and row.AIBudgetAffordable == (a.affordable and 1 or 0)
						and row.AIBudgetRemainingChaos == a.remainingChaos
						and row.AIBudgetPriceChaos == a.totalChaos)
				end
				local row = budget.individual(10,2.5,"chaos")
				row.AIBudgetAffordable = 0
				check(budget.individual(10,2.5,"chaos").AIBudgetAffordable == 1)
				return {checked=checked,passed=passed}
			end)
			stats.AIBudgetAffordabilityPreservationCategories = audit.categories
			stats.AIBudgetAffordabilityPreservationMet = audit.unchanged
			assert(audit.categories == 7 and audit.unchanged == 1,"budget affordability preservation unverified")
			if result then
				stats.AIBudgetAffordabilityChecks,stats.AIBudgetAffordabilityPassed = result.checked,result.passed
				stats.AIBudgetAffordabilityTest = result.checked == result.passed and 1 or 0
			else stats.AIBudgetAffordabilityReason = reason or 0 end
		end
		if request.id == "jug-budget-value-20261203-01" or request.id == "jug-budget-value-20261203-02" then
			local stats = report.baseline
			stats.AIBudgetValueTest = -1
			stats.AIBudgetValuePhase = 1
			local expected = bridgeGemPreservationSnapshot(build)
			local result, reason, audit = bridgeGuardGemEvaluation(build,expected,function()
				local budget = require("Modules.AIBudget")
				local checked, passed = 0, 0
				local function check(v)
					checked = checked + 1
					if v then passed = passed + 1 end
				end
				local function close(a,b)
					return type(a) == "number" and type(b) == "number"
						and math.abs(a-b) <= 1e-8 * math.max(1,math.abs(a),math.abs(b))
				end
				local function known(gain,cost,want)
					local row = budget.value(gain,cost)
					check(row.scoreKnown == 1 and row.costKnown == 1 and row.valueKnown == 1)
					check(row.gain == gain and row.costChaos == cost and close(row.perChaos,want))
				end
				known(5,10,0.5)
				known(8,40,0.2)
				known(3,5,0.6)
				known(-3,5,-0.6)
				known(0,5,0)
				known(1,0.000001,1000000)
				known(1,10000,0.0001)
				local free = budget.value(0,0)
				check(free.scoreKnown == 1 and free.costKnown == 1 and free.valueKnown == 0 and free.perChaos == nil and free.costChaos == 0)
				local freePositive = budget.value(5,0)
				check(freePositive.gain == 5 and freePositive.valueKnown == 0 and freePositive.perChaos == nil)
				for _,cost in ipairs({-1,0.0000001,10001,true,"1",0/0,math.huge,-math.huge}) do
					local row = budget.value(5,cost)
					check(row.scoreKnown == 1 and row.costKnown == 0 and row.valueKnown == 0 and row.perChaos == nil)
				end
				local absent = budget.value(5,nil)
				check(absent.costKnown == 0 and absent.valueKnown == 0 and absent.perChaos == nil)
				for _,gain in ipairs({true,"1",0/0,math.huge,-math.huge}) do
					local row = budget.value(gain,5)
					check(row.scoreKnown == 0 and row.costKnown == 1 and row.valueKnown == 0 and row.gain == nil and row.perChaos == nil)
				end
				local noGain = budget.value(nil,5)
				check(noGain.scoreKnown == 0 and noGain.costKnown == 1 and noGain.valueKnown == 0 and noGain.perChaos == nil)
				local overflow = budget.value(1e308,0.000001)
				check(overflow.scoreKnown == 1 and overflow.costKnown == 1 and overflow.valueKnown == 0 and overflow.perChaos == nil)
				check(bridgePassiveScore(output,{}) == nil)
				check(bridgePassiveScore({},output) == nil)
				check(bridgePassiveScore({CombinedDPS=0,TotalEHP=1,Life=1},output) == nil)
				check(bridgePassiveScore(output,{CombinedDPS=-1,TotalEHP=1,Life=1}) == nil)
				check(close(bridgePassiveScore(output,output),0))
				local tab = build.itemsTab
				local amuletSlot, ringSlot = tab.slots.Amulet, tab.slots["Ring 1"]
				local amulet = amuletSlot and tab.items[amuletSlot.selItemId]
				local ring = ringSlot and tab.items[ringSlot.selItemId]
				assert(amulet and ring,"budget fixture reference unavailable")
				local evidence = {Amulet=true,["Ring 1"]=true}
				local function evaluate(items,amount,phase)
					stats.AIBudgetValuePhase = phase
					local row, why, guard = bridgeGuardGemEvaluation(build,expected,function()
						return bridgeEvaluateCombination(build,output,items,evidence,amount,stats,true)
					end)
					stats.AIBudgetValueInnerReason = why or 0
					stats.AIBudgetValueInnerCategory = guard.category
					stats.AIBudgetValueInnerCategories = guard.categories
					assert(row and guard.categories == 7 and guard.unchanged == 1,
						"budget fixture isolated evaluation unavailable")
					check(row.stats.AICombinationMainSkillMet == 1)
					return row
				end
				local ref = evaluate({Amulet=amulet,["Ring 1"]=ring},0,2)
				check(ref.stats.AIBudgetScoreKnown == 1 and ref.stats.AIBudgetCostKnown == 1 and ref.stats.AIBudgetValueKnown == 0)
				check(close(ref.stats.AIBudgetWeightedGain,0) and ref.stats.AIBudgetGainPerChaos == nil)
				for _,key in ipairs({"CombinedDPS","TotalEHP","Life"}) do
					check(close(ref.nativeOutput[key],output[key]))
				end
				local item = new("Item"):Item(table.concat({"Rarity: RARE","AI Budget Fixture","Amber Amulet",
					"--------","Item Level: 75","--------","+100 to maximum Life","+100 to Strength"},"\n"))
				local account = budget.account(10,{{amount=2.5},{amount=0,equipped=true}})
				assert(account and account.affordable,"budget fixture accounting unavailable")
				local candidate = evaluate({Amulet=item,["Ring 1"]=ring},account.totalChaos,3)
				stats.AIBudgetValuePhase = 4
				local native = candidate.nativeOutput
				local base = weightedRatioOutputs(output,output,bridgePassiveWeights)
				local raw = weightedRatioOutputs(output,native,bridgePassiveWeights)
				local gain = (raw/base-1)*100
				check(close(candidate.score,raw))
				check(candidate.amount == 2.5 and candidate.stats.AIBudgetScoreKnown == 1 and candidate.stats.AIBudgetCostKnown == 1 and candidate.stats.AIBudgetValueKnown == 1)
				check(close(candidate.stats.AIBudgetWeightedGain,gain))
				check(close(candidate.stats.AIBudgetGainPerChaos,gain/2.5))
				check(math.abs(gain) > 1e-6)
				local higher = budget.value(gain,5)
				check(higher.valueKnown == 1 and close(higher.perChaos,candidate.stats.AIBudgetGainPerChaos/2))
				return {checked=checked,passed=passed,gain=gain,perChaos=candidate.stats.AIBudgetGainPerChaos,
					amount=candidate.amount,dps=native.CombinedDPS,ehp=native.TotalEHP,life=native.Life}
			end)
			stats.AIBudgetValuePreservationCategories = audit.categories
			stats.AIBudgetValuePreservationMet = audit.unchanged
			-- A failed audit still invalidates the entire batch. Keep only bounded
			-- numeric diagnostics locally, since error reports discard stats.
			if audit.categories ~= 7 or audit.unchanged ~= 1 then
				local log = io.open(dir .. "budget-value-diagnostic.txt","w")
				if log then
					log:write(string.format("phase=%d reason=%d categories=%d category=%d innerReason=%d innerCategory=%d nativePhase=%d nativeFailure=%d\n",
						stats.AIBudgetValuePhase,reason or 0,audit.categories,audit.category,
						stats.AIBudgetValueInnerReason or 0,stats.AIBudgetValueInnerCategory or 0,
						stats.AICombinationEvalPhase or 0,stats.AICombinationNativeFailure or 0))
					log:close()
				end
				error("budget value preservation unverified")
			end
			if result then
				stats.AIBudgetValueChecks,stats.AIBudgetValuePassed = result.checked,result.passed
				stats.AIBudgetValueFixtureGain,stats.AIBudgetValueFixturePerChaos = result.gain,result.perChaos
				stats.AIBudgetValueFixtureCost = result.amount
				stats.AIBudgetValueFixtureDPS,stats.AIBudgetValueFixtureEHP,stats.AIBudgetValueFixtureLife = result.dps,result.ehp,result.life
				stats.AIBudgetValueTest = result.checked == result.passed and 1 or 0
			else stats.AIBudgetValueReason = reason or 0 end
		end
		if request.id == "jug-currency-budget-20261203-01" then
			local stats = report.baseline
			stats.AICurrencyBudgetTest = -1
			local result, reason, audit = bridgeGuardGemEvaluation(build,nil,function()
				local budget = require("Modules.AIBudget")
				local checked, passed = 0, 0
				local function check(value)
					checked = checked + 1
					if value then passed = passed + 1 end
				end
				local function account(limit, ...)
					local items = {}
					for _, value in ipairs({...}) do
						items[#items+1] = {amount=value, equipped=value == 0 and true or nil}
					end
					return budget.account(limit,items)
				end
				local exact = account(1,0.1,0.2,0.7)
				check(exact and exact.totalUnits == 1000000 and exact.remainingUnits == 0 and exact.affordable)
				local binaryBoundary = account(1,0.33,0.56,0.11)
				check(binaryBoundary and binaryBoundary.totalUnits == 1000000 and binaryBoundary.affordable)
				local reverse = account(1,0.7,0.2,0.1)
				check(reverse and reverse.totalUnits == 1000000 and reverse.affordable)
				local over = account(1,0.1,0.2,0.700001)
				check(over and over.totalUnits == 1000001 and over.remainingUnits == -1 and not over.affordable)
				local under = account(1,0.1,0.2,0.699999)
				check(under and under.totalUnits == 999999 and under.remainingUnits == 1 and under.affordable)
				local free = account(3,0,0)
				check(free and free.totalChaos == 0 and free.remainingChaos == 3 and free.affordable)
				local mixed = account(3,0,1.234567)
				check(mixed and mixed.totalChaos == 1.234567 and mixed.remainingUnits == 1765433)
				local max = account(10000,10000,10000,10000)
				check(max and max.totalUnits == 30000000000 and not max.affordable)
				for _, value in ipairs({-1,0.0000001,1.0000001,math.huge,-math.huge,0/0,true,"1"}) do
					check(budget.units(value) == nil)
				end
				check(budget.units(nil) == nil)
				check(budget.units(0.000001) == 1)
				check(budget.account(1,{{amount=0}}) == nil)
				check(budget.account(1,{{amount=1,equipped=true}}) == nil)
				check(budget.account(1,{{amount=1,equipped=false}}) == nil)
				check(budget.account(1,{{}}) == nil)
				check(budget.account(0,{{amount=1}}) == nil)
				check(budget.account(10001,{{amount=1}}) == nil)
				check(budget.account(1.5,{{amount=1}}) == nil)
				check(budget.account(1,{}) == nil)
				check(budget.account(1,{{amount=1},extra=true}) == nil)
				local function requestFor(last)
					return {version=1,kind="combination",id="fixture",league="Covens",maxChaos=1,
						combinations={{id="pair",items={{slot="Amulet",amount=0.1,itemText="fixture"},
							{slot="Ring 1",amount=0.2,itemText="fixture"},{slot="Belt",amount=last,itemText="fixture"}}}}}
				end
				check(bridgeCombinationRequestValid(requestFor(0.7)))
				local boundaryRequest = requestFor(0.11)
				boundaryRequest.combinations[1].items[1].amount = 0.33
				boundaryRequest.combinations[1].items[2].amount = 0.56
				check(bridgeCombinationRequestValid(boundaryRequest))
				check(not bridgeCombinationRequestValid(requestFor(0.700001)))
				check(not bridgeCombinationRequestValid(requestFor(0.6999999)))
				return {checked=checked,passed=passed}
			end)
			stats.AICurrencyBudgetPreservationCategories = audit.categories
			stats.AICurrencyBudgetPreservationMet = audit.unchanged
			assert(audit.categories == 7 and audit.unchanged == 1, "currency fixture preservation unverified")
			if result then
				stats.AICurrencyBudgetChecks,stats.AICurrencyBudgetPassed = result.checked,result.passed
				stats.AICurrencyBudgetTest = result.checked == result.passed and audit.categories == 7 and audit.unchanged == 1 and 1 or 0
			else stats.AICurrencyBudgetReason = reason or 0 end
		end
		if request.id == "jug-combination-ranking-20261201-01" or request.id == "jug-combination-ranking-20261201-02"
			or request.id == "jug-combination-ranking-20261201-03" then
			report.baseline.AICombinationRankingTest = -1
			local fixtureOK, fixtureError = pcall(bridgeCombinationRankingFixture, build, output, report.baseline)
			if not fixtureOK then
				report.baseline.AICombinationRankingTest = -1
				local message = tostring(fixtureError)
				report.baseline.AICombinationFixtureErrorLine = tonumber(message:match(":(%d+):")) or 0
				-- Only a bounded numeric classification crosses the mailbox.
				report.baseline.AICombinationFixtureErrorKind = message:find("combination evaluation unavailable", 1, true) and 1
					or message:find("attempt to index", 1, true) and 2
					or message:find("attempt to call", 1, true) and 3
					or message:find("bad argument", 1, true) and 4
					or message:find("attempt to perform arithmetic", 1, true) and 5 or 99
			end
		end
		if request.id == "jug-combination-native-20261201-01" then
			report.baseline.AICombinationFixtureTest = -1
			local fixtureOK = pcall(bridgeCombinationFixture, build, output, report.baseline)
			if not fixtureOK then report.baseline.AICombinationFixtureTest = -1 end
		end
		if request.id == "jug-recovery-validation-20261130-01" then
			bridgeRecoveryFixture(report.baseline)
		end
		local slot = self.itemsTab.slots["Amulet"]
		local equipped = slot and self.itemsTab.items[slot.selItemId]
		if equipped then
			local calcFunc = build.calcsTab:GetMiscCalculator()
			local override = { repSlotName = "Amulet", repItem = equipped }
			local sameOutput = calcFunc(override)
			local sameStats = {}
			bridgeResourceProbe(build, override, sameOutput, sameStats)
			bridgeRecoverySnapshot(sameOutput, sameStats)
			local recoveryChecked, recoveryMatches = 0, true
			for key, a in pairs(report.baseline) do
				if key:match("^AIRecovery") and not key:match("^AIRecoveryFixture") then
					local b = sameStats[key]
					if b == nil then recoveryMatches = false
					else
						recoveryChecked = recoveryChecked + 1
						if math.abs(a - b) > 1e-6 * math.max(1, math.abs(a), math.abs(b)) then recoveryMatches = false end
					end
				end
			end
			for key in pairs(sameStats) do
				if key:match("^AIRecovery") and report.baseline[key] == nil then recoveryMatches = false end
			end
			report.baseline.AIRecoverySameAmuletFields = recoveryChecked
			report.baseline.AIRecoverySameAmuletMatches = recoveryChecked > 0 and recoveryMatches and 1 or 0
			local checked, matches = 0, true
			for _, key in ipairs({ "AIResourceManaComplete", "AIResourceLifeComplete",
				"AIResourceSkillCount", "AIResourceCalculatedCount", "AIManaOneUseEach",
				"AIManaSumNativeRates", "AIManaFullPoolBurstMargin", "AIManaAllRatesCombatMargin",
				"AILifeOneUseEach", "AILifeSumNativeRates" }) do
				local a, b = report.baseline[key], sameStats[key]
				if a ~= nil and b ~= nil then
					checked = checked + 1
					if math.abs(a - b) > 1e-6 * math.max(1, math.abs(a)) then matches = false end
				elseif a ~= b then matches = false end
			end
			report.baseline.AISameAmuletResourceFieldsChecked = checked
			report.baseline.AISameAmuletResourceMatches = report.baseline.AIResourceManaComplete == 1
				and sameStats.AIResourceManaComplete == 1 and matches and 1 or 0
		end
		-- Fixed diagnostic fixture: not a trade listing, not an equip operation.
		-- Only run for this explicit offline validation request, not ordinary analyses.
		if request.id == "jug-resource-fixture-20261129-01" then
			report.baseline.AIFixtureResourceTest = -1
			local fixtureOK = pcall(function()
				local calcFunc = build.calcsTab:GetMiscCalculator()
				local function fixture(mod)
					local raw = table.concat({ "Rarity: RARE", "AI Resource Fixture", "Amber Amulet",
						"--------", "Item Level: 75", "--------", "+20 to Strength (implicit)",
						"--------", "+100 to maximum Mana", mod }, "\n")
					local item = new("Item"):Item(raw)
					local override = { repSlotName = "Amulet", repItem = item }
					local native = calcFunc(override)
					local stats = bridgeSnapshot(native)
					bridgeResourceProbe(build, override, native, stats)
					return stats
				end
				local low = fixture("50% reduced Mana Cost of Skills")
				local high = fixture("100% increased Mana Cost of Skills")
				for _, pair in ipairs({ { "Low", low }, { "High", high } }) do
					local prefix, stats = "AIFixture" .. pair[1], pair[2]
					for _, key in ipairs({ "ManaCost", "ManaUnreserved", "ManaPerSecondCost",
						"AIResourceManaComplete", "AIResourceCalculatedCount", "AIResourceSkillCount",
						"AIManaOneUseEach", "AIManaSumNativeRates", "AIManaFullPoolBurstMargin",
						"AIManaAllRatesCombatMargin", "AIResourceLifeComplete", "AILifeOneUseEach",
						"AILifeSumNativeRates", "AttributeRequirementsMet", "ElementalResistanceCapsMet",
						"MainSkillManaAffordable" }) do
						report.baseline[prefix .. key] = stats[key]
					end
					report.baseline[prefix .. "ScenarioRank"] = bridgeResourceRank(stats)
				end
				if low.AIResourceManaComplete == 1 and high.AIResourceManaComplete == 1 then
					local samePool = low.ManaUnreserved == high.ManaUnreserved
					local sameCount = low.AIResourceSkillCount == high.AIResourceSkillCount
					local costChanged = low.ManaCost < high.ManaCost
						and low.AIManaOneUseEach < high.AIManaOneUseEach
						and low.AIManaSumNativeRates < high.AIManaSumNativeRates
					local restored = self.itemsTab.slots["Amulet"] == slot
						and slot and self.itemsTab.items[slot.selItemId] == equipped
					report.baseline.AIFixtureEquipmentUnchanged = restored and 1 or 0
					report.baseline.AIFixtureResourceTest = samePool and sameCount and costChanged
						and restored and 1 or 0
				end
				-- Verify the actual resource-ranking helper independently of fixture thresholds.
				local good = { AIResourceManaComplete = 1, AIManaFullPoolBurstMargin = 1, AIManaAllRatesCombatMargin = 1 }
				local badBurst = { AIResourceManaComplete = 1, AIManaFullPoolBurstMargin = -1, AIManaAllRatesCombatMargin = 1 }
				local badSustain = { AIResourceManaComplete = 1, AIManaFullPoolBurstMargin = 1, AIManaAllRatesCombatMargin = -1 }
				local unknown = { AIResourceManaComplete = 0 }
				report.baseline.AIFixtureScenarioRankingTest = bridgeResourceRank(good) == 2
					and bridgeResourceRank(unknown) == 1 and bridgeResourceRank(badBurst) == 0
					and bridgeResourceRank(badSustain) == 0 and 1 or 0
			end)
			if not fixtureOK then report.baseline.AIFixtureResourceTest = -1 end
		end
		if request.id == "jug-candidate-sort-fixture-20261130-01" or request.id == "jug-socket-validation-20261130-01" then
			report.baseline.AICandidateSortTest = -1
			local fixtureOK = pcall(bridgeCandidateSortFixture, report.baseline)
			if not fixtureOK then report.baseline.AICandidateSortTest = -1 end
		end
		local env = build.calcsTab.mainEnv
		if env and env.aiSkillResources and env.player and env.player.activeSkillList then
			report.skillCount = #env.player.activeSkillList
			report.skills = setmetatable({}, { __jsontype = "array" })
			for _, row in ipairs(env.aiSkillResources) do
				local stats = setmetatable({}, { __jsontype = "object" })
				for stat, value in pairs(row.stats) do stats[stat] = value end
				t_insert(report.skills, {
					name = row.name, main = row.main, calculated = row.calculated,
					triggered = row.triggered, movement = row.movement, stats = stats,
				})
			end
		end
		end)
	end
	if success and request.id:match("^wf%-") then
		local contextOK,code,count,category=self:AIWorkflowContextValid(dir,request,build,os.time(),false)
		if not contextOK then
			report.workflowDiagnostic={phase=3,code=code,categories=count or 0,category=category or 0,errorLine=0}
			success,calcError=false,"workflow context changed during evaluation"
		end
	end
	if success then
		report.diagnostic = nil
		report.status = "ok"
	else
		state("Calculation error: " .. tostring(calcError))
		report.baseline, report.skills, report.skillCount, report.combinations, report.candidates = nil, nil, nil, nil, nil
		report.maxChaos, report.best, report.allocations, report.marginal, report.rawFrontier, report.validatedFrontier = nil,nil,nil,nil,nil,nil
		report.expectedLevel,report.expectedPointsUsed,report.targetLevel,report.states,report.roadmaps,report.preservation=nil,nil,nil,nil,nil,nil
		report.evaluation = nil
		report.status, report.reason = "error", "offline calculation unavailable"
		if request.id:match("^wf%-") and not report.workflowDiagnostic then
			report.workflowDiagnostic={phase=2,code=99,categories=0,category=0,
				errorLine=tonumber(tostring(calcError):match(":(%d+):")) or 0}
		end
		if request.kind == "analysis" and (request.id == "jug-progression-passive-20261203-04"
			or request.id == "jug-progression-gem-20261203-01"
			or request.id == "jug-progression-equipment-20261203-01"
			or request.id == "jug-progression-budget-20261203-01"
			or request.id == "jug-progression-combined-20261203-01"
			or request.id == "jug-progression-roadmap-20261203-01") then
			local d = report.diagnostic or {stage=0,reason=0,errorLine=0,categories=0,category=0}
			if d.errorLine == 0 then d.errorLine = tonumber(tostring(calcError):match(":(%d+):")) or 0 end
			report.diagnostic = d
		end
	end
	if request.kind == "assessment" then self:AIStoreDashboardAssessment(build,report) end
	if request.kind=="trade_search" or request.kind=="budget" then self:AIStoreEquipmentResult(build,request,report,manualBatch) end
	if request.kind=="passive" then self:AIStorePassiveResult(build,request,report) end
	local encodedOk, encoded = pcall(dkjson.encode, report, { indent = true })
	if not encodedOk or type(encoded) ~= "string" then state("Encoding error: " .. tostring(encoded)); return end
	local result = io.open(path .. ".tmp", "w")
	if not result then state("Unable to open temporary result file"); return end
	local written = result:write(encoded)
	local closed = result:close()
	if written and closed then
		local renamed, renameError = os.rename(path .. ".tmp", path)
		if renamed then
			-- Gem presentation cannot interfere with native result publication.
			if request.kind=="gem" then
				local ok=pcall(self.AIStoreGemResult,self,build,request,report)
				if not ok then self.aiGemResult=nil end
			end
			if request.kind=="progression" then
				local ok=pcall(self.AIStoreProgressionResult,self,build,request,report)
				if not ok then self.aiProgressionResult=nil end
			end
			if request.kind=="budget" then
				local ok=pcall(self.AIStoreBudgetResult,self,build,request,report)
				if not ok then self.aiBudgetResult=nil end
				-- Store independently from the existing equipment archive.
				pcall(function()
					local v=self.aiBudgetResult
					if v and v.status=="ok" then
						self:AILoadComparisonHistory(dir,build)
						local record=comparisonHistory.store(dir,build,"budget",request.id,v,report.generatedAt)
						if record then self.aiComparisonHistory.budget=record end
					end
				end)
			end
			-- Archive failure never invalidates or republishes the native result.
			pcall(self.AIRecordComparisonHistory,self,dir,build,request,report)
			state("Published locally: " .. request.id .. " (" .. report.status .. ")")
		else state("Unable to rename result: " .. tostring(renameError)) end
	else state("Unable to write or close result file") end
end

function TradeQueryClass:RunAITradeRequest()
	local function notice(message)
		self:SetNotice(self.controls.pbNotice, message)
	end
	if self.aiBridgeBusy or (self.tradeQueryGenerator.calcContext and self.tradeQueryGenerator.calcContext.co) then
		return notice("AI search: another request is running.")
	end
	if not main.api or not main.api.authToken or not self.pbLeague then
		return notice("AI search: authenticate and select a league first.")
	end
	local root = os.getenv("LOCALAPPDATA")
	if not root or root == "" then return notice("AI search: LOCALAPPDATA unavailable.") end
	local dir = root .. "/PoBTradeBridge/"
	MakeDir(dir)
	local input = io.open(dir .. "request.json", "r")
	if not input then return notice("AI search: request.json missing.") end
	local raw = input:read(16385)
	input:close()
	if not raw or #raw > 16384 then return notice("AI search: invalid request size.") end
	local request = dkjson.decode(raw)
	if type(request) ~= "table" or request.kind ~= nil or request.version ~= 1
		or type(request.id) ~= "string" or #request.id > 64 or not request.id:match("^[%w_-]+$")
		or not bridgeSlots[request.slot] or request.league ~= self.pbLeague
		or type(request.maxChaos) ~= "number" or request.maxChaos < 1 or request.maxChaos > 10000
		or request.maxChaos % 1 ~= 0
		or type(request.maxLevel) ~= "number" or request.maxLevel < 1 or request.maxLevel > 100
		or request.maxLevel % 1 ~= 0 then
		return notice("AI search: invalid request or league mismatch.")
	end
	local path = dir .. "result-" .. request.id .. ".json"
	local existing = io.open(path, "r")
	if existing then existing:close(); return notice("AI search: request already completed.") end
	local slot = self.itemsTab.slots[request.slot]
	local equipped = slot and self.itemsTab.items[slot.selItemId]
	-- Core unique slots are not accepted. Also refuse any unique equipped in an allowed slot.
	if not equipped or equipped.rarity == "UNIQUE" then
		return notice("AI search: requires an equipped non-unique item.")
	end
	local requiredMods = {}
	if request.minResistance ~= nil then
		if type(request.minResistance) ~= "table" then return notice("AI search: invalid resistance filters.") end
		for element, value in pairs(request.minResistance) do
			if not bridgeResistanceIds[element] or type(value) ~= "number" or value < 0 or value > 200 then
				return notice("AI search: invalid resistance filter.")
			end
			if value > 0 then t_insert(requiredMods, { tradeId = bridgeResistanceIds[element], value = value }) end
		end
	end
	local weights = {
		{ label = "Combined DPS", stat = "CombinedDPS", weightMult = 1 },
		{ label = "Effective Hit Pool", stat = "TotalEHP", weightMult = 1 },
		{ label = "Life", stat = "Life", weightMult = 0.5 },
	}
	local realm, league, itemId = self.pbRealm, self.pbLeague, slot.selItemId
	local setAtStart = self.itemsTab.activeItemSet
	local buildAtStart = self.itemsTab.build
	local generator = self.tradeQueryGenerator
	local report = { version = 1, id = request.id, slot = request.slot, league = league,
		realm = realm, maxChaos = request.maxChaos, candidates = {}, generatedAt = os.time() }
	self.aiBridgeBusy = true
	local function finish(status, reason)
		report.status, report.reason = status, reason
		self.aiBridgeBusy = false
		local ok, encoded = pcall(dkjson.encode, report, { indent = true })
		if not ok then return notice("AI search: JSON encoding failed.") end
		local file = io.open(path .. ".tmp", "w")
		if not file then return notice("AI search: cannot write result.") end
		local written = file:write(encoded)
		local closed = file:close()
		if not written or not closed or not os.rename(path .. ".tmp", path) then
			return notice("AI search: result write failed.")
		end
		notice("AI search: " .. status .. "; result saved.")
	end
	generator.requesterContext = {}
	generator.requesterCallback = function(_, query, errMsg)
		if errMsg or not query then return finish("error", "query generation failed") end
		local queryId
		local body = dkjson.encode({ query = query, sort = { ["statgroup.0"] = "desc" }, engine = "new" })
		self.tradeQueryRequests:SearchWithQuery(realm, league, body, function(items, searchError)
			if searchError or not items then return finish("error", "trade search failed or no matching results") end
			if self.itemsTab.build ~= buildAtStart or self.itemsTab.activeItemSet ~= setAtStart
				or slot.selItemId ~= itemId then
				return finish("error", "build or equipment changed during search")
			end
			local ok = pcall(function()
				local calcFunc, base = buildAtStart.calcsTab:GetMiscCalculator()
				report.baseline = bridgeSnapshot(base)
				bridgeSocketSnapshot(buildAtStart, report.baseline)
				bridgeResourceProbe(buildAtStart, {}, base, report.baseline)
				bridgeRecoverySnapshot(base, report.baseline)
				if queryId and queryId:match("^[%w_-]+$") then
					report.searchUrl = self.tradeQueryRequests:buildUrl(self.hostName .. "trade/search", realm, league, queryId)
				end
				for _, entry in ipairs(self:FilterToSafeItems(items, request.slot)) do
					local affordability = require("Modules.AIBudget").individual(request.maxChaos, entry.amount, entry.currency)
					-- Existing trade search remains manually initiated and budget bounded.
					if affordability.AIBudgetAffordable == 1 then
						local item = new("Item"):Item(entry.item_string)
						local output = calcFunc({ repSlotName = request.slot, repItem = item })
						local score = generator.WeightedRatioOutputs(base, output, weights)
						local candidate = {
							itemText = entry.item_string, amount = entry.amount, currency = entry.currency,
							stats = bridgeSnapshot(output),
						}
						for key, value in pairs(affordability) do candidate.stats[key] = value end
						bridgeSocketCandidate(buildAtStart, request.slot, item, entry.item_string, candidate.stats)
						bridgeRecoverySnapshot(output, candidate.stats)
						if type(score) == "number" and score == score and math.abs(score) < math.huge then
							candidate.score = score
							t_insert(report.candidates, candidate)
						end
					end
				end
				bridgeSortCandidates(report.candidates, function(candidate)
					local item = new("Item"):Item(candidate.itemText)
					local override = { repSlotName = request.slot, repItem = item }
					local output = calcFunc(override)
					bridgeResourceProbe(buildAtStart, override, output, candidate.stats)
					bridgeRecoverySnapshot(output, candidate.stats)
				end)
			end)
			if not ok then return finish("error", "candidate evaluation failed") end
			finish("ok")
		end, { callbackQueryId = function(id) queryId = id end })
	end
	-- Set price/level explicitly: StartQuery otherwise reuses the last manual values.
	local oldPrice, oldType, oldLevel = generator.lastMaxPrice, generator.lastMaxPriceTypeIndex, generator.lastMaxLevel
	generator.lastMaxPrice, generator.lastMaxPriceTypeIndex, generator.lastMaxLevel = nil, nil, nil
	generator.tradeTypeIndex = self.controls.tradeTypeSelection.selIndex
	local ok = pcall(function()
		generator:StartQuery(slot, {
			statWeights = weights, maxPrice = request.maxChaos, maxPriceType = "chaos",
			maxLevel = request.maxLevel, includeMirrored = false, includeCorrupted = false,
			requiredMods = requiredMods,
		})
	end)
	generator.lastMaxPrice, generator.lastMaxPriceTypeIndex, generator.lastMaxLevel = oldPrice, oldType, oldLevel
	if not ok or not generator.calcContext.co then return finish("error", "could not start weighted query") end
	notice("AI search: generating weighted query.")
end

-- Method to generate pane elements for each item slot
function TradeQueryClass:PriceItemRowDisplay(row_idx, top_pane_alignment_ref, row_vertical_padding, row_height)
	local controls = self.controls
	local slotTbl = self.slotTables[row_idx]
	local activeSlotRef = slotTbl.nodeId and self.itemsTab.activeItemSet[slotTbl.nodeId] or self.itemsTab.activeItemSet[slotTbl.slotName]
	local nodeId = slotTbl.nodeId or slotTbl.selectedJewelNodeId
	local activeSlot = nodeId and self.itemsTab.sockets[nodeId] or
		slotTbl.slotName and (self.itemsTab.slots[slotTbl.slotName] or
			-- fullName for Abyssal Sockets
			slotTbl.fullName and self.itemsTab.slots[slotTbl.fullName])
	local function getSelectedSlot()
		local selectedNodeId = slotTbl.nodeId or slotTbl.selectedJewelNodeId
		return selectedNodeId and self.itemsTab.sockets[selectedNodeId] or activeSlot
	end
	local nameColor = slotTbl.unique and colorCodes.UNIQUE or "^7"
	controls["name" .. row_idx] = new("LabelControl"):LabelControl(top_pane_alignment_ref, { 0, row_idx * (row_height + row_vertical_padding), 135, row_height - 4 }, nameColor .. slotTbl.slotName)
	controls["bestButton" .. row_idx] = new("ButtonControl"):ButtonControl({ "LEFT", controls["name" .. row_idx], "LEFT" }, { 135 + 8, 0, 80, row_height }, "Find best", function()
		---@param query table A table of filters
		local function requestQueryHandler(context, query, errMsg)
			if errMsg then
				self:SetNotice(context.controls.pbNotice, colorCodes.NEGATIVE .. errMsg)
				return
			else
				self:SetNotice(context.controls.pbNotice, "")
			end
			if main.api.authToken == nil then
				local url = self.tradeQueryRequests:buildUrl(self.hostName .. "trade/search", self.pbRealm, self.pbLeague)
				url = url .. "/" .. tradeHelpers.B64GzipEncode(dkjson.encode(query))
				controls["uri"..context.row_idx]:SetText(url, true)
				return
			end
			context.controls["priceButton"..context.row_idx].label = "Searching..."
			-- Trade URLs contain only the query; the API also needs the sort order.
			query = dkjson.encode({
				query = query,
				sort = { ["statgroup.0"] = "desc" },
				engine = "new",
			})
			self.tradeQueryRequests:SearchWithQueryWeightAdjusted(self.pbRealm, self.pbLeague, query,
				function(items, errMsg, finalQuery)
					if errMsg then
						self:SetNotice(context.controls.pbNotice, colorCodes.NEGATIVE .. errMsg)
						context.controls["priceButton"..context.row_idx].label =  "Price Item"
						return
					else
						self:SetNotice(context.controls.pbNotice, "")
					end

					self.lastQueries[row_idx] = finalQuery
					local selectedSlot = getSelectedSlot()
					local itemsSafe = self:FilterToSafeItems(items, selectedSlot and selectedSlot.slotName)
					-- replace eldritch mods or enchants if the user requested
					-- so in TradeQueryGenerator
					for i, _ in ipairs(itemsSafe) do
						local item = new("Item"):Item(itemsSafe[i].item_string)
						-- assume the user will add quality if they buy the item
						item:NormaliseQuality()
						if self.tradeQueryGenerator.lastIncludeEldritch == "Copy Current" or
							self.tradeQueryGenerator.lastCopyEnchantMode == "Copy Current" then
							self.itemsTab:CopyAnointsAndEldritchImplicits(item, true, true, context.slotTbl.slotName)
						elseif self.tradeQueryGenerator.lastIncludeEldritch == "Remove" then
							if item.tangle or item.cleansing then
								item.implicitModLines = {}
							end
						elseif self.tradeQueryGenerator.lastCopyEnchantMode == "Remove" then
							item.enchantModLines = {}
						end
						itemsSafe[i].item_string = item:BuildRaw()
					end

					self.resultTbl[context.row_idx] = itemsSafe
					self:UpdateControlsWithItems(context.row_idx)
					context.controls["priceButton"..context.row_idx].label =  "Price Item"
				end,
				{
					callbackQueryId = function(queryId)
						local url = self.tradeQueryRequests:buildUrl(self.hostName .. "trade/search", self.pbRealm, self.pbLeague, queryId)
						controls["uri"..context.row_idx]:SetText(url, true)
					end
				}
			)
		end
		self.tradeQueryGenerator:RequestQuery(activeSlot, { slotTbl = slotTbl, controls = controls, row_idx = row_idx }, self.statSortSelectionList, requestQueryHandler)
	end)
	controls["bestButton"..row_idx].shown = function() return not self.resultTbl[row_idx] end
	controls["bestButton"..row_idx].enabled = function() return self.pbLeague end
	controls["bestButton"..row_idx].tooltipText = [[Creates a weighted search to find the highest Stat Value items for this slot.
Note that even if you are authenticated, you can click this button again to show the search link.
If you have additional requirements that the trade tool doesn't cover (e.g. Adorned Magic jewels),
you can add them, copy the link here, and press "Price Item" to evaluate the items.]]
	controls["bestButton" .. row_idx].onHover = function()
		local button = controls["bestButton" .. row_idx]
		local x, y = button:GetPos()
		local buttonWidth, _ = button:GetSize()
		local nodeId = slotTbl.nodeId
		if not nodeId then return end
		local boxSize = 250
		-- anchor bottom to top of button
		local viewerY = y - boxSize - 4
		local viewerX = x - boxSize / 2 + buttonWidth / 2
		itemSlotHelper.DrawViewer(self.itemsTab, nodeId, viewerX, viewerY, boxSize, boxSize)
	end
	local pbURL
	controls["uri"..row_idx] = new("EditControl"):EditControl({ "TOPLEFT", controls["bestButton"..row_idx], "TOPRIGHT"}, {8, 0, 514, row_height}, nil, nil, "^%C\t\n", nil, function(buf)
		local subpath = buf:match(self.hostNamePattern .. "trade/search/(.+)$") or ""
		local paths = {}
		for path in subpath:gmatch("[^/]+") do
			table.insert(paths, path)
		end
		controls["uri"..row_idx].validURL = #paths == 2 or #paths == 3
		if controls["uri"..row_idx].validURL then
			pbURL = buf
		elseif buf == "" then
			pbURL = ""
		end
		if not activeSlotRef and slotTbl.nodeId then
			self.itemsTab.activeItemSet[slotTbl.nodeId] = { pbURL = "" }
			activeSlotRef = self.itemsTab.activeItemSet[slotTbl.nodeId]
		end
	end, nil)
	controls["uri"..row_idx]:SetPlaceholder("Paste trade URL here...")
	if pbURL and pbURL ~= "" then
		controls["uri"..row_idx]:SetText(pbURL, true)
	end
	controls["uri"..row_idx].tooltipFunc = function(tooltip)
		tooltip:Clear()
		if controls["uri" .. row_idx].buf:find('^' .. self.hostNamePattern .. 'trade/search/') ~= nil then
			tooltip:AddLine(16, "Control + click to open in web-browser")
		end
	end
	controls["priceButton"..row_idx] = new("ButtonControl"):ButtonControl({ "TOPLEFT", controls["uri"..row_idx], "TOPRIGHT"}, {8, 0, 100, row_height}, "Price Item",
		function()
			controls["priceButton"..row_idx].label = "Searching..."
			local url = controls["uri" .. row_idx].buf
			if not url:find("^https://") then
				url = "https://" .. url
			end
			self.tradeQueryRequests:SearchWithURL(url, function(items, errMsg, query)
				if errMsg then
					self:SetNotice(controls.pbNotice, "Error: " .. errMsg)
				else
					self:SetNotice(controls.pbNotice, "")
					self.lastQueries[row_idx] = query
					local selectedSlot = getSelectedSlot()
					local itemsSafe = self:FilterToSafeItems(items, selectedSlot and selectedSlot.slotName)
					self.resultTbl[row_idx] = itemsSafe
					self:UpdateControlsWithItems(row_idx)
				end
				controls["priceButton"..row_idx].label = "Price Item"
			end)
		end)
	local jewelUniques = {
		Megalomaniac = true,
		["Watcher's Eye"] = true,
	}
	controls["priceButton"..row_idx].enabled = function()
		local isAuthorized = main.api.authToken ~= nil
		local validURL = controls["uri"..row_idx].validURL
		local isSearching = controls["priceButton"..row_idx].label == "Searching..."
		local requiresJewelSlot = not slotTbl.unique or jewelUniques[slotTbl.slotName]
		local selectedJewelSlot = slotTbl.selectedJewelNodeId and self.itemsTab.sockets[slotTbl.selectedJewelNodeId]
		local hasRequiredJewelSlot = not slotTbl.unique or selectedJewelSlot and not selectedJewelSlot.inactive
		return isAuthorized and validURL and not isSearching and (hasRequiredJewelSlot or not requiresJewelSlot)
	end
	controls["priceButton"..row_idx].tooltipFunc = function(tooltip)
		tooltip:Clear()
		if not main.api.authToken then
			tooltip:AddLine(16, "You must log in to use the search feature")
		elseif not controls["uri"..row_idx].validURL then
			tooltip:AddLine(16, "Enter a valid trade URL")
		elseif jewelUniques[slotTbl.slotName] and (not slotTbl.selectedJewelNodeId or not self.itemsTab.sockets[slotTbl.selectedJewelNodeId] or self.itemsTab.sockets[slotTbl.selectedJewelNodeId].inactive) then
			tooltip:AddLine(16, "Requires an active Jewel Socket")
		end
	end
	local clampItemIndex = function(index)
		return m_min(m_max(index or 1, 1), self.sortedResultTbl[row_idx] and #self.sortedResultTbl[row_idx] or 1)
	end
	controls["changeButton" .. row_idx] = new("ButtonControl"):ButtonControl({ "LEFT", controls["name" .. row_idx], "LEFT" }, { 135 + 8, 0, 80, row_height }, "<< Search", function()
		self:ResetResultRow(row_idx)
	end)
	controls["changeButton"..row_idx].shown = function() return self.resultTbl[row_idx] end
	controls["resultDropdown" .. row_idx] = new("DropDownControl"):DropDownControl({ "TOPLEFT", controls["changeButton" .. row_idx], "TOPRIGHT" }, { 8, 0, 351, row_height }, {}, function(index)
		self.itemIndexTbl[row_idx] = self.sortedResultTbl[row_idx][index].index
		self:SetFetchResultReturn(row_idx, self.itemIndexTbl[row_idx])
	end)
	controls["resultDropdown"..row_idx].enableDroppedWidth = true
	controls["resultDropdown"..row_idx].maxDroppedWidth = 600
	self:UpdateDropdownList(row_idx)
	local function addMegalomaniacCompareToTooltipIfApplicable(tooltip, result_index)
		if slotTbl.slotName ~= "Megalomaniac" then
			return
		end
		for _, evaluationEntry in ipairs(self:GetResultEvaluation(row_idx, result_index)) do
			tooltip:AddSeparator(10)
			local nodeDNs = evaluationEntry.DNs
			local nodeCombo = nodeDNs[1]
			for i = 2, #nodeDNs do
				nodeCombo = nodeCombo .. " ^8+^7 " .. nodeDNs[i]
			end
			self.itemsTab.build:AddStatComparesToTooltip(tooltip, self.onlyWeightedBaseOutput[row_idx][result_index], evaluationEntry.output, "^8Allocating ^7"..nodeCombo.."^8 will give You:", #nodeDNs + 2)
		end
	end
	controls["resultDropdown"..row_idx].tooltipFunc = function(tooltip, dropdown_mode, dropdown_index, dropdown_display_string)
		local sortedRow = self.sortedResultTbl[row_idx]
		if not sortedRow or not sortedRow[dropdown_index] then
			return
		end
		local pb_index = sortedRow[dropdown_index].index
		local result = self.resultTbl[row_idx] and self.resultTbl[row_idx][pb_index]
		if not result then
			return
		end
		local item = new("Item"):Item(result.item_string)
		tooltip:Clear()
		local tooltipSlot = slotTbl.selectedJewelNodeId and self.itemsTab.sockets[slotTbl.selectedJewelNodeId] or activeSlot
		self.itemsTab:AddItemTooltip(tooltip, item, tooltipSlot)
		addMegalomaniacCompareToTooltipIfApplicable(tooltip, pb_index)
		tooltip:AddSeparator(10)
		local eval = result.evaluation
		if eval and eval[1] and eval[1].statDetails then
			local scorePercent = self:GetResultScorePercent(eval[1])
			local scoreColor = scorePercent and scorePercent >= 0 and colorCodes.POSITIVE or colorCodes.NEGATIVE
			tooltip:AddLine(16, "^7Score Breakdown:")
			for _, detail in ipairs(eval[1].statDetails) do
				local color = detail.percentChange >= 0 and colorCodes.POSITIVE or colorCodes.NEGATIVE
				tooltip:AddLine(16, s_format("  %s%s: %+.1f%%^7 (weight: %.2f)", color, detail.label, detail.percentChange, detail.weightMult))
			end
			if scorePercent then
				tooltip:AddLine(16, s_format("  %sOverall: %+.1f%%", scoreColor, scorePercent))
			end
			tooltip:AddSeparator(10)
		end
		tooltip:AddLine(16, string.format("^7Price: %s %s", result.amount, result.currency))
	end
	controls["importButton"..row_idx] = new("ButtonControl"):ButtonControl({ "TOPLEFT", controls["resultDropdown"..row_idx], "TOPRIGHT"}, {8, 0, 100, row_height}, "Import Item", function()
		self.itemsTab:CreateDisplayItemFromRaw(self.resultTbl[row_idx][self.itemIndexTbl[row_idx]].item_string)
		local item = self.itemsTab.displayItem
		-- pass "true" to not auto equip it as we will have our own logic
		self.itemsTab:AddDisplayItem(true)
		-- Autoequip it
		local jewelNodeId = slotTbl.nodeId or slotTbl.selectedJewelNodeId
		local slot = jewelNodeId and self.itemsTab.sockets[jewelNodeId] or self.itemsTab.slots[slotTbl.slotName]
		if slot and (jewelNodeId or slotTbl.slotName == slot.label) and slot:IsShown() and self.itemsTab:IsItemValidForSlot(item, slot.slotName) then
			slot:SetSelItemId(item.id)
			self.itemsTab:PopulateSlots()
			self.itemsTab:AddUndoState()
			self.itemsTab.build.buildFlag = true
		end
	end)
	controls["importButton"..row_idx].tooltipFunc = function(tooltip)
		tooltip:Clear()
		local selected_result_index = self.itemIndexTbl[row_idx]
		local item_string = self.resultTbl[row_idx][selected_result_index].item_string
		if selected_result_index and item_string then
			local item = new("Item"):Item(item_string)
			local tooltipSlot = slotTbl.selectedJewelNodeId and self.itemsTab.sockets[slotTbl.selectedJewelNodeId] or activeSlot
			self.itemsTab:AddItemTooltip(tooltip, item, tooltipSlot, true)
			addMegalomaniacCompareToTooltipIfApplicable(tooltip, selected_result_index)
		end
	end
	controls["importButton"..row_idx].enabled = function()
		return self.itemIndexTbl[row_idx] and self.resultTbl[row_idx][self.itemIndexTbl[row_idx]].item_string ~= nil
	end
	-- Whisper so we can copy to clipboard
	controls["whisperButton" .. row_idx] = new("ButtonControl"):ButtonControl({ "TOPLEFT", controls["importButton" .. row_idx], "TOPRIGHT" }, { 8, 0, 155, row_height }, function()
			local itemResult = self.itemIndexTbl[row_idx] and self.resultTbl[row_idx][self.itemIndexTbl[row_idx]]

			if not itemResult then return "" end

			local price = self.totalPrice[row_idx] and
				self.totalPrice[row_idx].amount .. " " .. self.totalPrice[row_idx].currency

			-- we also check the price type so we can prefer instant buyout over
			-- whisper
			if itemResult.whisper and (itemResult.priceType ~= "~b/o") then
				return price and "Whisper for " .. price or "Whisper"
			else
				return price and "Search for " .. price or "Search"
			end

		end, function()
			local itemResult = self.itemIndexTbl[row_idx] and self.resultTbl[row_idx][self.itemIndexTbl[row_idx]]
			if  itemResult.whisper and (itemResult.priceType ~= "~b/o") then
				Copy(itemResult.whisper)
			else
				local exactQuery = dkjson.decode(self.lastQueries[row_idx])
				-- use trade sum to get the specific item. both min and max
				-- weight on site uses floats but only shows integer in the api
				-- e.g. weight of 172.3 shows up as 172 in the api
				if exactQuery.query.stats[1].type == "weight" then
					exactQuery.query.stats[1].value = { min = floor(itemResult.weight, 1) - 1, max = round(itemResult.weight, 1) + 1 }
				end
				-- also apply trader name. this should make false positives
				-- extremely unlikely. this doesn't seem to take up a filter slot
				exactQuery.query.filters = exactQuery.query.filters or { }
				exactQuery.query.filters.trade_filters = exactQuery.query.filters.trade_filters or { filters = { } }
				exactQuery.query.filters.trade_filters.filters = exactQuery.query.filters.trade_filters.filters or { }
				exactQuery.query.filters.trade_filters.filters.account = { input = itemResult.trader }

				local encodedUrl = self.tradeQueryRequests:buildUrl(self.hostName .. "trade/search", self.pbRealm, self.pbLeague,
					tradeHelpers.B64GzipEncode(dkjson.encode(exactQuery.query)))

				Copy(encodedUrl)
				OpenURL(encodedUrl)
			end
		end)

	controls["whisperButton" .. row_idx].tooltipFunc = function(tooltip)
		tooltip:Clear()
		tooltip.center = true
		local itemResult = self.itemIndexTbl[row_idx] and self.resultTbl[row_idx][self.itemIndexTbl[row_idx]]
		local text = itemResult.whisper and "Copies the item purchase whisper to the clipboard" or
			"Opens the search page to show the item"
		tooltip:AddLine(16, text)
	end
end

-- Method to update the Total Price string sum of all items
function TradeQueryClass:GetTotalPriceString()
	local text = ""
	-- sum up prices
	local prices = {}
	for _, entry in pairs(self.totalPrice) do
		if prices[entry.currency] then
			prices[entry.currency] = prices[entry.currency] + entry.amount
		else
			prices[entry.currency] = entry.amount
		end
	end

	-- try to sort by the value of each currency, i.e. 1 mirror > 9999 div, 1 chaos > 123 ex
	-- if currency data isn't available, just sort by currency name
	local currencies = {}
	for currency, _ in pairs(prices) do
		table.insert(currencies, currency)
	end
	local currencyMap = self.pbCurrencyConversion[self.pbRealm] and
		self.pbCurrencyConversion[self.pbRealm][self.pbLeague]
		or {}
	table.sort(currencies, function(a, b)
		if currencyMap[a] and currencyMap[b] then
			return currencyMap[a] > currencyMap[b]
		else
			return a > b
		end
	end)
	for _, currency in ipairs(currencies) do
		local value = prices[currency]
		text = text .. tostring(value) .. " " .. currency .. ", "
	end
	if text ~= "" then
		text = text:sub(1, -3)
	end
	return text
end

-- Method to update realms and leagues
function TradeQueryClass:UpdateRealms()
	local function setRealmDropList()
		self.realmDropList = {}
		for realm, _ in pairs(self.realmIds) do
			-- place PC as the first entry
			if realm == "PC" then
				t_insert(self.realmDropList, 1, realm)
			else
				t_insert(self.realmDropList, realm)
			end
		end
		self.controls.realm:SetList(self.realmDropList)
		-- invalidate selIndex to trigger select function call in the SetSel
		-- DropDownControl doesn't check if the inner list has changed so selecting the first item doesn't count as an update after list refresh
		self.controls.realm.selIndex = nil
		self.controls.realm:SetSel(self.pbRealmIndex)
	end

	-- use trade leagues api to get trade leagues including private leagues is valid.
	self.allLeagues = {}
	for _, realmId in pairs (self.realmIds) do
		self.tradeQueryRequests:FetchLeagues(realmId, function(leagues, errMsg)
			if errMsg then
				self:SetNotice(self.controls.pbNotice, "Using Fallback Error while fetching league list: "..errMsg)
			end
			for _, league in ipairs(leagues) do
				if not self.allLeagues[realmId] then self.allLeagues[realmId] = {} end
				t_insert(self.allLeagues[realmId], league)
			end
			setRealmDropList()

		end)
	end

	-- perform a generic search to make sure the authorization is valid.
	self.tradeQueryRequests:PerformSearch("pc", "Standard", [[{"query":{"status":{"option":"online"},"stats":[{"type":"and","filters":[]}]},"sort":{"price":"asc"}}]], function(response, errMsg)
		if errMsg then
			-- a 403 here likely means that the user has an outdated scope
			if errMsg == "Response code: 403" then
				main.api:ResetDetails()
				errMsg = errMsg .. "\nPlease re-authenticate"
			end
			self:SetNotice(self.controls.pbNotice, "Error: " .. tostring(errMsg))
		end
	end)
end
