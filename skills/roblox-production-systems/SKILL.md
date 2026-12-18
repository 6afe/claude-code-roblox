---
name: roblox-production-systems
description: Production Roblox game systems — service architecture and lifecycle, RemoteEvent contract design, and the anti-exploit validation ladder applied per system (data, combat, inventory, shop/monetization, lobby/matchmaking). Use when building or wiring complete gameplay systems rather than single scripts, designing how services depend on each other, defining remote contracts, or reviewing whether a system is actually finished. Runnable reference modules live in examples/ (DataService, CombatService, InventoryService, ShopService, MatchmakingService).
---

# Roblox Production Systems

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Service pattern | Init/Start split, single bootstrap order |
| Remote contract | intent in, authoritative snapshot out, requestIds on mutating calls |
| Validation ladder | applied per system, no rung skipped for 'trusted' UI |
| Done | the section-6 definition, all rows |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Build the service on the standard pattern
2. [ ] Design remote contracts (args, returns, errors, idempotency)
3. [ ] Apply validation ladder per handler
4. [ ] Wire bootstrap order
5. [ ] Check performance shape (caps, batching, pooling)
6. [ ] Verify every 'done' row with evidence

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: A system row only when that system is provably out of scope. Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Client-trusted price/damage/ownership, missing idempotency on economy mutation, or persist-after-acknowledge = FAIL
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


Companion to `roblox-luau` (language/architecture basics) and
`roblox-security` (exploit classes). This skill is about **complete
systems**: the five every real game needs, how they wire together, and
the contract discipline that keeps them secure and debuggable a year in.
Reference implementations: `examples/DataService.luau`,
`CombatService.luau`, `InventoryService.luau`, `ShopService.luau`,
`MatchmakingService.luau`, `TradeService.luau`, `QuestService.luau`,
`AntiExploitService.luau` (movement/remote-flood scoring). Adapt them; do not paste-and-forget — read the
trust-model header of each before wiring.

## 1. Service pattern

One ModuleScript per system, server-only, in `ServerScriptService/Services`
(Rojo: `src/server/Services/`). Client counterparts are Controllers in
`StarterPlayerScripts`. Shared types/config that both sides need go in
`ReplicatedStorage/Shared` — and contain **no secrets, no prices that
matter, no anti-cheat thresholds you care about hiding**.

Every service follows the same lifecycle:

```lua
Service.Init(config)   -- once, from the single server bootstrap; asserts on double-init
Service.RegisterX(...) -- catalogs/defs, before players interact
-- callbacks injected via config: IsEquipped, GrantItem, OnHit, ...
```

Rules that prevent the usual rot:

- **One bootstrap script** (`ServerScriptService/Main.server.luau`) calls
  every `Init` in dependency order. Services never `require` each other
  directly — dependencies arrive as **injected callbacks** in config.
  This kills circular requires, makes each service testable with fakes,
  and makes the dependency graph readable in one file.
- **Init order**: every gameplay service first (Inventory, Shop,
  Combat, Matchmaking, Trade, Quest, AntiExploit, glue), catalogs
  registered, `DataService.OnLoaded` registered, and `DataService.Init`
  **last** — Init immediately loads profiles, and OnLoaded needs every
  other service alive. Data first in importance, last in Init order.
  Remotes are created by their owning service in Init, under
  `ReplicatedStorage/Remotes`.
- **State ownership**: exactly one service owns each piece of state.
  Balance lives in the DataService profile; ShopService moves it via
  callbacks but never caches a copy. Inventory owns items; Combat asks
  `IsEquipped`. Two owners = desync = duping.
- **Config, not globals**: tunables (cooldowns, prices, caps) live in
  the Init config or Register calls, never as magic numbers mid-function
  and never as values read from the client.
- **Fail loud in Init, silent on the wire.** Bad config asserts at boot.
  Bad remote input returns a reason code to your logs and nothing
  exploitable to the client.
- **Cleanup on PlayerRemoving** in every service that keys state by
  Player. Leaked per-player tables are a slow memory death on long-lived
  servers.

## 2. RemoteEvent contract design

Treat every remote as a published API with a hostile caller. For each
one, write the contract before the handler:

| Field | Example (`CombatSwing`) |
|---|---|
| Direction | client → server |
| Payload | `(weaponId: string, swingId: string)` — intent only |
| Never sent | target, damage, position, price, counts the client "has" |
| Rate budget | weapon cooldown server-side; spam dropped silently |
| Reply | `CombatHitFeedback` to involved players only |
| Error behaviour | silent drop + server reason code; no error oracle |

Contract rules:

