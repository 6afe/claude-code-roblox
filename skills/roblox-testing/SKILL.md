---
name: roblox-testing
description: Testing and release engineering for Roblox games — TestEZ unit testing, mocking DataStore and other services, CI with Lune, place versioning, staging places, and analytics event design. Use when adding tests to a Roblox project, setting up CI, planning releases, or instrumenting gameplay analytics.
---

# Roblox Testing & Release Engineering

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Determinism | seeded RNG, injected clock, fresh mocks, no real DataStore/network |
| Coverage | public API rules: happy + boundary + exploit-shaped + failure |
| CI | Lune headless where logic allows, Studio runner for engine-bound |
| Analytics events | defined with the feature, not after |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Classify what to test vs staging-smoke
2. [ ] Write TestEZ specs per rule
3. [ ] Mock DataStore/services with failure modes
4. [ ] Wire CI and prove green
5. [ ] Version releases + place versions
6. [ ] Define staging place flow
7. [ ] Define analytics events

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Analytics row only pre-launch with no live players (say so). Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Flaky/shared-state tests, real-DataStore tests, or CI never run = INCOMPLETE; untested economy/data rule = FAIL
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


Roblox games break in production because most logic is only ever tested by
playing. The fix is layered: pure-logic unit tests (fast, in CI), mocked
service tests, a staging place that mirrors production, and analytics that
tell you what actually happened after release.

## 1. What to test (and what not to)

Test **pure logic** exhaustively: economy math, damage formulas, loot
tables, quest state machines, validation schemas, cooldown/rate-limit
logic, save-data migration, pathfinding costs. These modules must take
plain tables/numbers and return plain values — no `game:GetService` inside.

Test **service logic with mocks**: profile loading/saving, purchase
handling, trade swaps — with fake DataStore/clock/player objects injected.

Don't unit-test: visual layout, animation timing, physics feel, "is it
fun". Those need playtests in Studio/staging. Trying to mock the whole
engine produces brittle tests that assert mocks, not behavior.

Design rule that makes all of this possible: **dependency injection.**
Services receive their dependencies (datastore, clock, catalog) as
parameters instead of reaching for globals.

```lua
--!strict
-- Economy.luau — pure, testable anywhere
local Economy = {}
function Economy.canAfford(balance: number, price: number, amount: number): boolean
	return amount >= 1 and amount == math.floor(amount) and balance >= price * amount
end
return Economy
```

## 2. TestEZ unit testing

