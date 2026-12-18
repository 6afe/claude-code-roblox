--!strict
--[[
	DataService.luau — production player-data persistence.

	Server-only ModuleScript. Place in ServerScriptService/Services/DataService
	(Rojo: src/server/Services/DataService.luau). Require it from ONE server
	bootstrap script and call Init() once, before players can join gameplay:

		local DataService = require(ServerScriptService.Services.DataService)
		DataService.Init({
			StoreName = "PlayerData_v1",          -- never rename after launch
			Template = { Coins = 0, Level = 1, Inventory = {}, Settings = {} },
			SchemaVersion = 3,
			Migrations = {
				[2] = function(data) data.Level = data.Level or 1 end, -- v1 -> v2
				[3] = function(data) data.Settings = data.Settings or {} end,
			},
		})
		DataService.OnLoaded(function(player, profile)
			-- profile.Data is now safe to read/write; grant leaderstats etc.
		end)

	What it guarantees (and what it does not):
	Trust model: profile.Data is server-only state; the client never
	sends save data. Anything client-influenced (settings, names) is
	validated/clamped by the host before it enters the profile.
	- Session locking: one server owns a profile at a time. A second server
	  waits, then steals only a lock whose heartbeat is stale. This is what
	  prevents the classic "two servers, last save wins, items duped/lost".
	- Retries with exponential backoff + jitter on every DataStore call.
	- Schema versioning: old saves are migrated step-by-step, then reconciled
	  against Template (missing keys filled, existing values kept).
	- Autosave + save on leave + BindToClose save-all on shutdown.
	- Load failure = kick (configurable). Playing on unsaved data and then
	  overwriting a real save is how accounts get wiped; never allow it.
	- Studio mock: in Studio with MockInStudio = true (default) an in-memory
	  store is used, so you can playtest without API access. NOTHING persists
	  between Studio sessions in mock mode — the warning print says so.
	- It does NOT make DataStores transactional across players (trading needs
	  escrow/idempotency on top — see roblox-security skill), and a hard crash
	  between autosaves can still lose up to AutosaveInterval seconds.

	Rules for callers:
	- Mutate profile.Data directly, then it is saved on autosave/leave.
	  Call DataService.Save(player) after high-value changes (purchases).
	- profile.Data must stay JSON-shaped: string keys, no Instances,
	  no Vector3/CFrame (serialize to tables), no mixed array/dict tables,
	  no NaN/inf. Validate untrusted shapes before putting them in Data.
	- Never yield inside a migration; migrations must be pure and total
	  (they run on every old save, including malformed ones).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local DataStoreService = game:GetService("DataStoreService")

export type Profile = {
	Player: Player,
	Data: { [string]: any },
	Version: number,
	SessionId: string,
	LoadedAt: number,
}

export type Config = {
	StoreName: string,
	KeyPrefix: string?, -- default "User_" (RTBF-friendly: prefix + numeric UserId)
	Template: { [string]: any },
	SchemaVersion: number?,
	Migrations: { [number]: (data: { [string]: any }) -> () }?,
	AutosaveInterval: number?, -- seconds, default 120 (min 30: budget)
	LockStaleSeconds: number?, -- steal lock after this silence, default 300 (>2x autosave)
	LockWaitSeconds: number?, -- how long a join waits for a live lock, default 30
	MockInStudio: boolean?, -- default true
	KickOnLoadFailure: boolean?, -- default true, strongly recommended
	OnLockLost: ((player: Player) -> ())?, -- e.g. kick with explanation
}

type Envelope = {
	v: number,
	data: { [string]: any },
	lock: { jobId: string, sessionId: string, updatedAt: number }?,
}

local DataService = {}

local config: Config? = nil
local store: any = nil -- DataStore or mock with same UpdateAsync surface
local usingMock = false
local profiles: { [Player]: Profile } = {}
local loading: { [Player]: boolean } = {}
local loadedCallbacks: { (player: Player, profile: Profile) -> () } = {}
local started = false

local function cfg(): Config
	assert(config, "DataService.Init() must be called first")
	return config :: Config
end

-- ---------------------------------------------------------------------------
-- Mock store (Studio): same call shape, zero persistence, loud warning.
-- ---------------------------------------------------------------------------
local function makeMockStore(): any
	local data: { [string]: any } = {}
	local mock = {}
	function mock.UpdateAsync(_self: any, key: string, transform: (any) -> any): any
		local newValue = transform(data[key])
		if newValue ~= nil then
			data[key] = newValue
		end
		return data[key]
	end
	function mock.GetAsync(_self: any, key: string): any
		return data[key]
	end
	warn("[DataService] STUDIO MOCK STORE ACTIVE — data will NOT persist between sessions.")
	return mock
end

-- ---------------------------------------------------------------------------
-- Retry with backoff. DataStore errors are usually transient throttling;
-- hammering makes it worse, so back off and jitter.
-- ---------------------------------------------------------------------------
local function withRetry<T>(label: string, fn: () -> T, attempts: number?): (boolean, T?)
	local maxAttempts = attempts or 5
	local delay = 1
	for attempt = 1, maxAttempts do
		local ok, result = pcall(fn)
		if ok then
			return true, result
		end
		warn(string.format("[DataService] %s failed (attempt %d/%d): %s", label, attempt, maxAttempts, tostring(result)))
		if attempt < maxAttempts then
			task.wait(delay + math.random() * 0.5)
			delay = math.min(delay * 2, 16)
		end
	end
	return false, nil
end

local function deepCopy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for k, v in value do
		copy[k] = deepCopy(v)
	end
	return copy
end

-- Fill missing keys from template recursively; never overwrite player values,
-- never delete unknown keys (a rollback to older code must not eat new data).
local function reconcile(data: { [string]: any }, template: { [string]: any })
	for key, templateValue in template do
		if data[key] == nil then
			data[key] = deepCopy(templateValue)
		elseif type(data[key]) == "table" and type(templateValue) == "table" then
			reconcile(data[key], templateValue)
		end
	end
end

local function keyFor(player: Player): string
	-- "User_<UserId>": fixed prefix + numeric id so Roblox's automated
	-- right-to-be-forgotten deletion can match it (register the template
	-- User_{UserId}, scope global, in Creator Hub > Data Stores Manager).
	-- Changing the prefix orphans existing saves: migrate, don't rename.
	return (cfg().KeyPrefix or "User_") .. tostring(player.UserId)
end

local function newSessionId(): string
	return string.format("%s:%d:%d", game.JobId, os.time(), math.random(1, 1e9))
end

-- ---------------------------------------------------------------------------
-- Load: acquire the session lock inside UpdateAsync so check-and-set is
-- atomic. Returning nil from the transform aborts the write (lock held by a
-- live server) — that is a wait condition, not an error.
-- ---------------------------------------------------------------------------
local function tryAcquire(player: Player, sessionId: string): (string, Envelope?)
	local c = cfg()
	local staleAfter = c.LockStaleSeconds or 300
	local outcome = "error"
	local ok, envelope = withRetry("load " .. player.Name, function()
		return store:UpdateAsync(keyFor(player), function(oldAny: any)
			local old = oldAny :: Envelope?
			local now = os.time()
			if old and old.lock and old.lock.sessionId ~= sessionId then
				if now - old.lock.updatedAt < staleAfter then
					outcome = "locked"
					return nil -- abort: another live server owns this profile
				end
				warn(string.format("[DataService] stealing stale lock for %s (silent %ds)", player.Name, now - old.lock.updatedAt))
			end
			outcome = "acquired"
			local env: Envelope = old or { v = c.SchemaVersion or 1, data = deepCopy(c.Template) }
			env.lock = { jobId = game.JobId, sessionId = sessionId, updatedAt = now }
			return env, { player.UserId } -- userIds: omitting them clears RTBF tagging
		end)
	end, 3)
	if not ok then
		return "error", nil
	end
	if outcome == "locked" then
		return "locked", nil
	end
	return "acquired", envelope :: Envelope
end

local function migrateAndReconcile(envelope: Envelope): (boolean, string?)
	local c = cfg()
	local target = c.SchemaVersion or 1
	if type(envelope.data) ~= "table" then
		return false, "stored data is not a table (corrupt save)"
	end
	if envelope.v > target then
		-- Save written by newer code than this server runs. Refuse rather
		-- than silently downgrading and destroying fields we don't know.
		return false, string.format("save version %d is newer than code version %d", envelope.v, target)
	end
	local migrations = c.Migrations or {}
	while envelope.v < target do
		local step = migrations[envelope.v + 1]
		if not step then
			return false, string.format("missing migration to version %d", envelope.v + 1)
		end
		local ok, err = pcall(step, envelope.data)
		if not ok then
			return false, string.format("migration to v%d failed: %s", envelope.v + 1, tostring(err))
		end
		envelope.v += 1
	end
	reconcile(envelope.data, c.Template)
	return true, nil
end

function DataService.LoadPlayer(player: Player): Profile?
	if profiles[player] then
		return profiles[player]
	end
	if loading[player] then
		-- Concurrent load (join + a remote asking early): wait for it.
		local deadline = os.clock() + 30
		while loading[player] and os.clock() < deadline do
			task.wait(0.1)
		end
		return profiles[player]
	end
	loading[player] = true
	local sessionId = newSessionId()
	local waitDeadline = os.clock() + (cfg().LockWaitSeconds or 30)
	local envelope: Envelope? = nil
	local failure: string? = nil

	while true do
		local outcome, env = tryAcquire(player, sessionId)
		if outcome == "acquired" and env then
			envelope = env
			break
		elseif outcome == "locked" and os.clock() < waitDeadline and player.Parent == Players then
			task.wait(2) -- other server is probably saving on leave; wait
		else
			failure = if outcome == "locked" then "profile locked by another server" else "DataStore unreachable"
			break
		end
	end

	if envelope then
		local ok, err = migrateAndReconcile(envelope)
		if not ok then
			failure = err
			envelope = nil
			-- Release the lock we just took so a fixed server can load them.
			pcall(function()
				store:UpdateAsync(keyFor(player), function(oldAny: any)
			local old = oldAny :: Envelope?
					if old and old.lock and old.lock.sessionId == sessionId then
						old.lock = nil
						return old, { player.UserId }
					end
					return nil
				end)
			end)
		end
	end

	loading[player] = nil
	if not envelope then
		warn(string.format("[DataService] load failed for %s: %s", player.Name, tostring(failure)))
		if cfg().KickOnLoadFailure ~= false and player.Parent == Players then
			player:Kick("Your data could not be loaded safely, so you were not let in. Please rejoin in a minute — nothing was overwritten.")
		end
		return nil
	end

	local profile: Profile = {
		Player = player,
		Data = envelope.data,
		Version = envelope.v,
		SessionId = sessionId,
		LoadedAt = os.clock(),
	}
	profiles[player] = profile
	for _, callback in loadedCallbacks do
		task.spawn(callback, player, profile)
	end
	return profile
end

function DataService.Get(player: Player): Profile?
	return profiles[player]
end

-- For remotes that can fire before load finishes: wait briefly, else nil.
-- Handlers must treat nil as "reject the request", never as empty data.
function DataService.WaitFor(player: Player, timeoutSeconds: number?): Profile?
	local deadline = os.clock() + (timeoutSeconds or 10)
	while not profiles[player] and os.clock() < deadline and player.Parent == Players do
		task.wait(0.1)
	end
	return profiles[player]
end

function DataService.OnLoaded(callback: (player: Player, profile: Profile) -> ())
	table.insert(loadedCallbacks, callback)
	-- Late registration still fires for already-loaded players.
	for player, profile in profiles do
		task.spawn(callback, player, profile)
	end
end

-- ---------------------------------------------------------------------------
-- Save: verify we still own the lock inside the transform. If another server
-- stole it (we were silent too long), writing now would clobber their newer
-- data — abort, mark the profile dead, and let OnLockLost handle the player.
-- ---------------------------------------------------------------------------
local function saveInternal(player: Player, releaseLock: boolean): boolean
	local profile = profiles[player]
	if not profile then
		return false
	end
	local lockLost = false
	local ok = withRetry("save " .. player.Name, function()
		return store:UpdateAsync(keyFor(player), function(oldAny: any)
			local old = oldAny :: Envelope?
			if not old or not old.lock or old.lock.sessionId ~= profile.SessionId then
				lockLost = true
				return nil -- abort: we no longer own this profile
			end
			old.v = profile.Version
			old.data = profile.Data
			if releaseLock then
				old.lock = nil
			else
				old.lock.updatedAt = os.time() -- heartbeat
			end
			return old, { player.UserId } -- keep the userIds tag on every write
		end)
	end)
	if lockLost then
		warn("[DataService] session lock lost for " .. player.Name .. "; refusing to overwrite newer data")
		profiles[player] = nil
		local onLockLost = cfg().OnLockLost
		if onLockLost then
			task.spawn(onLockLost, player)
		elseif player.Parent == Players then
			player:Kick("Your session moved to another server. Please rejoin.")
		end
		return false
	end
	if ok and releaseLock then
		profiles[player] = nil
	end
	return ok
end

function DataService.Save(player: Player): boolean
	return saveInternal(player, false)
end

function DataService.Release(player: Player): boolean
	return saveInternal(player, true)
end

function DataService.IsMock(): boolean
	return usingMock
end

function DataService.Init(initConfig: Config)
	assert(not started, "DataService.Init() called twice")
	assert(type(initConfig.StoreName) == "string" and #initConfig.StoreName > 0, "StoreName required")
	assert(type(initConfig.Template) == "table", "Template required")
	started = true
	config = initConfig

	usingMock = RunService:IsStudio() and initConfig.MockInStudio ~= false
	store = if usingMock then makeMockStore() else DataStoreService:GetDataStore(initConfig.StoreName)

	for _, player in Players:GetPlayers() do
		task.spawn(DataService.LoadPlayer, player)
	end
	Players.PlayerAdded:Connect(function(player)
		task.spawn(DataService.LoadPlayer, player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		-- Save + unlock in one write. PlayerRemoving gives limited time;
		-- the retry wrapper is bounded, and autosave is the safety net.
		task.spawn(DataService.Release, player)
	end)

	-- Autosave loop: also the lock heartbeat. Interval floor protects the
	-- DataStore request budget (roughly 60 + 10/player per minute).
	local interval = math.max(initConfig.AutosaveInterval or 120, 30)
	task.spawn(function()
		while true do
			task.wait(interval)
			for player in profiles do
				task.spawn(DataService.Save, player)
			end
		end
	end)

	-- Shutdown: save everyone in parallel and wait, bounded so BindToClose
	-- itself does not time out (~30s platform limit).
	game:BindToClose(function()
		if usingMock then
			return
		end
		local pending = 0
		for player in profiles do
			pending += 1
			task.spawn(function()
				DataService.Release(player)
				pending -= 1
			end)
		end
		local deadline = os.clock() + 25
		while pending > 0 and os.clock() < deadline do
			task.wait(0.1)
		end
	end)
end

return DataService
