--!strict
--[[
	ProceduralMap.luau — seeded dungeon generation from first principles.

	No asset packs, no free models: rooms are rectangles, corridors are
	L-shaped carves, walls are merged Part runs. Same seed + same config
	always produces the same map, so bug reports are reproducible
	("seed 12345, room 3 unreachable") and the server can regenerate and
	validate what a client claims to see.

	Generation is data-first: `generate` returns a boolean grid plus
	metadata and proves connectivity with a flood fill before a single
	Part exists. That makes it unit-testable headlessly (Lune/TestEZ)
	across thousands of seeds. `build` then turns data into geometry,
	merging horizontal wall runs so instance count stays low.

	Usage (server):
		local ProceduralMap = require(ServerScriptService.ProceduralMap)
		local map = ProceduralMap.generate(12345, ProceduralMap.defaultConfig)
		local folder = ProceduralMap.build(map, ProceduralMap.defaultConfig)
		folder.Parent = workspace
		-- map.spawn / map.exit are grid coords; convert with cellToWorld.
]]

export type Config = {
	gridWidth: number,
	gridHeight: number,
	roomTries: number,
	minRoomSize: number,
	maxRoomSize: number,
	extraLoops: number, -- extra corridors beyond the spanning chain
	cellSize: number, -- studs per grid cell
	wallHeight: number,
	floorColor: Color3,
	wallColor: Color3,
}

export type Room = { x: number, y: number, w: number, h: number }
export type Cell = { x: number, y: number }

export type MapData = {
	seed: number,
	width: number,
	height: number,
	walls: { { boolean } }, -- walls[y][x], 1-indexed
	rooms: { Room },
	spawn: Cell,
	exit: Cell,
}

local ProceduralMap = {}

ProceduralMap.defaultConfig = table.freeze({
	gridWidth = 48,
	gridHeight = 48,
	roomTries = 60,
	minRoomSize = 5,
	maxRoomSize = 11,
	extraLoops = 3,
	cellSize = 6,
	wallHeight = 12,
	floorColor = Color3.fromRGB(70, 72, 82),
	wallColor = Color3.fromRGB(105, 108, 122),
}) :: Config

