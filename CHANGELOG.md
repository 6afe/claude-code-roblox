# Changelog

## 1.11.0 — 2026-12-17

API-currency + hardening pass (local/private; nothing uploaded).
Audited against Roblox best-practices (get_best_practices, 2026-12-15).
Studio was NOT opened/edited; nothing here is Studio-run.

- **DataService**: keys now `User_<UserId>` (configurable `KeyPrefix`)
  and every UpdateAsync transform returns `{ player.UserId }` as the
  userIds list, so Roblox automated RTBF deletion can match them.
  NOTE: renames the old `player_<id>` key; fine for an untested
  scaffold, a live game must migrate keys instead.
- **Leaderboard**: setup example uses UpdateAsync keep-higher instead
  of SetAsync (atomic under multi-server races).
- **Scaffold Main.server**: gameplay hand-off waits for
  `Player.Presence == Connected` (pre-roll ads) via `whenConnected`.
- **UiKit.IsTouchActive / MobileControlsUi**: use
  `UserInputService.PreferredInput` (falls back to last-input).
- **LootService.PaidRollsAllowed**: fail-closed PolicyService check
  for paid random items.
- **Remote validation**: length caps on recipeId/questId strings.
- Not changed (reviewed, already current): task library, no wait/
  spawn, no SetNetworkOwner anti-cheat, typed handlers.
- Known gaps: Server Authority mode, Input Action System and
  Character Controller Library not adopted (need Studio-side setup);
  TextService filtering not needed (no free player text in scaffold).
- Honest status: built + locally checked only (validate, selftest,
  check-luau, selene/luau-lsp where installed); NOT run in Studio.

## 1.10.0 — 2026-12-17

Round-6 depth pass (local/private; nothing uploaded). Placement,
a fail-closed intent gateway, spatial-hash queries, crafting +
buff-bar UI. Scaffold 20-remote contract unchanged; round-6
modules are optional add-ons (+2 remotes, 30 registered total).

- **New `examples/PlacementService.luau`** — server-authoritative
  building/tower placement: intent-only (buildableId + integer
  cell + rotation + requestId; never position/cost/owner),
  rotated-footprint occupancy + blocked path cells, per-player
  cap, build range from the server character, validate-then-
  charge-then-record, upgrade/sell with not-owner checks, sell
  refund from server-summed Invested (cells freed before the
  refund callback), bounded replay FIFO, Serialize/Load that
  re-validates rows and drops forged/stale placements.
- **New `examples/IntentGateway.luau`** — pure fail-closed front
  door for client intents: registered actions, exact arg count +
  kinds (string/number/integer/boolean/enum with caps/patterns),
  token-bucket rate checked before schema, nonce replay dedupe
  (bounded), decaying violation scores that report via callback
  and never kick, handler errors caught and never scored.
  Complements per-system validation; does not replace it.
- **New `examples/SpatialGrid.luau`** — pure XZ spatial hash:
  Insert/Move/Remove, QueryRadius into a caller-owned reused
  buffer with hard maxResults cap, Nearest without collect+sort,
  empty-cell cleanup, NaN/inf rejected at insert. Kills the
  towers x enemies x tick quadratic scan.
- **New UI: `CraftingUi.luau` + `BuffBarUi.luau`** — pooled recipe
  rows rendering the CraftingService snapshot with owned/needed
  counts, missing items named, exact success percentage and
  materials-lost-on-failure disclosed before the click, busy
  until next sync; pooled buff/debuff chips (debuffs first,
  stacks, expiry warning) with display-only countdown — the
  client never declares an effect over.
- **Validators deepened**: round-6 contract markers, gateway +
  spatial purity (no game services), placement handler must not
  touch a cost/price/owner argument, gateway must keep its
  fail-closed unknown-action drop; 4 new selftest mutations
  (11 total) covering placement ownership, gateway purity,
  crafting odds disclosure, spatial query surface.
- **Skills**: production gains placement/gateway ladders +
  integration order; security gains placement/gateway audit +
  fuzz pass; UI gains crafting/buff rules; performance gains
  spatial-query budgets.
