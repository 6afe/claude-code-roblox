--!strict
--[[
	InventoryUi.luau — inventory panel: grid, category tabs, search, detail
	pane with equip/use/drop actions.

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local inventory = InventoryUi.Init({
			Parent = playerGui,
			OnAction = function(action, entry) -- "Equip"|"Unequip"|"Use"|"Drop"
				-- Intent only: send the reference, server re-validates
				-- ownership/slot/rules (InventoryService contract).
				InventoryRemote:FireServer(action, entry.Uid or entry.ItemId)
			end,
			OnClose = function() menuStack:Pop() end,
		})
		inventory:Render(serverSnapshot) -- full snapshot, coalesced server-side
		inventory:Open() / inventory:Close() / inventory:Toggle()

	Contract with InventoryService: Render takes the FULL snapshot every
	time (never deltas) and rebuilds the visible grid from it. The client
	never predicts ownership — if the server snapshot doesn't contain it,
	it isn't in the bag, whatever the player just clicked. Slot frames are
	pooled and reused across renders (a 200-item bag must not create 200
	instances per loot pickup).

	Entries: { ItemId, Uid?, Name, Icon, Count, Rarity, Category,
	           Equipped, Level?, Description?, Stats? = { "ATK +12", ... } }
	Display fields (Name/Icon/Rarity) come from your shared item registry;
	ownership fields (Count/Equipped/Uid) come from the server snapshot.
	Merge them before Render; never trust display data for game logic.

	Drop is two-step (Drop -> "Confirm drop?") because it is destructive
	and mobile taps are imprecise. Gamepad: focus lands on the first slot
	on open and returns to the opener on close (caller passes focus back
	via OnClose if needed).
]]

local GuiService = game:GetService("GuiService")
local UserInputService = game:GetService("UserInputService")

local UiKit = require(script.Parent.UiKit)

local InventoryUi = {}
InventoryUi.__index = InventoryUi

export type InventoryEntry = {
	ItemId: string,
	Uid: string?,
	Name: string,
	Icon: string,
	Count: number,
	Rarity: string,
	Category: string, -- "Weapon" | "Armor" | "Consumable" | "Material" | ...
	Equipped: boolean,
	Level: number?,
	Description: string?,
	Stats: { string }?,
}

type SlotView = {
	Button: TextButton,
	Icon: ImageLabel,
	CountLabel: TextLabel,
	EquippedBadge: TextLabel,
	Entry: InventoryEntry?,
}

export type Inventory = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_panel: CanvasGroup,
		_backdrop: TextButton,
		_grid: ScrollingFrame,
		_slots: { SlotView },
		_entries: { InventoryEntry },
		_category: string,
		_search: string,
		_selected: InventoryEntry?,
		_detailName: TextLabel,
		_detailMeta: TextLabel,
		_detailBody: TextLabel,
		_actionButtons: { [string]: TextButton },
		_capacityLabel: TextLabel,
		_emptyLabel: TextLabel,
		_onAction: (string, InventoryEntry) -> (),
		_onClose: (() -> ())?,
		_open: boolean,
		_dropArmed: boolean,
		_tabButtons: { [string]: TextButton },
	},
	InventoryUi
))

local CATEGORIES = { "All", "Weapon", "Armor", "Consumable", "Material" }
local RARITY_ORDER: { [string]: number } = {
	Mythic = 5,
	Legendary = 4,
	Epic = 3,
	Rare = 2,
	Common = 1,
}

