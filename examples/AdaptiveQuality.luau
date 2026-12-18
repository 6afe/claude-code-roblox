--!strict
--[[
	AdaptiveQuality.luau — dynamic graphics scaling for weak phones.

	Pure module: no game services, no Instances. The client feeds it
	frame times (RenderStepped delta or PerfMonitor samples) and
	applies the settings it returns; tests drive it with fake frames.

		local quality = AdaptiveQuality.New({
			StartTier = "Mid", -- from device class / PerfBudget tier
			OnApply = function(tier, settings)
				-- particle rate scale, shadow toggle, VFX cap, ...
			end,
		})
		RunService.RenderStepped:Connect(function(dt)
			quality:Observe(dt * 1000)
		end)

	Trust/honesty model:
	- Graphics scale; gameplay NEVER does. Hitboxes, cooldowns,
	  view distance for gameplay-relevant objects and network rates
	  are identical on every tier — a low-end phone is a rendering
	  problem, not a fairness lever.
	- Hysteresis both ways: downgrade after 2 consecutive bad
	  windows (fast relief), upgrade only after 6 consecutive good
	  windows AND a cooldown since the last change. Without this the
	  scaler oscillates every fight and looks broken.
	- The user's manual setting wins forever: SetOverride(tier)
	  locks adaptation until cleared. Fighting a player who chose
	  "High" on their hot phone is how settings screens get hated.
	- Frame samples are sanitized (NaN/inf/tab-out spikes ignored)
	  and judged by p95 of a window, not average: averages hide the
	  hitches players actually feel. Pair with PerfBudget: the tier
	  this settles on is the tier whose budget you must pass.
	- Thermal reality: a phone that starts High and throttles at
	  minute 10 will walk down tiers mid-session. That is correct
	  behavior; log tier changes in analytics instead of hiding them.
]]

export type TierName = "Low" | "Mid" | "High" | "Ultra"

export type Settings = {
	ParticleScale: number, -- multiplier on emitter Rate / burst counts
	VfxCap: number, -- max simultaneous cosmetic effects
	Shadows: boolean,
	TextureQuality: string, -- label for your texture-swap system
	UiEffects: boolean, -- panel tweens / blur; off = instant, still clear
	StreamingRadius: number, -- studs, cosmetic streaming only
}

export type Options = {
	StartTier: TierName?,
	TargetP95Ms: number?, -- default 33 (30fps floor); 16.7 for 60fps games
	WindowFrames: number?, -- default 120
	OnApply: ((tier: TierName, settings: Settings) -> ())?,
	Now: (() -> number)?, -- default os.clock; inject for tests
}

local TIERS: { TierName } = { "Low", "Mid", "High", "Ultra" }

local SETTINGS: { [TierName]: Settings } = {
	Low = {
		ParticleScale = 0.3,
		VfxCap = 12,
		Shadows = false,
		TextureQuality = "Low",
		UiEffects = false,
		StreamingRadius = 256,
	},
	Mid = {
		ParticleScale = 0.6,
		VfxCap = 32,
		Shadows = true,
		TextureQuality = "Medium",
		UiEffects = true,
		StreamingRadius = 384,
	},
	High = {
		ParticleScale = 1,
		VfxCap = 64,
		Shadows = true,
		TextureQuality = "High",
		UiEffects = true,
		StreamingRadius = 512,
	},
	Ultra = {
		ParticleScale = 1.5,
		VfxCap = 128,
		Shadows = true,
		TextureQuality = "High",
		UiEffects = true,
		StreamingRadius = 768,
	},
}

local BAD_WINDOWS_TO_DOWNGRADE = 2
local GOOD_WINDOWS_TO_UPGRADE = 6
local CHANGE_COOLDOWN_SECONDS = 20

local AdaptiveQuality = {}
AdaptiveQuality.__index = AdaptiveQuality
AdaptiveQuality.Settings = SETTINGS

