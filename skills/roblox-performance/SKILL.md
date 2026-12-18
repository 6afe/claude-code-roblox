---
name: roblox-performance
description: Roblox performance engineering — measurable budgets by mobile tier, MicroProfiler and Developer Console profiling protocol, memory and Luau heap, network replication budgets per system, part/instance/triangle counts, streaming, physics cost, and pre-ship/regression checklists with pass-fail thresholds. Use when a Roblox game lags, overheats phones, has slow join times, before shipping performance-sensitive features, or when setting budgets for a new game (battlegrounds, tower defense, arena).
---

# Roblox Performance Engineering

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Target tier | low (2-3 GB Android) unless user names another |
| Budgets | frame p95/hitches, instances, triangles, texture memory, particles, network KB/s, heap growth, join time - all filled or MEASURE |
| UI refresh | <=10 Hz for slow numbers |
| Pooling | mandatory for per-second spawn/destroy churn |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] State tier + budget table before optimizing anything
2. [ ] Profile with the repeatable protocol (device, scenario, tool)
3. [ ] Fix instance/part/physics discipline
4. [ ] Fix script hot paths (no per-frame full scans)
5. [ ] Cap genre peak (max players/effects/NPCs)
6. [ ] Re-measure and report before/after numbers

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: A budget row only when that cost class is provably absent. Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Optimization without a budget row and a measurement plan = INCOMPLETE; 'feels smooth' in Studio never passes a device budget
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


## When to use

The game lags, phones get hot, join times creep up, servers slow down
with player count — or proactively, before shipping maps, effects,
NPC systems, or anything that spawns instances per frame or per
player. Companion: `examples/PerfMonitor.luau` (frame percentiles +
hitch counting) and `/roblox-dev:perf-audit`.

## Budgets first — measurable, by tier

Performance work without a budget is guessing. Numbers below are
**starting budgets to validate on your weakest real device**, not
platform limits — a tycoon and a battlegrounds game have different
shapes, but both need numbers they can fail against. Measure with
`PerfMonitor` percentiles (p95/p99), never average FPS: "60 FPS
average" with a 200ms hitch per ability cast feels broken and the
average hides it.

### Mobile tiers (pick your floor, design to it)

| | Low (floor) | Mid | High |
|---|---|---|---|
| Typical device | 2–3 GB RAM Android, old GPU | 4 GB RAM, recent mid Android / older iPhone | Flagship / PC / console |
| Frame budget | p95 ≤ 33ms (30 FPS) | p95 ≤ 22ms | p95 ≤ 16.6ms (60 FPS) |
| Hitch budget | ≤2 frames >66ms per minute of combat | ≤1 | 0 |
| Client memory | ≤ ~700 MB total | ≤ ~1.1 GB | ≤ ~1.6 GB |
| Workspace instances (streamed-in) | ≤ 8k | ≤ 15k | ≤ 30k |
| Visible triangles | ≤ 150k | ≤ 400k | ≤ 1M |
| Texture memory | ≤ 128 MB | ≤ 256 MB | ≤ 512 MB |
| Active particles (all emitters) | ≤ 1,500 | ≤ 4,000 | ≤ 10,000 |
| Simultaneous animated characters/NPCs | ≤ 16 | ≤ 32 | ≤ 64 |
| Join to playable | ≤ 15s | ≤ 10s | ≤ 6s |

How to use the table: the Low column is a **ship gate** if low-end
Android is your audience (for most anime battlegrounds/TD games it
is — that is where the players are). Graphics quality settings and
streaming radii scale between tiers; gameplay (hitboxes, cooldowns,
NPC logic) never does. A feature that only fits the High column is a
feature most players experience as lag.

### Per-system network budgets (per player, sustained)

Replication is usually the silent killer: it costs bandwidth, client
CPU (applying updates), and server CPU (computing them). Budget each
system; audit with Developer Console → Network (top senders).

