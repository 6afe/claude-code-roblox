--!strict
--[[
	AbilityHotbarUi.luau — ability hotbar with cooldowns, costs, charges.

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local hotbar = AbilityHotbarUi.Init({
			Parent = playerGui,
			Abilities = {
				{ Id = "Slash", Name = "Slash", Icon = "rbxassetid://...", Key = Enum.KeyCode.One, Cost = 0 },
				{ Id = "Dash", Name = "Dash", Icon = "", Key = Enum.KeyCode.Q, Cost = 20 },
				{ Id = "Ult", Name = "Ultimate", Icon = "", Key = Enum.KeyCode.R, Cost = 100 },
			},
			OnActivate = function(abilityId)
				-- Intent only. Server checks cooldown/energy/range and
				-- replies with the authoritative remaining cooldown.
				AbilityRemote:FireServer(abilityId)
			end,
		})
		hotbar:StartCooldown("Dash", serverRemainingSeconds, totalSeconds)
		hotbar:SetEnergy(energy)        -- dims slots you cannot afford
		hotbar:SetLocked("Ult", true)   -- not unlocked yet
		hotbar:SetCharges("Dash", 1, 2) -- charge-based abilities

	Cooldown truth: the SERVER owns cooldowns. StartCooldown takes the
	server-sent REMAINING time and counts down locally for display only;
	pressing early still sends intent and the server rejects it (with a
	fresh remaining time, which re-syncs the display). Never gate the
	press on the local timer — drift would eat real inputs.

	Rendering: one throttled update loop (~30Hz) runs ONLY while at least
	one cooldown is active. Cooldown overlay drains top-down with a
	countdown label; icon desaturates; cost turns red when unaffordable.
	Slots are 64px at design scale (>=44px touch target after scaling),
	anchored bottom-center; on touch devices MobileControlsUi mirrors the
	same abilities as thumb buttons — both call the same OnActivate.
]]

local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")

local UiKit = require(script.Parent.UiKit)

local AbilityHotbarUi = {}
AbilityHotbarUi.__index = AbilityHotbarUi

export type AbilityDef = {
	Id: string,
	Name: string,
	Icon: string, -- "" renders the name initial instead
	Key: Enum.KeyCode?,
	Cost: number?,
}

type Slot = {
	Def: AbilityDef,
	Button: TextButton,
	Icon: ImageLabel,
	Overlay: Frame,
	Countdown: TextLabel,
	CostLabel: TextLabel,
	ChargesLabel: TextLabel,
	LockLabel: TextLabel,
	CooldownEndsAt: number, -- os.clock() deadline, display only
	CooldownTotal: number,
	Locked: boolean,
}

export type Hotbar = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_slots: { [string]: Slot },
		_order: { string },
		_onActivate: (string) -> (),
		_energy: number,
		_updateConnection: RBXScriptConnection?,
		_accumulator: number,
	},
	AbilityHotbarUi
))

local SLOT_SIZE = 64
local SLOT_GAP = 8