function InventoryUi.Init(options: {
	Parent: Instance,
	OnAction: (string, InventoryEntry) -> (),
	OnClose: (() -> ())?,
}): Inventory
	local colors = UiKit.Theme.Colors
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "Inventory", 10)
	maid:Give(gui)

	-- Dim backdrop: click outside the panel closes (desktop/tablet);
	-- panel itself is Active so clicks on it don't fall through.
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

	local panel = UiKit.Panel(gui, UDim2.fromOffset(760, 520))
	panel.Visible = false
	maid:Give(UiKit.AttachResponsiveScale(panel, {
		Design = Vector2.new(900, 640),
		Min = 0.42,
		Max = 1.25,
	}))

	local title = UiKit.Label(panel, "Inventory", 24)
	title.Position = UDim2.fromOffset(20, 14)
	title.Size = UDim2.fromOffset(240, 32)

	local capacityLabel = UiKit.Label(panel, "", 15, colors.TextSecondary)
	capacityLabel.Position = UDim2.fromOffset(20, 48)
	capacityLabel.Size = UDim2.fromOffset(240, 22)

	local closeButton = UiKit.Button(panel, "✕", UDim2.fromOffset(44, 44))
	closeButton.AnchorPoint = Vector2.new(1, 0)
	closeButton.Position = UDim2.new(1, -16, 0, 14)
	closeButton.TextSize = 18

	local searchBox = UiKit.Create("TextBox", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -72, 0, 16),
		Size = UDim2.fromOffset(200, 40),
		BackgroundColor3 = colors.Surface,
		BorderSizePixel = 0,
		Font = UiKit.Theme.FontBody,
		PlaceholderText = "Search items...",
		PlaceholderColor3 = colors.TextDisabled,
		Text = "",
		TextSize = 15,
		TextColor3 = colors.TextPrimary,
		ClearTextOnFocus = false,
	}, panel) :: TextBox
	UiKit.Corner(searchBox, UiKit.Theme.CornerSmall)
	UiKit.Stroke(searchBox)

	-- Category tabs.
	local tabButtons: { [string]: TextButton } = {}
	for index, category in CATEGORIES do
		local tab = UiKit.Button(panel, category, UDim2.fromOffset(104, 36))
		tab.Position = UDim2.fromOffset(20 + (index - 1) * 112, 78)
		tab.TextSize = 14
		tabButtons[category] = tab
	end

	-- Item grid (left) + detail pane (right). Grid scrolls; detail fixed.
	local grid = UiKit.Create("ScrollingFrame", {
		Name = "ItemGrid",
		Position = UDim2.fromOffset(20, 126),
		Size = UDim2.new(0, 472, 1, -146),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 6,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(),
	}, panel) :: ScrollingFrame
	UiKit.Create("UIGridLayout", {
		CellSize = UDim2.fromOffset(84, 84),
		CellPadding = UDim2.fromOffset(10, 10),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, grid)

	local emptyLabel = UiKit.Label(panel, "Nothing here yet.", 16, colors.TextSecondary)
	emptyLabel.Position = UDim2.fromOffset(20, 200)
	emptyLabel.Size = UDim2.fromOffset(472, 30)
	emptyLabel.TextXAlignment = Enum.TextXAlignment.Center
	emptyLabel.Visible = false

	local detail = UiKit.Create("Frame", {
		Name = "DetailPane",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -20, 0, 126),
		Size = UDim2.new(0, 224, 1, -146),
		BackgroundColor3 = colors.Surface,
		BorderSizePixel = 0,
	}, panel) :: Frame
	UiKit.Corner(detail)
	UiKit.Stroke(detail)
	UiKit.Padding(detail, 14)

	local detailName = UiKit.Label(detail, "Select an item", 19)
	detailName.Size = UDim2.new(1, 0, 0, 48)
	detailName.TextWrapped = true
	detailName.TextYAlignment = Enum.TextYAlignment.Top

	local detailMeta = UiKit.Label(detail, "", 13, colors.TextSecondary)
	detailMeta.Position = UDim2.fromOffset(0, 50)
	detailMeta.Size = UDim2.new(1, 0, 0, 20)

	local detailBody = UiKit.Label(detail, "", 14, colors.TextSecondary)
	detailBody.Font = UiKit.Theme.FontBody
	detailBody.Position = UDim2.fromOffset(0, 76)
	detailBody.Size = UDim2.new(1, 0, 0, 170)
	detailBody.TextWrapped = true
	detailBody.TextYAlignment = Enum.TextYAlignment.Top

	local actionButtons: { [string]: TextButton } = {}
	local actionNames = { "Equip", "Use", "Drop" }
	for index, actionName in actionNames do
		local button = UiKit.Button(detail, actionName, UDim2.new(1, 0, 0, 44))
		button.AnchorPoint = Vector2.new(0, 1)
		button.Position = UDim2.new(0, 0, 1, -(3 - index) * 52)
		actionButtons[actionName] = button
	end

	local self = setmetatable({
		_maid = maid,
		_gui = gui,
		_panel = panel,
		_backdrop = backdrop,
		_grid = grid,
		_slots = {},
		_entries = {},
		_category = "All",
		_search = "",
		_selected = nil,
		_detailName = detailName,
		_detailMeta = detailMeta,
		_detailBody = detailBody,
		_actionButtons = actionButtons,
		_capacityLabel = capacityLabel,
		_emptyLabel = emptyLabel,
		_onAction = options.OnAction,
		_onClose = options.OnClose,
		_open = false,
		_dropArmed = false,
		_tabButtons = tabButtons,
	}, InventoryUi)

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
	maid:Give(searchBox:GetPropertyChangedSignal("Text"):Connect(function()
		self._search = string.lower(searchBox.Text)
		self:_renderGrid()
	end))
	for actionName, button in actionButtons do
		maid:Give(button.Activated:Connect(function()
			self:_activateAction(actionName)
		end))
	end
	-- Esc / gamepad B closes the topmost menu (this panel when open).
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

	self:_refreshTabs()
	self:_refreshDetail()
	return self
