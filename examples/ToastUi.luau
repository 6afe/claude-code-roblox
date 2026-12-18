--!strict
--[[
	ToastUi.luau — notification/toast system (success, error, info, reward).

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local ToastUi = require(StarterPlayerScripts.UI.ToastUi)
		local toasts = ToastUi.Init({ Parent = playerGui })
		toasts:Success("Sword equipped")
		toasts:Error("Not enough coins")       -- priority: jumps the queue
		toasts:Reward("+250 Coins", "Daily quest complete")
		toasts:Show({ Kind = "Info", Title = "Party invite", Body = "...", Duration = 6 })

	Rules that keep toasts from becoming spam:
	- Max 4 visible, queue capped at 12; overflow drops the oldest INFO
	  toast first (errors/rewards are never silently dropped).
	- Identical title+kind coalesces into one toast with an "xN" counter
	  and a refreshed timer — loot spam becomes one line, not forty.
	- Errors preempt: they render immediately even at cap (oldest info
	  toast is dismissed early to make room).
	- Click/tap dismisses. Toasts never block gameplay input: the layer
	  frame is inactive, only the toast itself takes the dismiss tap.
	- Every failure the player can cause gets a toast. Silent failure is
	  the fastest way to make a working system feel broken.
]]

local UiKit = require(script.Parent.UiKit)

local ToastUi = {}
ToastUi.__index = ToastUi

export type ToastKind = "Success" | "Error" | "Info" | "Reward"

export type ToastOptions = {
	Kind: ToastKind?,
	Title: string,
	Body: string?,
	Duration: number?,
}

type ToastEntry = {
	Kind: ToastKind,
	Title: string,
	Body: string?,
	Duration: number,
	Count: number,
	Frame: CanvasGroup?,
	CountLabel: TextLabel?,
	Token: number,
}

export type Toasts = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_stack: Frame,
		_visible: { ToastEntry },
		_queue: { ToastEntry },
		_maxVisible: number,
		_maxQueue: number,
		_nextToken: number,
	},
	ToastUi
))

local KIND_STYLE: { [string]: { Glyph: string, Color: Color3 } } = {
	Success = { Glyph = "✓", Color = Color3.fromRGB(74, 222, 128) },
	Error = { Glyph = "!", Color = Color3.fromRGB(255, 84, 96) },
	Info = { Glyph = "i", Color = Color3.fromRGB(56, 199, 255) },
	Reward = { Glyph = "★", Color = Color3.fromRGB(255, 209, 102) },
}

function ToastUi.Init(options: { Parent: Instance, MaxVisible: number? }): Toasts
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "Toasts", 30)
	maid:Give(gui)

	-- Top-center stack, below the boss-bar zone; grows downward.
	local stack = UiKit.Create("Frame", {
		Name = "ToastStack",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 120),
		Size = UDim2.fromOffset(380, 320),
		BackgroundTransparency = 1,
		Active = false,
	}, gui) :: Frame
	UiKit.Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 8),
	}, stack)
	-- Shrink on portrait phones instead of clipping off both edges.
	UiKit.Create("UISizeConstraint", { MaxSize = Vector2.new(380, 320) }, stack)

	local self = setmetatable({
		_maid = maid,
		_gui = gui,
		_stack = stack,
		_visible = {},
		_queue = {},
		_maxVisible = options.MaxVisible or 4,
		_maxQueue = 12,
		_nextToken = 0,
	}, ToastUi)
	return self
end

function ToastUi.Show(self: Toasts, options: ToastOptions)
	local kind: ToastKind = options.Kind or "Info"
	-- Coalesce identical visible/queued toasts.
	for _, list in { self._visible, self._queue } do
		for _, entry in list do
			if entry.Kind == kind and entry.Title == options.Title then
				entry.Count += 1
				if entry.CountLabel then
					entry.CountLabel.Text = "x" .. tostring(entry.Count)
					entry.CountLabel.Visible = true
				end
				if entry.Frame then
					self:_armTimer(entry) -- refresh lifetime
				end
				return
			end
		end
	end

	local entry: ToastEntry = {
		Kind = kind,
		Title = options.Title,
		Body = options.Body,
		Duration = options.Duration or (if kind == "Error" then 5 else 3.5),
		Count = 1,
		Frame = nil,
		CountLabel = nil,
		Token = 0,
	}

	if #self._visible < self._maxVisible then
		self:_render(entry)
	elseif kind == "Error" then
		-- Preempt the oldest non-error toast; errors explain failures.
		local victim: ToastEntry? = nil
		for _, visible in self._visible do
			if visible.Kind ~= "Error" then
				victim = visible
				break
			end
		end
		if victim then
			self:_dismiss(victim, true)
			self:_render(entry)
		else
			table.insert(self._queue, 1, entry)
		end
	else
		table.insert(self._queue, entry)
		-- Queue cap: drop oldest info first, never errors/rewards.
		while #self._queue > self._maxQueue do
			local dropped = false
			for index, queued in self._queue do
				if queued.Kind == "Info" then
					table.remove(self._queue, index)
					dropped = true
					break
				end
			end
			if not dropped then
				table.remove(self._queue, 1)
			end
		end
	end
