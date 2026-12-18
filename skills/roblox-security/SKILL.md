---
name: roblox-security
description: Exploit prevention deep-dive for Roblox games — sanity checks, rate limiting, anti-teleport/speed validation, economy duping prevention, RemoteEvent fuzzing defense, ban systems, and Luau data validation schemas. Use when hardening a game against exploiters, designing anti-cheat, investigating duping or cheating reports, or adding validation to server code.
---

# Roblox Security — Exploit Prevention

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Attacker model | full client control, any args, any rate, arbitrary movement |
| Ladder | rate -> type -> range -> ownership -> distance -> state on every remote |
| Economy | deduct before grant, no yield between check and mutate |
| Fuzz rule | handlers never error on garbage input |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Run sanity checks on every remote
2. [ ] Fuzz-defend handlers (nil/NaN/huge/wrong-type)
3. [ ] Add rate limits with strike counters
4. [ ] Validate movement server-side with tolerance + whitelist
5. [ ] Close economy duping paths (escrow, idempotency, caps, ledger)
6. [ ] Wire bans/admin server-side
7. [ ] Schema-validate remote input and DataStore loads
8. [ ] Sweep pitfalls

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Ban/admin rows only for a game with provably no admin surface (still state join-time ban check decision). Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Any duping path, client-trusted value, or erroring handler = FAIL with exploit written out; obscurity/hidden UI never counts as a control
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


The client is fully controlled by the exploiter: they can fire any
RemoteEvent with any arguments at any rate, read all client code, move
their character arbitrarily (the client owns character physics), and spoof
any value the client sends. Security is therefore **server-side validation
of everything**, plus detection for what cannot be prevented (movement).

