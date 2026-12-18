---
name: first-principles-generation
description: Generation mindset for Roblox — decompose any requested system, mechanic, map, or effect into primitives and parameters and build it from scratch in Luau following the user's description, instead of depending on ready-made libraries, free models, or marketplace assets. Use when the user asks to create/build/generate any gameplay system, mechanic, map, enemy, ability, UI, or effect, when tempted to insert a free model or asset pack, or when translating vague feel requests ("more fun", "harder", "faster-paced") into concrete changes.
---

# First-Principles Generation for Roblox

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Seed | explicit integer in config, never math.random unseeded |
| Parameters | every dial named, ranged, defaulted in one config table |
| Library rule | hand-roll gameplay identity, libraries only for auditable infrastructure after the judgment test is recorded |
| Iterations | inspect-refine loop runs until stated playtest criteria pass or blocker is named |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Decompose the request into primitives + parameter sheet
2. [ ] Write the governing equation/math before code
3. [ ] Build from primitives with parameters exposed
4. [ ] Record the library judgment test decision (hand-roll vs library + why)
5. [ ] Generate seeded variants and inspect output
6. [ ] Refine one parameter family per iteration against stated criteria
7. [ ] Report parameters, seed, and what was actually inspected

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Library row only when zero external dependencies are used (state it). Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** No parameter sheet, no seed, or a library/free-model dependency without a recorded judgment test = INCOMPLETE; never present first output as final without an inspection round
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


## The core philosophy

**Don't rely on ready-made libraries or assets much. Know HOW to generate
and build things from first principles, following the user's description.**

A free model, an asset pack, or a marketplace script is someone else's
answer to someone else's description. It arrives with unknown code, unknown
performance, a look that doesn't match the game, and parameters you cannot
tune because you don't understand its internals. A system built from
primitives — Parts, CFrames, vectors, raycasts, tweens, state machines,
seeded RNG — is fully understood, fully tunable, matches the user's exact
description, and can be varied endlessly by changing numbers.

Default answer to "make me X" is: decompose X, parameterize X, generate X.
Reach for something pre-made only after the judgment test below says so.

## When to use

- Any "build / create / generate / add" request: mechanic, map, enemy,
  ability, weapon, vehicle, UI, particle effect, sound, animation rig.
- Before inserting any free model, toolbox asset, or marketplace script.
- When the user describes feel instead of specs ("make it feel snappy").
- When a system needs variation (levels, loot, enemies) — generate, don't
  hand-place copies.

## Step 1 — Decompose into primitives and parameters

Every request is a composition of a small primitive set:

| Primitive family | Roblox building blocks |
|---|---|
| Geometry | Part, WedgePart, Cylinder, MeshPart from generated vertices, CSG only when needed |
| Transform | CFrame math (compose, lookAt, inverse), Vector3 algebra |
| Motion | LinearVelocity, AngularVelocity, AlignPosition/Orientation, manual integration per Heartbeat |
| Sensing | Raycast, GetPartBoundsInBox/Sphere, magnitude checks, spatial hashing |
| Time | os.clock, task.delay, TweenService, easing functions written by hand |
| Chance | Random.new(seed), weighted tables, noise (math.noise) |
| State | State machines, behavior tables, cooldown timestamps |
| Presentation | Color3 lerp, UIStroke/UICorner, ParticleEmitter with authored curves, Beam, Trail |
| Sound | Synthesized feel via pitch/volume envelopes on a base tone you control |

Decomposition questions, asked explicitly before writing code:

1. What is the **verb**? (dash, chase, explode, generate, trade)
2. What **state** changes, and who owns it — server or client?
3. What are the **parameters** a designer would tune? (speed, radius,
   cooldown, count, curve shape) → these go in a config table, never buried
   as literals.
4. What is the **math** underneath? (projectile arc = quadratic; steering =
   normalized vectors; difficulty = a curve over time)
5. What varies, and is the variation **seeded** so it's reproducible?

Example decomposition — "a grappling hook":

- Verb: pull player toward an anchor point.
- Primitives: raycast to find anchor, rope rendered with Beam or a stretched
  Part, force applied as velocity toward anchor, swing = pendulum constraint
  (project velocity onto tangent plane of sphere around anchor).
- Parameters: maxRange, pullSpeed, swingDamping, cooldown, ropeThickness.
- State: idle → fired → attached → released; server validates range/cooldown.

