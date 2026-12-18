---
name: roblox-procedural-systems
description: Build Roblox systems from scratch — procedural map/level generation (grid rooms, BSP, cellular automata caves, Wave Function Collapse basics, seeded RNG), custom movement (dash, double jump, wall-run, grapple with vector math), custom projectile physics (gravity arcs, raycast stepping), and procedural enemy AI (state machines, steering behaviors). Use when generating levels/maps/dungeons, implementing movement abilities, weapons/projectiles, or enemy/NPC behavior without ready-made kits or free models.
---

# Roblox Procedural Systems (From Scratch)

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Seed | explicit, same seed = same output, always |
| Caps | every spawner/queue/cache has a numeric cap |
| Authority | server owns outcomes, client predicts visuals only |
| Parameters | all dials in config with ranges |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Apply universal rules (seed, caps, determinism, cleanup)
2. [ ] Build the generator/movement/projectile/AI from primitives + math
3. [ ] Expose parameters and prove seed reproducibility
4. [ ] Test edge seeds and max-load case
5. [ ] Sweep pitfalls
6. [ ] Complete checklist with numbers

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Subsystem rows (maps/movement/projectiles/AI) only for subsystems not being built. Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Unseeded randomness in gameplay generation, uncapped spawning, or client-authoritative outcomes = FAIL
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


Companion to `first-principles-generation`: that skill is the mindset,
this one is the toolbox. Every system here is primitives + parameters +
seeded RNG. Full runnable modules: `examples/ProceduralMap.luau`,
`examples/CustomMovement.luau`.

## When to use

Generating maps/levels, adding movement abilities, building weapons or
projectiles, or writing enemy/NPC AI — instead of inserting a kit.

## Universal rules

1. **Seed everything.** One `Random.new(seed)` threaded through generation;
   derive sub-seeds per system (`seed + 1` terrain, `seed + 2` loot) so
   tweaking one system doesn't reshuffle the others.
2. **Data first, instances last.** Generate a grid/table model, validate it
   (reachable? within budget?), *then* build Parts. Data is testable in
   Lune/TestEZ without Studio (see `roblox-testing`).
3. **Server generates, clients render** (or clients regenerate from the
   same seed and the server spot-validates). Never let a client dictate
   level geometry that affects gameplay outcomes.
4. **Budgets:** cap cells/parts, merge coplanar runs into single Parts,
   pool projectiles/enemies (see `roblox-performance`).

## Procedural maps & levels

### Grid rooms + corridors (dungeons, arenas)

Place non-overlapping rooms on a grid, connect room centers with L-shaped
corridors, guarantee connectivity by connecting rooms in a spanning chain
(then add a few loop corridors for interesting routes):

```lua
--!strict
type Room = { x: number, y: number, w: number, h: number }
local function center(r: Room): (number, number)
	return r.x + r.w // 2, r.y + r.h // 2
end

local function generateRooms(rng: Random, gridW: number, gridH: number, tries: number): { Room }
	local rooms: { Room } = {}
	for _ = 1, tries do
		local w, h = rng:NextInteger(5, 11), rng:NextInteger(5, 11)
		local x = rng:NextInteger(1, gridW - w - 1)
		local y = rng:NextInteger(1, gridH - h - 1)
		local overlaps = false
		for _, r in rooms do
			-- 1-cell padding so rooms never share a wall
			if x < r.x + r.w + 1 and x + w + 1 > r.x and y < r.y + r.h + 1 and y + h + 1 > r.y then
				overlaps = true
				break
			end
		end
		if not overlaps then
			table.insert(rooms, { x = x, y = y, w = w, h = h })
		end
	end
	return rooms
end
-- Carve rooms into a boolean grid, then carve L corridors between
-- consecutive room centers (chain = guaranteed connected), plus
-- rng-chosen extra pairs for loops. Full version: examples/ProceduralMap.luau
```

### BSP (binary space partition)

Recursively split a rectangle; leaf = room, siblings connected by a
corridor. Gives even coverage and natural hierarchy (big hall vs closets).
Split along the longer axis at a random 35–65% point; stop when both
dimensions < `minLeaf * 2`. Prefer BSP when rooms must fill the whole map;
prefer scatter-rooms when you want organic spacing and dead space.

### Cellular automata caves

Start with random fill (~45% walls, border forced wall), then iterate:
a cell becomes wall if ≥5 of its 8 neighbors are walls (born), floor if
≤3 (survive thresholds tune openness). 4–6 iterations → organic caves.
Then flood-fill from the largest open region and wall off the rest, or
players spawn in sealed pockets. Tune: fill% ↑ = tighter caves; more
iterations = smoother walls.

