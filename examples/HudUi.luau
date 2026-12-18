--!strict
--[[
	HudUi.luau — anime HUD: health/energy/XP bars, boss bar, damage numbers.

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local HudUi = require(StarterPlayerScripts.UI.HudUi)
		local hud = HudUi.Init({
			Parent = playerGui,
			OnMenu = function(menu) ... end, -- "Inventory" | "Shop" | "Settings"
		})
		hud:BindHumanoid(character:WaitForChild("Humanoid"))
		hud:SetEnergy(energy, maxEnergy)   -- from server state, not guessed
		hud:SetLevel(level, xpFraction)
		hud:ShowDamage(worldPosition, 1234, "Crit") -- server-confirmed hits
		hud:ShowBoss("Shadow King", 0.8) / hud:HideBoss()

	Design rules:
	- Bars anchor bottom-left in scale space (no UIScale on the full-screen
	  root); fixed pixel sizes inside, so they read the same on every device
	  and never cover the mobile thumbstick (left) / jump cluster (right)
	  center. Menu buttons sit top-right under the topbar inset.
	- Health color shifts green -> warning -> red and pulses under 25%.
	  The ghost bar (UiKit.Bar) shows recent damage draining.
	- Damage numbers are POOLED labels (cap 40): a 20-hit combo reuses
	  labels instead of creating/destroying 20 instances a second. Numbers
	  project world -> screen once at spawn, then rise/fade in screen space
	  (re-projecting every frame for 40 labels is wasted CPU; the drift is
	  invisible over a 0.8s life). Behind-camera hits are skipped.
	- Damage shown is what the SERVER confirmed (CombatService feedback),
	  never a client prediction — predicted numbers that the server then
	  rejects teach players the game lies.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local UiKit = require(script.Parent.UiKit)

local HudUi = {}
HudUi.__index = HudUi

export type DamageKind = "Normal" | "Crit" | "Heal" | "PlayerDamage" | "Energy"

export type HudOptions = {
	Parent: Instance,
	OnMenu: ((string) -> ())?,
	MaxDamageNumbers: number?,
}

export type Hud = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_healthBar: UiKit.BarHandle,
		_energyBar: UiKit.BarHandle,
		_xpBar: UiKit.BarHandle,
		_healthText: TextLabel,
		_energyText: TextLabel,
		_levelText: TextLabel,
		_bossFrame: Frame,
		_bossBar: UiKit.BarHandle,
		_bossName: TextLabel,
		_damageLayer: Frame,
		_damagePool: { TextLabel },
		_damageActive: number,
		_maxDamage: number,
		_healthFraction: number,
		_pulseConnection: RBXScriptConnection?,
		_vignette: Frame,
		_humanoidConnections: { RBXScriptConnection },
	},
	HudUi
))

local DAMAGE_STYLES: { [string]: { Color: Color3, Size: number } } = {
	Normal = { Color = Color3.fromRGB(255, 255, 255), Size = 22 },
	Crit = { Color = Color3.fromRGB(255, 180, 60), Size = 34 },
	Heal = { Color = Color3.fromRGB(74, 222, 128), Size = 22 },
	PlayerDamage = { Color = Color3.fromRGB(255, 84, 96), Size = 26 },
	Energy = { Color = Color3.fromRGB(56, 199, 255), Size = 20 },
}

