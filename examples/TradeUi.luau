--!strict
--[[
	TradeUi.luau — two-pane trade window (renders TradeService snapshots).

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local trade = TradeUi.Init({
			Parent = playerGui,
			OnAccept = function() TradeRequest:FireServer("Accept") end,
			OnConfirm = function(version) TradeRequest:FireServer("Confirm", version) end,
			OnCancel = function() TradeRequest:FireServer("Cancel") end,
			OnEditOffer = function() openInventoryPicker() end,
		})
		TradeSync.OnClientEvent:Connect(function(s) trade:Render(s) end)

	Trust model / anti-scam UX (the UI half of TradeService):
	- Renders the server snapshot only; confirm sends the VERSION the
	  player saw. If the partner swaps an item, the version changes,
	  both confirmations reset server-side, and this window flashes
	  the changed pane + re-labels Confirm so the swap is impossible
	  to miss. Never auto-confirm, never carry a confirm across a
	  version change.
	- Partner names come from the snapshot; item names are display
	  strings resolved by the host (GetItemName) — ids are shown
	  verbatim if unresolved, never hidden.
	- Invite state shows Accept/Decline; Open shows both offers,
	  per-side confirmed state, and the server expiry countdown.
	  Closed/Committed auto-hides after a short result flash.
]]

local UiKit = require(script.Parent.UiKit)

local TradeUi = {}
TradeUi.__index = TradeUi

export type TradeSnapshot = {
	TradeId: string,
	State: string, -- Invited | Open | Committed | Closed
	Version: number,
	PartnerName: string,
	MyOffer: { any },
	TheirOffer: { any },
	MyConfirmed: boolean,
	TheirConfirmed: boolean,
	SecondsLeft: number,
}

export type Options = {
	Parent: Instance,
	OnAccept: () -> (),
	OnConfirm: (version: number) -> (),
	OnCancel: () -> (),
	OnEditOffer: (() -> ())?,
	GetItemName: ((itemId: string) -> string)?,
}

export type TradeWindow = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_panel: CanvasGroup,
		_title: TextLabel,
		_status: TextLabel,
		_myList: Frame,
		_theirList: Frame,
		_myHeader: TextLabel,
		_theirHeader: TextLabel,
		_confirmButton: TextButton,
		_cancelButton: TextButton,
		_editButton: TextButton,
		_options: Options,
		_lastVersion: number,
		_visible: boolean,
	},
	TradeUi
))

local MAX_ROWS = 8

local function makeColumn(parent: Instance, xScale: number): (Frame, TextLabel)
	local column = UiKit.Create("Frame", {
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.new(xScale, 12, 0, 76),
		Size = UDim2.new(0.5, -18, 1, -150),
		BackgroundColor3 = UiKit.Theme.Colors.Surface,
		BorderSizePixel = 0,
	}, parent) :: Frame
	UiKit.Corner(column, UiKit.Theme.CornerSmall)
	UiKit.Stroke(column)
	local header = UiKit.Label(column, "", 15, UiKit.Theme.Colors.TextSecondary)
	header.AnchorPoint = Vector2.new(0, 0)
	header.Position = UDim2.fromOffset(10, 6)
	header.Size = UDim2.new(1, -20, 0, 22)
	local list = UiKit.Create("Frame", {
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.fromOffset(8, 34),
		Size = UDim2.new(1, -16, 1, -42),
		BackgroundTransparency = 1,
	}, column) :: Frame
	UiKit.Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 4),
	}, list)
	return list, header
end

function TradeUi.Init(options: Options): TradeWindow
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "Trade", 20)
	maid:Give(gui)
	local panel = UiKit.Panel(gui, UDim2.fromOffset(620, 440))
	panel.Visible = false
	maid:Give(UiKit.AttachResponsiveScale(panel))

	local title = UiKit.Label(panel, "Trade", 22)
	title.AnchorPoint = Vector2.new(0, 0)
	title.Position = UDim2.fromOffset(16, 12)
	title.Size = UDim2.new(1, -32, 0, 30)

	local status = UiKit.Label(panel, "", 14, UiKit.Theme.Colors.Warning)
	status.AnchorPoint = Vector2.new(0, 0)
	status.Position = UDim2.fromOffset(16, 44)
	status.Size = UDim2.new(1, -32, 0, 24)

	local myList, myHeader = makeColumn(panel, 0)
	local theirList, theirHeader = makeColumn(panel, 0.5)

	local confirmButton = UiKit.Button(panel, "Confirm trade", UDim2.fromOffset(190, 48))
	confirmButton.AnchorPoint = Vector2.new(0.5, 1)
	confirmButton.Position = UDim2.new(0.5, 105, 1, -14)
	local cancelButton = UiKit.Button(panel, "Cancel", UDim2.fromOffset(150, 48))
	cancelButton.AnchorPoint = Vector2.new(0.5, 1)
	cancelButton.Position = UDim2.new(0.5, -85, 1, -14)
	local editButton = UiKit.Button(panel, "Edit my offer", UDim2.fromOffset(170, 48))
	editButton.AnchorPoint = Vector2.new(0, 1)
	editButton.Position = UDim2.new(0, 14, 1, -14)

	local self = setmetatable({
		_maid = maid,
		_gui = gui,
		_panel = panel,
		_title = title,
		_status = status,
		_myList = myList,
		_theirList = theirList,
		_myHeader = myHeader,
		_theirHeader = theirHeader,
		_confirmButton = confirmButton,
		_cancelButton = cancelButton,
		_editButton = editButton,
		_options = options,
		_lastVersion = 0,
		_visible = false,
	}, TradeUi)

	maid:Give(confirmButton.Activated:Connect(function()
		if self._panel:GetAttribute("State") == "Invited" then
			options.OnAccept()
		else
			options.OnConfirm(self._lastVersion)
		end
	end))
	maid:Give(cancelButton.Activated:Connect(function()
		options.OnCancel()
	end))
	maid:Give(editButton.Activated:Connect(function()
		local onEdit = options.OnEditOffer
		if onEdit then
			onEdit()
		end
	end))
	return self