| System | Budget | How the scaffold shape achieves it |
|---|---|---|
| Combat feedback | ≤ 10 msgs/s, involved players only | `CombatHitFeedback` to attacker+victim, never broadcast |
| Ability state | 1 reply per activation | `AbilityState` on cast/reject; energy display derived client-side |
| Inventory | 1 snapshot per change, coalesced/frame | full snapshot <200 entries beats delta desync |
| Player state (coins/xp/settings) | on change only | `PlayerStateSync` coalesced, owner only |
| Matchmaking status | 1 msg/s | 1 Hz heartbeat + state changes |
| NPC/enemy transforms | ≤ 10 updates/s per NPC, interest-filtered | client-simulated cosmetics; server sends state changes, not frames |
| Projectiles | spawn + despawn events, not positions | client simulates trajectory from origin/direction/speed |
| Total receive | ≤ ~50 KB/s sustained, bursts ≤ 150 KB/s | sum the rows; if over, find the row that lied |

Red flags regardless of totals: attributes changed every frame,
`FireAllClients` in a loop, replicating what the client can derive
(timers from a start timestamp, positions from a path, energy from
last value + regen rate), and moving unanchored part assemblies as
decoration (continuous physics replication).

### Server budgets

| Budget | Target | Notes |
|---|---|---|
| Server frame (Heartbeat) | p95 ≤ 16.6ms at max players | `PerfMonitor` on server samples Heartbeat |
| Physics assemblies simulated | ≤ ~200 active | anchored static geometry is free; unanchored is not |
| Raycasts | ≤ ~500/s total | per swing/perception tick, never per frame per NPC |
| DataStore writes | autosave ≥60s/player + leave + shutdown | request budget ≈ 60 + 10/player per minute |
| Luau heap growth | flat over 30 min | growth = leak (player-keyed tables, connections) |

## Profiling protocol (repeatable, not vibes)

Run the same scripted scenario every time, or numbers are not
comparable. For a battlegrounds/TD game:

1. **Scenario**: cold join → lobby idle 30s → queue → round with max
   players (Studio test tab / live private server) → everyone casts
   abilities for 60s → open shop/inventory → round end → lobby.
   Tower defense: add "wave 20 with max NPCs alive" as the peak scene.
2. **Device**: weakest target phone first. Studio on a gaming PC
   hides every mobile problem; use it for server/script profiling,
   not for frame verdicts.
3. **Developer Console (F9 / `/console`)**: client + server FPS,
   ping, memory, network send/receive, Luau heap. Decide which side
   is the bottleneck before optimizing anything.
4. **MicroProfiler (Ctrl+F6 client; server view via console)**:
   find the expensive labels — physics step, render, your scripts.
   Label your own hot systems so they appear by name:

```lua
--!strict
debug.profilebegin("NovaHitbox")
-- ... radius query + damage loop ...
debug.profileend()
```

   Reading it: wide bars = time, stacked bars = call hierarchy,
   spikes aligned with an action (cast, spawn wave, menu open) =
   that action's cost. Compare the same scenario before/after a
   change; a fix that does not move p95 did not fix the complaint.
5. **Script performance tab** in Studio: sort by rate/activity. A
   `while true` without yields, a per-frame `GetDescendants()`, or
   an unthrottled UI refresh will top the list.
6. **Record**: device, scenario, p50/p95/p99, hitches, memory,
   network KB/s, instance count — one line per run (PerfMonitor
   `Summary()` format). Regressions are found by diffing lines, not
   by remembering how it felt.
7. Fix the **top** item, re-measure, repeat. Never optimize by
   intuition alone; never ship a "perf fix" without before/after.

## Memory: where it actually goes

- **Textures** are usually the bulk on mobile. Right-size (a 1024²
  texture on a coin is waste), atlas small icons, reuse materials.
  Budget texture memory per tier above; check total via console.
- **Sounds**: stream long music, preload only short SFX the first
  minute needs; lazy-load the rest behind menus.
- **Instances**: every streamed-in instance costs memory + culling +
  replication bookkeeping even if invisible. Count before/after a
  map or feature change:

```lua
--!strict
local function countByClass(root: Instance): { [string]: number }
	local counts: { [string]: number } = {}
	for _, descendant in root:GetDescendants() do
		counts[descendant.ClassName] = (counts[descendant.ClassName] or 0) + 1
	end
	return counts
end
print("workspace instances:", #workspace:GetDescendants())
```

