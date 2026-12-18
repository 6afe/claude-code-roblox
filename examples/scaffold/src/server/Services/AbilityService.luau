--!strict
--[[
	AbilityService.luau — server-authoritative abilities + energy.

	Server-only ModuleScript. Place in ServerScriptService/Services/
	(Rojo: src/server/Services/AbilityService.luau). This is the missing
	server half of AbilityHotbarUi: the hotbar renders cooldowns, this
	service owns them.

	Setup (from the scaffold bootstrap):
		AbilityService.Init({
			GetLevel = function(player) return profile.Data.Level end,
			CanDamage = function(attacker, victimHumanoid) return not sameTeam(...) end,
			OnHit = function(attacker, victimHumanoid, damage, killed, abilityId) end,
		})
		AbilityService.RegisterAbility("Dash", { Kind = "Dash", Cooldown = 3, EnergyCost = 20, Power = 55, UnlockLevel = 1 })

	Trust model: the client sends ONLY an abilityId string. Cooldown
	(server clock), energy (server state, lazy regen from timestamps —
	no per-frame loop), unlock level, alive state and target geometry
	are all re-derived here. Every activation attempt, accepted or
	rejected, replies on AbilityState with the authoritative remaining
	cooldown and energy, so the hotbar display re-syncs itself and an
	exploiter spamming the remote learns nothing but "no".

	Effects (all server-resolved):
	- Dash: impulse direction is the character's server-side facing.
	  Character physics is client-owned, so the impulse is sent to the
	  owner's client to apply (same pattern as CombatService knockback).
	  Ignoring it only hurts the ignorer; forging a direction is
	  impossible because the client never sends one.
	- Heal: humanoid.Health raised server-side, capped at MaxHealth.
	  Refused at full health so energy/cooldown are not wasted.
	- Nova: radius query around the server-side root position,
	  deduplicated humanoids, CanDamage team rule, target cap, flat
	  server damage. No client position/target/damage anywhere.

	Energy vs CombatService stamina: stamina gates swings (short-term),
	energy gates abilities (long-term). Two resources, two owners,
	neither replicated as a stream — the client derives display regen
	from the last AbilityState value.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

export type AbilityDef = {
	Kind: string, -- "Dash" | "Heal" | "Nova"
	Cooldown: number, -- seconds, server clock
	EnergyCost: number,
	Power: number, -- dash impulse | heal amount | nova damage
	Radius: number?, -- Nova only, studs
	MaxTargets: number?, -- Nova only
	UnlockLevel: number?,
}

export type Config = {
	GetLevel: ((player: Player) -> number)?, -- default: everything unlocked
	CanDamage: ((attacker: Player, victim: Humanoid) -> boolean)?,
	OnHit: ((attacker: Player, victim: Humanoid, damage: number, killed: boolean, abilityId: string) -> ())?,
	MaxEnergy: number?, -- default 100
	EnergyRegenPerSecond: number?, -- default 10
	CreateRemotes: boolean?, -- default true
}

type PlayerState = {
	energy: number,
	energyUpdatedAt: number,
	cooldownEndsAt: { [string]: number },
	lastRequestAt: number,
	requestBurst: number,
}

local AbilityService = {}

local abilities: { [string]: AbilityDef } = {}
local states: { [Player]: PlayerState } = {}
local config: Config? = nil
local stateRemote: RemoteEvent? = nil
local impulseRemote: RemoteEvent? = nil

local function cfg(): Config
	assert(config, "AbilityService.Init() must be called first")
	return config :: Config
end

local function maxEnergy(): number
	return cfg().MaxEnergy or 100
end

local function getState(player: Player): PlayerState
	local state = states[player]
	if not state then
		state = {
			energy = maxEnergy(),
			energyUpdatedAt = os.clock(),
			cooldownEndsAt = {},
			lastRequestAt = 0,
			requestBurst = 0,
		}
		states[player] = state
	end
	return state
end

-- Lazy energy: computed from timestamps on demand. No Heartbeat loop,
-- no drift, zero cost for idle players (see roblox-performance).
local function currentEnergy(state: PlayerState): number
	local now = os.clock()
	local regen = (cfg().EnergyRegenPerSecond or 10) * (now - state.energyUpdatedAt)
	state.energy = math.min(state.energy + regen, maxEnergy())
	state.energyUpdatedAt = now
	return state.energy
end

function AbilityService.GetEnergy(player: Player): (number, number)
	return currentEnergy(getState(player)), maxEnergy()
end

-- Kill rewards / potions. Server callers only; clamped, then pushed to
-- the owner so the HUD bar jumps immediately instead of on next cast.
function AbilityService.GrantEnergy(player: Player, amount: number)
	local state = getState(player)
	state.energy = math.clamp(currentEnergy(state) + amount, 0, maxEnergy())
	if stateRemote and player.Parent == Players then
		stateRemote:FireClient(player, {
			Energy = state.energy,
			MaxEnergy = maxEnergy(),
		})
	end
end

function AbilityService.RegisterAbility(abilityId: string, def: AbilityDef)
	assert(type(abilityId) == "string" and #abilityId > 0, "abilityId required")
	assert(def.Kind == "Dash" or def.Kind == "Heal" or def.Kind == "Nova", "unknown ability Kind: " .. tostring(def.Kind))
	assert(def.Cooldown > 0 and def.EnergyCost >= 0 and def.Power > 0, "ability numbers must be positive")
	if def.Kind == "Nova" then
		assert((def.Radius or 0) > 0, "Nova requires Radius")
	end
	abilities[abilityId] = def
end

local function reply(player: Player, abilityId: string, ok: boolean, reason: string, state: PlayerState, def: AbilityDef?)
	if not stateRemote then
		return
	end
	local endsAt = state.cooldownEndsAt[abilityId] or 0
	stateRemote:FireClient(player, {
		AbilityId = abilityId,
		Ok = ok,
		Reason = reason,
		CooldownRemaining = math.max(0, endsAt - os.clock()),
		CooldownTotal = if def then def.Cooldown else 0,
		Energy = currentEnergy(state),
		MaxEnergy = maxEnergy(),
	})
end

local function aliveRoot(player: Player): (Model?, Humanoid?, BasePart?)
	local character = player.Character
	if not character then
		return nil, nil, nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")
	if not humanoid or humanoid.Health <= 0 or not root or not root:IsA("BasePart") then
		return nil, nil, nil
	end
	return character, humanoid, root
end

-- The validation ladder: type -> rate -> known -> unlocked -> alive ->
-- cooldown -> energy -> commit (spend + start cooldown) -> effect.
-- Commit happens BEFORE the effect so a whiffed Nova still costs.
function AbilityService.TryActivate(player: Player, abilityId: any): (boolean, string)
	if type(abilityId) ~= "string" or #abilityId > 64 then
		return false, "bad_ability"
	end
	local state = getState(player)
	local now = os.clock()
	if now - state.lastRequestAt > 1 then
		state.requestBurst = 0
		state.lastRequestAt = now
	end
	state.requestBurst += 1
	if state.requestBurst > 10 then
		return false, "rate_limited" -- silent: no reply, no oracle
	end

	local def = abilities[abilityId]
	if not def then
		reply(player, abilityId, false, "unknown_ability", state, nil)
		return false, "unknown_ability"
	end
	local getLevel = cfg().GetLevel
	if getLevel and def.UnlockLevel and getLevel(player) < def.UnlockLevel then
		reply(player, abilityId, false, "locked", state, def)
		return false, "locked"
	end
	local character, humanoid, root = aliveRoot(player)
	if not character or not humanoid or not root then
		reply(player, abilityId, false, "not_alive", state, def)
		return false, "not_alive"
	end
	if (state.cooldownEndsAt[abilityId] or 0) > now then
		reply(player, abilityId, false, "on_cooldown", state, def)
		return false, "on_cooldown"
	end
	if currentEnergy(state) < def.EnergyCost then
		reply(player, abilityId, false, "not_enough_energy", state, def)
		return false, "not_enough_energy"
	end
	if def.Kind == "Heal" and humanoid.Health >= humanoid.MaxHealth then
		reply(player, abilityId, false, "full_health", state, def)
		return false, "full_health"
	end

	-- Commit.
	state.energy -= def.EnergyCost
	state.cooldownEndsAt[abilityId] = now + def.Cooldown

	if def.Kind == "Dash" then
		local look = root.CFrame.LookVector
		local flat = Vector3.new(look.X, 0, look.Z)
		if flat.Magnitude > 0.01 and impulseRemote then
			impulseRemote:FireClient(player, flat.Unit * def.Power + Vector3.yAxis * def.Power * 0.18)
		end
	elseif def.Kind == "Heal" then
		humanoid.Health = math.min(humanoid.MaxHealth, humanoid.Health + def.Power)
	elseif def.Kind == "Nova" then
		local params = OverlapParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = { character }
		local parts = workspace:GetPartBoundsInRadius(root.Position, def.Radius or 10, params)
		local seen: { [Humanoid]: boolean } = {}
		local hits = 0
		local maxTargets = def.MaxTargets or 6
		for _, part in parts do
			if hits >= maxTargets then
				break
			end
			local model = part:FindFirstAncestorOfClass("Model")
			local victim = if model then model:FindFirstChildOfClass("Humanoid") else nil
			if victim and victim.Health > 0 and not seen[victim] then
				seen[victim] = true
				local canDamage = cfg().CanDamage
				if not canDamage or canDamage(player, victim) then
					local healthBefore = victim.Health
					victim:TakeDamage(def.Power)
					hits += 1
					local onHit = cfg().OnHit
					if onHit then
						task.spawn(onHit, player, victim, def.Power, healthBefore > 0 and victim.Health <= 0, abilityId)
					end
				end
			end
		end
	end

	reply(player, abilityId, true, "ok", state, def)
	return true, "ok"
end

function AbilityService.Init(initConfig: Config)
	assert(not config, "AbilityService.Init() called twice")
	config = initConfig

	if initConfig.CreateRemotes ~= false then
		local remotes = ReplicatedStorage:FindFirstChild("Remotes")
		if not remotes then
			remotes = Instance.new("Folder")
			remotes.Name = "Remotes"
			remotes.Parent = ReplicatedStorage
		end
		local activate = Instance.new("RemoteEvent")
		activate.Name = "AbilityActivate" -- client -> server: (abilityId) ONLY
		activate.Parent = remotes
		activate.OnServerEvent:Connect(function(player: Player, abilityId: any)
			AbilityService.TryActivate(player, abilityId)
		end)
		stateRemote = Instance.new("RemoteEvent")
		stateRemote.Name = "AbilityState" -- server -> owner: cooldown/energy truth
		stateRemote.Parent = remotes
		impulseRemote = Instance.new("RemoteEvent")
		impulseRemote.Name = "AbilityImpulse" -- server -> owner: Vector3 dash impulse
		impulseRemote.Parent = remotes
	end

	Players.PlayerRemoving:Connect(function(player)
		states[player] = nil
	end)
end

return AbilityService
