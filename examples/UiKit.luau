--!strict
--[[
	UiKit.luau — shared client UI foundation for an anime Roblox game.

	Client-only ModuleScript. Place with the other *Ui modules in
	StarterPlayerScripts/UI/ (Rojo: src/client/UI/UiKit.luau). The sibling
	modules require it as `script.Parent.UiKit`, so keep them together.

	What lives here (and only here):
	- Theme tokens: every color/font/radius/spacing value. Screens consume
	  tokens; a re-skin is one table edit, not find-and-replace archaeology.
	- Responsive scale: ONE UIScale per fixed-size cluster (panel, hotbar),
	  designed at 1280x720 and clamped. Full-screen HUD roots are NOT scaled
	  (elements anchor in scale space instead) — scaling a full-screen root
	  is how a portrait phone ends up with a 704px-wide HUD on a 390px screen.
	- Tween helpers with per-instance cancellation, so reopening a panel
	  mid-close-tween never fights the previous tween.
	- Component primitives: Panel, Label, Button (4 states + press pop),
	  Bar (fill + delayed "ghost" damage bar), Maid cleanup.
	- Formatting: compact numbers (1.2K / 3.4M), RichText escaping.

	Trust model: this is presentation only. Nothing here decides price,
	damage, ownership, or cooldown truth — screens render server snapshots
	and fire intent callbacks; the server validates everything.
]]

local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

local UiKit = {}

-- ---------------------------------------------------------------------------
-- Theme tokens (anime: deep navy surfaces, cyan/violet energy accents)
-- ---------------------------------------------------------------------------

UiKit.Theme = {
	Colors = {
		Background = Color3.fromRGB(16, 18, 28),
		Surface = Color3.fromRGB(26, 29, 44),
		SurfaceRaised = Color3.fromRGB(38, 42, 62),
		Stroke = Color3.fromRGB(72, 80, 115),
		Primary = Color3.fromRGB(56, 199, 255), -- energy cyan
		Accent = Color3.fromRGB(168, 92, 255), -- violet
		Success = Color3.fromRGB(74, 222, 128),
		Danger = Color3.fromRGB(255, 84, 96),
		Warning = Color3.fromRGB(255, 190, 64),
		Gold = Color3.fromRGB(255, 209, 102),
		TextPrimary = Color3.fromRGB(245, 247, 255),
		TextSecondary = Color3.fromRGB(170, 178, 205),
		TextDisabled = Color3.fromRGB(110, 116, 140),
		Health = Color3.fromRGB(74, 222, 128),
		HealthLow = Color3.fromRGB(255, 84, 96),
		Energy = Color3.fromRGB(56, 199, 255),
		Xp = Color3.fromRGB(168, 92, 255),
		Overlay = Color3.fromRGB(8, 9, 16),
	},
	Rarity = {
		Common = Color3.fromRGB(190, 196, 214),
		Rare = Color3.fromRGB(80, 170, 255),
		Epic = Color3.fromRGB(190, 100, 255),
		Legendary = Color3.fromRGB(255, 180, 60),
		Mythic = Color3.fromRGB(255, 80, 140),
	},
	Font = Enum.Font.GothamBold,
	FontBody = Enum.Font.Gotham,
	CornerRadius = UDim.new(0, 10),
	CornerSmall = UDim.new(0, 6),
	Spacing = 8,
	DesignSize = Vector2.new(1280, 720),
}

export type Maid = {
	Give: (Maid, any) -> (),
	Destroy: (Maid) -> (),
	_tasks: { any },
}

export type BarHandle = {
	Frame: Frame,
	Set: (BarHandle, number, boolean?) -> (),
	SetColor: (BarHandle, Color3) -> (),
	Destroy: (BarHandle) -> (),
	_fill: Frame,
	_ghost: Frame,
	_fraction: number,
}

-- ---------------------------------------------------------------------------
-- Cleanup (Maid): every screen owns one; Destroy disconnects/destroys all.
-- Leaked connections on respawn/menu reopen are the #1 client memory bug.
-- ---------------------------------------------------------------------------

