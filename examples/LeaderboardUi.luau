--!strict
--[[
	LeaderboardUi.luau — seasonal leaderboard panel (renders
	LeaderboardService snapshots).

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local board = LeaderboardUi.Init({
			Parent = playerGui,
			OnRefresh = function(boardId)
				LeaderboardRequest:FireServer(boardId)
			end,
		})
		LeaderboardSync.OnClientEvent:Connect(
			function(boardId, entries, ownScore, available)
				board:Render(boardId, entries, ownScore, available)
			end)
		board:Open("Wins", "Weekly · resets Monday (UTC)")

	Trust model: ranks, names and scores render the server snapshot
	only. Refresh is an intent; the server rate-limits and re-reads
	its cache. The client cannot submit, edit or reorder entries.

	Polish rules baked in:
	- Own row is pinned below the list (highlighted) so a player
	  ranked #4,812 still sees themselves without scrolling a
	  100-row list on a phone. If they are in the visible top, the
	  row highlights in place and the pin hides.
	- Loading / empty / unavailable are three different states with
	  three different messages — an empty board at season start is
	  not an error, and a DataStore outage is not "nobody played".
	- Season + reset cadence is labeled honestly in the subtitle;
	  never a fake countdown the server does not enforce.
	- Refresh button cools down client-side (5s, disabled state via
	  UiKit) matching the server rate limit, so tapping never looks
	  broken. Rows capped at 25 and rebuilt per snapshot.
]]

local UiKit = require(script.Parent.UiKit)

export type Entry = {
	Rank: number,
	UserId: number,
	Name: string,
	Score: number,
}

export type Options = {
	Parent: Instance,
	OnRefresh: (boardId: string) -> (),
	LocalUserId: number,
}

local LeaderboardUi = {}
LeaderboardUi.__index = LeaderboardUi

export type BoardWindow = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_panel: CanvasGroup,
		_title: TextLabel,
		_subtitle: TextLabel,
		_list: Frame,
		_status: TextLabel,
		_ownRow: Frame,
		_ownText: TextLabel,
		_refresh: TextButton,
		_options: Options,
		_boardId: string?,
		_refreshReadyAt: number,
	},
	LeaderboardUi
))

local MAX_ROWS = 25
local REFRESH_COOLDOWN = 5
local RANK_COLORS: { [number]: Color3 } = {
	[1] = Color3.fromRGB(255, 209, 102), -- gold
	[2] = Color3.fromRGB(205, 213, 230), -- silver
	[3] = Color3.fromRGB(230, 150, 90), -- bronze
}

local function rowText(entry: Entry): string
	return string.format(
		"#%d   %s   —   %s",
		entry.Rank,
		tostring(entry.Name),
		UiKit.FormatNumber(entry.Score)
	)
end

function LeaderboardUi.Init(options: Options): BoardWindow
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "Leaderboard", 10)
	maid:Give(gui)

	local panel = UiKit.Panel(gui, UDim2.fromOffset(460, 560))
	panel.Visible = false
	maid:Give(UiKit.AttachResponsiveScale(panel))

	local title = UiKit.Label(panel, "Leaderboard", 22)
	title.AnchorPoint = Vector2.new(0, 0)
	title.Position = UDim2.fromOffset(16, 12)
	title.Size = UDim2.new(1, -140, 0, 30)

	local subtitle = UiKit.Label(panel, "", 13, UiKit.Theme.Colors.TextSecondary)
	subtitle.AnchorPoint = Vector2.new(0, 0)
	subtitle.Position = UDim2.fromOffset(16, 44)
	subtitle.Size = UDim2.new(1, -32, 0, 18)

	local close = UiKit.Button(panel, "Close", UDim2.fromOffset(84, 36))
	close.AnchorPoint = Vector2.new(1, 0)
	close.Position = UDim2.new(1, -16, 0, 12)

	local list = UiKit.Create("Frame", {
		Name = "Rows",
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.fromOffset(14, 72),
		Size = UDim2.new(1, -28, 1, -168),
		BackgroundTransparency = 1,
		ClipsDescendants = true,
	}, panel) :: Frame
	UiKit.Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 4),
	}, list)

	local status = UiKit.Label(panel, "", 15, UiKit.Theme.Colors.TextSecondary)
	status.AnchorPoint = Vector2.new(0.5, 0.5)
	status.Position = UDim2.fromScale(0.5, 0.45)
	status.Size = UDim2.new(1, -48, 0, 44)
	status.TextWrapped = true
	status.TextXAlignment = Enum.TextXAlignment.Center

	local ownRow = UiKit.Create("Frame", {
		Name = "OwnRow",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 14, 1, -64),
		Size = UDim2.new(1, -28, 0, 38),
		BackgroundColor3 = UiKit.Theme.Colors.SurfaceRaised,
		BorderSizePixel = 0,
		Visible = false,
	}, panel) :: Frame
	UiKit.Corner(ownRow, UiKit.Theme.CornerSmall)
	UiKit.Stroke(ownRow, UiKit.Theme.Colors.Primary, 1.5)
	local ownText = UiKit.Label(ownRow, "", 15, UiKit.Theme.Colors.Primary)
	ownText.AnchorPoint = Vector2.new(0, 0.5)
	ownText.Position = UDim2.new(0, 12, 0.5, 0)
	ownText.Size = UDim2.new(1, -24, 0, 24)

	local refresh = UiKit.Button(panel, "Refresh", UDim2.fromOffset(130, 40))
	refresh.AnchorPoint = Vector2.new(0.5, 1)
	refresh.Position = UDim2.new(0.5, 0, 1, -14)

	local self: BoardWindow = setmetatable({
		_maid = maid,
		_gui = gui,
		_panel = panel,
		_title = title,
		_subtitle = subtitle,
		_list = list,
		_status = status,
		_ownRow = ownRow,
		_ownText = ownText,
		_refresh = refresh,
		_options = options,
		_boardId = nil,
		_refreshReadyAt = 0,
	}, LeaderboardUi)

	maid:Give(close.Activated:Connect(function()
		self:Close()
	end))
	maid:Give(refresh.Activated:Connect(function()
		self:_requestRefresh()
	end))
	return self
