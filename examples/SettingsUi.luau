--!strict
--[[
	SettingsUi.luau — settings panel: toggles, sliders, segmented choices.

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local settings = SettingsUi.Init({
			Parent = playerGui,
			Values = savedSettings, -- merged over SettingsUi.Defaults
			OnChanged = function(key, value)
				applySetting(key, value)          -- audio/camera/UI scale
				SettingsRemote:FireServer(key, value) -- persist (server clamps)
			end,
			OnClose = function() menuStack:Pop() end,
		})
		settings:Open() / settings:Close() / settings:Toggle()
		local values = settings:GetValues()

	Persistence: Roblox has no client local-storage API for players, so
	settings live in the server profile (DataService) and are sent down on
	join. The server must clamp every value (a forged UiScale=100 or
	Sensitivity=-5 is a broken client, not an exploit — but clamp anyway;
	never let a settings value affect gameplay power, e.g. FOV/sensitivity
	are comfort, damage multipliers are not settings).

	Rows are data-driven: add a row to ROWS and it renders. Slider drag
	works with mouse and touch (InputBegan on the track + UserInputService
	Changed/Ended tracking the active drag), value label updates live and
	OnChanged fires on release for sliders (not 60x/sec while dragging),
	immediately for toggles/segmented.
]]

local GuiService = game:GetService("GuiService")
local UserInputService = game:GetService("UserInputService")

local UiKit = require(script.Parent.UiKit)

local SettingsUi = {}
SettingsUi.__index = SettingsUi

export type SettingValue = boolean | number | string
export type SettingsValues = { [string]: SettingValue }

SettingsUi.Defaults = {
	MusicEnabled = true,
	SfxEnabled = true,
	MusicVolume = 0.7,
	SfxVolume = 0.9,
	ScreenShake = true,
	DamageNumbers = true,
	AutoLockOn = false,
	CameraSensitivity = 1.0,
	UiScale = 1.0,
	Quality = "Auto",
} :: SettingsValues

type RowDef = {
	Key: string,
	Label: string,
	Kind: string, -- "Toggle" | "Slider" | "Segmented"
	Min: number?,
	Max: number?,
	Step: number?,
	Options: { string }?,
	Format: ((number) -> string)?,
}

local ROWS: { RowDef } = {
	{ Key = "MusicEnabled", Label = "Music", Kind = "Toggle" },
	{
		Key = "MusicVolume",
		Label = "Music volume",
		Kind = "Slider",
		Min = 0,
		Max = 1,
		Step = 0.05,
		Format = function(v)
			return tostring(math.floor(v * 100 + 0.5)) .. "%"
		end,
	},
	{ Key = "SfxEnabled", Label = "Sound effects", Kind = "Toggle" },
	{
		Key = "SfxVolume",
		Label = "SFX volume",
		Kind = "Slider",
		Min = 0,
		Max = 1,
		Step = 0.05,
		Format = function(v)
			return tostring(math.floor(v * 100 + 0.5)) .. "%"
		end,
	},
	{ Key = "ScreenShake", Label = "Screen shake", Kind = "Toggle" },
	{ Key = "DamageNumbers", Label = "Damage numbers", Kind = "Toggle" },
	{ Key = "AutoLockOn", Label = "Auto lock-on", Kind = "Toggle" },
	{
		Key = "CameraSensitivity",
		Label = "Camera sensitivity",
		Kind = "Slider",
		Min = 0.3,
		Max = 2.5,
		Step = 0.1,
		Format = function(v)
			return string.format("%.1fx", v)
		end,
	},
	{
		Key = "UiScale",
		Label = "UI size",
		Kind = "Slider",
		Min = 0.8,
		Max = 1.25,
		Step = 0.05,
		Format = function(v)
			return tostring(math.floor(v * 100 + 0.5)) .. "%"
		end,
	},
	{
		Key = "Quality",
		Label = "Graphics quality",
		Kind = "Segmented",
		Options = { "Low", "Auto", "High" },
	},
}

