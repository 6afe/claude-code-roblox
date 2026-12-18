--!strict
--[[
	Main.client.luau — THE client bootstrap. One LocalScript, one boot
	order, mirroring Main.server.luau.

	Boot sequence:
	1. Wait for ReplicatedStorage/Remotes + Shared/GameConfig (the
	   server creates remotes in service Init; WaitForChild with a
	   timeout turns "server failed to boot" into a readable error
	   instead of an infinite yield).
	2. Build every screen (HUD, hotbar, inventory, shop, settings,
	   mobile controls, toasts, queue panel) with intent callbacks.
	   Screens never fire remotes themselves — every FireServer in the
	   client lives in THIS file, so the client's whole network surface
	   is auditable in one place.
	3. Subscribe to server snapshots (PlayerStateSync, InventorySync,
	   MatchmakingStatus, AbilityState, CombatHitFeedback) and render.
	   The client holds no truth: coins, cooldowns, ownership and
	   damage numbers are whatever the server last said.
	4. Input: hotbar keys + mouse = Slash intent, Q/E/R abilities,
	   B/N/O menus, M queue. Mobile buttons call the same handlers.

	Energy display: derived locally from the last server value +
	GameConfig regen rate, refreshed at 10 Hz (not per frame). The
	server recomputes authoritatively on every activation; a forged
	local bar buys nothing.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local SoundService = game:GetService("SoundService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local shared = ReplicatedStorage:WaitForChild("Shared", 15)
assert(shared, "ReplicatedStorage/Shared never replicated — check the Rojo tree (default.project.json)")
local GameConfig = require(shared:WaitForChild("GameConfig"))

local remotes = ReplicatedStorage:WaitForChild("Remotes", 15)
assert(remotes, "ReplicatedStorage/Remotes never appeared — the server bootstrap (Main.server.luau) failed; check server output")

local function remote(name: string): RemoteEvent
	local found = remotes:WaitForChild(name, 15)
	assert(found and found:IsA("RemoteEvent"), "remote " .. name .. " missing — server service Init order broken?")
	return found :: RemoteEvent
end

local CombatSwing = remote("CombatSwing")
local CombatHitFeedback = remote("CombatHitFeedback")
local CombatKnockback = remote("CombatKnockback")
local AbilityActivate = remote("AbilityActivate")
local AbilityState = remote("AbilityState")
local AbilityImpulse = remote("AbilityImpulse")
local InventorySync = remote("InventorySync")
local InventoryRequest = remote("InventoryRequest")
local ShopBuyWithCurrency = remote("ShopBuyWithCurrency")
local ShopBuyResult = remote("ShopBuyResult")
local ShopPromptPurchase = remote("ShopPromptPurchase")
local MatchmakingRequest = remote("MatchmakingRequest")
local MatchmakingStatus = remote("MatchmakingStatus")
local PlayerStateSync = remote("PlayerStateSync")
local SettingsRequest = remote("SettingsRequest")
local ToastNotice = remote("ToastNotice")
local TradeRequest = remote("TradeRequest")
local TradeSync = remote("TradeSync")
local QuestRequest = remote("QuestRequest")
local QuestSync = remote("QuestSync")

local uiFolder = script.Parent:WaitForChild("UI")
local UiKit = require(uiFolder:WaitForChild("UiKit"))
local HudUi = require(uiFolder:WaitForChild("HudUi"))
local AbilityHotbarUi = require(uiFolder:WaitForChild("AbilityHotbarUi"))
local InventoryUi = require(uiFolder:WaitForChild("InventoryUi"))
local ShopUi = require(uiFolder:WaitForChild("ShopUi"))
local SettingsUi = require(uiFolder:WaitForChild("SettingsUi"))
local MobileControlsUi = require(uiFolder:WaitForChild("MobileControlsUi"))
local ToastUi = require(uiFolder:WaitForChild("ToastUi"))
local TradeUi = require(uiFolder:WaitForChild("TradeUi"))
local QuestUi = require(uiFolder:WaitForChild("QuestUi"))

-- Client render-state (display only; server snapshots overwrite it).
local state = {
	Coins = 0,
	Level = 1,
	Energy = GameConfig.Energy.Max,
	EnergyAt = os.clock(),
	Settings = {} :: { [string]: any },
	ShopEntries = {} :: { any },
	EquippedWeapon = nil :: string?,
	InQueue = false,
	MenuOpen = nil :: string?,
	Stacks = {} :: { [string]: number },
	OfferCycle = 0,
}

local toasts = ToastUi.Init({ Parent = playerGui, MaxVisible = 4 })

-- Forward declarations: screens reference each other through the menu
-- manager, which is defined after all screens exist.
local inventory: any
local shop: any
local settingsUi: any
local quests: any
local function closeMenus()
	inventory:Close()
	shop:Close()
	settingsUi:Close()
	quests:HidePanel()
	state.MenuOpen = nil
end
local function toggleMenu(menu: string)
	local wasOpen = state.MenuOpen == menu
	closeMenus()
	if wasOpen then
		return
	end
	state.MenuOpen = menu
	if menu == "Inventory" then
		inventory:Open()
	elseif menu == "Shop" then
		shop:Open()
	elseif menu == "Settings" then
		settingsUi:Open()
	elseif menu == "Quests" then
		quests:TogglePanel()
	end
end

local hud = HudUi.Init({
	Parent = playerGui,
	OnMenu = function(menu: string)
		toggleMenu(menu)
	end,
})

local function activateAbility(abilityId: string)
	if abilityId == "Slash" then
		local weaponId = state.EquippedWeapon
		if not weaponId then
			toasts:Error("No weapon equipped", "Open your bag (B) and equip a sword.")
			return
		end
		-- Intent only: weapon + swing id. Server derives hit/damage.
		CombatSwing:FireServer(weaponId, HttpService:GenerateGUID(false))
		return
	end
	AbilityActivate:FireServer(abilityId)
end

local hotbar = AbilityHotbarUi.Init({
	Parent = playerGui,
	Abilities = GameConfig.Abilities,
	OnActivate = activateAbility,
})

inventory = InventoryUi.Init({
	Parent = playerGui,
	OnAction = function(action: string, entry: any)
		-- entry.Uid for unique weapons, ItemId for stacks/slots. The
		-- server re-checks ownership; a forged ref is dropped there.
		local ref = entry.Uid or entry.ItemId
		if action == "Unequip" then
			ref = "Weapon"
		end
		InventoryRequest:FireServer(action, ref, 1)
	end,
	OnClose = function()
		if state.MenuOpen == "Inventory" then
			state.MenuOpen = nil
		end
	end,
})

shop = ShopUi.Init({
	Parent = playerGui,
	OnBuy = function(entryId: string, requestId: string)
		local entry: any = nil
		for _, candidate in state.ShopEntries do
			if candidate.Id == entryId then
				entry = candidate
				break
			end
		end
		if not entry then
			shop:ShowResult(false, "That item is no longer available.")
			return
		end
		if entry.Kind == "coin" then
			-- shopId + quantity + idempotency key. Never a price.
			ShopBuyWithCurrency:FireServer(entry.ShopId, 1, requestId)
		elseif entry.Kind == "product" then
			ShopPromptPurchase:FireServer("product", entry.ProductId)
			shop:ShowResult(true, "Opening purchase prompt…")
		elseif entry.Kind == "gamepass" then
			ShopPromptPurchase:FireServer("gamepass", entry.GamepassId)
			shop:ShowResult(true, "Opening purchase prompt…")
		end
	end,
	OnClose = function()
		if state.MenuOpen == "Shop" then
			state.MenuOpen = nil
		end
	end,
})

local function applySetting(key: string, value: any)
	state.Settings[key] = value
	-- Comfort settings applied locally; the server copy is the saved
	-- truth and arrives back in PlayerStateSync (clamped).
	if key == "MusicVolume" or key == "MusicEnabled" then
		local group = SoundService:FindFirstChild("Music")
		if group and group:IsA("SoundGroup") then
			local volume = state.Settings.MusicVolume
			group.Volume = if state.Settings.MusicEnabled == false then 0 else if type(volume) == "number" then volume else 0.7
		end
	elseif key == "SfxVolume" or key == "SfxEnabled" then
		local group = SoundService:FindFirstChild("SFX")
		if group and group:IsA("SoundGroup") then
			local volume = state.Settings.SfxVolume
			group.Volume = if state.Settings.SfxEnabled == false then 0 else if type(volume) == "number" then volume else 0.9
		end
	elseif key == "CameraSensitivity" and type(value) == "number" then
		pcall(function()
			local gameSettings = UserSettings():GetService("UserGameSettings")
			gameSettings.MouseSensitivity = value
		end)
	elseif key == "Quality" and type(value) == "string" then
		pcall(function()
			local renderSettings = settings():GetService("RenderSettings")
			if value == "Low" then
				renderSettings.QualityLevel = Enum.QualityLevel.Level03
			elseif value == "High" then
				renderSettings.QualityLevel = Enum.QualityLevel.Level15
			else
				renderSettings.QualityLevel = Enum.QualityLevel.Automatic
			end
		end)
	end
	-- UiScale / ScreenShake / DamageNumbers / AutoLockOn are read from
	-- state.Settings at use sites (feedback handler below); UiScale
	-- applies to newly built clusters, so it fully lands on rejoin.
end

settingsUi = SettingsUi.Init({
	Parent = playerGui,
	Values = nil, -- server values arrive in the first PlayerStateSync
	OnChanged = function(key: string, value: any)
		applySetting(key, value)
		SettingsRequest:FireServer(key, value) -- server clamps + persists
	end,
	OnClose = function()
		if state.MenuOpen == "Settings" then
			state.MenuOpen = nil
		end
	end,
})

local mobile = MobileControlsUi.Init({
	Parent = playerGui,
	Buttons = {
		{ Id = "Slash", Label = "ATK", Size = 84, Slot = "Primary" },
		{ Id = "Dash", Label = "DASH", Size = 64, Slot = "Left" },
		{ Id = "Nova", Label = "NOVA", Size = 64, Slot = "Top" },
		{ Id = "Heal", Label = "HEAL", Size = 64, Slot = "TopLeft" },
	},
	OnAction = function(buttonId: string, phase: string)
		if phase == "Began" then
			activateAbility(buttonId)
		end
	end,
})

-- Trade + quests: snapshot renderers; every FireServer stays here.
-- Edit-offer cycles a demo offer (coins, then each owned stack x1);
-- a real game replaces the cycle with an inventory picker that calls
-- the same SetOffer intent. The server re-validates ownership anyway.
local trade = TradeUi.Init({
	Parent = playerGui,
	OnAccept = function()
		TradeRequest:FireServer("Accept")
	end,
	OnConfirm = function(version: number)
		TradeRequest:FireServer("Confirm", version)
	end,
	OnCancel = function()
		TradeRequest:FireServer("Cancel")
	end,
	OnEditOffer = function()
		local itemIds: { string } = {}
		for itemId in state.Stacks do
			table.insert(itemIds, itemId)
		end
		table.sort(itemIds)
		state.OfferCycle = (state.OfferCycle + 1) % (#itemIds + 1)
		local offer: { any } = { { Kind = "Currency", Amount = 100 } }
		if state.OfferCycle > 0 then
			table.insert(offer, { Kind = "Item", ItemId = itemIds[state.OfferCycle], Count = 1 })
		end
		TradeRequest:FireServer("SetOffer", offer)
		toasts:Info("Offer updated", "Press Edit again to cycle items. Confirm resets for both sides.")
	end,
	GetItemName = function(itemId: string): string
		return GameConfig.DisplayFor(itemId).Name
	end,
})
quests = QuestUi.Init({
	Parent = playerGui,
	OnClaim = function(questId: string)
		QuestRequest:FireServer("Claim", questId)
	end,
})

local function inviteNearestToTrade()
	local character = player.Character
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	if not root or not root:IsA("BasePart") then
		return
	end
	local nearest: Player? = nil
	local nearestDistance = 24
	for _, other in Players:GetPlayers() do
		if other ~= player and other.Character then
			local otherRoot = other.Character:FindFirstChild("HumanoidRootPart")
			if otherRoot and otherRoot:IsA("BasePart") then
				local distance = (otherRoot.Position - root.Position).Magnitude
				if distance < nearestDistance then
					nearest = other
					nearestDistance = distance
				end
			end
		end
	end
	if nearest then
		-- Intent only: target userId. Server checks distance/busy.
		TradeRequest:FireServer("Invite", nearest.UserId)
		toasts:Info("Trade invite sent", nearest.Name)
	else
		toasts:Error("No one nearby to trade", "Stand next to a player and press T.")
	end
end

-- Queue panel: built directly on UiKit (no dedicated module exists for
-- matchmaking yet — this is the pattern for one-off screens: UiKit
-- primitives, intent callback, render server status, Destroy-able).
local queueGui = UiKit.ScreenGui(playerGui, "QueuePanel", 4)
local queueRoot = UiKit.Create("Frame", {
	Name = "QueueRoot",
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.new(0.5, 0, 0, 12),
	Size = UDim2.fromOffset(360, 64),
	BackgroundTransparency = 1,
}, queueGui) :: Frame
UiKit.AttachResponsiveScale(queueRoot, { Design = Vector2.new(720, 720), Min = 0.7, Max = 1.2 })
local queueLabel = UiKit.Label(queueRoot, "Lobby — press M to queue", 16)
queueLabel.Size = UDim2.new(1, 0, 0, 24)
queueLabel.TextXAlignment = Enum.TextXAlignment.Center
local queueButton = UiKit.Button(queueRoot, "Queue for match", UDim2.fromOffset(200, 36))
queueButton.AnchorPoint = Vector2.new(0.5, 0)
queueButton.Position = UDim2.new(0.5, 0, 0, 26)
local function toggleQueue()
	MatchmakingRequest:FireServer(if state.InQueue then "LeaveQueue" else "JoinQueue")
end
queueButton.Activated:Connect(toggleQueue)

-- ---------------------------------------------------------------------------
-- Server snapshots -> render. Every handler type-checks its payload:
-- remotes are typed any even server->client (old servers, bugs).
-- ---------------------------------------------------------------------------

PlayerStateSync.OnClientEvent:Connect(function(payload: any)
	if type(payload) ~= "table" then
		return
	end
	if type(payload.Coins) == "number" then
		state.Coins = payload.Coins
		shop:SetBalance(payload.Coins)
	end
	if type(payload.Level) == "number" and type(payload.Xp) == "number" and type(payload.XpNext) == "number" then
		state.Level = payload.Level
		hud:SetLevel(payload.Level, if payload.XpNext > 0 then payload.Xp / payload.XpNext else 0)
		for _, ability in GameConfig.Abilities do
			hotbar:SetLocked(ability.Id, payload.Level < ability.UnlockLevel)
		end
	end
	if type(payload.Energy) == "number" then
		state.Energy = payload.Energy
		state.EnergyAt = os.clock()
	end
	if type(payload.Settings) == "table" then
		settingsUi:SetValues(payload.Settings)
		for key, value in payload.Settings do
			applySetting(key, value)
		end
	end
	if type(payload.ShopEntries) == "table" then
		state.ShopEntries = payload.ShopEntries
		shop:Render(payload.ShopEntries)
	end
end)

InventorySync.OnClientEvent:Connect(function(snapshot: any)
	if type(snapshot) ~= "table" or type(snapshot.Stacks) ~= "table" then
		return
	end
	local equippedRefs: { [string]: boolean } = {}
	if type(snapshot.Equipped) == "table" then
		for _, ref in snapshot.Equipped do
			if type(ref) == "string" then
				equippedRefs[ref] = true
			end
		end
		state.EquippedWeapon = snapshot.Equipped.Weapon
		-- Equipped ref for a unique weapon is its uid; resolve to itemId
		-- via the instances list so CombatSwing sends the weapon id.
		if type(state.EquippedWeapon) == "string" and type(snapshot.Instances) == "table" then
			for _, instance in snapshot.Instances do
				if instance.Uid == state.EquippedWeapon then
					state.EquippedWeapon = instance.ItemId
					break
				end
			end
		end
	end
	local entries: { any } = {}
	for itemId, count in snapshot.Stacks do
		local display = GameConfig.DisplayFor(itemId)
		table.insert(entries, {
			ItemId = itemId,
			Name = display.Name,
			Icon = display.Icon,
			Count = count,
			Rarity = display.Rarity,
			Category = display.Category,
			Equipped = equippedRefs[itemId] == true,
			Description = display.Description,
			Stats = display.Stats,
		})
	end
	if type(snapshot.Instances) == "table" then
		for _, instance in snapshot.Instances do
			local display = GameConfig.DisplayFor(instance.ItemId)
			table.insert(entries, {
				ItemId = instance.ItemId,
				Uid = instance.Uid,
				Name = display.Name,
				Icon = display.Icon,
				Count = 1,
				Rarity = display.Rarity,
				Category = display.Category,
				Equipped = equippedRefs[instance.Uid] == true,
				Description = display.Description,
				Stats = display.Stats,
			})
		end
	end
	state.Stacks = snapshot.Stacks
	local capacity = string.format("%d slots · %s weight", snapshot.SlotsUsed or #entries, tostring(snapshot.Weight or 0))
	inventory:Render(entries, capacity)
end)

AbilityState.OnClientEvent:Connect(function(payload: any)
	if type(payload) ~= "table" then
		return
	end
	if type(payload.Energy) == "number" then
		state.Energy = payload.Energy
		state.EnergyAt = os.clock()
	end
	if type(payload.AbilityId) == "string" and type(payload.CooldownRemaining) == "number" then
		hotbar:StartCooldown(payload.AbilityId, payload.CooldownRemaining, payload.CooldownTotal or payload.CooldownRemaining)
		if payload.Ok == false and payload.Reason == "locked" then
			toasts:Error("Ability locked", "Level up to unlock it.")
		elseif payload.Ok == false and payload.Reason == "not_enough_energy" then
			toasts:Error("Not enough energy", nil)
		end
		local display = GameConfig.AbilityFor(payload.AbilityId)
		if display and payload.CooldownTotal and payload.CooldownTotal > 0 then
			mobile:SetCooldown(payload.AbilityId, math.clamp(payload.CooldownRemaining / payload.CooldownTotal, 0, 1))
		end
	end
end)

local function applyImpulse(impulse: any)
	if typeof(impulse) ~= "Vector3" then
		return
	end
	local character = player.Character
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	if root and root:IsA("BasePart") then
		-- Server-validated direction/magnitude; client-owned physics
		-- applies it. Clamp anyway: a buggy server value must not
		-- fling the character across the map.
		local clamped = if impulse.Magnitude > 90 then impulse.Unit * 90 else impulse
		root.AssemblyLinearVelocity = clamped
	end
end
AbilityImpulse.OnClientEvent:Connect(applyImpulse)
CombatKnockback.OnClientEvent:Connect(applyImpulse)

CombatHitFeedback.OnClientEvent:Connect(function(payload: any)
	if type(payload) ~= "table" then
		return
	end
	if type(payload.damage) == "number" and typeof(payload.position) == "Vector3" then
		if state.Settings.DamageNumbers ~= false then
			hud:ShowDamage(payload.position, payload.damage, if payload.crit then "Crit" else "Normal")
		end
		if payload.killed then
			toasts:Reward("KO!", nil)
		end
	elseif type(payload.damageTaken) == "number" then
		hud:FlashDamage()
		hud:ShowSelfDamage(payload.damageTaken, "PlayerDamage")
	end
end)

ShopBuyResult.OnClientEvent:Connect(function(ok: any, reason: any)
	if ok == true then
		shop:ShowResult(true, "Purchase complete!")
		toasts:Success("Purchased", nil)
	else
		local messages: { [string]: string } = {
			insufficient_funds = "Not enough coins.",
			grant_failed_refunded = "Could not deliver that item — you were refunded.",
			rate_limited = "Slow down a moment.",
			unknown_item = "That item is no longer available.",
		}
		shop:ShowResult(false, messages[tostring(reason)] or "Purchase failed.")
	end
end)

MatchmakingStatus.OnClientEvent:Connect(function(payload: any)
	if type(payload) ~= "table" then
		return
	end
	state.InQueue = payload.InQueue == true
	local seconds = if type(payload.SecondsLeft) == "number" then payload.SecondsLeft else 0
	if payload.State == "Countdown" then
		queueLabel.Text = string.format("Match starting in %ds (%d players)", seconds, payload.Queued or 0)
	elseif payload.State == "InRound" then
		queueLabel.Text = string.format("Round in progress — %ds left", seconds)
	elseif payload.State == "Intermission" then
		queueLabel.Text = string.format("Intermission — next queue in %ds", seconds)
	elseif state.InQueue then
		queueLabel.Text = string.format("Queued %d/%d — waiting for players…", payload.Queued or 0, payload.MinPlayers or 2)
	else
		queueLabel.Text = "Lobby — press M to queue"
	end
	queueButton.Text = if state.InQueue then "Leave queue" else "Queue for match"
end)

TradeSync.OnClientEvent:Connect(function(snapshot: any)
	if type(snapshot) ~= "table" or type(snapshot.State) ~= "string" then
		return
	end
	trade:Render(snapshot)
end)

QuestSync.OnClientEvent:Connect(function(entries: any)
	if type(entries) ~= "table" then
		return
	end
	quests:Render(entries)
end)

ToastNotice.OnClientEvent:Connect(function(payload: any)
	if type(payload) ~= "table" or type(payload.Title) ~= "string" then
		return
	end
	toasts:Show({ Kind = payload.Kind, Title = payload.Title, Body = payload.Body })
end)

-- ---------------------------------------------------------------------------
-- Character binding + input + energy display ticker
-- ---------------------------------------------------------------------------

local function bindCharacter(character: Model)
	local humanoid = character:WaitForChild("Humanoid", 10)
	if humanoid and humanoid:IsA("Humanoid") then
		hud:BindHumanoid(humanoid)
	end
end
if player.Character then
	task.spawn(bindCharacter, player.Character)
end
player.CharacterAdded:Connect(bindCharacter)

UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
	if processed then
		return
	end
	if input.UserInputType == Enum.UserInputType.MouseButton1 and state.MenuOpen == nil then
		activateAbility("Slash")
		return
	end
	if input.UserInputType ~= Enum.UserInputType.Keyboard then
		return
	end
	local key = input.KeyCode
	if key == Enum.KeyCode.B then
		toggleMenu("Inventory")
	elseif key == Enum.KeyCode.N then
		toggleMenu("Shop")
	elseif key == Enum.KeyCode.O then
		toggleMenu("Settings")
	elseif key == Enum.KeyCode.M then
		toggleQueue()
	elseif key == Enum.KeyCode.T then
		inviteNearestToTrade()
	elseif key == Enum.KeyCode.J then
		toggleMenu("Quests")
	elseif key == Enum.KeyCode.Escape then
		closeMenus()
	else
		for _, ability in GameConfig.Abilities do
			if key == ability.Key and state.MenuOpen == nil then
				activateAbility(ability.Id)
				break
			end
		end
	end
end)

-- 10 Hz display ticker: energy bar + hotbar affordability. Per-frame
-- UI updates for a number that changes by 1/second are pure waste
-- (see roblox-performance budgets).
task.spawn(function()
	while true do
		task.wait(0.1)
		local derived = math.min(
			state.Energy + GameConfig.Energy.RegenPerSecond * (os.clock() - state.EnergyAt),
			GameConfig.Energy.Max
		)
		hud:SetEnergy(derived, GameConfig.Energy.Max)
		hotbar:SetEnergy(derived)
	end
end)

print("[boot] client UI ready")
