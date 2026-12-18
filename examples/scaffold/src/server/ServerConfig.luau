--!strict
--[[
	ServerConfig.luau — SERVER-ONLY catalogs and tunables.

	Lives in ServerScriptService, so nothing here replicates. Prices,
	damage, cooldowns, rewards and settings clamps exist only in this
	file (plus the display copies the server itself sends down in
	PlayerStateSync for shop rendering). Edit game balance HERE; the
	bootstrap (Main.server.luau) registers these tables into the services
	at boot and asserts on malformed entries before any player joins.

	Robux ids: DeveloperProductId / GamepassId of 0 mean "not created
	yet" — the bootstrap skips registering them and the shop simply does
	not list them. Create the products in Creator Dashboard, paste the
	real ids, and they appear. Never invent ids: a wrong id prompts a
	purchase for someone else's product or eats Robux (ShopService
	returns NotProcessedYet for unregistered products by design).
]]

local ServerConfig = {}

ServerConfig.Data = {
	StoreName = "PlayerData_v1", -- never rename after launch
	SchemaVersion = 4,
	AutosaveInterval = 120,
	Template = {
		Coins = 250,
		Level = 1,
		Xp = 0,
		Rating = 1000, -- matchmaking MMR, server-only meaning
		Inventory = {}, -- InventoryService.Serialize() shape
		Settings = {}, -- sanitized by GameService against SettingsRules
		Perks = {}, -- perkId -> true (gamepasses), granted idempotently
		ProcessedGrants = {}, -- grantId list, dedupes Robux/coin grants
		StarterGranted = false,
		Wins = 0,
		Kills = 0,
		Quests = {}, -- QuestService.Serialize() shape
	},
	-- Migrations run in order on old saves; pure, total, never yield.
	Migrations = {
		[2] = function(data: { [string]: any })
			data.Rating = data.Rating or 1000
			data.Perks = data.Perks or {}
		end,
		[3] = function(data: { [string]: any })
			data.ProcessedGrants = data.ProcessedGrants or {}
			data.Wins = data.Wins or 0
			data.Kills = data.Kills or 0
		end,
		[4] = function(data: { [string]: any })
			data.Quests = data.Quests or {}
		end,
	} :: { [number]: (data: { [string]: any }) -> () },
}

-- Inventory registry (InventoryService.RegisterItem). Unique weapons are
-- instances with uids; potions/materials stack.
ServerConfig.Items = {
	IronSword = { Name = "Iron Sword", MaxStack = 1, Weight = 4, EquipSlot = "Weapon", Unique = true },
	FlameKatana = { Name = "Flame Katana", MaxStack = 1, Weight = 4, EquipSlot = "Weapon", Unique = true },
	StormBlade = { Name = "Storm Blade", MaxStack = 1, Weight = 5, EquipSlot = "Weapon", Unique = true },
	HealthPotion = { Name = "Health Potion", MaxStack = 20, Weight = 0.5, Usable = true, Tradable = true },
	EnergyPotion = { Name = "Energy Potion", MaxStack = 20, Weight = 0.5, Usable = true, Tradable = true },
	SlimeGel = { Name = "Slime Gel", MaxStack = 99, Weight = 0.1, Tradable = true },
}

-- Combat weapons (CombatService.RegisterWeapon). Key = itemId, so
-- IsEquipped(player, "Weapon", weaponId) lines up with the inventory.
ServerConfig.Weapons = {
	IronSword = {
		Damage = 18, Range = 7, ArcDegrees = 100, Cooldown = 0.45,
		StaminaCost = 12, MaxTargets = 3, Knockback = 14,
		FalloffStart = 4, FalloffMinMultiplier = 0.6,
		CritChance = 0.1, CritMultiplier = 1.5,
	},
	FlameKatana = {
		Damage = 30, Range = 7.5, ArcDegrees = 110, Cooldown = 0.38,
		StaminaCost = 14, MaxTargets = 3, Knockback = 16,
		FalloffStart = 4.5, FalloffMinMultiplier = 0.65,
		CritChance = 0.2, CritMultiplier = 1.6,
	},
	StormBlade = {
		Damage = 44, Range = 8, ArcDegrees = 120, Cooldown = 0.5,
		StaminaCost = 18, MaxTargets = 4, Knockback = 22,
		FalloffStart = 5, FalloffMinMultiplier = 0.7,
		CritChance = 0.25, CritMultiplier = 1.8,
	},
}

-- Abilities (AbilityService.RegisterAbility). Slash is absent on
-- purpose: it is the CombatService swing, not an ability.
ServerConfig.Abilities = {
	Dash = { Kind = "Dash", Cooldown = 3, EnergyCost = 20, Power = 55, UnlockLevel = 1 },
	Nova = { Kind = "Nova", Cooldown = 8, EnergyCost = 40, Power = 26, Radius = 12, MaxTargets = 6, UnlockLevel = 3 },
	Heal = { Kind = "Heal", Cooldown = 15, EnergyCost = 50, Power = 45, UnlockLevel = 5 },
}

