---
description: Audit Roblox DataStore code for data-loss risks — session locking, retries, save-on-shutdown, schema migration, and budget abuse
argument-hint: <path to DataStore/profile code>
---

# DataStore Audit

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Scope | all persistence code reachable from $ARGUMENTS (requires included) |
| Severity | Critical/Major/Minor as defined below |
| Purchases | audited whenever ProcessReceipt or Robux code exists in scope |
| Fix mode | report only unless user asked for patches |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Inventory every DataStore call site and profile entry point
2. [ ] Trace load path incl. failure-after-retries outcome
3. [ ] Trace save path (autosave/leave/BindToClose/budget)
4. [ ] Check locking, schema version + migrations, JSON-safety and size caps
5. [ ] Check ProcessReceipt idempotency or record its proven absence
6. [ ] Write findings with failure scenario + fix sketch per finding
7. [ ] End with ship / ship-after-critical / do-not-ship verdict

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Purchases only when no receipt/Robux code exists in scope (cite the search). Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Any path that can overwrite real data with defaults, double-grant a purchase, or save without a lock = Critical and verdict is do-not-ship until fixed; an untraced load or save path = INCOMPLETE, never 'looks fine'
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


Audit the persistence code in $ARGUMENTS for ways players can lose data.
Read the code and anything it requires. Apply the DataStore patterns from
the `roblox-luau` skill. Data loss is the highest-severity bug class in a
Roblox game; review like it.

## Audit checklist

### Session locking
- Is a player's profile loaded by exactly one server at a time?
- Lock steal/expiry policy sane? Release on leave and on shutdown?
- Hand-rolled locking: flag it and recommend a proven profile library
  unless the implementation demonstrably handles crash/teleport races.

### Load path
- Failed load after retries: does it kick/no-save, or save defaults over
  real data? (The latter is a **critical** finding.)
- Retries bounded with backoff + jitter? `pcall` around every call?
- Template reconciliation: missing fields deep-filled, schema `Version`
  present with forward migrations for old saves?

### Save path
- Autosave interval for dirty profiles; save on `PlayerRemoving`;
  `game:BindToClose` handling for shutdown
- Yielding in `PlayerRemoving` assumed to complete (it may not)
- `UpdateAsync` transform functions pure (no side effects, safe to re-run)
- Only JSON-safe data stored; profile size bounded (processed-purchase logs
  pruned, inventories capped)

### Budget and throttling
- Writes batched/dirty-only, not every change or every frame
- Request budget awareness (`GetRequestBudgetForRequestType`) or at least
  save frequency that scales with player count
- OrderedDataStore/global writes not hammered per player action

### Purchases (if present)
- `ProcessReceipt` single assignment, idempotent on `PurchaseId`,
  persist-before-`PurchaseGranted`, `NotProcessedYet` on any failure

## Output format

Findings by severity (**Critical** = can lose/overwrite player data,
**Major** = loss under failure conditions, **Minor** = robustness/budget).
Each finding: location, the exact failure scenario (who loses what, when),
and the fix with a code sketch. End with a verdict: safe to ship, ship after
critical fixes, or do not ship. Be specific about scenarios — "add retries"
is not a finding; "load failure at line X saves the default template over an
existing profile" is.