function HudUi.Init(options: HudOptions): Hud
	local colors = UiKit.Theme.Colors
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "Hud", 1)
	maid:Give(gui)

	-- Bottom-left vitals cluster. Anchor (0,1): grows up from the corner,
	-- 16px edge padding keeps it out of notch/curved-edge territory.
	local vitals = UiKit.Create("Frame", {
		Name = "Vitals",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 16, 1, -16),
		Size = UDim2.fromOffset(300, 86),
		BackgroundTransparency = 1,
	}, gui) :: Frame

	local levelText = UiKit.Label(vitals, "Lv. 1", 18, colors.Gold)
	levelText.Position = UDim2.fromOffset(0, 0)
	levelText.Size = UDim2.fromOffset(90, 22)

	local healthBar = UiKit.Bar(vitals, UDim2.fromOffset(300, 24), colors.Health)
	healthBar.Frame.Position = UDim2.fromOffset(0, 24)
	local healthText = UiKit.Label(healthBar.Frame, "100 / 100", 15)
	healthText.Size = UDim2.fromScale(1, 1)
	healthText.TextXAlignment = Enum.TextXAlignment.Center
	healthText.ZIndex = 4

	local energyBar = UiKit.Bar(vitals, UDim2.fromOffset(252, 16), colors.Energy)
	energyBar.Frame.Position = UDim2.fromOffset(0, 52)
	local energyText = UiKit.Label(energyBar.Frame, "50 / 50", 12)
	energyText.Size = UDim2.fromScale(1, 1)
	energyText.TextXAlignment = Enum.TextXAlignment.Center
	energyText.ZIndex = 4

	local xpBar = UiKit.Bar(vitals, UDim2.fromOffset(300, 7), colors.Xp)
	xpBar.Frame.Position = UDim2.fromOffset(0, 74)
	xpBar:Set(0, true)

	-- Low-health vignette: full-screen red edge flash, click-through.
	local vignette = UiKit.Create("Frame", {
		Name = "DamageVignette",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = colors.Danger,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = false,
		ZIndex = 0,
	}, gui) :: Frame

	-- Boss bar: top-center, hidden until ShowBoss.
	local bossFrame = UiKit.Create("Frame", {
		Name = "BossBar",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 64),
		Size = UDim2.fromOffset(520, 44),
		BackgroundTransparency = 1,
		Visible = false,
	}, gui) :: Frame
	UiKit.Create("UISizeConstraint", { MaxSize = Vector2.new(720, 44) }, bossFrame)
	local bossName = UiKit.Label(bossFrame, "", 20, colors.Gold)
	bossName.Size = UDim2.new(1, 0, 0, 24)
	bossName.TextXAlignment = Enum.TextXAlignment.Center
	local bossBar = UiKit.Bar(bossFrame, UDim2.new(1, 0, 0, 16), colors.Danger)
	bossBar.Frame.Position = UDim2.fromOffset(0, 26)

	-- Damage-number layer above bars, below menus (separate ScreenGui).
	local damageLayer = UiKit.Create("Frame", {
		Name = "DamageNumbers",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Active = false,
	}, gui) :: Frame

	-- Menu buttons top-right (below topbar via IgnoreGuiInset=false).
	if options.OnMenu then
		local onMenu = options.OnMenu
		local menus = { "Inventory", "Shop", "Settings" }
		for index, menuName in menus do
			local button = UiKit.Button(gui, menuName, UDim2.fromOffset(96, 40))
			button.AnchorPoint = Vector2.new(1, 0)
			button.Position = UDim2.new(1, -16 - (index - 1) * 104, 0, 12)
			button.TextSize = 14
			maid:Give(button.Activated:Connect(function()
				onMenu(menuName)
			end))
		end
	end

	local self = setmetatable({
		_maid = maid,
		_gui = gui,
		_healthBar = healthBar,
		_energyBar = energyBar,
		_xpBar = xpBar,
		_healthText = healthText,
		_energyText = energyText,
		_levelText = levelText,
		_bossFrame = bossFrame,
		_bossBar = bossBar,
		_bossName = bossName,
		_damageLayer = damageLayer,
		_damagePool = {},
		_damageActive = 0,
		_maxDamage = options.MaxDamageNumbers or 40,
		_healthFraction = 1,
		_pulseConnection = nil,
		_vignette = vignette,
		_humanoidConnections = {},
	}, HudUi)
	return self
end

function HudUi.SetHealth(self: Hud, current: number, max: number)
	if max <= 0 then
		max = 1
	end
	current = math.clamp(current, 0, max)
	local fraction = current / max
	self._healthFraction = fraction
	self._healthBar:Set(fraction)
	local colors = UiKit.Theme.Colors
	if fraction <= 0.25 then
		self._healthBar:SetColor(colors.HealthLow)
	elseif fraction <= 0.5 then
		self._healthBar:SetColor(colors.Warning)
	else
		self._healthBar:SetColor(colors.Health)
	end
	self._healthText.Text = string.format(
		"%s / %s",
		UiKit.FormatNumber(current),
		UiKit.FormatNumber(max)
	)
	self:_updatePulse()
end

function HudUi.SetEnergy(self: Hud, current: number, max: number)
	if max <= 0 then
		max = 1
	end
	current = math.clamp(current, 0, max)
	self._energyBar:Set(current / max)
	self._energyText.Text = string.format(
		"%s / %s",
		UiKit.FormatNumber(current),
		UiKit.FormatNumber(max)
	)
end

function HudUi.SetLevel(self: Hud, level: number, xpFraction: number)
	self._levelText.Text = "Lv. " .. tostring(math.max(1, math.floor(level)))
	self._xpBar:Set(xpFraction)
end