```lua
local function stepCave(grid: { { boolean } }, w: number, h: number): { { boolean } }
	local nextGrid: { { boolean } } = {}
	for y = 1, h do
		nextGrid[y] = {}
		for x = 1, w do
			local walls = 0
			for dy = -1, 1 do
				for dx = -1, 1 do
					if dx ~= 0 or dy ~= 0 then
						local nx, ny = x + dx, y + dy
						if nx < 1 or ny < 1 or nx > w or ny > h or grid[ny][nx] then
							walls += 1
						end
					end
				end
			end
			nextGrid[y][x] = if grid[y][x] then walls >= 4 else walls >= 5
		end
	end
	return nextGrid
end
```

### Wave Function Collapse (basics)

For tile-based layouts (roads, pipes, room pieces): each cell starts with
all tile options; repeatedly pick the cell with fewest remaining options
(lowest entropy), collapse it to one tile (weighted by tile frequency),
then propagate: remove neighbor options whose edge sockets don't match.
Contradiction (empty cell) → restart with next seed or backtrack.
Keep tile sets small (≤ ~20 with rotation variants generated by rotating
socket lists) and sockets simple strings (`"wall"`, `"door"`, `"open"`).
WFC shines for *locally coherent* detail; use rooms/BSP for macro layout,
WFC inside rooms for dressing.

### Noise terrain

`height = amplitude * (noise(x*f, z*f) + 0.5*noise(x*2f, z*2f) + ...)`
sampled per column; quantize heights for blocky style or build wedges for
smooth. Flatten near spawn/objectives with a falloff blend to a target
height. `math.noise` is deterministic per coordinate — same seed offset,
same world, no storage needed.

### Building geometry from a grid

Merge horizontal runs of wall cells into one Part per run (10× fewer
instances than per-cell). Floor as one big Part or per-room. Set
`Anchored`, disable `CanQuery`/`CanTouch` where gameplay doesn't need
them, parent under one Folder per level for clean teardown/regeneration.

## Custom movement

Ownership split: client simulates its own character for responsiveness
(Roblox default), server validates plausibility (speed/position deltas —
see `roblox-security`). Abilities are velocity math + state, not animations
with root motion.

### Dash

Impulse in facing/move direction, brief gravity suspension, cooldown +
charges in config. Prefer setting `AssemblyLinearVelocity` (or a
LinearVelocity constraint for the dash duration) over BodyVelocity
(deprecated):

```lua
local function dash(root: BasePart, direction: Vector3, cfg)
	local flat = Vector3.new(direction.X, 0, direction.Z)
	if flat.Magnitude < 0.01 then
		flat = root.CFrame.LookVector
	end
	local velocity = flat.Unit * (cfg.distance / cfg.duration)
	root.AssemblyLinearVelocity = Vector3.new(velocity.X, 0, velocity.Z)
end
-- distance/duration = speed: tune distance & duration (feel), derive speed.
```

### Double jump

Track grounded state (Humanoid state or downward raycast), reset
`airJumps` on landing; on jump input in air, set vertical velocity to
`jumpVelocity` (preserve horizontal). Add coyote time (~0.1s grace after
leaving ground) and input buffering (~0.15s) — these two parameters do
more for "responsive" than any animation.

### Wall-run

Raycast sideways from root; if wall within ~2.5 studs and player moving
along it: project velocity onto wall plane (`v - normal * v:Dot(normal)`),
cancel gravity partially, tilt camera by roll toward wall. Exit on jump
(push off along normal + up) or timeout. Wall normal from raycast result.

### Grapple

Raycast from camera to anchor; state machine idle→attached. Swing physics:
constrain position to sphere of rope length around anchor — each step,
if `|pos-anchor| > ropeLength`, pull pos back to sphere surface and remove
the outward radial velocity component:
`v -= radialDir * max(0, v:Dot(radialDir))`. Reel-in = shrink ropeLength.
Render rope with a Beam (attachments on hand + anchor) or stretched Part.
Server validates anchor distance and cooldown on fire; client simulates
swing. Full movement module: `examples/CustomMovement.luau`.

## Custom projectile physics

Don't use physical Parts for fast projectiles (tunneling, replication
cost, exploit surface). Simulate points yourself:

- **Hitscan:** one raycast, instant. Add spread by rotating direction
  within a cone: random axis perpendicular to dir, angle from config.
- **Simulated projectile:** integrate per step:
  `vel += gravity * dt; pos += vel * dt`, and **raycast each step segment**
  (`Workspace:Raycast(prevPos, pos - prevPos)`) so fast projectiles can't
  tunnel through thin walls. Step at fixed dt (e.g. 1/60) or substep when
  `speed * dt > smallest target`.