- Honest status: built and structurally checked locally; NOT
  runtime-tested in Roblox Studio yet. First-test risks: strict
  type errors at the `any` seams (gateway varargs, placement
  Load rows), placement ghost-preview feel vs server cell truth,
  gateway rate defaults vs lag bursts on real connections,
  spatial cell-size tuning per genre, crafting row height with
  8 inputs + odds lines on small phones, buff chip readability
  at 12 active effects.

## 1.9.0 — 2026-12-17

Round-5 depth pass (local/private; nothing uploaded). Complete
game systems: crafting, daily rewards, enemy AI, delta
replication, minimap + daily UI; validators now mutation-tested.
Scaffold 20-remote contract unchanged; round-5 modules are
optional add-ons (+4 remotes, 28 registered total).

- **New `examples/CraftingService.luau`** — server recipes,
  intent-only (recipeId + dedupe requestId), station/level/
  counts/output-capacity validated before removal, refund on
  grant failure, disclosed `ConsumeOnFail` + injected roll,
  duplicate-input rejection at registration, bounded replay FIFO.
- **New `examples/DailyRewardService.luau`** — streaks on the
  server UTC calendar; client sends only "claim" (no date/streak
  argument exists), claim recorded before grant + claimId dedupe,
  grant-failure revert, validated load (future day clamps to
  already-claimed), honest reset labeling, no streak protection.
- **New `examples/EnemyAiService.luau`** — server NPC state
  machine (Idle/Patrol/Chase/Attack/Return/Dead), NO client verb,
  leash + per-think target re-validation (alive/in-game/LOS),
  damage only via `OnAttack` into combat, staggered round-robin
  thinks (`MaxUpdatesPerTick`) + distance-LOD rates (10/2/1 Hz),
  public `Tick()` + injected clock, model-destroy unregister.
- **New `examples/SnapshotDelta.luau`** — pure flat-snapshot
  delta replication: `Sanitize` (key/value caps, NaN/inf drop),
  `Diff`/`Apply`, `EstimateBytes` for PerfBudget network rows,
  latest-wins `NewCoalescer` with forced flush so final state
  is never stranded.
- **New UI: `MinimapUi.luau` + `DailyRewardUi.luau`** — pooled
  32-blip culled minimap rendering only already-replicated
  positions (a "where is everyone" remote would be a wallhack),
  rim-clamped quest/party hints, caller-owned ~10 Hz rate;
  7-day strip with honest UTC reset and no loss-pressure copy.
- **Structural checks deepened**: round-5 contract markers,
  EnemyAi must expose no remote, daily handler must not touch a
  date/streak argument, SnapshotDelta stays pure, legacy
  `wait/spawn/delay` banned, UI must not scan the world.
- **New `scripts/selftest.mjs`** — mutation-tests the validators:
  copies the tree, breaks one contract at a time (7 mutations),
  requires failure; positive control requires the clean tree to
  pass. Validators accept `ROBLOX_DEV_ROOT` for this.
- **Skills**: production-systems gains crafting/daily/enemy-AI/
  delta ladders; performance gains AI tick-LOD + delta budgets;
  security gains crafting-dupe/daily-clock/minimap-wallhack
  surfaces; UI gains minimap/daily rules.
- Honest status: built and structurally checked locally; NOT
  runtime-tested in Roblox Studio yet. First-test risks: strict
  type errors at the `any` seams, crafting refund when inventory
  is full of refunded inputs, daily grant/save atomicity wiring,
  enemy MoveTo pathing around obstacles (no pathfinding here),
  minimap feel at 10 Hz, delta byte estimate vs real wire size.

## 1.8.0 — 2026-12-17

Round-4 depth pass (local/private; nothing uploaded). Complete
game systems: status effects, loot/pity, seasonal leaderboards,
adaptive quality for weak phones, dialogue + leaderboard UI.
Scaffold 20-remote contract unchanged; round-4 modules are
optional add-ons (+4 remotes, 24 registered total).

- **New `examples/StatusEffectService.luau`** — server-authoritative
  buffs/debuffs with NO client verb (apply/extend/cleanse are
  server calls; client renders `StatusSync`): explicit stacking
  (`Refresh`/`Stack`/`ReplaceStronger` + `MaxStacks`), dispel
  types, `Cleanse`, `GrantImmunity`, per-stat modifier caps,
  clamped application scale, tick catch-up capped at 3, injected
  clock + public `Tick()`, opt-in clear-on-death, 10 Hz heartbeat.
