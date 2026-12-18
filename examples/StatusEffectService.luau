--!strict
--[[
	StatusEffectService.luau — server-authoritative buffs / debuffs.

	Server-only ModuleScript. Place in ServerScriptService/Services/.

	Setup:
		StatusEffectService.Init({
			OnTick = function(player, effectId, stacks, magnitude)
				-- DoT/HoT lands HERE, server-side (CombatService damage).
			end,
			OnChanged = function(player) end, -- optional
		})
		StatusEffectService.RegisterEffect("Burn", {
			Kind = "Debuff", Duration = 4, MaxStacks = 3,
			StackMode = "Stack", TickInterval = 1, Magnitude = 6,
			DispelType = "Fire",
		})
		-- from server gameplay code ONLY (ability hit, potion, zone):
		StatusEffectService.Apply(target, "Burn", attacker)

	Trust model:
	- There is NO client verb. The client cannot apply, extend, cleanse
	  or even claim an effect; it only renders StatusSync snapshots.
	  A client-reported "my buff expired / my debuff is cleansed" is
	  exactly how speed/damage exploits dress up as UI code.
	- Definitions (duration, magnitude, stacks) are server registry
	  data. Apply() takes an effectId, never a magnitude/duration from
	  a remote; the optional scale is clamped to [0.5, 2] so one bad
	  caller cannot mint a 100x buff.
	- Stacking is explicit per effect: "Refresh" (duration reset, one
	  stack), "Stack" (add a stack to MaxStacks, duration refresh),
	  "ReplaceStronger" (keep the larger magnitude, refresh only if
	  the new application is at least as strong). Silent default
	  stacking is how DoTs delete bosses.
	- GetModifier() sums Magnitude * stacks per stat and clamps to a
	  server cap, so ten stacked speed buffs cannot outrun the
	  anti-exploit speed cap by design.
	- Tick/expiry run off an injected clock (Now) and Tick() is public:
	  tests drive time by hand; production uses the Heartbeat loop.
	- Death does not auto-clear (some games keep curses through
	  respawn): call Clear(player, "Death") from your death handler,
	  or set ClearOnDeath = true and the service hooks Humanoid.Died.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

export type EffectDef = {
	Kind: string, -- "Buff" | "Debuff"
	Duration: number, -- seconds, > 0
	MaxStacks: number?, -- default 1, capped at 10
	StackMode: string?, -- "Refresh" (default) | "Stack" | "ReplaceStronger"
	TickInterval: number?, -- seconds; nil = no ticks
	Magnitude: number?, -- per-stack value for OnTick / GetModifier
	Stat: string?, -- stat GetModifier sums into, e.g. "Speed", "Damage"
	DispelType: string?, -- "Fire" | "Poison" | "Curse" | ... for Cleanse
}

export type Config = {
	OnTick: ((player: Player, effectId: string, stacks: number, magnitude: number) -> ())?,
	OnChanged: ((player: Player) -> ())?,
	Now: (() -> number)?, -- default os.clock; inject for tests
	ModifierCaps: { [string]: number }?, -- per-stat absolute cap
	ClearOnDeath: boolean?,
	CreateRemotes: boolean?, -- default true
}

type Active = {
	EffectId: string,
	Stacks: number,
	Scale: number,
	ExpiresAt: number,
	NextTickAt: number?,
	SourceUserId: number?,
}

local MAX_EFFECTS_PER_PLAYER = 24
local MAX_STACKS = 10

local StatusEffectService = {}
local config: Config? = nil
local registry: { [string]: EffectDef } = {}
local active: { [Player]: { [string]: Active } } = {}
local immunities: { [Player]: { [string]: number } } = {} -- dispelType -> until
local syncRemote: RemoteEvent? = nil
local heartbeat: RBXScriptConnection? = nil

local function cfg(): Config
	assert(config, "StatusEffectService.Init() must be called first")
	return config
end

local function now(): number
	local nowFn = cfg().Now
	return if nowFn then nowFn() else os.clock()
end

local function snapshot(player: Player): { { [string]: any } }
	local out: { { [string]: any } } = {}
	local t = now()
	for effectId, entry in active[player] or {} do
		local def = registry[effectId]
		if def then
			table.insert(out, {
				EffectId = effectId,
				Kind = def.Kind,
				Stacks = entry.Stacks,
				Remaining = math.max(0, entry.ExpiresAt - t),
				Duration = def.Duration,
			})
		end
	end
	table.sort(out, function(a, b)
		return a.EffectId < b.EffectId
	end)
	return out
end

local function sync(player: Player)
	if syncRemote then
		syncRemote:FireClient(player, snapshot(player))
	end
	local onChanged = cfg().OnChanged
	if onChanged then
		onChanged(player)
	end
end

function StatusEffectService.RegisterEffect(effectId: string, def: EffectDef)
	assert(type(effectId) == "string" and effectId ~= "", "effectId must be a non-empty string")
	assert(def.Kind == "Buff" or def.Kind == "Debuff", "Kind must be Buff or Debuff")
	assert(def.Duration > 0 and def.Duration <= 3600, "Duration must be in (0, 3600]")
	local mode = def.StackMode or "Refresh"
	assert(
		mode == "Refresh" or mode == "Stack" or mode == "ReplaceStronger",
		"StackMode must be Refresh, Stack or ReplaceStronger"
	)
	registry[effectId] = def
end

-- Server gameplay only. Returns false when immune / unknown / capped.
function StatusEffectService.Apply(
	player: Player,
	effectId: string,
	source: Player?,
	scale: number?
): boolean
	local def = registry[effectId]
	if not def then
		return false
	end
	local t = now()
	if def.DispelType then
		local untilTime = (immunities[player] or {})[def.DispelType]
		if untilTime and untilTime > t then
			return false
		end
	end
	local clampedScale = math.clamp(scale or 1, 0.5, 2)
	local mine = active[player]
	if not mine then
		mine = {}
		active[player] = mine
	end
	local existing = mine[effectId]
	if not existing then
		local count = 0
		for _ in mine do
			count += 1
		end
		if count >= MAX_EFFECTS_PER_PLAYER then
			return false
		end
		mine[effectId] = {
			EffectId = effectId,
			Stacks = 1,
			Scale = clampedScale,
			ExpiresAt = t + def.Duration,
			NextTickAt = if def.TickInterval then t + def.TickInterval else nil,
			SourceUserId = if source then source.UserId else nil,
		}
	else
		local mode = def.StackMode or "Refresh"
		if mode == "Stack" then
			existing.Stacks = math.min(existing.Stacks + 1, math.min(def.MaxStacks or 1, MAX_STACKS))
			existing.Scale = math.max(existing.Scale, clampedScale)
			existing.ExpiresAt = t + def.Duration
		elseif mode == "ReplaceStronger" then
			if clampedScale < existing.Scale then
				return false -- weaker application does not refresh a stronger one
			end
			existing.Scale = clampedScale
			existing.ExpiresAt = t + def.Duration
		else -- Refresh
			existing.Scale = clampedScale
			existing.ExpiresAt = t + def.Duration
		end
		if source then
			existing.SourceUserId = source.UserId
		end
	end
	sync(player)
	return true
end

function StatusEffectService.Remove(player: Player, effectId: string): boolean
	local mine = active[player]
	if not mine or not mine[effectId] then
		return false
	end
	mine[effectId] = nil
	sync(player)
	return true
end

-- Remove every effect of a dispel type (or all debuffs when nil).
-- Returns how many were removed; grant immunity separately if wanted.
function StatusEffectService.Cleanse(player: Player, dispelType: string?): number
	local mine = active[player]
	if not mine then
		return 0
	end
	local removed = 0
	for effectId in mine do
		local def = registry[effectId]
		local matches = if dispelType
			then def ~= nil and def.DispelType == dispelType
			else def ~= nil and def.Kind == "Debuff"
		if matches then
			mine[effectId] = nil
			removed += 1
		end
	end
	if removed > 0 then
		sync(player)
	end
	return removed
end

function StatusEffectService.GrantImmunity(player: Player, dispelType: string, seconds: number)
	local mine = immunities[player]
	if not mine then
		mine = {}
		immunities[player] = mine
	end
	mine[dispelType] = now() + math.clamp(seconds, 0, 60)
end

function StatusEffectService.Has(player: Player, effectId: string): boolean
	local entry = (active[player] or {})[effectId]
	return entry ~= nil and entry.ExpiresAt > now()
end

function StatusEffectService.Stacks(player: Player, effectId: string): number
	local entry = (active[player] or {})[effectId]
	if entry and entry.ExpiresAt > now() then
		return entry.Stacks
	end
	return 0
end

-- Sum of Magnitude * stacks * scale for one stat, clamped to the
-- server cap (default 100). Combat/movement read modifiers from
-- here, never from a client-reported buff list.
function StatusEffectService.GetModifier(player: Player, stat: string): number
	local total = 0
	local t = now()
	for effectId, entry in active[player] or {} do
		local def = registry[effectId]
		if def and def.Stat == stat and entry.ExpiresAt > t then
			total += (def.Magnitude or 0) * entry.Stacks * entry.Scale
		end
	end
	local caps = cfg().ModifierCaps
	local cap = if caps and caps[stat] then caps[stat] else 100
	return math.clamp(total, -cap, cap)
end

function StatusEffectService.Clear(player: Player, _reason: string?)
	if active[player] then
		active[player] = {}
		sync(player)
	end
end

-- Advance ticks and expiry. Public so tests drive time by hand and
-- production can tick at its own cadence instead of every frame.
function StatusEffectService.Tick()
	local t = now()
	local onTick = cfg().OnTick
	for player, mine in active do
		local changed = false
		for effectId, entry in mine do
			local def = registry[effectId]
			if not def or entry.ExpiresAt <= t then
				mine[effectId] = nil
				changed = true
			elseif entry.NextTickAt and def.TickInterval and t >= entry.NextTickAt then
				-- Catch up at most 3 ticks: a long server hitch must not
				-- burst 30 DoT ticks into one frame and delete the player.
				local due = math.min(3, math.floor((t - entry.NextTickAt) / def.TickInterval) + 1)
				entry.NextTickAt += due * def.TickInterval
				if onTick then
					for _ = 1, due do
						onTick(player, effectId, entry.Stacks, (def.Magnitude or 0) * entry.Scale)
					end
				end
			end
		end
		if changed then
			sync(player)
		end
	end
end

function StatusEffectService.Init(newConfig: Config)
	assert(not config, "StatusEffectService.Init() called twice")
	config = newConfig
	if newConfig.CreateRemotes ~= false then
		local folder = ReplicatedStorage:FindFirstChild("Remotes")
		if not folder then
			folder = Instance.new("Folder")
			folder.Name = "Remotes"
			folder.Parent = ReplicatedStorage
		end
		local remote = Instance.new("RemoteEvent")
		remote.Name = "StatusSync"
		remote.Parent = folder
		syncRemote = remote
	end
	local accumulator = 0
	heartbeat = RunService.Heartbeat:Connect(function(dt)
		accumulator += dt
		if accumulator >= 0.1 then -- 10 Hz is plenty for buffs; per-frame is waste
			accumulator = 0
			StatusEffectService.Tick()
		end
	end)
	if newConfig.ClearOnDeath then
		local function hook(player: Player)
			player.CharacterAdded:Connect(function(character)
				local humanoid = character:WaitForChild("Humanoid", 5) :: Humanoid?
				if humanoid then
					humanoid.Died:Connect(function()
						StatusEffectService.Clear(player, "Death")
					end)
				end
			end)
		end
		for _, player in Players:GetPlayers() do
			hook(player)
		end
		Players.PlayerAdded:Connect(hook)
	end
	Players.PlayerRemoving:Connect(function(player)
		active[player] = nil
		immunities[player] = nil
	end)
end

function StatusEffectService.Destroy()
	if heartbeat then
		heartbeat:Disconnect()
		heartbeat = nil
	end
end

return StatusEffectService
