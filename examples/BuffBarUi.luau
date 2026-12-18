--!strict
--[[
	BuffBarUi.luau — active buff/debuff chips rendering StatusSync.

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local buffs = BuffBarUi.Init({ Parent = playerGui })
		StatusSync.OnClientEvent:Connect(function(s) buffs:Render(s) end)
		-- caller drives the countdown at ~4 Hz; no loop owned here:
		RunService.Heartbeat:Connect(function() buffs:Tick() end)
		-- (throttle that in real code; Tick itself is cheap + pooled)

	Trust/perf model:
	- Renders ONLY the server snapshot ({EffectId, Kind, Stacks,
	  Remaining, Duration} from StatusEffectService). The countdown
	  between syncs is display interpolation from the last Remaining;
	  when it reaches zero the chip hides locally, but the effect's
	  real expiry is the server's next sync — the client never
	  declares a buff over (that is how cleanse exploits dress up).
	- Debuffs sort first, then soonest-expiring: the chip the player
	  must react to is never buried behind a 10-minute food buff.
	- Pooled MAX_CHIPS frames created once; Render/Tick only set
	  Text/Visible/colour. No Instance creation, no world scan, no
	  owned Heartbeat — the caller picks the rate (4 Hz is plenty
	  for second-granularity timers; 60 Hz is a battery bug).
	- Stacks show as "x3" only above 1, remaining time uses
	  UiKit.FormatCooldown, and the last 3 seconds switch the chip
	  to a warning colour so expiry is readable without numbers.
	- Icons are text initials by default (no asset dependency):
	  pass IconFor to map effectId -> image asset id if you have art.
]]

local UiKit = require(script.Parent.UiKit)

local BuffBarUi = {}
BuffBarUi.__index = BuffBarUi

export type EffectRow = { [string]: any }
export type Options = {
	Parent: Instance,
	IconFor: ((effectId: string) -> string?)?,
}
type Chip = {
	Frame: Frame,
	Label: TextLabel,
	Icon: ImageLabel,
	EffectId: string?,
	Kind: string,
	Stacks: number,
	ExpiresAt: number, -- local display clock (os.clock based)
}
export type BuffBar = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_bar: Frame,
		_chips: { Chip },
		_options: Options,
	},
	BuffBarUi
))

local MAX_CHIPS = 12
local CHIP_SIZE = 44
local EXPIRY_WARNING = 3

local function chipText(chip: Chip, remaining: number): string
	local text = UiKit.FormatCooldown(math.max(0, remaining))
	if chip.Stacks > 1 then
		text = "x" .. chip.Stacks .. " " .. text
	end
	return text
end

function BuffBarUi.Init(options: Options): BuffBar
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "BuffBar", 2)
	maid:Give(gui)
	local bar = UiKit.Create("Frame", {
		Name = "Bar",
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.fromOffset(12, 12),
		Size = UDim2.fromOffset(MAX_CHIPS * (CHIP_SIZE + 6), CHIP_SIZE + 18),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
	}, gui) :: Frame
	maid:Give(UiKit.AttachResponsiveScale(bar))
	local chips: { Chip } = {}
	for index = 1, MAX_CHIPS do
		local frame = UiKit.Create("Frame", {
			Name = "Chip" .. index,
			AnchorPoint = Vector2.new(0, 0),
			Position = UDim2.fromOffset((index - 1) * (CHIP_SIZE + 6), 0),
			Size = UDim2.fromOffset(CHIP_SIZE, CHIP_SIZE + 18),
			BackgroundColor3 = UiKit.Theme.Colors.Surface,
			BackgroundTransparency = 0.15,
			BorderSizePixel = 0,
			Visible = false,
		}, bar) :: Frame
		UiKit.Corner(frame)
		UiKit.Stroke(frame)
		local icon = UiKit.Create("ImageLabel", {
			Name = "Icon",
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.new(0.5, 0, 0, 4),
			Size = UDim2.fromOffset(28, 28),
			BackgroundTransparency = 1,
			Image = "",
		}, frame) :: ImageLabel
		local label = UiKit.Label(frame, "", 12)
		label.AnchorPoint = Vector2.new(0.5, 1)
		label.Position = UDim2.new(0.5, 0, 1, -2)
		label.Size = UDim2.fromOffset(CHIP_SIZE, 16)
		label.TextXAlignment = Enum.TextXAlignment.Center
		table.insert(chips, {
			Frame = frame, Label = label, Icon = icon,
			EffectId = nil, Kind = "Buff", Stacks = 1, ExpiresAt = 0,
		})
	end
	return setmetatable({
		_maid = maid, _gui = gui, _bar = bar, _chips = chips,
		_options = options,
	}, BuffBarUi) :: BuffBar
end

function BuffBarUi.Render(self: BuffBar, snapshot: { EffectRow })
	local sorted: { EffectRow } = {}
	for _, row in snapshot do
		table.insert(sorted, row)
	end
	table.sort(sorted, function(a, b)
		local aDebuff = a.Kind == "Debuff"
		local bDebuff = b.Kind == "Debuff"
		if aDebuff ~= bDebuff then
			return aDebuff
		end
		return (tonumber(a.Remaining) or 0) < (tonumber(b.Remaining) or 0)
	end)
	local now = os.clock()
	for index, chip in self._chips do
		local row = sorted[index]
		if row then
			chip.EffectId = tostring(row.EffectId)
			chip.Kind = tostring(row.Kind or "Buff")
			chip.Stacks = math.max(1, math.floor(tonumber(row.Stacks) or 1))
			chip.ExpiresAt = now + math.max(0, tonumber(row.Remaining) or 0)
			chip.Frame.Visible = true
			local iconId = if self._options.IconFor
				then self._options.IconFor(chip.EffectId)
				else nil
			chip.Icon.Image = iconId or ""
			chip.Icon.Visible = iconId ~= nil
		else
			chip.EffectId = nil
			chip.Frame.Visible = false
		end
	end
	self:Tick()
end

-- Display interpolation only: hides chips whose local countdown ran
-- out; the next server sync is the truth about what is active.
function BuffBarUi.Tick(self: BuffBar)
	local now = os.clock()
	for _, chip in self._chips do
		if chip.EffectId then
			local remaining = chip.ExpiresAt - now
			if remaining <= 0 then
				chip.Frame.Visible = false
			else
				chip.Frame.Visible = true
				chip.Label.Text = chipText(chip, remaining)
				if chip.Kind == "Debuff" then
					chip.Frame.BackgroundColor3 = Color3.fromRGB(90, 35, 40)
				elseif remaining <= EXPIRY_WARNING then
					chip.Frame.BackgroundColor3 = Color3.fromRGB(95, 75, 30)
				else
					chip.Frame.BackgroundColor3 = UiKit.Theme.Colors.Surface
				end
			end
		end
	end
end

function BuffBarUi.Destroy(self: BuffBar)
	self._maid:Destroy()
end

return BuffBarUi