- **New `examples/LootService.luau`** — server rolls with injected
  RNG and server-minted idempotent `rollId` (result recorded
  before grant; retries replay, never re-roll), disclosed odds
  (`GetOdds`) + pity with validated persistence
  (`Serialize`/`Load` clamped below threshold), ground drops as
  server records (owner window, server-distance pickup, expiry,
  claim-before-grant, full-inventory leaves drop unclaimed),
  pickup rate limit.
- **New `examples/LeaderboardService.luau`** — seasonal boards
  (weekly/monthly = separate OrderedDataStore keys, never wipes)
  behind an injected store (fake in tests, no live boards in
  Studio); client verb is only "show board X" — no score argument
  exists to forge; `MaxScore`/`MaxDelta`/monotonic sanity even for
  server submits, coalesced submits with flush-on-leave, cached
  top lists, server-resolved display names, pcall'd store calls
  degrading to stale/unavailable.
- **New `examples/AdaptiveQuality.luau`** — pure dynamic graphics
  scaler (Low/Mid/High/Ultra): windowed p95, hysteresis (2 bad
  windows down, 6 good + 20s cooldown up), headroom band,
  sanitized samples, manual `SetOverride` adaptation never
  fights. Graphics scale; gameplay never does.
- **New UI: `DialogueUi.luau` + `LeaderboardUi.luau`** — dialogue
  typewriter (tap-to-complete then advance, choices only after
  completion, reduced-motion instant mode, RichText slice
  escaping, generation-cancelled stale loops); leaderboard panel
  (pinned own row, loading/empty/unavailable as distinct states,
  honest season labeling, refresh cooldown = server rate limit).
- **Skills**: production-systems gains status/loot/leaderboard
  ladders + integration order; performance gains adaptive-quality
  protocol (thermal throttling, tier-change logging); UI gains
  dialogue/leaderboard polish rules; security gains round-4 audit
  surfaces; monetization gains paid-randomness odds/pity disclosure.
- **Structural checks deepened** (`scripts/check-luau.mjs`):
  round-4 contract markers per new module (dropping Cleanse/
  GetOdds/MaxDelta/SetOverride/etc. fails the check),
  AdaptiveQuality must stay pure, LootService must use injected
  RNG (no `math.random`), leaderboard client handler must never
  touch a score argument. `validate.mjs` requires the new files
  and README entries.
- Honest status: built and structurally checked locally; NOT
  runtime-tested in Roblox Studio yet. First-test risks: strict
  type errors at the `any` seams, OrderedDataStore adapter against
  a real board, pity persistence across rejoin, status tick damage
  routing through CombatService, adaptive tier feel on a real
  low-end phone, dialogue choice flow with gamepad.

## 1.7.0 — 2026-12-17

Round-3 depth pass (local/private; nothing uploaded). Complete game
systems: the missing trade/quest/anti-exploit layer, wired into the
scaffold and UI, with structural enforcement. Medium-effort execution
contracts unchanged.

- **New `examples/TradeService.luau`** — server-authoritative trading:
  intent-only remotes, versioned offers (any change clears BOTH
  confirmations; confirm carries the seen version — anti-swap-scam),
  ownership re-validated on change and at commit, split-entry and
  hostile-shape rejection, receiver-capacity dry-run, take-both →
  give-cross → persist-both commit, rollback + audit, invite/session
  expiry, distance checks, rate limit. Unique (uid) items rejected in
  v1 by design (uid-preserving transfer is a separate contract).
- **New `examples/QuestService.luau`** — progress from server events
  only (`RecordEvent`), idempotent claims (`questId:period` recorded
  before granting), Once/Daily(UTC)/Always repeatables, prereqs,
  validated load/serialize, injected clock for rollover tests.
- **New `examples/AntiExploitService.luau`** — movement + remote-flood
  violation scoring vs a server-known speed cap (never
  `Humanoid.WalkSpeed` as truth): sustained over-speed, teleport
  jumps, level flight; decaying score, flag-only default (no
  auto-ban), opt-in rubber-banding, `Exempt()` for server teleports/
  impulses/vehicles. Detection, not authority — stated in the header.
- **New `examples/PerfBudget.luau`** — mobile tier budgets (Low/Mid/
  High) as a pure module: `Evaluate` → PASS/FAIL/MEASURE per row
  (unmeasured never passes), `FormatReport`, per-system network
  ceilings incl. trade/quest snapshot rows.