[TestEZ](https://github.com/Roblox/testez) is the standard BDD framework
(`describe`/`it`/`expect`), available via Wally. Structure:

```
tests/
  Economy.spec.luau
  Validator.spec.luau
  ProfileService.spec.luau
```

```lua
--!strict
return function()
	local Economy = require(game.ReplicatedStorage.Shared.Economy)

	describe("Economy.canAfford", function()
		it("allows exact balance", function()
			expect(Economy.canAfford(100, 25, 4)).to.equal(true)
		end)
		it("rejects negative amounts (dupe vector)", function()
			expect(Economy.canAfford(100, 25, -1)).to.equal(false)
		end)
		it("rejects fractional amounts", function()
			expect(Economy.canAfford(100, 25, 1.5)).to.equal(false)
		end)
	end)
end
```

Run in Studio via a test runner script, or headlessly (see §4). Naming:
`<Module>.spec.luau` next to the module or in a mirrored `tests/` tree —
pick one convention and enforce it in CI (fail if a `src/` module in the
pure-logic folder has no spec).

Good tests: one behavior per `it`, name states the rule ("rejects
negative amounts"), arrange/act/assert, no shared mutable state between
tests, deterministic (seed RNGs, inject clocks — never `os.time()` inside
logic under test).

## 3. Mocking DataStore and services

Never test against real DataStores: slow, quota-burning, and pollutes
production data. Inject a fake with the same interface:

```lua
--!strict
local function fakeDataStore()
	local store: { [string]: any } = {}
	local failNext = false
	return {
		_data = store,
		failNextCall = function() failNext = true end,
		GetAsync = function(_, key: string)
			if failNext then failNext = false; error("simulated outage") end
			return store[key]
		end,
		SetAsync = function(_, key: string, value: any)
			if failNext then failNext = false; error("simulated outage") end
			store[key] = value
		end,
		UpdateAsync = function(_, key: string, transform: (any) -> any)
			local new = transform(store[key])
			if new ~= nil then store[key] = new end
			return new
		end,
	}
end
```

Test the failure paths, not just success: GetAsync errors → retry →
default profile or kick with message; session lock held by another server
→ wait/force-load policy; save during shutdown → BindToClose flush;
corrupted/old-schema data → migration produces valid current schema;
budget exhaustion → saves queue instead of dropping.

Mock players as plain tables (`{ UserId = 1, Name = "Test" }`) wherever
logic only needs identity; reserve real Player objects for integration
tests in a test place. Mock the clock (`now: () -> number`) for cooldown,
daily-reward, and rate-limit tests — no `task.wait(86400)` in tests.

## 4. CI with Lune

[Lune](https://lune-org.github.io/docs) runs Luau outside Roblox, which
makes it ideal for CI: lint (Selene), format check (StyLua), type check
(`luau-analyze` / `luau-lsp analyze`), and pure-logic tests on every push.

```yaml
# .github/workflows/ci.yml
name: CI
on: [push, pull_request]
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: CompeyDev/setup-rokit@v0.1.2  # installs pinned toolchain
      - run: rokit install
      - run: selene src tests
      - run: stylua --check src tests
      - run: lune run tests/run.luau   # pure-logic specs, exits non-zero on failure
```

Keep a `tests/run.luau` Lune entry that requires the pure modules and
runs assertions (or a small TestEZ-compatible shim), printing a summary
and `process.exit(1)` on failure. Modules under test must not reference
`game`, `workspace`, or Roblox datatypes (`Vector3` etc.) — if they do,
split the pure core out. That constraint is a feature: it forces the
architecture that makes logic testable.

Pin tool versions with Rokit (`rokit.toml`) so CI and local agree.
Cache the toolchain in CI to keep runs under a couple of minutes.

## 5. Place versioning

- **Rojo + Git is the source of truth.** The `.rbxl` is a build artifact;
  never hand-edit production place files as the only copy of a change.
- **Version every release:** tag Git (`v1.4.0`), record the place version
  id Roblox assigns on publish, keep a CHANGELOG players can read.
- **Save-data versioning is separate** from place versioning: profile
  schema has its own `version` field and migrations (roblox-luau skill).
  A place rollback must never corrupt newer save data — migrations are
  forward-only and old code must tolerate unknown fields.
- **Feature flags** (server-side config table / attributes) for risky
  systems: ship dark, enable for a % of servers, kill-switch without a
  republish.
- **Rollback plan:** previous place version republishes in minutes;
  decide in advance what metrics trigger rollback (error rate, crash
  reports, economy anomalies).

## 6. Staging places

Three environments, same codebase, different place ids and DataStores:

| Env | Purpose | Data |
|---|---|---|
| Dev (Studio) | building, unit tests | mocked / Studio API access off by default |
| Staging place | full-game test with real services, private | separate DataStore scope (`staging_`) |
| Production | players | production DataStores |

Rules:
- Config module selects environment by `game.PlaceId`; DataStore names,
  product ids, and analytics keys derive from it. Never hardcode prod ids
  in shared code paths.
- Staging mirrors production settings (streaming, physics, server size)
  or it proves nothing.
- Release flow: merge → CI green → publish to staging → smoke checklist
  (join, buy, trade, save/rejoin, boss fight) → publish to production →
  watch analytics/errors for 30–60 min.
- Test purchases with developer products in staging using test accounts;
  `ProcessReceipt` bugs found in prod cost real money and trust.

## 7. Analytics event design

Instrument decisions, not everything. Every event answers a question:
where do players quit, what do they buy, which boss walls them?

Event schema (consistent names, typed fields):

```lua
Analytics.log(player, "quest_completed", {
	questId = "intro_03",
	durationSec = 142,
	attempts = 2,
	playerLevel = 5,
})
```

- **Naming:** `noun_verb` snake_case, past tense (`shop_opened`,
  `boss_defeated`, `currency_earned`). One event per meaningful action;
  dimensions in fields, not in event names (`item_purchased {itemId}`).
- **Core funnel:** join → tutorial steps → first session end; D1/D7
  retention cohorts; session length distribution.
- **Economy:** currency earned/spent by source/sink — inflation and dupe
  detection both live here. Alert on impossible balances.
- **Progression walls:** attempts and time per quest/boss; a spike in
  attempts = tuning problem.
- **Errors:** client/server error reporting with place version attached,
  so a bad release is visible within minutes.
- **Privacy:** aggregate gameplay data only; no chat content, no personal
  data, respect Roblox analytics policies and age-appropriate rules.
- Use Roblox's built-in analytics (Creator Dashboard: retention, funnel,
  economy events via `AnalyticsService`) before adding third-party tools.

## Pitfalls

- Tests that require Studio clicking — they stop being run within a week.
  If it isn't in CI, it doesn't exist.
- Mocking so much that tests pass while the real integration is broken —
  keep a thin layer of staging smoke tests with real services.
- Testing against production DataStores "just once" — quota, pollution,
  and one bad `SetAsync` from wiping player data.
- Time-dependent tests using real clocks — flaky at midnight, daily
  resets, and DST. Inject the clock.
- Analytics event sprawl: 200 events nobody reads. Fewer, well-named,
  question-driven events win.
- Publishing straight to production on Friday night with no rollback
  plan and no one watching errors.

## Checklist

- [ ] Pure logic separated from engine/services; unit-tested with TestEZ
- [ ] DataStore/clock/player injected; failure paths tested with mocks
- [ ] CI: Selene + StyLua + type check + Lune tests on every push
- [ ] Git tags + changelog per release; save schema versioned separately
- [ ] Staging place with isolated DataStores; smoke checklist before prod
- [ ] Feature flags + kill switch for risky systems
- [ ] Analytics: funnel, economy sources/sinks, progression walls, errors
      tagged with place version
- [ ] Rollback triggers decided before release, not during the incident
