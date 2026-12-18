--!strict
--[[
	QuestUi.luau — quest tracker + claim list (renders QuestService sync).

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local quests = QuestUi.Init({
			Parent = playerGui,
			OnClaim = function(questId)
				QuestRequest:FireServer("Claim", questId)
			end,
		})
		QuestSync.OnClientEvent:Connect(function(list) quests:Render(list) end)
		quests:SetTrackerVisible(true)  -- compact top-left tracker
		quests:TogglePanel()            -- full list with claim buttons

	Trust model: progress/rewards render the server snapshot only;
	claim is an intent the server re-validates (completion, period,
	idempotency). Daily quests label their reset honestly ("resets
	daily, UTC") — no streak-loss pressure copy, ever.
	Layout: tracker is anchored scale-space (never UIScaled as a
	full-screen root); the panel is a fixed cluster with one
	responsive UIScale, per UiKit rules. Rows are capped and reused
	by rebuild-on-sync (quest counts are small; sync is on-change).
]]

local UiKit = require(script.Parent.UiKit)

local QuestUi = {}
QuestUi.__index = QuestUi

export type QuestEntry = {
	QuestId: string,
	Title: string,
	Progress: number,
	Target: number,
	Reward: { [string]: any },
	Repeatable: string,
	Unlocked: boolean,
	Claimable: boolean,
	Claimed: boolean,
}

export type Options = {
	Parent: Instance,
	OnClaim: (questId: string) -> (),
}

export type QuestWindow = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_tracker: Frame,
		_panel: CanvasGroup,
		_list: Frame,
		_options: Options,
		_entries: { QuestEntry },
	},
	QuestUi
))

local MAX_TRACKER_ROWS = 3
local MAX_PANEL_ROWS = 12

local function rewardText(reward: { [string]: any }): string
	local parts: { string } = {}
	if reward.Coins then
		table.insert(parts, UiKit.FormatNumber(reward.Coins) .. " Coins")
	end
	if reward.Xp then
		table.insert(parts, UiKit.FormatNumber(reward.Xp) .. " XP")
	end
	if reward.ItemId then
		table.insert(parts, tostring(reward.ItemId) .. " x" .. tostring(reward.Count or 1))
	end
	return table.concat(parts, " + ")
end

function QuestUi.Init(options: Options): QuestWindow
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "Quests", 10)
	maid:Give(gui)

	local tracker = UiKit.Create("Frame", {
		Name = "QuestTracker",
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.new(0, 14, 0, 150),
		Size = UDim2.fromOffset(250, 132),
		BackgroundColor3 = UiKit.Theme.Colors.Background,
		BackgroundTransparency = 0.25,
		BorderSizePixel = 0,
		Active = false,
	}, gui) :: Frame
	UiKit.Corner(tracker, UiKit.Theme.CornerSmall)
	UiKit.Stroke(tracker)
	UiKit.Padding(tracker, 10)
	UiKit.Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 6),
	}, tracker)
	local trackerTitle = UiKit.Label(tracker, "Quests", 15, UiKit.Theme.Colors.Primary)
	trackerTitle.Size = UDim2.new(1, 0, 0, 20)

	local panel = UiKit.Panel(gui, UDim2.fromOffset(520, 460))
	panel.Visible = false
	maid:Give(UiKit.AttachResponsiveScale(panel))
	local title = UiKit.Label(panel, "Quests", 22)
	title.AnchorPoint = Vector2.new(0, 0)
	title.Position = UDim2.fromOffset(16, 12)
	title.Size = UDim2.new(1, -32, 0, 30)
	local list = UiKit.Create("Frame", {
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.fromOffset(14, 54),
		Size = UDim2.new(1, -28, 1, -68),
		BackgroundTransparency = 1,
	}, panel) :: Frame
	UiKit.Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 8),
	}, list)

	return setmetatable({
		_maid = maid,
		_gui = gui,
		_tracker = tracker,
		_panel = panel,
		_list = list,
		_options = options,
		_entries = {},
	}, QuestUi)
