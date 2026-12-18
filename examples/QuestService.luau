--!strict
--[[
	QuestService.luau — server-authoritative quests / progression hooks.

	Server-only ModuleScript. Place in ServerScriptService/Services/
	(Rojo: src/server/Services/QuestService.luau).

	Setup:
		QuestService.Init({
			GrantReward = function(player, quest, claimId)
				-- MUST be idempotent by claimId (see trust model).
				return GameService.GrantQuestReward(player, quest, claimId)
			end,
			OnChanged = function(player) persistQuests(player) end,
		})
		QuestService.RegisterQuest("FirstBlood", {
			Title = "First Blood", ObjectiveKind = "Kill", Target = 5,
			Reward = { Coins = 200, Xp = 100 }, Repeatable = "Once",
		})
		-- after DataService loads:
		QuestService.Load(player, profile.Data.Quests)
		-- from server gameplay code ONLY:
		QuestService.RecordEvent(player, "Kill", 1)

	Trust model:
	- Progress comes from server events (RecordEvent called by combat/
	  round/shop code). The client can never report progress; its only
	  verb is "claim questId", and the server re-checks completion.
	- Claims are idempotent: claimId = questId + periodKey, recorded
	  in the serialized state BEFORE GrantReward runs. A double-click,
	  retry or rejoin replays the same claimId and grants nothing.
	  GrantReward must still dedupe by claimId (defense in depth, the
	  same rule as ShopService receipts).
	- Repeatable = "Daily" resets by UTC day number; the clock is
	  injected (NowUnix) so tests and Studio can fake rollover. Daily
	  quests are a retention tool — disclose reset time in UI, never
	  sell "streak protection" against your own reset (dark pattern).
	- Load() validates against the registry: unknown quests dropped,
	  progress clamped to Target, claimed flags kept only for known
	  quests. A hand-edited save degrades, it does not mint rewards.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

export type Reward = {
	Coins: number?,
	Xp: number?,
	ItemId: string?,
	Count: number?,
}

export type QuestDef = {
	Title: string,
	ObjectiveKind: string, -- "Kill" | "Win" | "Buy" | your server events
	Target: number,
	Reward: Reward,
	Repeatable: string?, -- "Once" (default) | "Daily" | "Always"
	PrereqQuestId: string?,
}

export type Config = {
	GrantReward: (player: Player, questId: string, reward: Reward, claimId: string) -> (boolean, string),
	OnChanged: ((player: Player) -> ())?,
	NowUnix: (() -> number)?, -- default os.time; inject for tests
	CreateRemotes: boolean?,
}

type QuestState = {
	Progress: number,
	ClaimedPeriod: string?, -- claimId of last claim (Once/Daily dedupe)
	Completions: number,
}

local QuestService = {}
local config: Config? = nil
local registry: { [string]: QuestDef } = {}
local states: { [Player]: { [string]: QuestState } } = {}
local lastClaimAt: { [Player]: number } = {}
local syncRemote: RemoteEvent? = nil

local function cfg(): Config
	assert(config, "QuestService.Init() must be called first")
	return config
end

local function nowUnix(): number
	local nowFn = cfg().NowUnix
	return if nowFn then nowFn() else os.time()
end

local function periodKey(def: QuestDef): string
	if def.Repeatable == "Daily" then
		return "d" .. tostring(math.floor(nowUnix() / 86400))
	end
	if def.Repeatable == "Always" then
		return "a" -- claimId adds completion count, see Claim
	end
	return "once"
end

local function stateFor(player: Player): { [string]: QuestState }
	local state = states[player]
	if not state then
		state = {}
		states[player] = state
	end
	return state
end

local function questState(player: Player, questId: string): QuestState
	local all = stateFor(player)
	local state = all[questId]
	if not state then
		state = { Progress = 0, ClaimedPeriod = nil, Completions = 0 }
		all[questId] = state
	end
	return state
end

local function isUnlocked(player: Player, def: QuestDef): boolean
	local prereq = def.PrereqQuestId
	if not prereq then
		return true
	end
	local prereqState = stateFor(player)[prereq]
	return prereqState ~= nil and prereqState.Completions > 0
end

local function snapshot(player: Player): { { [string]: any } }
	local out: { { [string]: any } } = {}
	for questId, def in registry do
		local state = questState(player, questId)
		local period = periodKey(def)
		local claimedThisPeriod = state.ClaimedPeriod == questId .. ":" .. period
		table.insert(out, {
			QuestId = questId,
			Title = def.Title,
			Progress = math.min(state.Progress, def.Target),
			Target = def.Target,
			Reward = def.Reward,
			Repeatable = def.Repeatable or "Once",
			Unlocked = isUnlocked(player, def),
			Claimable = isUnlocked(player, def)
				and state.Progress >= def.Target
				and not claimedThisPeriod,
			Claimed = claimedThisPeriod,
		})
	end
	table.sort(out, function(a, b)
		return a.QuestId < b.QuestId
	end)
	return out
end

local function sync(player: Player)
	if syncRemote then
		syncRemote:FireClient(player, snapshot(player))
	end
	local onChanged = cfg().OnChanged
	if onChanged then
		task.spawn(onChanged, player)
	end
end

function QuestService.RegisterQuest(questId: string, def: QuestDef)
	assert(type(questId) == "string" and #questId > 0, "questId required")
	assert(type(def.Title) == "string", questId .. ": Title required")
	assert(type(def.ObjectiveKind) == "string", questId .. ": ObjectiveKind required")
	assert(type(def.Target) == "number" and def.Target >= 1, questId .. ": Target >= 1")
	assert(type(def.Reward) == "table", questId .. ": Reward table required")
	registry[questId] = def
end

-- Server gameplay code only. Amount is clamped; kinds are matched
-- against the registry so a typo'd kind fails silently in logs, not
-- as phantom progress.
function QuestService.RecordEvent(player: Player, kind: string, amount: number?)
	local delta = math.clamp(math.floor(amount or 1), 1, 1000)
	local changed = false
	for questId, def in registry do
		if def.ObjectiveKind == kind and isUnlocked(player, def) then
			local state = questState(player, questId)
			local period = periodKey(def)
			local claimedThisPeriod = state.ClaimedPeriod == questId .. ":" .. period
			if not claimedThisPeriod and state.Progress < def.Target then
				state.Progress = math.min(def.Target, state.Progress + delta)
				changed = true
			end
		end
	end
	if changed then
		sync(player)
	end
end

function QuestService.Claim(player: Player, questId: any): (boolean, string)
	if type(questId) ~= "string" or #questId > 64 then
		return false, "bad_quest"
	end
	local def = registry[questId]
	if not def then
		return false, "unknown_quest"
	end
	if not isUnlocked(player, def) then
		return false, "locked"
	end
	local state = questState(player, questId)
	if state.Progress < def.Target then
		return false, "incomplete"
	end
	local claimId = questId .. ":" .. periodKey(def)
	if def.Repeatable == "Always" then
		claimId = claimId .. ":" .. tostring(state.Completions + 1)
	end
	if state.ClaimedPeriod == claimId then
		return false, "already_claimed"
	end
	-- Record BEFORE granting: a crash/retry after this line replays
	-- the same claimId, and GrantReward dedupes by it.
	state.ClaimedPeriod = claimId
	state.Completions += 1
	if def.Repeatable == "Always" then
		state.Progress = 0
	end
	local ok, reason = cfg().GrantReward(player, questId, def.Reward, claimId)
	if not ok then
		-- Grant refused (e.g. inventory full): un-record so the player
		-- can claim after freeing space. Nothing was granted, so this
		-- cannot dupe.
		state.ClaimedPeriod = nil
		state.Completions -= 1
		if def.Repeatable == "Always" then
			state.Progress = def.Target
		end
		sync(player)
		return false, reason
	end
	sync(player)
	return true, "ok"
end

function QuestService.Serialize(player: Player): { [string]: any }
	local out: { [string]: any } = {}
	for questId, state in stateFor(player) do
		out[questId] = {
			Progress = state.Progress,
			ClaimedPeriod = state.ClaimedPeriod,
			Completions = state.Completions,
		}
	end
	return out
end

function QuestService.Load(player: Player, saved: any)
	local all: { [string]: QuestState } = {}
	states[player] = all
	if type(saved) == "table" then
		for questId, raw in saved do
			local def = registry[questId]
			if def and type(raw) == "table" then
				local progress = if type(raw.Progress) == "number" then raw.Progress else 0
				local completions = if type(raw.Completions) == "number" then raw.Completions else 0
				all[questId] = {
					Progress = math.clamp(math.floor(progress), 0, def.Target),
					ClaimedPeriod = if type(raw.ClaimedPeriod) == "string" then raw.ClaimedPeriod else nil,
					Completions = math.clamp(math.floor(completions), 0, 100000),
				}
			end
		end
	end
	sync(player)
end

function QuestService.Init(initConfig: Config)
	assert(not config, "QuestService.Init() called twice")
	assert(type(initConfig.GrantReward) == "function", "GrantReward callback required")
	config = initConfig

	if initConfig.CreateRemotes ~= false then
		local remotes = ReplicatedStorage:FindFirstChild("Remotes")
		if not remotes then
			remotes = Instance.new("Folder")
			remotes.Name = "Remotes"
			remotes.Parent = ReplicatedStorage
		end
		local request = Instance.new("RemoteEvent")
		request.Name = "QuestRequest" -- C->S: ("Claim", questId) only
		request.Parent = remotes
		request.OnServerEvent:Connect(function(player: Player, action: any, questId: any)
			local now = os.clock()
			if now - (lastClaimAt[player] or 0) < 0.5 then
				return
			end
			lastClaimAt[player] = now
			if action == "Claim" then
				QuestService.Claim(player, questId)
			end
		end)
		syncRemote = Instance.new("RemoteEvent")
		syncRemote.Name = "QuestSync" -- S->owner only
		syncRemote.Parent = remotes
	end

	Players.PlayerRemoving:Connect(function(player)
		states[player] = nil
		lastClaimAt[player] = nil
	end)
end

return QuestService
