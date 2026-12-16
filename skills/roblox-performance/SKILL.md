---
name: roblox-performance
description: Roblox performance engineering — profiling with MicroProfiler and the Developer Console, instance budgets, streaming, physics cost, network replication, memory, and mobile frame budgets. Use when a Roblox game lags, overheats phones, has slow join times, or before shipping performance-sensitive features.
---

# Roblox Performance Engineering

## When to use

The game lags, phones get hot, join times creep up, servers slow down with
player count — or proactively, before shipping maps, effects, NPC systems,
or anything that spawns instances per frame or per player.

## Budgets first

Performance work without a budget is guessing. Set targets, then measure:

| Budget | Mobile target | Notes |
|---|---|---|
| Frame time | ≤ 33ms (30 FPS floor), aim 16.6ms | Low-end Android is the real test device |
| Instances in workspace | As few as possible; audit > ~15–30k | Every instance costs replication, physics broadphase, render culling |
| Triangles | Keep visible scene lean; use LOD/streaming | MeshPart collision fidelity is a physics cost too |
| Network receive | Watch Developer Console → Network | Replication of moving parts dominates |
| Memory | Watch client memory on low-end devices | Textures and sounds are usually the bulk |
| Join/load time | First playable < ~10s on mid phones | Asset preload strategy matters more than code |

These are starting points, not laws — a tycoon and a shooter have different
shapes. The discipline is: pick numbers, measure against them, regress loudly.

## Profiling workflow

1. **Reproduce on the weakest target device you support.** Studio on a gaming
   PC hides every mobile problem.
2. **Developer Console (F9 / `/console`)**: check client/server FPS, ping,
   memory, network send/receive, and the Luau heap. Identify which side is
   the bottleneck before optimizing anything.
3. **MicroProfiler (Ctrl+F6)**: find the expensive labels — physics step,
   render, specific scripts. Add your own labels around hot systems:

```lua
--!strict
local function profiled<T...>(label: string, fn: (T...) -> (), ...: T...)
	debug.profilebegin(label)
	fn(...)
	debug.profileend()
end
```

4. **Script performance tab** in Studio: sort by rate/activity to find
   scripts eating frame time; a single `while true do ... end` without
   yields or a per-frame full-workspace scan will top the list.
5. Fix the top item, re-measure, repeat. Never optimize by intuition alone.

## Instance count discipline

- **Reuse, don't respawn.** Pool projectiles, effects, damage numbers, NPC
  rigs, UI rows. `Instance.new` + `Destroy` churn causes GC spikes and
  replication bursts.

```lua
--!strict
-- Minimal object pool
local Pool = {}
Pool.__index = Pool

function Pool.new(template: Instance, parent: Instance)
	return setmetatable({
		_template = template,
		_parent = parent,
		_free = {} :: { Instance },
	}, Pool)
end

function Pool:Acquire(): Instance
	local instance = table.remove(self._free)
	if not instance then
		instance = self._template:Clone()
	end
	instance.Parent = self._parent
	return instance
end

function Pool:Release(instance: Instance)
	instance.Parent = nil -- keep alive, out of the data model
	table.insert(self._free, instance)
end

return Pool
```

- **Collision groups** so decorative parts never collide with anything;
  `CanCollide/CanTouch/CanQuery = false` on visuals that don't need them.
  Every queryable part is paid for in raycasts and physics.
- **Anchored + no physics** for static geometry. Unanchored assemblies are
  simulated every step whether they move or not.
- **MeshPart collision fidelity**: default/box/hull instead of precise
  decomposition unless gameplay truly needs it.
- Merge static decoration into fewer meshes where practical; thousands of
  tiny parts with unique textures defeat batching.
- `Workspace.StreamingEnabled` for large maps: tune
  `StreamingTargetRadius`/`StreamingMinRadius`, mark spawn-critical areas
  `ModelStreamingMode = Persistent`, and handle "part not streamed yet" in
  code with `WaitForChild` timeouts instead of assuming presence.

## Script performance

- **No per-frame full scans.** `workspace:GetDescendants()` in a
  `RenderStepped`/`Heartbeat` loop is a red flag. Maintain registries:
  systems register themselves on spawn, unregister on destroy.
- **Throttle expensive checks.** AI perception, distance checks, and UI
  refreshes rarely need 60Hz. Stagger work across frames:

```lua
--!strict
local RunService = game:GetService("RunService")
local npcs: { Model } = {}
local cursor = 1
local PER_FRAME = 8 -- update 8 NPCs per frame, round-robin

RunService.Heartbeat:Connect(function()
	for _ = 1, math.min(PER_FRAME, #npcs) do
		local npc = npcs[cursor]
		cursor = cursor % #npcs + 1
		-- perception / steering for this NPC only
	end
end)
```

- **Connections are subscriptions.** Disconnect on cleanup; use a Maid/Janitor
  pattern. Leaked connections on destroyed instances still fire.
- **Avoid string concatenation in hot loops** (use buffers / `table.concat`),
  avoid creating closures per frame, and cache `game:GetService` results and
  frequently accessed properties in locals.
- **Client vs server placement:** visuals, camera, local effects on the
  client; authority and shared state on the server. Simulating cosmetic
  physics on the server replicates cost to everyone.

## Network replication

- Moving unanchored parts replicate continuously. Prefer client-simulated
  cosmetics; for server objects, reduce part count per assembly (weld into
  fewer parts), and consider `Workspace.InterpolationThrottling` defaults.
- RemoteEvents: batch state updates (one remote with a table per tick beats
  fifty remotes per frame), send deltas not full state, and never replicate
  what the client can derive (timers from a start timestamp, positions from
  a path).
- Attributes replicate; changing an attribute every frame on many instances
  is a network flood. Use them for state changes, not streams.
- Check the Network tab for the top senders — it is usually one system
  (projectiles, NPCs, physics props) and it is usually fixable.

## Memory and assets

- Textures: right-size them. A 1024² texture on a coin is waste; atlas
  small icons. Watch total texture memory on low-end Android (2–3 GB RAM
  devices are a huge share of the Roblox audience).
- Sounds: stream long music, preload short SFX; `SoundService` respect
  loading groups instead of preloading everything at join.
- Preload with `ContentProvider:PreloadAsync` only what the first minute
  needs; lazy-load the rest behind menus/teleports.
- Luau heap growth over a session = leak. Suspects: tables keyed by Player
  or Instance never cleaned, event connections, cached clones.

## Physics

- Fewer simulated assemblies, simpler collision geometry, collision groups
  that exclude decoration.
- `Workspace.PhysicsSteppingMethod` / adaptive timestep: understand the
  tradeoff before changing defaults; test vehicles and projectiles after.
- Raycasts: use `RaycastParams` with collision groups and filter lists;
  cap raycast frequency per system (hitscan fine, per-frame per-NPC
  perception rays need throttling).

## Join time

- `ReplicatedFirst` loading screen that actually yields to asset loading;
  remove it when critical assets + character are ready, not on a timer.
- Defer non-critical systems until after first frame; stagger service
  `Start` work that spawns world content.
- Teleport data and place size: large places with everything replicated at
  join punish mobile joins — streaming + lazy areas fix most of it.

## Checklist before shipping a feature

- [ ] Profiled on a low-end phone, not only Studio
- [ ] Instance delta counted (before/after) and justified
- [ ] No per-frame allocations or full-workspace scans added
- [ ] Pooled anything spawned repeatedly
- [ ] Replication cost checked in the Network tab
- [ ] Cleanup verified: leave/rejoin, respawn, and 10-minute session memory
- [ ] Streaming behavior tested with a cold join far from spawn