- **New UI: `TradeUi.luau` + `QuestUi.luau`** — two-pane trade window
  with per-side confirmed state, expiry countdown and anti-scam
  version-change flash; quest tracker (claimable first) + claim
  panel with honest daily-reset labeling. Intent callbacks only.
- **`InventoryService.CanAdd`** dry-run capacity check (trade/shop
  pre-checks); unique-item Props now copied per instance (shared
  table let one enchant appear on every copy).
- **Scaffold wiring**: Trade/Quest/AntiExploit Init + GameService
  glue (asset movement, quest reward ledger in ProcessedGrants,
  drop blocked mid-trade, Exempt on server teleports, Kill/Win/
  PlayRound quest events), schema v4 (`Quests` + migration),
  ServerConfig quests/trade/anti-exploit tables with boot
  cross-checks, client TradeUi/QuestUi (T = invite nearest,
  J = quests), 20-remote contract in the scaffold README.
- **Structural checks deepened** (`scripts/check-luau.mjs`): multiline
  if-expressions no longer miscounted; bans `InvokeClient`,
  `loadstring`, `_G`/`shared`, `FireAllClients`; every `*Service`
  must show PlayerRemoving cleanup + double-init guard + trust-model
  header; every `OnServerEvent` handler must show rate/cooldown
  discipline; UI modules cannot touch server-only services;
  PerfBudget must stay pure; remote names are a unique registry and
  every scaffold-client remote must have a server creator (20).
- **Skills**: production-systems gains trade/quest/anti-exploit
  ladders and the Init-order contradiction with the scaffold is
  fixed (data Init last); security/performance/UI/scaffold skills
  document the new modules and audit questions.
- Honest status: built and structurally checked locally; NOT
  runtime-tested in Roblox Studio yet. First-test risks: strict type
  errors at the `any` seams, 2-player trade commit/rollback and
  disconnect timing, quest claim replay after rejoin, anti-exploit
  false positives on dash/knockback/high ping, trade offer picker
  is a demo cycle (replace with an inventory picker), tier budgets
  vs your actual weakest device.

## 1.6.0 — 2026-12-17

Medium-effort robustness pass (local/private; nothing uploaded).
Designed for Claude Opus at medium effort: quality workflow is now
structural, not dependent on the model choosing to be thorough.

- **Execution contract in all 21 entry points** (7 commands, 12 skills,
  2 agents): filled default-parameter table, numbered checklist with
  evidence per box, anti-skip rules, explicit N/A whitelist, hard GATE
  (e.g. untraced load/save path = INCOMPLETE; client-trusted value =
  FAIL; no runtime evidence caps quality scores at 3), and a mandatory
  closing checklist-status table + `Unverified:` line.
- **Optional language tightened** in quality-critical paths: library
  use now requires a recorded judgment-test decision; pure modules
  must take plain values and must be CI-tested; consumable pricing
  must anchor to session value.
- **README effort guidance**: medium = audits/single system/UI/tests;
  high = scaffold/data migration/shop/perf hunt; max = live data,
  duping incidents, repricing, pre-launch security audit. Escalate
  effort, never lower the gate.
- **Validator enforces the contract**: every command/skill/agent must
  carry the contract markers, README must carry effort guidance,
  CHANGELOG must name the current version.

## 1.5.0

