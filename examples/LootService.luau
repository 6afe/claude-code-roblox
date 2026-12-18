--!strict
--[[
	LootService.luau — server-authoritative loot rolls, pity, ground drops.

	Server-only ModuleScript. Place in ServerScriptService/Services/.

	Setup:
		LootService.Init({
			Grant = function(player, itemId, count, grantId)
				-- MUST be idempotent by grantId (InventoryService add
				-- recorded in the profile's processed-grants ledger).
				return GameService.GrantItem(player, itemId, count, grantId)
			end,
		})
		LootService.RegisterTable("BossChest", {
			Entries = {
				{ ItemId = "Coins", Weight = 60, Rarity = "Common", MinCount = 50, MaxCount = 150 },
				{ ItemId = "EmberBlade", Weight = 5, Rarity = "Epic" },
			},
			PityRarity = "Epic", PityThreshold = 40,
		})
		-- from server gameplay only (boss death, chest open validated
		-- by distance/cooldown in the caller):
		local result = LootService.Roll(player, "BossChest", chestId)

	Trust model:
	- The client never rolls. It sends an intent ("open chest X");
	  the caller validates distance/cooldown/ownership, then Roll()
	  runs here with an injected server RNG. There is no client seed,
	  no client-reported result, and no re-roll verb.
	- rollId is the idempotency key: the result is recorded BEFORE
	  Grant runs, so a retry/rejoin with the same rollId replays the
	  same item (Grant dedupes by grantId) instead of rolling again.
	  The per-player replay cache is bounded (64) and rollIds must be
	  server-minted (chest instance id + open count), never client
	  strings — a client-chosen rollId is a re-roll oracle.
	- Pity is disclosed, not hidden: GetOdds() returns exact
	  probabilities + pity state for the UI, and pity counters
	  Serialize()/Load() with validation so they persist in the
	  profile. Hidden pity on paid randomness is a dark pattern;
	  disclosed pity is a feature. If rolls are ever sold for Robux,
	  odds disclosure is mandatory (see roblox-monetization).
	- Ground drops are server records, not client-trusted parts:
	  TryPickup re-checks distance from the server-known character
	  position, owner-only window, and expiry, and grants
	  idempotently by dropId. The visual part is decoration; deleting
	  or teleporting it client-side changes nothing.
	- Pickup attempts are rate-limited per player; a failed grant
	  (full inventory) leaves the drop in the world, unclaimed.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

export type Entry = {
	ItemId: string,
	Weight: number, -- > 0; probability = Weight / total
	Rarity: string, -- "Common" | "Rare" | "Epic" | "Legendary" | "Mythic"
	MinCount: number?,
	MaxCount: number?,
}

export type LootTable = {
	Entries: { Entry },
	PityRarity: string?, -- rarity floor guaranteed at threshold
	PityThreshold: number?, -- rolls without PityRarity+ before guarantee
}

export type Config = {
	Grant: (player: Player, itemId: string, count: number, grantId: string) -> (boolean, string),
	NextRandom: (() -> number)?, -- [0,1); default Random.new():NextNumber
	Now: (() -> number)?, -- default os.clock
	OwnerWindowSeconds: number?, -- default 10, then free-for-all
	DropTtlSeconds: number?, -- default 120
	CreateRemotes: boolean?,
}

export type RollResult = {
	ItemId: string,
	Count: number,
	Rarity: string,
	PityTriggered: boolean,
	Replayed: boolean,
}

type Drop = {
	DropId: string,
	ItemId: string,
	Count: number,
	Position: Vector3,
	OwnerUserId: number?,
	ExpiresAt: number,
	OwnerUntil: number,
	Claimed: boolean,
}

local RARITY_RANK: { [string]: number } = {
	Common = 1,
	Rare = 2,
	Epic = 3,
	Legendary = 4,
	Mythic = 5,
}
local MAX_REPLAY_CACHE = 64
local PICKUP_RANGE = 12 -- studs, server position vs drop position
local PICKUP_MIN_INTERVAL = 0.25

local LootService = {}
local config: Config? = nil
local tables: { [string]: LootTable } = {}
local pity: { [Player]: { [string]: number } } = {}
local replay: { [Player]: { [string]: RollResult } } = {}
local replayOrder: { [Player]: { string } } = {}
local drops: { [string]: Drop } = {}
local lastPickupAt: { [Player]: number } = {}
local dropCounter = 0
local syncRemote: RemoteEvent? = nil

local function cfg(): Config
	assert(config, "LootService.Init() must be called first")
	return config
end

local function now(): number
	local nowFn = cfg().Now
	return if nowFn then nowFn() else os.clock()
end

local function nextRandom(): number
	local fn = cfg().NextRandom
	if fn then
		return math.clamp(fn(), 0, 0.999999)
	end
	return Random.new():NextNumber()
end

function LootService.RegisterTable(tableId: string, lootTable: LootTable)
	assert(#lootTable.Entries > 0, "loot table needs entries")
	for _, entry in lootTable.Entries do
		assert(entry.Weight > 0, "entry Weight must be > 0")
		assert(RARITY_RANK[entry.Rarity] ~= nil, "unknown Rarity " .. entry.Rarity)
	end
	if lootTable.PityThreshold then
		assert(lootTable.PityRarity ~= nil, "PityThreshold needs PityRarity")
		assert(lootTable.PityThreshold >= 1, "PityThreshold must be >= 1")
	end
	tables[tableId] = lootTable
end

-- Exact odds for UI disclosure. Never round a 0.4% up to "1%" in UI;
-- render what this returns.
function LootService.GetOdds(tableId: string): { { [string]: any } }
	local lootTable = tables[tableId]
	if not lootTable then
		return {}
	end
	local total = 0
	for _, entry in lootTable.Entries do
		total += entry.Weight
	end
	local out: { { [string]: any } } = {}
	for _, entry in lootTable.Entries do
		table.insert(out, {
			ItemId = entry.ItemId,
			Rarity = entry.Rarity,
			Probability = entry.Weight / total,
		})
	end
	return out
end

function LootService.PityProgress(player: Player, tableId: string): (number, number?)
	local lootTable = tables[tableId]
	local count = (pity[player] or {})[tableId] or 0
	return count, if lootTable then lootTable.PityThreshold else nil
end

local function pickEntry(lootTable: LootTable, rarityFloor: string?): Entry
	local pool: { Entry } = {}
	local total = 0
	for _, entry in lootTable.Entries do
		if not rarityFloor or RARITY_RANK[entry.Rarity] >= RARITY_RANK[rarityFloor] then
			table.insert(pool, entry)
			total += entry.Weight
		end
	end
	if #pool == 0 then -- floor above every entry: fall back to full table
		pool = lootTable.Entries
		total = 0
		for _, entry in pool do
			total += entry.Weight
		end
	end
	local roll = nextRandom() * total
	for _, entry in pool do
		roll -= entry.Weight
		if roll < 0 then
			return entry
		end
	end
	return pool[#pool]
end

-- Server gameplay only. rollId must be server-minted and unique per
-- intended roll (e.g. chestId .. ":" .. openCount).
-- Paid random items (eggs/crates/spins bought with Robux, or currency bought
-- with Robux) are regulated: before offering or selling a PAID roll, call this
-- on the server. Fail-closed: a PolicyService error means "restricted".
-- Restricted players get a direct-purchase or free path instead; also show
-- numeric odds (GetOdds) before the purchase prompt.
function LootService.PaidRollsAllowed(player: Player): boolean
	local ok, info = pcall(function()
		return game:GetService("PolicyService"):GetPolicyInfoForPlayerAsync(player)
	end)
	if not ok or type(info) ~= "table" then
		return false
	end
	return info.ArePaidRandomItemsRestricted == false
end

function LootService.Roll(player: Player, tableId: string, rollId: string): (RollResult?, string)
	local lootTable = tables[tableId]
	if not lootTable then
		return nil, "unknown_table"
	end
	local mine = replay[player]
	if mine and mine[rollId] then
		local cached = mine[rollId]
		-- Replay the recorded result; Grant dedupes by grantId, so a
		-- grant that failed last time can still land exactly once.
		local granted, reason = cfg().Grant(player, cached.ItemId, cached.Count, "loot:" .. rollId)
		if not granted then
			return nil, reason
		end
		return {
			ItemId = cached.ItemId,
			Count = cached.Count,
			Rarity = cached.Rarity,
			PityTriggered = cached.PityTriggered,
			Replayed = true,
		}, "ok"
	end

	local pityCount = (pity[player] or {})[tableId] or 0
	local pityTriggered = lootTable.PityThreshold ~= nil
		and pityCount + 1 >= (lootTable.PityThreshold :: number)
	local entry = pickEntry(lootTable, if pityTriggered then lootTable.PityRarity else nil)
	local minCount = entry.MinCount or 1
	local maxCount = math.max(minCount, entry.MaxCount or minCount)
	local count = minCount + math.floor(nextRandom() * (maxCount - minCount + 1))
	local result: RollResult = {
		ItemId = entry.ItemId,
		Count = count,
		Rarity = entry.Rarity,
		PityTriggered = pityTriggered,
		Replayed = false,
	}

	-- Record BEFORE granting: a crash/retry between roll and grant
	-- replays this result instead of minting a second roll.
	if not mine then
		mine = {}
		replay[player] = mine
		replayOrder[player] = {}
	end
	mine[rollId] = result
	local order = replayOrder[player]
	table.insert(order, rollId)
	if #order > MAX_REPLAY_CACHE then
		mine[table.remove(order, 1) :: string] = nil
	end

	-- Pity updates on the roll, not on grant success: the player
	-- spent the attempt either way, and Grant retries via replay.
	local myPity = pity[player]
	if not myPity then
		myPity = {}
		pity[player] = myPity
	end
	local gotPityRarity = lootTable.PityRarity ~= nil
		and RARITY_RANK[entry.Rarity] >= RARITY_RANK[lootTable.PityRarity :: string]
	myPity[tableId] = if gotPityRarity then 0 else pityCount + 1

	local granted, reason = cfg().Grant(player, result.ItemId, result.Count, "loot:" .. rollId)
	if not granted then
		return nil, reason
	end
	return result, "ok"
end

-- Ground drops ---------------------------------------------------------------

function LootService.CreateDrop(
	owner: Player?,
	itemId: string,
	count: number,
	position: Vector3
): string
	dropCounter += 1
	local dropId = "drop:" .. tostring(dropCounter)
	local t = now()
	drops[dropId] = {
		DropId = dropId,
		ItemId = itemId,
		Count = math.max(1, math.floor(count)),
		Position = position,
		OwnerUserId = if owner then owner.UserId else nil,
		ExpiresAt = t + (cfg().DropTtlSeconds or 120),
		OwnerUntil = t + (cfg().OwnerWindowSeconds or 10),
		Claimed = false,
	}
	if syncRemote and owner then
		syncRemote:FireClient(owner, "Drop", dropId, itemId, count, position)
	end
	return dropId
end

-- Client intent ("pick up dropId") lands here after the caller's
-- remote validation; every fact is re-checked against server state.
function LootService.TryPickup(player: Player, dropId: string): (boolean, string)
	local t = now()
	if t - (lastPickupAt[player] or 0) < PICKUP_MIN_INTERVAL then
		return false, "rate_limited"
	end
	lastPickupAt[player] = t
	local drop = drops[dropId]
	if not drop or drop.Claimed then
		return false, "gone"
	end
	if t > drop.ExpiresAt then
		drops[dropId] = nil
		return false, "expired"
	end
	if drop.OwnerUserId and drop.OwnerUserId ~= player.UserId and t < drop.OwnerUntil then
		return false, "not_yours_yet"
	end
	local character = player.Character
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	if not root or not root:IsA("BasePart") then
		return false, "no_character"
	end
	if (root.Position - drop.Position).Magnitude > PICKUP_RANGE then
		return false, "too_far"
	end
	drop.Claimed = true -- claim before grant: two pickups cannot both grant
	local granted, reason = cfg().Grant(player, drop.ItemId, drop.Count, "loot:" .. dropId)
	if not granted then
		drop.Claimed = false -- full inventory: drop stays for a retry
		return false, reason
	end
	drops[dropId] = nil
	return true, "ok"
end

function LootService.SweepExpired(): number
	local t = now()
	local removed = 0
	for dropId, drop in drops do
		if t > drop.ExpiresAt then
			drops[dropId] = nil
			removed += 1
		end
	end
	return removed
end

-- Persistence: pity counters only (replay cache is session state;
-- cross-session grant dedupe lives in the profile ledger).
function LootService.Serialize(player: Player): { [string]: number }
	local out: { [string]: number } = {}
	for tableId, count in pity[player] or {} do
		out[tableId] = count
	end
	return out
end

function LootService.Load(player: Player, data: any)
	local loaded: { [string]: number } = {}
	if type(data) == "table" then
		for tableId, count in data do
			-- Unknown tables dropped, counts clamped below threshold:
			-- a hand-edited save cannot pre-arm infinite pity.
			local lootTable = tables[tableId]
			if lootTable and type(count) == "number" and count == count then
				local cap = (lootTable.PityThreshold or 1000) - 1
				loaded[tableId] = math.clamp(math.floor(count), 0, math.max(0, cap))
			end
		end
	end
	pity[player] = loaded
end

function LootService.Init(newConfig: Config)
	assert(not config, "LootService.Init() called twice")
	config = newConfig
	if newConfig.CreateRemotes ~= false then
		local folder = ReplicatedStorage:FindFirstChild("Remotes")
		if not folder then
			folder = Instance.new("Folder")
			folder.Name = "Remotes"
			folder.Parent = ReplicatedStorage
		end
		local remote = Instance.new("RemoteEvent")
		remote.Name = "LootSync"
		remote.Parent = folder
		syncRemote = remote
	end
	Players.PlayerRemoving:Connect(function(player)
		pity[player] = nil
		replay[player] = nil
		replayOrder[player] = nil
		lastPickupAt[player] = nil
		-- Owned drops become free-for-all immediately on leave.
		for _, drop in drops do
			if drop.OwnerUserId == player.UserId then
				drop.OwnerUntil = 0
			end
		end
	end)
end

return LootService
