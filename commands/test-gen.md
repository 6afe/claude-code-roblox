---
description: Generate TestEZ unit tests for a Luau module, including edge cases and failure paths with mocks
argument-hint: <path to module>
---

# Generate Tests

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Framework | TestEZ in the project's existing layout (create <Module>.spec.luau beside tests if none) |
| Determinism | seeded RNG, injected clock, fresh mocks, zero real DataStore/network |
| Coverage target | every public function: happy + boundary + exploit-shaped + failure path |
| Engine-bound code | staging smoke recommendation, never brittle mocks |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Read the module and list public API, dependencies, side effects
2. [ ] Classify pure / service / engine-bound and name testability blockers
3. [ ] Write happy-path tests per public function
4. [ ] Write boundary tests (0, 1, max, max+1, empty, nil)
5. [ ] Write exploit-shaped and failure-path tests (negative/NaN/huge/wrong-type, DataStore error, lock held, old schema)
6. [ ] Write state-transition tests with fake clock
7. [ ] Report covered vs deliberately-not-covered + exact run command

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Engine-bound behavior only, and only when replaced by a named staging smoke test. Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Tests that need real DataStore/network, share mutable state, or assert implementation instead of rules = FAIL; a public function with no test and no stated reason = INCOMPLETE
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


Write TestEZ tests for the module in $ARGUMENTS, following the
`roblox-testing` skill.

## Process

1. **Read the module first.** Identify its public API, dependencies
   (DataStore, clock, RNG, catalogs, Players), and side effects. If it
   reaches for globals (`game:GetService`, `os.time`, `math.random`)
   inside logic, note the testability problem and propose the minimal
   dependency-injection refactor before writing tests around it.
2. **Classify:** pure logic (test directly), service logic (inject
   mocks), or engine-bound (recommend staging smoke test instead of
   brittle mocks — say so honestly).
3. **Cover the rules, not the lines:**
   - Happy path for each public function.
   - Boundary values: 0, 1, max, max+1, empty string/table, nil.
   - Exploit-shaped inputs where relevant: negative/fractional amounts,
     NaN, huge numbers, wrong types, other players' ids.
   - Failure paths: DataStore errors, session lock held, corrupted or
     old-schema save data, budget exhaustion.
   - State transitions: cooldowns with an injected fake clock, daily
     resets, trade accept/reset, quest stages.
4. **Determinism:** seed RNGs, inject clocks, fresh mocks per test, no
   shared mutable state, no real DataStore or network access.

## Output format

- The spec file (`<Module>.spec.luau`) in the project's existing test
  layout/conventions, complete and runnable, with `describe` blocks named
  after the rules they verify.
- A short coverage summary: behaviors covered, behaviors deliberately
  not covered (and why — engine-bound, visual, feel), and any refactor
  needed to make the module testable.
- How to run it: Studio test runner and/or Lune CI command, matching the
  project's setup (see `roblox-testing` §4).