-- Convenience binding; re-call on respawn with the new Humanoid. The old
-- connections die with the old character (maid is per-HUD, so track the
-- humanoid connections separately and disconnect before rebinding).
function HudUi.BindHumanoid(self: Hud, humanoid: Humanoid)
	-- Disconnect the previous character's bindings first (respawn rebind).
	for _, connection in self._humanoidConnections do
		connection:Disconnect()
	end
	table.clear(self._humanoidConnections)
	local function refresh()
		self:SetHealth(humanoid.Health, humanoid.MaxHealth)
	end
	table.insert(self._humanoidConnections, humanoid.HealthChanged:Connect(refresh))
	table.insert(
		self._humanoidConnections,
		humanoid:GetPropertyChangedSignal("MaxHealth"):Connect(refresh)
	)
	refresh()
end

function HudUi.ShowBoss(self: Hud, name: string, fraction: number)
	self._bossName.Text = name
	self._bossFrame.Visible = true
	self._bossBar:Set(fraction)
end

function HudUi.HideBoss(self: Hud)
	self._bossFrame.Visible = false
end

function HudUi.FlashDamage(self: Hud)
	self._vignette.BackgroundTransparency = 0.82
	UiKit.Tween(self._vignette, 0.45, { BackgroundTransparency = 1 })
end

function HudUi._updatePulse(self: Hud)
	local shouldPulse = self._healthFraction > 0 and self._healthFraction <= 0.25
	if shouldPulse and not self._pulseConnection then
		local elapsed = 0
		self._pulseConnection = RunService.Heartbeat:Connect(function(delta)
			elapsed += delta
			-- Sine pulse on the vignette only; bar color stays readable.
			self._vignette.BackgroundTransparency = 0.92 + 0.06 * math.sin(elapsed * 6)
		end)
	elseif not shouldPulse and self._pulseConnection then
		self._pulseConnection:Disconnect()
		self._pulseConnection = nil
		self._vignette.BackgroundTransparency = 1
	end
end

local function acquireDamageLabel(self: Hud): TextLabel?
	local pooled = table.remove(self._damagePool)
	if pooled then
		return pooled
	end
	if self._damageActive >= self._maxDamage then
		return nil -- cap hit: drop the number, never the frame rate
	end
	local label = UiKit.Create("TextLabel", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Size = UDim2.fromOffset(140, 40),
		BackgroundTransparency = 1,
		Font = UiKit.Theme.Font,
		TextStrokeTransparency = 0.35,
		Active = false,
	}, self._damageLayer) :: TextLabel
	return label
end

function HudUi.ShowDamage(self: Hud, worldPosition: Vector3, amount: number, kind: DamageKind?)
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	local screenPoint, onScreen = camera:WorldToViewportPoint(worldPosition)
	if not onScreen then
		return
	end
	local label = acquireDamageLabel(self)
	if not label then
		return
	end
	local style = DAMAGE_STYLES[kind or "Normal"] or DAMAGE_STYLES.Normal
	self._damageActive += 1
	label.Visible = true
	label.TextColor3 = style.Color
	label.TextSize = style.Size
	label.TextTransparency = 0
	label.TextStrokeTransparency = 0.35
	local prefix = ""
	if kind == "Heal" or kind == "Energy" then
		prefix = "+"
	elseif kind == "PlayerDamage" then
		prefix = "-"
	end
	label.Text = prefix .. UiKit.FormatNumber(math.abs(amount))
	-- Random x jitter so stacked hits fan out instead of overprinting.
	local jitterX = math.random(-36, 36)
	label.Position = UDim2.fromOffset(screenPoint.X + jitterX, screenPoint.Y)
	local startY = screenPoint.Y
	local rise = if kind == "Crit" then 84 else 56
	UiKit.CancelTweens(label)
	local tween = UiKit.Tween(label, 0.8, {
		Position = UDim2.fromOffset(screenPoint.X + jitterX * 1.6, startY - rise),
		TextTransparency = 1,
		TextStrokeTransparency = 1,
	}, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	tween.Completed:Connect(function()
		label.Visible = false
		self._damageActive -= 1
		table.insert(self._damagePool, label)
	end)
	if kind == "PlayerDamage" then
		self:FlashDamage()
	end
end

-- Local-player convenience: numbers above your own character's head.
function HudUi.ShowSelfDamage(self: Hud, amount: number, kind: DamageKind?)
	local player = Players.LocalPlayer
	local character = player and player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		self:ShowDamage(root.Position + Vector3.new(0, 3, 0), amount, kind)
	end
end

function HudUi.Destroy(self: Hud)
	for _, connection in self._humanoidConnections do
		connection:Disconnect()
	end
	if self._pulseConnection then
		self._pulseConnection:Disconnect()
		self._pulseConnection = nil
	end
	self._healthBar:Destroy()
	self._energyBar:Destroy()
	self._xpBar:Destroy()
	self._bossBar:Destroy()
	self._maid:Destroy()
end

return HudUi
