--!strict
--[[
	DialogueUi.luau — NPC dialogue / tutorial text with choices.

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local dialogue = DialogueUi.Init({
			Parent = playerGui,
			OnAdvance = function() DialogueRequest:FireServer("Next") end,
			OnChoice = function(choiceId)
				DialogueRequest:FireServer("Choice", choiceId)
			end,
		})
		-- server snapshot drives every line:
		dialogue:Show({ Speaker = "Elder", Text = "...", Choices = {
			{ Id = "accept", Text = "I'll help." },
			{ Id = "decline", Text = "Not now." },
		} })

	Trust model: lines and choice ids render the server snapshot;
	advance/choice are intents the server re-validates (quest state,
	distance to NPC, step index). The client never decides which
	line comes next or what a choice grants. Text is RichText-escaped
	(server/localization strings are not markup) and length-capped.

	Polish rules baked in:
	- Typewriter with tap-to-complete, then tap-to-advance: one
	  button, two meanings, the order players expect. Choices only
	  appear after the line completes (or is skipped to complete).
	- Reduced-motion / text-speed settings are first-class:
	  SetTextSpeed(0) renders instantly; never force animation on a
	  player who turned it off.
	- Bottom-anchored scale-space panel (thumb-safe, never covers
	  the character center), one responsive UIScale on the cluster,
	  speaker name + initial-letter portrait (no asset dependency).
	- Generation counter cancels stale typewriter loops when a new
	  line replaces the old one mid-type — no interleaved letters.
]]

local UiKit = require(script.Parent.UiKit)

export type Choice = { Id: string, Text: string }
export type Line = {
	Speaker: string,
	Text: string,
	Choices: { Choice }?,
}

export type Options = {
	Parent: Instance,
	OnAdvance: () -> (),
	OnChoice: (choiceId: string) -> (),
	TextSpeed: number?, -- chars/sec; 0 = instant (reduced motion)
}

local DialogueUi = {}
DialogueUi.__index = DialogueUi

export type DialogueWindow = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_panel: CanvasGroup,
		_speaker: TextLabel,
		_portrait: TextLabel,
		_body: TextLabel,
		_hint: TextLabel,
		_choiceRow: Frame,
		_options: Options,
		_line: Line?,
		_shownChars: number,
		_complete: boolean,
		_generation: number,
		_textSpeed: number,
	},
	DialogueUi
))

local MAX_TEXT_CHARS = 500
local MAX_CHOICES = 4

function DialogueUi.Init(options: Options): DialogueWindow
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "Dialogue", 20)
	maid:Give(gui)

	local panel = UiKit.Panel(gui, UDim2.fromOffset(720, 190))
	panel.AnchorPoint = Vector2.new(0.5, 1)
	panel.Position = UDim2.new(0.5, 0, 1, -24)
	panel.Visible = false
	maid:Give(UiKit.AttachResponsiveScale(panel))

	local portrait = UiKit.Create("TextLabel", {
		Name = "Portrait",
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.fromOffset(16, 16),
		Size = UDim2.fromOffset(64, 64),
		BackgroundColor3 = UiKit.Theme.Colors.SurfaceRaised,
		BorderSizePixel = 0,
		Font = UiKit.Theme.Font,
		Text = "?",
		TextSize = 30,
		TextColor3 = UiKit.Theme.Colors.Primary,
	}, panel) :: TextLabel
	UiKit.Corner(portrait)
	UiKit.Stroke(portrait)

	local speaker = UiKit.Label(panel, "", 18, UiKit.Theme.Colors.Primary)
	speaker.AnchorPoint = Vector2.new(0, 0)
	speaker.Position = UDim2.fromOffset(96, 14)
	speaker.Size = UDim2.new(1, -112, 0, 24)

	local body = UiKit.Label(panel, "", 17)
	body.AnchorPoint = Vector2.new(0, 0)
	body.Position = UDim2.fromOffset(96, 44)
	body.Size = UDim2.new(1, -112, 0, 72)
	body.TextWrapped = true
	body.TextYAlignment = Enum.TextYAlignment.Top
	body.Font = UiKit.Theme.FontBody
	body.RichText = true

	local hint = UiKit.Label(panel, "Tap to continue", 13, UiKit.Theme.Colors.TextSecondary)
	hint.AnchorPoint = Vector2.new(1, 1)
	hint.Position = UDim2.new(1, -16, 1, -10)
	hint.Size = UDim2.fromOffset(180, 18)
	hint.TextXAlignment = Enum.TextXAlignment.Right

	local choiceRow = UiKit.Create("Frame", {
		Name = "Choices",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 96, 1, -12),
		Size = UDim2.new(1, -290, 0, 40),
		BackgroundTransparency = 1,
	}, panel) :: Frame
	UiKit.Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 8),
	}, choiceRow)

	local self: DialogueWindow = setmetatable({
		_maid = maid,
		_gui = gui,
		_panel = panel,
		_speaker = speaker,
		_portrait = portrait,
		_body = body,
		_hint = hint,
		_choiceRow = choiceRow,
		_options = options,
		_line = nil,
		_shownChars = 0,
		_complete = false,
		_generation = 0,
		_textSpeed = options.TextSpeed or 45,
	}, DialogueUi)

	-- Whole-panel tap target sits under choices (ZIndex) so choice
	-- buttons win their own taps.
	local tap = UiKit.Create("TextButton", {
		Name = "TapTarget",
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.fromScale(0, 0),
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		ZIndex = 1,
	}, panel) :: TextButton
	choiceRow.ZIndex = 2
	maid:Give(tap.Activated:Connect(function()
		self:_onTap()
	end))
	return self
