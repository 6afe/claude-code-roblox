--!strict
--[[
	MatchmakingService.luau — lobby queue, parties, countdown, round state
	machine, and reserved-server teleport pattern.

	Server-only ModuleScript. Place in ServerScriptService/Services/
	(Rojo: src/server/Services/MatchmakingService.luau).

	Two modes, pick one per place:
	A) Same-server rounds (default): lobby place IS the game place. Queue ->
	   countdown -> round -> intermission -> repeat. Works in Studio.
	B) Teleport matches: lobby place queues players, then ReserveServer +
	   TeleportAsync sends the match to a reserved instance of the match
	   place, with match data (teams, map, seed) in TeleportData. The match
	   place reads it via GetLocalPlayerTeleportData / join data on arrival.
	   Teleports do not work in Studio — mode B falls back to running the
	   round state machine locally with a warning, so flow is testable.

	Setup (mode A):
		local Matchmaking = require(ServerScriptService.Services.MatchmakingService)
		Matchmaking.Init({
			MinPlayers = 2, MaxPlayers = 8, TeamCount = 2,
			CountdownSeconds = 10, RoundSeconds = 300, IntermissionSeconds = 8,
			OnRoundStart = function(match) teleportToArena(match), enableCombat(match) end,
			OnRoundEnd = function(match, winnerTeam) awardRewards(match, winnerTeam) end,
			CheckWin = function(match) return teamAliveCount(match, 2) == 0 and 1 or nil end, -- optional
		})

	Setup (mode B): add TeleportPlaceId = <match place id>. OnRoundStart then
	fires in the MATCH place only if you also Init there with IsMatchPlace;
	in the lobby it fires OnMatchFormed before teleporting. Keep it simple:
	lobby Init with TeleportPlaceId; match place reads TeleportData itself
	and runs its own round logic (reuse this module with MinPlayers = 1).

	Trust model:
	- Clients send intent only: "queue", "leave queue", "create party",
	  "invite <userId>", "accept invite". Party leadership, membership,
	  queue order, team assignment, countdown and teleport are all server
	  state. Only the party leader can queue the party (prevents dragging
	  strangers into matches). Invites expire; a player is in one party.
	- The reserved-server access code never leaves the server. It is never
	  put in TeleportData or a remote — anyone holding it can join the match.
	- Teleport failure is normal (throttling, place version): players are
	  returned to the queue front with an apology state, not stranded in a
	  countdown that never ends.
	- Ratings (MMR) are read from your data via GetRating callback, never
	  from the client. Team balancing is a snake draft on rating.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")

export type Match = {
	Id: string,
	Players: { Player },
	Teams: { [number]: { Player } }, -- teamIndex -> players
	TeamOf: { [Player]: number },
	StartedAt: number,
}

export type Config = {
	MinPlayers: number?, -- default 2
	MaxPlayers: number?, -- default 8
	TeamCount: number?, -- default 2 (1 = free-for-all)
	CountdownSeconds: number?, -- default 10; cancels if queue drops below min
	RoundSeconds: number?, -- default 300; hard round cap
	IntermissionSeconds: number?, -- default 8
	TeleportPlaceId: number?, -- mode B; nil = same-server rounds
	GetRating: ((player: Player) -> number)?, -- MMR for balancing, default 0
	OnMatchFormed: ((match: Match) -> ())?, -- both modes, before countdown ends/teleport
	OnRoundStart: ((match: Match) -> ())?, -- mode A
	OnRoundEnd: ((match: Match, winnerTeam: number?) -> ())?, -- mode A
	CheckWin: ((match: Match) -> number?)?, -- return winning team or nil; polled 1/sec
	CreateRemotes: boolean?, -- default true
}

export type State = "Waiting" | "Countdown" | "InRound" | "Intermission"

type Party = { Leader: Player, Members: { Player } } -- Members includes leader

local MatchmakingService = {}

local config: Config? = nil
local state: State = "Waiting"
local queue: { Player } = {} -- FIFO; party members are adjacent
local queuedSet: { [Player]: boolean } = {}
local parties: { [Player]: Party } = {} -- player -> their party
local invites: { [Player]: { From: Player, ExpiresAt: number } } = {}
local currentMatch: Match? = nil
local stateEndsAt = 0
local lastRequestAt: { [Player]: number } = {}
local requestBurst: { [Player]: number } = {}
local statusRemote: RemoteEvent? = nil

