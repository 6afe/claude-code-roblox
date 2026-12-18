--!strict
--[[
	MobileControlsUi.luau — touch buttons for the anime game (attack, dash,
	skills, jump, context interact).

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local mobile = MobileControlsUi.Init({
			Parent = playerGui,
			Buttons = {
				{ Id = "Attack", Label = "ATK", Size = 84, Slot = "Primary" },
				{ Id = "Dash", Label = "DASH", Size = 64, Slot = "Left" },
				{ Id = "Skill1", Label = "Q", Size = 64, Slot = "Top" },
				{ Id = "Skill2", Label = "E", Size = 64, Slot = "TopLeft" },
				{ Id = "Jump", Label = "JUMP", Size = 64, Slot = "Bottom" },
			},
			OnAction = function(buttonId, phase) -- "Began" | "Ended"
				-- Same intent path as keyboard/hotbar; server validates.
			end,
		})
		mobile:ShowInteract("Talk") / mobile:HideInteract()
		mobile:SetCooldown("Dash", 0.5) -- fraction overlay, display only

	Rules:
	- Visibility follows LAST INPUT TYPE, not TouchEnabled alone: a touch
	  laptop player using mouse/keyboard must not get thumb buttons, and a
	  phone player who taps once must. Listen to LastInputTypeChanged.
	- Movement stays on Roblox's default thumbstick (left side); this
	  module owns only the right-side action cluster. Do not build a
	  second joystick — two movement inputs fight and both feel broken.
	  If you replace the default jump button, disable it via
	  StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType... ) / PlayerModule
	  in your bootstrap, not from here.
	- Buttons are >=64px design size, semi-transparent, anchored to the
	  bottom-right with safe-area margins, arranged in an arc around the
	  primary attack button (thumb reach). Multi-touch: each button tracks
	  its own touch via InputBegan/InputEnded, so holding Attack while
	  tapping Dash works — Activated alone cannot express hold/release.
	- Phase "Ended" fires on touch end AND on touch sliding off the
	  button, so a held charge ability never sticks on.
]]

local UserInputService = game:GetService("UserInputService")

local UiKit = require(script.Parent.UiKit)

local MobileControlsUi = {}
MobileControlsUi.__index = MobileControlsUi

export type MobileButtonDef = {
	Id: string,
	Label: string,
	Size: number?, -- design px, default 64, primary 84
	Slot: string, -- "Primary" | "Left" | "Top" | "TopLeft" | "Bottom"
}

type MobileButton = {
	Def: MobileButtonDef,
	Button: TextButton,
	Overlay: Frame,
	Held: boolean,
}

export type MobileControls = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_root: Frame,
		_buttons: { [string]: MobileButton },
		_onAction: (string, string) -> (),
		_interactButton: TextButton,
		_refreshVisibility: () -> (),
		_enabled: boolean,
	},
	MobileControlsUi
))

-- Arc offsets from the bottom-right corner (design px). Primary sits in
-- the natural thumb rest; satellites arc up-left, out of the hotbar zone
-- (bottom-center) and the menu buttons (top-right).
local SLOT_OFFSETS: { [string]: Vector2 } = {
	Primary = Vector2.new(-24, -110),
	Left = Vector2.new(-128, -96),
	Top = Vector2.new(-40, -214),
	TopLeft = Vector2.new(-140, -190),
	Bottom = Vector2.new(-118, -18),
}

