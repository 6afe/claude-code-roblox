---
description: Run the quality gate on a Roblox system/feature — spec-fidelity check, scored rubric (correctness, security, performance, UX) with hard pass/fail thresholds, failure-modes sweep, honest evidence report
argument-hint: <path to system/feature code> [what was asked for]
---

# Quality Gate

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Scope | exactly $ARGUMENTS plus its remotes/data paths |
| Scoring caps | no runtime evidence caps every dimension at 3, no attack trace caps Security at 3 |
| Pass bar | no dimension <3 and Security >=4 when remotes/economy/data touched |
| Fix mode | report only unless user asked for fixes |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Restate the ask as checkable spec claims
2. [ ] Verify each claim against code/output with file:line evidence
3. [ ] Write and trace a forged payload for every remote in scope
4. [ ] Walk the full failure-modes gallery (handled/exposed/N-A with reason)
5. [ ] Score Correctness/Security/Performance/UX from gathered evidence only
6. [ ] Apply the hard gate and emit PASS or FAIL with blockers

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Gallery rows only for system classes provably absent (say why, per row). Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Unverified spec claim, any dimension <3, Security <4 on remote/economy/data work, or any data-loss/duping path = FAIL; missing evidence lowers the score, it never gets assumed away
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


Gate the work in $ARGUMENTS before anyone calls it done. Apply the
`roblox-quality-gate` skill in full. Do not soften scores to be polite;
a failed gate with a fix list is the useful outcome.

## Process

1. **Spec fidelity.** Restate what was asked (from the argument or the
   conversation) as checkable claims. Verify each against the code/output
   itself — point at the server check, the config value, the handled
   path. Unverified claim = gate fails; list it first.
2. **Attack it.** For every RemoteEvent/RemoteFunction in scope, write
   the forged payload an exploiter would send (wrong types, huge
   numbers, other players' ids, spam, replayed requestIds) and trace
   whether the handler rejects it, and at which ladder rung.
3. **Failure sweep.** Walk the gallery in the skill for the systems in
   scope: data loss, duping, remote spam, client-trusted values,
   receipt handling, lock deadlock, desync, stranded players, budget,
   shutdown saves. For each: handled (cite code), exposed (cite code),
   or not applicable (say why).
4. **Score.** Correctness / Security / Performance / UX, 0–5 each, by
   evidence actually gathered. No Studio/runtime evidence caps
   dimensions at 3; no attack-tracing caps Security at 3.
5. **Verdict.** Apply the hard gate: spec verified, no dimension < 3,
   Security ≥ 4 if remotes/economy/data are touched, no data-loss or
   duping path. PASS or FAIL, no "mostly passes".

## Output

```
Quality gate: PASS/FAIL — Correctness X · Security X · Performance X · UX X
Spec claims: <each claim: verified / failed, with evidence>
Blockers: <numbered, file:line, concrete fix for each>
Evidence gathered: <what was actually run/traced>
Unverified: <what has never run + first-test risks>
```

Fix blockers if asked to; otherwise report and stop. Never declare the
work done, ready, or proven beyond the evidence gathered.
