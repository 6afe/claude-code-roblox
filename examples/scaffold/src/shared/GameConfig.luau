--!strict
--[[
	GameConfig.luau — SHARED display/config data (ReplicatedStorage/Shared).

	Everything in here replicates to every client, so the rule is absolute:
	no prices that decide a charge, no damage numbers, no anti-cheat
	thresholds, no secrets. The server catalog (ServerConfig.luau, never
	replicated) is the only truth for prices/damage/cooldowns; this file
	holds what the client needs to RENDER: names, icons, rarity, ability
	labels, keybinds, and display copies of cooldown/cost so the hotbar
	can dim slots. If a display value here disagrees with the server, the
	server wins and its reply (AbilityState / ShopBuyResult) corrects the
	UI. An exploiter editing this table on their client changes only what
	their own screen shows.
]]

export type ItemDisplay = {
	Name: string,
	Icon: string, -- "" renders a name initial in the inventory grid
	Rarity: string, -- Common | Rare | Epic | Legendary | Mythic
	Category: string, -- Weapon | Armor | Consumable | Material
	Description: string,
	Stats: { string },
}

export type AbilityDisplay = {
	Id: string,
	Name: string,
	Icon: string,
	Key: Enum.KeyCode,
	Cost: number, -- display copy; server AbilityService owns the real cost
	Cooldown: number, -- display copy; server owns the real cooldown
	UnlockLevel: number,
}

local GameConfig = {}

GameConfig.GameName = "Anime Battlegrounds"

-- Energy is display-derived between server replies: the client counts up
-- from the last server-sent value at this rate so the bar moves smoothly.
-- It is never sent back; the server recomputes from its own timestamps.
GameConfig.Energy = {
	Max = 100,
	RegenPerSecond = 10,
}

-- Hotbar order. "Slash" is not an AbilityService ability: it fires the
-- CombatSwing intent with the equipped weapon (server hitbox decides).
-- Dash/Nova/Heal go through AbilityService (server cooldown + energy).
GameConfig.Abilities = {
	{ Id = "Slash", Name = "Slash", Icon = "", Key = Enum.KeyCode.One, Cost = 0, Cooldown = 0.45, UnlockLevel = 1 },
	{ Id = "Dash", Name = "Dash", Icon = "", Key = Enum.KeyCode.Q, Cost = 20, Cooldown = 3, UnlockLevel = 1 },
	{ Id = "Nova", Name = "Nova", Icon = "", Key = Enum.KeyCode.E, Cost = 40, Cooldown = 8, UnlockLevel = 3 },
	{ Id = "Heal", Name = "Heal", Icon = "", Key = Enum.KeyCode.R, Cost = 50, Cooldown = 15, UnlockLevel = 5 },
} :: { AbilityDisplay }

GameConfig.ItemDisplay = {
	IronSword = {
		Name = "Iron Sword",
		Icon = "",
		Rarity = "Common",
		Category = "Weapon",
		Description = "A dependable starter blade.",
		Stats = { "Damage 18", "Range 7" },
	},
	FlameKatana = {
		Name = "Flame Katana",
		Icon = "",
		Rarity = "Epic",
		Category = "Weapon",
		Description = "Forged in a dragon's breath. Burns bright, swings fast.",
		Stats = { "Damage 30", "Range 7.5", "Crit 20%" },
	},
	StormBlade = {
		Name = "Storm Blade",
		Icon = "",
		Rarity = "Legendary",
		Category = "Weapon",
		Description = "It hums before thunder does.",
		Stats = { "Damage 44", "Range 8", "Crit 25%" },
	},
	HealthPotion = {
		Name = "Health Potion",
		Icon = "",
		Rarity = "Common",
		Category = "Consumable",
		Description = "Restores 50 health. Server applies the heal.",
		Stats = { "Heal 50" },
	},
	EnergyPotion = {
		Name = "Energy Potion",
		Icon = "",
		Rarity = "Rare",
		Category = "Consumable",
		Description = "Restores 60 energy instantly.",
		Stats = { "Energy +60" },
	},
	SlimeGel = {
		Name = "Slime Gel",
		Icon = "",
		Rarity = "Common",
		Category = "Material",
		Description = "Crafting material dropped in the arena.",
		Stats = {},
	},
} :: { [string]: ItemDisplay }

-- Fallback so an item added server-side before its display entry exists
-- still renders (ugly but visible) instead of breaking the grid.
function GameConfig.DisplayFor(itemId: string): ItemDisplay
	local display = GameConfig.ItemDisplay[itemId]
	if display then
		return display
	end
	return {
		Name = itemId,
		Icon = "",
		Rarity = "Common",
		Category = "Material",
		Description = "",
		Stats = {},
	}
end

function GameConfig.AbilityFor(abilityId: string): AbilityDisplay?
	for _, ability in GameConfig.Abilities do
		if ability.Id == abilityId then
			return ability
		end
	end
	return nil
end

return GameConfig
