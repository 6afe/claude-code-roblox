--!strict
--[[
	LeaderboardService.luau — seasonal leaderboards without the inflation.

	Server-only ModuleScript. Place in ServerScriptService/Services/.

	Setup (OrderedDataStore adapter; the store is injected so tests
	use a fake and Studio never touches live boards):
		local DataStoreService = game:GetService("DataStoreService")
		LeaderboardService.Init({
			StoreFor = function(boardKey)
				local store = DataStoreService:GetOrderedDataStore(boardKey)
				return {
					Set = function(userId, score)
						-- UpdateAsync (not SetAsync): atomic, and keeps the higher score
						-- if two servers race. Key is tostring(UserId) so the board also
						-- works with Roblox's Friends/Global leaderboard tabs.
						store:UpdateAsync(tostring(userId), function(old: any)
							if type(old) == "number" and old >= score then
								return nil -- keep the existing, higher/equal score
							end
							return score
						end)
					end,
					GetTop = function(limit)
						local pages = store:GetSortedAsync(false, limit)
						local out = {}
						for _, entry in pages:GetCurrentPage() do
							table.insert(out, {
								UserId = tonumber(entry.key) or 0,
								Score = entry.value,
							})
						end
						return out
					end,
				}
			end,
		})
		LeaderboardService.RegisterBoard("Wins", {
			Season = "Weekly", MaxScore = 100000, MaxDelta = 50,
			Monotonic = true,
		})
		-- from server gameplay only (round end, quest claim):
		LeaderboardService.Submit(player, "Wins", profile.Data.Wins)

	Trust model:
	- The client NEVER submits a score. Its only verb is
	  "show board X" (rate-limited, boardId checked against the
	  registry); scores arrive from server gameplay state. A
	  client-submitted score remote is a leaderboard-shaped exploit.
	- Every submit is sanity-checked even from server code: finite
	  integer, within [0, MaxScore], and (when MaxDelta is set) no
	  jump larger than MaxDelta from the last accepted score — a bug
	  or exploit upstream then inflates slowly and visibly, not to
	  2^31 in one frame. Monotonic boards never decrease.
	- Seasons are separate board keys (Wins:2026-W51), so a reset is
	  a new key, never a destructive wipe. Old seasons stay readable
	  for reward payout; disclose the reset cadence in UI.
	- Submits are throttled/coalesced per player+board (OrderedData-
	  Store budgets are real); the pending best flushes on leave.
	  Top lists are cached (default 60s) — a board that re-reads
	  DataStore per viewer per open is a budget fire.
	- Display names resolve server-side (GetNameFromUserIdAsync,
	  cached, pcall'd). Client-supplied names are impersonation.
	- Store calls are pcall'd: a DataStore outage degrades to a stale
	  cache / "unavailable" state, never a crashed round end.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

export type StoreEntry = { UserId: number, Score: number }
export type Store = {
	Set: (userId: number, score: number) -> (),
	GetTop: (limit: number) -> { StoreEntry },
}

export type BoardDef = {
	Season: string?, -- "None" (default) | "Weekly" | "Monthly"
	MaxScore: number, -- hard cap; submits above are rejected, not clamped
	MaxDelta: number?, -- max increase per accepted submit
	Monotonic: boolean?, -- score may only rise (wins, XP); false for ratings
}

export type Config = {
	StoreFor: (boardKey: string) -> Store,
	NowUnix: (() -> number)?, -- default os.time; inject for season tests
	CacheTtlSeconds: number?, -- default 60
	SubmitMinInterval: number?, -- default 10s coalescing window
	CreateRemotes: boolean?,
}

local MAX_TOP = 100
local REQUEST_MIN_INTERVAL = 2 -- client "show board" rate limit

local LeaderboardService = {}
local config: Config? = nil
local boards: { [string]: BoardDef } = {}
local lastAccepted: { [Player]: { [string]: number } } = {}
local pending: { [Player]: { [string]: number } } = {}
local lastSubmitAt: { [Player]: { [string]: number } } = {}
local lastRequestAt: { [Player]: number } = {}
local topCache: { [string]: { At: number, Entries: { { [string]: any } } } } = {}
local nameCache: { [number]: string } = {}
local syncRemote: RemoteEvent? = nil

local function cfg(): Config
	assert(config, "LeaderboardService.Init() must be called first")
	return config
end

local function nowUnix(): number
	local fn = cfg().NowUnix
	return if fn then fn() else os.time()
end

-- Season key from UTC so every server agrees on rollover instant.
function LeaderboardService.SeasonKey(boardId: string): string
	local def = boards[boardId]
	local season = if def then def.Season or "None" else "None"
	if season == "Weekly" then
		return boardId .. ":w" .. tostring(math.floor(nowUnix() / 604800))
	elseif season == "Monthly" then
		local date = os.date("!*t", nowUnix())
		return string.format("%s:%04d-%02d", boardId, date.year, date.month)
	end
	return boardId
end

function LeaderboardService.RegisterBoard(boardId: string, def: BoardDef)
	assert(def.MaxScore > 0, "MaxScore must be > 0")
	local season = def.Season or "None"
	assert(
		season == "None" or season == "Weekly" or season == "Monthly",
		"Season must be None, Weekly or Monthly"
	)
	boards[boardId] = def
end

local function flush(player: Player, boardId: string)
	local score = (pending[player] or {})[boardId]
	if score == nil then
		return
	end
	pending[player][boardId] = nil
	local store = cfg().StoreFor(LeaderboardService.SeasonKey(boardId))
	local ok = pcall(store.Set, player.UserId, score)
	if ok then
		local mine = lastAccepted[player]
		if not mine then
			mine = {}
			lastAccepted[player] = mine
		end
		mine[boardId] = score
		topCache[LeaderboardService.SeasonKey(boardId)] = nil
	else
		-- Keep it pending for the next flush/leave; losing a legit
		-- score to a transient outage is worse than a stale board.
		local mine = pending[player]
		if not mine then
			mine = {}
			pending[player] = mine
		end
		mine[boardId] = score
	end
end

-- Server gameplay only. Returns (accepted, reason); rejections are
-- logged by the caller, never silently clamped into legitimacy.
function LeaderboardService.Submit(player: Player, boardId: string, score: number): (boolean, string)
	local def = boards[boardId]
	if not def then
		return false, "unknown_board"
	end
	if type(score) ~= "number" or score ~= score or score == math.huge or score == -math.huge then
		return false, "not_finite"
	end
	score = math.floor(score)
	if score < 0 or score > def.MaxScore then
		return false, "out_of_range"
	end
	local previous = (lastAccepted[player] or {})[boardId]
	if previous ~= nil then
		if def.Monotonic and score < previous then
			return false, "monotonic_decrease"
		end
		if def.MaxDelta and score - previous > def.MaxDelta then
			return false, "delta_too_large"
		end
	end
	local mine = pending[player]
	if not mine then
		mine = {}
		pending[player] = mine
	end
	local queued = mine[boardId]
	mine[boardId] = if queued then math.max(queued, score) else score
	local t = os.clock()
	local stamps = lastSubmitAt[player]
	if not stamps then
		stamps = {}
		lastSubmitAt[player] = stamps
	end
	if t - (stamps[boardId] or 0) >= (cfg().SubmitMinInterval or 10) then
		stamps[boardId] = t
		flush(player, boardId)
	end
	return true, "ok"
end

local function displayName(userId: number): string
	local cached = nameCache[userId]
	if cached then
		return cached
	end
	local ok, name = pcall(function()
		return Players:GetNameFromUserIdAsync(userId)
	end)
	local resolved = if ok and type(name) == "string" then name else "Player" .. tostring(userId)
	nameCache[userId] = resolved
	return resolved
end

-- Top entries with server-resolved names. Cached per board key;
-- on store failure returns the stale cache (or empty + unavailable).
function LeaderboardService.GetTop(boardId: string, limit: number): ({ { [string]: any } }, boolean)
	if not boards[boardId] then
		return {}, false
	end
	local key = LeaderboardService.SeasonKey(boardId)
	local capped = math.clamp(math.floor(limit), 1, MAX_TOP)
	local cached = topCache[key]
	if cached and os.clock() - cached.At < (cfg().CacheTtlSeconds or 60) then
		return cached.Entries, true
	end
	local store = cfg().StoreFor(key)
	local ok, entries = pcall(store.GetTop, capped)
	if not ok or type(entries) ~= "table" then
		if cached then
			return cached.Entries, true
		end
		return {}, false
	end
	local out: { { [string]: any } } = {}
	for rank, entry in entries do
		if type(entry.UserId) == "number" and type(entry.Score) == "number" then
			table.insert(out, {
				Rank = rank,
				UserId = entry.UserId,
				Name = displayName(entry.UserId),
				Score = entry.Score,
			})
		end
	end
	topCache[key] = { At = os.clock(), Entries = out }
	return out, true
end

function LeaderboardService.Init(newConfig: Config)
	assert(not config, "LeaderboardService.Init() called twice")
	config = newConfig
	if newConfig.CreateRemotes ~= false then
		local folder = ReplicatedStorage:FindFirstChild("Remotes")
		if not folder then
			folder = Instance.new("Folder")
			folder.Name = "Remotes"
			folder.Parent = ReplicatedStorage
		end
		local request = Instance.new("RemoteEvent")
		request.Name = "LeaderboardRequest"
		request.Parent = folder
		local sync = Instance.new("RemoteEvent")
		sync.Name = "LeaderboardSync"
		sync.Parent = folder
		syncRemote = sync
		-- The only client verb is "show board X": no score argument
		-- exists to forge. Rate-limited; boardId registry-checked.
		request.OnServerEvent:Connect(function(player: Player, boardId: any)
			local t = os.clock()
			if t - (lastRequestAt[player] or 0) < REQUEST_MIN_INTERVAL then
				return
			end
			lastRequestAt[player] = t
			if type(boardId) ~= "string" or not boards[boardId] then
				return
			end
			local entries, available = LeaderboardService.GetTop(boardId, 25)
			local own = (lastAccepted[player] or {})[boardId]
				or (pending[player] or {})[boardId]
			sync:FireClient(player, boardId, entries, own, available)
		end)
	end
	Players.PlayerRemoving:Connect(function(player)
		for boardId in pending[player] or {} do
			flush(player, boardId)
		end
		lastAccepted[player] = nil
		pending[player] = nil
		lastSubmitAt[player] = nil
		lastRequestAt[player] = nil
	end)
end

return LeaderboardService