No library contains that exact grapple. The decomposition *is* the design.

## Step 2 — Understand the underlying math before coding

If you can't write the equation, you don't understand the system yet:

- **Projectile:** `pos(t) = origin + v0*t + 0.5*g*t²`. Gravity is a number
  you choose (not necessarily Workspace.Gravity) — game feel lives there.
- **Easing:** `t*t*(3-2*t)` smoothstep; overshoot via back-easing formula.
  Write the curve, don't hunt for a tween preset that "looks close".
- **Steering:** `desired = normalize(target - pos) * maxSpeed`;
  `steer = clampMagnitude(desired - velocity, maxForce)`.
- **Falloff:** damage `d * (1 - dist/radius)^2`; light, sound, camera shake
  all share this shape.
- **Difficulty:** `stat(level) = base * growth^(level-1)` — exponential for
  power, linear for counts, logarithmic for rewards. Pick deliberately.
- **Noise:** `math.noise(x*freq, z*freq)` is terrain, clouds, wobble, and
  organic variation from one function. Frequency = feature size, amplitude
  = height; octaves = sum at doubling frequency, halving amplitude.

State the formula in a comment above the code that implements it. Future
tuning sessions (human or Claude) then edit the *idea*, not archaeology.

## Step 3 — Build from scratch, parameters exposed

Every generated system ships as: config table + pure logic + thin Roblox
adapter. Config first, always:

```lua
--!strict
-- Shared/Config/DashConfig.luau — every feel knob in one place.
return table.freeze({
	distance = 28,          -- studs per dash
	duration = 0.18,        -- seconds; shorter = snappier, harsher
	cooldown = 2.5,
	airDashes = 1,          -- charges before landing
	invulnerable = false,   -- i-frames during dash?
	fovKick = 6,            -- camera feedback, degrees
	trailLifetime = 0.35,
})
```

Rules:

- **No magic numbers in logic.** If a number affects feel, balance, or look,
  it lives in config with a comment saying what turning it does.
- **Seeded variation.** `Random.new(seed)` everywhere randomness matters;
  log/print the seed. "The map was broken" becomes reproducible. Same seed
  + same config = same result, on server and in tests.
- **Generate, then instance.** Build geometry from data (grids, point
  lists) so counts scale by parameter, not by copy-paste. Pool instances
  when generation is frequent (see `roblox-performance`).
- **Author curves, don't borrow presets.** NumberSequence/ColorSequence
  keypoints computed from your formula, so particle size/alpha follows the
  same math as the mechanic.
- **Procedural look from parameters.** Palette table + material rules +
  noise-driven variation beats an imported texture pack that clashes with
  everything else. A generated building with 5 parameters (width, floors,
  window spacing, palette, roof style) is 1,000 buildings.

## Why not free models / asset packs / marketplace scripts

1. **Security.** Free models are the classic Roblox backdoor vector:
   obfuscated scripts, `require(assetId)` loaders, hidden RemoteEvents,
   "anti-lag" scripts that phone home. One inserted model can compromise
   the whole game and its economy. Auditing every descendant script of a
   model often costs more than building the thing.
2. **Quality.** Unknown instance counts, unanchored parts, deprecated APIs,
   no streaming awareness, scripts in Workspace polling every frame.
3. **Fit.** It was built for a different game: wrong scale, wrong palette,
   wrong parameters, no config surface. You end up fighting it.
4. **Learning/ownership.** You can't tune, fix, or extend what you don't
   understand. Generated-from-primitives code is yours end to end.
5. **Licensing/attribution** ambiguity on re-uploaded assets.

If the user explicitly wants a specific asset inserted, do it — but audit
every script inside it first (search for `require(`, `loadstring`,
`HttpService`, hidden remotes) and say what you found. See
`roblox-security`.

## When libraries ARE appropriate — the judgment test

Hand-roll **gameplay**. Use a library only for **infrastructure**, only
where the judgment test below passes, and record that decision in the
parameter sheet — an unrecorded library dependency is a defect. That is
where
correctness is subtle, the problem is solved identically for everyone, and
the code is auditable:

| Hand-roll (gameplay, identity) | Library OK (infra, commodity) |
|---|---|
| Movement, abilities, combat, AI | DataStore session-locking wrappers (e.g. ProfileService-class) |
| Maps/levels, enemies, loot, economy rules | Promise/async utilities, signal implementations |
| UI look & components, effects, animation feel | Test frameworks (TestEZ), lint/format tooling |
| Projectiles, physics tricks, vehicles | Rojo/Wally toolchain itself |

