--!strict
--[[
	SpatialGrid.luau — XZ spatial hash for "what is near X?" queries.

	Pure module (no game services, plain numbers in/out): server or
	client, unit-testable in Lune/TestEZ. Use it wherever the naive
	version is a GetDescendants/whole-list scan per tick: enemy target
	acquisition, tower range checks, loot magnet, AoE hit lists,
	minimap blip culling. A scan is O(n) per querier — 40 towers x
	200 enemies x 10 Hz is 80k distance checks a second before any
	game logic runs; the grid makes each query O(neighbours).

	Setup:
		local grid = SpatialGrid.New(16) -- cell size ~= typical query radius
		grid:Insert(enemyId, pos.X, pos.Z)
		grid:Move(enemyId, pos.X, pos.Z)   -- cheap no-op within a cell
		grid:Remove(enemyId)               -- on death/despawn, always
		local out: { string } = {}
		local n = grid:QueryRadius(towerPos.X, towerPos.Z, 30, out, 64)
		for i = 1, n do ... out[i] is an id within 30 studs (XZ) ... end

	Design rules:
	- Cell size ~= your most common query radius. Much smaller and a
	  query walks mostly-empty cells; much larger and every query
	  distance-checks a crowd. One grid per radius class beats one
	  compromised grid (towers 30, loot magnet 8: two grids).
	- QueryRadius writes into a CALLER-OWNED buffer and returns a
	  count: zero allocation per query after warm-up. Reuse one
	  buffer per system; never hold it across a yield.
	- MaxResults is a hard cap, not a hint: a query in a dense spawn
	  pile stops at the cap instead of returning 2,000 ids into your
	  tick. Order is unspecified — if you need nearest-first, use
	  Nearest (single best) or sort the capped result yourself.
	- Y is ignored on purpose (XZ plane). Vertical games (cliffs,
	  flying) filter by height after the query; a 3D grid for a
	  mostly-flat map wastes cells and cache.
	- Ids are strings (entity ids, placement ids, user ids as
	  strings). Positions are copied numbers — the grid never holds
	  Instance references, so a destroyed model cannot leak through
	  it; but you must still Remove on death or queries return ids
	  whose entity is gone (resolve-and-skip at the call site).
	- NaN/inf positions are rejected at Insert/Move: one NaN entity
	  would poison its cell key forever and vanish from queries
	  silently. Failing loud at insert finds the bad physics step.
]]

export type Grid = typeof(setmetatable(
	{} :: {
		_cellSize: number,
		_cells: { [string]: { [string]: boolean } },
		_pos: { [string]: { X: number, Z: number, Key: string } },
		_count: number,
	},
	{} :: { __index: any }
))

local SpatialGrid = {}
SpatialGrid.__index = SpatialGrid

local function isFinite(value: number): boolean
	return value == value and value ~= math.huge and value ~= -math.huge
end

function SpatialGrid.New(cellSize: number): Grid
	assert(isFinite(cellSize) and cellSize > 0, "cellSize must be a positive number")
	local self = setmetatable({}, SpatialGrid)
	self._cellSize = cellSize
	self._cells = {}
	self._pos = {}
	self._count = 0
	return self :: Grid
end

local function keyFor(self: Grid, x: number, z: number): string
	return math.floor(x / self._cellSize) .. "," .. math.floor(z / self._cellSize)
end

function SpatialGrid.Insert(self: Grid, id: string, x: number, z: number)
	assert(isFinite(x) and isFinite(z), "position must be finite")
	assert(self._pos[id] == nil, "id already inserted: " .. id .. " (use Move)")
	local key = keyFor(self, x, z)
	local cell = self._cells[key]
	if not cell then
		cell = {}
		self._cells[key] = cell
	end
	cell[id] = true
	self._pos[id] = { X = x, Z = z, Key = key }
	self._count += 1
end