Golden rule: **the client requests; the server decides.** The client sends
*intent* ("buy item X", "swing at target Y"), never *outcomes* ("give me
500 coins", "I dealt 999 damage").

## 1. Sanity checks on every remote

Every handler runs the ladder, in order, cheapest first:

1. **Rate limit** — token bucket per player per remote (see §3).
2. **Type check** — `typeof` every argument, including nested table
   fields. Cap string length and table size before iterating.
3. **Range check** — numbers finite (`x == x` rejects NaN), within sane
   bounds; ids exist in server catalogs.
4. **Ownership** — the target plot/pet/item/trade belongs to the caller.
5. **Distance / line of sight** — world interactions validated against the
   character's *server-side* position.
6. **State** — alive, in zone, has the item, enough currency, cooldown
   elapsed, reward not already claimed.
7. **Then** apply the effect using server-side values (price from catalog,
   damage from weapon stats), never client-supplied numbers.

```lua
--!strict
local function onBuyItem(player: Player, itemId: unknown, amount: unknown)
	if not RateLimiter.allow(player, "BuyItem", 5, 1) then return end
	if typeof(itemId) ~= "string" or typeof(amount) ~= "number" then return end
	if amount ~= math.floor(amount) or amount < 1 or amount > 100 then return end
	local item = Catalog[itemId]           -- server catalog, not client price
	if not item then return end
	local profile = Profiles.get(player)
	if not profile then return end
	local cost = item.Price * amount
	if profile.Data.Coins < cost then return end
	profile.Data.Coins -= cost             -- deduct BEFORE granting
	profile.Data.Inventory[itemId] = (profile.Data.Inventory[itemId] or 0) + amount
end
```

Use a schema validator (see `examples/DataValidator.luau`) instead of
hand-rolled checks so validation is declarative and testable:

```lua
local schema = Validator.schema({
	itemId = Validator.string({ maxLength = 64 }),
	amount = Validator.integer({ min = 1, max = 100 }),
})
local ok, data = Validator.validate(schema, { itemId = a, amount = b })
if not ok then return end
```

## 2. RemoteEvent fuzzing defense

Exploiters fuzz remotes with garbage: nils, huge tables, NaN, negative
amounts, other players' ids, strings where numbers belong. Defenses:

- **Never error on bad input.** An erroring handler is a DoS vector and
  leaks stack info. Validate and return silently (or log a strike).
- **Cap payload size.** Reject strings > a few KB, tables > ~100 entries,
  nesting > ~4 deep before walking them.
- **Whitelist, don't blacklist.** Accept only known item ids, known enum
  values, known action names. Unknown = reject.
- **Idempotency keys** for anything valuable: client sends a unique
  request id; server processes each id once (trade accept, claim reward,
  purchase). Replays become no-ops.
- **No RemoteFunction yields on the client.** Never `InvokeClient` for
  gameplay decisions; the client can hang or lie.
- **Strike system:** invalid requests increment a counter; repeated
  fuzzing escalates to kick/ban review (see §6). Legit clients almost
  never send invalid payloads, so a high invalid rate is a strong signal.

## 3. Rate limiting

Token bucket per (player, action): capacity = burst allowance, refill =
sustained rate. See `examples/RateLimiter.luau` for a complete module.

| Action class | Sustained | Burst |
|---|---|---|
| Combat swing / ability | match cooldown (e.g. 2/s) | 3 |
| Purchases / trades | 2/s | 5 |
| Chat-adjacent / emotes | 1/s | 3 |
| Data requests (inventory open) | 1/s | 2 |
| Anything that writes DataStore | as low as playable | 2 |

Also enforce **server-side cooldowns** for abilities: store
`lastUse[player][ability] = os.clock()` and reject early reuse — client
cooldown UI is cosmetic. Clean up per-player state on `PlayerRemoving`.

## 4. Anti-teleport / speed validation

Character physics is client-owned, so movement exploits (fly, speed,
noclip, teleport) cannot be fully prevented — only detected and
contained:

- **Server position sampling:** every 0.5–1s, compare
  `HumanoidRootPart.Position` delta against max plausible speed
  (WalkSpeed × time + tolerance for physics, vehicles, knockback,
  conveyor/moving platforms). Flag sustained violations, not single
  spikes (lag rubber-banding causes spikes for honest players).
- **Validate interactions by distance**, so a teleporter gains little:
  pickups, NPC talk, shop, quest turn-in all check server-side distance.
- **Server-authoritative zones:** entering a locked area requires the
  server to grant entry (door opens server-side; region checks on
  heartbeat). If a character is somewhere impossible, teleport them back
  to the last valid position rather than instantly banning.
- **Fall/void sanity:** characters below the map or inside solid geometry
  for several seconds get reset to spawn.
- **Whitelist legitimate fast movement:** vehicles, mounts, grapples,
  launch pads, admin commands, cutscenes — tag the character with an
  attribute (`MovementOverride`) the checker respects, set server-side.

```lua
-- Sketch: sustained-speed detection with tolerance and strike decay
local lastPos: { [Player]: { pos: Vector3, time: number, strikes: number } } = {}
local function checkMovement(player: Player)
	local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
	if not root or player:GetAttribute("MovementOverride") then return end
	local now = os.clock()
	local entry = lastPos[player]
	local pos = (root :: BasePart).Position
	if entry then
		local dt = now - entry.time
		local speed = (pos - entry.pos).Magnitude / math.max(dt, 0.01)
		local maxSpeed = 60 -- studs/s: WalkSpeed + physics tolerance, tune per game
		if speed > maxSpeed then
			entry.strikes += 1
			if entry.strikes >= 5 then
				Security.flag(player, "speed", speed) -- log + review, don't insta-ban
				entry.strikes = 0
			end
		else
			entry.strikes = math.max(0, entry.strikes - 1)
		end
	end
	lastPos[player] = { pos = pos, time = now, strikes = entry and entry.strikes or 0 }
end
```

Tune thresholds with real play: false positives punish honest players on
bad connections and are worse than missing subtle cheats.

## 5. Economy duping prevention

Duping = creating items/currency from nothing, usually via race
conditions, negative amounts, or save/load timing. Rules:

- **Single source of truth:** one server profile table per player; all
  mutations go through one service. Never keep copies in multiple scripts.
- **Deduct before grant, grant before acknowledge.** In trades, escrow
  both sides server-side, then swap atomically in one function with no
  yields (`task.wait`, DataStore calls) between check and mutation —
  yields are where races live.
- **No negative or fractional amounts** anywhere currency/items move
  (validator: integer ≥ 1). Negative-amount buy = infinite money.
- **Session locking** (see roblox-luau skill): one server owns the
  profile; a second join force-loads or waits, never both writing.
- **Trade window locking:** changing an offer resets both accept flags;
  final confirm re-validates ownership and amounts at swap time.
- **Audit ledger:** append-only log of valuable transfers
  (who/what/amount/when) to a separate DataStore or analytics; dupes
  show up as ledger imbalance and can be rolled back.
- **Caps:** max currency, max stack size; clamp on load and flag profiles
  that arrive over cap (already-duped data).
- **Rollback plan:** know how you will remove duped items (item instance
  ids / serial numbers on rare items make targeted removal possible).

## 6. Ban systems

- **Server-side ban store:** DataStore keyed by UserId with
  `{ reason, expiresAt, evidence, bannedBy }`; check on `PlayerAdded`
  before loading profile; kick with a clear message and appeal path.
- **Escalation ladder:** warning → kick → temp ban (1d/7d/30d) → permanent.
  Automated detection (speed strikes, fuzzing) feeds *review*, not
  instant permanent bans — except blatant cases (impossible values).
- **Evidence logging:** every flag stores timestamp, action, payload
  summary, and server job id. Bans without evidence cannot be appealed
  or audited.
- **Alt accounts:** you cannot reliably detect them; make new accounts
  start weak (progression gates) so ban evasion has low value. Roblox
  handles hardware/IP-level enforcement; do not collect personal data.
- **Admin commands:** server-side UserId allowlist, every admin action
  logged, no client-side admin UI gating (hidden UI ≠ security).
- **Appeals:** a form/Discord process where evidence is reviewed; unban
  is a DataStore delete, logged like the ban.

## 7. Data validation schemas

Define schemas once, reuse for remotes, DataStore load, and admin tools.
Validate on **load** too: saved data may be old, corrupted, or tampered
with via a past exploit — clamp numbers, drop unknown item ids, fill
missing fields from defaults (see migration in roblox-luau).

Schema primitives worth having: `string({minLength, maxLength, pattern})`,
`number({min, max, finite})`, `integer`, `boolean`, `enum({...})`,
`arrayOf(schema, {maxItems})`, `table({field = schema}, {allowUnknown})`,
`optional(schema)`. `examples/DataValidator.luau` implements these with
error paths (`inventory.sword.count: expected integer >= 0`).

## Pitfalls

- Trusting `player.Character` position for *granting* rewards without
  distance checks — teleporters farm everything.
- Checking currency on the client and deducting on the server (or worse,
  the reverse).
- Yielding between "check balance" and "deduct" — classic dupe race.
- Banning on a single detection spike; lag looks exactly like teleporting.
- Logging full payloads with player data to analytics — log summaries.
- Security through obscurity: renamed remotes, hidden folders, client
  "anti-exploit" scripts. Exploiters read client code; assume they know
  every remote name and argument shape.

## Checklist

- [ ] Every remote: rate limit → type → range → ownership → distance → state
- [ ] Prices/damage/rewards from server catalogs only
- [ ] Integer ≥ 1 for all amounts; NaN rejected
- [ ] No yields between check and mutate in economy code
- [ ] Idempotency keys on claims/trades/purchases
- [ ] Movement detection with tolerance, strikes, review — not insta-ban
- [ ] Ban store + evidence log + appeal path
- [ ] Schemas validate remotes AND loaded save data
- [ ] Admin actions allowlisted server-side and logged
- [ ] Fuzz test: fire each remote with garbage in a test place; no errors,
      no grants, strikes increment

## Round-3 reference modules (trade / movement / quests)

- `examples/TradeService.luau` — the anti-dupe/anti-scam shape:
  versioned offers (any change clears both confirmations, confirm
  carries the seen version), ownership re-checked at commit,
  receiver-capacity dry-run before taking either side, take-both →
  give-cross → persist-both, rollback + audit on give failure.
  Audit questions: can a player drop/sell mid-trade? (block via
  `IsTrading`) Can split entries bypass a count cap? (rejected)
  Can a disconnect mid-commit duplicate? (commit is one server step;
  persistence of both profiles is the host's OnCommitted duty.)
- `examples/AntiExploitService.luau` — movement scoring against a
  server-known speed cap with decay + flag-only default. Audit:
  every server teleport/impulse/vehicle path calls `Exempt`; the cap
  comes from server buff state, never `Humanoid.WalkSpeed`; scores
  feed review, not auto-bans. Remote-flood rejections should call
  `ReportRemote` so signals combine.
- `examples/QuestService.luau` — progress from server events only;
  claim idempotency (`questId:period`) recorded before granting.
  Audit: no client path can call `RecordEvent`; claim replay after
  rejoin grants nothing; daily rollover cannot double-claim.
- Structural enforcement: `scripts/check-luau.mjs` bans
  `InvokeClient`, `loadstring`, `_G`/`shared`, and `FireAllClients`
  in the reference modules, requires PlayerRemoving cleanup +
  double-init guard + trust-model header on every `*Service`, and
  requires visible rate/cooldown discipline on every
  `OnServerEvent` handler. A new service that fails these is not
  done, however good it feels in Studio.

## Round-4 surfaces (status / loot / leaderboards)

- Status effects: audit for any client path that applies, extends
  or cleanses. There must be none. Check modifier caps against the
  anti-exploit speed cap — a legal buff stack that outruns it
  trains your detector to ignore real speed hacks (use
  `AntiExploitService.Exempt`/cap-raise while buffed, deliberately).
- Loot: rollIds server-minted, result recorded before grant, pity
  load clamped. Ground-drop pickup re-checks server distance,
  owner window, expiry; claim-before-grant prevents double pickup
  races. Odds disclosed exactly (`GetOdds`), never rounded up.
- Leaderboards: no score argument exists on any client remote.
  `MaxScore`/`MaxDelta`/monotonic checks bound upstream bugs and
  exploits; season keys prevent reset-wipe griefing; display names
  resolve server-side (client names = impersonation).

## Round-5 audit surfaces
- Crafting: client-named ingredients/output = dupe; check
  validate-before-remove, capacity dry-run, refund paths,
  duplicate-input rows, replayed requestId, station distance
  from server position, disclosed fail odds.
- Daily rewards: any client date/streak argument = time machine;
  check server UTC day, claim-before-grant + claimId dedupe,
  future-save clamp, grant/save atomicity.
- Enemy AI: any client verb = cheat surface; check target
  re-validation, leash, damage routed through combat checks.
- Minimap: a "where is everyone" remote is a wallhack; blips
  must come from already-replicated models only.
- Delta replication: encoding is not validation — deltas of
  client-authored state are still client-authored.

## Round-6 audit surfaces
- Placement: client-sent world position/cost/owner = free towers
  anywhere; check integer cells, rotated-footprint occupancy,
  blocked path cells, per-player cap, build range from the SERVER
  character, charge-after-validate, sell refund from server
  Invested, not-owner on upgrade/sell, replayed requestId, and
  Load dropping forged rows instead of repairing them.
- Intent gateway: every remote verb registered with exact arg
  count + kinds + caps; unknown actions dropped (fail-closed),
  NaN/over-long strings/enum outsiders rejected before handlers,
  nonce replay bounded, violation scores decay and only report —
  kicking stays with the moderation ladder, and handler errors
  must never score against the player who tripped them.
- Fuzz pass: for each registered action send wrong count, wrong
  type, NaN, huge string, replayed nonce, 100x burst — the
  handler must run zero times and Stats must name each reason.
