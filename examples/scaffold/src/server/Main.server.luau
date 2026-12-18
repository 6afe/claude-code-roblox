--!strict
--[[
	Main.server.luau — THE server bootstrap. One script, one boot order.

	Boot sequence (order is load-bearing, do not shuffle casually):
	1. Require every service. Services never require each other;
	   dependencies are injected as callbacks below, so the whole
	   dependency graph is readable in this one file.
	2. Init Inventory/Combat/Ability/Shop/Matchmaking/GameService.
	   Each Init creates its own remotes under ReplicatedStorage/Remotes
	   and asserts on double-init or bad config — fail loud at boot.
	3. Register catalogs from ServerConfig (items, weapons, abilities,
	   shop). Pure data; asserts catch malformed balance entries here,
	   not mid-match. Robux ids of 0 are skipped with a warning.
	4. Register DataService.OnLoaded, THEN DataService.Init last:
	   Init immediately starts loading profiles for present players,
	   and OnLoaded hands each profile to GameService, which needs
	   every other service already alive. Data first in importance,
	   last in Init order — that is the trick this file exists to teach.

	ProcessReceipt has exactly one owner: ShopService.Init assigns it.
	If you add another system that touches MarketplaceService receipts,
	route it through ShopService or you will silently eat purchases.
]]

local ServerScriptService = game:GetService("ServerScriptService")
local Services = ServerScriptService:WaitForChild("Services")

local ServerConfig = require(ServerScriptService:WaitForChild("ServerConfig"))
local DataService = require(Services:WaitForChild("DataService"))
local InventoryService = require(Services:WaitForChild("InventoryService"))
local CombatService = require(Services:WaitForChild("CombatService"))
local AbilityService = require(Services:WaitForChild("AbilityService"))
local ShopService = require(Services:WaitForChild("ShopService"))
local MatchmakingService = require(Services:WaitForChild("MatchmakingService"))
local TradeService = require(Services:WaitForChild("TradeService"))
local QuestService = require(Services:WaitForChild("QuestService"))
local AntiExploitService = require(Services:WaitForChild("AntiExploitService"))
local GameService = require(Services:WaitForChild("GameService"))

local bootStartedAt = os.clock()
local function bootStep(label: string)
	print(string.format("[boot] %-28s %.3fs", label, os.clock() - bootStartedAt))
end

-- 2. Init in dependency order. GameService is referenced by callbacks
-- before its own Init runs; that is safe because callbacks only fire
-- after boot (player actions), and GameService.Init asserts its deps.
InventoryService.Init({
	MaxSlots = 40,
	MaxWeight = 100,
	OnChanged = function(player: Player)
		GameService.OnInventoryChanged(player)
	end,
	OnUse = function(player: Player, itemId: string): boolean
		return GameService.OnUseItem(player, itemId)
	end,
	OnDrop = function(player: Player, itemId: string, count: number)
		GameService.OnDropItem(player, itemId, count)
	end,
})
bootStep("InventoryService.Init")

CombatService.Init({
	IsEquipped = function(player: Player, weaponId: string): boolean
		return InventoryService.IsEquipped(player, "Weapon", weaponId)
	end,
	CanDamage = function(attacker: Player, victim: Humanoid): boolean
		return not GameService.SameTeam(attacker, victim)
	end,
	OnHit = function(attacker: Player, victim: Humanoid, damage: number, killed: boolean, weaponId: string)
		GameService.OnCombatHit(attacker, victim, damage, killed, weaponId)
	end,
	MaxStamina = 100,
	StaminaRegenPerSecond = 18,
})
bootStep("CombatService.Init")

AbilityService.Init({
	GetLevel = function(player: Player): number
		local profile = DataService.Get(player)
		return if profile then profile.Data.Level else 1
	end,
	CanDamage = function(attacker: Player, victim: Humanoid): boolean
		return not GameService.SameTeam(attacker, victim)
	end,
	OnHit = function(attacker: Player, victim: Humanoid, damage: number, killed: boolean, abilityId: string)
		GameService.OnCombatHit(attacker, victim, damage, killed, abilityId)
	end,
	MaxEnergy = 100,
	EnergyRegenPerSecond = 10,
})
bootStep("AbilityService.Init")