- **Luau heap**: growth over a session = leak. Usual suspects:
  tables keyed by Player/Instance never cleaned on leave/destroy,
  event connections without a Maid, cached clones, unbounded
  idempotency/audit caches (cap them — see ShopService/GameService).
- **Join memory spike**: everything replicated at join punishes
  mobile. Streaming + lazy areas + deferred non-critical systems.

## Instance, part and physics discipline

- **Reuse, don't respawn.** Pool projectiles, effects, damage
  numbers, NPC rigs, UI rows. `Instance.new` + `Destroy` churn
  causes GC spikes and replication bursts. (Pool pattern: acquire
  from a free list, release by unparenting.)
- **Collision/query flags**: `CanCollide/CanTouch/CanQuery = false`
  on pure visuals; collision groups so decoration collides with
  nothing. Every queryable part is paid for in raycasts + broadphase.
- **Anchored static geometry**; unanchored assemblies simulate every
  step whether they move or not. Weld multi-part props into fewer
  parts; MeshPart collision fidelity default/box/hull unless gameplay
  truly needs precise decomposition.
- **Merge/batch**: thousands of tiny parts with unique textures
  defeat batching. Fewer, larger meshes with shared materials win.
- **Streaming** for large maps: `StreamingEnabled`, tune
  `StreamingTargetRadius`/`StreamingMinRadius` per tier, mark
  spawn-critical areas `ModelStreamingMode = Persistent`, and code
  for "not streamed yet" (`WaitForChild` timeouts), never assume.
- **Raycasts**: `RaycastParams` with collision groups + filter
  lists; cap frequency per system (hitscan fine, per-frame per-NPC
  perception rays need throttling + stagger).

## Script performance

- **No per-frame full scans.** `workspace:GetDescendants()` in
  `RenderStepped`/`Heartbeat` is a red flag. Maintain registries:
  systems register on spawn, unregister on destroy.
- **Timestamp math over loops**: cooldowns, stamina, energy, regen
  are computed from `os.clock()` on demand — zero idle cost, no
  drift (CombatService/AbilityService pattern).
- **Throttle + stagger** expensive checks: AI perception, distance
  checks, UI refreshes rarely need 60 Hz. Round-robin N NPCs per
  frame; UI tickers at 10 Hz; status heartbeats at 1 Hz.
- **Connections are subscriptions**: disconnect on cleanup (Maid).
  Leaked connections on destroyed instances still fire.
- **Hot-loop hygiene**: no string concatenation (buffers /
  `table.concat`), no closure creation per frame, cache
  `GetService` and hot properties in locals, preallocate ring
  buffers (PerfMonitor pattern).
- **Placement**: visuals/camera/local effects on client; authority
  and shared state on server. Cosmetic physics on the server
  replicates cost to everyone.

## Genre notes: battlegrounds / tower defense

- **Ability VFX** is the usual p99 killer: cap simultaneous emitters
  per tier, pool effect parts, scale particle counts by quality
  setting, and never spawn a new instance per particle burst.
- **NPC waves (TD)**: path following from precomputed waypoints,
  perception staggered, health bars pooled + updated on change (not
  per frame), death = release to pool. Budget NPC count per tier
  table; spawn rate is a perf dial, not just difficulty.
- **Damage numbers / hit feedback**: pooled labels (cap ~40),
  involved-players-only remotes, project world→screen once at spawn.
- **Arena maps**: streaming radius vs. sightlines — a small arena
  usually wants everything persistent and a low part count instead
  of streaming complexity. Measure instance count first.

## Checklists

### Before shipping a feature

- [ ] Profiled on a low-end phone (or stated why not), scenario recorded
- [ ] p95 frame within tier budget; hitch count not regressed
- [ ] Instance delta counted (before/after) and justified
- [ ] Network: new remotes budgeted per table above; no per-frame attributes
- [ ] No per-frame allocations or full-workspace scans added
- [ ] Pooled anything spawned repeatedly; caps on every cache/queue
- [ ] Cleanup verified: leave/rejoin, respawn, 10-minute memory flat
- [ ] Streaming behavior tested with a cold join far from spawn

### Regression hunt (it got slower)

