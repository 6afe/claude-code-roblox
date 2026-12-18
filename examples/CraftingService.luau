--!strict
--[[
	CraftingService.luau — server-authoritative crafting / upgrading.

	Server-only ModuleScript. Place in ServerScriptService/Services/.

	Setup:
		CraftingService.Init({
			CountItem = InventoryService.Count,
			RemoveItem = InventoryService.RemoveItem,
			AddItem = InventoryService.AddItem,
			CanAdd = InventoryService.CanAdd,
			CanUseStation = function(player, stationId) return true end,
			GetLevel = function(player) return profile.Level end,
			NextRandom = function() return Random.new():NextNumber() end,
		})
		CraftingService.RegisterRecipe("IronSword", {
			Title = "Iron Sword", StationId = "Forge", MinLevel = 3,
			Inputs = { { ItemId = "IronBar", Count = 3 },
				{ ItemId = "Wood", Count = 1 } },
			Output = { ItemId = "IronSword", Count = 1 },
			SuccessChance = 1, ConsumeOnFail = false,
		})

	Trust model:
	- The client sends ONLY (recipeId, requestId). Inputs, output,
	  station, level and success chance are server registry truth;
	  a client that names its own ingredients is asking to dupe.
	- Atomicity order: validate everything (station distance via
	  CanUseStation, level, counts, output capacity dry-run) BEFORE
	  removing anything; then remove inputs; then roll; then add
	  output. If AddItem fails after removal, inputs are refunded.
	  If the roll fails, inputs are consumed only when the recipe
	  explicitly sets ConsumeOnFail — and that must be disclosed
	  in UI before the player commits (see roblox-monetization).
	- Idempotency: requestId is client-chosen but only as a dedupe
	  key, scoped per player, length/shape validated, remembered in
	  a bounded FIFO. A retry replays the recorded outcome; it can
	  never craft twice. (Contrast LootService, where the id is
	  server-minted because the RESULT is random value; here the
	  recipe is deterministic, so a dedupe key is enough.)
	- SuccessChance < 1 with ConsumeOnFail is a gambling sink:
	  disclose the exact chance in UI, never sell "protection"
	  against your own failure roll without disclosing odds.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

export type ItemAmount = { ItemId: string, Count: number }
export type Recipe = {
	Title: string,
	StationId: string?,
	MinLevel: number?,
	Inputs: { ItemAmount },
	Output: ItemAmount,
	SuccessChance: number?, -- default 1
	ConsumeOnFail: boolean?, -- default false (inputs refunded)
}
export type Config = {
	CountItem: (player: Player, itemId: string) -> number,
	RemoveItem: (player: Player, itemId: string, count: number) -> (boolean, string),
	AddItem: (player: Player, itemId: string, count: number) -> (boolean, string),
	CanAdd: (player: Player, itemId: string, count: number) -> (boolean, string),
	CanUseStation: ((player: Player, stationId: string) -> boolean)?,
	GetLevel: ((player: Player) -> number)?,
	NextRandom: (() -> number)?, -- injected; tests drive the roll
	OnCrafted: ((player: Player, recipeId: string, success: boolean) -> ())?,
	CreateRemotes: boolean?,
}

local CraftingService = {}
local config: Config? = nil
local recipes: { [string]: Recipe } = {}
local processed: { [Player]: { [string]: string } } = {}
local processedOrder: { [Player]: { string } } = {}
local lastCraftAt: { [Player]: number } = {}
local syncRemote: RemoteEvent? = nil

local MAX_PROCESSED = 64
local CRAFT_COOLDOWN = 0.5

local function cfg(): Config
	assert(config, "CraftingService.Init() must be called first")
	return config
end

local function validRequestId(requestId: any): boolean
	return typeof(requestId) == "string"
		and #requestId >= 8 and #requestId <= 64
		and string.match(requestId, "^[%w%-_]+$") ~= nil
end

local function remember(player: Player, requestId: string, outcome: string)
	local seen = processed[player]
	local order = processedOrder[player]
	if not seen then
		seen = {}
		order = {}
		processed[player] = seen
		processedOrder[player] = order
	end
	seen[requestId] = outcome
	table.insert(order, requestId)
	while #order > MAX_PROCESSED do
		local oldest = table.remove(order, 1)
		if oldest then
			seen[oldest] = nil
		end
	end
end

local function snapshot(player: Player): { { [string]: any } }
	local out: { { [string]: any } } = {}
	for recipeId, recipe in recipes do
		local inputs: { { [string]: any } } = {}
		for _, input in recipe.Inputs do
			table.insert(inputs, {
				ItemId = input.ItemId, Count = input.Count,
				Owned = cfg().CountItem(player, input.ItemId),
			})
		end
		table.insert(out, {
			RecipeId = recipeId, Title = recipe.Title,
			StationId = recipe.StationId, MinLevel = recipe.MinLevel,
			Inputs = inputs, Output = recipe.Output,
			SuccessChance = recipe.SuccessChance or 1,
			ConsumeOnFail = recipe.ConsumeOnFail == true,
		})
	end
	table.sort(out, function(a, b) return a.RecipeId < b.RecipeId end)
	return out
end

local function sync(player: Player)
	if syncRemote then
		syncRemote:FireClient(player, snapshot(player))
	end
end

function CraftingService.RegisterRecipe(recipeId: string, recipe: Recipe)
	assert(typeof(recipeId) == "string" and #recipeId > 0, "recipeId required")
	assert(#recipe.Inputs > 0 and #recipe.Inputs <= 8, "recipe needs 1..8 inputs")
	assert(recipe.Output.Count >= 1, "output count must be >= 1")
	local chance = recipe.SuccessChance or 1
	assert(chance > 0 and chance <= 1, "SuccessChance must be in (0, 1]")
	-- Duplicate input rows would let Count pass twice on one stack
	-- and Remove fail mid-craft; merge-or-reject at registration.
	local seenInputs: { [string]: boolean } = {}
	for _, input in recipe.Inputs do
		assert(input.Count >= 1, "input count must be >= 1")
		assert(not seenInputs[input.ItemId], "duplicate input " .. input.ItemId)
		seenInputs[input.ItemId] = true
	end
	recipes[recipeId] = recipe
end

function CraftingService.Craft(player: Player, recipeId: any, requestId: any): (boolean, string)
	local c = cfg()
	if typeof(recipeId) ~= "string" or #recipeId > 64 or not validRequestId(requestId) then
		return false, "bad-request"
	end
	local seen = processed[player]
	if seen and seen[requestId] then
		return seen[requestId] == "ok", "replay:" .. seen[requestId]
	end
	local recipe = recipes[recipeId]
	if not recipe then
		return false, "unknown-recipe"
	end
	if recipe.StationId then
		local canUse = c.CanUseStation
		if not canUse or not canUse(player, recipe.StationId) then
			return false, "station-too-far"
		end
	end
	if recipe.MinLevel then
		local getLevel = c.GetLevel
		if not getLevel or getLevel(player) < recipe.MinLevel then
			return false, "level-too-low"
		end
	end
	for _, input in recipe.Inputs do
		if c.CountItem(player, input.ItemId) < input.Count then
			return false, "missing-inputs"
		end
	end
	local canAdd, canAddWhy = c.CanAdd(player, recipe.Output.ItemId, recipe.Output.Count)
	if not canAdd then
		return false, "no-capacity:" .. canAddWhy
	end
	-- Point of no return: remove inputs, refunding on any failure
	-- that is not a disclosed ConsumeOnFail roll.
	local removed: { ItemAmount } = {}
	for _, input in recipe.Inputs do
		local ok = c.RemoveItem(player, input.ItemId, input.Count)
		if not ok then
			for _, done in removed do
				c.AddItem(player, done.ItemId, done.Count)
			end
			return false, "remove-failed"
		end
		table.insert(removed, input)
	end
	local chance = recipe.SuccessChance or 1
	local roll = if c.NextRandom then c.NextRandom() else math.random()
	local success = roll < chance
	if not success then
		if recipe.ConsumeOnFail ~= true then
			for _, done in removed do
				c.AddItem(player, done.ItemId, done.Count)
			end
		end
		remember(player, requestId, "roll-failed")
		if c.OnCrafted then
			c.OnCrafted(player, recipeId, false)
		end
		sync(player)
		return false, "roll-failed"
	end
	local added, addWhy = c.AddItem(player, recipe.Output.ItemId, recipe.Output.Count)
	if not added then
		for _, done in removed do
			c.AddItem(player, done.ItemId, done.Count)
		end
		return false, "grant-failed:" .. addWhy
	end
	remember(player, requestId, "ok")
	if c.OnCrafted then
		c.OnCrafted(player, recipeId, true)
	end
	sync(player)
	return true, "ok"
end

function CraftingService.Sync(player: Player)
	sync(player)
end

function CraftingService.Init(initConfig: Config)
	assert(config == nil, "CraftingService.Init called twice")
	config = initConfig
	Players.PlayerRemoving:Connect(function(player)
		processed[player] = nil
		processedOrder[player] = nil
		lastCraftAt[player] = nil
	end)
	if initConfig.CreateRemotes ~= false then
		local request = Instance.new("RemoteEvent")
		request.Name = "CraftRequest"
		request.Parent = ReplicatedStorage
		local syncEvent = Instance.new("RemoteEvent")
		syncEvent.Name = "CraftSync"
		syncEvent.Parent = ReplicatedStorage
		syncRemote = syncEvent
		request.OnServerEvent:Connect(function(player, recipeId, requestId)
			local now = os.clock()
			local rateOk = now - (lastCraftAt[player] or 0) >= CRAFT_COOLDOWN
			if not rateOk then
				return
			end
			lastCraftAt[player] = now
			CraftingService.Craft(player, recipeId, requestId)
		end)
	end
end

return CraftingService
