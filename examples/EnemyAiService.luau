--!strict
--[[
	EnemyAiService.luau — server-authoritative enemy AI state machine.

	Server-only ModuleScript. Place in ServerScriptService/Services/.

	Setup:
		EnemyAiService.Init({
			OnMove = function(enemy, destination, speed)
				enemy.Model.Humanoid.WalkSpeed = speed
				enemy.Model.Humanoid:MoveTo(destination)
			end,
			OnAttack = function(enemy, target)
				CombatService.NpcHit(enemy, target) -- damage lives there
			end,
			HasLineOfSight = function(from, to) return raycastClear end,
		})
		EnemyAiService.Register("Goblin1", goblinModel, {
			Home = spawnPosition, AggroRange = 40, LeashRange = 70,
			AttackRange = 5, AttackCooldown = 1.2, MoveSpeed = 12,
			PatrolPoints = { pointA, pointB },
		})

	Trust model:
	- There is NO client verb. Enemies think on the server from
	  server character positions; a client cannot report "the mob
	  hit me" or "the mob should chase that player". Damage is
	  dealt only through OnAttack into your combat service, which
	  re-validates range/angle/cooldown server-side.
	- Target is re-validated every think: still in game, character
	  alive, inside leash. A target who teleports away (or leaves)
	  drops aggro instead of dragging the mob across the map.
	- Performance is a correctness feature on mobile servers:
	  thinks are staggered round-robin (MaxUpdatesPerTick) and
	  distance-LOD'd (near 10 Hz, far 2 Hz, very far 1 Hz), so
	  200 idle mobs cost less than 20 fighting ones. Tick() is
	  public and clock-injected so tests drive time by hand.
	- States: Idle -> Patrol -> Chase -> Attack, Leash -> Return
	  -> Idle. Register/Unregister own cleanup; model destruction
	  unregisters via AncestryChanged.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

export type EnemyDef = {
	Home: Vector3,
	AggroRange: number,
	LeashRange: number,
	AttackRange: number,
	AttackCooldown: number,
	MoveSpeed: number,
	PatrolPoints: { Vector3 }?,
}
export type Enemy = {
	Id: string,
	Model: Model,
	Def: EnemyDef,
	State: string, -- Idle|Patrol|Chase|Attack|Return|Dead
	Target: Player?,
}
export type Config = {
	OnMove: (enemy: Enemy, destination: Vector3, speed: number) -> (),
	OnAttack: (enemy: Enemy, target: Player) -> (),
	HasLineOfSight: ((from: Vector3, to: Vector3) -> boolean)?,
	OnStateChanged: ((enemy: Enemy, from: string, to: string) -> ())?,
	MaxUpdatesPerTick: number?, -- default 24
	Now: (() -> number)?, -- default os.clock; inject for tests
	AutoTick: boolean?, -- default true (Heartbeat)
}

type Record = {
	Enemy: Enemy,
	NextThinkAt: number,
	LastAttackAt: number,
	PatrolIndex: number,
	Connection: RBXScriptConnection?,
}

local EnemyAiService = {}
local config: Config? = nil
local records: { [string]: Record } = {}
local order: { string } = {}
local cursor = 1
local heartbeat: RBXScriptConnection? = nil

local function cfg(): Config
	assert(config, "EnemyAiService.Init() must be called first")
	return config
end

local function now(): number
	local nowFn = cfg().Now
	return if nowFn then nowFn() else os.clock()
end

local function rootOf(model: Model): BasePart?
	local root = model:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		return root
	end
	return nil
end

local function playerPosition(player: Player): Vector3?
	local character = player.Character
	if not character then
		return nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = rootOf(character)
	if not humanoid or humanoid.Health <= 0 or not root then
		return nil
	end
	return root.Position
end

local function setState(record: Record, state: string)
	local enemy = record.Enemy
	if enemy.State ~= state then
		local from = enemy.State
		enemy.State = state
		local callback = cfg().OnStateChanged
		if callback then
			callback(enemy, from, state)
		end
	end
end

local function nearestTarget(position: Vector3, range: number): (Player?, number)
	local best: Player? = nil
	local bestDistance = range
	for _, player in Players:GetPlayers() do
		local targetPos = playerPosition(player)
		if targetPos then
			local distance = (targetPos - position).Magnitude
			if distance < bestDistance then
				local los = cfg().HasLineOfSight
				if not los or los(position, targetPos) then
					best = player
					bestDistance = distance
				end
			end
		end
	end
	return best, bestDistance
end

local function think(record: Record, at: number)
	local enemy = record.Enemy
	local def = enemy.Def
	local root = rootOf(enemy.Model)
	local humanoid = enemy.Model:FindFirstChildOfClass("Humanoid")
	if not root or not humanoid or humanoid.Health <= 0 then
		setState(record, "Dead")
		enemy.Target = nil
		return
	end
	local position = root.Position
	local homeDistance = (position - def.Home).Magnitude
	if enemy.State == "Return" then
		if homeDistance < 3 then
			setState(record, "Idle")
		else
			cfg().OnMove(enemy, def.Home, def.MoveSpeed)
		end
		return
	end
	if homeDistance > def.LeashRange then
		enemy.Target = nil
		setState(record, "Return")
		cfg().OnMove(enemy, def.Home, def.MoveSpeed)
		return
	end
	local target = enemy.Target
	local targetPos = if target then playerPosition(target) else nil
	if target and not targetPos then
		enemy.Target = nil
		target = nil
	end
	if not target then
		local found = nearestTarget(position, def.AggroRange)
		if found then
			enemy.Target = found
			target = found
			targetPos = playerPosition(found)
		end
	end
	if target and targetPos then
		local distance = (targetPos - position).Magnitude
		if distance <= def.AttackRange then
			setState(record, "Attack")
			if at - record.LastAttackAt >= def.AttackCooldown then
				record.LastAttackAt = at
				cfg().OnAttack(enemy, target)
			end
		else
			setState(record, "Chase")
			cfg().OnMove(enemy, targetPos, def.MoveSpeed)
		end
		return
	end
	local patrol = def.PatrolPoints
	if patrol and #patrol > 0 then
		setState(record, "Patrol")
		local destination = patrol[record.PatrolIndex]
		if (destination - position).Magnitude < 3 then
			record.PatrolIndex = (record.PatrolIndex % #patrol) + 1
			destination = patrol[record.PatrolIndex]
		end
		cfg().OnMove(enemy, destination, def.MoveSpeed * 0.5)
	else
		setState(record, "Idle")
	end
end

function EnemyAiService.Register(id: string, model: Model, def: EnemyDef): Enemy
	assert(records[id] == nil, "enemy id already registered: " .. id)
	assert(def.LeashRange > def.AggroRange, "LeashRange must exceed AggroRange")
	local enemy: Enemy = { Id = id, Model = model, Def = def,
		State = "Idle", Target = nil }
	local record: Record = { Enemy = enemy, NextThinkAt = 0,
		LastAttackAt = 0, PatrolIndex = 1, Connection = nil }
	record.Connection = model.AncestryChanged:Connect(function(_, parent)
		if parent == nil then
			EnemyAiService.Unregister(id)
		end
	end)
	records[id] = record
	table.insert(order, id)
	return enemy
end

function EnemyAiService.Unregister(id: string)
	local record = records[id]
	if not record then
		return
	end
	if record.Connection then
		record.Connection:Disconnect()
	end
	records[id] = nil
	local index = table.find(order, id)
	if index then
		table.remove(order, index)
	end
end

function EnemyAiService.ForceAggro(id: string, player: Player)
	-- Server gameplay only (e.g. player damaged the mob): still
	-- re-validated next think, so a stale call cannot pin aggro.
	local record = records[id]
	if record and record.Enemy.State ~= "Dead" then
		record.Enemy.Target = player
	end
end

function EnemyAiService.Tick()
	local at = now()
	local budget = cfg().MaxUpdatesPerTick or 24
	local visited = 0
	local updates = 0
	while visited < #order and updates < budget do
		if cursor > #order then
			cursor = 1
		end
		local id = order[cursor]
		cursor += 1
		visited += 1
		local record = records[id]
		if record and at >= record.NextThinkAt then
			updates += 1
			think(record, at)
			local root = rootOf(record.Enemy.Model)
			local nearest = math.huge
			if root then
				local _, distance = nearestTarget(root.Position, 200)
				nearest = distance
			end
			-- Distance LOD: fighting mobs think fast, distant
			-- mobs barely think. This is the mobile budget.
			record.NextThinkAt = at + if nearest <= 60 then 0.1
				elseif nearest <= 140 then 0.5 else 1
		end
	end
end

function EnemyAiService.Init(initConfig: Config)
	assert(config == nil, "EnemyAiService.Init called twice")
	config = initConfig
	Players.PlayerRemoving:Connect(function(player)
		for _, record in records do
			if record.Enemy.Target == player then
				record.Enemy.Target = nil
			end
		end
	end)
	if initConfig.AutoTick ~= false then
		heartbeat = RunService.Heartbeat:Connect(function()
			EnemyAiService.Tick()
		end)
	end
end

return EnemyAiService