- [ ] Same scenario + device as the baseline line; diff the numbers
- [ ] Console: which side (client/server/network/memory) moved?
- [ ] MicroProfiler: which label grew? Script tab: which script?
- [ ] Instance/texture counts vs. last release; new assets right-sized?
- [ ] Bisect by feature flag / place version, not by guessing

### Join time

- [ ] `ReplicatedFirst` loading screen removed on readiness, not a timer
- [ ] Preload only first-minute assets; defer non-critical service work
- [ ] First playable measured on mid phone against tier budget

## Budgets as code (PerfBudget)

`examples/PerfBudget.luau` is the tier table above as a pure module:
`PerfBudget.Evaluate("Low", sample)` returns per-row PASS/FAIL/
MEASURE and `FormatReport` prints grep-able lines. Rules:
- Unmeasured rows report MEASURE and fail the verdict — CI must
  never go green on absent data.
- Feed it from `PerfMonitor` (frame p95/hitches) + Developer Console
  (memory, network) + a scripted join measurement; record device +
  scenario next to every report.
- `PerfBudget.NetworkRows` caps sustained msgs/s per system
  (trade/quest/player-state snapshots are on-change only, ≤2/s;
  combat feedback ≤10/s to involved players only). A new remote
  gets a row before it ships, or it does not ship.
- Numbers remain starting targets: validate on the weakest real
  device your players use and adjust the table, not the verdict.

## Adaptive quality (AdaptiveQuality) — degrade graphics, never gameplay

- Ship a dynamic scaler (`examples/AdaptiveQuality.luau`, pure
  module): feed frame ms, it walks Low/Mid/High/Ultra by windowed
  p95 with hysteresis — downgrade after 2 bad windows, upgrade
  after 6 good windows plus a 20s cooldown. No hysteresis =
  visible oscillation every fight.
- What scales: particle rate, cosmetic VFX cap, shadows, texture
  tier, UI effects, cosmetic streaming radius. What never scales:
  hitboxes, cooldowns, gameplay view distance, network rates.
- The player's manual graphics setting overrides adaptation until
  cleared (`SetOverride`). Never fight an explicit user choice.
- Start tier comes from device class; the tier the scaler settles
  on is the PerfBudget tier that device must pass. Log tier
  changes (thermal throttling at minute 10 is real data, and a
  fleet-wide drop after an update is your regression alarm).
- Mobile budget discipline: judge by p95 + hitches, not average
  fps; sanitize tab-out spikes; evaluate per window, not per frame.

## Round-5 budgets: AI ticks, deltas, minimap
- Enemy AI: stagger thinks round-robin (`MaxUpdatesPerTick`) and
  distance-LOD the rate (near 10 Hz / far 2 Hz / very far 1 Hz).
  Budget question for perf-audit: how many enemies think per
  frame at peak, not how many exist. Pathfinding per think is
  the usual hidden cost — MoveTo on a timer, pathfind on aggro.
- Replication: full snapshots on every change blow the
  NetworkKbPerSecond row; use SnapshotDelta diff + coalescer
  (≤4 Hz for profile-ish state), `EstimateBytes` in the budget
  table, Developer Console to verify. Force-flush on leave.
- Minimap/UI pools: fixed blip/row pools created once, caller
  throttles Render (~10 Hz minimap), cull before positioning.
  Instance creation per frame is a FAIL row on Low tier.

## Round-6 budgets: spatial queries
- "What is near X?" must not be a whole-list scan per querier:
  towers x enemies x tick-rate is the classic hidden quadratic.
  SpatialGrid (XZ hash, pure) makes queries O(neighbours); cell
  size ~= the common query radius, one grid per radius class.
- QueryRadius writes into a caller-owned reused buffer (zero
  allocation after warm-up) with a hard maxResults cap — a dense
  spawn pile must not return thousands of ids into one tick.
  Nearest for single-target acquisition; sort only capped sets.
- Move is a no-op within a cell; Remove on death/despawn always
  (resolve-and-skip stale ids at the call site). Perf-audit
  question: queries/second x avg neighbours, measured — not
  entity count alone. Placement occupancy is the same idea:
  O(footprint) cell stamps, never a workspace overlap scan.