export type Settings = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_panel: CanvasGroup,
		_backdrop: TextButton,
		_values: SettingsValues,
		_onChanged: (string, SettingValue) -> (),
		_onClose: (() -> ())?,
		_open: boolean,
		_refreshers: { [string]: () -> () },
		_dragKey: string?,
		_dragTrack: Frame?,
		_dragRow: RowDef?,
		_resetArmed: boolean,
		_resetButton: TextButton,
	},
	SettingsUi
))

function SettingsUi.Init(options: {
	Parent: Instance,
	Values: SettingsValues?,
	OnChanged: (string, SettingValue) -> (),
	OnClose: (() -> ())?,
}): Settings
	local colors = UiKit.Theme.Colors
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "Settings", 10)
	maid:Give(gui)

	local values: SettingsValues = table.clone(SettingsUi.Defaults)
	if options.Values then
		for key, value in options.Values do
			if SettingsUi.Defaults[key] ~= nil and type(value) == type(SettingsUi.Defaults[key]) then
				values[key] = value
			end
		end
	end

	local backdrop = UiKit.Create("TextButton", {
		Name = "Backdrop",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = colors.Overlay,
		BackgroundTransparency = 0.45,
		Text = "",
		AutoButtonColor = false,
		Visible = false,
		Selectable = false,
	}, gui) :: TextButton

	local panel = UiKit.Panel(gui, UDim2.fromOffset(560, 600))
	panel.Visible = false
	maid:Give(UiKit.AttachResponsiveScale(panel, {
		Design = Vector2.new(760, 720),
		Min = 0.45,
		Max = 1.25,
	}))

	local title = UiKit.Label(panel, "Settings", 26)
	title.Position = UDim2.fromOffset(20, 14)
	title.Size = UDim2.fromOffset(200, 34)

	local closeButton = UiKit.Button(panel, "✕", UDim2.fromOffset(44, 44))
	closeButton.AnchorPoint = Vector2.new(1, 0)
	closeButton.Position = UDim2.new(1, -16, 0, 14)
	closeButton.TextSize = 18

	local scroll = UiKit.Create("ScrollingFrame", {
		Name = "SettingsRows",
		Position = UDim2.fromOffset(20, 68),
		Size = UDim2.new(1, -40, 1, -144),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 6,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(),
	}, panel) :: ScrollingFrame
	UiKit.Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 6),
	}, scroll)

	local resetButton = UiKit.Button(panel, "Reset to defaults", UDim2.fromOffset(220, 46))
	resetButton.AnchorPoint = Vector2.new(0.5, 1)
	resetButton.Position = UDim2.new(0.5, 0, 1, -16)

	local self = setmetatable({
		_maid = maid,
		_gui = gui,
		_panel = panel,
		_backdrop = backdrop,
		_values = values,
		_onChanged = options.OnChanged,
		_onClose = options.OnClose,
		_open = false,
		_refreshers = {},
		_dragKey = nil,
		_dragTrack = nil,
		_dragRow = nil,
		_resetArmed = false,
		_resetButton = resetButton,
	}, SettingsUi)

	for index, row in ROWS do
		self:_buildRow(scroll, row, index)
	end

	maid:Give(closeButton.Activated:Connect(function()
		self:Close()
	end))
	maid:Give(backdrop.Activated:Connect(function()
		self:Close()
	end))
	maid:Give(resetButton.Activated:Connect(function()
		if not self._resetArmed then
			self._resetArmed = true
			resetButton.Text = "Tap again to reset"
			task.delay(3, function()
				if self._resetArmed then
					self._resetArmed = false
					resetButton.Text = "Reset to defaults"
				end
			end)
			return
		end
		self._resetArmed = false
		resetButton.Text = "Reset to defaults"
		for key, defaultValue in SettingsUi.Defaults do
			if self._values[key] ~= defaultValue then
				self._values[key] = defaultValue
				self._onChanged(key, defaultValue)
			end
		end
		self:_refreshAll()
	end))
	-- Slider drag tracking (mouse + touch share this path).
	maid:Give(UserInputService.InputChanged:Connect(function(input)
		if not self._dragKey or not self._dragTrack then
			return
		end
		if input.UserInputType ~= Enum.UserInputType.MouseMovement
			and input.UserInputType ~= Enum.UserInputType.Touch
		then
			return
		end
		self:_dragTo(input.Position.X, false)
	end))
	maid:Give(UserInputService.InputEnded:Connect(function(input)
		if not self._dragKey then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
		then
			local key = self._dragKey
			self._dragKey = nil
			self._dragTrack = nil
			self._dragRow = nil
			-- Fire once on release: persistence writes stay cheap.
			self._onChanged(key, self._values[key])
		end
	end))
	maid:Give(UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if not self._open or gameProcessed then
			return
		end
		if input.KeyCode == Enum.KeyCode.Escape
			or input.KeyCode == Enum.KeyCode.ButtonB
		then
			self:Close()
		end
	end))

	return self
