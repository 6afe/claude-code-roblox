---
name: roblox-quality-gate
description: Quality gate for Roblox work — spec-fidelity check (does the output actually match what was asked), scored rubric for correctness, security, performance and UX with hard pass/fail thresholds, evidence requirements, and a failure-modes gallery (data loss, duping, remote spam, client-trusted damage, receipt double-grants) with cause, detection and fix. Use before declaring any system, feature or fix done, when reviewing generated code, or when something "works" but feels basic/wrong. Command form - /roblox-dev:quality-gate <path>.
---

# Roblox Quality Gate

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Evidence rule | score only what was run/traced/read, caps apply automatically |
| Pass bar | no dimension <3, Security >=4 with remotes/economy/data |
| Language | built/locally-checked/runtime-tested kept distinct, always |
| Verdict | PASS or FAIL, no partial pass |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Restate spec as checkable claims
2. [ ] Verify each claim with evidence
3. [ ] Attack every remote with forged payloads
4. [ ] Walk failure-modes gallery row by row
5. [ ] Score 0-5 per dimension under the caps
6. [ ] Apply hard gate
7. [ ] Report blockers + unverified + first-test risks

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Gallery rows only for provably absent system classes, reason per row. Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Any unverified claim, sub-threshold dimension, or data-loss/duping path = FAIL; softening a score to be polite is itself a gate violation
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


The failure this skill exists to prevent: output that runs, looks
plausible, and is quietly wrong — a combat system the client can forge,
a shop that double-charges on double-click, a "finished" feature that
doesn't match what was actually asked for. **Working once in Studio is
not done.** Run this gate, score honestly, and report the score with
the evidence. If the gate fails, the work is not done — say what failed
and fix it, don't soften the wording.

## 1. Spec fidelity first (before any scoring)

Restate what was asked, in the asker's terms, as checkable claims.
Then verify each claim against the actual output — not your intention.

- "Server-authoritative combat" → can the client influence damage,
  target, or hit confirmation at all? Try to forge it. If you can't
  point at the server check, the claim fails.
- "Handles purchases safely" → double-click, retry, crash-after-grant,
  rejoin-other-server: walk each path in the code.
- "Looks/feels like X" → compare against the reference, not against
  "a reasonable version". Basic/generic when specific was asked = fail,
  even if the code is clean.
- Every number in the ask (player counts, cooldowns, prices, sizes)
  appears in config with that value, or the deviation is stated.

Any spec claim unverified = gate fails, regardless of rubric scores.

## 2. Scoring rubric (0–5 per dimension)

Score what the **evidence** supports, not what the code intends.
Evidence = tests run, exploit attempts made, profiler numbers, code
paths walked. "Should work" caps a dimension at 2.

### Correctness
- 5: Edge cases handled and tested (leave mid-action, empty/full,
  concurrent calls, corrupt input); behaviour matches spec claims.
- 3: Happy path solid; some edges handled by inspection only.
- 1: Happy path only; known broken edges.
- 0: Doesn't do the thing asked, or breaks existing behaviour.

### Security
- 5: Full validation ladder on every remote; forged-input attempts
  actually tried and rejected; idempotency where money/items move.
- 3: Ladder present by inspection; not attack-tested.
- 1: Some validation; client-trusted values remain.
- 0: Client decides damage/price/ownership, or unvalidated remote
  mutates state. **Automatic gate failure at any total.**

### Performance
- 5: Measured (MicroProfiler/frame time/instance counts) within budget
  on a low-end target; no per-frame per-player loops; replication scoped.
- 3: Structurally sound (timestamp math, coalesced sync, pooled
  instances); unmeasured.
- 1: Per-frame loops, broadcast replication, unbounded instance creation.
- 0: Known frame-killer shipped anyway.

### UX
- 5: Feedback for every action (success, failure, cooldown, cost);
  works on phone + gamepad + desktop; failure states explain themselves
  ("not enough coins", not silence); no dead ends.