Judgment questions before adding any dependency (via Wally, pinned version,
source readable — see `roblox-rojo-wally`):

1. Is this my game's identity or commodity plumbing?
2. Can I read and understand the whole thing I'd depend on?
3. Is it maintained, version-pinned, and free of `require(assetId)` loaders?
4. What breaks if it disappears — can I vendor or replace it in a day?
5. Am I adding it because it's *right*, or because building feels slow?
   Building from primitives is usually faster than integrating + fighting.

Engine APIs are not "libraries" in this sense — use TweenService, PathfindingService
(with your own steering on top), physics constraints, etc. freely; they're
primitives the platform gives you.

## Translating vague descriptions into concrete changes

Users describe feel; you owe them parameters. Never respond to "make it
more fun" with a rewrite — respond with a knob map and a proposed delta:

| User says | Likely parameters / systems |
|---|---|
| "More fun" | Ask which moment bores them; usually: feedback (sound/shake/particles on success), reward frequency, time-to-first-success, movement speed |
| "Harder" | Enemy HP/damage curve, spawn rate, reaction windows, resource scarcity — pick ONE axis per iteration |
| "Faster-paced" | MoveSpeed, cooldowns ↓, spawn intervals ↓, respawn time ↓, objective distances ↓ |
| "Snappier" | Acceleration ↑, input buffer window, animation cancel windows, dash duration ↓ |
| "Floaty" (complaint) | Gravity ↑ for player, fall multiplier > rise multiplier, coyote time ↓ |
| "Juicier" | Hit-stop frames, screen shake amplitude, particle counts, pitch-rising combo sounds |
| "Bigger / more epic" | Scale parameters, FOV, draw distance dressing, count parameters — watch instance budgets |
| "Fairer" | Telegraph durations ↑, hitbox shrink vs visual, i-frames, deterministic (seeded) outcomes |

Method: restate your interpretation as numbers ("harder = +25% enemy damage
and spawns every 4s instead of 6s, HP unchanged"), change config only,
let them playtest, adjust. One axis at a time or nobody knows what worked.

## The iterative refinement loop

1. **Build** the smallest version that expresses the description, config
   exposed, seed fixed.
2. **State playtest criteria** before they test: "Dash should cross the
   24-stud gap; cooldown should let you dash twice per enemy swing."
3. **Get verdict in feel words**, translate via the knob map, change
   config (not structure) first.
4. **Lock in**: once feel is right, record final config values + seed in
   the repo; note *why* in a comment if non-obvious.
5. Repeat. Structure changes only when parameters can't reach the feel —
   that signal means the decomposition was wrong; redo Step 1.

## Pitfalls

- **Cargo-cult constants** copied from tutorials with no idea what they do.
  Every constant gets a comment or gets derived.
- **Unseeded randomness** in generation → irreproducible bugs and
  "sometimes the level is impossible".
- **Client-trusted generation**: client generates, server must validate or
  regenerate from the same seed. Generation logic in Shared, authority on
  server (see `roblox-luau`, `roblox-security`).
- **Generation without budgets**: procedural ≠ infinite. Cap instance
  counts, pool, stream (see `roblox-performance`).
- **Over-generalizing too early**: build the described thing with clean
  parameters; generalize on the second real use, not the imagined fifth.
- **Silent asset insertion**: never insert a model/script the user didn't
  ask for without auditing and disclosing it.

## Checklist

- [ ] Request decomposed: verb, state + owner, parameters, math, variation
- [ ] Formula stated in comments where math drives behavior
- [ ] All feel/balance/look numbers in a config table with knob comments
- [ ] Randomness seeded; seed logged and reproducible
- [ ] Built from primitives; no free model/asset pack/marketplace script
- [ ] Any dependency passed the judgment test, pinned via Wally, auditable
- [ ] Server authoritative; client generation validated or re-derived
- [ ] Instance/perf budget respected; pooling where generation repeats
- [ ] Playtest criteria stated; vague feedback translated to parameter deltas
- [ ] Final tuned config + seed recorded in the repo

Related: `roblox-procedural-systems` (maps, movement, projectiles, AI from
scratch), `roblox-luau`, `roblox-security`, `roblox-performance`,
`roblox-rojo-wally`.
