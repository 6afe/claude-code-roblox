--!strict
--[[
	CustomMovement.luau — dash, double jump, wall-run, grapple from
	vector math. No movement kit, no free model: every ability is a
	velocity formula plus a small state machine, and every feel number
	lives in the config table so "snappier / floatier / faster-paced"
	is a config edit, not a rewrite.

	Client-side (StarterPlayerScripts / a controller module). The client
	simulates its own character for responsiveness; the SERVER must still
	validate plausibility (position/speed deltas, dash cooldown) — see
	the roblox-security skill. Never trust the client just because the
	movement code is yours.

	Usage:
		local CustomMovement = require(...)
		local movement = CustomMovement.new(humanoid, rootPart, character)
		-- input layer calls: movement:Dash(moveDirection)
		--                    movement:TryJump()
		--                    movement:FireGrapple(cameraLookDirection)
		--                    movement:ReleaseGrapple()
		RunService.Heartbeat:Connect(function(dt) movement:Update(dt) end)
		-- on character removal: movement:Destroy()
]]

export type Config = {
	dashDistance: number, -- studs; speed is derived = distance / duration
	dashDuration: number, -- seconds; shorter = snappier, harsher
	dashCooldown: number,
	dashCharges: number,
	airJumps: number, -- extra jumps before landing (1 = double jump)
	jumpVelocity: number, -- studs/s upward impulse for air jumps
	coyoteTime: number, -- grace window to jump after leaving ground
	jumpBufferTime: number, -- early jump presses still count
	wallRunTime: number, -- max seconds per wall-run
	wallCheckDistance: number, -- studs sideways to detect a wall
	wallRunGravityScale: number, -- 0 = no fall while wall-running
	grappleRange: number,
	grappleReelSpeed: number, -- studs/s the rope shortens while held
	grappleCooldown: number,
}

local CustomMovement = {}
CustomMovement.__index = CustomMovement

CustomMovement.defaultConfig = table.freeze({
	dashDistance = 28,
	dashDuration = 0.18,
	dashCooldown = 2.5,
	dashCharges = 1,
	airJumps = 1,
	jumpVelocity = 50,
	coyoteTime = 0.1,
	jumpBufferTime = 0.15,
	wallRunTime = 1.6,
	wallCheckDistance = 2.5,
	wallRunGravityScale = 0.15,
	grappleRange = 90,
	grappleReelSpeed = 22,
	grappleCooldown = 1.0,
}) :: Config

export type Movement = typeof(setmetatable(
	{} :: {
		humanoid: Humanoid,
		root: BasePart,
		config: Config,
		rayParams: RaycastParams,
		airJumpsLeft: number,
		dashChargesLeft: number,
		lastDashAt: number,
		lastGroundedAt: number,
		jumpBufferedAt: number,
		wallRunEndsAt: number,
		wallNormal: Vector3?,
		grappleAnchor: Vector3?,
		ropeLength: number,
		lastGrappleAt: number,
		connections: { RBXScriptConnection },
	},
	CustomMovement
))

function CustomMovement.new(humanoid: Humanoid, root: BasePart, character: Model, config: Config?): Movement
	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	rayParams.FilterDescendantsInstances = { character }

	local self: Movement = setmetatable({
		humanoid = humanoid,
		root = root,
		config = config or CustomMovement.defaultConfig,
		rayParams = rayParams,
		airJumpsLeft = 0,
		dashChargesLeft = 0,
		lastDashAt = -math.huge,
		lastGroundedAt = -math.huge,
		jumpBufferedAt = -math.huge,
		wallRunEndsAt = -math.huge,
		wallNormal = nil,
		grappleAnchor = nil,
		ropeLength = 0,
		lastGrappleAt = -math.huge,
		connections = {},
	}, CustomMovement)
	self.airJumpsLeft = self.config.airJumps
	self.dashChargesLeft = self.config.dashCharges

	-- Landing refills air resources. FloorMaterial is the cheap,
	-- reliable grounded signal; pair with coyote time in TryJump.
	table.insert(
		self.connections,
		humanoid:GetPropertyChangedSignal("FloorMaterial"):Connect(function()
			if humanoid.FloorMaterial ~= Enum.Material.Air then
				self.airJumpsLeft = self.config.airJumps
				self.dashChargesLeft = self.config.dashCharges
				self.wallNormal = nil
			end
		end)
	)
	return self
end

function CustomMovement.isGrounded(self: Movement): boolean
	return self.humanoid.FloorMaterial ~= Enum.Material.Air
end

-- Dash: impulse along the intended direction. Vertical velocity is
-- zeroed so air dashes travel flat; gravity resumes next physics step.
function CustomMovement.Dash(self: Movement, direction: Vector3): boolean
	local now = os.clock()
	if self.dashChargesLeft <= 0 or now - self.lastDashAt < self.config.dashCooldown then
		return false
	end
	local flat = Vector3.new(direction.X, 0, direction.Z)
	if flat.Magnitude < 0.01 then
		flat = self.root.CFrame.LookVector
	end
	local speed = self.config.dashDistance / self.config.dashDuration
	local velocity = flat.Unit * speed
	self.root.AssemblyLinearVelocity = Vector3.new(velocity.X, 0, velocity.Z)
	self.dashChargesLeft -= 1
	self.lastDashAt = now
	return true
