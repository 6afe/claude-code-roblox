#!/usr/bin/env node
/**
 * Structural check for examples/*.luau — NOT a Luau parser.
 * No Luau binary is assumed available; this catches the cheap, common
 * breakage: unbalanced blocks/brackets, missing --!strict, placeholder
 * stubs (TODO/FIXME/"not implemented"), and missing module return.
 * Real verification still requires Luau typechecking / Studio playtest.
 *
 * Method: strip long comments, line comments, and string literals, then
 * count block openers (function/if/for/while/do/repeat) vs closers
 * (end/until). `elseif`/`else` open nothing. `do` is counted only when it
 * is not the `do` of a for/while header on the same construct — handled by
 * counting for/while headers and subtracting their trailing `do`.
 */
import { readFileSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = process.env.ROBLOX_DEV_ROOT ?? join(dirname(fileURLToPath(import.meta.url)), "..");
const examplesDir = join(root, "examples");
const problems = [];
const remoteCreations = new Map(); // remote name -> file that creates it
const clientRemoteRefs = []; // { name, rel } from scaffold client remote("X")

function strip(source) {
  // Single-pass scanner: comments and strings must be recognised in
  // order, or an apostrophe in a comment ("don't") eats real code.
  let out = "";
  let i = 0;
  while (i < source.length) {
    const two = source.slice(i, i + 2);
    if (source.startsWith("--[[", i)) {
      const end = source.indexOf("]]", i + 4);
      const stop = end === -1 ? source.length : end + 2;
      out += source.slice(i, stop).replace(/[^\n]/g, " ");
      i = stop;
    } else if (two === "--") {
      const end = source.indexOf("\n", i);
      const stop = end === -1 ? source.length : end;
      out += " ".repeat(stop - i);
      i = stop;
    } else if (two === "[[") {
      const end = source.indexOf("]]", i + 2);
      const stop = end === -1 ? source.length : end + 2;
      out += '""' + source.slice(i, stop).replace(/[^\n]/g, " ");
      i = stop;
    } else if (source[i] === '"' || source[i] === "'" || source[i] === "`") {
      const quote = source[i];
      let j = i + 1;
      while (j < source.length && source[j] !== quote) {
        if (source[j] === "\\") j += 1;
        j += 1;
      }
      out += quote + quote;
      i = j + 1;
    } else {
      out += source[i];
      i += 1;
    }
  }
  return out;
}

function walk(dir, prefix) {
  const out = [];
  for (const entry of readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))) {
    if (entry.isDirectory()) out.push(...walk(join(dir, entry.name), `${prefix}${entry.name}/`));
    else if (entry.name.endsWith(".luau")) out.push(`${prefix}${entry.name}`);
  }
  return out;
}
for (const relPath of walk(examplesDir, "")) {
  const file = relPath.split("/").pop();
  const rel = `examples/${relPath}`;
  const raw = readFileSync(join(examplesDir, relPath), "utf8");
  const code = strip(raw);
  const count = (re) => (code.match(re) ?? []).length;

  if (!raw.startsWith("--!strict")) problems.push(`${rel}: missing --!strict header`);
  if (/\b(TODO|FIXME|XXX)\b|not implemented/i.test(raw)) {
    problems.push(`${rel}: contains placeholder marker (TODO/FIXME/not implemented)`);
  }
  const isEntryScript = file.endsWith(".server.luau") || file.endsWith(".client.luau");
  if (!isEntryScript && !/\breturn\s+\w+\s*$/.test(raw.trimEnd())) {
    problems.push(`${rel}: does not end with a module return`);
  }
  // Scaffold wiring rules: client entry is the ONLY client file allowed
  // to fire remotes; server config must never be required from client.
  if (relPath.startsWith("scaffold/src/client/") && file !== "Main.client.luau" && /\bFireServer\b/.test(code)) {
    problems.push(`${rel}: scaffold client file fires remotes outside Main.client.luau`);
  }
  if (relPath.startsWith("scaffold/src/client/") && /ServerConfig/.test(code)) {
    problems.push(`${rel}: client requires ServerConfig (server-only catalog)`);
  }
  if (relPath.startsWith("scaffold/src/shared/") && /\b(Price|Damage)\s*=/.test(code)) {
    problems.push(`${rel}: shared config carries Price/Damage truth (server catalog only)`);
  }

  const functions = count(/\bfunction\b/g);
  const ifs = count(/\bif\b/g); // includes `if` expressions; each still needs `end` in Luau? No:
  // Luau if-expressions (if a then b else c) have NO end. Count only
  // statement ifs: `if ... then` at line start (after indent/;/= handled
  // by requiring the if to not be preceded by = ( , or return on its line).
  let statementIfs = 0;
  let prevLine = "";
  for (const line of code.split("\n")) {
    if (/^\s*if\b/.test(line)) {
      // A line-start `if` whose previous line ends mid-expression
      // (open paren/comma/operator/return) is a multiline
      // if-EXPRESSION (no `end`), not a statement.
      const prev = prevLine.trimEnd();
      const midExpression = /[(,=+\-*/%<>]$|\.\.$|\b(and|or|not|return)$/.test(prev);
      if (!midExpression) statementIfs += 1;
    }
    if (line.trim()) prevLine = line;
  }
  const fors = count(/\bfor\b/g);
  const whiles = count(/\bwhile\b/g);
  const repeats = count(/\brepeat\b/g);
  const untils = count(/\buntil\b/g);
  const ends = count(/\bend\b/g);
  // Bare `do ... end` blocks: total `do` minus for/while header `do`s.
  const dos = count(/\bdo\b/g);
  const bareDos = Math.max(dos - fors - whiles, 0);

  const openers = functions + statementIfs + fors + whiles + bareDos;
  if (openers !== ends) {
    problems.push(
      `${rel}: block imbalance — openers ${openers} (function ${functions}, if ${statementIfs}, ` +
        `for ${fors}, while ${whiles}, do ${bareDos}) vs end ${ends}`,
    );
  }
  if (repeats !== untils) {
    problems.push(`${rel}: repeat/until imbalance — ${repeats} vs ${untils}`);
  }
  for (const [open, close] of [["(", ")"], ["{", "}"], ["[", "]"]]) {
    const o = code.split(open).length - 1;
    const c = code.split(close).length - 1;
    if (o !== c) problems.push(`${rel}: bracket imbalance ${open}${close} — ${o} vs ${c}`);
  }
  // --- Client UI module rules (UiKit + *Ui.luau) -------------------------
  // UI renders server snapshots and fires intent callbacks; it never talks
  // to remotes directly (that is how client-trusted price/damage sneaks in),
  // always cleans up, and anchors responsively instead of offset-drifting.
  if (file === "UiKit.luau" || file.endsWith("Ui.luau")) {
    if (/\b(FireServer|FireAllClients|InvokeServer)\b/.test(code)) {
      problems.push(`${rel}: UI module fires remotes directly — use an intent callback`);
    }
    if (!/\.Destroy\b|Destroy\s*=\s*function/.test(code)) {
      problems.push(`${rel}: UI module has no Destroy cleanup`);
    }
    if (!/AnchorPoint/.test(code)) {
      problems.push(`${rel}: UI module never sets AnchorPoint (responsive layout)`);
    }
    if (/TextScaled\s*=\s*true/.test(code) && !/UITextSizeConstraint/.test(code)) {
      problems.push(`${rel}: TextScaled without UITextSizeConstraint`);
    }
    if (/while\s+true\b/.test(code)) {
      problems.push(`${rel}: UI module has a while-true loop (use events/tweens)`);
    }
    if (file !== "UiKit.luau" && !/UiKit\.ScreenGui\b/.test(code)) {
      problems.push(`${rel}: screen must build its layer via UiKit.ScreenGui (ResetOnSpawn/DisplayOrder)`);
    }
  }

  // --- Round-3 anti-exploit / contract rules ---------------------------
  // Patterns that are never correct in these reference modules:
  // InvokeClient can hang the server forever; loadstring/_G/shared
  // are backdoor-shaped; FireAllClients broadcasts state exploiters
  // read (wallhacks) and blows the network budget — address sends.
  for (const [pattern, why] of [
    [/\bInvokeClient\b/, "InvokeClient can hang forever; use paired RemoteEvents"],
    [/\bloadstring\b|\bLoadString\b/, "loadstring is a backdoor shape; never ship it"],
    [/_G\.|\bshared\./, "_G/shared globals hide dependencies; inject via Init config"],
    [/\bFireAllClients\b/, "FireAllClients broadcasts to exploiters; FireClient the involved players"],
  ]) {
    if (pattern.test(code)) problems.push(`${rel}: banned pattern — ${why}`);
  }
  // Server services: cleanup, double-init guard, trust-model header.
  if (file.endsWith("Service.luau")) {
    if (!/PlayerRemoving/.test(code)) {
      problems.push(`${rel}: service never cleans up on PlayerRemoving (leaked per-player state)`);
    }
    if (!/called twice/.test(raw)) {
      problems.push(`${rel}: service Init has no double-init guard ("called twice")`);
    }
    if (!/Trust model/.test(raw)) {
      problems.push(`${rel}: service header lacks a Trust model section`);
    }
  }
  // Any server remote handler must show its rate/cooldown discipline.
  if (/OnServerEvent/.test(code) && !/(rateOk|RateLimit|[Bb]urst|last\w*At|Cooldown)/.test(code)) {
    problems.push(`${rel}: OnServerEvent handler with no visible rate limit / cooldown`);
  }
  // Client UI must never reach server-only services.
  if (file === "UiKit.luau" || file.endsWith("Ui.luau")) {
    if (/DataStoreService|MarketplaceService|ProcessReceipt/.test(code)) {
      problems.push(`${rel}: UI module touches a server-only service`);
    }
  }
  // Pure modules stay pure (testable in Lune/TestEZ, no game services).
  if ((file === "PerfBudget.luau" || file === "AdaptiveQuality.luau" || file === "SnapshotDelta.luau" || file === "IntentGateway.luau" || file === "SpatialGrid.luau") && /game:GetService/.test(code)) {
    problems.push(`${rel}: pure module must not use game:GetService`);
  }
  // --- Round-4 contracts -------------------------------------------------
  // Each new module must keep the mechanism that makes it safe; a
  // refactor that drops one fails here instead of in production.
  const round4 = {
    "StatusEffectService.luau": ["Cleanse", "GetModifier", "ReplaceStronger", "GrantImmunity"],
    "LootService.luau": ["GetOdds", "PityThreshold", "TryPickup", "rollId"],
    "LeaderboardService.luau": ["MaxDelta", "SeasonKey", "Monotonic", "GetNameFromUserIdAsync"],
    "AdaptiveQuality.luau": ["SetOverride", "BAD_WINDOWS_TO_DOWNGRADE", "GOOD_WINDOWS_TO_UPGRADE"],
    "DialogueUi.luau": ["EscapeRichText", "SetTextSpeed", "_generation"],
    "LeaderboardUi.luau": ["OwnRow", "REFRESH_COOLDOWN", "unavailable"],
  };
  for (const marker of round4[file] ?? []) {
    if (!raw.includes(marker)) {
      problems.push(`${rel}: round-4 contract marker missing "${marker}"`);
    }
  }
  // Loot randomness is injected (deterministic tests, auditable
  // odds); math.random in the roll path defeats both.
  if (file === "LootService.luau" && /math\.random/.test(code)) {
    problems.push(`${rel}: use injected NextRandom, not math.random`);
  }
  // No client score submission: LeaderboardService's server handler
  // must never read a score-shaped argument.
  if (file === "LeaderboardService.luau" && /OnServerEvent[^}]*score/i.test(code)) {
    problems.push(`${rel}: client handler touches a score argument (client-submitted scores)`);
  }
  // --- Round-5 contracts -------------------------------------------------
  const round5 = {
    "CraftingService.luau": ["ConsumeOnFail", "CanAdd", "replay:", "station-too-far"],
    "DailyRewardService.luau": ["daily:", "already-claimed", "ResetLabel", "LastClaimDay"],
    "EnemyAiService.luau": ["LeashRange", "MaxUpdatesPerTick", "ForceAggro", "Distance LOD"],
    "SnapshotDelta.luau": ["NewCoalescer", "EstimateBytes", "Sanitize", "IsEmpty"],
    "MinimapUi.luau": ["MAX_BLIPS", "wallhack"],
    "DailyRewardUi.luau": ["ResetLabel", "Claimed today"],
  };
  for (const marker of round5[file] ?? []) {
    if (!raw.includes(marker)) {
      problems.push(`${rel}: round-5 contract marker missing "${marker}"`);
    }
  }
  // Enemy AI has no client verb at all; a remote here is a cheat surface.
  if (file === "EnemyAiService.luau" && (/OnServerEvent/.test(code) || /RemoteEvent/.test(raw))) {
    problems.push(`${rel}: enemy AI must not expose a client remote`);
  }
  // Daily claim handler must never read a client date/streak argument.
  if (file === "DailyRewardService.luau" && /OnServerEvent[^}]*\b(day|date|streak|timestamp)\b/i.test(code)) {
    problems.push(`${rel}: client handler touches a date/streak argument (client clock)`);
  }
  // Crafting roll is injected (deterministic tests); bare math.random
  // is allowed only as the documented fallback next to NextRandom.
  if (file === "CraftingService.luau" && !/NextRandom/.test(code)) {
    problems.push(`${rel}: crafting roll must be injectable via NextRandom`);
  }
  // --- Round-6 contracts -------------------------------------------------
  const round6 = {
    "PlacementService.luau": ["not-owner", "placement-cap", "SellRefundFraction", "replay:", "blocked-cell"],
    "IntentGateway.luau": ["FailClosed", "unknown-action", "handler-error", "MAX_NONCES"],
    "SpatialGrid.luau": ["QueryRadius", "Nearest", "maxResults"],
    "CraftingUi.luau": ["Success chance", "materials are lost on failure", "MAX_ROWS"],
    "BuffBarUi.luau": ["MAX_CHIPS", "Debuff", "display interpolation"],
  };
  for (const marker of round6[file] ?? []) {
    if (!raw.includes(marker)) {
      problems.push(`${rel}: round-6 contract marker missing "${marker}"`);
    }
  }
  // Placement handler must never read a client cost/price/owner arg:
  // cost and ownership are server registry truth.
  if (file === "PlacementService.luau" && /OnServerEvent[^}]*\b(cost|price|owner|invested)\b/i.test(code)) {
    problems.push(`${rel}: client handler touches a cost/owner argument (client-priced placement)`);
  }
  // Gateway must stay fail-closed: no pass-through for unknown actions.
  if (file === "IntentGateway.luau" && !/return false, "unknown-action"/.test(raw)) {
    problems.push(`${rel}: gateway lost its fail-closed unknown-action drop`);
  }
  // Legacy globals: wait/spawn/delay are throttled and untyped;
  // task.* is the only correct spelling in reference modules.
  for (const [pattern, why] of [
    [/(^|[^.\w])wait\s*\(/m, "legacy wait() — use task.wait"],
    [/(^|[^.\w])spawn\s*\(/m, "legacy spawn() — use task.spawn"],
    [/(^|[^.\w])delay\s*\(/m, "legacy delay() — use task.delay"],
  ]) {
    if (pattern.test(code)) problems.push(`${rel}: banned pattern — ${why}`);
  }
  // UI must not scan the world per frame; blips/rows are fed in.
  if ((file === "UiKit.luau" || file.endsWith("Ui.luau")) && /GetDescendants|workspace\s*:/.test(code)) {
    problems.push(`${rel}: UI module scans the world (feed it a snapshot; own-container GetChildren cleanup is fine)`);
  }
  // Remote creation registry: names are a global contract; two
  // services creating the same remote silently split the surface.
  for (const m of raw.matchAll(/(\w+)\s*=\s*Instance\.new\("RemoteEvent"\)/g)) {
    const nameMatch = raw.slice(m.index).match(new RegExp(`\\b${m[1]}\\.Name\\s*=\\s*"([^"]+)"`));
    if (nameMatch) {
      const name = nameMatch[1];
      if (remoteCreations.has(name) && remoteCreations.get(name) !== rel) {
        problems.push(`remote "${name}" created by both ${remoteCreations.get(name)} and ${rel}`);
      }
      remoteCreations.set(name, rel);
    }
  }
  if (relPath.startsWith("scaffold/src/client/")) {
    for (const m of raw.matchAll(/\bremote\("([^"]+)"\)/g)) {
      clientRemoteRefs.push({ name: m[1], rel });
    }
  }

  console.log(
    `  ${rel}: ${raw.split("\n").length} lines, blocks ${openers}/${ends}, brackets balanced-check done`,
  );
}

// Every remote the scaffold client waits for must be created by some
// server service (canonical examples are copied into the scaffold).
for (const { name, rel } of clientRemoteRefs) {
  if (!remoteCreations.has(name)) {
    problems.push(`${rel}: waits for remote "${name}" that no server service creates`);
  }
}

if (problems.length > 0) {
  console.error(`✗ ${problems.length} structural problem(s):`);
  for (const p of problems) console.error(`  - ${p}`);
  process.exit(1);
}
console.log(`✓ Luau structural check passed (blocks/brackets, --!strict, service/UI contracts, ${remoteCreations.size} remotes registered, client surface wired).`);
console.log("  Note: structural only — not a substitute for Luau typechecking or a Studio playtest.");