function UiKit.NewMaid(): Maid
	local maid: Maid = {
		_tasks = {},
		Give = function(self: Maid, task: any)
			table.insert(self._tasks, task)
		end,
		Destroy = function(self: Maid)
			for i = #self._tasks, 1, -1 do
				local task = self._tasks[i]
				if typeof(task) == "RBXScriptConnection" then
					task:Disconnect()
				elseif typeof(task) == "Instance" then
					task:Destroy()
				elseif type(task) == "function" then
					task()
				end
			end
			table.clear(self._tasks)
		end,
	}
	return maid
end

-- ---------------------------------------------------------------------------
-- Instance construction
-- ---------------------------------------------------------------------------

function UiKit.Create(className: string, props: { [string]: any }, parent: Instance?): Instance
	local instance = Instance.new(className)
	for key, value in props do
		(instance :: any)[key] = value
	end
	if parent then
		instance.Parent = parent
	end
	return instance
end

function UiKit.Corner(parent: Instance, radius: UDim?): UICorner
	return UiKit.Create("UICorner", {
		CornerRadius = radius or UiKit.Theme.CornerRadius,
	}, parent) :: UICorner
end

function UiKit.Stroke(parent: Instance, color: Color3?, thickness: number?): UIStroke
	return UiKit.Create("UIStroke", {
		Color = color or UiKit.Theme.Colors.Stroke,
		Thickness = thickness or 1.5,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, parent) :: UIStroke
end

function UiKit.Padding(parent: Instance, pixels: number): UIPadding
	local pad = UDim.new(0, pixels)
	return UiKit.Create("UIPadding", {
		PaddingTop = pad,
		PaddingBottom = pad,
		PaddingLeft = pad,
		PaddingRight = pad,
	}, parent) :: UIPadding
end

function UiKit.Label(parent: Instance, text: string, textSize: number, color: Color3?): TextLabel
	return UiKit.Create("TextLabel", {
		BackgroundTransparency = 1,
		Font = UiKit.Theme.Font,
		Text = text,
		TextSize = textSize,
		TextColor3 = color or UiKit.Theme.Colors.TextPrimary,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
	}, parent) :: TextLabel
end

-- Panel: CanvasGroup so the whole subtree can fade as one (GroupTransparency).
function UiKit.Panel(parent: Instance, size: UDim2): CanvasGroup
	local panel = UiKit.Create("CanvasGroup", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = size,
		BackgroundColor3 = UiKit.Theme.Colors.Background,
		BackgroundTransparency = 0.05,
		BorderSizePixel = 0,
		ClipsDescendants = true,
	}, parent) :: CanvasGroup
	UiKit.Corner(panel)
	UiKit.Stroke(panel)
	-- Never let a panel exceed the screen on a small phone; it scrolls inside.
	UiKit.Create("UISizeConstraint", {
		MaxSize = Vector2.new(980, 640),
		MinSize = Vector2.new(280, 200),
	}, panel)
	return panel
end

-- ---------------------------------------------------------------------------
-- Tween helpers (cancel-before-start per instance)
-- ---------------------------------------------------------------------------

local activeTweens: { [Instance]: { Tween } } = {}

function UiKit.CancelTweens(instance: Instance)
	local list = activeTweens[instance]
	if list then
		for _, tween in list do
			tween:Cancel()
		end
		activeTweens[instance] = nil
	end
end

function UiKit.Tween(
	instance: Instance,
	duration: number,
	props: { [string]: any },
	style: Enum.EasingStyle?,
	direction: Enum.EasingDirection?
): Tween
	UiKit.CancelTweens(instance)
	local info = TweenInfo.new(
		duration,
		style or Enum.EasingStyle.Quad,
		direction or Enum.EasingDirection.Out
	)
	local tween = TweenService:Create(instance, info, props)
	activeTweens[instance] = { tween }
	tween.Completed:Connect(function()
		if activeTweens[instance] and activeTweens[instance][1] == tween then
			activeTweens[instance] = nil
		end
	end)
	tween:Play()
	return tween
end