export type Controller = typeof(setmetatable(
	{} :: {
		_tierIndex: number,
		_targetP95Ms: number,
		_windowFrames: number,
		_samples: { number },
		_badWindows: number,
		_goodWindows: number,
		_lastChangeAt: number,
		_override: TierName?,
		_onApply: ((tier: TierName, settings: Settings) -> ())?,
		_now: () -> number,
		_destroyed: boolean,
	},
	AdaptiveQuality
))

local function tierIndex(tier: TierName): number
	for index, name in TIERS do
		if name == tier then
			return index
		end
	end
	return 2
end

function AdaptiveQuality.New(options: Options?): Controller
	local opts: Options = options or {}
	local self = setmetatable({
		_tierIndex = tierIndex(opts.StartTier or "Mid"),
		_targetP95Ms = opts.TargetP95Ms or 33,
		_windowFrames = math.clamp(opts.WindowFrames or 120, 30, 600),
		_samples = {},
		_badWindows = 0,
		_goodWindows = 0,
		_lastChangeAt = 0,
		_override = nil,
		_onApply = opts.OnApply,
		_now = opts.Now or os.clock,
		_destroyed = false,
	}, AdaptiveQuality)
	self:_apply()
	return self
end

function AdaptiveQuality._apply(self: Controller)
	if self._onApply then
		local tier = TIERS[self._tierIndex]
		self._onApply(tier, SETTINGS[tier])
	end
end

function AdaptiveQuality.Tier(self: Controller): TierName
	return TIERS[self._tierIndex]
end

function AdaptiveQuality.GetSettings(self: Controller): Settings
	return SETTINGS[TIERS[self._tierIndex]]
end

-- Manual user choice locks adaptation. Pass nil to resume auto.
function AdaptiveQuality.SetOverride(self: Controller, tier: TierName?)
	self._override = tier
	if tier then
		self._tierIndex = tierIndex(tier)
		self._lastChangeAt = self._now()
		self:_apply()
	end
end

local function percentile95(samples: { number }): number
	local sorted = table.clone(samples)
	table.sort(sorted)
	local index = math.clamp(math.ceil(#sorted * 0.95), 1, #sorted)
	return sorted[index]
end

-- Feed one frame time in milliseconds. Evaluation happens per
-- window; per-frame work is one table insert (no allocation churn
-- beyond the bounded sample buffer, reused across windows).
function AdaptiveQuality.Observe(self: Controller, frameMs: number)
	if self._destroyed or self._override then
		return
	end
	if frameMs ~= frameMs or frameMs == math.huge or frameMs <= 0 or frameMs > 1000 then
		return -- NaN/inf/tab-out spike: not a rendering signal
	end
	table.insert(self._samples, frameMs)
	if #self._samples < self._windowFrames then
		return
	end
	local p95 = percentile95(self._samples)
	table.clear(self._samples)
	-- 15% headroom band: p95 near target is "holding", not a reason
	-- to churn tiers in either direction.
	if p95 > self._targetP95Ms * 1.15 then
		self._badWindows += 1
		self._goodWindows = 0
	elseif p95 < self._targetP95Ms * 0.7 then
		self._goodWindows += 1
		self._badWindows = 0
	else
		self._badWindows = 0
		self._goodWindows = 0
	end
	local t = self._now()
	if self._badWindows >= BAD_WINDOWS_TO_DOWNGRADE and self._tierIndex > 1 then
		self._tierIndex -= 1
		self._badWindows = 0
		self._lastChangeAt = t
		self:_apply()
	elseif
		self._goodWindows >= GOOD_WINDOWS_TO_UPGRADE
		and self._tierIndex < #TIERS
		and t - self._lastChangeAt >= CHANGE_COOLDOWN_SECONDS
	then
		self._tierIndex += 1
		self._goodWindows = 0
		self._lastChangeAt = t
		self:_apply()
	end
end

function AdaptiveQuality.Destroy(self: Controller)
	self._destroyed = true
	table.clear(self._samples)
	self._onApply = nil
end

return AdaptiveQuality
