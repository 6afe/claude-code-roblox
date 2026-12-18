--!strict
--[[
	ShopUi.luau — shop panel: category tabs, item cards, confirm dialog,
	busy/result states. Pairs with ShopService (server catalog).

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local shop = ShopUi.Init({
			Parent = playerGui,
			OnBuy = function(itemId, requestId)
				-- Intent only. Coin items: server charges from ITS catalog
				-- (requestId = idempotency key, double-click charges once).
				-- Robux items: server prompts the purchase; granting happens
				-- in ProcessReceipt, never here.
				ShopRemote:FireServer(itemId, requestId)
			end,
			OnClose = function() menuStack:Pop() end,
		})
		shop:SetBalance(coins)
		shop:Render(catalogEntries)  -- display copy of the server catalog
		shop:ShowResult(true, "Purchased Health Potion")
		shop:ShowResult(false, "Not enough coins")

	Entries: { Id, Name, Icon, Price, Currency = "Coins"|"Robux",
	           Category, Description?, Owned?, Tag? }
	Prices displayed here are a DISPLAY COPY for layout. The server catalog
	is the only price that exists; if they ever disagree the server wins
	and ShowResult explains it. Never send a price from the client.

	Anti-dark-pattern rules (see roblox-monetization): real prices only,
	no fake countdowns/scarcity, close button always visible and >=44px,
	confirm step shows balance-after for coin purchases, Robux prices
	labeled "R$" so real-money items are unmistakable.
]]

local GuiService = game:GetService("GuiService")
local HttpService = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")

local UiKit = require(script.Parent.UiKit)

local ShopUi = {}
ShopUi.__index = ShopUi

export type ShopEntry = {
	Id: string,
	Name: string,
	Icon: string,
	Price: number,
	Currency: string, -- "Coins" | "Robux"
	Category: string,
	Description: string?,
	Owned: boolean?,
	Tag: string?, -- "New" | "Popular" — must be true if shown
}

type CardView = {
	Button: TextButton,
	NameLabel: TextLabel,
	PriceLabel: TextLabel,
	TagLabel: TextLabel,
	Icon: ImageLabel,
	Entry: ShopEntry?,
}

export type Shop = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_panel: CanvasGroup,
		_backdrop: TextButton,
		_grid: ScrollingFrame,
		_cards: { CardView },
		_entries: { ShopEntry },
		_category: string,
		_balance: number,
		_balanceLabel: TextLabel,
		_resultLabel: TextLabel,
		_confirm: CanvasGroup,
		_confirmText: TextLabel,
		_pendingEntry: ShopEntry?,
		_busy: boolean,
		_onBuy: (string, string) -> (),
		_onClose: (() -> ())?,
		_open: boolean,
		_tabButtons: { [string]: TextButton },
	},
	ShopUi
))

local CATEGORIES = { "All", "Weapons", "Consumables", "Coins", "Passes" }