end

local function assetText(self: TradeWindow, asset: any): string
	if type(asset) ~= "table" then
		return "?"
	end
	if asset.Kind == "Currency" then
		return UiKit.FormatNumber(tonumber(asset.Amount) or 0) .. " Coins"
	end
	local itemId = tostring(asset.ItemId or "?")
	local getName = self._options.GetItemName
	local name = if getName then getName(itemId) else itemId
	return string.format("%s x%d", name, tonumber(asset.Count) or 0)
end

local function renderList(self: TradeWindow, list: Frame, offer: { any })
	for _, child in list:GetChildren() do
		if child:IsA("TextLabel") then
			child:Destroy()
		end
	end
	if #offer == 0 then
		local empty = UiKit.Label(list, "(nothing yet)", 14, UiKit.Theme.Colors.TextDisabled)
		empty.Size = UDim2.new(1, 0, 0, 24)
		return
	end
	for index, asset in offer do
		if index > MAX_ROWS then
			break
		end
		local row = UiKit.Label(list, assetText(self, asset), 15)
		row.Size = UDim2.new(1, 0, 0, 26)
		row.LayoutOrder = index
	end
end

function TradeUi.Render(self: TradeWindow, snapshot: TradeSnapshot)
	if snapshot.State == "Committed" or snapshot.State == "Closed" then
		self._status.Text = if snapshot.State == "Committed"
			then "Trade complete."
			else "Trade cancelled."
		self._status.TextColor3 = if snapshot.State == "Committed"
			then UiKit.Theme.Colors.Success
			else UiKit.Theme.Colors.Danger
		UiKit.SetButtonEnabled(self._confirmButton, false)
		task.delay(1.2, function()
			self:Hide()
		end)
		return
	end
	local versionChanged = snapshot.Version ~= self._lastVersion and self._visible
	self._lastVersion = snapshot.Version
	self._panel:SetAttribute("State", snapshot.State)
	self._title.Text = "Trade with " .. snapshot.PartnerName
	self._myHeader.Text = "You offer" .. if snapshot.MyConfirmed then "  ✓ confirmed" else ""
	self._theirHeader.Text = snapshot.PartnerName .. " offers"
		.. if snapshot.TheirConfirmed then "  ✓ confirmed" else ""
	renderList(self, self._myList, snapshot.MyOffer)
	renderList(self, self._theirList, snapshot.TheirOffer)

	if snapshot.State == "Invited" then
		self._status.Text = snapshot.PartnerName .. " wants to trade. Expires in "
			.. snapshot.SecondsLeft .. "s"
		self._confirmButton.Text = "Accept"
		self._cancelButton.Text = "Decline"
		UiKit.SetButtonEnabled(self._confirmButton, true)
		self._editButton.Visible = false
	else
		self._confirmButton.Text = if snapshot.MyConfirmed then "Confirmed ✓" else "Confirm trade"
		self._cancelButton.Text = "Cancel"
		UiKit.SetButtonEnabled(self._confirmButton, not snapshot.MyConfirmed)
		self._editButton.Visible = self._options.OnEditOffer ~= nil
		if versionChanged then
			-- The anti-scam flash: an offer changed under you.
			self._status.Text = "⚠ Offer changed — review both sides, then confirm again. ("
				.. snapshot.SecondsLeft .. "s)"
			self._status.TextColor3 = UiKit.Theme.Colors.Warning
			UiKit.PopIn(self._panel, 0.18)
		else
			self._status.Text = "Both sides must confirm the same offer. Expires in "
				.. snapshot.SecondsLeft .. "s"
			self._status.TextColor3 = UiKit.Theme.Colors.TextSecondary
		end
	end
	self:Show()
end

function TradeUi.Show(self: TradeWindow)
	if not self._visible then
		self._visible = true
		self._panel.Visible = true
		UiKit.PopIn(self._panel)
	end
end

function TradeUi.Hide(self: TradeWindow)
	self._visible = false
	self._panel.Visible = false
	self._lastVersion = 0
end

function TradeUi.Destroy(self: TradeWindow)
	self._maid:Destroy()
end

return TradeUi