function MobileControlsUi.Init(options: {
	Parent: Instance,
	Buttons: { MobileButtonDef },
	OnAction: (string, string) -> (),
}): MobileControls
	local colors = UiKit.Theme.Colors
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "MobileControls", 2)
	maid:Give(gui)

	local root = UiKit.Create("Frame", {
		Name = "TouchCluster",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Active = false,
		Visible = false,
	}, gui) :: Frame

	local self = setmetatable({
		_maid = maid,
		_gui = gui,
		_root = root,
		_buttons = {},
		_onAction = options.OnAction,
		_interactButton = nil :: any,
		_refreshVisibility = function() end,
		_enabled = true,
	}, MobileControlsUi)

	for _, def in options.Buttons do
		local size = def.Size or 64
		local offset = SLOT_OFFSETS[def.Slot] or SLOT_OFFSETS.Left
		local isPrimary = def.Slot == "Primary"
		local button = UiKit.Create("TextButton", {
			Name = "Touch_" .. def.Id,
			AnchorPoint = Vector2.new(1, 1),
			Position = UDim2.new(1, offset.X, 1, offset.Y),
			Size = UDim2.fromOffset(size, size),
			BackgroundColor3 = if isPrimary then colors.Primary else colors.Surface,
			BackgroundTransparency = if isPrimary then 0.25 else 0.35,
			BorderSizePixel = 0,
			Font = UiKit.Theme.Font,
			Text = def.Label,
			TextSize = if isPrimary then 18 else 14,
			TextColor3 = colors.TextPrimary,
			AutoButtonColor = false,
			Selectable = false, -- gamepad uses hotbar, not thumb buttons
			ClipsDescendants = true,
		}, root) :: TextButton
		-- Circular buttons: corner radius = half size.
		UiKit.Corner(button, UDim.new(0.5, 0))
		UiKit.Stroke(button, colors.Stroke, 1.5)

		local overlay = UiKit.Create("Frame", {
			Size = UDim2.fromScale(1, 0),
			BackgroundColor3 = colors.Overlay,
			BackgroundTransparency = 0.5,
			BorderSizePixel = 0,
			Active = false,
			ZIndex = 2,
		}, button) :: Frame

		local entry: MobileButton = {
			Def = def,
			Button = button,
			Overlay = overlay,
			Held = false,
		}
		self._buttons[def.Id] = entry

		maid:Give(button.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.Touch
				and input.UserInputType ~= Enum.UserInputType.MouseButton1
			then
				return
			end
			if entry.Held then
				return
			end
			entry.Held = true
			UiKit.Tween(button, 0.08, { BackgroundTransparency = 0.05 })
			self._onAction(def.Id, "Began")
		end))
		local function release()
			if not entry.Held then
				return
			end
			entry.Held = false
			UiKit.Tween(button, 0.12, {
				BackgroundTransparency = if isPrimary then 0.25 else 0.35,
			})
			self._onAction(def.Id, "Ended")
		end
		maid:Give(button.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.Touch
				or input.UserInputType == Enum.UserInputType.MouseButton1
			then
				release()
			end
		end))
		-- Sliding the thumb off must end a hold, or charge abilities stick.
		maid:Give(button.MouseLeave:Connect(release))
	end

	-- Context interact button: center-right, above the cluster, hidden
	-- until the game says something is interactable.
	local interact = UiKit.Button(root, "Interact", UDim2.fromOffset(150, 52))
	interact.AnchorPoint = Vector2.new(1, 0.5)
	interact.Position = UDim2.new(1, -24, 0.5, 60)
	interact.Visible = false
	interact.TextSize = 16
	self._interactButton = interact
	maid:Give(interact.Activated:Connect(function()
		self._onAction("Interact", "Began")
		self._onAction("Interact", "Ended")
	end))

	-- Show/hide by last input type (see header). Also re-check on enable.
	local function refreshVisibility()
		root.Visible = self._enabled and UiKit.IsTouchActive()
	end
	maid:Give(UserInputService.LastInputTypeChanged:Connect(refreshVisibility))
	-- PreferredInput is the primary signal (see UiKit.IsTouchActive).
	maid:Give(UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(refreshVisibility))
	refreshVisibility()
	self._refreshVisibility = refreshVisibility

	return self
end

function MobileControlsUi.SetEnabled(self: MobileControls, enabled: boolean)
	self._enabled = enabled
	if not enabled then
		-- Release every hold so nothing stays "pressed" while hidden
		-- (menus open, cutscene, death).
		for _, entry in self._buttons do
			if entry.Held then
				entry.Held = false
				self._onAction(entry.Def.Id, "Ended")
			end
		end
	end
	self._refreshVisibility()
end

function MobileControlsUi.ShowInteract(self: MobileControls, label: string)
	self._interactButton.Text = label
	self._interactButton.Visible = true
	UiKit.PopIn(self._interactButton, 0.15)
end

function MobileControlsUi.HideInteract(self: MobileControls)
	self._interactButton.Visible = false
end

-- Display-only cooldown fraction (0 = ready, 1 = just used). The server
-- still owns the real cooldown; this mirrors AbilityHotbarUi.
function MobileControlsUi.SetCooldown(self: MobileControls, buttonId: string, fraction: number)
	local entry = self._buttons[buttonId]
	if entry then
		entry.Overlay.Size = UDim2.fromScale(1, math.clamp(fraction, 0, 1))
	end
end

function MobileControlsUi.Destroy(self: MobileControls)
	self:SetEnabled(false)
	self._maid:Destroy()
end

return MobileControlsUi