1. **Intent, not facts.** The client says "I swing sword X", "I buy
   shopId Y", "queue me". The server derives targets, damage, price,
   eligibility. If a payload field is a fact the server could compute,
   delete the field.
2. **IDs, not objects.** Send `itemId`/`shopId`/`weaponId` strings that
   the server looks up in its own catalog. Never accept a table of stats,
   a price, or an Instance reference as proof of anything.
3. **Idempotency keys on anything that charges or grants.** Client
   generates a GUID per intent, reuses it on retry; server dedupes.
   Double-clicks and network retries are normal, not edge cases.
4. **Bound everything**: string lengths, quantity ranges, table sizes.
   `type()` checks first, always — remotes deliver `any`.
5. **Replies are minimal and addressed.** Result to the actor, feedback
   to the involved parties, snapshots to the owner. Broadcasting
   everyone's inventory/health to everyone is bandwidth waste and an
   information leak exploiters use (wallhacks read replicated state).
6. **Version the contract** when payloads change incompatibly
   (`ShopBuyV2`), because old clients linger in live servers during
   updates. Adding optional trailing args is safe; changing meaning is not.
7. **One remote per verb**, named `SystemVerb` (`InventoryRequest` with
   an action string is acceptable if the action set is closed and each
   action validates separately). No god-remote with free-form tables.
8. **RemoteFunction caution**: server→client calls can hang forever if
   the client never returns. Prefer paired RemoteEvents; if you must
   invoke the client, wrap with a timeout. Client→server RemoteFunctions
   are fine for request/response (shop catalog fetch) with full validation.

## 3. The validation ladder, applied per system

Generic ladder (from `roblox-luau`/`roblox-security`): type → rate →
ownership → state → distance/geometry → game rules → commit. What it
means concretely per system:

### Data (DataService)
- Session lock acquired atomically in `UpdateAsync`; heartbeat on
  autosave; steal only stale locks; save verifies lock ownership and
  **refuses to overwrite** if lost.
- Load failure = kick, never "play with defaults and save over the real
  profile". Newer-schema save on older code = refuse, don't downgrade.
- Migrations pure, sequential, total; reconcile fills missing keys,
  never deletes unknown ones.
- Profile data is JSON-shaped only; validate anything client-influenced
  (names, settings) before it enters `profile.Data`.

### Combat (CombatService)
- Client sends weapon + swing id. Server checks: equipped (ownership),
  cooldown (server clock), stamina (server state), replayed swingId.
- Hit resolution is server geometry: hitbox query, range, facing angle,
  line-of-sight raycast, per-victim i-frames, team rule, target cap.
- Damage, falloff, crit rolled/computed server-side. Knockback sent to
  the victim as a server-validated impulse (client-owned physics).
- Whiffing still costs cooldown/stamina — commit before resolving hits.

### Inventory (InventoryService)
- Stackables = counts; uniques = uid instances with props. Equip refs
  re-validated on load; auto-unequip when the last copy leaves.
- Mutations atomic: check slots/weight/stack cap first, all-or-nothing.
- Client requests carry refs only; slot comes from the item def, never
  the client. Full-snapshot replication to the owner, coalesced.
- Deserialize drops/clamps invalid entries (unknown ids, over-cap
  counts) with warnings instead of crashing or trusting the save.

### Shop & Robux (ShopService)
- Prices only in the server catalog; quantity bounded; requestId
  idempotency; charge → grant → refund-on-failure.
- `ProcessReceipt` has exactly one owner in the whole game. Grant
  idempotently by `PurchaseId`, persist the receipt, only then return
  `PurchaseGranted`. Unknown product → `NotProcessedYet`, never granted.
- Currency products: persist receipt before adding coins (the receipt
  record is the dedupe). Item products: grant must dedupe by grantId.
- Gamepasses: `UserOwnsGamePassAsync` server-side, cached, perk grant
  idempotent, re-verified after purchase prompt finishes.
- Prompt remotes only accept ids present in the server catalog.

### Trading (TradeService)
- Intent-only remotes (invite/accept/set-offer/confirm/cancel);
  offers re-validated against server ownership on every change AND
  at commit; split entries for one item are rejected.
- Anti-swap-scam: any offer change bumps the version and clears
  BOTH confirmations; confirm carries the version the player saw.
- Commit order: capacity-check both receivers (`InventoryService.
  CanAdd` dry-run) → take both sides → give cross → persist BOTH
  profiles. Give failure rolls back + audits with the tradeId.
- Block drop/sell while `IsTrading`; unique (uid) items need a
  uid-preserving transfer contract — v1 rejects them, never re-rolls
  props. Cross-server trading needs DataStore escrow; say so.

