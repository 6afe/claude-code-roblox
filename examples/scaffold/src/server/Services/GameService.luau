--!strict
--[[
	GameService.luau — the glue that turns five services + a UI system
	into one game. Server-only (ServerScriptService/Services/).

	What lives here (and only here):
	- Profile <-> live-state translation: InventoryService.Serialize()
	  is written back into profile.Data on every change (debounced), so
	  DataService autosave/BindToClose always persists current items.
	  Coins/level/settings live directly in profile.Data — one owner.
	- PlayerStateSync: the one server->client snapshot the UI renders
	  (coins, level, xp, settings, shop display entries, energy).
	  Sent on load and on change, to the owner only, coalesced.
	- SettingsRequest validation: whitelist + clamp from ServerConfig
	  before anything enters the profile. Unknown keys are dropped.
	- Idempotent GrantItem/GrantPerk for ShopService: grantIds are
	  recorded in the profile (capped list) so a retried Robux receipt
	  or double-clicked coin purchase grants exactly once, even across
	  servers — the profile is session-locked, so the check is atomic
	  enough for this layer (see ShopService header for the ordering).
	- XP/level curve, kill/win rewards, leaderstats.
	- Round flow hooks for MatchmakingService: team spawn teleport,
	  win check, rewards, return to lobby. Spawn pads are created if
	  the place does not have them yet, so an empty baseplate is
	  playable; replace Workspace/LobbySpawn + Workspace/ArenaSpawns
	  with your real map geometry and this code uses yours.
	- Consumable use + dropped-item world pickups (capped, expiring).

	Dependencies arrive injected from Main.server.luau	Trust model: this glue only moves server state between services;
	client intent arrives via the owning services' validated remotes.

	Dependencies arrive injected from Main.server.luau (services never
	require each other). Types are `any` at this seam on purpose: the
	services' own exported types guard their internals; the bootstrap
	is the one place that knows every concrete module.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Debris = game:GetService("Debris")

local ServerConfig = require(script.Parent.Parent.ServerConfig)

export type Deps = {
	DataService: any,
	InventoryService: any,
	ShopService: any,
	AbilityService: any,
	QuestService: any,
	TradeService: any,
	AntiExploitService: any,
}

local GameService = {}

local deps: Deps? = nil
local syncRemote: RemoteEvent? = nil
local noticeRemote: RemoteEvent? = nil
local syncQueued: { [Player]: boolean } = {}
local persistQueued: { [Player]: boolean } = {}
local settingsBurst: { [Player]: { At: number, Count: number } } = {}
local pendingPerks: { [Player]: { string } } = {}
local droppedCount = 0
local deathConnections: { [Player]: RBXScriptConnection } = {}
local MAX_DROPPED_ITEMS = 40
local MAX_PROCESSED_GRANTS = 200

local function d(): Deps
	assert(deps, "GameService.Init() must be called first")
	return deps :: Deps
end

local function profileOf(player: Player): any
	return d().DataService.Get(player)
end

-- ---------------------------------------------------------------------------
-- World scaffolding: lobby + arena spawn pads if the place lacks them.
-- Real maps replace these; the names are the contract.
-- ---------------------------------------------------------------------------

local function makePad(name: string, position: Vector3, color: Color3, parent: Instance): BasePart
	local pad = Instance.new("Part")
	pad.Name = name
	pad.Anchored = true
	pad.Size = Vector3.new(10, 1, 10)
	pad.Position = position
	pad.Color = color
	pad.Material = Enum.Material.SmoothPlastic
	pad.TopSurface = Enum.SurfaceType.Smooth
	pad.Parent = parent
	return pad
end

function GameService.EnsureWorld()
	if not workspace:FindFirstChild("LobbySpawn") then
		makePad("LobbySpawn", Vector3.new(0, 1, 0), Color3.fromRGB(56, 199, 255), workspace)
		warn("[GameService] No Workspace/LobbySpawn found — created a placeholder pad. Build your lobby and name its spawn LobbySpawn.")
	end
	local arena = workspace:FindFirstChild("ArenaSpawns")
	if not arena then
		arena = Instance.new("Folder")
		arena.Name = "ArenaSpawns"
		arena.Parent = workspace
		makePad("Team1", Vector3.new(-60, 1, 0), Color3.fromRGB(74, 222, 128), arena)
		makePad("Team2", Vector3.new(60, 1, 0), Color3.fromRGB(255, 84, 96), arena)
		warn("[GameService] No Workspace/ArenaSpawns found — created placeholder Team1/Team2 pads 120 studs apart.")
	end
end

local function spawnCFrame(name: string, index: number): CFrame
	local pad: Instance? = nil
	if name == "LobbySpawn" then
		pad = workspace:FindFirstChild("LobbySpawn")
	else
		local arena = workspace:FindFirstChild("ArenaSpawns")
		pad = if arena then arena:FindFirstChild(name) else nil
	end
	if pad and pad:IsA("BasePart") then
		-- Spread teammates in a small grid so they do not stack-physics.
		local offset = Vector3.new((index % 4) * 3 - 4.5, 4, math.floor(index / 4) * 3 - 1.5)
		return CFrame.new(pad.Position + offset, pad.Position + Vector3.new(0, 4, -10))
	end
	return CFrame.new(0, 10, 0)
end

local function teleport(player: Player, target: CFrame)
	-- Server-caused jump: exempt from movement scoring or every
	-- round spawn looks like a teleport exploit.
	d().AntiExploitService.Exempt(player, 2)
	local character = player.Character
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	if root and root:IsA("BasePart") then
		root.CFrame = target
		root.AssemblyLinearVelocity = Vector3.zero
	end
end

-- ---------------------------------------------------------------------------
-- Notices + state sync (owner-only, coalesced to one send per frame)
-- ---------------------------------------------------------------------------

function GameService.Notice(player: Player, kind: string, title: string, body: string?)
	if noticeRemote and player.Parent == Players then
		noticeRemote:FireClient(player, { Kind = kind, Title = title, Body = body })
	end
end

local function shopDisplayEntries(player: Player): { any }
	local profile = profileOf(player)
	local entries: { any } = {}
	for _, item in ServerConfig.CoinShop do
		table.insert(entries, {
			Id = item.ShopId,
			ShopId = item.ShopId,
			Kind = "coin",
			Name = item.ItemId .. if item.Count > 1 then " x" .. item.Count else "",
			Icon = "",
			Price = item.Price, -- display copy; server catalog decides the charge
			Currency = "Coins",
			Category = item.Category,
			Tag = item.Tag,
		})
	end
	for _, product in ServerConfig.DeveloperProducts do
		if product.ProductId > 0 then
			table.insert(entries, {
				Id = "product:" .. product.ProductId,
				Kind = "product",
				ProductId = product.ProductId,
				Name = product.Name,
				Icon = "",
				Price = 0, -- real Robux price is shown by Roblox's own prompt
				Currency = "Robux",
				Category = product.Category,
				Tag = product.Tag,
			})
		end
	end
	for _, pass in ServerConfig.Gamepasses do
		if pass.GamepassId > 0 then
			table.insert(entries, {
				Id = "gamepass:" .. pass.GamepassId,
				Kind = "gamepass",
				GamepassId = pass.GamepassId,
				Name = pass.Name,
				Icon = "",
				Price = 0,
				Currency = "Robux",
				Category = pass.Category,
				Owned = profile ~= nil and profile.Data.Perks[pass.PerkId] == true,
			})
		end
	end
	return entries
end

function GameService.SyncPlayer(player: Player)
	if syncQueued[player] then
		return
	end
	syncQueued[player] = true
	task.defer(function()
		syncQueued[player] = nil
		local profile = profileOf(player)
		if not profile or not syncRemote or player.Parent ~= Players then
			return
		end
		local data = profile.Data
		local energy, maxEnergy = d().AbilityService.GetEnergy(player)
		syncRemote:FireClient(player, {
			Coins = data.Coins,
			Level = data.Level,
			Xp = data.Xp,
			XpNext = ServerConfig.Rewards.XpForLevel(data.Level),
			Settings = data.Settings,
			ShopEntries = shopDisplayEntries(player),
			Energy = energy,
			MaxEnergy = maxEnergy,
			Wins = data.Wins,
			Kills = data.Kills,
		})
	end)
end

-- ---------------------------------------------------------------------------
-- Economy / progression. All mutations go through here so leaderstats,
-- sync and persistence can never disagree about the balance.
-- ---------------------------------------------------------------------------

local function updateLeaderstats(player: Player)
	local profile = profileOf(player)
	local stats = player:FindFirstChild("leaderstats")
	if not profile or not stats then
		return
	end
	local coins = stats:FindFirstChild("Coins")
	local level = stats:FindFirstChild("Level")
	if coins and coins:IsA("IntValue") then
		coins.Value = profile.Data.Coins
	end
	if level and level:IsA("IntValue") then
		level.Value = profile.Data.Level
	end
end

function GameService.GetBalance(player: Player): number
	local profile = profileOf(player)
	if not profile then
		error("profile_not_loaded") -- ShopService pcalls this and rejects cleanly
	end
	return profile.Data.Coins
end

function GameService.AddBalance(player: Player, delta: number)
	local profile = profileOf(player)
	if not profile then
		-- Shop charges are safe: GetBalance errors first, so a charge
		-- never reaches here without a profile. Rewards for a player
		-- whose profile failed to load are dropped with a warning
		-- instead of crashing the round-end loop for everyone.
		warn("[GameService] AddBalance dropped, no profile for " .. player.Name)
		return
	end
	profile.Data.Coins = math.max(0, profile.Data.Coins + delta)
	updateLeaderstats(player)
	GameService.SyncPlayer(player)
end

function GameService.AddXp(player: Player, amount: number)
	local profile = profileOf(player)
	if not profile or amount <= 0 then
		return
	end
	local data = profile.Data
	data.Xp += amount
	while data.Level < ServerConfig.Rewards.MaxLevel and data.Xp >= ServerConfig.Rewards.XpForLevel(data.Level) do
		data.Xp -= ServerConfig.Rewards.XpForLevel(data.Level)
		data.Level += 1
		GameService.Notice(player, "Reward", "Level up!", "You reached level " .. data.Level)
	end
	updateLeaderstats(player)
	GameService.SyncPlayer(player)
end

-- Idempotent grant for ShopService (coin + Robux paths). The grantId is
-- recorded in the profile only AFTER the item lands; a retry with the
-- same grantId is a no-op success. If the inventory is full the grant
-- fails WITHOUT recording, so ShopService refunds / Roblox retries.
function GameService.GrantItem(player: Player, itemId: string, count: number, grantId: string): (boolean, string)
	local profile = profileOf(player)
	if not profile then
		return false, "profile_not_loaded"
	end
	local processed: { string } = profile.Data.ProcessedGrants
	if table.find(processed, grantId) then
		return true, "already_granted"
	end
	local ok, reason = d().InventoryService.AddItem(player, itemId, count)
	if not ok then
		return false, reason
	end
	table.insert(processed, grantId)
	while #processed > MAX_PROCESSED_GRANTS do
		table.remove(processed, 1)
	end
	GameService.PersistInventory(player)
	task.spawn(function()
		d().DataService.Save(player) -- money-adjacent: persist promptly
	end)
	return true, "ok"
end

function GameService.GrantPerk(player: Player, perkId: string)
	local profile = profileOf(player)
	if not profile then
		-- Gamepass check can finish before the profile loads; queue it.
		local pending = pendingPerks[player] or {}
		if not table.find(pending, perkId) then
			table.insert(pending, perkId)
		end
		pendingPerks[player] = pending
		return
	end
	if profile.Data.Perks[perkId] ~= true then
		profile.Data.Perks[perkId] = true
		GameService.Notice(player, "Reward", "Perk unlocked", perkId)
		GameService.SyncPlayer(player)
	end
end

-- ---------------------------------------------------------------------------
-- Inventory persistence bridge + consumables + drops
-- ---------------------------------------------------------------------------

function GameService.PersistInventory(player: Player)
	if persistQueued[player] then
		return
	end
	persistQueued[player] = true
	task.delay(1, function()
		persistQueued[player] = nil
		local profile = profileOf(player)
		if profile then
			profile.Data.Inventory = d().InventoryService.Serialize(player)
		end
	end)
end

function GameService.OnInventoryChanged(player: Player)
	GameService.PersistInventory(player)
end

function GameService.OnUseItem(player: Player, itemId: string): boolean
	local effect = ServerConfig.Consumables[itemId]
	if not effect then
		return false
	end
	local character = player.Character
	local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
	if not humanoid or humanoid.Health <= 0 then
		return false
	end
	if effect.Heal then
		if humanoid.Health >= humanoid.MaxHealth then
			return false -- do not consume at full health
		end
		humanoid.Health = math.min(humanoid.MaxHealth, humanoid.Health + effect.Heal)
	end
	if effect.Energy then
		d().AbilityService.GrantEnergy(player, effect.Energy)
	end
	return true
end

function GameService.OnDropItem(player: Player, itemId: string, count: number)
	if d().TradeService.IsTrading(player) then
		-- Dropping mid-trade is how offer/ownership races start.
		d().InventoryService.AddItem(player, itemId, count)
		GameService.Notice(player, "Error", "Finish your trade first", nil)
		return
	end
	if droppedCount >= MAX_DROPPED_ITEMS then
		-- Refund instead of spawning: the world cap is a perf budget,
		-- not a reason to delete a player's item.
		d().InventoryService.AddItem(player, itemId, count)
		GameService.Notice(player, "Error", "Too many dropped items", "Pick something up first.")
		return
	end
	local character = player.Character
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	if not root or not root:IsA("BasePart") then
		d().InventoryService.AddItem(player, itemId, count)
		return
	end
	droppedCount += 1
	local part = Instance.new("Part")
	part.Name = "Dropped_" .. itemId
	part.Size = Vector3.new(1.2, 1.2, 1.2)
	part.Anchored = true
	part.CanCollide = false
	part.Color = Color3.fromRGB(168, 92, 255)
	part.Position = root.Position + root.CFrame.LookVector * 4
	part.Parent = workspace
	local prompt = Instance.new("ProximityPrompt")
	prompt.ActionText = "Pick up " .. itemId .. " x" .. count
	prompt.HoldDuration = 0.2
	prompt.MaxActivationDistance = 8
	prompt.Parent = part
	local claimed = false
	prompt.Triggered:Connect(function(picker: Player)
		if claimed then
			return
		end
		claimed = true
		local ok = d().InventoryService.AddItem(picker, itemId, count)
		if ok then
			droppedCount -= 1
			part:Destroy()
		else
			claimed = false
			GameService.Notice(picker, "Error", "Inventory full", itemId)
		end
	end)
	Debris:AddItem(part, 60)
	task.delay(60, function()
		droppedCount = math.max(0, droppedCount - 1)
	end)
end

-- ---------------------------------------------------------------------------
-- Combat / round hooks (injected into CombatService, AbilityService,
-- MatchmakingService by the bootstrap)
-- ---------------------------------------------------------------------------

function GameService.SameTeam(a: Player, victim: Humanoid): boolean
	local victimPlayer = Players:GetPlayerFromCharacter(victim.Parent)
	if not victimPlayer then
		return false -- NPCs are always damageable
	end
	if victimPlayer == a then
		return true
	end
	local teamA = a:GetAttribute("Team")
	local teamB = victimPlayer:GetAttribute("Team")
	-- Outside a round (lobby) nobody damages anybody: both nil = same.
	return teamA == teamB
end

function GameService.OnCombatHit(attacker: Player, victim: Humanoid, _damage: number, killed: boolean, _sourceId: string)
	if not killed then
		return
	end
	local profile = profileOf(attacker)
	if profile then
		profile.Data.Kills += 1
	end
	GameService.AddBalance(attacker, ServerConfig.Rewards.KillCoins)
	GameService.AddXp(attacker, ServerConfig.Rewards.KillXp)
	d().AbilityService.GrantEnergy(attacker, ServerConfig.Rewards.KillEnergy)
	d().QuestService.RecordEvent(attacker, "Kill", 1)
	GameService.Notice(attacker, "Reward", "KO!", "+" .. ServerConfig.Rewards.KillCoins .. " coins")
	local victimPlayer = Players:GetPlayerFromCharacter(victim.Parent)
	if victimPlayer then
		GameService.Notice(victimPlayer, "Info", "Knocked out", "By " .. attacker.Name)
	end
end

function GameService.OnRoundStart(match: any)
	for teamIndex, members in match.Teams do
		for index, player in members do
			player:SetAttribute("Team", teamIndex)
			player:SetAttribute("InRound", true)
			player:SetAttribute("Eliminated", false)
			-- Elimination is sticky: Roblox respawns the character, but
			-- the player stays out of the round (CheckWin ignores them,
			-- respawn teleports to lobby). Without this, elimination
			-- rounds never end.
			local character = player.Character
			local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
			if humanoid then
				deathConnections[player] = humanoid.Died:Connect(function()
					player:SetAttribute("Eliminated", true)
					GameService.Notice(player, "Info", "Eliminated", "Spectate until the round ends.")
				end)
			end
			if humanoid then
				humanoid.Health = humanoid.MaxHealth
			end
			teleport(player, spawnCFrame("Team" .. teamIndex, index))
			GameService.Notice(player, "Info", "Round started", "Team " .. teamIndex .. " — good luck!")
		end
	end
end

function GameService.CheckWin(match: any): number?
	local aliveTeams: { [number]: boolean } = {}
	local aliveCount = 0
	for teamIndex, members in match.Teams do
		for _, player in members do
			local character = player.Character
			local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
			if humanoid and humanoid.Health > 0 and player.Parent == Players and player:GetAttribute("Eliminated") ~= true then
				if not aliveTeams[teamIndex] then
					aliveTeams[teamIndex] = true
					aliveCount += 1
				end
			end
		end
	end
	if aliveCount == 1 then
		for teamIndex in aliveTeams do
			return teamIndex
		end
	end
	if aliveCount == 0 then
		return 0 -- draw: everyone died in the same second
	end
	return nil
end

function GameService.OnRoundEnd(match: any, winnerTeam: number?)
	for teamIndex, members in match.Teams do
		for index, player in members do
			local won = winnerTeam ~= nil and winnerTeam ~= 0 and teamIndex == winnerTeam
			d().QuestService.RecordEvent(player, "PlayRound", 1)
			if won then
				d().QuestService.RecordEvent(player, "Win", 1)
			end
			if won then
				local profile = profileOf(player)
				if profile then
					profile.Data.Wins += 1
					profile.Data.Rating += 15
				end
				GameService.AddBalance(player, ServerConfig.Rewards.WinCoins)
				GameService.AddXp(player, ServerConfig.Rewards.WinXp)
				GameService.Notice(player, "Reward", "Victory!", "+" .. ServerConfig.Rewards.WinCoins .. " coins")
			else
				local profile = profileOf(player)
				if profile and winnerTeam ~= nil and winnerTeam ~= 0 then
					profile.Data.Rating = math.max(0, profile.Data.Rating - 10)
				end
				GameService.AddBalance(player, ServerConfig.Rewards.LoseCoins)
				GameService.AddXp(player, ServerConfig.Rewards.LoseXp)
				GameService.Notice(player, "Info", if winnerTeam == 0 then "Draw" else "Defeat", "+" .. ServerConfig.Rewards.LoseCoins .. " coins")
			end
			player:SetAttribute("Team", nil)
			player:SetAttribute("InRound", false)
			player:SetAttribute("Eliminated", false)
			local deathConnection = deathConnections[player]
			if deathConnection then
				deathConnection:Disconnect()
				deathConnections[player] = nil
			end
			teleport(player, spawnCFrame("LobbySpawn", index))
			task.spawn(function()
				d().DataService.Save(player)
			end)
		end
	end
end

-- ---------------------------------------------------------------------------
-- Trade + quest glue (asset movement injected into TradeService;
-- reward granting injected into QuestService). Both are idempotent:
-- trade commits persist both profiles, quest claims dedupe by claimId
-- in ProcessedGrants (same ledger as shop grants).
-- ---------------------------------------------------------------------------

function GameService.TradeHasAsset(player: Player, asset: any): boolean
	if asset.Kind == "Currency" then
		local profile = profileOf(player)
		return profile ~= nil and profile.Data.Coins >= asset.Amount
	end
	return d().InventoryService.HasItem(player, asset.ItemId, asset.Count)
end

function GameService.TradeTakeAsset(player: Player, asset: any): (boolean, string)
	if asset.Kind == "Currency" then
		if not GameService.TradeHasAsset(player, asset) then
			return false, "insufficient_funds"
		end
		GameService.AddBalance(player, -asset.Amount)
		return true, "ok"
	end
	return d().InventoryService.RemoveItem(player, asset.ItemId, asset.Count)
end

function GameService.TradeGiveAsset(player: Player, asset: any): (boolean, string)
	if asset.Kind == "Currency" then
		GameService.AddBalance(player, asset.Amount)
		return true, "ok"
	end
	return d().InventoryService.AddItem(player, asset.ItemId, asset.Count)
end

function GameService.TradeCanReceive(player: Player, assets: { any }): (boolean, string)
	for _, asset in assets do
		if asset.Kind == "Item" then
			local ok, reason = d().InventoryService.CanAdd(player, asset.ItemId, asset.Count)
			if not ok then
				return false, reason
			end
		end
	end
	return true, "ok"
end

function GameService.OnTradeCommitted(a: Player, b: Player, _tradeId: string)
	GameService.PersistInventory(a)
	GameService.PersistInventory(b)
	task.spawn(function()
		d().DataService.Save(a)
		d().DataService.Save(b)
	end)
	GameService.Notice(a, "Success", "Trade complete", nil)
	GameService.Notice(b, "Success", "Trade complete", nil)
end

function GameService.PersistQuests(player: Player)
	local profile = profileOf(player)
	if profile then
		profile.Data.Quests = d().QuestService.Serialize(player)
	end
end

function GameService.GrantQuestReward(player: Player, _questId: string, reward: any, claimId: string): (boolean, string)
	local profile = profileOf(player)
	if not profile then
		return false, "profile_not_loaded"
	end
	local grantKey = "quest:" .. claimId
	if table.find(profile.Data.ProcessedGrants, grantKey) then
		return true, "already_granted"
	end
	if reward.ItemId then
		local ok, reason = d().InventoryService.AddItem(player, reward.ItemId, reward.Count or 1)
		if not ok then
			return false, reason -- claim un-records; retry after freeing space
		end
	end
	table.insert(profile.Data.ProcessedGrants, grantKey)
	if reward.Coins then
		GameService.AddBalance(player, reward.Coins)
	end
	if reward.Xp then
		GameService.AddXp(player, reward.Xp)
	end
	GameService.PersistInventory(player)
	GameService.Notice(player, "Reward", "Quest reward claimed", nil)
	return true, "ok"
end

-- ---------------------------------------------------------------------------
-- Settings validation + profile load
-- ---------------------------------------------------------------------------

local function sanitizeSettings(raw: any): { [string]: any }
	local clean: { [string]: any } = {}
	if type(raw) ~= "table" then
		return clean
	end
	for key, rule in ServerConfig.SettingsRules do
		local value = raw[key]
		if rule.Kind == "boolean" and type(value) == "boolean" then
			clean[key] = value
		elseif rule.Kind == "number" and type(value) == "number" and value == value then
			clean[key] = math.clamp(value, rule.Min, rule.Max)
		elseif rule.Kind == "enum" and type(value) == "string" and rule.Options[value] then
			clean[key] = value
		end
	end
	return clean
end

local function handleSettingsRequest(player: Player, key: any, value: any)
	if type(key) ~= "string" or #key > 64 then
		return
	end
	local burst = settingsBurst[player]
	local now = os.clock()
	if not burst or now - burst.At > 1 then
		burst = { At = now, Count = 0 }
		settingsBurst[player] = burst
	end
	burst.Count += 1
	if burst.Count > 10 then
		return
	end
	local rule = ServerConfig.SettingsRules[key]
	local profile = profileOf(player)
	if not rule or not profile then
		return -- unknown key or not loaded: silent drop, no oracle
	end
	local accepted: any = nil
	if rule.Kind == "boolean" and type(value) == "boolean" then
		accepted = value
	elseif rule.Kind == "number" and type(value) == "number" and value == value and math.abs(value) ~= math.huge then
		accepted = math.clamp(value, rule.Min, rule.Max)
	elseif rule.Kind == "enum" and type(value) == "string" and rule.Options[value] then
		accepted = value
	end
	if accepted == nil then
		return
	end
	profile.Data.Settings[key] = accepted
	GameService.SyncPlayer(player) -- echo authoritative (clamped) value back
end

function GameService.OnProfileLoaded(player: Player, profile: any)
	local data = profile.Data
	data.Settings = sanitizeSettings(data.Settings)
	d().InventoryService.Load(player, data.Inventory)
	d().QuestService.Load(player, data.Quests)

	if not data.StarterGranted then
		data.StarterGranted = true
		for _, grant in ServerConfig.StarterKit do
			local ok = d().InventoryService.AddItem(player, grant.ItemId, grant.Count)
			if ok and grant.Equip then
				local snapshot = d().InventoryService.GetSnapshot(player)
				for _, instance in snapshot.Instances do
					if instance.ItemId == grant.ItemId then
						d().InventoryService.Equip(player, instance.Uid)
						break
					end
				end
			end
		end
		GameService.PersistInventory(player)
	end

	local pending = pendingPerks[player]
	if pending then
		pendingPerks[player] = nil
		for _, perkId in pending do
			GameService.GrantPerk(player, perkId)
		end
	end

	local stats = Instance.new("Folder")
	stats.Name = "leaderstats"
	local coins = Instance.new("IntValue")
	coins.Name = "Coins"
	coins.Value = data.Coins
	coins.Parent = stats
	local level = Instance.new("IntValue")
	level.Name = "Level"
	level.Value = data.Level
	level.Parent = stats
	stats.Parent = player

	teleport(player, spawnCFrame("LobbySpawn", player.UserId % 8))
	d().ShopService.CheckGamepasses(player)
	GameService.SyncPlayer(player)
	GameService.Notice(player, "Info", "Welcome!", "Queue up at the arena pad or press M.")
end

function GameService.Init(injected: Deps)
	assert(not deps, "GameService.Init() called twice")
	deps = injected
	GameService.EnsureWorld()

	local remotes = ReplicatedStorage:FindFirstChild("Remotes")
	if not remotes then
		remotes = Instance.new("Folder")
		remotes.Name = "Remotes"
		remotes.Parent = ReplicatedStorage
	end
	syncRemote = Instance.new("RemoteEvent")
	syncRemote.Name = "PlayerStateSync" -- server -> owner: UI snapshot
	syncRemote.Parent = remotes
	noticeRemote = Instance.new("RemoteEvent")
	noticeRemote.Name = "ToastNotice" -- server -> owner: { Kind, Title, Body }
	noticeRemote.Parent = remotes
	local settings = Instance.new("RemoteEvent")
	settings.Name = "SettingsRequest" -- client -> server: (key, value) intent
	settings.Parent = remotes
	settings.OnServerEvent:Connect(handleSettingsRequest)

	Players.PlayerAdded:Connect(function(player)
		player.CharacterAdded:Connect(function()
			-- Eliminated players respawn in the lobby, not back into
			-- the arena they were knocked out of.
			if player:GetAttribute("Eliminated") == true then
				task.wait(0.1)
				teleport(player, spawnCFrame("LobbySpawn", player.UserId % 8))
			end
		end)
	end)
	Players.PlayerRemoving:Connect(function(player)
		local deathConnection = deathConnections[player]
		if deathConnection then
			deathConnection:Disconnect()
			deathConnections[player] = nil
		end
		syncQueued[player] = nil
		persistQueued[player] = nil
		settingsBurst[player] = nil
		pendingPerks[player] = nil
		-- Inventory already lives in profile.Data via PersistInventory;
		-- DataService.Release (its own PlayerRemoving) saves + unlocks.
	end)
end

return GameService