-- Pop-in for panels/toasts: scale 0.92 -> 1 + fade. Needs a UIScale child;
-- created on demand. Layout-controlled frames must not use this (animate a
-- child instead — UIListLayout wins over Position/Size tweens).
function UiKit.PopIn(frame: GuiObject, duration: number?)
	local scale = frame:FindFirstChildOfClass("UIScale")
	if not scale then
		scale = UiKit.Create("UIScale", { Scale = 1 }, frame) :: UIScale
	end
	scale.Scale = 0.92
	UiKit.Tween(scale, duration or 0.18, { Scale = 1 }, Enum.EasingStyle.Back)
	if frame:IsA("CanvasGroup") then
		frame.GroupTransparency = 1
		UiKit.Tween(frame, duration or 0.18, { GroupTransparency = 0 })
	end
end

function UiKit.FadeOut(frame: CanvasGroup, duration: number?, onDone: (() -> ())?)
	local tween = UiKit.Tween(frame, duration or 0.15, { GroupTransparency = 1 })
	tween.Completed:Connect(function(state)
		if state == Enum.PlaybackState.Completed and onDone then
			onDone()
		end
	end)
end

-- ---------------------------------------------------------------------------
-- Button with normal/hover/pressed/disabled states + press pop.
-- Returns the button; caller connects Activated. SetEnabled via attribute
-- so state survives hover tweens: button:SetAttribute("Enabled", false).
-- ---------------------------------------------------------------------------

function UiKit.Button(parent: Instance, text: string, size: UDim2): TextButton
	local colors = UiKit.Theme.Colors
	local button = UiKit.Create("TextButton", {
		Size = size,
		BackgroundColor3 = colors.SurfaceRaised,
		BorderSizePixel = 0,
		Font = UiKit.Theme.Font,
		Text = text,
		TextSize = 16,
		TextColor3 = colors.TextPrimary,
		AutoButtonColor = false,
		Selectable = true,
	}, parent) :: TextButton
	UiKit.Corner(button, UiKit.Theme.CornerSmall)
	UiKit.Stroke(button)
	button:SetAttribute("Enabled", true)

	local scale = UiKit.Create("UIScale", { Scale = 1 }, button) :: UIScale
	local function refresh()
		if button:GetAttribute("Enabled") == false then
			button.BackgroundColor3 = colors.Surface
			button.TextColor3 = colors.TextDisabled
		else
			button.TextColor3 = colors.TextPrimary
		end
	end
	button:GetAttributeChangedSignal("Enabled"):Connect(refresh)
	button.MouseEnter:Connect(function()
		if button:GetAttribute("Enabled") ~= false then
			UiKit.Tween(button, 0.12, { BackgroundColor3 = colors.Stroke })
		end
	end)
	button.MouseLeave:Connect(function()
		UiKit.Tween(button, 0.12, { BackgroundColor3 = colors.SurfaceRaised })
		UiKit.Tween(scale, 0.12, { Scale = 1 })
	end)
	button.MouseButton1Down:Connect(function()
		if button:GetAttribute("Enabled") ~= false then
			UiKit.Tween(scale, 0.08, { Scale = 0.94 })
		end
	end)
	button.MouseButton1Up:Connect(function()
		UiKit.Tween(scale, 0.12, { Scale = 1 }, Enum.EasingStyle.Back)
	end)
	refresh()
	return button
end

function UiKit.SetButtonEnabled(button: TextButton, enabled: boolean)
	button:SetAttribute("Enabled", enabled)
	button.Active = enabled
end

-- ---------------------------------------------------------------------------
-- Bar: fill + delayed ghost (the pale segment that drains after damage,
-- so players read "how much did that hit take"). Fraction is clamped;
-- NaN/inf from a bad server payload renders as empty, never as a crash.
-- ---------------------------------------------------------------------------

