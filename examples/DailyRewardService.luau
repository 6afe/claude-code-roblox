--!strict
--[[
	DailyRewardService.luau — server-calendar daily login rewards.

	Server-only ModuleScript. Place in ServerScriptService/Services/.

	Setup:
		DailyRewardService.Init({
			Rewards = { { Coins = 100 }, { Coins = 150 }, ... }, -- 7+
			GrantReward = function(player, reward, claimId)
				-- MUST dedupe by claimId; returns (ok, why)
				return GameService.GrantDaily(player, reward, claimId)
			end,
			OnChanged = function(player) persistDaily(player) end,
		})
		DailyRewardService.Load(player, profile.Data.Daily)

	Trust model:
	- The day is computed from the SERVER clock (UTC day number).
	  The client sends only "claim"; it never sends a date, a
	  streak, or a reward index — a client clock is a time machine.
	- claimId = "daily:" .. dayNumber, recorded in state BEFORE
	  GrantReward runs, and GrantReward must dedupe by claimId:
	  double-click, retry and rejoin all replay, never double-pay.
	  An explicit grant failure reverts the record so the player
	  can retry today; a crash between record and grant is covered
	  by the grant-side dedupe on next claim attempt... which will
	  see the recorded day and replay — so GrantReward must also
	  be reconciled on load if your grant is not atomic with save.
	  Simplest safe wiring: grant into the same profile table that
	  OnChanged persists.
	- Streak: claim yesterday+today extends, a missed day resets
	  to 1. No paid "streak protection", no loss-framed copy —
	  disclose the UTC reset in UI (DailyRewardUi does).
	- Load validates: streak/total clamped, a future LastClaimDay
	  (hand-edited save) clamps to today, i.e. already claimed —
	  a forged save can lose a reward, never mint one.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

export type Reward = { Coins: number?, Xp: number?, ItemId: string?, Count: number? }
export type Config = {
	Rewards: { Reward }, -- index by streak day, wraps after the end
	GrantReward: (player: Player, reward: Reward, claimId: string) -> (boolean, string),
	OnChanged: ((player: Player) -> ())?,
	NowUnix: (() -> number)?, -- default os.time; inject for tests
	CreateRemotes: boolean?,
}
type State = { Streak: number, LastClaimDay: number, TotalClaims: number }

local DailyRewardService = {}
local config: Config? = nil
local states: { [Player]: State } = {}
local lastClaimAt: { [Player]: number } = {}
local syncRemote: RemoteEvent? = nil

local function cfg(): Config
	assert(config, "DailyRewardService.Init() must be called first")
	return config
end

local function today(): number
	local nowFn = cfg().NowUnix
	local unix = if nowFn then nowFn() else os.time()
	return math.floor(unix / 86400)
end

local function stateFor(player: Player): State
	local state = states[player]
	if not state then
		state = { Streak = 0, LastClaimDay = 0, TotalClaims = 0 }
		states[player] = state
	end
	return state
end

local function rewardForStreak(streak: number): Reward
	local rewards = cfg().Rewards
	return rewards[((streak - 1) % #rewards) + 1]
end

local function snapshot(player: Player): { [string]: any }
	local state = stateFor(player)
	local day = today()
	local claimable = state.LastClaimDay < day
	local nextStreak = if state.LastClaimDay == day - 1 then state.Streak + 1 else 1
	local rewards: { Reward } = {}
	for index, reward in cfg().Rewards do
		rewards[index] = reward
	end
	return {
		Streak = state.Streak,
		Claimable = claimable,
		NextStreak = if claimable then nextStreak else state.Streak,
		Rewards = rewards,
		ResetLabel = "Resets daily (UTC)",
	}
end

local function sync(player: Player)
	if syncRemote then
		syncRemote:FireClient(player, snapshot(player))
	end
end

function DailyRewardService.Claim(player: Player): (boolean, string)
	local c = cfg()
	local state = stateFor(player)
	local day = today()
	if state.LastClaimDay >= day then
		sync(player)
		return false, "already-claimed"
	end
	local streak = if state.LastClaimDay == day - 1 then state.Streak + 1 else 1
	local claimId = "daily:" .. tostring(day)
	local previous = { Streak = state.Streak, LastClaimDay = state.LastClaimDay,
		TotalClaims = state.TotalClaims }
	state.Streak = streak
	state.LastClaimDay = day
	state.TotalClaims += 1
	local ok, why = c.GrantReward(player, rewardForStreak(streak), claimId)
	if not ok then
		state.Streak = previous.Streak
		state.LastClaimDay = previous.LastClaimDay
		state.TotalClaims = previous.TotalClaims
		sync(player)
		return false, "grant-failed:" .. why
	end
	if c.OnChanged then
		c.OnChanged(player)
	end
	sync(player)
	return true, claimId
end

function DailyRewardService.Serialize(player: Player): { [string]: any }
	local state = stateFor(player)
	return { Streak = state.Streak, LastClaimDay = state.LastClaimDay,
		TotalClaims = state.TotalClaims }
end

function DailyRewardService.Load(player: Player, saved: any)
	local state = stateFor(player)
	if typeof(saved) ~= "table" then
		return
	end
	local function clampInt(value: any, lo: number, hi: number): number
		if typeof(value) ~= "number" or value ~= value then
			return lo
		end
		return math.clamp(math.floor(value), lo, hi)
	end
	state.Streak = clampInt(saved.Streak, 0, 3650)
	state.TotalClaims = clampInt(saved.TotalClaims, 0, 100000)
	state.LastClaimDay = clampInt(saved.LastClaimDay, 0, today())
	sync(player)
end

function DailyRewardService.Sync(player: Player)
	sync(player)
end

function DailyRewardService.Init(initConfig: Config)
	assert(config == nil, "DailyRewardService.Init called twice")
	assert(#initConfig.Rewards >= 1, "Rewards needs at least one entry")
	config = initConfig
	Players.PlayerRemoving:Connect(function(player)
		states[player] = nil
		lastClaimAt[player] = nil
	end)
	if initConfig.CreateRemotes ~= false then
		local request = Instance.new("RemoteEvent")
		request.Name = "DailyRewardRequest"
		request.Parent = ReplicatedStorage
		local syncEvent = Instance.new("RemoteEvent")
		syncEvent.Name = "DailyRewardSync"
		syncEvent.Parent = ReplicatedStorage
		syncRemote = syncEvent
		request.OnServerEvent:Connect(function(player, action)
			local now = os.clock()
			local rateOk = now - (lastClaimAt[player] or 0) >= 1
			if not rateOk or action ~= "Claim" then
				return
			end
			lastClaimAt[player] = now
			DailyRewardService.Claim(player)
		end)
	end
end

return DailyRewardService