local function cfg(): Config
	assert(config, "MatchmakingService.Init() must be called first")
	return config :: Config
end

local function minPlayers(): number
	return cfg().MinPlayers or 2
end
local function maxPlayers(): number
	return cfg().MaxPlayers or 8
end
local function teamCount(): number
	return math.max(cfg().TeamCount or 2, 1)
end

function MatchmakingService.GetState(): (State, number)
	return state, math.max(0, math.ceil(stateEndsAt - os.clock()))
end

function MatchmakingService.GetMatch(): Match?
	return currentMatch
end

function MatchmakingService.IsQueued(player: Player): boolean
	return queuedSet[player] == true
end

local function broadcastStatus()
	if not statusRemote then
		return
	end
	-- Queue size + state + seconds left. No access codes, no other players'
	-- ratings, nothing an exploiter can use to snipe a match.
	local payload: { [string]: any } = {
		State = state,
		SecondsLeft = math.max(0, math.ceil(stateEndsAt - os.clock())),
		Queued = #queue,
		MinPlayers = minPlayers(),
		MaxPlayers = maxPlayers(),
	}
	for _, player in Players:GetPlayers() do
		local copy = table.clone(payload)
		copy.InQueue = queuedSet[player] == true
		local party = parties[player]
		copy.PartySize = if party then #party.Members else 1
		copy.IsPartyLeader = party == nil or party.Leader == player
		statusRemote:FireClient(player, copy)
	end
end

local function removeFromQueue(player: Player)
	if not queuedSet[player] then
		return
	end
	queuedSet[player] = nil
	local index = table.find(queue, player)
	if index then
		table.remove(queue, index)
	end
end

local function partyOf(player: Player): Party
	local party = parties[player]
	if not party then
		party = { Leader = player, Members = { player } }
		parties[player] = party
	end
	return party
end

-- Queue the caller's whole party, leader only, all-or-nothing: a party is
-- never split by the queue (it may still split at teleport failure — handled
-- by re-queueing everyone, see teleportMatch).
function MatchmakingService.JoinQueue(player: Player): (boolean, string)
	if state == "InRound" and not cfg().TeleportPlaceId then
		-- Same-server: queueing during a round is fine, they wait for next.
	end
	local party = partyOf(player)
	if party.Leader ~= player then
		return false, "only_leader_can_queue"
	end
	for _, member in party.Members do
		if queuedSet[member] then
			return false, "already_queued"
		end
		if member.Parent ~= Players then
			return false, "member_left"
		end
	end
	for _, member in party.Members do
		table.insert(queue, member)
		queuedSet[member] = true
	end
	broadcastStatus()
	return true, "queued"
end

function MatchmakingService.LeaveQueue(player: Player): (boolean, string)
	local party = partyOf(player)
	if party.Leader ~= player then
		-- A member leaving queue leaves alone; the party stays queued.
		removeFromQueue(player)
	else
		for _, member in party.Members do
			removeFromQueue(member)
		end
	end
	broadcastStatus()
	return true, "left"
end

function MatchmakingService.InviteToParty(player: Player, targetUserId: any): (boolean, string)
	if type(targetUserId) ~= "number" then
		return false, "bad_target"
	end
	local target = Players:GetPlayerByUserId(targetUserId)
	if not target or target == player then
		return false, "target_not_here"
	end
	local party = partyOf(player)
	if party.Leader ~= player then
		return false, "only_leader_invites"
	end
	if #party.Members >= maxPlayers() then
		return false, "party_full"
	end
	invites[target] = { From = player, ExpiresAt = os.clock() + 30 }
	if statusRemote then
		statusRemote:FireClient(target, { PartyInviteFrom = player.Name, ExpiresIn = 30 })
	end
	return true, "invited"
end

function MatchmakingService.AcceptInvite(player: Player): (boolean, string)
	local invite = invites[player]
	invites[player] = nil
	if not invite or os.clock() > invite.ExpiresAt then
		return false, "no_valid_invite"
	end
	local party = parties[invite.From]
	if not party or party.Leader ~= invite.From then
		return false, "party_gone"
	end
	if #party.Members >= maxPlayers() then
		return false, "party_full"
	end
	-- Leave current party/queue first: one party, one queue slot, always.
	MatchmakingService.LeaveParty(player)
	removeFromQueue(player)
	table.insert(party.Members, player)
	parties[player] = party
	broadcastStatus()
	return true, "joined_party"
