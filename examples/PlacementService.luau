--!strict
--[[
	PlacementService.luau — server-authoritative building / tower placement.

	Server-only ModuleScript. Place in ServerScriptService/Services/.

	Setup:
		PlacementService.Init({
			GridWidth = 24, GridDepth = 24, CellSize = 4,
			Origin = Vector3.new(-48, 0, -48), -- world pos of cell (0,0) corner
			MaxPerPlayer = 12, MaxBuildRange = 40, SellRefundFraction = 0.7,
			Charge = function(player, amount) return Economy.TrySpend(player, amount) end,
			Refund = function(player, amount) Economy.Grant(player, amount) end,
			OnPlaced = function(player, record) spawnTowerModel(record) end,
			OnRemoved = function(player, record) destroyTowerModel(record) end,
		})
		PlacementService.RegisterBuildable("ArrowTower", {
			Title = "Arrow Tower", FootprintW = 2, FootprintD = 2,
			Levels = { { Cost = 100 }, { Cost = 150 }, { Cost = 250 } },
		})
		PlacementService.BlockCells({ { X = 11, Z = 0 }, { X = 12, Z = 0 } }) -- path

	Trust model:
	- The client sends ONLY intent: ("Place", buildableId, cellX, cellZ,
	  rotation, requestId), ("Upgrade", placementId, requestId) or
	  ("Sell", placementId, requestId). It never sends a world position,
	  a cost, a level, or an owner — those are server registry truth.
	  A client that names its own price is asking for a free tower.
	- The server snaps nothing: cell coordinates must already be
	  integers inside the grid, the rotated footprint must fit, every
	  footprint cell must be free and unblocked, the player must be
	  under MaxPerPlayer, and the player's SERVER character position
	  must be within MaxBuildRange of the footprint centre. Ghost
	  preview on the client is cosmetics; this check is the game.
	- Money order: validate everything, then Charge, then record.
	  If Charge fails nothing is recorded; recording cannot fail
	  after Charge because occupancy was already proven. Sell pays
	  floor(totalInvested * SellRefundFraction) — invested is summed
	  server-side from the level table, never client-reported.
	- Ownership: upgrade/sell re-check record.OwnerUserId against the
	  caller. Placement ids are server-minted ("pl-<n>"); guessing a
	  neighbour's id buys you an "not-owner" and a violation tick in
	  your anti-exploit scoring if you wire OnRejected to it.
	- Idempotency: requestId is a per-player dedupe key (bounded
	  FIFO, same pattern as CraftingService). A retried Place replays
	  the recorded outcome instead of double-charging.
	- PlayerRemoving frees the player's cells (RemoveOnLeave, default
	  true) with NO refund — leaving is not a sell. Set it false for
	  persistent bases and persist via Serialize/Load instead; Load
	  re-validates every record against the CURRENT registry/grid and
	  drops (never trusts) records that no longer fit.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

export type LevelDef = { Cost: number }
export type Buildable = {
	Title: string,
	FootprintW: number, -- cells, >= 1
	FootprintD: number, -- cells, >= 1
	Levels: { LevelDef }, -- Levels[1] is the build cost
}
export type Record = {
	PlacementId: string,
	BuildableId: string,
	OwnerUserId: number,
	CellX: number,
	CellZ: number,
	Rotation: number, -- 0 | 90 | 180 | 270
	Level: number,
	Invested: number,
}
export type Config = {
	GridWidth: number,
	GridDepth: number,
	CellSize: number,
	Origin: Vector3,
	MaxPerPlayer: number?,
	MaxBuildRange: number?, -- studs from character to footprint centre; nil = no range check (lobby builders)
	SellRefundFraction: number?, -- default 0.7, clamped [0, 1]
	RemoveOnLeave: boolean?, -- default true
	Charge: (player: Player, amount: number) -> boolean,
	Refund: (player: Player, amount: number) -> (),
	OnPlaced: ((player: Player, record: Record) -> ())?,
	OnUpgraded: ((player: Player, record: Record) -> ())?,
	OnRemoved: ((player: Player, record: Record, reason: string) -> ())?,
	OnRejected: ((player: Player, action: string, reason: string) -> ())?,
	CreateRemotes: boolean?,
}

local PlacementService = {}
local config: Config? = nil
local buildables: { [string]: Buildable } = {}
local records: { [string]: Record } = {}
local occupancy: { [string]: string } = {} -- "x,z" -> placementId
local blocked: { [string]: boolean } = {}
local countByOwner: { [number]: number } = {}
local processed: { [Player]: { [string]: string } } = {}
local processedOrder: { [Player]: { string } } = {}
local lastActionAt: { [Player]: number } = {}
local nextId = 0
local syncRemote: RemoteEvent? = nil

local MAX_PROCESSED = 64
local ACTION_COOLDOWN = 0.25
local MAX_FOOTPRINT = 8

local function cfg(): Config
	assert(config, "PlacementService.Init() must be called first")
	return config
end

local function cellKey(x: number, z: number): string
	return x .. "," .. z
end

local function validRequestId(requestId: any): boolean
	return typeof(requestId) == "string"
		and #requestId >= 8 and #requestId <= 64
		and string.match(requestId, "^[%w%-_]+$") ~= nil
end

local function remember(player: Player, requestId: string, outcome: string)
	local seen = processed[player]
	local order = processedOrder[player]
	if not seen then
		seen = {}
		order = {}
		processed[player] = seen
		processedOrder[player] = order
	end
	seen[requestId] = outcome
	table.insert(order, requestId)
	while #order > MAX_PROCESSED do
		local oldest = table.remove(order, 1)
		if oldest then
			seen[oldest] = nil
		end
	end
end

local function replay(player: Player, requestId: string): string?
	local seen = processed[player]
	if seen then
		return seen[requestId]
	end
	return nil
end

-- Rotated footprint: 90/270 swap width and depth. Anything else is
-- rejected by the caller before this runs.
local function footprint(buildable: Buildable, rotation: number): (number, number)
	if rotation == 90 or rotation == 270 then
		return buildable.FootprintD, buildable.FootprintW
	end
	return buildable.FootprintW, buildable.FootprintD
end

local function cellsFit(cellX: number, cellZ: number, w: number, d: number): (boolean, string)
	local c = cfg()
	if cellX < 0 or cellZ < 0 or cellX + w > c.GridWidth or cellZ + d > c.GridDepth then
		return false, "out-of-bounds"
	end
	for x = cellX, cellX + w - 1 do
		for z = cellZ, cellZ + d - 1 do
			local key = cellKey(x, z)
			if blocked[key] then
				return false, "blocked-cell"
			end
			if occupancy[key] then
				return false, "occupied"
			end
		end
	end
	return true, "ok"
end

local function stamp(record: Record, buildable: Buildable, value: string?)
	local w, d = footprint(buildable, record.Rotation)
	for x = record.CellX, record.CellX + w - 1 do
		for z = record.CellZ, record.CellZ + d - 1 do
			occupancy[cellKey(x, z)] = value
		end
	end
end

-- World centre of a footprint, derived server-side from cells only.
function PlacementService.CellCentre(cellX: number, cellZ: number, w: number, d: number): Vector3
	local c = cfg()
	return c.Origin + Vector3.new((cellX + w / 2) * c.CellSize, 0, (cellZ + d / 2) * c.CellSize)
end

local function inRange(player: Player, centre: Vector3): boolean
	local maxRange = cfg().MaxBuildRange
	if not maxRange then
		return true
	end
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return false
	end
	local delta = root.Position - centre
	-- Horizontal range only: jumping must not extend or break reach.
	return math.sqrt(delta.X * delta.X + delta.Z * delta.Z) <= maxRange
end

local function snapshotFor(player: Player): { { [string]: any } }
	local out: { { [string]: any } } = {}
	for _, record in records do
		if record.OwnerUserId == player.UserId then
			table.insert(out, {
				PlacementId = record.PlacementId,
				BuildableId = record.BuildableId,
				CellX = record.CellX, CellZ = record.CellZ,
				Rotation = record.Rotation, Level = record.Level,
				Invested = record.Invested,
			})
		end
	end
	table.sort(out, function(a, b) return a.PlacementId < b.PlacementId end)
	return out
end

local function sync(player: Player)
	if syncRemote then
		syncRemote:FireClient(player, snapshotFor(player))
	end
end

local function reject(player: Player, action: string, reason: string): (boolean, string)
	local onRejected = cfg().OnRejected
	if onRejected then
		onRejected(player, action, reason)
	end
	return false, reason
end

function PlacementService.RegisterBuildable(buildableId: string, buildable: Buildable)
	assert(typeof(buildableId) == "string" and #buildableId > 0, "buildableId required")
	assert(buildable.FootprintW >= 1 and buildable.FootprintW <= MAX_FOOTPRINT, "FootprintW 1..8")
	assert(buildable.FootprintD >= 1 and buildable.FootprintD <= MAX_FOOTPRINT, "FootprintD 1..8")
	assert(#buildable.Levels >= 1 and #buildable.Levels <= 10, "Levels 1..10")
	for _, level in buildable.Levels do
		assert(level.Cost >= 0 and level.Cost == math.floor(level.Cost), "level Cost must be a non-negative integer")
	end
	buildables[buildableId] = buildable
end

function PlacementService.BlockCells(cells: { { X: number, Z: number } })
	for _, cell in cells do
		blocked[cellKey(cell.X, cell.Z)] = true
	end
end

function PlacementService.Place(
	player: Player, buildableId: any, cellX: any, cellZ: any,
	rotation: any, requestId: any
): (boolean, string)
	local c = cfg()
	if typeof(buildableId) ~= "string" or not validRequestId(requestId) then
		return reject(player, "Place", "bad-request")
	end
	local seen = replay(player, requestId)
	if seen then
		return seen == "ok", "replay:" .. seen
	end
	local buildable = buildables[buildableId]
	if not buildable then
		return reject(player, "Place", "unknown-buildable")
	end
	if typeof(cellX) ~= "number" or typeof(cellZ) ~= "number"
		or cellX ~= math.floor(cellX) or cellZ ~= math.floor(cellZ)
		or cellX ~= cellX or cellZ ~= cellZ then -- NaN guard
		return reject(player, "Place", "bad-cell")
	end
	if rotation ~= 0 and rotation ~= 90 and rotation ~= 180 and rotation ~= 270 then
		return reject(player, "Place", "bad-rotation")
	end
	local maxPerPlayer = c.MaxPerPlayer or 20
	if (countByOwner[player.UserId] or 0) >= maxPerPlayer then
		return reject(player, "Place", "placement-cap")
	end
	local w, d = footprint(buildable, rotation)
	local fits, why = cellsFit(cellX, cellZ, w, d)
	if not fits then
		return reject(player, "Place", why)
	end
	if not inRange(player, PlacementService.CellCentre(cellX, cellZ, w, d)) then
		return reject(player, "Place", "too-far")
	end
	local cost = buildable.Levels[1].Cost
	if cost > 0 and not c.Charge(player, cost) then
		return reject(player, "Place", "cannot-afford")
	end
	nextId += 1
	local record: Record = {
		PlacementId = "pl-" .. nextId,
		BuildableId = buildableId,
		OwnerUserId = player.UserId,
		CellX = cellX, CellZ = cellZ,
		Rotation = rotation, Level = 1, Invested = cost,
	}
	records[record.PlacementId] = record
	stamp(record, buildable, record.PlacementId)
	countByOwner[player.UserId] = (countByOwner[player.UserId] or 0) + 1
	remember(player, requestId, "ok")
	if c.OnPlaced then
		c.OnPlaced(player, record)
	end
	sync(player)
	return true, record.PlacementId
end

local function ownedRecord(player: Player, placementId: any): (Record?, string)
	if typeof(placementId) ~= "string" or #placementId > 32 then
		return nil, "bad-request"
	end
	local record = records[placementId]
	if not record then
		return nil, "unknown-placement"
	end
	if record.OwnerUserId ~= player.UserId then
		return nil, "not-owner"
	end
	return record, "ok"
end

function PlacementService.Upgrade(player: Player, placementId: any, requestId: any): (boolean, string)
	local c = cfg()
	if not validRequestId(requestId) then
		return reject(player, "Upgrade", "bad-request")
	end
	local seen = replay(player, requestId)
	if seen then
		return seen == "ok", "replay:" .. seen
	end
	local record, why = ownedRecord(player, placementId)
	if not record then
		return reject(player, "Upgrade", why)
	end
	local buildable = buildables[record.BuildableId]
	if not buildable or record.Level >= #buildable.Levels then
		return reject(player, "Upgrade", "max-level")
	end
	local cost = buildable.Levels[record.Level + 1].Cost
	if cost > 0 and not c.Charge(player, cost) then
		return reject(player, "Upgrade", "cannot-afford")
	end
	record.Level += 1
	record.Invested += cost
	remember(player, requestId, "ok")
	if c.OnUpgraded then
		c.OnUpgraded(player, record)
	end
	sync(player)
	return true, "ok"
end

function PlacementService.Sell(player: Player, placementId: any, requestId: any): (boolean, string)
	local c = cfg()
	if not validRequestId(requestId) then
		return reject(player, "Sell", "bad-request")
	end
	local seen = replay(player, requestId)
	if seen then
		return seen == "ok", "replay:" .. seen
	end
	local record, why = ownedRecord(player, placementId)
	if not record then
		return reject(player, "Sell", why)
	end
	local fraction = math.clamp(c.SellRefundFraction or 0.7, 0, 1)
	local refund = math.floor(record.Invested * fraction)
	-- Free the cells BEFORE paying: a refund callback that re-enters
	-- Place must see the final occupancy, not a half-sold tower.
	local buildable = buildables[record.BuildableId]
	if buildable then
		stamp(record, buildable, nil)
	end
	records[record.PlacementId] = nil
	countByOwner[player.UserId] = math.max(0, (countByOwner[player.UserId] or 1) - 1)
	remember(player, requestId, "ok")
	if refund > 0 then
		c.Refund(player, refund)
	end
	if c.OnRemoved then
		c.OnRemoved(player, record, "Sold")
	end
	sync(player)
	return true, "ok"
end

-- Persistence for persistent bases (RemoveOnLeave = false). Load
-- re-validates against the live registry/grid; forged or stale rows
-- are dropped and counted, never repaired into free placements.
function PlacementService.Serialize(ownerUserId: number): { { [string]: any } }
	local out: { { [string]: any } } = {}
	for _, record in records do
		if record.OwnerUserId == ownerUserId then
			table.insert(out, {
				BuildableId = record.BuildableId, CellX = record.CellX,
				CellZ = record.CellZ, Rotation = record.Rotation,
				Level = record.Level,
			})
		end
	end
	return out
end

function PlacementService.Load(player: Player, rows: any): (number, number)
	local c = cfg()
	if typeof(rows) ~= "table" then
		return 0, 0
	end
	local loaded, dropped = 0, 0
	local maxPerPlayer = c.MaxPerPlayer or 20
	for _, row in rows do
		local buildable = if typeof(row) == "table" then buildables[row.BuildableId] else nil
		local ok = buildable ~= nil
			and typeof(row.CellX) == "number" and row.CellX == math.floor(row.CellX)
			and typeof(row.CellZ) == "number" and row.CellZ == math.floor(row.CellZ)
			and (row.Rotation == 0 or row.Rotation == 90 or row.Rotation == 180 or row.Rotation == 270)
			and typeof(row.Level) == "number" and row.Level >= 1
			and (countByOwner[player.UserId] or 0) < maxPerPlayer
		if ok and buildable then
			local level = math.min(math.floor(row.Level), #buildable.Levels)
			local w, d = footprint(buildable, row.Rotation)
			local fits = cellsFit(row.CellX, row.CellZ, w, d)
			if fits then
				local invested = 0
				for i = 1, level do
					invested += buildable.Levels[i].Cost
				end
				nextId += 1
				local record: Record = {
					PlacementId = "pl-" .. nextId,
					BuildableId = row.BuildableId,
					OwnerUserId = player.UserId,
					CellX = row.CellX, CellZ = row.CellZ,
					Rotation = row.Rotation, Level = level,
					Invested = invested,
				}
				records[record.PlacementId] = record
				stamp(record, buildable, record.PlacementId)
				countByOwner[player.UserId] = (countByOwner[player.UserId] or 0) + 1
				if c.OnPlaced then
					c.OnPlaced(player, record)
				end
				loaded += 1
			else
				dropped += 1
			end
		else
			dropped += 1
		end
	end
	sync(player)
	return loaded, dropped
end

function PlacementService.Sync(player: Player)
	sync(player)
end

function PlacementService.Init(initConfig: Config)
	assert(config == nil, "PlacementService.Init called twice")
	assert(initConfig.GridWidth >= 1 and initConfig.GridDepth >= 1, "grid must be at least 1x1")
	assert(initConfig.CellSize > 0, "CellSize must be positive")
	config = initConfig
	Players.PlayerRemoving:Connect(function(player)
		processed[player] = nil
		processedOrder[player] = nil
		lastActionAt[player] = nil
		if initConfig.RemoveOnLeave ~= false then
			local mine: { Record } = {}
			for _, record in records do
				if record.OwnerUserId == player.UserId then
					table.insert(mine, record)
				end
			end
			for _, record in mine do
				local buildable = buildables[record.BuildableId]
				if buildable then
					stamp(record, buildable, nil)
				end
				records[record.PlacementId] = nil
				if initConfig.OnRemoved then
					initConfig.OnRemoved(player, record, "Left")
				end
			end
			countByOwner[player.UserId] = nil
		end
	end)
	if initConfig.CreateRemotes ~= false then
		local request = Instance.new("RemoteEvent")
		request.Name = "PlacementRequest"
		request.Parent = ReplicatedStorage
		local syncEvent = Instance.new("RemoteEvent")
		syncEvent.Name = "PlacementSync"
		syncEvent.Parent = ReplicatedStorage
		syncRemote = syncEvent
		request.OnServerEvent:Connect(function(player, action, a, b, cArg, dArg, eArg)
			local now = os.clock()
			local rateOk = now - (lastActionAt[player] or 0) >= ACTION_COOLDOWN
			if not rateOk then
				return
			end
			lastActionAt[player] = now
			if action == "Place" then
				PlacementService.Place(player, a, b, cArg, dArg, eArg)
			elseif action == "Upgrade" then
				PlacementService.Upgrade(player, a, b)
			elseif action == "Sell" then
				PlacementService.Sell(player, a, b)
			end
		end)
	end
end

return PlacementService
