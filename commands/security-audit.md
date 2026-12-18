---
description: Full exploit-prevention audit of a Roblox game — remotes, economy, movement, bans, and validation schemas
argument-hint: <path to server code>
---

# Security Audit

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Scope | whole server code in $ARGUMENTS (not only remotes) |
| Attacker model | full client control + arbitrary movement + readable client code |
| Areas | all 7 below, clean areas marked clean with evidence |
| Output ends with top-3 fixes + fuzz outline + detection gaps, always |  |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Audit remote surface against the full validation ladder
2. [ ] Audit economy integrity (deduct-before-grant, no yield between check and mutate, escrow, caps, ledger)
3. [ ] Audit movement validation + legitimate-movement whitelist
4. [ ] Audit fuzz resilience (nil/NaN/huge/wrong-type never errors a handler)
5. [ ] Audit bans/admin (server allowlist, evidence log, appeal)
6. [ ] Audit DataStore-load schemas
7. [ ] Audit information leaks
8. [ ] Emit risk table + exploits + patches + fuzz outline + logging gaps

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: An area only when its system class is provably absent (cite the search); economy/movement are N/A only for a game with provably neither. Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Any duping path, client-trusted economy value, or handler that errors on garbage input = Critical/High with a concrete exploit; an unaudited area = INCOMPLETE, not assumed clean
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


Audit the server code in $ARGUMENTS as an exploiter with full client
control: any RemoteEvent fired with any arguments at any rate, arbitrary
character movement, all client code readable. Apply the `roblox-security`
skill. This is broader than `/roblox-dev:remote-audit` — cover the whole
game, not just remote handlers.

## Audit areas

1. **Remote surface** — every handler runs rate limit → type → range →
   ownership → distance → state; prices/damage/rewards from server
   catalogs; payload size caps; idempotency on claims/trades/purchases;
   no `InvokeClient` yields for gameplay decisions.
2. **Economy integrity** — single profile source of truth; deduct before
   grant; no yields between check and mutate; integer ≥ 1 amounts;
   trade escrow + accept-reset on offer change; currency/item caps;
   transfer ledger; session locking.
3. **Movement** — server position sampling with tolerance and strikes;
   distance validation on pickups/shops/quests; locked zones enforced
   server-side; legitimate fast-movement whitelist (vehicles, pads).
4. **Fuzzing resilience** — handlers never error on garbage input
   (nil/NaN/huge tables/wrong types); whitelist enums and ids; strike
   counter for repeated invalid payloads.
5. **Bans & admin** — server-side ban store checked on join; evidence
   logging; escalation ladder; admin allowlist server-side, actions
   logged; appeal path exists.
6. **Data validation** — schemas on remote input AND on DataStore load
   (clamp, drop unknown ids, migrate); corrupted/tampered saves cannot
   crash or enrich a profile.
7. **Information leaks** — remotes/replication exposing other players'
   data, hidden state, or future content the client doesn't need.

## Output format

Start with a risk table: area | finding | severity (Critical/High/
Medium/Low) | one-line exploit. Then per finding: the exploit in plain
language ("fire TradeAccept twice during the yield to duplicate the
sword"), code location, and the patched code. Mark clean areas as clean —
an honest clean bill matters. End with: (1) the three fixes closing the
most exploit surface, (2) a fuzz-test script outline to verify the fixes
in a test place, (3) detection/logging gaps to close so the next exploit
is visible in analytics instead of player reports.