local function roomCenter(room: Room): Cell
	return { x = room.x + room.w // 2, y = room.y + room.h // 2 }
end

local function carveRoom(walls: { { boolean } }, room: Room)
	for y = room.y, room.y + room.h - 1 do
		for x = room.x, room.x + room.w - 1 do
			walls[y][x] = false
		end
	end
end

-- L-shaped corridor: horizontal leg then vertical leg (order from rng so
-- layouts don't all bend the same way).
local function carveCorridor(walls: { { boolean } }, a: Cell, b: Cell, horizontalFirst: boolean)
	local function carveH(y: number, x1: number, x2: number)
		for x = math.min(x1, x2), math.max(x1, x2) do
			walls[y][x] = false
		end
	end
	local function carveV(x: number, y1: number, y2: number)
		for y = math.min(y1, y2), math.max(y1, y2) do
			walls[y][x] = false
		end
	end
	if horizontalFirst then
		carveH(a.y, a.x, b.x)
		carveV(b.x, a.y, b.y)
	else
		carveV(a.x, a.y, b.y)
		carveH(b.y, a.x, b.x)
	end
end

-- Flood fill from spawn; returns count of reachable floor cells.
local function reachableFloor(walls: { { boolean } }, width: number, height: number, start: Cell): number
	local seen: { { boolean } } = {}
	for y = 1, height do
		seen[y] = table.create(width, false)
	end
	local stack: { Cell } = { start }
	seen[start.y][start.x] = true
	local count = 0
	while #stack > 0 do
		local cell = table.remove(stack) :: Cell
		count += 1
		for _, dir in { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } } do
			local nx, ny = cell.x + dir[1], cell.y + dir[2]
			if nx >= 1 and ny >= 1 and nx <= width and ny <= height then
				if not walls[ny][nx] and not seen[ny][nx] then
					seen[ny][nx] = true
					table.insert(stack, { x = nx, y = ny })
				end
			end
		end
	end
	return count
end

function ProceduralMap.generate(seed: number, config: Config): MapData
	local rng = Random.new(seed)
	local width, height = config.gridWidth, config.gridHeight

	-- Start solid; carve floor out of it. Border always stays wall.
	local walls: { { boolean } } = {}
	for y = 1, height do
		walls[y] = table.create(width, true)
	end

	-- Scatter non-overlapping rooms (1-cell padding = no shared walls).
	local rooms: { Room } = {}
	for _ = 1, config.roomTries do
		local w = rng:NextInteger(config.minRoomSize, config.maxRoomSize)
		local h = rng:NextInteger(config.minRoomSize, config.maxRoomSize)
		local x = rng:NextInteger(2, width - w - 1)
		local y = rng:NextInteger(2, height - h - 1)
		local overlaps = false
		for _, r in rooms do
			if x < r.x + r.w + 1 and x + w + 1 > r.x and y < r.y + r.h + 1 and y + h + 1 > r.y then
				overlaps = true
				break
			end
		end
		if not overlaps then
			table.insert(rooms, { x = x, y = y, w = w, h = h })
		end
	end
	assert(#rooms >= 2, "ProceduralMap: config too tight to place 2 rooms")

	for _, room in rooms do
		carveRoom(walls, room)
	end

	-- Spanning chain guarantees every room is reachable; extra random
	-- corridors add loops so routes aren't a single forced path.
	for i = 2, #rooms do
		carveCorridor(walls, roomCenter(rooms[i - 1]), roomCenter(rooms[i]), rng:NextNumber() < 0.5)
	end
	for _ = 1, config.extraLoops do
		local a = rooms[rng:NextInteger(1, #rooms)]
		local b = rooms[rng:NextInteger(1, #rooms)]
		if a ~= b then
			carveCorridor(walls, roomCenter(a), roomCenter(b), rng:NextNumber() < 0.5)
		end
	end

	local spawn = roomCenter(rooms[1])
	local exit = roomCenter(rooms[#rooms])

	-- Prove connectivity before anyone builds geometry from this.
	local totalFloor = 0
	for y = 1, height do
		for x = 1, width do
			if not walls[y][x] then
				totalFloor += 1
			end
		end
	end
	assert(
		reachableFloor(walls, width, height, spawn) == totalFloor,
		`ProceduralMap: seed {seed} produced disconnected floor (bug)`
	)

	return {
		seed = seed,
		width = width,
		height = height,
		walls = walls,
		rooms = rooms,
		spawn = spawn,
		exit = exit,
	}
end

function ProceduralMap.cellToWorld(cell: Cell, config: Config): Vector3
	return Vector3.new((cell.x - 0.5) * config.cellSize, 0, (cell.y - 0.5) * config.cellSize)
end

-- Turns data into Parts. Horizontal wall runs merge into one Part each,
-- so a 48x48 map is typically a few hundred instances, not thousands.
function ProceduralMap.build(map: MapData, config: Config): Folder
	local folder = Instance.new("Folder")
	folder.Name = `ProceduralMap_{map.seed}`

	local floor = Instance.new("Part")
	floor.Name = "Floor"
	floor.Anchored = true
	floor.Size = Vector3.new(map.width * config.cellSize, 1, map.height * config.cellSize)
	floor.Position = Vector3.new(floor.Size.X / 2, -0.5, floor.Size.Z / 2)
	floor.Color = config.floorColor
	floor.Material = Enum.Material.Slate
	floor.TopSurface = Enum.SurfaceType.Smooth
	floor.Parent = folder

	for y = 1, map.height do
		local x = 1
		while x <= map.width do
			if map.walls[y][x] then
				local runStart = x
				while x <= map.width and map.walls[y][x] do
					x += 1
				end
				local runLength = x - runStart
				local wall = Instance.new("Part")
				wall.Name = "Wall"
				wall.Anchored = true
				wall.Size = Vector3.new(runLength * config.cellSize, config.wallHeight, config.cellSize)
				wall.Position = Vector3.new(
					(runStart - 1 + runLength / 2) * config.cellSize,
					config.wallHeight / 2,
					(y - 0.5) * config.cellSize
				)
				wall.Color = config.wallColor
				wall.Material = Enum.Material.Brick
				wall.TopSurface = Enum.SurfaceType.Smooth
				wall.BottomSurface = Enum.SurfaceType.Smooth
				wall.Parent = folder
			else
				x += 1
			end
		end
	end

	return folder
end

return ProceduralMap