end

function LeaderboardUi._requestRefresh(self: BoardWindow)
	if not self._boardId or os.clock() < self._refreshReadyAt then
		return
	end
	self._refreshReadyAt = os.clock() + REFRESH_COOLDOWN
	UiKit.SetButtonEnabled(self._refresh, false)
	self._status.Text = "Loading..."
	task.delay(REFRESH_COOLDOWN, function()
		if self._panel.Parent then
			UiKit.SetButtonEnabled(self._refresh, true)
		end
	end)
	self._options.OnRefresh(self._boardId)
end

function LeaderboardUi.Open(self: BoardWindow, boardId: string, subtitle: string?)
	self._boardId = boardId
	self._title.Text = boardId
	self._subtitle.Text = subtitle or ""
	self._panel.Visible = true
	UiKit.PopIn(self._panel)
	self._refreshReadyAt = 0
	self:_requestRefresh()
end

function LeaderboardUi.Close(self: BoardWindow)
	self._panel.Visible = false
end

function LeaderboardUi.Toggle(self: BoardWindow, boardId: string, subtitle: string?)
	if self._panel.Visible and self._boardId == boardId then
		self:Close()
	else
		self:Open(boardId, subtitle)
	end
end

function LeaderboardUi.Render(
	self: BoardWindow,
	boardId: string,
	entries: { Entry },
	ownScore: number?,
	available: boolean
)
	if boardId ~= self._boardId then
		return -- stale snapshot for a board we no longer show
	end
	for _, child in self._list:GetChildren() do
		if child:IsA("Frame") then
			child:Destroy()
		end
	end
	if not available then
		self._status.Text = "Leaderboard unavailable right now. Your score is safe — try again shortly."
		self._ownRow.Visible = false
		return
	end
	if #entries == 0 then
		self._status.Text = "No scores yet this season. Be the first."
		self._ownRow.Visible = ownScore ~= nil
		if ownScore then
			self._ownText.Text = "You   —   " .. UiKit.FormatNumber(ownScore)
		end
		return
	end
	self._status.Text = ""
	local ownVisible = false
	local shown = 0
	for _, entry in entries do
		if shown >= MAX_ROWS then
			break
		end
		shown += 1
		local isOwn = entry.UserId == self._options.LocalUserId
		ownVisible = ownVisible or isOwn
		local row = UiKit.Create("Frame", {
			Name = "Row" .. tostring(entry.Rank),
			Size = UDim2.new(1, 0, 0, 30),
			BackgroundColor3 = if isOwn
				then UiKit.Theme.Colors.SurfaceRaised
				else UiKit.Theme.Colors.Surface,
			BackgroundTransparency = if isOwn then 0 else 0.35,
			BorderSizePixel = 0,
			LayoutOrder = entry.Rank,
		}, self._list) :: Frame
		UiKit.Corner(row, UiKit.Theme.CornerSmall)
		if isOwn then
			UiKit.Stroke(row, UiKit.Theme.Colors.Primary, 1.5)
		end
		local label = UiKit.Label(row, rowText(entry), 15, RANK_COLORS[entry.Rank])
		label.AnchorPoint = Vector2.new(0, 0.5)
		label.Position = UDim2.new(0, 12, 0.5, 0)
		label.Size = UDim2.new(1, -24, 0, 22)
	end
	self._ownRow.Visible = ownScore ~= nil and not ownVisible
	if ownScore and not ownVisible then
		self._ownText.Text = "You (outside top " .. tostring(MAX_ROWS) .. ")   —   "
			.. UiKit.FormatNumber(ownScore)
	end
end

function LeaderboardUi.Destroy(self: BoardWindow)
	self._maid:Destroy()
end

return LeaderboardUi