function AbilityHotbarUi.Init(options: {
	Parent: Instance,
	Abilities: { AbilityDef },
	OnActivate: (string) -> (),
}): Hotbar
	local colors = UiKit.Theme.Colors
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "AbilityHotbar", 3)
	maid:Give(gui)

	local count = #options.Abilities
	local width = count * SLOT_SIZE + math.max(0, count - 1) * SLOT_GAP
	local root = UiKit.Create("Frame", {
		Name = "HotbarRoot",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -14),
		Size = UDim2.fromOffset(width, SLOT_SIZE + 18),
		BackgroundTransparency = 1,
	}, gui) :: Frame
	-- Scale the cluster (not the screen): small phones shrink slots toward
	-- the 44px floor, TVs cap at 1.3x. Min keeps 6 slots on a 390px phone.
	maid:Give(UiKit.AttachResponsiveScale(root, {
		Design = Vector2.new(math.max(width, 480), 720),
		Mode = "Width",
		Min = 0.62,
		Max = 1.3,
	}))

	local self = setmetatable({
		_maid = maid,
		_gui = gui,
		_slots = {},
		_order = {},
		_onActivate = options.OnActivate,
		_energy = math.huge,
		_updateConnection = nil,
		_accumulator = 0,
	}, AbilityHotbarUi)

	for index, def in options.Abilities do
		table.insert(self._order, def.Id)
		local button = UiKit.Create("TextButton", {
			Name = "Slot_" .. def.Id,
			Position = UDim2.fromOffset((index - 1) * (SLOT_SIZE + SLOT_GAP), 18),
			Size = UDim2.fromOffset(SLOT_SIZE, SLOT_SIZE),
			BackgroundColor3 = colors.Surface,
			BackgroundTransparency = 0.12,
			BorderSizePixel = 0,
			Text = "",
			AutoButtonColor = false,
			Selectable = true,
			ClipsDescendants = true,
		}, root) :: TextButton
		UiKit.Corner(button)
		UiKit.Stroke(button, colors.Stroke, 1.5)

		local icon = UiKit.Create("ImageLabel", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Image = def.Icon,
			ScaleType = Enum.ScaleType.Crop,
			Active = false,
		}, button) :: ImageLabel
		if def.Icon == "" then
			local initial = UiKit.Label(button, string.sub(def.Name, 1, 1), 30, colors.Primary)
			initial.Size = UDim2.fromScale(1, 1)
			initial.TextXAlignment = Enum.TextXAlignment.Center
		end

		-- Cooldown overlay: anchored top, height = remaining fraction.
		local overlay = UiKit.Create("Frame", {
			Size = UDim2.fromScale(1, 0),
			BackgroundColor3 = colors.Overlay,
			BackgroundTransparency = 0.45,
			BorderSizePixel = 0,
			Active = false,
			ZIndex = 2,
		}, button) :: Frame

		local countdown = UiKit.Label(button, "", 20)
		countdown.Size = UDim2.fromScale(1, 1)
		countdown.TextXAlignment = Enum.TextXAlignment.Center
		countdown.ZIndex = 3
		countdown.Visible = false

		local nameLabel = UiKit.Label(root, def.Name, 12, colors.TextSecondary)
		nameLabel.Position = UDim2.fromOffset((index - 1) * (SLOT_SIZE + SLOT_GAP), 0)
		nameLabel.Size = UDim2.fromOffset(SLOT_SIZE, 16)
		nameLabel.TextXAlignment = Enum.TextXAlignment.Center
		nameLabel.TextTruncate = Enum.TextTruncate.AtEnd

		local keyLabel = UiKit.Label(button, "", 12, colors.TextSecondary)
		keyLabel.Position = UDim2.fromOffset(5, 3)
		keyLabel.Size = UDim2.fromOffset(28, 16)
		keyLabel.ZIndex = 3
		if def.Key then
			keyLabel.Text = def.Key.Name
		end

		local costLabel = UiKit.Label(button, "", 13, colors.Energy)
		costLabel.AnchorPoint = Vector2.new(1, 1)
		costLabel.Position = UDim2.new(1, -5, 1, -3)
		costLabel.Size = UDim2.fromOffset(36, 16)
		costLabel.TextXAlignment = Enum.TextXAlignment.Right
		costLabel.ZIndex = 3
		if def.Cost and def.Cost > 0 then
			costLabel.Text = tostring(def.Cost)
		end

		local chargesLabel = UiKit.Label(button, "", 14, colors.Gold)
		chargesLabel.AnchorPoint = Vector2.new(0, 1)
		chargesLabel.Position = UDim2.new(0, 5, 1, -3)
		chargesLabel.Size = UDim2.fromOffset(30, 16)
		chargesLabel.ZIndex = 3

		local lockLabel = UiKit.Label(button, "LOCKED", 13, colors.TextSecondary)
		lockLabel.Size = UDim2.fromScale(1, 1)
		lockLabel.TextXAlignment = Enum.TextXAlignment.Center
		lockLabel.ZIndex = 4
		lockLabel.Visible = false

		local slot: Slot = {
			Def = def,
			Button = button,
			Icon = icon,
			Overlay = overlay,
			Countdown = countdown,
			CostLabel = costLabel,
			ChargesLabel = chargesLabel,
			LockLabel = lockLabel,
			CooldownEndsAt = 0,
			CooldownTotal = 0,
			Locked = false,
		}
		self._slots[def.Id] = slot

		maid:Give(button.Activated:Connect(function()
			self:_press(def.Id)
		end))
	end

	-- Keyboard: ignore when typing in chat/search (gameProcessed) and
	-- ignore key repeat (holding Q must not machine-gun intent).
	maid:Give(UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		if input.UserInputType ~= Enum.UserInputType.Keyboard then
			return
		end
		for _, abilityId in self._order do
			local slot = self._slots[abilityId]
			if slot.Def.Key and input.KeyCode == slot.Def.Key then
				self:_press(abilityId)
			end
		end
	end))

	return self
end