function UiKit.Bar(parent: Instance, size: UDim2, fillColor: Color3): BarHandle
	local colors = UiKit.Theme.Colors
	local frame = UiKit.Create("Frame", {
		Size = size,
		BackgroundColor3 = colors.Overlay,
		BackgroundTransparency = 0.25,
		BorderSizePixel = 0,
		ClipsDescendants = true,
	}, parent) :: Frame
	UiKit.Corner(frame, UDim.new(0, 5))
	UiKit.Stroke(frame, colors.Stroke, 1)

	local ghost = UiKit.Create("Frame", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.fromRGB(255, 240, 220),
		BackgroundTransparency = 0.35,
		BorderSizePixel = 0,
		ZIndex = 1,
	}, frame) :: Frame
	local fill = UiKit.Create("Frame", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = fillColor,
		BorderSizePixel = 0,
		ZIndex = 2,
	}, frame) :: Frame
	-- Gloss strip: cheap anime sheen, no image asset needed.
	UiKit.Create("Frame", {
		Size = UDim2.fromScale(1, 0.45),
		BackgroundColor3 = Color3.fromRGB(255, 255, 255),
		BackgroundTransparency = 0.78,
		BorderSizePixel = 0,
		ZIndex = 3,
	}, fill)

	local handle: BarHandle = {
		Frame = frame,
		_fill = fill,
		_ghost = ghost,
		_fraction = 1,
		Set = function(self: BarHandle, fraction: number, instant: boolean?)
			if fraction ~= fraction or fraction == math.huge or fraction == -math.huge then
				fraction = 0
			end
			fraction = math.clamp(fraction, 0, 1)
			local previous = self._fraction
			self._fraction = fraction
			if instant then
				UiKit.CancelTweens(self._fill)
				UiKit.CancelTweens(self._ghost)
				self._fill.Size = UDim2.fromScale(fraction, 1)
				self._ghost.Size = UDim2.fromScale(fraction, 1)
				return
			end
			UiKit.Tween(self._fill, 0.15, { Size = UDim2.fromScale(fraction, 1) })
			if fraction < previous then
				-- Damage: ghost holds, then drains to the new value.
				task.delay(0.45, function()
					if self._fraction == fraction then
						UiKit.Tween(self._ghost, 0.5, { Size = UDim2.fromScale(fraction, 1) })
					end
				end)
			else
				UiKit.Tween(self._ghost, 0.15, { Size = UDim2.fromScale(fraction, 1) })
			end
		end,
		SetColor = function(self: BarHandle, color: Color3)
			self._fill.BackgroundColor3 = color
		end,
		Destroy = function(self: BarHandle)
			UiKit.CancelTweens(self._fill)
			UiKit.CancelTweens(self._ghost)
			self.Frame:Destroy()
		end,
	}
	return handle
end

-- ---------------------------------------------------------------------------
-- ScreenGui layers + responsive scale
-- Layer map (DisplayOrder): HUD 1, MobileControls 2, Hotbar 3, Menus 10,
-- Dialogs 20, Toasts 30. ResetOnSpawn=false everywhere: respawn must not
-- wipe menu state or duplicate ScreenGuis.
-- ---------------------------------------------------------------------------

function UiKit.ScreenGui(parent: Instance, name: string, displayOrder: number): ScreenGui
	local gui = UiKit.Create("ScreenGui", {
		Name = name,
		ResetOnSpawn = false,
		DisplayOrder = displayOrder,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		IgnoreGuiInset = false,
	}, parent) :: ScreenGui
	return gui
end

export type ScaleOptions = {
	Design: Vector2?, -- reference size the cluster was laid out at
	Min: number?,
	Max: number?,
	Mode: string?, -- "Fit" (min axis) | "Width" | "Height"
	UserMultiplier: number?, -- settings UI-scale slider, 0.8..1.25
}

