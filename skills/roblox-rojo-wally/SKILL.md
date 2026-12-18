---
name: roblox-rojo-wally
description: Professional Roblox project workflow with Rojo and Wally — file-system project structure, default.project.json mapping, package management, Git workflow for places, and CI with Lune, Selene, and StyLua. Use when setting up a Roblox repo, migrating from Studio-only development, adding packages, or automating checks and publishing.
---

# Rojo + Wally Workflow for Roblox

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Source of truth | filesystem + Git, Studio is a build target |
| Packages | Wally only for auditable infrastructure, pinned versions |
| CI | lint + typecheck + tests on every push |
| Place files | never hand-edited binary as source |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Set project structure + Rojo tree
2. [ ] Pin Wally packages with versions
3. [ ] Install toolchain (Rojo/Wally/Selene/StyLua as applicable)
4. [ ] Wire Git workflow for the place
5. [ ] Wire CI pipeline and prove it runs
6. [ ] Follow workflow section for daily loop

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Wally row only when zero external packages are used (state it). Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Unpinned package, gameplay logic from an unaudited package, or CI that has never run green = INCOMPLETE
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


## When to use

Setting up or fixing a Roblox codebase that lives in files instead of only
inside a `.rbxl`: Rojo sync, Wally dependencies, Git branching for a place,
lint/format tooling, and CI that catches errors before they reach players.

## Why file-based development

- Real version control: diffs, blame, branches, pull requests, code review.
- Editors with Luau LSP, linting, and formatting instead of Studio's editor.
- CI: typecheck, lint, unit tests, and automated publishing.
- Reproducible builds: anyone can clone and sync the exact game.

## Project structure

```
my-game/
  default.project.json     -- Rojo tree mapping
  wally.toml               -- dependencies
  wally.lock
  Packages/                -- installed by wally (gitignored or committed, pick one)
  src/
    server/                -- ServerScriptService
      Services/
      init.server.luau
    client/                -- StarterPlayerScripts
      Controllers/
      init.client.luau
    shared/                -- ReplicatedStorage
      Types.luau
      Config.luau
  tests/                   -- Lune-run unit tests for pure modules
  .github/workflows/ci.yml
  selene.toml
  stylua.toml
  .luaurc                  -- Luau language mode / aliases
```

`default.project.json` maps folders to the DataModel:

```json
{
  "name": "my-game",
  "tree": {
    "$className": "DataModel",
    "ServerScriptService": {
      "$path": "src/server"
    },
    "ReplicatedStorage": {
      "Shared": { "$path": "src/shared" },
      "Packages": { "$path": "Packages" }
    },
    "StarterPlayer": {
      "StarterPlayerScripts": { "$path": "src/client" }
    }
  }
}
```

File naming conventions Rojo understands:

| File | Becomes |
|---|---|
| `Foo.luau` | ModuleScript `Foo` |
| `Foo.server.luau` | Script `Foo` |
| `Foo.client.luau` | LocalScript `Foo` |
| `init.luau` in a folder | The folder itself becomes a ModuleScript |
| `Foo.meta.json` | Properties/attributes for `Foo` |
| `*.model.json` | Instance tree described in JSON |

Sync loop: `rojo serve` + the Rojo Studio plugin for live sync while
developing; `rojo build -o game.rbxlx` for CI artifacts and publishing.

## Wally packages

`wally.toml`:

```toml
[package]
name = "6afe/my-game"
version = "1.0.0"
registry = "https://github.com/UpliftGames/wally-index"
realm = "shared"

[dependencies]
Promise = "evaera/promise@4.0.0"
Signal = "sleitnick/signal@2.0.0"

[server-dependencies]
ProfileStore = "loleris/profilestore@1.0.0"
```

- Pin exact versions; upgrade deliberately with a changelog read, not by
  floating ranges.
- Commit `wally.lock`. Decide once whether `Packages/` is committed or
  gitignored + installed in CI; both work, mixing them breaks builds.
- Realm matters: `shared` packages replicate to clients — never put server
  secrets or DataStore logic in a shared dependency.
- Audit before adopting: last release date, issue activity, license, and
  whether it pulls transitive dependencies you didn't expect.
- Publishing your own package: `wally publish` after tagging; keep the
  package's public API typed and documented like any library.

## Toolchain

Install tools with Rokit (or Aftman) so versions are pinned per repo:

```toml
# rokit.toml
[tools]
rojo = "rojo-rbx/rojo@7.4.4"
wally = "UpliftGames/wally@0.3.2"
selene = "Kampfkarren/selene@0.27.1"
stylua = "JohnnyMorganz/StyLua@2.1.0"
lune = "lune-org/lune@0.8.9"
```

(Use current versions when setting up; the point is pinning, not these
specific numbers.)

- **Selene** — lints Luau for real bugs: unused variables, shadowing,
  incorrect Roblox API usage via the `roblox` standard library.
  `selene.toml`: `std = "roblox"`.
- **StyLua** — formatter; tabs, double quotes, sorted requires if you enable
  it. Format on save locally, `--check` in CI. Formatting debates end here.
- **Luau LSP + `.luaurc`** — `"languageMode": "strict"` and path aliases
  (`@shared`, `@packages`) so requires survive folder moves.
- **Lune** — run Luau outside Roblox: unit tests for pure modules, build
  scripts, code generation. Anything testable without the DataModel must
  be tested in CI on every push — an untested pure module is a CI defect.

## Git workflow for a place

- `main` is always publishable. Features on branches, merged via PR with CI
  green — even solo; the PR diff is your own best reviewer.
- The `.rbxl` is a build artifact, not source. If designers edit maps in
  Studio, sync those areas back with Rojo (`rojo syncback`) or keep map
  files as `.rbxm` in the repo with clear ownership — decide explicitly,
  because silent Studio-only edits are how work gets overwritten.
- Tag releases (`v1.2.0`) and publish from the tag, not from a dirty tree.
- Secrets never in the repo: API keys for Open Cloud publishing live in CI
  secrets; in-game secrets don't exist (anything replicated is public).

## CI pipeline

```yaml
name: CI
on: [push, pull_request]
jobs:
  check:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: CompeyDev/setup-rokit@v0.1.2
      - run: wally install
      - run: selene src tests
      - run: stylua --check src tests
      - run: lune run tests/run.luau
      - run: rojo build -o game.rbxlx
```

Publishing from CI with Open Cloud: build the place file, upload via the
Open Cloud places API with an API key stored as a CI secret, gated on tags
or manual dispatch — never on every push to main. Keep a one-click rollback:
previous place version ids are listed in Creator Dashboard.

## Workflow

1. `rokit install`, `wally install`, `rojo serve`, connect the Studio plugin.
2. Develop in files; playtest in Studio with sync on.
3. Before committing: `selene`, `stylua`, `lune` tests, `rojo build` sanity.
4. PR → CI green → merge → tag → publish from CI.

## Pitfalls

- Editing the same script in Studio and in files simultaneously — Rojo will
  overwrite one side. Files are source of truth; Studio is for playtesting
  and map work in agreed areas.
- `Packages/` committed by one teammate, gitignored by another.
- Shared-realm packages containing server-only code (replication = public).
- Forgetting `.meta.json` properties (e.g. `RunContext`, attributes) when
  moving scripts from Studio into files.
- Publishing from a local dirty tree instead of a tagged CI build.
- Tool versions unpinned: "works on my machine" with three Rojo versions
  across the team.