end

-- Jump with coyote time + input buffering; consumes an air jump when
-- truly airborne. Returns true if a jump (ground or air) happened.
function CustomMovement.TryJump(self: Movement): boolean
	local now = os.clock()
	self.jumpBufferedAt = now

	-- Wall jump: push off along the wall normal and up.
	local wallNormal = self.wallNormal
	if wallNormal then
		local push = wallNormal * 32 + Vector3.yAxis * self.config.jumpVelocity
		local v = self.root.AssemblyLinearVelocity
		self.root.AssemblyLinearVelocity = Vector3.new(push.X, push.Y, push.Z)
			+ Vector3.new(v.X, 0, v.Z) * 0.4
		self.wallNormal = nil
		self.wallRunEndsAt = -math.huge
		return true
	end

	if self:isGrounded() or now - self.lastGroundedAt <= self.config.coyoteTime then
		self.humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
		return true
	end

	if self.airJumpsLeft > 0 then
		local v = self.root.AssemblyLinearVelocity
		self.root.AssemblyLinearVelocity = Vector3.new(v.X, self.config.jumpVelocity, v.Z)
		self.airJumpsLeft -= 1
		return true
	end
	return false
end

function CustomMovement.FireGrapple(self: Movement, lookDirection: Vector3): boolean
	local now = os.clock()
	if now - self.lastGrappleAt < self.config.grappleCooldown then
		return false
	end
	local hit = workspace:Raycast(self.root.Position, lookDirection.Unit * self.config.grappleRange, self.rayParams)
	if not hit then
		return false
	end
	self.grappleAnchor = hit.Position
	self.ropeLength = (hit.Position - self.root.Position).Magnitude
	self.lastGrappleAt = now
	return true
end

function CustomMovement.ReleaseGrapple(self: Movement)
	self.grappleAnchor = nil
end

-- Per-frame: grounded bookkeeping, buffered jump, wall-run, grapple swing.
function CustomMovement.Update(self: Movement, dt: number)
	local now = os.clock()
	local root = self.root
	local velocity = root.AssemblyLinearVelocity

	if self:isGrounded() then
		self.lastGroundedAt = now
		self.dashChargesLeft = self.config.dashCharges -- cooldown still gates reuse
		-- A jump pressed slightly before landing fires on landing.
		if now - self.jumpBufferedAt <= self.config.jumpBufferTime and velocity.Y <= 0.1 then
			self.jumpBufferedAt = -math.huge
			self.humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
		end
	end

	-- Wall-run: airborne, moving, wall within reach on either side.
	if not self:isGrounded() and not self.grappleAnchor then
		local right = root.CFrame.RightVector
		local hit = workspace:Raycast(root.Position, right * self.config.wallCheckDistance, self.rayParams)
			or workspace:Raycast(root.Position, -right * self.config.wallCheckDistance, self.rayParams)
		local horizontalSpeed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
		if hit and horizontalSpeed > 8 then
			if not self.wallNormal then
				self.wallRunEndsAt = now + self.config.wallRunTime
			end
			self.wallNormal = hit.Normal
		else
			self.wallNormal = nil
		end

		local activeWallNormal = self.wallNormal
		if activeWallNormal and now < self.wallRunEndsAt then
			-- Project velocity onto the wall plane (slide along it, never
			-- into it) and cap the fall speed: wallRunGravityScale of
			-- normal terminal slide, so the run drifts down slowly
			-- instead of plummeting. (Setting, not accumulating, Y.)
			local alongWall = velocity - activeWallNormal * velocity:Dot(activeWallNormal)
			local maxSlideDown = -30 * self.config.wallRunGravityScale
			root.AssemblyLinearVelocity =
				Vector3.new(alongWall.X, math.max(alongWall.Y, maxSlideDown), alongWall.Z)
			velocity = root.AssemblyLinearVelocity
		end
	end

	-- Grapple swing: pendulum constraint. If stretched past rope length,
	-- pull back to the sphere surface and remove outward radial velocity;
	-- gravity does the swinging for free. Reel-in shortens the rope.
	local grappleAnchor = self.grappleAnchor
	if grappleAnchor then
		local anchor = grappleAnchor
		self.ropeLength = math.max(6, self.ropeLength - self.config.grappleReelSpeed * dt)
		local offset = root.Position - anchor
		local dist = offset.Magnitude
		if dist > self.ropeLength and dist > 0.01 then
			local radial = offset.Unit
			root.CFrame = CFrame.new(anchor + radial * self.ropeLength) * (root.CFrame - root.CFrame.Position)
			local v = root.AssemblyLinearVelocity
			local outward = v:Dot(radial)
			if outward > 0 then
				root.AssemblyLinearVelocity = v - radial * outward
			end
		end
	end
end

function CustomMovement.Destroy(self: Movement)
	for _, connection in self.connections do
		connection:Disconnect()
	end
	table.clear(self.connections)
	self.grappleAnchor = nil
	self.wallNormal = nil
end

return CustomMovement