- Complete game scaffold in `examples/scaffold/` — one coherent Rojo
  project (anime battlegrounds loop: join → profile → lobby → queue →
  team round → rewards; TD variant notes included) wiring the existing
  services + UI system instead of leaving them as separate modules:
  - `src/server/Main.server.luau` — single bootstrap: Init order
    (Inventory/Combat/Ability/Shop/Matchmaking/GameService), catalog
    registration with id cross-checks, `DataService.Init` last so
    `OnLoaded` never races uninitialized services, Robux id 0 =
    skipped with warning (never invent ids).
  - `src/server/ServerConfig.luau` — server-only truth (items,
    weapons, abilities, coin shop, rewards, match sizes, settings
    whitelist/clamps, schema migrations); `src/shared/GameConfig.luau`
    — display data only. Prices/damage never replicate as truth;
    shop display entries are sent down by the server.
  - New `Services/AbilityService.luau` — the server half of the
    hotbar: server-clock cooldowns, lazy-regen energy, unlock levels,
    Dash (server-facing impulse) / Heal / Nova (server radius query,
    team rule, target cap), authoritative `AbilityState` reply on
    every attempt.
  - New `Services/GameService.luau` glue — profile↔inventory
    persistence bridge (serialize on change, not on leave),
    `PlayerStateSync` snapshots, settings validation/clamping,
    idempotent grants recorded in the session-locked profile,
    XP/level curve, leaderstats, kill/win rewards + rating, round
    teleport/win-check (lobby = no PvP), consumables, capped
    expiring world drops, placeholder spawn pads on empty places.
  - `src/client/Main.client.luau` — single client bootstrap: builds
    HUD/hotbar/inventory/shop/settings/mobile/toasts + UiKit queue
    panel, exclusive menu manager, renders all snapshots, owns every
    `FireServer` in the client (screens stay remote-free), 10 Hz
    derived-energy display ticker.
  - Scaffold README: layout, copy step for canonical modules (no
    forks), boot rationale, complete 16-remote contract table.
- New `roblox-game-scaffold` skill: project shape, boot sequence,
  state-ownership map, loop wiring, extension rules, done checklist.
- `roblox-performance` deepened from guidance to budgets: mobile
  tiers (low/mid/high) with frame p95/hitch, memory, streamed
  instance, triangle, texture, particle, character and join-time
  budgets; per-system network budgets (msgs/s, KB/s) mapped to the
  scaffold remotes; server budgets (heartbeat, assemblies, raycasts,
  DataStore); repeatable profiling protocol (scripted scenario,
  weakest device, Developer Console, MicroProfiler labels, recorded
  summary lines); memory/leak hunting; battlegrounds/TD peak scenes;
  pre-ship, regression and join-time checklists. Budgets are labeled
  starting targets to validate on device, not platform limits.
- New `examples/PerfMonitor.luau` — zero-allocation ring-buffer frame
  sampler, p50/p95/p99/worst/hitches, throttled breach callback,
  client (RenderStepped) or server (Heartbeat). New
  `/roblox-dev:perf-audit` command (budget table pass/fail/measure,
  red-flag sweep, ranked fixes, measurement script).
- `scripts/check-luau.mjs` now walks `examples/` recursively
  (entry scripts `.server/.client` need no module return) and
  enforces scaffold wiring: client remotes only from
  `Main.client.luau`, no `ServerConfig` on client, no price/damage
  truth in shared config — negative-tested with probe modules.
  Validator requires scaffold files, checks copy-step sources exist
  and the Rojo tree maps real directories. 12 skills, 7 commands,
  18 examples + scaffold tree. Cross-checked: all 16 client remotes
  have server creators; item catalog ↔ display entries match.
- Honest status: built and structurally checked locally; NOT
  runtime-tested in Roblox Studio yet. First-test risks: strict type
  errors at the `any` seams, Rojo tree vs existing place services,
  2-player matchmaking/team flow, mobile multi-touch, real-id
  receipt flow, tier budgets vs your actual weakest device.

## 1.4.0

- New client UI system for an anime game in `examples/` — complete, typed
  (`--!strict`), self-contained modules with setup/trust-model headers.
  Screens render server snapshots and fire intent callbacks only; UI code
  never fires remotes or decides price/damage/ownership/cooldown truth:
  - `UiKit.luau` — theme tokens (anime navy/cyan/violet + rarity colors),
    responsive UIScale for fixed-size clusters only (clamped, user-scale
    multiplier), tween cancellation + pop/fade, Button (hover/pressed/
    disabled) and Bar (ghost damage drain) primitives, Maid cleanup,
    device-class/last-input detection, compact numbers, RichText escape.
  - `HudUi.luau` — health/energy/XP bars with color states and low-health
    vignette pulse, boss bar, pooled damage numbers (cap 40, crit/heal/
    player-damage styles, behind-camera skip), humanoid rebind on respawn.
  - `AbilityHotbarUi.luau` — slots + keybinds, server-remaining cooldown
    overlay/countdown (display only, press always sends intent), energy
    cost dimming, locks, charges, idle-zero-cost throttled update loop.
  - `InventoryUi.luau` — pooled grid, category tabs, search, rarity/
    equipped sort, detail pane, two-step drop; full-snapshot rendering
    paired with InventoryService, stale selection cleared.
  - `ShopUi.luau` — pooled cards, tabs, balance + affordability, confirm
    dialog with balance-after / R$ labeling, busy lock with 10s safety
    un-busy, fresh requestId idempotency key per confirmed purchase.
  - `SettingsUi.luau` — data-driven toggle/slider/segmented rows (audio,
    shake, damage numbers, lock-on, sensitivity, UI size, quality),
    mouse+touch slider drag firing on release, two-step reset, saved
    values validated against defaults.
  - `MobileControlsUi.luau` — right-side touch arc (attack/dash/skills/
    jump), hold/release phases with slide-off/menu-open release, context
    interact button, visibility by last input type (not TouchEnabled).
  - `ToastUi.luau` — 4-visible capped queue, identical-toast coalescing
    with xN counter, error preemption, overflow drops oldest info first.