ShopService.Init({
	CurrencyName = "Coins",
	GetBalance = function(player: Player): number
		return GameService.GetBalance(player)
	end,
	AddBalance = function(player: Player, delta: number)
		GameService.AddBalance(player, delta)
	end,
	GrantItem = function(player: Player, itemId: string, count: number, grantId: string): (boolean, string)
		return GameService.GrantItem(player, itemId, count, grantId)
	end,
	GrantPerk = function(player: Player, perkId: string)
		GameService.GrantPerk(player, perkId)
	end,
	OnAudit = function(event: any)
		print(string.format("[shop] %s %s %s", event.Kind, event.PlayerName, event.Detail))
	end,
})
bootStep("ShopService.Init (ProcessReceipt owner)")

MatchmakingService.Init({
	MinPlayers = ServerConfig.Match.MinPlayers,
	MaxPlayers = ServerConfig.Match.MaxPlayers,
	TeamCount = ServerConfig.Match.TeamCount,
	CountdownSeconds = ServerConfig.Match.CountdownSeconds,
	RoundSeconds = ServerConfig.Match.RoundSeconds,
	IntermissionSeconds = ServerConfig.Match.IntermissionSeconds,
	TeleportPlaceId = ServerConfig.Match.TeleportPlaceId,
	GetRating = function(player: Player): number
		local profile = DataService.Get(player)
		return if profile then profile.Data.Rating else 1000
	end,
	OnRoundStart = function(match: any)
		GameService.OnRoundStart(match)
	end,
	OnRoundEnd = function(match: any, winnerTeam: number?)
		GameService.OnRoundEnd(match, winnerTeam)
	end,
	CheckWin = function(match: any): number?
		return GameService.CheckWin(match)
	end,
})
bootStep("MatchmakingService.Init")

AntiExploitService.Init({
	GetSpeedCap = function(_player: Player): number
		return ServerConfig.AntiExploit.SpeedCap
	end,
	FlagScore = ServerConfig.AntiExploit.FlagScore,
	CorrectPosition = ServerConfig.AntiExploit.CorrectPosition,
	OnFlag = function(player: Player, kind: string, score: number, detail: string)
		-- Flag-only: log for a human. Never auto-ban from a score.
		warn(string.format("[antiexploit] %s kind=%s score=%.1f %s", player.Name, kind, score, detail))
	end,
})
bootStep("AntiExploitService.Init")

QuestService.Init({
	GrantReward = function(player: Player, questId: string, reward: any, claimId: string): (boolean, string)
		return GameService.GrantQuestReward(player, questId, reward, claimId)
	end,
	OnChanged = function(player: Player)
		GameService.PersistQuests(player)
	end,
})
bootStep("QuestService.Init")

TradeService.Init({
	HasAsset = function(player: Player, asset: any): boolean
		return GameService.TradeHasAsset(player, asset)
	end,
	TakeAsset = function(player: Player, asset: any): (boolean, string)
		return GameService.TradeTakeAsset(player, asset)
	end,
	GiveAsset = function(player: Player, asset: any): (boolean, string)
		return GameService.TradeGiveAsset(player, asset)
	end,
	CanReceive = function(player: Player, assets: { any }): (boolean, string)
		return GameService.TradeCanReceive(player, assets)
	end,
	IsTradable = function(itemId: string): boolean
		local def = ServerConfig.Items[itemId]
		return def ~= nil and def.Tradable == true
	end,
	OnCommitted = function(a: Player, b: Player, tradeId: string)
		GameService.OnTradeCommitted(a, b, tradeId)
	end,
	OnAudit = function(event: any)
		print(string.format("[trade] %s %s %s", event.Kind, event.TradeId, event.Detail))
	end,
	MaxDistance = ServerConfig.Trade.MaxDistance,
	MaxCurrencyPerOffer = ServerConfig.Trade.MaxCurrencyPerOffer,
})
bootStep("TradeService.Init")

