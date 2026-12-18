---
description: Audit a Roblox game/system against measurable performance budgets — frame p95/hitches by mobile tier, instance/part counts, network replication per system, memory/leaks, per-frame work — with pass/fail per budget and a ranked fix list
argument-hint: <path to game/system code> [target tier: low|mid|high]
---

# Performance Audit

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Target tier | low (2-3 GB Android) unless argument overrides |
| Evidence | code audit only, device budgets stay MEASURE |
| Peak scene | max players + max simultaneous effects for the genre |
| Fix list | ranked by expected p95/hitch impact |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Inventory every cost shape in scope (instances, per-frame work, remotes, raycasts, DataStore writes)
2. [ ] Fill the budget table: budget / code evidence / PASS-FAIL-MEASURE per applicable budget
3. [ ] Run the red-flag sweep item by item
4. [ ] Name the genre peak scene and prove whether code caps it
5. [ ] Rank fixes with concrete caps/throttles/pooling numbers
6. [ ] Write the exact measurement script that converts every MEASURE to a verdict

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: A budget row only when the system class is provably absent from scope (state the search). Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Never verdict performance 'fine' from code reading; any applicable budget left blank or any MEASURE without device+scenario+threshold = INCOMPLETE
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


Audit the code in $ARGUMENTS against the `roblox-performance` skill
budgets. Default target tier is **low** (2–3 GB Android) unless the
argument says otherwise. This is a code audit: where a budget can
only be settled by measuring on a device, say exactly what to measure
(scenario, tool, threshold) instead of guessing a verdict.

## Process

1. **Inventory the costs.** List every system in scope and its cost
   shape: instances spawned (rate, pooling, caps), per-frame or
   per-heartbeat work, remotes (direction, frequency, payload,
   recipients), attributes changed in loops, raycasts, physics
   assemblies, DataStore writes.
2. **Budget table.** For each `roblox-performance` budget that applies
   (frame p95/hitches, streamed instances, triangles, texture memory,
   particles, network KB/s per system, server heartbeat, heap
   growth, join time), give: budget, evidence from code, verdict
   PASS / FAIL / MEASURE (with the exact measurement to run).
3. **Red-flag sweep.** Per-frame `GetDescendants`/full scans,
   `Instance.new`+`Destroy` churn without pooling, `FireAllClients`
   in loops, per-frame attribute changes, unanchored decoration,
   unthrottled NPC perception, UI refresh above 10 Hz for slow
   numbers, unbounded caches/queues, missing `PlayerRemoving`
   cleanup, streaming assumptions (`WaitForChild` without timeout).
4. **Genre peaks.** Battlegrounds: simultaneous ability VFX +
   damage numbers at max players. Tower defense: max NPCs alive +
   projectiles + health bars. Name the peak scene and whether the
   code caps it.
5. **Ranked fixes.** Order by expected p95/hitch impact, each with
   the concrete change (pool it, throttle to X Hz, batch the remote,
   anchor it, cap at N) — not "optimize this". Note any fix that
   changes gameplay feel and needs a design decision.

## Output

Budget table first, then red flags with file/line evidence, then the
ranked fix list, then the measurement script (device, scenario,
tools: Developer Console, MicroProfiler, `PerfMonitor` summary line)
that would turn every MEASURE into a verdict. Never call performance
"fine" from code reading alone — code audit finds budget risks,
devices settle them.
