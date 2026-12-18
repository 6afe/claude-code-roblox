--!strict
--[[
	CombatService.luau — server-authoritative melee/ranged-hit combat.

	Server-only ModuleScript. Place in ServerScriptService/Services/
	(Rojo: src/server/Services/CombatService.luau).

	Setup:
		local CombatService = require(ServerScriptService.Services.CombatService)
		CombatService.Init({
			IsEquipped = function(player, weaponId) return InventoryService.IsEquipped(player, "Weapon", weaponId) end,
			CanDamage = function(attacker, victimHumanoid) return not sameTeam(attacker, victimHumanoid) end, -- optional
			OnHit = function(attacker, victimHumanoid, damage, killed) end, -- optional: XP, quests, kill feed
		})
		CombatService.RegisterWeapon("IronSword", {
			Damage = 18, Range = 7, ArcDegrees = 100, Cooldown = 0.45,
			StaminaCost = 12, MaxTargets = 3, Knockback = 14,
			FalloffStart = 4, FalloffMinMultiplier = 0.6,
		})

	Trust model — the whole point of this module:
	The client sends ONLY (weaponId, swingId). It never sends a target, a
	damage number, a hit position, or "I hit". The server re-derives
	everything: Is the weapon equipped? Off cooldown (server clock)?
	Enough stamina (server state)? Who is actually inside the server-side
	hitbox, in front of the attacker, in range, with line of sight?
	An exploiter firing the remote 100x/second gets rate/cooldown rejections;
	an exploiter claiming 9999 damage has nowhere to put the number.

	Hitbox: a box in front of the attacker's HumanoidRootPart, queried with
	workspace:GetPartBoundsInBox on the server. Characters are deduplicated,
	then each candidate must pass distance + facing-angle + optional
	line-of-sight raycast. This is deliberately not client hit-detection:
	client-reported hits feel snappier but are forgeable; if you later add
	client prediction, keep this server pass as the authority and use the
	client only for animation/sound.

	Known limits (say them out loud, don't discover them in reviews):
	- Server hitboxes lag behind a fast-moving attacker's screen by their
	  ping. Generous Range/Arc + swing windup animation hides most of it.
	- Knockback: character physics is client-owned, so the server sends the
	  victim's client a validated impulse direction to apply. A victim
	  exploiter can ignore it; that only helps them stay in place.
	- NPCs work (any Humanoid), but CanDamage/OnHit receive the Humanoid;
	  map it to your NPC record yourself.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

export type WeaponDef = {
	Damage: number,
	Range: number, -- studs from attacker root to victim root
	ArcDegrees: number, -- total facing cone, e.g. 100 = ±50°
	Cooldown: number, -- seconds between swings, server clock
	StaminaCost: number,
	MaxTargets: number,
	Knockback: number?, -- impulse-ish velocity magnitude, 0/nil = none
	FalloffStart: number?, -- damage falloff begins past this distance
	FalloffMinMultiplier: number?, -- floor multiplier at max range (0..1)
	CritChance: number?, -- 0..1, rolled on the server
	CritMultiplier: number?,
	RequireLineOfSight: boolean?, -- default true: no hitting through walls
}

export type Config = {
	IsEquipped: (player: Player, weaponId: string) -> boolean,
	CanDamage: ((attacker: Player, victim: Humanoid) -> boolean)?,
	OnHit: ((attacker: Player, victim: Humanoid, damage: number, killed: boolean, weaponId: string) -> ())?,
	MaxStamina: number?, -- default 100
	StaminaRegenPerSecond: number?, -- default 18
	StaminaRegenDelay: number?, -- pause after spending, default 0.6s
	InvulnerabilityAfterHit: number?, -- per-victim i-frames, default 0.15s
	CreateRemotes: boolean?, -- default true
}

type PlayerState = {
	lastSwingAt: number,
	stamina: number,
	staminaUpdatedAt: number,
	lastSpendAt: number,
	recentSwingIds: { [string]: number }, -- replay guard: swingId -> time
}

local CombatService = {}

local weapons: { [string]: WeaponDef } = {}
local states: { [Player]: PlayerState } = {}
local victimLastHitAt: { [Humanoid]: number } = {}
local config: Config? = nil
local hitFeedbackRemote: RemoteEvent? = nil
local knockbackRemote: RemoteEvent? = nil
local rng = Random.new()

local function cfg(): Config
	assert(config, "CombatService.Init() must be called first")
	return config :: Config
end

local function getState(player: Player): PlayerState
	local state = states[player]
	if not state then
		state = {
			lastSwingAt = 0,
			stamina = cfg().MaxStamina or 100,
			staminaUpdatedAt = os.clock(),
			lastSpendAt = 0,
			recentSwingIds = {},
		}
		states[player] = state
	end
	return state
end

-- Lazy stamina: computed from timestamps on demand, no per-frame loop,
-- no drift between what the server thinks and what a loop accumulated.
local function currentStamina(state: PlayerState): number
	local now = os.clock()
	local regenDelay = cfg().StaminaRegenDelay or 0.6
	local regenFrom = math.max(state.staminaUpdatedAt, state.lastSpendAt + regenDelay)
	if now > regenFrom then
		local regen = (cfg().StaminaRegenPerSecond or 18) * (now - regenFrom)
		state.stamina = math.min(state.stamina + regen, cfg().MaxStamina or 100)
	end
	state.staminaUpdatedAt = now
	return state.stamina
end

function CombatService.GetStamina(player: Player): number
	return currentStamina(getState(player))
end

function CombatService.RegisterWeapon(weaponId: string, def: WeaponDef)
	assert(type(weaponId) == "string" and #weaponId > 0, "weaponId required")
	assert(def.Damage > 0 and def.Range > 0 and def.Cooldown > 0, "weapon stats must be positive")
	assert(def.ArcDegrees > 0 and def.ArcDegrees <= 360, "ArcDegrees must be 1..360")
	assert(def.MaxTargets >= 1, "MaxTargets must be >= 1")
	weapons[weaponId] = def
end

local function aliveHumanoid(character: Model?): (Humanoid?, BasePart?)
	if not character then
		return nil, nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")
	if not humanoid or humanoid.Health <= 0 or not root or not root:IsA("BasePart") then
		return nil, nil
	end
	return humanoid, root
end

local function hasLineOfSight(from: Vector3, to: Vector3, ignore: { Instance }): boolean
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	local result = workspace:Raycast(from, to - from, params)
	return result == nil -- anything solid between = blocked
end

--[[
	The validation ladder, in order, cheapest first. Every rejection is
	silent to the client (no error oracle for exploiters to probe), but
	returns a reason string for your own logging/tests.
]]
function CombatService.TrySwing(player: Player, weaponId: any, swingId: any): (boolean, string)
	-- 1. Types. Remotes deliver `any`; assume hostile shapes.
	if type(weaponId) ~= "string" or #weaponId > 64 then
		return false, "bad_weapon_id"
	end
	if type(swingId) ~= "string" and type(swingId) ~= "number" then
		return false, "bad_swing_id"
	end
	local weapon = weapons[weaponId]
	if not weapon then
		return false, "unknown_weapon"
	end

	-- 2. Alive and present.
	local attackerHumanoid, attackerRoot = aliveHumanoid(player.Character)
	if not attackerHumanoid or not attackerRoot then
		return false, "attacker_dead"
	end

	-- 3. Ownership: the server decides what is in your hand.
	local equippedOk, equipped = pcall(cfg().IsEquipped, player, weaponId)
	if not equippedOk or equipped ~= true then
		return false, "not_equipped"
	end

	local state = getState(player)
	local now = os.clock()

	-- 4. Replay guard: the same swingId can never swing twice.
	local swingKey = tostring(swingId)
	if state.recentSwingIds[swingKey] then
		return false, "replayed_swing"
	end

	-- 5. Cooldown on the server clock (also caps remote spam per weapon).
	if now - state.lastSwingAt < weapon.Cooldown then
		return false, "cooldown"
	end

	-- 6. Stamina from server state.
	if currentStamina(state) < weapon.StaminaCost then
		return false, "no_stamina"
	end

	-- Commit the swing before hit resolution: whiffing still costs
	-- cooldown + stamina, exactly like a real swing.
	state.lastSwingAt = now
	state.stamina -= weapon.StaminaCost
	state.lastSpendAt = now
	state.recentSwingIds[swingKey] = now
	-- Bound the replay cache.
	local cacheSize = 0
	for id, at in state.recentSwingIds do
		cacheSize += 1
		if now - at > 10 then
			state.recentSwingIds[id] = nil
			cacheSize -= 1
		end
	end
	if cacheSize > 64 then
		table.clear(state.recentSwingIds)
		state.recentSwingIds[swingKey] = now
	end

	-- 7. Server hitbox: box centred half a range in front of the attacker.
	local facing = attackerRoot.CFrame.LookVector
	local boxCFrame = CFrame.lookAt(
		attackerRoot.Position + facing * (weapon.Range / 2),
		attackerRoot.Position + facing * weapon.Range
	)
	local overlap = OverlapParams.new()
	overlap.FilterType = Enum.RaycastFilterType.Exclude
	overlap.FilterDescendantsInstances = { player.Character :: Instance }
	local parts = workspace:GetPartBoundsInBox(
		boxCFrame,
		Vector3.new(weapon.Range, 6, weapon.Range),
		overlap
	)

	-- Deduplicate parts -> candidate humanoids.
	local candidates: { [Humanoid]: BasePart } = {}
	for _, part in parts do
		local model = part:FindFirstAncestorOfClass("Model")
		if model and model ~= player.Character then
			local humanoid, root = aliveHumanoid(model)
			if humanoid and root and humanoid ~= attackerHumanoid then
				candidates[humanoid] = root
			end
		end
	end

	-- 8. Per-victim checks: range, facing angle, i-frames, team rule, LOS.
	local cosHalfArc = math.cos(math.rad(weapon.ArcDegrees / 2))
	local iframes = cfg().InvulnerabilityAfterHit or 0.15
	type Scored = { humanoid: Humanoid, root: BasePart, distance: number }
	local valid: { Scored } = {}
	for humanoid, root in candidates do
		local offset = root.Position - attackerRoot.Position
		local distance = offset.Magnitude
		if distance > weapon.Range + 2 then -- +2: root-to-root vs body size
			continue
		end
		if distance > 0.01 and facing:Dot(offset.Unit) < cosHalfArc then
			continue -- behind or beside the attacker
		end
		if now - (victimLastHitAt[humanoid] or 0) < iframes then
			continue
		end
		local canDamage = cfg().CanDamage
		if canDamage then
			local ok, allowed = pcall(canDamage, player, humanoid)
			if not ok or allowed ~= true then
				continue
			end
		end
		if weapon.RequireLineOfSight ~= false then
			local ignore: { Instance } = { player.Character :: Instance }
			local victimModel = humanoid.Parent
			if victimModel then
				table.insert(ignore, victimModel)
			end
			if not hasLineOfSight(attackerRoot.Position, root.Position, ignore) then
				continue -- wall between: no hit, however good the angle
			end
		end
		table.insert(valid, { humanoid = humanoid, root = root, distance = distance })
	end

	-- Nearest first, capped: MaxTargets is a balance rule, not a suggestion.
	table.sort(valid, function(a, b)
		return a.distance < b.distance
	end)

	local hits = 0
	for i, target in valid do
		if i > weapon.MaxTargets then
			break
		end
		-- Damage falloff by distance, crit rolled server-side.
		local multiplier = 1
		local falloffStart = weapon.FalloffStart
		if falloffStart and target.distance > falloffStart then
			local t = math.clamp((target.distance - falloffStart) / math.max(weapon.Range - falloffStart, 0.01), 0, 1)
			local floorMult = weapon.FalloffMinMultiplier or 0.5
			multiplier = 1 - t * (1 - floorMult)
		end
		local isCrit = weapon.CritChance ~= nil and rng:NextNumber() < (weapon.CritChance :: number)
		if isCrit then
			multiplier *= weapon.CritMultiplier or 1.5
		end
		local damage = math.max(1, math.round(weapon.Damage * multiplier))
		local healthBefore = target.humanoid.Health
		target.humanoid:TakeDamage(damage)
		victimLastHitAt[target.humanoid] = now
		hits += 1
		local killed = healthBefore > 0 and target.humanoid.Health <= 0

		-- Feedback only to the two people involved, never broadcast.
		if hitFeedbackRemote then
			hitFeedbackRemote:FireClient(player, {
				weaponId = weaponId,
				damage = damage,
				crit = isCrit,
				killed = killed,
				position = target.root.Position,
			})
			local victimPlayer = Players:GetPlayerFromCharacter(target.humanoid.Parent)
			if victimPlayer then
				hitFeedbackRemote:FireClient(victimPlayer, {
					weaponId = weaponId,
					damageTaken = damage,
					attackerName = player.Name,
				})
				local knockback = weapon.Knockback or 0
				if knockback > 0 and knockbackRemote and not killed then
					local direction = (target.root.Position - attackerRoot.Position)
					direction = Vector3.new(direction.X, 0, direction.Z)
					if direction.Magnitude > 0.01 then
						knockbackRemote:FireClient(victimPlayer, direction.Unit * knockback + Vector3.yAxis * knockback * 0.35)
					end
				end
			end
		end

		local onHit = cfg().OnHit
		if onHit then
			task.spawn(onHit, player, target.humanoid, damage, killed, weaponId)
		end
	end

	return true, string.format("hits_%d", hits)
end

function CombatService.Init(initConfig: Config)
	assert(not config, "CombatService.Init() called twice")
	assert(type(initConfig.IsEquipped) == "function", "IsEquipped callback required")
	config = initConfig

	if initConfig.CreateRemotes ~= false then
		local remotes = ReplicatedStorage:FindFirstChild("Remotes")
		if not remotes then
			remotes = Instance.new("Folder")
			remotes.Name = "Remotes"
			remotes.Parent = ReplicatedStorage
		end
		local swing = Instance.new("RemoteEvent")
		swing.Name = "CombatSwing" -- client -> server: (weaponId, swingId) ONLY
		swing.Parent = remotes
		swing.OnServerEvent:Connect(function(player: Player, weaponId: any, swingId: any)
			CombatService.TrySwing(player, weaponId, swingId)
		end)
		hitFeedbackRemote = Instance.new("RemoteEvent")
		hitFeedbackRemote.Name = "CombatHitFeedback" -- server -> involved clients
		hitFeedbackRemote.Parent = remotes
		knockbackRemote = Instance.new("RemoteEvent")
		knockbackRemote.Name = "CombatKnockback" -- server -> victim client: Vector3 impulse
		knockbackRemote.Parent = remotes
	end

	Players.PlayerRemoving:Connect(function(player)
		states[player] = nil
	end)
end

return CombatService
