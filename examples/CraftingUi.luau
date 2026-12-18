--!strict
--[[
	CraftingUi.luau — recipe list rendering the CraftingService snapshot.

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local crafting = CraftingUi.Init({
			Parent = playerGui,
			OnCraft = function(recipeId)
				-- caller mints the dedupe requestId and fires the remote;
				-- this module never talks to remotes itself.
				CraftRequest:FireServer(recipeId, HttpService:GenerateGUID(false))
			end,
		})
		CraftSync.OnClientEvent:Connect(function(s) crafting:Render(s) end)

	Trust/UX model:
	- Renders ONLY the server snapshot (recipe, inputs with Owned
	  counts, output, SuccessChance, ConsumeOnFail). The craft button
	  sends recipeId intent; the server re-checks station, level,
	  counts and capacity — a lit button is a hint, not a promise,
	  so the busy state clears on the next sync, not on click.
	- Honest odds, before commitment: when SuccessChance < 1 the row
	  states the exact percentage, and when ConsumeOnFail is set it
	  says plainly that materials are lost on failure. Hiding either
	  until after the roll is a dark pattern (roblox-monetization);
	  the validator greps this file for both disclosures.
	- Rows are pooled (MAX_ROWS) and reused across renders; a recipe
	  list that rebuilds Instances per sync hitches low-end phones
	  exactly when the player is spam-clicking craft.
	- Missing inputs are named with owned/needed counts ("IronBar
	  1/3"), never just a greyed button — the player must be able to
	  tell WHAT to go farm without opening another screen.
]]

local UiKit = require(script.Parent.UiKit)

local CraftingUi = {}
CraftingUi.__index = CraftingUi

export type RecipeRow = { [string]: any }
export type Options = {
	Parent: Instance,
	OnCraft: (recipeId: string) -> (),
	Title: string?,
}
type RowWidgets = {
	Frame: Frame,
	Title: TextLabel,
	Detail: TextLabel,
	Button: TextButton,
	RecipeId: string?,
}
export type CraftingWindow = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_panel: CanvasGroup,
		_rows: { RowWidgets },
		_options: Options,
		_busyRecipeId: string?,
	},
	CraftingUi
))

local MAX_ROWS = 8
local ROW_HEIGHT = 64

local function detailText(recipe: RecipeRow): (string, boolean)
	local parts: { string } = {}
	local canCraft = true
	for _, input in recipe.Inputs or {} do
		local owned = tonumber(input.Owned) or 0
		local needed = tonumber(input.Count) or 0
		if owned < needed then
			canCraft = false
		end
		table.insert(parts, tostring(input.ItemId) .. " " .. owned .. "/" .. needed)
	end
	local output = recipe.Output or {}
	local text = table.concat(parts, "  +  ")
		.. "  ->  " .. tostring(output.ItemId) .. " x" .. tostring(output.Count)
	local chance = tonumber(recipe.SuccessChance) or 1
	if chance < 1 then
		-- Disclosed odds: exact percentage, shown BEFORE the click.
		text ..= "\nSuccess chance: " .. math.floor(chance * 100 + 0.5) .. "%"
		if recipe.ConsumeOnFail == true then
			text ..= " — materials are lost on failure"
		else
			text ..= " — materials are returned on failure"
		end
	end
	if recipe.StationId then
		text ..= "\nStation: " .. tostring(recipe.StationId)
	end
	if recipe.MinLevel then
		text ..= "  Level " .. tostring(recipe.MinLevel) .. "+"
	end
	return text, canCraft
end

function CraftingUi.Init(options: Options): CraftingWindow
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "Crafting", 10)
	maid:Give(gui)
	local panel = UiKit.Panel(gui, UDim2.fromOffset(520, 120 + MAX_ROWS * (ROW_HEIGHT + 8)))
	panel.Visible = false
	maid:Give(UiKit.AttachResponsiveScale(panel))
	local title = UiKit.Label(panel, options.Title or "Crafting", 20)
	title.AnchorPoint = Vector2.new(0, 0)
	title.Position = UDim2.fromOffset(18, 12)
	title.Size = UDim2.fromOffset(400, 28)
	local rows: { RowWidgets } = {}
	local self = setmetatable({
		_maid = maid, _gui = gui, _panel = panel, _rows = rows,
		_options = options, _busyRecipeId = nil,
	}, CraftingUi) :: CraftingWindow
	for index = 1, MAX_ROWS do
		local frame = UiKit.Create("Frame", {
			Name = "Recipe" .. index,
			AnchorPoint = Vector2.new(0, 0),
			Position = UDim2.fromOffset(18, 48 + (index - 1) * (ROW_HEIGHT + 8)),
			Size = UDim2.new(1, -36, 0, ROW_HEIGHT),
			BackgroundColor3 = UiKit.Theme.Colors.Surface,
			BorderSizePixel = 0,
			Visible = false,
		}, panel) :: Frame
		UiKit.Corner(frame)
		UiKit.Stroke(frame)
		local rowTitle = UiKit.Label(frame, "", 16)
		rowTitle.AnchorPoint = Vector2.new(0, 0)
		rowTitle.Position = UDim2.fromOffset(12, 4)
		rowTitle.Size = UDim2.new(1, -140, 0, 22)
		local detail = UiKit.Label(frame, "", 13, UiKit.Theme.Colors.TextSecondary)
		detail.AnchorPoint = Vector2.new(0, 0)
		detail.Position = UDim2.fromOffset(12, 26)
		detail.Size = UDim2.new(1, -140, 0, ROW_HEIGHT - 30)
		detail.TextWrapped = true
		detail.TextYAlignment = Enum.TextYAlignment.Top
		local button = UiKit.Button(frame, "Craft", UDim2.fromOffset(104, 40))
		button.AnchorPoint = Vector2.new(1, 0.5)
		button.Position = UDim2.new(1, -12, 0.5, 0)
		local row: RowWidgets = {
			Frame = frame, Title = rowTitle, Detail = detail,
			Button = button, RecipeId = nil,
		}
		maid:Give(button.Activated:Connect(function()
			if row.RecipeId and self._busyRecipeId == nil then
				self._busyRecipeId = row.RecipeId
				UiKit.SetButtonEnabled(button, false)
				button.Text = "..."
				options.OnCraft(row.RecipeId)
			end
		end))
		table.insert(rows, row)
	end
	return self
end

function CraftingUi.Render(self: CraftingWindow, snapshot: { RecipeRow })
	self._panel.Visible = true
	self._busyRecipeId = nil -- a fresh sync is the server's answer
	for index, row in self._rows do
		local recipe = snapshot[index]
		if recipe then
			row.Frame.Visible = true
			row.RecipeId = tostring(recipe.RecipeId)
			row.Title.Text = tostring(recipe.Title or recipe.RecipeId)
			local text, canCraft = detailText(recipe)
			row.Detail.Text = text
			UiKit.SetButtonEnabled(row.Button, canCraft)
			row.Button.Text = if canCraft then "Craft" else "Missing"
		else
			row.Frame.Visible = false
			row.RecipeId = nil
		end
	end
end

function CraftingUi.SetVisible(self: CraftingWindow, visible: boolean)
	self._panel.Visible = visible
end

function CraftingUi.Destroy(self: CraftingWindow)
	self._maid:Destroy()
end

return CraftingUi