-- Returns false when the id is unknown (already removed) so callers
-- can detect death races instead of resurrecting a corpse entry.
function SpatialGrid.Move(self: Grid, id: string, x: number, z: number): boolean
	assert(isFinite(x) and isFinite(z), "position must be finite")
	local entry = self._pos[id]
	if not entry then
		return false
	end
	entry.X = x
	entry.Z = z
	local key = keyFor(self, x, z)
	if key ~= entry.Key then
		local oldCell = self._cells[entry.Key]
		if oldCell then
			oldCell[id] = nil
			if next(oldCell) == nil then
				self._cells[entry.Key] = nil -- empty cells must not accumulate
			end
		end
		local cell = self._cells[key]
		if not cell then
			cell = {}
			self._cells[key] = cell
		end
		cell[id] = true
		entry.Key = key
	end
	return true
end

function SpatialGrid.Remove(self: Grid, id: string): boolean
	local entry = self._pos[id]
	if not entry then
		return false
	end
	local cell = self._cells[entry.Key]
	if cell then
		cell[id] = nil
		if next(cell) == nil then
			self._cells[entry.Key] = nil
		end
	end
	self._pos[id] = nil
	self._count -= 1
	return true
end

function SpatialGrid.Contains(self: Grid, id: string): boolean
	return self._pos[id] ~= nil
end

function SpatialGrid.Count(self: Grid): number
	return self._count
end

-- Fills `out` (caller-owned, reused) with ids within radius (XZ),
-- returns how many were written. Stops at maxResults (default 128).
function SpatialGrid.QueryRadius(
	self: Grid, x: number, z: number, radius: number,
	out: { string }, maxResults: number?
): number
	assert(isFinite(x) and isFinite(z) and isFinite(radius) and radius >= 0, "query must be finite")
	local cap = maxResults or 128
	local radiusSq = radius * radius
	local minCx = math.floor((x - radius) / self._cellSize)
	local maxCx = math.floor((x + radius) / self._cellSize)
	local minCz = math.floor((z - radius) / self._cellSize)
	local maxCz = math.floor((z + radius) / self._cellSize)
	local written = 0
	for cx = minCx, maxCx do
		for cz = minCz, maxCz do
			local cell = self._cells[cx .. "," .. cz]
			if cell then
				for id in cell do
					local entry = self._pos[id]
					if entry then
						local dx = entry.X - x
						local dz = entry.Z - z
						if dx * dx + dz * dz <= radiusSq then
							written += 1
							out[written] = id
							if written >= cap then
								return written
							end
						end
					end
				end
			end
		end
	end
	return written
end

-- Single nearest id within maxRadius, or nil. For target acquisition
-- this avoids collecting + sorting a whole neighbourhood per think.
function SpatialGrid.Nearest(self: Grid, x: number, z: number, maxRadius: number): (string?, number)
	assert(isFinite(x) and isFinite(z) and isFinite(maxRadius) and maxRadius >= 0, "query must be finite")
	local bestId: string? = nil
	local bestSq = maxRadius * maxRadius
	local minCx = math.floor((x - maxRadius) / self._cellSize)
	local maxCx = math.floor((x + maxRadius) / self._cellSize)
	local minCz = math.floor((z - maxRadius) / self._cellSize)
	local maxCz = math.floor((z + maxRadius) / self._cellSize)
	for cx = minCx, maxCx do
		for cz = minCz, maxCz do
			local cell = self._cells[cx .. "," .. cz]
			if cell then
				for id in cell do
					local entry = self._pos[id]
					if entry then
						local dx = entry.X - x
						local dz = entry.Z - z
						local distSq = dx * dx + dz * dz
						if distSq <= bestSq then
							bestSq = distSq
							bestId = id
						end
					end
				end
			end
		end
	end
	if bestId then
		return bestId, math.sqrt(bestSq)
	end
	return nil, maxRadius
end

function SpatialGrid.Clear(self: Grid)
	self._cells = {}
	self._pos = {}
	self._count = 0
end

return SpatialGrid