function ShopUi.Init(options: {
	Parent: Instance,
	OnBuy: (string, string) -> (),
	OnClose: (() -> ())?,
}): Shop
	local colors = UiKit.Theme.Colors
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "Shop", 10)
	maid:Give(gui)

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

	local panel = UiKit.Panel(gui, UDim2.fromOffset(800, 540))
	panel.Visible = false
	maid:Give(UiKit.AttachResponsiveScale(panel, {
		Design = Vector2.new(940, 660),
		Min = 0.42,
		Max = 1.25,
	}))

	local title = UiKit.Label(panel, "Shop", 26)
	title.Position = UDim2.fromOffset(20, 14)
	title.Size = UDim2.fromOffset(160, 34)

	local balanceLabel = UiKit.Label(panel, "Coins: 0", 18, colors.Gold)
	balanceLabel.AnchorPoint = Vector2.new(1, 0)
	balanceLabel.Position = UDim2.new(1, -76, 0, 18)
	balanceLabel.Size = UDim2.fromOffset(220, 28)
	balanceLabel.TextXAlignment = Enum.TextXAlignment.Right

	local closeButton = UiKit.Button(panel, "✕", UDim2.fromOffset(44, 44))
	closeButton.AnchorPoint = Vector2.new(1, 0)
	closeButton.Position = UDim2.new(1, -16, 0, 14)
	closeButton.TextSize = 18

	local tabButtons: { [string]: TextButton } = {}
	for index, category in CATEGORIES do
		local tab = UiKit.Button(panel, category, UDim2.fromOffset(120, 38))
		tab.Position = UDim2.fromOffset(20 + (index - 1) * 128, 60)
		tab.TextSize = 14
		tabButtons[category] = tab
	end

	local grid = UiKit.Create("ScrollingFrame", {
		Name = "ShopGrid",
		Position = UDim2.fromOffset(20, 112),
		Size = UDim2.new(1, -40, 1, -160),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 6,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(),
	}, panel) :: ScrollingFrame
	UiKit.Create("UIGridLayout", {
		CellSize = UDim2.fromOffset(168, 196),
		CellPadding = UDim2.fromOffset(12, 12),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, grid)

	local resultLabel = UiKit.Label(panel, "", 15)
	resultLabel.AnchorPoint = Vector2.new(0.5, 1)
	resultLabel.Position = UDim2.new(0.5, 0, 1, -10)
	resultLabel.Size = UDim2.new(1, -40, 0, 26)
	resultLabel.TextXAlignment = Enum.TextXAlignment.Center

	-- Confirm dialog (DisplayOrder layer above menus via ZIndex in-panel).
	local confirm = UiKit.Panel(gui, UDim2.fromOffset(380, 230))
	confirm.Visible = false
	confirm.ZIndex = 10
	maid:Give(UiKit.AttachResponsiveScale(confirm, {
		Design = Vector2.new(900, 660),
		Min = 0.5,
		Max = 1.25,
	}))
	local confirmTitle = UiKit.Label(confirm, "Confirm purchase", 20)
	confirmTitle.Position = UDim2.fromOffset(20, 16)
	confirmTitle.Size = UDim2.new(1, -40, 0, 28)
	local confirmText = UiKit.Label(confirm, "", 16, colors.TextSecondary)
	confirmText.Font = UiKit.Theme.FontBody
	confirmText.Position = UDim2.fromOffset(20, 52)
	confirmText.Size = UDim2.new(1, -40, 0, 84)
	confirmText.TextWrapped = true
	confirmText.TextYAlignment = Enum.TextYAlignment.Top
	local buyButton = UiKit.Button(confirm, "Buy", UDim2.fromOffset(160, 48))
	buyButton.AnchorPoint = Vector2.new(0, 1)
	buyButton.Position = UDim2.new(0, 20, 1, -18)
	buyButton.BackgroundColor3 = colors.Success
	buyButton.TextColor3 = colors.Background
	local cancelButton = UiKit.Button(confirm, "Cancel", UDim2.fromOffset(160, 48))
	cancelButton.AnchorPoint = Vector2.new(1, 1)
	cancelButton.Position = UDim2.new(1, -20, 1, -18)

	local self = setmetatable({
		_maid = maid,
		_gui = gui,
		_panel = panel,
		_backdrop = backdrop,
		_grid = grid,
		_cards = {},
		_entries = {},
		_category = "All",
		_balance = 0,
		_balanceLabel = balanceLabel,
		_resultLabel = resultLabel,
		_confirm = confirm,
		_confirmText = confirmText,
		_pendingEntry = nil,
		_busy = false,
		_onBuy = options.OnBuy,
		_onClose = options.OnClose,
		_open = false,
		_tabButtons = tabButtons,
	}, ShopUi)

	maid:Give(closeButton.Activated:Connect(function()
		self:Close()
	end))
	maid:Give(backdrop.Activated:Connect(function()
		self:Close()
	end))
	for category, tab in tabButtons do
		maid:Give(tab.Activated:Connect(function()
			self._category = category
			self:_refreshTabs()
			self:_renderGrid()
		end))
	end
	maid:Give(cancelButton.Activated:Connect(function()
		self._pendingEntry = nil
		confirm.Visible = false
	end))
	maid:Give(buyButton.Activated:Connect(function()
		local entry = self._pendingEntry
		if not entry or self._busy then
			return
		end
		self._pendingEntry = nil
		confirm.Visible = false
		self:_setBusy(true)
		-- Fresh idempotency key per confirmed purchase. Retries of THIS
		-- purchase reuse it server-side; a new click is a new purchase.
		local requestId = HttpService:GenerateGUID(false)
		self._onBuy(entry.Id, requestId)
		-- Safety: if the server never replies, un-busy after 10s so the
		-- shop cannot soft-lock. The purchase itself is server-resolved.
		task.delay(10, function()
			if self._busy then
				self:_setBusy(false)
				self:ShowResult(false, "No response from server — check your inventory before retrying.")
			end
		end)
	end))
	maid:Give(UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if not self._open or gameProcessed then
			return
		end
		if input.KeyCode == Enum.KeyCode.Escape
			or input.KeyCode == Enum.KeyCode.ButtonB
		then
			if self._confirm.Visible then
				self._confirm.Visible = false
				self._pendingEntry = nil
			else
				self:Close()
			end
		end
	end))

	self:_refreshTabs()
	return self