### Quests / progression (QuestService)
- Progress only from server events (`RecordEvent` in combat/round/
  shop code); the client's only verb is claim, re-checked server-side.
- Claim idempotent by `questId:period` recorded before granting;
  grant dedupes by claimId in the profile ledger. Daily = UTC day,
  reset disclosed in UI, no streak-protection dark patterns.
- Load validates against the registry (unknown dropped, clamped).

### Anti-exploit scoring (AntiExploitService)
- Server-observed movement vs a SERVER-KNOWN speed cap (never
  `Humanoid.WalkSpeed` as truth); sustained over-speed / teleport /
  level-flight accumulate a decaying score. Flag-only by default —
  no auto-ban from a score; rubber-banding is opt-in.
- Host calls `Exempt(player, seconds)` around teleports, respawns,
  impulses, vehicles. False-positive storm = missing Exempt call.
- Detection is not authority: server-owned outcomes (hitboxes,
  prices, ownership) are what make cheating unprofitable.

### Lobby / matchmaking (MatchmakingService)
- Intent-only remotes; party leader queues the party all-or-nothing;
  invites expire; one party + one queue slot per player.
- Single state-machine loop owns Waiting → Countdown → InRound →
  Intermission transitions; countdown cancels below minimum players.
- Teams by snake draft on server-held rating. Reserved-server access
  code never replicated or put in TeleportData. Teleport failure
  re-queues / falls back — never strands players in a dead countdown.

## 4. Wiring order (bootstrap sketch)

```lua
-- ServerScriptService/Main.server.luau
local DataService = require(Services.DataService)
local InventoryService = require(Services.InventoryService)
local ShopService = require(Services.ShopService)
local CombatService = require(Services.CombatService)
local MatchmakingService = require(Services.MatchmakingService)

-- 1. Init gameplay services with injected callbacks (Inventory, Shop,
--    Combat, Matchmaking, Trade, Quest, AntiExploit, glue). Callbacks
--    may reference services not yet Init'd: they only fire after boot.
-- 2. Register catalogs (items, weapons, shop, quests) + cross-check ids.
-- 3. DataService.OnLoaded(function(player, profile)
--        InventoryService.Load(player, profile.Data.Inventory)
--        QuestService.Load(player, profile.Data.Quests)
--        ShopService.CheckGamepasses(player)
--    end)
-- 4. DataService.Init({ Template = { Coins = 0, Inventory = {}, ... } })
--    LAST: Init loads profiles immediately; OnLoaded needs step 1 alive.
```

The profile is the persistence boundary: on save, write
`InventoryService.Serialize(player)` back into `profile.Data.Inventory`
(and likewise for any other service state) — services hold live state,
DataService holds durable state, the bootstrap translates.

## 5. Performance shape of these systems

- No per-frame loops per player. Stamina/cooldowns are timestamp math;
  autosave is one loop; matchmaking polls at 1 Hz; inventory sync is
  coalesced per frame and only on change.
- Hitbox queries happen per swing, not per frame. Raycasts only for
  candidates that already passed range/angle.
- DataStore budget: autosave ≥60s apart per player, save-on-leave,
  BindToClose. Receipt store writes only on purchase. If you add
  leaderboards/trading, budget them explicitly (`roblox-performance`).

## 6. What "done" means for a system

A system is not done when it works once in Studio. It is done when it
passes the `roblox-quality-gate` skill: spec fidelity, validation ladder
present, failure modes handled (leave mid-action, double-fire, crash,
retry, corrupt save), cleanup on leave, and honest test status. Run the
gate before declaring any of these systems finished.

## Round-4 systems (status effects / loot / leaderboards)

### Status effects (StatusEffectService)
- No client verb exists: apply/extend/cleanse are server gameplay
  calls; the client renders `StatusSync` only. Any remote that lets
  a client report its own buff/debuff state is a speed/damage
  exploit with UI paint on it.
- Stacking is a per-effect contract (`Refresh` / `Stack` /
  `ReplaceStronger` + `MaxStacks`), never an accident of table
  insertion. Modifier sums clamp per stat so stacked buffs cannot
  outrun the anti-exploit speed cap by design.
- Tick catch-up is capped (3) so a server hitch cannot burst a
  minute of DoT into one frame. Death-clear is opt-in
  (`ClearOnDeath`) because curses-through-respawn is a design
  choice, not a default.

### Loot (LootService)
- Roll on the server with a server-minted `rollId`; record the
  result before granting so retries replay, never re-roll. A
  client-chosen rollId is a re-roll oracle.