- **Gravity arcs:** choose gravity per weapon (grenade heavy, arrow light).
  For aimed arcs (mortar), solve launch velocity from target + flight
  time: `v = (target - origin - 0.5*g*t²) / t`.
- **Server authoritative:** client fires intent (origin, direction,
  timestamp); server simulates or validates the client's reported hit
  against its own simulation window. Damage only on server.
- **Visuals:** pooled Part/Trail/Beam moved to simulated pos; impact
  effect from authored particle curves. Prediction on client, correction
  is invisible if server agrees.

```lua
local function stepProjectile(p, dt: number, params: RaycastParams)
	p.vel += Vector3.new(0, -p.gravity, 0) * dt
	local nextPos = p.pos + p.vel * dt
	local hit = workspace:Raycast(p.pos, nextPos - p.pos, params)
	if hit then
		return hit -- caller applies damage/effects server-side
	end
	p.pos = nextPos
	return nil
end
```

## Procedural enemy AI

### State machines first

Explicit states + transitions beat nested ifs. Typical: `Idle → Patrol →
Chase → Attack → Stunned → Dead`, transitions on distance/LOS/health
events, per-state update functions, enter/exit hooks for animation/sound.

```lua
type State = "Idle" | "Patrol" | "Chase" | "Attack" | "Stunned" | "Dead"
local transitions: { [State]: { State } } = {
	Idle = { "Patrol", "Chase", "Stunned", "Dead" },
	Patrol = { "Idle", "Chase", "Stunned", "Dead" },
	Chase = { "Attack", "Patrol", "Stunned", "Dead" }, -- lose target -> Patrol
	Attack = { "Chase", "Stunned", "Dead" },
	Stunned = { "Chase", "Dead" },
	Dead = {},
}
-- setState() asserts the transition is legal; illegal = bug caught early.
```

Perception: distance check (cheap, every tick, staggered across enemies),
then LOS raycast only for candidates in range, then a "suspicion" meter
that fills/decays so enemies don't snap-aggro through walls or forget
instantly. Memory: last known position; investigate it before giving up.

### Steering behaviors (movement between decisions)

Combine weighted steering forces instead of pathfinding every frame:
seek, flee, arrive (slow within radius), wander (noise-driven heading),
separation (push from nearby allies — spatial hash or capped neighbor
checks), obstacle avoidance (short forward raycasts, steer along normal).
Use PathfindingService for *routes* around big obstacles, steering for
*local* motion; repath on a timer or when target moved far, not per frame.

```lua
local function arrive(pos: Vector3, target: Vector3, maxSpeed: number, slowRadius: number): Vector3
	local offset = target - pos
	local dist = offset.Magnitude
	if dist < 0.1 then
		return Vector3.zero
	end
	local speed = maxSpeed * math.min(1, dist / slowRadius)
	return offset.Unit * speed -- desired velocity; caller lerps current -> desired
end
```

### Procedural variation

Generate enemies from parameter tables: archetype (chaser, tank, spitter)
× seeded variation (scale, palette, speed/HP within bands, ability from a
weighted list). Difficulty scaling as curves over wave/time
(`hp = base * 1.15^(wave-1)`), composition budgets per wave
(spend points on archetypes) instead of hand-authored wave lists.
Bosses = state machine with phase transitions at HP thresholds and
telegraphed attacks (wind-up parameter players can learn).

## Pitfalls

- **Unreachable generation**: always connectivity-check (flood fill /
  spanning chain) before building; test many seeds headlessly.
- **Per-cell Parts**: instance explosion; merge runs, cap grid size.
- **Physics projectiles**: tunneling + replication + exploits; simulate.
- **Pathfinding per frame per enemy**: stagger, cache, steer locally.
- **Client-authoritative hits/movement**: validate on server, always.
- **One RNG stream for everything**: sub-seed per system or every tweak
  reshuffles the world.
- **Feel constants in code**: movement/AI numbers belong in config tables
  (see `first-principles-generation` knob map).

## Checklist

- [ ] Seeded RNG, sub-seeds per system, seed logged
- [ ] Data model generated + validated before instances built
- [ ] Connectivity/reachability proven for map generation
- [ ] Geometry merged/pooled; instance budget respected
- [ ] Movement = velocity math + config; coyote time + input buffer
- [ ] Projectiles simulated with per-step raycasts; server authoritative
- [ ] AI = explicit state machine + steering; perception staggered
- [ ] Difficulty/variation from curves and budgets, not hand lists
- [ ] Many-seed headless test (Lune/TestEZ) for generation code

Related: `first-principles-generation`, `roblox-luau`, `roblox-security`,
`roblox-performance`, `roblox-testing`.