- 3: Works and gives basic feedback; one platform untested.
- 1: Silent failures, confusing states, tiny touch targets.
- 0: Player can get stuck, charged without goods, or kicked without reason.

### Data safety (scored inside Correctness, but gated separately)
Any path that can lose or duplicate player data/money without detection
= **automatic gate failure**, whatever the scores say.

## 3. Hard gate

Pass requires ALL of:
- Spec fidelity: every claim verified.
- No dimension below 3.
- Security ≥ 4 for anything touching remotes, economy, or data.
- No automatic-failure condition (security 0, data-loss path).
- Test status stated honestly: what ran where (unit tests, Studio
  playtest, live server), and what has never run.

Report format:

```
Quality gate: PASS/FAIL — Correctness 4 · Security 4 · Performance 3 · UX 3
Evidence: <tests/attempts/measurements actually done>
Unverified: <what has not run, and the first risk it hides>
```

Never round up. A 3 with honest evidence beats a claimed 5. If you
cannot gather evidence (no Studio access, no Luau runtime), score the
cap (≤3, security ≤3 without attack-testing) and say so.

## 4. Pre-done checklist

- [ ] Spec claims listed and each verified against output
- [ ] Every remote: type checks, rate cap, ownership, state, bounds
- [ ] Money/item movement idempotent; refund/rollback on partial failure
- [ ] PlayerRemoving cleanup for all per-player state
- [ ] Leave-mid-action, double-fire, spam, and rejoin paths walked
- [ ] DataStore: session lock, retries, autosave, BindToClose, migration
- [ ] No per-frame per-player loops; replication only to who needs it
- [ ] Failure feedback reaches the player; success feedback too
- [ ] Phone-sized UI / touch targets / gamepad if UI changed
- [ ] Config holds the tunables; no magic numbers, no client-read values
- [ ] Warnings/logs exist for the failure modes below (you can't fix
      what you can't see in production)

## 5. Failure-modes gallery

Cause → detection → fix. Check each that applies to the system at hand.

### Data loss (profile wiped / rolled back)
Cause: load failure treated as new player; two servers saving the same
profile (no session lock); save on shutdown missing; migration crash.
Detection: players report resets after updates/crashes; lock-steal and
load-failure warnings in logs; version field going backwards.
Fix: session locking + heartbeat + refuse-overwrite (DataService),
kick-on-load-failure, autosave + BindToClose, pure total migrations.

### Item/currency duping
Cause: grant-then-charge; trade without escrow; save race between two
servers; retry re-granting; drop/pickup both succeeding.
Detection: economy audit log anomalies (grants without matching
charges), sudden item supply inflation, duplicate uids.
Fix: charge → grant → refund; idempotency keys; escrow for trades;
session locks; audit every money/item movement with reason + ids.

### Remote spam / fuzzing
Cause: no rate cap; handler yields or does DataStore work per call;
error replies that leak validation logic.
Detection: server frame time spikes correlated with one player;
request-rate counters per remote.
Fix: token bucket / burst caps, cheapest checks first, silent drops,
never yield on unvalidated input. (`examples/RateLimiter.luau`)

### Client-trusted damage / hits
Cause: client sends target/damage/"I hit"; hitbox only on client.
Detection: impossible DPS, kills through walls, damage numbers that
don't exist in weapon defs.
Fix: intent-only payload; server hitbox + range/angle/LOS; server
cooldown/stamina. (CombatService)

### Receipt double-grant or lost purchase
Cause: two `ProcessReceipt` assignments; granting without dedupe by
PurchaseId; returning PurchaseGranted for unknown products; persist
failure after grant with non-idempotent grant.
Detection: duplicate items after rejoin; "paid, got nothing" tickets;
receipt retry warnings.
Fix: one owner; idempotent grant; persist-then-confirm ordering per
product type; unknown product → NotProcessedYet. (ShopService)

### Session-lock deadlock (player can't join anywhere)
Cause: lock never released on crash and no staleness; heartbeat slower
than stale threshold.
Detection: load waits timing out; same userId locked across servers.
Fix: heartbeat on autosave, stale threshold > 2× autosave interval,
bounded wait then clear message, steal-with-warning.

### Inventory desync (client shows what server denies)
Cause: delta replication with a missed update; client predicting
ownership; equip state stored in two places.
Detection: "I have it but can't use it" reports; snapshot mismatch logs.
Fix: full-snapshot sync to owner, server single source of truth,
auto-unequip on removal, revalidate equipped refs on load.

### Matchmaking split / stranded players
Cause: party queued member-by-member; teleport failure unhandled;
countdown continues below minimum; access code leaked.
Detection: party members in different matches; players stuck in
countdown UI; strangers joining reserved matches.
Fix: all-or-nothing party queue, state machine cancels below min,
teleport failure re-queues, access code server-only. (MatchmakingService)

### Autosave budget exhaustion
Cause: saving every few seconds per player; saving on every mutation;
receipt/leaderboard writes unbudgeted.
Detection: DataStore throttling warnings, saves failing under load.
Fix: autosave ≥60s, save promptly only after money moves, coalesce
writes, check request budget before non-critical writes.

### BindToClose timeout (shutdown saves lost)
Cause: sequential saves for a full server; unbounded retries in shutdown.
Detection: progress lost specifically on server shutdown/updates.
Fix: parallel saves with a deadline inside BindToClose, bounded retries,
autosave as the real safety net. (DataService)

### Stamina/cooldown desync (feels broken, isn't exploitable)
Cause: client and server both simulating regen with drift; UI showing
client state as truth.
Detection: "my swing didn't register" with server rejecting no_stamina.
Fix: server timestamp math as truth; client displays server-sent values
or mirrors with generous tolerance; never gate client animation on
exact stamina equality.

### UI breaks on a device class (phone/TV/gamepad)
Cause: offset-only layout, UIScale on a full-screen root, missing
AnchorPoint, TextScaled without floors, touch targets <44px after scaling.
Detection: device-emulator matrix (portrait phone, landscape, tablet,
ultrawide, ten-foot) — Studio window size proves nothing.
Fix: scale+AnchorPoint layout, UIScale only on fixed-size clusters with
clamped Min/Max, fixed TextSize inside scaled roots (roblox-ui skill).

### Client UI decides truth (price/damage/cooldown/ownership)
Cause: screen fires remotes with computed values, predicts ownership, or
gates input on a local cooldown timer that drifts from the server.
Detection: forge the payload / press during cooldown / buy with edited
price; UI modules containing FireServer at all is a smell.
Fix: intent callbacks only, full-snapshot rendering, server-sent remaining
cooldown as display-only countdown (examples/*Ui.luau shape).

### UI instance churn / leaked connections
Cause: grids and damage numbers create+destroy per update; reopening a
menu rebinds keys and stacks ScreenGuis; respawn duplicates HUD.
Detection: instance count climbs during loot/combo spikes; double-firing
buttons after reopen; memory growth across respawns.
Fix: pooled slots/labels with caps, one Maid per screen, ResetOnSpawn=false,
rebind instead of recreate.

### Stuck input / lost focus
Cause: touch hold never released (slide-off, menu open, death); gamepad
menu opens without SelectedObject or closes without restoring it.
Detection: charge ability stays on after opening inventory; console player
cannot move selection or back out.
Fix: release holds on slide-off/disable/close; explicit focus set/restore
and a menu stack owning Esc/B.

## 6. Honest reporting language

- "Built and locally checked" ≠ "tested in Studio" ≠ "proven live".
  Name the level you actually reached.
- List first-test risks: the specific things most likely to break when
  the user runs it (API shapes, physics ownership, teleport behaviour).
- If a dimension scored low for lack of evidence, say what evidence
  would raise it (a Studio playtest, an exploit attempt, a profile).