-- Attach one UIScale to a fixed-size cluster. Returns a disconnect function.
-- Rules: scale = clamp(axisRatio, Min, Max) * userMultiplier. Min 0.45 lets
-- a 720px panel fit a 390px phone; Max 1.4 stops TV ballooning. Text inside
-- uses fixed TextSize, so it scales with the cluster predictably.
function UiKit.AttachResponsiveScale(root: GuiObject, options: ScaleOptions?): () -> ()
	local opts: ScaleOptions = options or {}
	local design = opts.Design or UiKit.Theme.DesignSize
	local minScale = opts.Min or 0.45
	local maxScale = opts.Max or 1.4
	local mode = opts.Mode or "Fit"
	local userMultiplier = opts.UserMultiplier or 1

	local scale = root:FindFirstChildOfClass("UIScale")
	if not scale then
		scale = UiKit.Create("UIScale", { Scale = 1 }, root) :: UIScale
	end

	local function update()
		local camera = workspace.CurrentCamera
		if not camera then
			return
		end
		local viewport = camera.ViewportSize
		if viewport.X <= 0 or viewport.Y <= 0 then
			return
		end
		local ratio: number
		if mode == "Width" then
			ratio = viewport.X / design.X
		elseif mode == "Height" then
			ratio = viewport.Y / design.Y
		else
			ratio = math.min(viewport.X / design.X, viewport.Y / design.Y)
		end
		scale.Scale = math.clamp(ratio, minScale, maxScale) * userMultiplier
	end

	local connection: RBXScriptConnection? = nil
	local camera = workspace.CurrentCamera
	if camera then
		connection = camera:GetPropertyChangedSignal("ViewportSize"):Connect(update)
	end
	update()
	return function()
		if connection then
			connection:Disconnect()
		end
	end
end

-- Device class from viewport + input, for layout decisions (columns, sizes).
-- TouchEnabled alone lies (touch laptops); last-input type is the truth for
-- "show mobile controls", viewport shape is the truth for layout.
function UiKit.DeviceClass(): string
	if GuiService:IsTenFootInterface() then
		return "TenFoot"
	end
	local camera = workspace.CurrentCamera
	local viewport = camera and camera.ViewportSize or Vector2.new(1280, 720)
	local shortest = math.min(viewport.X, viewport.Y)
	if shortest < 500 then
		if viewport.Y > viewport.X then
			return "PhonePortrait"
		end
		return "PhoneLandscape"
	end
	if shortest < 900 then
		return "Tablet"
	end
	return "Desktop"
end

-- UserInputService.PreferredInput is the current API for "is the player
-- mainly on touch"; it handles hybrid devices and updates on switch. Fall
-- back to the old last-input heuristic only if the property is missing.
function UiKit.IsTouchActive(): boolean
	local okPref, preferred = pcall(function()
		return (UserInputService :: any).PreferredInput
	end)
	if okPref and preferred ~= nil then
		return preferred == Enum.PreferredInput.Touch
	end
	if not UserInputService.TouchEnabled then
		return false
	end
	local last = UserInputService:GetLastInputType()
	return last == Enum.UserInputType.Touch
		or last == Enum.UserInputType.None
end

-- Safe-area padding (topbar + notch) in pixels, for IgnoreGuiInset roots.
function UiKit.GuiInset(): (number, number)
	local topLeft = GuiService:GetGuiInset()
	return topLeft.X, topLeft.Y
end

-- ---------------------------------------------------------------------------
-- Formatting
-- ---------------------------------------------------------------------------

function UiKit.FormatNumber(value: number): string
	local sign = ""
	if value < 0 then
		sign = "-"
		value = -value
	end
	if value >= 1e9 then
		return string.format("%s%.2fB", sign, value / 1e9)
	end
	if value >= 1e6 then
		return string.format("%s%.2fM", sign, value / 1e6)
	end
	if value >= 1e3 then
		return string.format("%s%.1fK", sign, value / 1e3)
	end
	return sign .. tostring(math.floor(value + 0.5))
end

function UiKit.FormatCooldown(seconds: number): string
	if seconds >= 60 then
		return string.format("%d:%02d", math.floor(seconds / 60), math.floor(seconds % 60))
	end
	if seconds >= 10 then
		return tostring(math.ceil(seconds))
	end
	return string.format("%.1f", seconds)
end

-- Escape player-supplied text before it enters a RichText label.
function UiKit.EscapeRichText(text: string): string
	local escaped = string.gsub(text, "&", "&amp;")
	escaped = string.gsub(escaped, "<", "&lt;")
	escaped = string.gsub(escaped, ">", "&gt;")
	escaped = string.gsub(escaped, '"', "&quot;")
	escaped = string.gsub(escaped, "'", "&apos;")
	return escaped
end

function UiKit.RarityColor(rarity: string): Color3
	return UiKit.Theme.Rarity[rarity] or UiKit.Theme.Rarity.Common
end

return UiKit