end

function ShopUi.Render(self: Shop, entries: { ShopEntry })
	self._entries = entries
	self:_renderGrid()
end

function ShopUi.SetBalance(self: Shop, coins: number)
	self._balance = coins
	self._balanceLabel.Text = "Coins: " .. UiKit.FormatNumber(coins)
	self:_renderGrid() -- affordability colors depend on balance
end

function ShopUi.ShowResult(self: Shop, success: boolean, message: string)
	self:_setBusy(false)
	self._resultLabel.Text = message
	self._resultLabel.TextColor3 = if success
		then UiKit.Theme.Colors.Success
		else UiKit.Theme.Colors.Danger
end

function ShopUi.Open(self: Shop)
	if self._open then
		return
	end
	self._open = true
	self._backdrop.Visible = true
	self._panel.Visible = true
	self._resultLabel.Text = ""
	UiKit.PopIn(self._panel)
	self:_renderGrid()
	for _, card in self._cards do
		if card.Button.Visible then
			GuiService.SelectedObject = card.Button
			break
		end
	end
end

function ShopUi.Close(self: Shop)
	if not self._open then
		return
	end
	self._open = false
	self._confirm.Visible = false
	self._pendingEntry = nil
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

function ShopUi.Toggle(self: Shop)
	if self._open then
		self:Close()
	else
		self:Open()
	end
end

function ShopUi.IsOpen(self: Shop): boolean
	return self._open
end

function ShopUi._setBusy(self: Shop, busy: boolean)
	self._busy = busy
	for _, card in self._cards do
		card.Button.Active = not busy
	end
	if busy then
		self._resultLabel.Text = "Processing..."
		self._resultLabel.TextColor3 = UiKit.Theme.Colors.TextSecondary
	end
end

function ShopUi._refreshTabs(self: Shop)
	for category, tab in self._tabButtons do
		if category == self._category then
			tab.BackgroundColor3 = UiKit.Theme.Colors.Primary
			tab.TextColor3 = UiKit.Theme.Colors.Background
		else
			tab.BackgroundColor3 = UiKit.Theme.Colors.SurfaceRaised
			tab.TextColor3 = UiKit.Theme.Colors.TextPrimary
		end
	end
end

