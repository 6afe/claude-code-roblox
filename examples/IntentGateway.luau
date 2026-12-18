--!strict
--[[
	IntentGateway.luau — one fail-closed front door for client intents.

	Pure module (no game services): place it server-side, drive it from
	your RemoteEvent handlers, unit-test it in Lune/TestEZ with a fake
	clock. It does NOT replace per-system validation (ownership,
	distance, economy) — it guarantees the cheap rungs of the ladder
	are never forgotten on a new remote: known action, exact arg
	count, arg types/shapes, rate limit, replay nonce, violation
	accounting. The handler still owns the game rules.

	Setup:
		local gateway = IntentGateway.New({
			Now = os.clock, -- inject in tests
			OnViolation = function(player, action, reason, score)
				AntiExploitService.Flag(player, "gateway:" .. reason, score)
			end,
		})
		gateway:Register("Craft", {
			RatePerSecond = 2, Burst = 4,
			Args = {
				{ Kind = "string", MaxLength = 48 },          -- recipeId
				{ Kind = "string", MaxLength = 64, Nonce = true }, -- requestId
			},
			Handler = function(player, recipeId, requestId)
				return CraftingService.Craft(player, recipeId, requestId)
			end,
		})
		CraftRequest.OnServerEvent:Connect(function(player, ...)
			gateway:Dispatch(player, "Craft", ...)
		end)
		Players.PlayerRemoving:Connect(function(player)
			gateway:Forget(player)
		end)

	Trust model:
	- FailClosed: an unregistered action, a wrong arg count, a NaN,
	  an over-long string, a table where a string belongs — all are
	  dropped BEFORE the handler runs. There is no "unknown action,
	  pass it through and see" path; that path is the exploit.
	- Arg kinds are deliberately small: string (MaxLength, optional
	  Pattern), number (finite, Min/Max), integer, boolean, enum
	  (allow-list). Anything richer (tables, Instances, Vector3 from
	  the client) must be decomposed into ids/numbers the server
	  re-resolves — a client-sent Instance reference is a claim,
	  not a fact.
	- Rate limiting is a token bucket per (player, action), checked
	  BEFORE schema validation so a flood of garbage costs one table
	  lookup, not a full validation walk. Violations from rate
	  limiting are scored lower than schema violations: lag bursts
	  are not cheating, forged shapes are.
	- Nonce args (requestIds) are remembered per (player, action) in
	  a bounded FIFO; a repeat is dropped as "replay" before the
	  handler. This is transport-level dedupe — systems that mint
	  value still keep their own idempotency record (see
	  CraftingService) because the gateway forgets on leave.
	- Violation scores decay with time and only ever REPORT via
	  OnViolation; the gateway never kicks or bans. Punishment policy
	  belongs to AntiExploitService / your moderation ladder, where
	  false positives can be weighed with movement evidence.
	- Handler errors are caught (pcall) and reported as
	  "handler-error" with NO violation score: a server bug must not
	  brand the player who tripped it.
]]

export type ArgSpec = {
	Kind: string, -- "string" | "number" | "integer" | "boolean" | "enum"
	MaxLength: number?, -- string
	Pattern: string?, -- string, anchored by caller e.g. "^[%w%-_]+$"
	Min: number?, -- number/integer
	Max: number?, -- number/integer
	Values: { string }?, -- enum allow-list
	Nonce: boolean?, -- remember + reject repeats (requestId)
}
export type ActionSpec = {
	RatePerSecond: number,
	Burst: number,
	Args: { ArgSpec },
	Handler: (player: Player, ...any) -> ...any,
}
export type Options = {
	Now: (() -> number)?,
	OnViolation: ((player: Player, action: string, reason: string, score: number) -> ())?,
	ViolationThreshold: number?, -- score at which OnViolation fires; default 10
}
export type Gateway = typeof(setmetatable(
	{} :: {
		_now: () -> number,
		_onViolation: ((player: Player, action: string, reason: string, score: number) -> ())?,
		_threshold: number,
		_actions: { [string]: ActionSpec },
		_buckets: { [Player]: { [string]: { Tokens: number, LastRefill: number } } },
		_nonces: { [Player]: { [string]: { Seen: { [string]: boolean }, Order: { string } } } },
		_scores: { [Player]: { Score: number, UpdatedAt: number, Reported: boolean } },
		_stats: { [string]: number },
	},
	{} :: { __index: any }
))

local IntentGateway = {}
IntentGateway.__index = IntentGateway

local MAX_NONCES = 128
local SCORE_DECAY_PER_SECOND = 0.1
local REASON_WEIGHT: { [string]: number } = {
	["rate-limited"] = 0.25,
	["replay"] = 1,
	["bad-args"] = 2,
	["unknown-action"] = 3,
}

local function isFinite(value: number): boolean
	return value == value and value ~= math.huge and value ~= -math.huge
end

local function checkArg(spec: ArgSpec, value: any): boolean
	if spec.Kind == "string" then
		if typeof(value) ~= "string" then
			return false
		end
		if spec.MaxLength and #value > spec.MaxLength then
			return false
		end
		if spec.Pattern and string.match(value, spec.Pattern) == nil then
			return false
		end
		return true
	elseif spec.Kind == "number" or spec.Kind == "integer" then
		if typeof(value) ~= "number" or not isFinite(value) then
			return false
		end
		if spec.Kind == "integer" and value ~= math.floor(value) then
			return false
		end
		if spec.Min and value < spec.Min then
			return false
		end
		if spec.Max and value > spec.Max then
			return false
		end
		return true
	elseif spec.Kind == "boolean" then
		return typeof(value) == "boolean"
	elseif spec.Kind == "enum" then
		if typeof(value) ~= "string" or not spec.Values then
			return false
		end
		for _, allowed in spec.Values do
			if value == allowed then
				return true
			end
		end
		return false
	end
	return false -- unknown Kind in a spec fails closed, never open
