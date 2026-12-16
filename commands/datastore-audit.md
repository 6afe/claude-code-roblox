---
description: Audit Roblox DataStore code for data-loss risks — session locking, retries, save-on-shutdown, schema migration, and budget abuse
argument-hint: <path to DataStore/profile code>
---

# DataStore Audit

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