end

function ToastUi.Success(self: Toasts, title: string, body: string?)
	self:Show({ Kind = "Success", Title = title, Body = body })
end

function ToastUi.Error(self: Toasts, title: string, body: string?)
	self:Show({ Kind = "Error", Title = title, Body = body })
end

function ToastUi.Info(self: Toasts, title: string, body: string?)
	self:Show({ Kind = "Info", Title = title, Body = body })
end

function ToastUi.Reward(self: Toasts, title: string, body: string?)
	self:Show({ Kind = "Reward", Title = title, Body = body, Duration = 4.5 })
end

function ToastUi._render(self: Toasts, entry: ToastEntry)
	local colors = UiKit.Theme.Colors
	local style = KIND_STYLE[entry.Kind] or KIND_STYLE.Info
	table.insert(self._visible, entry)

	local height = if entry.Body then 62 else 44
	local frame = UiKit.Create("CanvasGroup", {
		Size = UDim2.fromOffset(360, height),
		BackgroundColor3 = colors.Surface,
		BackgroundTransparency = 0.08,
		BorderSizePixel = 0,
		LayoutOrder = self._nextToken,
	}, self._stack) :: CanvasGroup
	self._nextToken += 1
	UiKit.Corner(frame)
	UiKit.Stroke(frame, style.Color, 1.5)
	entry.Frame = frame

	local glyph = UiKit.Label(frame, style.Glyph, 22, style.Color)
	glyph.Position = UDim2.fromOffset(10, 0)
	glyph.Size = UDim2.fromOffset(30, height)
	glyph.TextXAlignment = Enum.TextXAlignment.Center

	local title = UiKit.Label(frame, entry.Title, 16)
	title.Position = UDim2.fromOffset(46, 4)
	title.Size = UDim2.new(1, -96, 0, 24)
	title.TextTruncate = Enum.TextTruncate.AtEnd

	if entry.Body then
		local body = UiKit.Label(frame, entry.Body, 13, colors.TextSecondary)
		body.Font = UiKit.Theme.FontBody
		body.Position = UDim2.fromOffset(46, 28)
		body.Size = UDim2.new(1, -56, 0, 30)
		body.TextWrapped = true
		body.TextYAlignment = Enum.TextYAlignment.Top
	end

	local countLabel = UiKit.Label(frame, "", 14, colors.Gold)
	countLabel.AnchorPoint = Vector2.new(1, 0)
	countLabel.Position = UDim2.new(1, -10, 0, 4)
	countLabel.Size = UDim2.fromOffset(40, 24)
	countLabel.TextXAlignment = Enum.TextXAlignment.Right
	countLabel.Visible = entry.Count > 1
	countLabel.Text = "x" .. tostring(entry.Count)
	entry.CountLabel = countLabel

	-- Tap to dismiss; invisible button over the toast only.
	local dismiss = UiKit.Create("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
	}, frame) :: TextButton
	dismiss.Activated:Connect(function()
		self:_dismiss(entry, false)
	end)

	UiKit.PopIn(frame, 0.2)
	self:_armTimer(entry)
end

function ToastUi._armTimer(self: Toasts, entry: ToastEntry)
	entry.Token += 1
	local token = entry.Token
	task.delay(entry.Duration, function()
		-- Token guard: coalesce/dismiss invalidates older timers.
		if entry.Token == token and entry.Frame then
			self:_dismiss(entry, false)
		end
	end)
end

function ToastUi._dismiss(self: Toasts, entry: ToastEntry, instant: boolean)
	local index = table.find(self._visible, entry)
	if not index then
		return
	end
	table.remove(self._visible, index)
	entry.Token += 1
	local frame = entry.Frame
	entry.Frame = nil
	if frame then
		if instant then
			frame:Destroy()
		else
			UiKit.FadeOut(frame, 0.18, function()
				frame:Destroy()
			end)
		end
	end
	-- Promote queued toasts into freed slots (errors first).
	while #self._visible < self._maxVisible and #self._queue > 0 do
		local nextIndex = 1
		for i, queued in self._queue do
			if queued.Kind == "Error" then
				nextIndex = i
				break
			end
		end
		local nextEntry = table.remove(self._queue, nextIndex)
		if nextEntry then
			self:_render(nextEntry)
		end
	end
end

function ToastUi.Destroy(self: Toasts)
	for _, entry in self._visible do
		entry.Token += 1
	end
	table.clear(self._visible)
	table.clear(self._queue)
	self._maid:Destroy()
end

return ToastUi