- Pity counters persist in the profile (`Serialize`/`Load`,
  validated and clamped below threshold on load) and odds + pity
  are disclosed via `GetOdds()` — mandatory if rolls are ever sold.
- Ground drops are server records: pickup re-checks distance from
  the server character position, owner window and expiry, claims
  before granting, and a full inventory leaves the drop unclaimed.

### Leaderboards (LeaderboardService)
- The client's only verb is "show board X" (rate-limited,
  registry-checked); scores come from server state. Sanity-check
  even server submits: finite, capped, `MaxDelta` jump limit,
  monotonic where the metric only rises.
- Seasons are new OrderedDataStore keys, never wipes; old seasons
  stay readable for payout. Coalesce submits, cache top lists,
  resolve display names server-side, pcall every store call and
  degrade to stale/unavailable instead of crashing round end.

### Integration order (round-4 modules are optional add-ons)
The scaffold's 20-remote contract is unchanged. Adding these
modules adds 4 remotes (`StatusSync`, `LootSync`,
`LeaderboardRequest`, `LeaderboardSync` — 24 registered total).
Init them after Combat/Inventory (status ticks deal damage through
combat; loot grants through inventory) and before DataService
loads profiles that carry pity counters. Leaderboard submits hook
round-end/quest-claim, never a client event.

## Round-5 systems (crafting / daily / enemy AI / delta replication)

### Crafting (CraftingService)
- Client sends recipeId + dedupe requestId only; inputs/output/
  station/level/chance are server registry truth. Validate counts
  AND output capacity (`CanAdd` dry-run) before removing anything;
  refund inputs if the grant fails. Duplicate input rows are
  rejected at registration (count-pass/remove-fail dupe shape).
- `ConsumeOnFail` + `SuccessChance < 1` is a gambling sink:
  disclose exact odds in UI before commit; roll via injected RNG.

### Daily rewards (DailyRewardService)
- Day = server UTC day number; the client verb is only "claim" —
  no date/streak argument may exist. Record claim before grant,
  dedupe by `daily:<day>`, revert on explicit grant failure, and
  wire grant+save atomically (same profile table). Forged future
  saves clamp to already-claimed. No paid streak protection.

### Enemy AI (EnemyAiService)
- No client verb; think on server positions, damage only through
  `OnAttack` into combat (which re-validates). Re-validate target
  every think (alive, in game, leash, LOS); leash returns home
  instead of dragging mobs across the map. `ForceAggro` is a
  server call and still re-validated next think.

### Delta replication (SnapshotDelta)
- Flatten state at the service boundary (Coins/Level/EquippedId),
  diff, coalesce latest-wins at a capped rate, force-flush on
  leave/round-end. Full-snapshot-on-every-change is a network
  budget failure at 20 players; estimate bytes, then verify in
  Developer Console. Deltas carry server truth only — encoding
  is not validation.

### Integration order (round-5 modules are optional add-ons)
Scaffold 20-remote contract unchanged; round-5 adds 4 remotes
(`CraftRequest`, `CraftSync`, `DailyRewardRequest`,
`DailyRewardSync` — 28 registered total). Init crafting/daily
after Inventory, before DataService loads profiles carrying
daily state; enemy AI after Combat; SnapshotDelta wraps existing
sync remotes, it does not add new ones.

## Round-6 systems (placement / intent gateway)
### Placement (PlacementService)
- Client sends buildableId + integer cell + rotation + requestId
  only; never a world position, cost, level or owner. Server proves
  rotated footprint fits, cells free/unblocked, per-player cap,
  server-character build range — then charges, then records.
- Sell refund = floor(server-summed Invested x SellRefundFraction);
  cells free before the refund callback runs (re-entrancy). Load
  re-validates saved rows against the live registry/grid and drops
  what no longer fits; a save row is a claim, not a placement.
### Intent gateway (IntentGateway)
- Register every client verb once: arg specs (string/number/
  integer/boolean/enum, caps, nonce), rate/burst, handler. Dispatch
  is fail-closed (unknown action / wrong shape / replay dropped
  before the handler), rate checked before schema, handler errors
  are not player violations. It guarantees the cheap ladder rungs;
  ownership/distance/economy stay in the handler's service.
### Integration order (round-6 modules are optional add-ons)
Scaffold 20-remote contract unchanged; round-6 adds 2 remotes
(`PlacementRequest`, `PlacementSync` — 30 registered total).
Init Placement after Economy (Charge/Refund), gateway in the
server bootstrap wrapping existing request remotes; SpatialGrid
is pure — one instance per radius class, no Init order.