end

function DialogueUi._renderChoices(self: DialogueWindow)
	for _, child in self._choiceRow:GetChildren() do
		if child:IsA("TextButton") then
			child:Destroy()
		end
	end
	local line = self._line
	if not line or not self._complete or not line.Choices then
		self._hint.Visible = self._complete
		return
	end
	self._hint.Visible = false
	local shown = 0
	for _, choice in line.Choices do
		if shown >= MAX_CHOICES then
			break
		end
		shown += 1
		local button = UiKit.Button(self._choiceRow, choice.Text, UDim2.fromOffset(150, 40))
		button.ZIndex = 3
		local choiceId = choice.Id
		self._maid:Give(button.Activated:Connect(function()
			self._options.OnChoice(choiceId)
		end))
	end
end

function DialogueUi._finishLine(self: DialogueWindow)
	local line = self._line
	if not line then
		return
	end
	self._generation += 1
	self._shownChars = #line.Text
	self._complete = true
	self._body.Text = UiKit.EscapeRichText(line.Text)
	self:_renderChoices()
end

function DialogueUi._onTap(self: DialogueWindow)
	if not self._line then
		return
	end
	if not self._complete then
		self:_finishLine() -- first tap completes, never skips content
		return
	end
	if self._line.Choices and #self._line.Choices > 0 then
		return -- a choice is required; tapping past it is not a choice
	end
	self._options.OnAdvance()
end

function DialogueUi.Show(self: DialogueWindow, line: Line)
	local text = string.sub(tostring(line.Text or ""), 1, MAX_TEXT_CHARS)
	local speaker = string.sub(tostring(line.Speaker or ""), 1, 40)
	self._line = { Speaker = speaker, Text = text, Choices = line.Choices }
	self._speaker.Text = speaker
	self._portrait.Text = if speaker ~= "" then string.sub(speaker, 1, 1) else "?"
	self._complete = false
	self._shownChars = 0
	self._panel.Visible = true
	UiKit.PopIn(self._panel)
	self:_renderChoices()
	if self._textSpeed <= 0 or text == "" then
		self:_finishLine()
		return
	end
	self._generation += 1
	local generation = self._generation
	local interval = 1 / self._textSpeed
	task.spawn(function()
		while generation == self._generation and self._shownChars < #text do
			task.wait(interval)
			if generation ~= self._generation then
				return
			end
			self._shownChars += 1
			-- Escape the visible slice only; escaping whole then
			-- slicing would cut entities like &amp; in half.
			self._body.Text = UiKit.EscapeRichText(string.sub(text, 1, self._shownChars))
		end
		if generation == self._generation then
			self:_finishLine()
		end
	end)
end

function DialogueUi.SetTextSpeed(self: DialogueWindow, charsPerSecond: number)
	self._textSpeed = math.max(0, charsPerSecond)
	if self._textSpeed <= 0 and self._line and not self._complete then
		self:_finishLine()
	end
end

function DialogueUi.Hide(self: DialogueWindow)
	self._generation += 1
	self._line = nil
	self._panel.Visible = false
end

function DialogueUi.Destroy(self: DialogueWindow)
	self._generation += 1
	self._maid:Destroy()
end

return DialogueUi
