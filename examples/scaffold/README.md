# Anime Battlegrounds — complete game scaffold

One coherent project wiring the plugin's production services and UI
system into a playable anime battlegrounds loop: join → profile loads
(session-locked) → starter kit → lobby → queue (M) → countdown →
team round in the arena → server-authoritative combat/abilities →
rewards → back to lobby, with inventory, coin shop, Robux prompts,
settings persistence, player trading (T), quests (J + tracker),
flag-only anti-exploit movement scoring and toasts throughout. Elimination is sticky:
knocked-out players respawn in the lobby, not back into the arena. Tower-defense variant:
keep everything, swap MatchmakingService's round hooks for wave
spawning — data/shop/UI/combat wiring is identical.

## Layout (Rojo)

```
default.project.json          Rojo tree: server/client/shared + streaming
src/
  shared/GameConfig.luau      display data ONLY (replicates): names, icons,
                              ability labels/keybinds, display cooldowns
  server/
    Main.server.luau          THE bootstrap: Init order + catalog registration
    ServerConfig.luau         server-only truth: prices, damage, rewards,
                              settings clamps, Robux ids (never replicates)
    Services/
      AbilityService.luau     server cooldowns/energy/effects (hotbar's server half)
      GameService.luau        glue: profile sync, settings validation,
                              idempotent grants, XP, round flow, drops
      + copy in: DataService, CombatService, InventoryService,
                 ShopService, MatchmakingService, TradeService,
                 QuestService, AntiExploitService (from ../../)
  client/
    Main.client.luau          THE client bootstrap: builds all screens,
                              owns every FireServer, renders snapshots
    UI/
      + copy in: UiKit, HudUi, AbilityHotbarUi, InventoryUi, ShopUi,
                 SettingsUi, MobileControlsUi, ToastUi, TradeUi,
                 QuestUi (from ../../examples/)
```

Copy step (from the plugin root):

```bash
cd examples/scaffold
cp ../DataService.luau ../CombatService.luau ../InventoryService.luau \
   ../ShopService.luau ../MatchmakingService.luau ../TradeService.luau \
   ../QuestService.luau ../AntiExploitService.luau src/server/Services/
mkdir -p src/client/UI
cp ../UiKit.luau ../HudUi.luau ../AbilityHotbarUi.luau ../InventoryUi.luau \
   ../ShopUi.luau ../SettingsUi.luau ../MobileControlsUi.luau \
   ../ToastUi.luau ../TradeUi.luau ../QuestUi.luau src/client/UI/
rojo serve   # then connect the Rojo plugin in Studio and press Play
```

The copies are deliberate: the scaffold references the canonical
modules instead of forking them, so a fix to `examples/ShopService.luau`
is a re-copy, not a merge. In your real game repo, commit the copies
and delete this step.

## Boot sequence (why the order is what it is)

Server (`Main.server.luau`): require all → Init Inventory, Combat,
Ability, Shop, Matchmaking, AntiExploit, Quest, Trade, GameService
(each creates its remotes) →
register catalogs from `ServerConfig` with cross-checks → register
`DataService.OnLoaded` → `DataService.Init` **last**, because Init
immediately loads profiles and `OnLoaded` needs every other service
alive. `ProcessReceipt` is assigned exactly once, by ShopService.

Client (`Main.client.luau`): wait for `Shared` + `Remotes` (timeout =
readable boot error) → build screens with intent callbacks → subscribe
to snapshots → input. Every `FireServer` in the client lives in this
one file; screens render server state and fire callbacks only.

## Remote contract (complete surface)

| Remote | Dir | Payload | Server validation |
|---|---|---|---|
| `CombatSwing` | C→S | weaponId, swingId | equipped, cooldown, stamina, hitbox/LOS |
| `CombatHitFeedback` | S→involved | damage, crit, position / damageTaken | — |
| `CombatKnockback` | S→victim | Vector3 impulse | server-derived direction |
| `AbilityActivate` | C→S | abilityId | level, cooldown, energy, alive, rate |
| `AbilityState` | S→owner | ok, reason, cooldownRemaining, energy | — |
| `AbilityImpulse` | S→owner | Vector3 dash impulse | server facing |
| `InventoryRequest` | C→S | action, ref, count? | ownership, slot rules, rate |
| `InventorySync` | S→owner | full snapshot | — |
| `ShopBuyWithCurrency` | C→S | shopId, quantity, requestId | server price, idempotency, refund |
| `ShopBuyResult` | S→buyer | ok, reason | — |
| `ShopPromptPurchase` | C→S | kind, id | id must be in server catalog |
| `MatchmakingRequest` | C→S | action, arg? | party leader, queue state, rate |
| `MatchmakingStatus` | S→each | state, seconds, queued, inQueue | no ratings/access codes |
| `PlayerStateSync` | S→owner | coins, level, xp, settings, shop display, energy | — |
| `SettingsRequest` | C→S | key, value | whitelist + clamp, rate |
| `ToastNotice` | S→owner | kind, title, body | — |
| `TradeRequest` | C→S | action, arg? (invite userId / offer / confirm version) | distance, ownership, tradable, version, rate |
| `TradeSync` | S→both traders | offers, confirmed flags, version, expiry | no other players' state |
| `QuestRequest` | C→S | "Claim", questId | completion + period re-checked, idempotent |
| `QuestSync` | S→owner | quest list snapshot | — |

## Configuration

All balance in `src/server/ServerConfig.luau`: items, weapons,
abilities, coin shop, rewards, match sizes, settings clamps.
Developer product / gamepass ids ship as `0` = skipped with a boot
warning; create them in Creator Dashboard and paste real ids.
Display names/icons/keybinds in `src/shared/GameConfig.luau`.
World contract: `Workspace/LobbySpawn` + `Workspace/ArenaSpawns/Team1|Team2`
pads — placeholder pads are auto-created if missing, replace with
your map. Streaming is enabled in the Rojo tree; see the
`roblox-performance` skill for budgets before building a big map.

## Trust model in one paragraph

The client sends intent (ids + idempotency keys) and renders
snapshots. Prices, damage, cooldowns, energy, XP, team assignment and
settings clamps are server state in `ServerConfig`/services. Lobby
players cannot damage each other (`GameService.SameTeam`: both teams
nil = same team). Grants are idempotent by grantId recorded in the
session-locked profile. Settings are comfort-only and clamped.
Trading is versioned-offer escrow (swap = both confirms reset;
unique weapons untradable in v1); quest progress comes from server
events only; movement scoring is flag-only with Exempt on server
teleports — detection, not authority.

## Honest status

Built and structurally checked locally (`scripts/check-luau.mjs`
walks this tree recursively, including wiring rules: client remotes
only from `Main.client.luau`, no `ServerConfig` on the client, no
price/damage truth in shared config). **Not runtime-tested in Roblox
Studio yet.** First-test risks: Luau strict errors at the `any` seams,
Rojo tree vs. your place's existing services, teleport/respawn feel,
mobile multi-touch with the default thumbstick, receipt flow with
real product ids, 2-player trade commit/rollback, quest claim
replay after rejoin, anti-exploit false positives on dash/knockback. Test with 2+ players (Studio test tab) — solo play
cannot exercise matchmaking, team rules or session locking.