GameService.Init({
	DataService = DataService,
	InventoryService = InventoryService,
	ShopService = ShopService,
	AbilityService = AbilityService,
	QuestService = QuestService,
	TradeService = TradeService,
	AntiExploitService = AntiExploitService,
})
bootStep("GameService.Init")

-- 3. Catalogs. Every id referenced by another catalog is cross-checked
-- here so a typo fails boot instead of failing a player's purchase.
for itemId, def in ServerConfig.Items do
	InventoryService.RegisterItem(itemId, def)
end
for weaponId, def in ServerConfig.Weapons do
	assert(ServerConfig.Items[weaponId], "weapon " .. weaponId .. " has no inventory item")
	CombatService.RegisterWeapon(weaponId, def)
end
for abilityId, def in ServerConfig.Abilities do
	AbilityService.RegisterAbility(abilityId, def)
end
for _, item in ServerConfig.CoinShop do
	assert(ServerConfig.Items[item.ItemId], "shop item " .. item.ShopId .. " grants unknown item " .. item.ItemId)
	ShopService.RegisterCoinItem(item.ShopId, { Price = item.Price, ItemId = item.ItemId, Count = item.Count })
end
for _, product in ServerConfig.DeveloperProducts do
	if product.ProductId > 0 then
		ShopService.RegisterDeveloperProduct(product.ProductId, { ItemId = product.ItemId, Coins = product.Coins })
	else
		warn("[boot] Developer product '" .. product.Name .. "' has id 0 — skipped. Create it in Creator Dashboard and set the id in ServerConfig.")
	end
end
for _, pass in ServerConfig.Gamepasses do
	if pass.GamepassId > 0 then
		ShopService.RegisterGamepass(pass.GamepassId, { PerkId = pass.PerkId })
	else
		warn("[boot] Gamepass '" .. pass.Name .. "' has id 0 — skipped. Create it in Creator Dashboard and set the id in ServerConfig.")
	end
end
for questId, def in ServerConfig.Quests do
	if def.Reward.ItemId then
		assert(ServerConfig.Items[def.Reward.ItemId], "quest " .. questId .. " rewards unknown item")
	end
	if def.PrereqQuestId then
		assert(ServerConfig.Quests[def.PrereqQuestId], "quest " .. questId .. " has unknown prereq")
	end
	QuestService.RegisterQuest(questId, def)
end
for _, grant in ServerConfig.StarterKit do
	assert(ServerConfig.Items[grant.ItemId], "starter kit grants unknown item " .. grant.ItemId)
end
bootStep("catalogs registered")

-- 4. Data last (see header). OnLoaded must be registered first.
-- Gameplay starts only once Player.Presence is Connected: on mobile
-- free-to-play, PlayerAdded can fire well before a pre-roll ad ends.
-- Data loading itself may start early; handing the profile to gameplay
-- (starter kit, spawn, quests) waits. Test: Player Emulator > Show Preroll Ad.
local function whenConnected(player: Player, fn: () -> ())
	local connected = Enum.PlayerPresence.Connected
	if player.Presence == connected then
		fn()
		return
	end
	local conn: RBXScriptConnection? = nil
	conn = player:GetPropertyChangedSignal("Presence"):Connect(function()
		if player.Presence == connected then
			if conn then
				conn:Disconnect()
			end
			if player.Parent then
				fn()
			end
		end
	end)
end
DataService.OnLoaded(function(player: Player, profile: any)
	whenConnected(player, function()
		GameService.OnProfileLoaded(player, profile)
	end)
end)
DataService.Init({
	StoreName = ServerConfig.Data.StoreName,
	Template = ServerConfig.Data.Template,
	SchemaVersion = ServerConfig.Data.SchemaVersion,
	Migrations = ServerConfig.Data.Migrations,
	AutosaveInterval = ServerConfig.Data.AutosaveInterval,
	OnLockLost = function(player: Player)
		player:Kick("Your session moved to another server. Please rejoin.")
	end,
})
bootStep("DataService.Init — players may load")
print("[boot] anime battlegrounds server ready")