- `roblox-ui` skill deepened: module/contract map, client wiring order,
  exact responsive scale rules (full-screen roots unscaled vs clamped
  cluster UIScale, breakpoints, 44px targets, safe areas), per-screen
  rules, UI failure-modes list.
- `roblox-quality-gate` failure gallery gains UI entries: device-class
  breakage, client UI deciding truth, instance churn/leaked connections,
  stuck input/lost gamepad focus. `roblox-ui-designer` agent and
  `/roblox-dev:ui-review` now audit against the reference system.
- `scripts/check-luau.mjs` extended with UI rules (no direct remote
  firing, Destroy cleanup required, AnchorPoint required, TextScaled
  needs constraints, no while-true loops, layers via UiKit.ScreenGui) —
  negative-tested with a deliberately bad module. Validator requires the
  8 new examples. 11 skills, 6 commands, 17 examples total.
- Honest status: modules are built and structurally checked locally; they
  have NOT been runtime-tested in Roblox Studio yet. First-test risks:
  Luau strict type errors on engine API shapes, CanvasGroup/UIScale
  interplay on panels, touch multi-touch feel, gamepad focus flow.

## 1.3.0

- New production system modules in `examples/` — complete, typed
  (`--!strict`), server-authoritative, self-contained with setup/trust-model
  headers (not stubs):
  - `DataService.luau` — session locking (atomic acquire, heartbeat,
    stale-steal, refuse-overwrite on lock loss), retry with backoff+jitter,
    schema versioning/migrations, template reconcile, autosave,
    save-on-leave, parallel BindToClose, kick-on-load-failure, Studio mock
    store with loud non-persistence warning.
  - `CombatService.luau` — intent-only swing remote (weaponId + swingId);
    server hitbox/range/facing/line-of-sight, cooldowns, lazy-regen
    stamina, damage falloff, server crit rolls, per-victim i-frames,
    replay guard, target cap, involved-only feedback, validated knockback.
  - `InventoryService.luau` — stackable counts + unique uid instances with
    props, equip slots (auto-unequip, load revalidation), weight/slot
    capacity, atomic all-or-nothing mutations, coalesced full-snapshot
    replication, serialize/deserialize with invalid-entry dropping.
  - `ShopService.luau` — server-only price catalog, bounded quantities,
    requestId idempotency, charge→grant→refund, single-owner
    `ProcessReceipt` with persisted per-player receipt dedupe and correct
    ordering per product type, gamepass ownership re-verification, audit
    events, catalog-checked purchase prompts.
  - `MatchmakingService.luau` — party system (leader queues all-or-nothing,
    expiring invites), FIFO queue, snake-draft team balancing on server
    rating, Waiting→Countdown→InRound→Intermission state machine,
    reserved-server teleport (access code never replicated) with
    failure fallback instead of stranded players.
- New skill `roblox-production-systems`: service lifecycle and dependency
  injection (no circular requires, one state owner per datum), RemoteEvent
  contract design (intent-not-facts, ids-not-objects, idempotency keys,
  contract versioning), validation ladder applied per system, bootstrap
  wiring order, performance shape.
