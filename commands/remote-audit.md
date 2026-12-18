---
description: Audit Roblox RemoteEvents/RemoteFunctions for exploit surface — unvalidated arguments, client-trusted values, missing rate limits, and ownership/distance checks
argument-hint: <path to server code or remotes folder>
---

# RemoteEvent Exploit Audit

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Scope | every RemoteEvent/RemoteFunction handler reachable from $ARGUMENTS, none sampled |
| Attacker model | full client control, any args, any rate |
| Clean handlers | explicitly marked Low/clean, never omitted |
| Fix mode | patched handler sketch per Critical/High finding |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Enumerate every handler before judging any
2. [ ] Run all 9 checks (type, client-trusted values, rate, ownership, distance/LoS, state, admin gating, RemoteFunction hazards, info leaks) per handler
3. [ ] Write the plain-language exploit for each finding
4. [ ] Emit the risk table covering 100% of handlers
5. [ ] Give patched handlers for Critical/High
6. [ ] End with the 3 fixes closing the most surface

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: None for the 9 checks; a check may be marked clean only with the validating code cited. Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** A handler not in the table = audit INCOMPLETE; any client-trusted price/damage/reward or missing rate limit on a mutating remote = at least High, never downgraded for obscurity
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


Audit every RemoteEvent/RemoteFunction handler in $ARGUMENTS as an attacker
would: assume the client is fully controlled by an exploiter who can fire
any remote with any arguments at any rate. Apply the validation ladder from
the `roblox-luau` skill.

## For each remote handler, check

1. **Type validation** — every argument `typeof`-checked before use,
   including nested table fields; strings/tables size-capped.
2. **Client-trusted values** — prices, damage, rewards, amounts, target
   stats, or positions taken from the client instead of server catalogs/state.
3. **Rate limiting** — per-player cooldown/token bucket; what happens at
   1,000 fires/second?
4. **Ownership** — can a player modify another player's plot/pet/vehicle/
   inventory/trade by passing their ids?
5. **Distance & line of sight** — world interactions (pickups, NPCs, doors,
   hits) validated against the character's server-side position.
6. **State checks** — alive, in-zone, has-item, enough currency, not already
   claimed (one-time rewards re-claimable?).
7. **Admin/debug remotes** — gated by server-side UserId allowlist, not by
   hidden UI.
8. **RemoteFunction hazards** — server yielding on `InvokeClient`; client
   invoking expensive server functions without limits.
9. **Information leaks** — remotes that return other players' data, full
   inventories, or server state the client doesn't need.

## Output format

A table first: remote name | risk (Critical/High/Medium/Low) | one-line issue.
Then details per finding: the exploit in plain language ("fire BuyItem with
a negative amount to gain coins"), the vulnerable code location, and the
patched handler following the validation ladder. End with the three fixes
that close the most exploit surface. If a handler is properly validated,
mark it Low/clean in the table — an honest clean bill matters as much as
findings.