end

function SettingsUi._buildRow(self: Settings, parent: Instance, row: RowDef, layoutOrder: number)
	local colors = UiKit.Theme.Colors
	local frame = UiKit.Create("Frame", {
		Name = "Row_" .. row.Key,
		Size = UDim2.new(1, -8, 0, 52),
		BackgroundColor3 = colors.Surface,
		BorderSizePixel = 0,
		LayoutOrder = layoutOrder,
	}, parent) :: Frame
	UiKit.Corner(frame, UiKit.Theme.CornerSmall)

	local label = UiKit.Label(frame, row.Label, 16)
	label.Position = UDim2.fromOffset(14, 0)
	label.Size = UDim2.fromOffset(210, 52)

	if row.Kind == "Toggle" then
		local track = UiKit.Create("TextButton", {
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -14, 0.5, 0),
			Size = UDim2.fromOffset(64, 34),
			BackgroundColor3 = colors.SurfaceRaised,
			BorderSizePixel = 0,
			Text = "",
			AutoButtonColor = false,
			Selectable = true,
		}, frame) :: TextButton
		UiKit.Corner(track, UDim.new(0.5, 0))
		local knob = UiKit.Create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(26, 26),
			BackgroundColor3 = colors.TextPrimary,
			BorderSizePixel = 0,
		}, track) :: Frame
		UiKit.Corner(knob, UDim.new(0.5, 0))
		local function refresh()
			local on = self._values[row.Key] == true
			UiKit.Tween(track, 0.15, {
				BackgroundColor3 = if on then colors.Success else colors.SurfaceRaised,
			})
			UiKit.Tween(knob, 0.15, {
				Position = UDim2.new(if on then 1 else 0, if on then -17 else 17, 0.5, 0),
			})
		end
		self._refreshers[row.Key] = refresh
		refresh()
		self._maid:Give(track.Activated:Connect(function()
			local newValue = not (self._values[row.Key] == true)
			self._values[row.Key] = newValue
			refresh()
			self._onChanged(row.Key, newValue)
		end))
	elseif row.Kind == "Slider" then
		local track = UiKit.Create("Frame", {
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -84, 0.5, 0),
			Size = UDim2.fromOffset(190, 10),
			BackgroundColor3 = colors.Overlay,
			BorderSizePixel = 0,
		}, frame) :: Frame
		UiKit.Corner(track, UDim.new(0.5, 0))
		local fill = UiKit.Create("Frame", {
			Size = UDim2.fromScale(0.5, 1),
			BackgroundColor3 = colors.Primary,
			BorderSizePixel = 0,
		}, track) :: Frame
		UiKit.Corner(fill, UDim.new(0.5, 0))
		local knob = UiKit.Create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(24, 24),
			BackgroundColor3 = colors.TextPrimary,
			BorderSizePixel = 0,
			ZIndex = 2,
		}, track) :: Frame
		UiKit.Corner(knob, UDim.new(0.5, 0))
		-- Invisible fat hit-area: a 10px track is not a touch target.
		local hit = UiKit.Create("TextButton", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.new(1, 24, 0, 44),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
			Selectable = true,
			ZIndex = 3,
		}, track) :: TextButton
		local valueLabel = UiKit.Label(frame, "", 15, colors.TextSecondary)
		valueLabel.AnchorPoint = Vector2.new(1, 0.5)
		valueLabel.Position = UDim2.new(1, -14, 0.5, 0)
		valueLabel.Size = UDim2.fromOffset(58, 26)
		valueLabel.TextXAlignment = Enum.TextXAlignment.Right

		local minValue = row.Min or 0
		local maxValue = row.Max or 1
		local function refresh()
			local value = self._values[row.Key]
			local numeric = if type(value) == "number" then value else minValue
			local fraction = math.clamp((numeric - minValue) / (maxValue - minValue), 0, 1)
			fill.Size = UDim2.fromScale(fraction, 1)
			knob.Position = UDim2.fromScale(fraction, 0.5)
			valueLabel.Text = if row.Format then row.Format(numeric) else tostring(numeric)
		end
		self._refreshers[row.Key] = refresh
		refresh()
		self._maid:Give(hit.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.MouseButton1
				and input.UserInputType ~= Enum.UserInputType.Touch
			then
				return
			end
			self._dragKey = row.Key
			self._dragTrack = track
			self._dragRow = row
			self:_dragTo(input.Position.X, true)
		end))
	elseif row.Kind == "Segmented" then
		local options = row.Options or {}
		local buttons: { [string]: TextButton } = {}
		for index, option in options do
			local button = UiKit.Button(frame, option, UDim2.fromOffset(76, 36))
			button.AnchorPoint = Vector2.new(1, 0.5)
			button.Position = UDim2.new(1, -14 - (#options - index) * 82, 0.5, 0)
			button.TextSize = 14
			buttons[option] = button
			self._maid:Give(button.Activated:Connect(function()
				self._values[row.Key] = option
				self._refreshers[row.Key]()
				self._onChanged(row.Key, option)
			end))
		end
		self._refreshers[row.Key] = function()
			for option, button in buttons do
				if self._values[row.Key] == option then
					button.BackgroundColor3 = colors.Primary
					button.TextColor3 = colors.Background
				else
					button.BackgroundColor3 = colors.SurfaceRaised
					button.TextColor3 = colors.TextPrimary
				end
			end
		end
		self._refreshers[row.Key]()
	end
end

function SettingsUi._dragTo(self: Settings, screenX: number, _immediate: boolean)
	local track = self._dragTrack
	local row = self._dragRow
	if not track or not row then
		return
	end
	local minValue = row.Min or 0
	local maxValue = row.Max or 1
	local step = row.Step or 0.01
	local fraction = math.clamp(
		(screenX - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1),
		0,
		1
	)
	local raw = minValue + fraction * (maxValue - minValue)
	local snapped = math.clamp(math.floor(raw / step + 0.5) * step, minValue, maxValue)
	self._values[row.Key] = snapped
	local refresh = self._refreshers[row.Key]
	if refresh then
		refresh()
	end
end

function SettingsUi._refreshAll(self: Settings)
	for _, refresh in self._refreshers do
		refresh()
	end
end

function SettingsUi.GetValues(self: Settings): SettingsValues
	return table.clone(self._values)
end

function SettingsUi.SetValues(self: Settings, values: SettingsValues)
	for key, value in values do
		if SettingsUi.Defaults[key] ~= nil and type(value) == type(SettingsUi.Defaults[key]) then
			self._values[key] = value
		end
	end
	self:_refreshAll()
end

function SettingsUi.Open(self: Settings)
	if self._open then
		return
	end
	self._open = true
	self._backdrop.Visible = true
	self._panel.Visible = true
	UiKit.PopIn(self._panel)
end

function SettingsUi.Close(self: Settings)
	if not self._open then
		return
	end
	self._open = false
	self._resetArmed = false
	self._resetButton.Text = "Reset to defaults"
	GuiService.SelectedObject = nil
	UiKit.FadeOut(self._panel, 0.15, function()
		if not self._open then
			self._panel.Visible = false
			self._backdrop.Visible = false
		end
	end)
	if self._onClose then
		self._onClose()
	end
end

function SettingsUi.Toggle(self: Settings)
	if self._open then
		self:Close()
	else
		self:Open()
	end
end

function SettingsUi.IsOpen(self: Settings): boolean
	return self._open
end

function SettingsUi.Destroy(self: Settings)
	self._maid:Destroy()
end

return SettingsUi
