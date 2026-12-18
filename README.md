# roblox-dev — Claude Code plugin for Roblox development

Expert Roblox knowledge for [Claude Code](https://code.claude.com): Luau
architecture, exploit prevention and anti-cheat, responsive UI that
survives real phones and consoles, performance budgets, ethical
monetization with correct `ProcessReceipt` handling, testing/CI, and
professional Rojo/Wally workflows — all built on a first-principles
philosophy: generate systems from primitives following your description
instead of depending on ready-made libraries, free models, or asset packs.

Built by [Mohammed Alshehri](https://github.com/6afe). MIT licensed.

## Install

In Claude Code:

```
/plugin marketplace add 6afe/claude-code-roblox
/plugin install roblox-dev
```

That's it — the skills activate automatically when you work on Roblox code,
and the commands/agents below become available under the `roblox-dev`
namespace.

## Skills

Skills are expert knowledge Claude loads automatically when relevant.

| Skill | What it covers |
|---|---|
| `roblox-luau` | Strict typing, service/controller architecture, the RemoteEvent validation ladder (never trust the client), DataStore session locking, retries, schema migration |
| `roblox-ui` | ScreenGui layers, UIScale + AnchorPoint + constraints, theming/components, mobile safe areas, gamepad navigation, localization, and the full anime-game UI system (HUD, hotbar, inventory, shop, settings, mobile controls, toasts) with exact responsive-scale rules |
| `roblox-performance` | Measurable budgets by mobile tier (frame p95/hitches, instances, triangles, texture/particle caps), per-system network budgets, MicroProfiler/Developer Console profiling protocol, memory/leak hunting, genre peaks (battlegrounds VFX, TD waves), pre-ship/regression checklists |
| `roblox-game-scaffold` | One coherent game from the parts: Rojo layout, single server/client bootstraps, boot sequence (data Init last), shared-display vs server-truth config split, state-ownership map, full remote contract — reference project in `examples/scaffold/` |
| `roblox-monetization` | Gamepass vs developer product, idempotent `ProcessReceipt`, receipt persistence, analytics funnels, no-dark-pattern shop design |
| `roblox-rojo-wally` | Rojo project mapping, Wally dependencies, Rokit-pinned toolchain (Selene, StyLua, Lune), Git workflow, CI publishing |
| `roblox-security` | Exploit prevention deep-dive: sanity checks, rate limiting, anti-teleport/speed validation, economy duping prevention, RemoteEvent fuzzing defense, ban systems, validation schemas |
| `first-principles-generation` | Generation mindset: decompose any system/mechanic/map into primitives + parameters and build from scratch; why free models/asset packs are a security and quality risk; when libraries ARE appropriate; translating "more fun / harder / faster-paced" into parameter deltas; iterative playtest loop |
| `roblox-procedural-systems` | Systems from scratch: procedural maps (grid rooms, BSP, cellular automata caves, WFC basics, seeded RNG), custom movement (dash, double jump, wall-run, grapple vector math), custom projectile physics (gravity arcs, raycast stepping), enemy AI (state machines, steering) |
| `roblox-production-systems` | Complete systems, wired together: service lifecycle + dependency injection, RemoteEvent contract design (intent-only payloads, idempotency keys, versioning), and the validation ladder applied per system — data, combat, inventory, shop, matchmaking, trading, quests, anti-exploit scoring, crafting, daily rewards, enemy AI, snapshot-delta replication |
| `roblox-quality-gate` | Before anything is called done: spec-fidelity check (does the output match what was asked), scored rubric (correctness/security/performance/UX) with hard thresholds, evidence requirements, failure-modes gallery (data loss, duping, remote spam, client-trusted damage…) with cause/detection/fix |
| `roblox-testing` | TestEZ unit testing, mocking DataStore/clock/players, CI with Lune, place versioning, staging places, analytics event design |

## Commands

| Command | What it does |
|---|---|
| `/roblox-dev:ui-review <path>` | Audit a UI script/GUI for scaling, safe areas, touch targets, gamepad flow, accessibility |
| `/roblox-dev:datastore-audit <path>` | Audit persistence code for data-loss risks: locking, retries, shutdown saves, migration, budget |
| `/roblox-dev:remote-audit <path>` | Audit RemoteEvents as an exploiter: unvalidated args, client-trusted values, rate limits, ownership/distance checks |
| `/roblox-dev:security-audit <path>` | Full exploit-prevention audit: remotes, economy/duping, movement, fuzzing, bans, validation schemas |
| `/roblox-dev:quality-gate <path>` | Gate a system/feature before calling it done: spec claims verified, exploit payloads traced, failure sweep, scored PASS/FAIL verdict |
| `/roblox-dev:test-gen <path>` | Generate TestEZ tests for a module: boundaries, exploit-shaped inputs, failure paths with mocks |
| `/roblox-dev:perf-audit <path> [tier]` | Audit against tier budgets: pass/fail/measure per budget, red-flag sweep, ranked fixes, measurement script |

## Agents

| Agent | Role |
|---|---|
| `roblox-architect` | Systems design: module maps, remote surfaces with validation, data schemas, risk analysis |
| `roblox-ui-designer` | Interface design that works from portrait phones to TV gamepads, with buildable component structure |

## Examples

Complete, drop-in Luau modules in [`examples/`](examples/):

- `RateLimiter.luau` — token-bucket rate limiting per player/action for
  RemoteEvents, with automatic cleanup on leave.
- `ProceduralMap.luau` — seeded dungeon generation: scatter rooms,
  spanning-chain + loop corridors, flood-fill connectivity proof, merged
  wall-run geometry. Same seed = same map.
- `CustomMovement.luau` — dash, double jump (coyote time + input
  buffering), wall-run, and grapple swing from vector math, all feel
  numbers in one config table.
- `DataValidator.luau` — declarative validation schemas
  (string/number/integer/enum/arrayOf/optional) for remote arguments and
  DataStore load data, with error paths and sanitized output.
- `DataService.luau` — production persistence: session locking with
  heartbeat + stale-steal, retry/backoff, schema migrations, template
  reconcile, autosave, BindToClose, kick-on-load-failure, Studio mock.
- `CombatService.luau` — server-authoritative combat: client sends
  weapon + swing id only; server hitbox, range/angle/line-of-sight,
  cooldowns, stamina, damage falloff, crit, i-frames, replay guard.
- `InventoryService.luau` — stackables + unique uid instances, equip
  slots, weight/slot capacity, atomic add/remove, snapshot replication,
  validated deserialize.
- `ShopService.luau` — server-catalog prices, idempotent coin purchases
  with refund-on-grant-failure, single-owner `ProcessReceipt` with
  persisted receipt dedupe, gamepass ownership checks.
- `MatchmakingService.luau` — party queue (leader-only, all-or-nothing),
  invites, snake-draft teams, countdown/round/intermission state
  machine, reserved-server teleport with failure fallback.
- `TradeService.luau` — two-player trading without the scams: versioned
  offers (any change clears both confirmations), ownership re-checked
  at commit, receiver-capacity dry-run, take-both → give-cross →
  persist-both, rollback + audit. Unique items rejected in v1 by design.
- `QuestService.luau` — quests/progression: progress from server events
  only, idempotent claims (`questId:period`), daily (UTC) repeatables,
  prereqs, validated load/serialize.
- `AntiExploitService.luau` — movement + remote-flood violation scoring
  vs a server-known speed cap (never `WalkSpeed` as truth), decaying
  scores, flag-only default, `Exempt()` for teleports/impulses/vehicles.
- `PerfBudget.luau` — mobile tier budgets (Low/Mid/High) as a pure
  module: `Evaluate` returns PASS/FAIL/MEASURE per row (unmeasured
  never passes), plus per-system network ceilings.
- `UiKit.luau` — client UI foundation: theme tokens, responsive UIScale
  (clusters only, clamped), tween cancellation/pop/fade, Button/Bar/Panel
  primitives, Maid cleanup, compact number formatting, RichText escaping.
- `HudUi.luau` — health/energy/XP bars with ghost damage drain and
  low-health pulse, boss bar, pooled damage numbers (server-confirmed).
- `AbilityHotbarUi.luau` — ability slots, keybinds, server-synced
  cooldown overlay/countdown, energy-cost dimming, locks and charges.
- `InventoryUi.luau` — pooled item grid, category tabs, search, detail
  pane, two-step drop; renders the full InventoryService snapshot.
- `ShopUi.luau` — item cards, balance, confirm dialog with
  balance-after, busy/result states, idempotent buy intent.
- `SettingsUi.luau` — data-driven toggles/sliders/segmented rows,
  touch+mouse slider drag, two-step reset, server-persisted values.
- `MobileControlsUi.luau` — right-side touch arc (attack/dash/skills/
  jump), hold/release phases, last-input-type visibility.
- `ToastUi.luau` — capped/coalescing notification queue with error
  preemption and tap-dismiss.
- `TradeUi.luau` — two-pane trade window: per-side confirmed state,
  expiry countdown, anti-scam version-change flash (confirm sends the
  version you saw).
- `QuestUi.luau` — quest tracker (claimable first) + claim panel,
  honest daily-reset labeling.
- `StatusEffectService.luau` — server-authoritative buffs/debuffs:
  no client verb, explicit stacking (`Refresh`/`Stack`/
  `ReplaceStronger`), dispel types + cleanse + immunity, capped
  modifier sums, tick catch-up cap, snapshot sync.
- `LootService.luau` — server loot rolls with server-minted
  idempotent `rollId`, disclosed odds (`GetOdds`) and persisted
  pity, ground drops with owner window / distance / expiry checks
  and claim-before-grant pickup.
- `LeaderboardService.luau` — seasonal (weekly/monthly) boards as
  separate OrderedDataStore keys; client can only request a board,
  never submit a score; `MaxScore`/`MaxDelta`/monotonic sanity,
  coalesced submits, cached top lists, server-resolved names.
- `AdaptiveQuality.luau` — pure dynamic graphics scaler: windowed
  p95, hysteresis (fast down, slow up + cooldown), manual user
  override that adaptation never fights. Graphics scale, gameplay
  never does.
- `DialogueUi.luau` — NPC dialogue: typewriter with
  tap-to-complete/advance, choices after line completion,
  reduced-motion instant mode, RichText escaping, stale-loop guard.
- `LeaderboardUi.luau` — leaderboard panel: pinned own row,
  loading/empty/unavailable states, honest season labeling,
  refresh cooldown matching the server rate limit.
- `CraftingService.luau` — server recipes: client sends recipe +
  request id only; station/level/counts/capacity validated before
  anything is removed, refund on grant failure, disclosed
  `ConsumeOnFail` rolls with injected RNG, bounded replay guard.
- `DailyRewardService.luau` — daily streaks on the server UTC
  calendar (client never sends a date), claim recorded before
  grant with claimId dedupe, forged future saves clamp to
  already-claimed, no paid streak protection.
- `EnemyAiService.luau` — server NPC state machine
  (Idle/Patrol/Chase/Attack/Return) with no client verb, leash +
  target re-validation, staggered thinks and distance-LOD tick
  rates so idle mobs stay inside the mobile budget.
- `SnapshotDelta.luau` — pure delta replication for flat
  snapshots: sanitize/diff/apply, byte estimate for budgeting,
  latest-wins coalescer with forced flush on leave/round-end.
- `MinimapUi.luau` — pooled (32) culled north-up minimap;
  renders only already-replicated positions (no "where is
  everyone" remote), rim-clamped quest/party hints, caller-throttled.
- `DailyRewardUi.luau` — 7-day reward strip rendering the server
  snapshot, honest UTC reset label, no streak-loss pressure copy.
- `PerfMonitor.luau` — frame-time budget monitor: ring-buffer sampling
  (zero per-frame allocation), p50/p95/p99 + hitch counting, throttled
  breach callback, grep-able summary line. Client or server.
- `PlacementService.luau` — server-authoritative building/tower
  placement: client sends buildable + integer cell + rotation only
  (never position/cost/owner); rotated-footprint occupancy, blocked
  path cells, per-player cap, server-character build range,
  charge-after-validate, sell refund from server-summed invested,
  not-owner upgrade/sell, replay guard, validated Load.
- `IntentGateway.luau` — pure fail-closed front door for client
  intents: registered actions with exact arg specs
  (string/number/integer/boolean/enum + caps), token-bucket rate
  before schema, nonce replay dedupe, decaying violation scores
  that report (never kick), handler errors never scored.
- `SpatialGrid.luau` — pure XZ spatial hash for near-X queries
  (tower range, target acquisition, AoE): caller-owned result
  buffer (zero allocation after warm-up), hard maxResults cap,
  Nearest without collect+sort, NaN positions rejected at insert.
- `CraftingUi.luau` — pooled recipe rows rendering the
  CraftingService snapshot: owned/needed per input with missing
  items named, exact success percentage and materials-lost-on-
  failure stated before the click, busy until the next sync.
- `BuffBarUi.luau` — pooled buff/debuff chips rendering StatusSync:
  debuffs first, stacks, last-3-seconds warning, display-only
  countdown interpolation (client never declares an effect over).
- `scaffold/` — complete anime battlegrounds project: Rojo tree,
  server bootstrap (Init order + catalog cross-checks, data last),
  client bootstrap (all screens, every FireServer in one file),
  `ServerConfig` (server-only prices/damage/rewards) vs `GameConfig`
  (shared display), plus new `AbilityService` (server cooldowns/
  energy/dash/nova/heal) and `GameService` glue (profile sync,
  settings clamping, idempotent grants, XP, round flow, drops).
  Wires trade (T = invite nearest), quests (J + tracker) and
  flag-only anti-exploit scoring too — 20-remote contract. Copy the
  service/UI modules in per its README and press Play.

## Example prompts

- "Add a shop where players buy coin packs with developer products — handle
  receipts so nobody can lose a purchase."
- "My HUD breaks on phones. Review `src/client/Controllers/HudController.luau`."
- "/roblox-dev:remote-audit src/server/Services"
- "Players are duping swords through trading. Audit the trade system."
- "/roblox-dev:test-gen src/shared/Economy.luau"
- "Design the architecture for a trading system between players."
- "Set this project up with Rojo, Wally, Selene and CI."
- "The game lags on low-end Android when 20 players join. Where do we start?"
- "Start a new anime battlegrounds game wiring UI, combat, data, shop and matchmaking together."
- "/roblox-dev:perf-audit src low"
- "/roblox-dev:quality-gate src/server/Services/ShopService.luau"
- "Generate a seeded dungeon map with rooms and corridors — no free models."
- "Add a grappling hook and wall-run, built from scratch, tunable in config."
- "Make combat harder and faster-paced." (→ parameter deltas, not a rewrite)

## Effort guidance (medium is the design target)

Every command, skill, and agent in this plugin opens with a mandatory
**execution contract**: filled default parameters, a numbered checklist,
anti-skip rules, and a hard gate. That structure exists so **medium
effort cannot skip quality steps** — effort changes depth, never which
steps exist. If a checklist box has no evidence, the result must be
reported INCOMPLETE at any effort level.

| Effort | Use for | Examples |
|---|---|---|
| **Medium** (default) | Audits, single-system builds, UI screens, tests, tuning | `/roblox-dev:remote-audit`, `/roblox-dev:ui-review`, `/roblox-dev:test-gen`, one service from `roblox-production-systems`, a hotbar/HUD screen |
| **High** | Multi-system wiring, economy/data changes, performance hunts | New game scaffold, DataStore migration, shop + receipts, `/roblox-dev:perf-audit` on a lagging live game, matchmaking |
| **Max** | Irreversible or account-risking work | Live data migration/backfill, anti-exploit redesign after a duping incident, monetization repricing, full `/roblox-dev:security-audit` before launch |

Escalation rule: if a gate fails twice at medium, or the work touches
player data, Robux, or a live economy, raise effort before retrying —
do not lower the gate to fit the effort. (v1.9.0)

## Philosophy

- **Build from first principles.** Don't rely on ready-made libraries or
  assets much: know how to generate and build things from primitives,
  following the user's description. Free models and asset packs are a
  security risk (backdoors), a quality risk, and never fit your game.
  Libraries are for auditable infrastructure, not gameplay identity.
- **The client is hostile.** Every remote validates type, range, ownership,
  distance, rate, and state — every time.
- **Data loss is the worst bug.** Session locking, retries, and
  persist-before-acknowledge are non-negotiable.
- **Design for the weakest device** your players actually use.
- **Monetize ethically.** Clear prices, disclosed odds, no fake scarcity —
  trust retains players longer than pressure does.

## Development

Validate the plugin structure after any change:

```bash
node scripts/validate.mjs
node scripts/check-luau.mjs   # structural Luau check (not a typechecker)
```

## Contributing

Issues and pull requests welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).
Especially valuable: corrections from shipped-game experience, new pitfalls
with repro cases, and skill improvements backed by real profiling or
exploit incidents (sanitized).

## License

[MIT](LICENSE)