-- Shop coin catalog (ShopService.RegisterCoinItem). shopId is what the
-- client sends; Price exists only here. Display fields are copied into
-- the PlayerStateSync shop entries by the server at join.
ServerConfig.CoinShop = {
	{ ShopId = "BuyHealthPotion", Price = 50, ItemId = "HealthPotion", Count = 1, Category = "Consumables" },
	{ ShopId = "BuyHealthPotion5", Price = 225, ItemId = "HealthPotion", Count = 5, Category = "Consumables", Tag = "Popular" },
	{ ShopId = "BuyEnergyPotion", Price = 75, ItemId = "EnergyPotion", Count = 1, Category = "Consumables" },
	{ ShopId = "BuyFlameKatana", Price = 2500, ItemId = "FlameKatana", Count = 1, Category = "Weapons" },
	{ ShopId = "BuyStormBlade", Price = 9000, ItemId = "StormBlade", Count = 1, Category = "Weapons" },
}

-- Robux catalog. Id 0 = not created yet, skipped at boot (see header).
ServerConfig.DeveloperProducts = {
	{ ProductId = 0, ItemId = nil, Coins = 500, Name = "500 Coins", Category = "Coins" },
	{ ProductId = 0, ItemId = nil, Coins = 3000, Name = "3,000 Coins", Category = "Coins", Tag = "Popular" },
}

ServerConfig.Gamepasses = {
	{ GamepassId = 0, PerkId = "VIP", Name = "VIP", Category = "Passes" },
}

ServerConfig.Match = {
	MinPlayers = 2,
	MaxPlayers = 8,
	TeamCount = 2,
	CountdownSeconds = 10,
	RoundSeconds = 300,
	IntermissionSeconds = 8,
	TeleportPlaceId = nil, -- set for lobby->match-place mode (see MatchmakingService header)
}

ServerConfig.Rewards = {
	KillCoins = 25,
	KillXp = 30,
	KillEnergy = 15,
	WinCoins = 300,
	WinXp = 200,
	LoseCoins = 80,
	LoseXp = 60,
	-- XP to go from level L to L+1. Level curve lives server-side so a
	-- client can never talk itself into a level.
	XpForLevel = function(level: number): number
		return 100 + (level - 1) * 75
	end,
	MaxLevel = 50,
}

-- Consumable effects, applied by GameService.OnUseItem on the server.
ServerConfig.Consumables = {
	HealthPotion = { Heal = 50 },
	EnergyPotion = { Energy = 60 },
}

ServerConfig.StarterKit = {
	{ ItemId = "IronSword", Count = 1, Equip = true },
	{ ItemId = "HealthPotion", Count = 3, Equip = false },
}

-- Settings whitelist + clamps. The client sends (key, value) intent;
-- GameService rejects unknown keys and clamps numbers to these ranges
-- before anything touches the profile. Comfort only: nothing here may
-- change gameplay power (no damage/FOV-advantage settings).
ServerConfig.SettingsRules = {
	MusicEnabled = { Kind = "boolean" },
	SfxEnabled = { Kind = "boolean" },
	ScreenShake = { Kind = "boolean" },
	DamageNumbers = { Kind = "boolean" },
	AutoLockOn = { Kind = "boolean" },
	MusicVolume = { Kind = "number", Min = 0, Max = 1 },
	SfxVolume = { Kind = "number", Min = 0, Max = 1 },
	CameraSensitivity = { Kind = "number", Min = 0.3, Max = 2.5 },
	UiScale = { Kind = "number", Min = 0.8, Max = 1.25 },
	Quality = { Kind = "enum", Options = { Low = true, Auto = true, High = true } },
}

-- Quests (QuestService.RegisterQuest). Progress is recorded from
-- server events only (Kill/Win/PlayRound); rewards are server truth.
ServerConfig.Quests = {
	FirstBlood = { Title = "First Blood", ObjectiveKind = "Kill", Target = 5, Reward = { Coins = 200, Xp = 100 }, Repeatable = "Once" },
	Champion = { Title = "Champion", ObjectiveKind = "Win", Target = 3, Reward = { Coins = 500, Xp = 250, ItemId = "HealthPotion", Count = 2 }, Repeatable = "Once", PrereqQuestId = "FirstBlood" },
	DailyBrawler = { Title = "Daily Brawler", ObjectiveKind = "PlayRound", Target = 3, Reward = { Coins = 150, Xp = 75 }, Repeatable = "Daily" },
}

-- Trading (TradeService). Unique weapons are NOT tradable in v1
-- (uid-preserving transfer is a separate contract); stackables with
-- Tradable = true plus coins are.
ServerConfig.Trade = { MaxDistance = 24, MaxCurrencyPerOffer = 100000 }

-- Anti-exploit movement scoring (AntiExploitService). Flag-only by
-- default: OnFlag logs; a human decides. SpeedCap is server-known
-- (base WalkSpeed; add buff bonuses here when you add speed buffs).
ServerConfig.AntiExploit = { SpeedCap = 16, FlagScore = 10, CorrectPosition = false }

return ServerConfig