function AbilityHotbarUi._press(self: Hotbar, abilityId: string)
	local slot = self._slots[abilityId]
	if not slot or slot.Locked then
		return
	end
	-- Press pop even on cooldown: feedback that the input registered.
	local scale = slot.Button:FindFirstChildOfClass("UIScale")
	if not scale then
		scale = UiKit.Create("UIScale", { Scale = 1 }, slot.Button) :: UIScale
	end
	scale.Scale = 0.9
	UiKit.Tween(scale, 0.16, { Scale = 1 }, Enum.EasingStyle.Back)
	-- Always send intent; server is the cooldown/energy authority.
	self._onActivate(abilityId)
end

function AbilityHotbarUi.StartCooldown(
	self: Hotbar,
	abilityId: string,
	remainingSeconds: number,
	totalSeconds: number?
)
	local slot = self._slots[abilityId]
	if not slot then
		return
	end
	remainingSeconds = math.max(0, remainingSeconds)
	slot.CooldownEndsAt = os.clock() + remainingSeconds
	slot.CooldownTotal = math.max(totalSeconds or remainingSeconds, 0.01)
	self:_refreshSlot(slot)
	self:_ensureUpdateLoop()
end

function AbilityHotbarUi.ClearCooldown(self: Hotbar, abilityId: string)
	local slot = self._slots[abilityId]
	if slot then
		slot.CooldownEndsAt = 0
		self:_refreshSlot(slot)
	end
end

function AbilityHotbarUi.SetEnergy(self: Hotbar, energy: number)
	self._energy = energy
	for _, slot in self._slots do
		self:_refreshAffordability(slot)
	end
end

function AbilityHotbarUi.SetLocked(self: Hotbar, abilityId: string, locked: boolean)
	local slot = self._slots[abilityId]
	if not slot then
		return
	end
	slot.Locked = locked
	slot.LockLabel.Visible = locked
	slot.Icon.ImageTransparency = if locked then 0.6 else 0
end

function AbilityHotbarUi.SetCharges(self: Hotbar, abilityId: string, charges: number, maxCharges: number)
	local slot = self._slots[abilityId]
	if not slot then
		return
	end
	if maxCharges > 1 then
		slot.ChargesLabel.Text = string.format("%d/%d", charges, maxCharges)
	else
		slot.ChargesLabel.Text = ""
	end
end

function AbilityHotbarUi._refreshAffordability(self: Hotbar, slot: Slot)
	local cost = slot.Def.Cost or 0
	if cost > 0 and self._energy < cost then
		slot.CostLabel.TextColor3 = UiKit.Theme.Colors.Danger
		slot.Icon.ImageColor3 = Color3.fromRGB(120, 125, 145)
	else
		slot.CostLabel.TextColor3 = UiKit.Theme.Colors.Energy
		slot.Icon.ImageColor3 = Color3.fromRGB(255, 255, 255)
	end
end

function AbilityHotbarUi._refreshSlot(self: Hotbar, slot: Slot)
	local remaining = slot.CooldownEndsAt - os.clock()
	if remaining <= 0 then
		slot.Overlay.Size = UDim2.fromScale(1, 0)
		slot.Countdown.Visible = false
		self:_refreshAffordability(slot)
		return
	end
	local fraction = math.clamp(remaining / slot.CooldownTotal, 0, 1)
	slot.Overlay.Size = UDim2.fromScale(1, fraction)
	slot.Countdown.Visible = true
	slot.Countdown.Text = UiKit.FormatCooldown(remaining)
	slot.Icon.ImageColor3 = Color3.fromRGB(120, 125, 145)
end

function AbilityHotbarUi._ensureUpdateLoop(self: Hotbar)
	if self._updateConnection then
		return
	end
	self._accumulator = 0
	self._updateConnection = RunService.RenderStepped:Connect(function(delta)
		self._accumulator += delta
		if self._accumulator < 1 / 30 then
			return
		end
		self._accumulator = 0
		local anyActive = false
		for _, slot in self._slots do
			if slot.CooldownEndsAt > os.clock() then
				anyActive = true
			end
			self:_refreshSlot(slot)
		end
		if not anyActive and self._updateConnection then
			-- Idle hotbar costs zero per-frame work.
			self._updateConnection:Disconnect()
			self._updateConnection = nil
		end
	end)
end

function AbilityHotbarUi.Destroy(self: Hotbar)
	if self._updateConnection then
		self._updateConnection:Disconnect()
		self._updateConnection = nil
	end
	self._maid:Destroy()
end

return AbilityHotbarUi