- New skill `roblox-quality-gate`: spec-fidelity check before scoring
  (output must match what was asked), 0–5 rubric for correctness /
  security / performance / UX with hard thresholds and automatic failures
  (client-trusted values, data-loss/duping paths), evidence caps,
  pre-done checklist, failure-modes gallery (data loss, duping, remote
  spam, client-trusted damage, receipt double-grant, lock deadlock,
  inventory desync, split parties, budget exhaustion, BindToClose
  timeout, stamina desync) with cause/detection/fix, honest reporting
  language.
- New command `/roblox-dev:quality-gate <path>`: spec claims, forged-payload
  tracing, failure sweep, scored PASS/FAIL verdict.
- `roblox-architect` agent now designs to the production-systems contracts
  and gates its own designs.
- New `scripts/check-luau.mjs` structural check (block/bracket balance via
  comment/string-aware scanner, `--!strict`, no placeholders); validator
  extended for the new skills/examples/command and marketplace metadata
  version. 11 skills, 6 commands, 9 examples total.
- Honest status: modules are built and structurally checked locally; they
  have NOT been runtime-tested in Roblox Studio yet. First-test risks:
  Luau strict type errors on engine API shapes, GetPartBoundsInBox feel at
  ping, ProcessReceipt in a real place, reserved-server teleport flow.

## 1.2.0

- New skill `first-principles-generation`: the generation mindset —
  decompose any requested system/mechanic/map into primitives and
  parameters, understand the underlying math, build from scratch in Luau
  following the user's description with config-table parameters and seeded
  variation; why free models/asset packs/marketplace scripts are avoided
  (backdoors, quality, fit); when libraries ARE appropriate (engine APIs,
  auditable Wally infrastructure) vs hand-rolling gameplay; translating
  vague feel requests ("more fun", "harder", "faster-paced") into concrete
  parameter deltas; iterative build → playtest → tune loop.
- New skill `roblox-procedural-systems`: systems from scratch — procedural
  map/level generation (grid rooms + corridors, BSP, cellular automata
  caves, Wave Function Collapse basics, noise terrain, seeded RNG),
  custom movement (dash, double jump, wall-run, grapple with vector
  math), custom projectile physics (gravity arcs, per-step raycasting),
  procedural enemy AI (state machines, steering behaviors, perception,
  difficulty curves).
- New examples: `examples/ProceduralMap.luau` (seeded dungeon generator
  with connectivity proof and merged geometry) and
  `examples/CustomMovement.luau` (dash/double-jump/wall-run/grapple
  module, config-driven).
- README philosophy section now leads with first-principles generation;
  validator checks the new skills/examples. 9 skills total.

## 1.1.0

- New skill `roblox-security`: exploit prevention deep-dive — sanity-check
  ladder, token-bucket rate limiting, anti-teleport/speed validation with
  strikes and review, economy duping prevention (escrow, idempotency,
  audit ledger), RemoteEvent fuzzing defense, ban systems with evidence
  and appeals, and Luau validation schemas.
- New skill `roblox-testing`: TestEZ unit testing, mocking
  DataStore/clock/players, CI with Lune + Selene/StyLua, place versioning,
  staging places with isolated DataStores, analytics event design.
- New commands: `/roblox-dev:security-audit` (whole-game exploit audit),
  `/roblox-dev:test-gen` (TestEZ generation incl. failure paths).
- New examples: `examples/RateLimiter.luau` (complete token-bucket module)
  and `examples/DataValidator.luau` (declarative schema validator).
- Validator now checks the new skills/examples/commands and manifest
  version consistency.

## 1.0.0

- Initial release of the `roblox-dev` Claude Code plugin.
- Skills: `roblox-luau` (architecture, RemoteEvent security, DataStore
  patterns), `roblox-ui` (responsive scaling, safe areas, gamepad,
  localization), `roblox-performance` (profiling, budgets, pooling,
  streaming, replication), `roblox-monetization` (gamepasses, developer
  products, idempotent ProcessReceipt, ethical shop design, funnels),
  `roblox-rojo-wally` (Rojo mapping, Wally, Rokit toolchain, CI).
- Commands: `/roblox-dev:ui-review`, `/roblox-dev:datastore-audit`,
  `/roblox-dev:remote-audit`.
- Agents: `roblox-architect`, `roblox-ui-designer`.
- Marketplace manifest for `/plugin marketplace add 6afe/claude-code-roblox`.
- `scripts/validate.mjs` structure validator.
