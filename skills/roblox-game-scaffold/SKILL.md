---
name: roblox-game-scaffold
description: Complete Roblox game scaffold — one coherent Rojo project wiring UI, combat, abilities, data, inventory, shop and matchmaking together with a single server bootstrap, single client bootstrap, config split (shared display vs server truth), boot sequence and full remote contract. Use when starting a new game (anime battlegrounds, tower defense, arena), integrating separately-built systems, or reviewing whether a project's wiring/boot order is sound. Reference project in examples/scaffold/.
---

# Roblox Game Scaffold

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Loop | join -> profile -> lobby -> queue -> round -> rewards unless user names another |
| Bootstrap | single server + single client entry, Init order written in one file |
| Config split | server-only truth vs shared display data, never mixed |
| Robux ids | 0 = skipped with warning, never invented |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Lay out project shape (Rojo tree, service/client/shared boundaries)
2. [ ] Write boot sequence with Init order and DataService last
3. [ ] Fill the state-ownership map (who owns each truth)
4. [ ] Wire the full loop end to end
5. [ ] Add extension seams without breaking existing ones
6. [ ] Run the done checklist incl. catalog id cross-checks

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Matchmaking/shop rows only when the named loop provably excludes them. Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** A service initialized after data load can race OnLoaded, a price/damage value replicated as truth, or an invented asset/Robux id = FAIL; unwired loop step = INCOMPLETE
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


Companion to `roblox-production-systems` (the five services),
`roblox-ui` (the screens) and `roblox-rojo-wally` (the toolchain).
This skill is about the **seams**: how separately-correct systems
become one game without circular requires, boot races, duplicated
truth, or a client that quietly decides prices. Reference project:
`examples/scaffold/` — a playable anime battlegrounds loop
(join → profile → lobby → queue → team round → rewards) built from
the plugin's own examples plus `AbilityService` and `GameService`
glue. Adapt it; do not paste-and-forget.

## 1. Project shape

```
default.project.json        Rojo tree (+ streaming properties)
src/shared/                 ReplicatedStorage/Shared — DISPLAY data only
  GameConfig.luau           names, icons, keybinds, display cooldowns
src/server/                 ServerScriptService
  Main.server.luau          THE bootstrap (only Script that Inits)
  ServerConfig.luau         server-only truth: prices/damage/rewards/clamps
  Services/                 one ModuleScript per system + GameService glue
src/client/                 StarterPlayerScripts
  Main.client.luau          THE client bootstrap (only LocalScript)
  UI/                       UiKit + screens (render + intent callbacks)
```

Rules that keep the shape honest:

- **Two bootstraps total.** One server, one client. If a second
  Script/LocalScript appears, it is either a character script with a
  written reason or a bug. Boot order you can read in one file is
  boot order you can debug at 2 a.m.
- **Services never require each other.** Dependencies are injected
  callbacks from the bootstrap (`IsEquipped`, `GrantItem`, `OnHit`,
  `GetBalance`…). The dependency graph is the bootstrap file.
- **Glue gets its own service.** Profile↔live-state translation,
  state sync, settings validation, rewards, round hooks live in
  `GameService`, not smeared across the bootstrap. The bootstrap
  wires; the glue service behaves.
- **Config split by trust, not by topic.** Shared = what the client
  needs to render. Server = anything that decides an outcome.
  Display copies of price/cooldown are sent DOWN by the server in
  snapshots, never read from shared config by the server.

## 2. Boot sequence (server)

Order is load-bearing:

1. Require every service (no side effects on require).
2. `Init` gameplay services in dependency order — Inventory, Combat,
   Ability, Shop, Matchmaking, GameService. Each Init creates its
   own remotes under `ReplicatedStorage/Remotes`, connects
   `PlayerRemoving` cleanup, and asserts on double-init/bad config.
   Fail loud at boot, silent on the wire.
3. Register catalogs from `ServerConfig` and **cross-check ids**
   (every weapon has an item, every shop entry grants a known item,
   starter kit ids exist). A typo fails boot, not a purchase.
   Robux ids of 0 = not created yet: skip with a warning, never
   invent ids.
4. Register `DataService.OnLoaded`, then `DataService.Init` **last**.
   Init immediately loads profiles for present players; `OnLoaded`
   needs every other service alive. Data is first in importance,
   last in Init order.
5. `MarketplaceService.ProcessReceipt` is assigned exactly once, by
   ShopService. Grep for it before adding any monetization code.

Client mirror: wait for `Shared` + `Remotes` with timeouts (a missing
remote is a readable boot error, not an infinite yield), build
screens with intent callbacks, subscribe to snapshots, then input.
**Every `FireServer` in the client lives in the client bootstrap** —
screens fire callbacks. The client's whole network surface is then
auditable in one file, and UI modules stay remote-free (enforced by
`scripts/check-luau.mjs` in this plugin).