end

function InventoryUi.Render(self: Inventory, entries: { InventoryEntry }, capacityText: string?)
	self._entries = entries
	if capacityText then
		self._capacityLabel.Text = capacityText
	end
	-- Keep selection if the item still exists; else clear it (it was
	-- consumed/dropped/traded — stale detail pane = duping confusion).
	if self._selected then
		local stillExists = false
		for _, entry in entries do
			if entry.Uid == self._selected.Uid and entry.ItemId == self._selected.ItemId then
				self._selected = entry
				stillExists = true
				break
			end
		end
		if not stillExists then
			self._selected = nil
		end
	end
	self:_renderGrid()
	self:_refreshDetail()
end

function InventoryUi.Open(self: Inventory)
	if self._open then
		return
	end
	self._open = true
	self._backdrop.Visible = true
	self._panel.Visible = true
	UiKit.PopIn(self._panel)
	self:_renderGrid()
	-- Gamepad: focus first visible slot so navigation has a starting point.
	for _, slot in self._slots do
		if slot.Button.Visible then
			GuiService.SelectedObject = slot.Button
			break
		end
	end
end

function InventoryUi.Close(self: Inventory)
	if not self._open then
		return
	end
	self._open = false
	self._dropArmed = false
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

function InventoryUi.Toggle(self: Inventory)
	if self._open then
		self:Close()
	else
		self:Open()
	end
end

function InventoryUi.IsOpen(self: Inventory): boolean
	return self._open
end

function InventoryUi._refreshTabs(self: Inventory)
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

function InventoryUi._visibleEntries(self: Inventory): { InventoryEntry }
	local visible: { InventoryEntry } = {}
	for _, entry in self._entries do
		local categoryOk = self._category == "All" or entry.Category == self._category
		local searchOk = self._search == ""
			or string.find(string.lower(entry.Name), self._search, 1, true) ~= nil
		if categoryOk and searchOk then
			table.insert(visible, entry)
		end
	end
	-- Equipped first, then rarity, then name: stable, scannable order.
	table.sort(visible, function(a, b)
		if a.Equipped ~= b.Equipped then
			return a.Equipped
		end
		local rarityA = RARITY_ORDER[a.Rarity] or 0
		local rarityB = RARITY_ORDER[b.Rarity] or 0
		if rarityA ~= rarityB then
			return rarityA > rarityB
		end
		return a.Name < b.Name
	end)
	return visible
end

function InventoryUi._acquireSlot(self: Inventory, index: number): SlotView
	local existing = self._slots[index]
	if existing then
		return existing
	end
	local colors = UiKit.Theme.Colors
	local button = UiKit.Create("TextButton", {
		Name = "Slot" .. tostring(index),
		BackgroundColor3 = colors.Surface,
		BorderSizePixel = 0,
		Text = "",
		AutoButtonColor = false,
		Selectable = true,
		LayoutOrder = index,
		ClipsDescendants = true,
	}, self._grid) :: TextButton
	UiKit.Corner(button)
	UiKit.Stroke(button, colors.Stroke, 1.5)

	local icon = UiKit.Create("ImageLabel", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.44),
		Size = UDim2.fromOffset(52, 52),
		BackgroundTransparency = 1,
		Active = false,
	}, button) :: ImageLabel

	local countLabel = UiKit.Label(button, "", 14)
	countLabel.AnchorPoint = Vector2.new(1, 1)
	countLabel.Position = UDim2.new(1, -6, 1, -4)
	countLabel.Size = UDim2.fromOffset(44, 18)
	countLabel.TextXAlignment = Enum.TextXAlignment.Right

	local equippedBadge = UiKit.Label(button, "E", 12, colors.Success)
	equippedBadge.Position = UDim2.fromOffset(6, 4)
	equippedBadge.Size = UDim2.fromOffset(18, 18)
	equippedBadge.Visible = false

	local slot: SlotView = {
		Button = button,
		Icon = icon,
		CountLabel = countLabel,
		EquippedBadge = equippedBadge,
		Entry = nil,
	}
	self._slots[index] = slot
	self._maid:Give(button.Activated:Connect(function()
		if slot.Entry then
			self._selected = slot.Entry
			self._dropArmed = false
			self:_renderGrid()
			self:_refreshDetail()
		end
	end))
	return slot
