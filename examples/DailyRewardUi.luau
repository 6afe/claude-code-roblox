--!strict
--[[
	DailyRewardUi.luau — daily reward strip (renders DailyRewardService sync).

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local daily = DailyRewardUi.Init({
			Parent = playerGui,
			OnClaim = function()
				DailyRewardRequest:FireServer("Claim")
			end,
		})
		DailyRewardSync.OnClientEvent:Connect(function(s) daily:Render(s) end)

	Trust model: streak, claimable and rewards render the server
	snapshot only; claim is an intent the server re-validates
	against its own UTC day. Copy is honest: the reset is labeled,
	a missed day is stated plainly, and there is no countdown
	pressure or "your streak will DIE" framing — retention through
	guilt is a dark pattern (see roblox-monetization).
]]

local UiKit = require(script.Parent.UiKit)

local DailyRewardUi = {}
DailyRewardUi.__index = DailyRewardUi

export type Snapshot = {
	Streak: number,
	Claimable: boolean,
	NextStreak: number,
	Rewards: { { [string]: any } },
	ResetLabel: string,
}
export type Options = { Parent: Instance, OnClaim: () -> () }
export type DailyWindow = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_panel: CanvasGroup,
		_title: TextLabel,
		_cells: { Frame },
		_cellLabels: { TextLabel },
		_claim: TextButton,
		_options: Options,
	},
	DailyRewardUi
))

local MAX_CELLS = 7

local function rewardText(reward: { [string]: any }): string
	local parts: { string } = {}
	if reward.Coins then
		table.insert(parts, UiKit.FormatNumber(reward.Coins) .. " Coins")
	end
	if reward.Xp then
		table.insert(parts, UiKit.FormatNumber(reward.Xp) .. " XP")
	end
	if reward.ItemId then
		table.insert(parts, tostring(reward.ItemId))
	end
	if #parts == 0 then
		return "Reward"
	end
	return table.concat(parts, " + ")
end

function DailyRewardUi.Init(options: Options): DailyWindow
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "DailyRewards", 10)
	maid:Give(gui)
	local panel = UiKit.Panel(gui, UDim2.fromOffset(560, 230))
	panel.Visible = false
	maid:Give(UiKit.AttachResponsiveScale(panel))
	local title = UiKit.Label(panel, "Daily Rewards", 20)
	title.AnchorPoint = Vector2.new(0, 0)
	title.Position = UDim2.fromOffset(18, 12)
	title.Size = UDim2.fromOffset(400, 28)
	local cells: { Frame } = {}
	local cellLabels: { TextLabel } = {}
	for index = 1, MAX_CELLS do
		local cell = UiKit.Create("Frame", {
			Name = "Day" .. index,
			AnchorPoint = Vector2.new(0, 0),
			Position = UDim2.fromOffset(18 + (index - 1) * 74, 56),
			Size = UDim2.fromOffset(66, 92),
			BackgroundColor3 = UiKit.Theme.Colors.Surface,
			BorderSizePixel = 0,
		}, panel) :: Frame
		UiKit.Corner(cell)
		UiKit.Stroke(cell)
		local dayLabel = UiKit.Label(cell, "Day " .. index, 13,
			UiKit.Theme.Colors.TextSecondary)
		dayLabel.AnchorPoint = Vector2.new(0.5, 0)
		dayLabel.Position = UDim2.new(0.5, 0, 0, 6)
		dayLabel.Size = UDim2.fromOffset(60, 18)
		dayLabel.TextXAlignment = Enum.TextXAlignment.Center
		local rewardLabel = UiKit.Label(cell, "", 13)
		rewardLabel.AnchorPoint = Vector2.new(0.5, 0)
		rewardLabel.Position = UDim2.new(0.5, 0, 0, 34)
		rewardLabel.Size = UDim2.fromOffset(60, 44)
		rewardLabel.TextXAlignment = Enum.TextXAlignment.Center
		rewardLabel.TextWrapped = true
		table.insert(cells, cell)
		table.insert(cellLabels, rewardLabel)
	end
	local claim = UiKit.Button(panel, "Claim", UDim2.fromOffset(180, 44))
	claim.AnchorPoint = Vector2.new(0.5, 1)
	claim.Position = UDim2.new(0.5, 0, 1, -16)
	local self = setmetatable({
		_maid = maid, _gui = gui, _panel = panel, _title = title,
		_cells = cells, _cellLabels = cellLabels, _claim = claim,
		_options = options,
	}, DailyRewardUi)
	maid:Give(claim.Activated:Connect(function()
		options.OnClaim()
	end))
	return self
end

function DailyRewardUi.Render(self: DailyWindow, snapshot: Snapshot)
	self._panel.Visible = true
	self._title.Text = "Daily Rewards — streak " .. tostring(snapshot.Streak)
		.. " (" .. snapshot.ResetLabel .. ")"
	local highlight = ((snapshot.NextStreak - 1) % MAX_CELLS) + 1
	for index = 1, MAX_CELLS do
		local reward = snapshot.Rewards[index]
		self._cellLabels[index].Text = if reward then rewardText(reward) else ""
		local isNext = index == highlight and snapshot.Claimable
		self._cells[index].BackgroundColor3 = if isNext
			then UiKit.Theme.Colors.SurfaceRaised
			else UiKit.Theme.Colors.Surface
	end
	UiKit.SetButtonEnabled(self._claim, snapshot.Claimable)
	self._claim.Text = if snapshot.Claimable then "Claim" else "Claimed today"
end

function DailyRewardUi.SetVisible(self: DailyWindow, visible: boolean)
	self._panel.Visible = visible
end

function DailyRewardUi.Destroy(self: DailyWindow)
	self._maid:Destroy()
end

return DailyRewardUi