## 3. State ownership map

Exactly one owner per piece of state; everyone else asks or renders:

| State | Owner | Persistence | Client sees |
|---|---|---|---|
| Coins/level/xp/settings/perks | profile (`DataService`) via `GameService` | DataStore | `PlayerStateSync` snapshot |
| Items/equipped | `InventoryService` live, serialized into profile on change | profile | `InventorySync` snapshot |
| Weapon cooldown/stamina | `CombatService` | session | hit feedback only |
| Ability cooldown/energy | `AbilityService` | session | `AbilityState` replies |
| Prices/products | `ServerConfig` + `ShopService` | code | display entries in sync |
| Queue/teams/round state | `MatchmakingService` | session | `MatchmakingStatus` |
| Team attribute | `GameService` round hooks | session | replicated attribute |

The persistence bridge is the classic trap: live inventory must be
serialized back into `profile.Data` **on every change** (debounced),
because autosave/BindToClose persist the profile, and on
`PlayerRemoving` the inventory service may clean up before your save
handler runs. Continuous sync beats a leave-time scramble.

## 4. The loop, wired

- **Join**: profile loads (session lock) → inventory load → starter
  kit if `StarterGranted` false → leaderstats → lobby teleport →
  gamepass check → `PlayerStateSync`. Pending gamepass perks that
  resolved before load are queued and applied here.
- **Lobby**: no team attribute = nobody can damage anybody
  (`SameTeam`: nil == nil). Shop/inventory/settings work; queue via
  panel or keybind.
- **Round**: matchmaking snake-drafts teams → `OnRoundStart` sets
  team attributes, heals, teleports to `ArenaSpawns/TeamN` →
  combat/abilities resolve server-side → `CheckWin` polls alive
  teams (draw = 0) → `OnRoundEnd` rewards, rating, save, lobby.
- **Economy**: coin buys are idempotent by requestId; grants are
  idempotent by grantId recorded in the profile; Robux receipts
  grant → persist → `PurchaseGranted`. Balance changes only through
  `GameService.AddBalance` so leaderstats/sync/save never disagree.
- **Settings**: client sends (key, value); server whitelist-clamps
  from `ServerConfig.SettingsRules`, persists, echoes authoritative
  value in the next sync. Comfort only — never gameplay power.

Battlegrounds vs tower defense: same scaffold. TD swaps round hooks
for wave spawning, team spawns for base defense, and `CheckWin` for
base HP / waves cleared. Data, shop, UI, combat wiring unchanged —
that is the point of the seams.

## 5. Extending without breaking the seams

- **New system**: service module + Init in bootstrap + catalog in
  `ServerConfig` + display data in `GameConfig` + snapshot field or
  its own remote with a written contract + `PlayerRemoving` cleanup.
  If it needs another service, inject a callback; never require.
- **New screen**: UiKit module in `client/UI/`, intent callbacks,
  built by the client bootstrap, added to the exclusive menu manager.
  Screens render snapshots; they do not fetch.
- **New currency/item/ability**: catalog entry + display entry +
  cross-check assert. If the client can see a number, decide whether
  it is display (shared/sync) or truth (server) — never both.
- **Map work**: world contract by name (`LobbySpawn`,
  `ArenaSpawns/Team1|Team2`). Placeholder pads auto-create on an
  empty baseplate; real geometry replaces them without code changes.

## 6. Checklist before calling a scaffold done

- [ ] Fresh place + Rojo sync + Play: boot log clean, no warnings unaccounted for
- [ ] 2-player Studio test: queue → countdown → round → rewards → lobby
- [ ] Kill/ability/shop/settings flows exercised by the *second* player too
- [ ] Leave mid-round, rejoin: profile intact, no dupe, no stranded queue
- [ ] Exploit pass: fire every remote with forged args from a test client
- [ ] Mobile viewport + touch controls; gamepad menu flow
- [ ] Performance budgets checked (`roblox-performance`, `/roblox-dev:perf-audit`)
- [ ] Honest status stated: built/checked vs Studio-tested vs live-tested

## Round-3 systems in the scaffold

The scaffold now also wires TradeService, QuestService and
AntiExploitService end-to-end: server Init with GameService glue
(trade asset movement + capacity dry-run, quest reward ledger,
flag-only movement scoring with Exempt on every server teleport),
schema v4 (`Quests` in the template + migration), quests in
ServerConfig with catalog cross-checks at boot, TradeUi/QuestUi on
the client (T = invite nearest player, J = quest panel, tracker
always on), and a 20-remote contract. Unique weapons stay
untradable in v1 by design. When extending: new system = service
Init before DataService, catalog cross-checks in the bootstrap,
remote row in the scaffold README contract, client FireServer only
in Main.client.luau, and `node scripts/check-luau.mjs` green
(it verifies every client remote has a server creator).