end

local function clearRows(container: Frame, keepFirst: boolean)
	local kept = false
	for _, child in container:GetChildren() do
		if child:IsA("GuiObject") then
			if keepFirst and not kept then
				kept = true
			else
				child:Destroy()
			end
		end
	end
end

function QuestUi.Render(self: QuestWindow, entries: { QuestEntry })
	self._entries = entries
	-- Tracker: claimable first, then nearest to completion.
	local sorted = table.clone(entries)
	table.sort(sorted, function(a, b)
		if a.Claimable ~= b.Claimable then
			return a.Claimable
		end
		return (a.Progress / math.max(a.Target, 1)) > (b.Progress / math.max(b.Target, 1))
	end)
	clearRows(self._tracker, true)
	local shown = 0
	for _, entry in sorted do
		if entry.Unlocked and not entry.Claimed and shown < MAX_TRACKER_ROWS then
			shown += 1
			local text = string.format(
				"%s  %d/%d%s",
				entry.Title,
				entry.Progress,
				entry.Target,
				if entry.Claimable then "  ★ claim!" else ""
			)
			local row = UiKit.Label(
				self._tracker,
				text,
				14,
				if entry.Claimable then UiKit.Theme.Colors.Gold else UiKit.Theme.Colors.TextPrimary
			)
			row.Size = UDim2.new(1, 0, 0, 20)
			row.LayoutOrder = shown
		end
	end
	self._tracker.Visible = shown > 0

	clearRows(self._list, false)
	for index, entry in entries do
		if index > MAX_PANEL_ROWS then
			break
		end
		local rowFrame = UiKit.Create("Frame", {
			Size = UDim2.new(1, 0, 0, 58),
			BackgroundColor3 = UiKit.Theme.Colors.Surface,
			BorderSizePixel = 0,
			LayoutOrder = index,
		}, self._list) :: Frame
		UiKit.Corner(rowFrame, UiKit.Theme.CornerSmall)
		UiKit.Stroke(rowFrame)
		local daily = if entry.Repeatable == "Daily" then " · resets daily (UTC)" else ""
		local label = UiKit.Label(
			rowFrame,
			string.format(
				"%s — %d/%d\n%s%s",
				entry.Title,
				entry.Progress,
				entry.Target,
				rewardText(entry.Reward),
				daily
			),
			14,
			if entry.Unlocked then UiKit.Theme.Colors.TextPrimary else UiKit.Theme.Colors.TextDisabled
		)
		label.AnchorPoint = Vector2.new(0, 0.5)
		label.Position = UDim2.new(0, 12, 0.5, 0)
		label.Size = UDim2.new(1, -140, 1, -8)
		local claim = UiKit.Button(
			rowFrame,
			if entry.Claimed then "Claimed" elseif entry.Claimable then "Claim" else "Locked",
			UDim2.fromOffset(104, 40)
		)
		claim.AnchorPoint = Vector2.new(1, 0.5)
		claim.Position = UDim2.new(1, -10, 0.5, 0)
		UiKit.SetButtonEnabled(claim, entry.Claimable)
		local questId = entry.QuestId
		self._maid:Give(claim.Activated:Connect(function()
			self._options.OnClaim(questId)
		end))
	end
end

function QuestUi.SetTrackerVisible(self: QuestWindow, visible: boolean)
	self._tracker.Visible = visible and #self._entries > 0
end

function QuestUi.TogglePanel(self: QuestWindow)
	self._panel.Visible = not self._panel.Visible
	if self._panel.Visible then
		UiKit.PopIn(self._panel)
	end
end

function QuestUi.HidePanel(self: QuestWindow)
	self._panel.Visible = false
end

function QuestUi.Destroy(self: QuestWindow)
	self._maid:Destroy()
end

return QuestUi
