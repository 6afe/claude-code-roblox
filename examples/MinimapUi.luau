--!strict
--[[
	MinimapUi.luau — pooled, culled minimap (north-up).

	Client-only. Place in StarterPlayerScripts/UI/ next to UiKit.luau.

	Setup:
		local minimap = MinimapUi.Init({ Parent = playerGui, Range = 180 })
		-- caller throttles to ~10 Hz; this module owns no loop:
		minimap:Render(rootPart.Position, {
			{ X = npcPos.X, Z = npcPos.Z, Kind = "Enemy" },
			{ X = questPos.X, Z = questPos.Z, Kind = "Quest" },
		})

	Trust/perf model:
	- Blips render only positions the server already replicated to
	  this client. A minimap that asks the server "where is
	  everyone" is a wallhack with a round frame — never add that
	  remote. Enemy blips come from replicated models in range.
	- Fixed pool of MAX_BLIPS frames created once; Render reuses
	  them and hides the rest. No Instance creation per frame, no
	  Heartbeat owned here — the caller decides the rate (10 Hz is
	  plenty; 60 Hz minimaps are a mobile battery bug).
	- Out-of-range blips clamp to the rim (direction hint) for
	  Quest/Party kinds and hide for Enemy, so the map stays
	  readable instead of becoming confetti.
]]

local UiKit = require(script.Parent.UiKit)

local MinimapUi = {}
MinimapUi.__index = MinimapUi

export type Blip = { X: number, Z: number, Kind: string }
export type Options = { Parent: Instance, Range: number?, Size: number? }
export type MinimapWindow = typeof(setmetatable(
	{} :: {
		_maid: UiKit.Maid,
		_gui: ScreenGui,
		_frame: Frame,
		_blips: { Frame },
		_range: number,
		_size: number,
	},
	MinimapUi
))

local MAX_BLIPS = 32
local KIND_COLORS: { [string]: Color3 } = {
	Enemy = Color3.fromRGB(235, 80, 80),
	Quest = Color3.fromRGB(250, 200, 80),
	Party = Color3.fromRGB(90, 200, 250),
	Npc = Color3.fromRGB(160, 220, 160),
	Loot = Color3.fromRGB(220, 140, 250),
}

function MinimapUi.Init(options: Options): MinimapWindow
	local maid = UiKit.NewMaid()
	local gui = UiKit.ScreenGui(options.Parent, "Minimap", 1)
	maid:Give(gui)
	local size = options.Size or 150
	local frame = UiKit.Create("Frame", {
		Name = "MinimapFrame",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -14, 0, 14),
		Size = UDim2.fromOffset(size, size),
		BackgroundColor3 = UiKit.Theme.Colors.Background,
		BackgroundTransparency = 0.25,
		BorderSizePixel = 0,
		ClipsDescendants = true,
	}, gui) :: Frame
	UiKit.Corner(frame, UDim.new(0.5, 0))
	UiKit.Stroke(frame)
	local north = UiKit.Label(frame, "N", 13, UiKit.Theme.Colors.TextSecondary)
	north.AnchorPoint = Vector2.new(0.5, 0)
	north.Position = UDim2.new(0.5, 0, 0, 2)
	north.Size = UDim2.fromOffset(20, 16)
	north.TextXAlignment = Enum.TextXAlignment.Center
	local selfDot = UiKit.Create("Frame", {
		Name = "SelfDot",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(9, 9),
		BackgroundColor3 = Color3.fromRGB(255, 255, 255),
		BorderSizePixel = 0,
		ZIndex = 5,
	}, frame) :: Frame
	UiKit.Corner(selfDot, UDim.new(0.5, 0))
	local blips: { Frame } = {}
	for index = 1, MAX_BLIPS do
		local blip = UiKit.Create("Frame", {
			Name = "Blip" .. index,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(7, 7),
			BackgroundColor3 = Color3.fromRGB(255, 255, 255),
			BorderSizePixel = 0,
			Visible = false,
			ZIndex = 4,
		}, frame) :: Frame
		UiKit.Corner(blip, UDim.new(0.5, 0))
		table.insert(blips, blip)
	end
	local self = setmetatable({
		_maid = maid, _gui = gui, _frame = frame, _blips = blips,
		_range = options.Range or 180, _size = size,
	}, MinimapUi)
	return self
end

function MinimapUi.Render(self: MinimapWindow, center: Vector3, blips: { Blip })
	local half = self._size / 2
	local scale = half / self._range
	local used = 0
	for _, blip in blips do
		if used >= MAX_BLIPS then
			break
		end
		local dx = blip.X - center.X
		local dz = blip.Z - center.Z
		local distance = math.sqrt(dx * dx + dz * dz)
		local clampToRim = blip.Kind == "Quest" or blip.Kind == "Party"
		if distance <= self._range or clampToRim then
			local factor = 1
			if distance > self._range and distance > 0 then
				factor = self._range / distance
			end
			used += 1
			local frame = self._blips[used]
			frame.Position = UDim2.fromOffset(
				half + dx * scale * factor, half + dz * scale * factor)
			frame.BackgroundColor3 = KIND_COLORS[blip.Kind]
				or UiKit.Theme.Colors.TextSecondary
			frame.Visible = true
		end
	end
	for index = used + 1, MAX_BLIPS do
		self._blips[index].Visible = false
	end
end

function MinimapUi.SetVisible(self: MinimapWindow, visible: boolean)
	self._frame.Visible = visible
end

function MinimapUi.Destroy(self: MinimapWindow)
	self._maid:Destroy()
end

return MinimapUi