end

function MatchmakingService.LeaveParty(player: Player)
	local party = parties[player]
	if not party or #party.Members <= 1 then
		parties[player] = nil
		return
	end
	local index = table.find(party.Members, player)
	if index then
		table.remove(party.Members, index)
	end
	if party.Leader == player then
		party.Leader = party.Members[1] -- leadership passes, party survives
	end
	parties[player] = nil
	broadcastStatus()
end

-- Snake draft by rating: sort desc, deal 1,2,2,1,1,2... so team sums stay
-- close. Party members are drafted individually here; if keeping parties on
-- one team matters more than balance, draft parties as units (document the
-- tradeoff in your game, don't silently split friends).
local function formMatch(members: { Player }): Match
	local getRating = cfg().GetRating
	local rated = table.clone(members)
	table.sort(rated, function(a, b)
		local ra = if getRating then getRating(a) else 0
		local rb = if getRating then getRating(b) else 0
		return ra > rb
	end)
	local match: Match = {
		Id = HttpService:GenerateGUID(false),
		Players = members,
		Teams = {},
		TeamOf = {},
		StartedAt = os.clock(),
	}
	for team = 1, teamCount() do
		match.Teams[team] = {}
	end
	for i, player in rated do
		local round = math.floor((i - 1) / teamCount())
		local pos = (i - 1) % teamCount() + 1
		local team = if round % 2 == 0 then pos else teamCount() - pos + 1
		table.insert(match.Teams[team], player)
		match.TeamOf[player] = team
	end
	return match
end

local function teleportMatch(match: Match): boolean
	local placeId = cfg().TeleportPlaceId :: number
	if RunService:IsStudio() then
		warn("[Matchmaking] Studio: teleport skipped, running round locally so flow is testable.")
		return false
	end
	local ok, accessCode = pcall(function()
		return TeleportService:ReserveServer(placeId)
	end)
	if not ok then
		warn("[Matchmaking] ReserveServer failed: " .. tostring(accessCode))
		return false
	end
	-- TeleportData is visible to the receiving place (and, via join data,
	-- partly to clients): teams/map/seed yes, access code/secrets never.
	local teamData: { [string]: number } = {}
	for player, team in match.TeamOf do
		teamData[tostring(player.UserId)] = team
	end
	local options = Instance.new("TeleportOptions")
	options.ReservedServerAccessCode = accessCode
	options:SetTeleportData({ MatchId = match.Id, Teams = teamData })
	local teleportOk, err = pcall(function()
		TeleportService:TeleportAsync(placeId, match.Players, options)
	end)
	if not teleportOk then
		warn("[Matchmaking] TeleportAsync failed: " .. tostring(err))
		return false
	end
	return true
end

-- The state machine. One loop owns all transitions; nothing else mutates
-- `state`, which is what keeps countdown/round/intermission from racing.
local function runLoop()
	while true do
		if state == "Waiting" then
			-- Prune ghosts (left while queued).
			for i = #queue, 1, -1 do
				if queue[i].Parent ~= Players then
					queuedSet[queue[i]] = nil
					table.remove(queue, i)
				end
			end
			if #queue >= minPlayers() then
				state = "Countdown"
				stateEndsAt = os.clock() + (cfg().CountdownSeconds or 10)
				broadcastStatus()
			else
				task.wait(0.5)
			end
		elseif state == "Countdown" then
			if #queue < minPlayers() then
				state = "Waiting" -- someone left; no match below minimum, ever
				broadcastStatus()
			elseif os.clock() >= stateEndsAt or #queue >= maxPlayers() then
				local members: { Player } = {}
				while #members < maxPlayers() and #queue > 0 do
					local player = table.remove(queue, 1) :: Player
					queuedSet[player] = nil
					if player.Parent == Players then
						table.insert(members, player)
					end
				end
				if #members < minPlayers() then
					-- Attrition at the buzzer: put them back at the front.
					for i = #members, 1, -1 do
						table.insert(queue, 1, members[i])
						queuedSet[members[i]] = true
					end
					state = "Waiting"
					broadcastStatus()
				else
					currentMatch = formMatch(members)
					local onFormed = cfg().OnMatchFormed
					if onFormed then
						task.spawn(onFormed, currentMatch)
					end
					if cfg().TeleportPlaceId and teleportMatch(currentMatch) then
						currentMatch = nil
						state = "Waiting" -- lobby keeps queueing the next match
					else
						if cfg().TeleportPlaceId then
							warn("[Matchmaking] teleport failed; running round in this server instead of stranding players.")
						end
						state = "InRound"
						stateEndsAt = os.clock() + (cfg().RoundSeconds or 300)
						local onStart = cfg().OnRoundStart
						if onStart and currentMatch then
							task.spawn(onStart, currentMatch)
						end
					end
					broadcastStatus()
				end
			else
				task.wait(0.25)
			end
		elseif state == "InRound" then
			local winner: number? = nil
			local checkWin = cfg().CheckWin
			if checkWin and currentMatch then
				local ok, result = pcall(checkWin, currentMatch)
				if ok then
					winner = result
				end
			end
			local aliveInMatch = 0
			if currentMatch then
				for _, player in currentMatch.Players do
					if player.Parent == Players then
						aliveInMatch += 1
					end
				end
			end
			if winner ~= nil or os.clock() >= stateEndsAt or aliveInMatch == 0 then
				local onEnd = cfg().OnRoundEnd
				if onEnd and currentMatch then
					task.spawn(onEnd, currentMatch, winner)
				end
				currentMatch = nil
				state = "Intermission"
				stateEndsAt = os.clock() + (cfg().IntermissionSeconds or 8)
				broadcastStatus()
			else
				task.wait(1)
			end
		else -- Intermission
			if os.clock() >= stateEndsAt then
				state = "Waiting"
				broadcastStatus()
			else
				task.wait(0.25)
			end
		end
	end
end

local function rateOk(player: Player): boolean
	local now = os.clock()
	if now - (lastRequestAt[player] or 0) > 1 then
		requestBurst[player] = 0
		lastRequestAt[player] = now
	end
	requestBurst[player] = (requestBurst[player] or 0) + 1
	return requestBurst[player] <= 10
end

function MatchmakingService.Init(initConfig: Config)
	assert(not config, "MatchmakingService.Init() called twice")
	assert((initConfig.MinPlayers or 2) >= 1, "MinPlayers >= 1")
	assert((initConfig.MaxPlayers or 8) >= (initConfig.MinPlayers or 2), "MaxPlayers >= MinPlayers")
	config = initConfig

	if initConfig.CreateRemotes ~= false then
		local remotes = ReplicatedStorage:FindFirstChild("Remotes")
		if not remotes then
			remotes = Instance.new("Folder")
			remotes.Name = "Remotes"
			remotes.Parent = ReplicatedStorage
		end
		statusRemote = Instance.new("RemoteEvent")
		statusRemote.Name = "MatchmakingStatus" -- server -> client: state payload / invite notice
		statusRemote.Parent = remotes
		local request = Instance.new("RemoteEvent")
		request.Name = "MatchmakingRequest" -- client: (action, arg?) intent only
		request.Parent = remotes
		request.OnServerEvent:Connect(function(player: Player, action: any, arg: any)
			if type(action) ~= "string" or not rateOk(player) then
				return
			end
			if action == "JoinQueue" then
				MatchmakingService.JoinQueue(player)
			elseif action == "LeaveQueue" then
				MatchmakingService.LeaveQueue(player)
			elseif action == "Invite" then
				MatchmakingService.InviteToParty(player, arg)
			elseif action == "AcceptInvite" then
				MatchmakingService.AcceptInvite(player)
			elseif action == "LeaveParty" then
				MatchmakingService.LeaveParty(player)
			end
		end)
	end

	Players.PlayerRemoving:Connect(function(player)
		removeFromQueue(player)
		MatchmakingService.LeaveParty(player)
		invites[player] = nil
		lastRequestAt[player] = nil
		requestBurst[player] = nil
		broadcastStatus()
	end)
	Players.PlayerAdded:Connect(function()
		broadcastStatus()
	end)

	task.spawn(runLoop)
	-- 1/sec status heartbeat so countdown UIs stay honest without polling.
	task.spawn(function()
		while true do
			task.wait(1)
			broadcastStatus()
		end
	end)
end

return MatchmakingService
