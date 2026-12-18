--!strict
--[[
	RateLimiter.luau — token-bucket rate limiting for RemoteEvents.

	Server-side only. Each (player, action) pair gets a bucket that holds
	up to `burst` tokens and refills at `ratePerSecond`. A request is
	allowed if it can spend a token. This permits short legitimate bursts
	(double-clicks, lag catch-up) while capping sustained abuse.

	Usage:
		local RateLimiter = require(ServerScriptService.RateLimiter)

		BuyItem.OnServerEvent:Connect(function(player, itemId, amount)
			if not RateLimiter.allow(player, "BuyItem", 2, 5) then
				return -- silently drop; optionally count a strike
			end
			-- ... validation ladder continues
		end)

		-- Optional: remaining tokens for UI cooldown hints (never trust
		-- the client to enforce; this is display only)
		local left = RateLimiter.remaining(player, "BuyItem", 2, 5)

	Notes:
	- State is cleaned up automatically on PlayerRemoving.
	- Uses os.clock() (monotonic within the server session).
	- For ability cooldowns, prefer an explicit last-use timestamp check;
	  rate limiting complements, not replaces, game-rule cooldowns.
]]

local Players = game:GetService("Players")

type Bucket = {
	tokens: number,
	lastRefill: number,
	rate: number,
	burst: number,
}

local RateLimiter = {}

local buckets: { [Player]: { [string]: Bucket } } = {}

local function getBucket(player: Player, action: string, rate: number, burst: number): Bucket
	local perPlayer = buckets[player]
	if not perPlayer then
		perPlayer = {}
		buckets[player] = perPlayer
	end
	local bucket = perPlayer[action]
	if not bucket then
		bucket = {
			tokens = burst, -- start full: first actions are never blocked
			lastRefill = os.clock(),
			rate = rate,
			burst = burst,
		}
		perPlayer[action] = bucket
	end
	return bucket
end

local function refill(bucket: Bucket)
	local now = os.clock()
	local elapsed = now - bucket.lastRefill
	if elapsed > 0 then
		bucket.tokens = math.min(bucket.burst, bucket.tokens + elapsed * bucket.rate)
		bucket.lastRefill = now
	end
end

--[[
	Returns true (and spends one token) if `player` may perform `action`
	now. `ratePerSecond` is the sustained allowance; `burst` is the bucket
	capacity. Keep both consistent per action across call sites — the first
	call's values define the bucket.
]]
function RateLimiter.allow(player: Player, action: string, ratePerSecond: number, burst: number): boolean
	assert(ratePerSecond > 0, "ratePerSecond must be positive")
	assert(burst >= 1, "burst must be at least 1")
	local bucket = getBucket(player, action, ratePerSecond, burst)
	refill(bucket)
	if bucket.tokens >= 1 then
		bucket.tokens -= 1
		return true
	end
	return false
end

-- Tokens currently available (after refill), for diagnostics/UI hints.
function RateLimiter.remaining(player: Player, action: string, ratePerSecond: number, burst: number): number
	local bucket = getBucket(player, action, ratePerSecond, burst)
	refill(bucket)
	return bucket.tokens
end

-- Seconds until the next token is available (0 if one is ready now).
function RateLimiter.retryAfter(player: Player, action: string, ratePerSecond: number, burst: number): number
	local bucket = getBucket(player, action, ratePerSecond, burst)
	refill(bucket)
	if bucket.tokens >= 1 then
		return 0
	end
	return (1 - bucket.tokens) / bucket.rate
end

-- Forget all buckets for a player (e.g. after a ban/kick decision).
function RateLimiter.reset(player: Player)
	buckets[player] = nil
end

Players.PlayerRemoving:Connect(function(player)
	buckets[player] = nil
end)

return RateLimiter