end

function InventoryUi._renderGrid(self: Inventory)
	local visible = self:_visibleEntries()
	self._emptyLabel.Visible = #visible == 0
	for index, entry in visible do
		local slot = self:_acquireSlot(index)
		slot.Entry = entry
		slot.Button.Visible = true
		slot.Button.LayoutOrder = index
		slot.Icon.Image = entry.Icon
		slot.CountLabel.Text = if entry.Count > 1 then "x" .. tostring(entry.Count) else ""
		slot.EquippedBadge.Visible = entry.Equipped
		local stroke = slot.Button:FindFirstChildOfClass("UIStroke")
		if stroke then
			local selected = self._selected ~= nil
				and self._selected.Uid == entry.Uid
				and self._selected.ItemId == entry.ItemId
			stroke.Color = if selected
				then UiKit.Theme.Colors.Gold
				else UiKit.RarityColor(entry.Rarity)
			stroke.Thickness = if selected then 3 else 1.5
		end
	end
	for index = #visible + 1, #self._slots do
		self._slots[index].Entry = nil
		self._slots[index].Button.Visible = false
	end
end

function InventoryUi._refreshDetail(self: Inventory)
	local entry = self._selected
	local equipButton = self._actionButtons.Equip
	local useButton = self._actionButtons.Use
	local dropButton = self._actionButtons.Drop
	if not entry then
		self._detailName.Text = "Select an item"
		self._detailMeta.Text = ""
		self._detailBody.Text = "Tap an item to see its stats and actions."
		UiKit.SetButtonEnabled(equipButton, false)
		UiKit.SetButtonEnabled(useButton, false)
		UiKit.SetButtonEnabled(dropButton, false)
		dropButton.Text = "Drop"
		return
	end
	self._detailName.Text = entry.Name
	self._detailName.TextColor3 = UiKit.RarityColor(entry.Rarity)
	local meta = entry.Rarity .. " · " .. entry.Category
	if entry.Level then
		meta ..= " · Lv. " .. tostring(entry.Level)
	end
	if entry.Equipped then
		meta ..= " · Equipped"
	end
	self._detailMeta.Text = meta
	local lines: { string } = {}
	if entry.Description then
		table.insert(lines, entry.Description)
	end
	if entry.Stats then
		for _, statLine in entry.Stats do
			table.insert(lines, statLine)
		end
	end
	self._detailBody.Text = table.concat(lines, "\n")
	equipButton.Text = if entry.Equipped then "Unequip" else "Equip"
	UiKit.SetButtonEnabled(equipButton, entry.Category == "Weapon" or entry.Category == "Armor")
	UiKit.SetButtonEnabled(useButton, entry.Category == "Consumable")
	UiKit.SetButtonEnabled(dropButton, not entry.Equipped)
	dropButton.Text = if self._dropArmed then "Confirm drop?" else "Drop"
end

function InventoryUi._activateAction(self: Inventory, actionName: string)
	local entry = self._selected
	if not entry then
		return
	end
	if actionName == "Equip" then
		self._onAction(if entry.Equipped then "Unequip" else "Equip", entry)
	elseif actionName == "Use" then
		self._onAction("Use", entry)
	elseif actionName == "Drop" then
		if not self._dropArmed then
			self._dropArmed = true
			self:_refreshDetail()
			task.delay(3, function()
				if self._dropArmed then
					self._dropArmed = false
					self:_refreshDetail()
				end
			end)
			return
		end
		self._dropArmed = false
		self._onAction("Drop", entry)
	end
end

function InventoryUi.Destroy(self: Inventory)
	self._maid:Destroy()
end

return InventoryUi