function ShopUi._acquireCard(self: Shop, index: number): CardView
	local existing = self._cards[index]
	if existing then
		return existing
	end
	local colors = UiKit.Theme.Colors
	local button = UiKit.Create("TextButton", {
		Name = "Card" .. tostring(index),
		BackgroundColor3 = colors.Surface,
		BorderSizePixel = 0,
		Text = "",
		AutoButtonColor = false,
		Selectable = true,
		LayoutOrder = index,
		ClipsDescendants = true,
	}, self._grid) :: TextButton
	UiKit.Corner(button)
	UiKit.Stroke(button)

	local icon = UiKit.Create("ImageLabel", {
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 12),
		Size = UDim2.fromOffset(76, 76),
		BackgroundTransparency = 1,
		Active = false,
	}, button) :: ImageLabel

	local nameLabel = UiKit.Label(button, "", 16)
	nameLabel.Position = UDim2.fromOffset(10, 94)
	nameLabel.Size = UDim2.new(1, -20, 0, 44)
	nameLabel.TextWrapped = true
	nameLabel.TextXAlignment = Enum.TextXAlignment.Center
	nameLabel.TextYAlignment = Enum.TextYAlignment.Top

	local tagLabel = UiKit.Label(button, "", 12, colors.Background)
	tagLabel.Position = UDim2.fromOffset(8, 8)
	tagLabel.Size = UDim2.fromOffset(64, 20)
	tagLabel.TextXAlignment = Enum.TextXAlignment.Center
	tagLabel.BackgroundColor3 = colors.Gold
	tagLabel.BackgroundTransparency = 0
	UiKit.Corner(tagLabel, UDim.new(0, 6))

	local priceLabel = UiKit.Label(button, "", 17, colors.Gold)
	priceLabel.AnchorPoint = Vector2.new(0.5, 1)
	priceLabel.Position = UDim2.new(0.5, 0, 1, -12)
	priceLabel.Size = UDim2.new(1, -20, 0, 26)
	priceLabel.TextXAlignment = Enum.TextXAlignment.Center

	local card: CardView = {
		Button = button,
		NameLabel = nameLabel,
		PriceLabel = priceLabel,
		TagLabel = tagLabel,
		Icon = icon,
		Entry = nil,
	}
	self._cards[index] = card
	self._maid:Give(button.Activated:Connect(function()
		if card.Entry and not self._busy then
			self:_askConfirm(card.Entry)
		end
	end))
	return card
end

function ShopUi._renderGrid(self: Shop)
	local colors = UiKit.Theme.Colors
	local visible: { ShopEntry } = {}
	for _, entry in self._entries do
		if self._category == "All" or entry.Category == self._category then
			table.insert(visible, entry)
		end
	end
	for index, entry in visible do
		local card = self:_acquireCard(index)
		card.Entry = entry
		card.Button.Visible = true
		card.Button.LayoutOrder = index
		card.Icon.Image = entry.Icon
		card.NameLabel.Text = entry.Name
		card.TagLabel.Text = entry.Tag or ""
		card.TagLabel.Visible = entry.Tag ~= nil and entry.Tag ~= ""
		if entry.Owned then
			card.PriceLabel.Text = "Owned"
			card.PriceLabel.TextColor3 = colors.Success
			card.Icon.ImageTransparency = 0.35
		elseif entry.Currency == "Robux" then
			card.PriceLabel.Text = "R$ " .. UiKit.FormatNumber(entry.Price)
			card.PriceLabel.TextColor3 = colors.TextPrimary
			card.Icon.ImageTransparency = 0
		else
			card.PriceLabel.Text = UiKit.FormatNumber(entry.Price) .. " Coins"
			card.Icon.ImageTransparency = 0
			if self._balance < entry.Price then
				card.PriceLabel.TextColor3 = colors.Danger
			else
				card.PriceLabel.TextColor3 = colors.Gold
			end
		end
	end
	for index = #visible + 1, #self._cards do
		self._cards[index].Entry = nil
		self._cards[index].Button.Visible = false
	end
end

function ShopUi._askConfirm(self: Shop, entry: ShopEntry)
	if entry.Owned then
		self:ShowResult(false, "You already own " .. entry.Name .. ".")
		return
	end
	self._pendingEntry = entry
	local lines = { entry.Name }
	if entry.Description then
		table.insert(lines, entry.Description)
	end
	if entry.Currency == "Robux" then
		table.insert(lines, string.format("Price: R$ %s (Roblox purchase prompt)", UiKit.FormatNumber(entry.Price)))
	else
		table.insert(lines, string.format(
			"Price: %s Coins · Balance after: %s",
			UiKit.FormatNumber(entry.Price),
			UiKit.FormatNumber(self._balance - entry.Price)
		))
		if self._balance < entry.Price then
			table.insert(lines, "You do not have enough coins yet.")
		end
	end
	self._confirmText.Text = table.concat(lines, "\n")
	self._confirm.Visible = true
	UiKit.PopIn(self._confirm)
end

function ShopUi.Destroy(self: Shop)
	self._maid:Destroy()
end

return ShopUi