end

function IntentGateway.New(options: Options?): Gateway
	local opts: Options = options or {}
	local self = setmetatable({}, IntentGateway)
	self._now = opts.Now or os.clock
	self._onViolation = opts.OnViolation
	self._threshold = opts.ViolationThreshold or 10
	self._actions = {}
	self._buckets = {}
	self._nonces = {}
	self._scores = {}
	self._stats = {}
	return self :: Gateway
end

function IntentGateway.Register(self: Gateway, action: string, spec: ActionSpec)
	assert(typeof(action) == "string" and #action > 0, "action name required")
	assert(self._actions[action] == nil, "action already registered: " .. action)
	assert(spec.RatePerSecond > 0 and spec.Burst >= 1, "rate/burst must be positive")
	assert(#spec.Args <= 8, "an intent with >8 args is a table in disguise; decompose it")
	for _, arg in spec.Args do
		assert(
			arg.Kind == "string" or arg.Kind == "number" or arg.Kind == "integer"
				or arg.Kind == "boolean" or arg.Kind == "enum",
			"unknown ArgSpec Kind: " .. tostring(arg.Kind)
		)
		if arg.Nonce then
			assert(arg.Kind == "string", "Nonce args must be strings (requestIds)")
		end
	end
	self._actions[action] = spec
end

function IntentGateway._violation(self: Gateway, player: Player, action: string, reason: string)
	self._stats[reason] = (self._stats[reason] or 0) + 1
	local now = self._now()
	local entry = self._scores[player]
	if not entry then
		entry = { Score = 0, UpdatedAt = now, Reported = false }
		self._scores[player] = entry
	end
	local decayed = math.max(0, entry.Score - (now - entry.UpdatedAt) * SCORE_DECAY_PER_SECOND)
	if decayed < self._threshold then
		entry.Reported = false -- re-arm after cooling down
	end
	entry.Score = decayed + (REASON_WEIGHT[reason] or 1)
	entry.UpdatedAt = now
	if entry.Score >= self._threshold and not entry.Reported then
		entry.Reported = true
		if self._onViolation then
			self._onViolation(player, action, reason, entry.Score)
		end
	end
end

-- Returns (true, handlerResults...) or (false, reason). Reasons:
-- "unknown-action" | "rate-limited" | "bad-args" | "replay" | "handler-error".
function IntentGateway.Dispatch(self: Gateway, player: Player, action: string, ...: any): (boolean, ...any)
	local spec = self._actions[action]
	if not spec then
		self:_violation(player, action, "unknown-action")
		return false, "unknown-action"
	end
	-- 1. Rate first: floods die at one table lookup.
	local now = self._now()
	local perPlayer = self._buckets[player]
	if not perPlayer then
		perPlayer = {}
		self._buckets[player] = perPlayer
	end
	local bucket = perPlayer[action]
	if not bucket then
		bucket = { Tokens = spec.Burst, LastRefill = now }
		perPlayer[action] = bucket
	end
	bucket.Tokens = math.min(spec.Burst, bucket.Tokens + (now - bucket.LastRefill) * spec.RatePerSecond)
	bucket.LastRefill = now
	if bucket.Tokens < 1 then
		self:_violation(player, action, "rate-limited")
		return false, "rate-limited"
	end
	bucket.Tokens -= 1
	-- 2. Exact shape: arg count, then each arg against its spec.
	local args = { ... }
	if #args ~= #spec.Args then
		self:_violation(player, action, "bad-args")
		return false, "bad-args"
	end
	for index, argSpec in spec.Args do
		if not checkArg(argSpec, args[index]) then
			self:_violation(player, action, "bad-args")
			return false, "bad-args"
		end
	end
	-- 3. Replay: nonce args are single-use per (player, action).
	for index, argSpec in spec.Args do
		if argSpec.Nonce then
			local nonce = args[index] :: string
			local byAction = self._nonces[player]
			if not byAction then
				byAction = {}
				self._nonces[player] = byAction
			end
			local store = byAction[action]
			if not store then
				store = { Seen = {}, Order = {} }
				byAction[action] = store
			end
			if store.Seen[nonce] then
				self:_violation(player, action, "replay")
				return false, "replay"
			end
			store.Seen[nonce] = true
			table.insert(store.Order, nonce)
			while #store.Order > MAX_NONCES do
				local oldest = table.remove(store.Order, 1)
				if oldest then
					store.Seen[oldest] = nil
				end
			end
		end
	end
	-- 4. Game rules live in the handler; its bugs are not violations.
	local results = { pcall(spec.Handler, player, ...) }
	if not results[1] then
		self._stats["handler-error"] = (self._stats["handler-error"] or 0) + 1
		return false, "handler-error"
	end
	self._stats["ok"] = (self._stats["ok"] or 0) + 1
	return true, table.unpack(results, 2)
end

function IntentGateway.Score(self: Gateway, player: Player): number
	local entry = self._scores[player]
	if not entry then
		return 0
	end
	return math.max(0, entry.Score - (self._now() - entry.UpdatedAt) * SCORE_DECAY_PER_SECOND)
end

function IntentGateway.Stats(self: Gateway): { [string]: number }
	local out: { [string]: number } = {}
	for reason, count in self._stats do
		out[reason] = count
	end
	return out
end

-- Call from PlayerRemoving: buckets, nonces and scores are session
-- state and must not leak (or punish a rejoining player).
function IntentGateway.Forget(self: Gateway, player: Player)
	self._buckets[player] = nil
	self._nonces[player] = nil
	self._scores[player] = nil
end

return IntentGateway
