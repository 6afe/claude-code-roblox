#!/usr/bin/env node
/**
 * Validates the roblox-dev plugin structure:
 * - plugin.json / marketplace.json parse and carry required fields
 * - every skill has SKILL.md with name + description frontmatter
 * - every command/agent has description (and name for agents) frontmatter
 * - marketplace lists the plugin with source "./"
 * Exits non-zero and prints every problem found.
 */
import { readFileSync, readdirSync, existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = process.env.ROBLOX_DEV_ROOT ?? join(dirname(fileURLToPath(import.meta.url)), "..");
const problems = [];

function readJson(rel) {
  const path = join(root, rel);
  if (!existsSync(path)) {
    problems.push(`missing ${rel}`);
    return null;
  }
  try {
    return JSON.parse(readFileSync(path, "utf8"));
  } catch (err) {
    problems.push(`${rel} is not valid JSON: ${err.message}`);
    return null;
  }
}

function frontmatter(rel) {
  const path = join(root, rel);
  if (!existsSync(path)) {
    problems.push(`missing ${rel}`);
    return null;
  }
  const text = readFileSync(path, "utf8");
  const match = text.match(/^---\n([\s\S]*?)\n---\n/);
  if (!match) {
    problems.push(`${rel} has no YAML frontmatter block`);
    return null;
  }
  const fields = {};
  for (const line of match[1].split("\n")) {
    const kv = line.match(/^([\w-]+):\s*(.*)$/);
    if (kv) fields[kv[1]] = kv[2].trim();
  }
  return fields;
}

function requireFields(rel, fields, required) {
  if (!fields) return;
  for (const field of required) {
    if (!fields[field]) problems.push(`${rel} frontmatter is missing "${field}"`);
  }
}

// --- Manifests -------------------------------------------------------------
const plugin = readJson(".claude-plugin/plugin.json");
if (plugin) {
  for (const field of ["name", "version", "description", "license"]) {
    if (!plugin[field]) problems.push(`plugin.json is missing "${field}"`);
  }
  if (plugin.name !== "roblox-dev") {
    problems.push(`plugin.json name must be "roblox-dev", got "${plugin.name}"`);
  }
  if (!plugin.author?.name) problems.push("plugin.json is missing author.name");
}

const marketplace = readJson(".claude-plugin/marketplace.json");
if (marketplace) {
  if (!marketplace.name) problems.push("marketplace.json is missing name");
  if (!marketplace.owner?.name) problems.push("marketplace.json is missing owner.name");
  const entry = (marketplace.plugins ?? []).find((p) => p.name === "roblox-dev");
  if (!entry) {
    problems.push('marketplace.json does not list plugin "roblox-dev"');
  } else if (entry.source !== "./") {
    problems.push(`marketplace plugin source must be "./", got "${entry.source}"`);
  }
}

// --- Skills ----------------------------------------------------------------
const expectedSkills = [
  "roblox-luau",
  "roblox-ui",
  "roblox-performance",
  "roblox-monetization",
  "roblox-rojo-wally",
  "roblox-security",
  "roblox-testing",
  "first-principles-generation",
  "roblox-procedural-systems",
  "roblox-production-systems",
  "roblox-quality-gate",
  "roblox-game-scaffold",
];
for (const skill of expectedSkills) {
  const rel = `skills/${skill}/SKILL.md`;
  const fields = frontmatter(rel);
  requireFields(rel, fields, ["name", "description"]);
  if (fields && fields.name !== skill) {
    problems.push(`${rel} frontmatter name "${fields.name}" != folder "${skill}"`);
  }
}

// --- Commands --------------------------------------------------------------
for (const file of readdirSync(join(root, "commands"))) {
  if (!file.endsWith(".md")) continue;
  const rel = `commands/${file}`;
  requireFields(rel, frontmatter(rel), ["description", "argument-hint"]);
}

// --- Agents ----------------------------------------------------------------
for (const file of readdirSync(join(root, "agents"))) {
  if (!file.endsWith(".md")) continue;
  const rel = `agents/${file}`;
  const fields = frontmatter(rel);
  requireFields(rel, fields, ["name", "description"]);
  if (fields && fields.name !== file.replace(/\.md$/, "")) {
    problems.push(`${rel} frontmatter name "${fields.name}" != filename`);
  }
}

// --- Required docs & examples ----------------------------------------------
for (const rel of [
  "README.md",
  "LICENSE",
  "CHANGELOG.md",
  "CONTRIBUTING.md",
  "examples/RateLimiter.luau",
  "examples/DataValidator.luau",
  "examples/ProceduralMap.luau",
  "examples/CustomMovement.luau",
  "examples/DataService.luau",
  "examples/CombatService.luau",
  "examples/InventoryService.luau",
  "examples/ShopService.luau",
  "examples/MatchmakingService.luau",
  "examples/TradeService.luau",
  "examples/QuestService.luau",
  "examples/AntiExploitService.luau",
  "examples/PerfBudget.luau",
  "examples/TradeUi.luau",
  "examples/QuestUi.luau",
  "examples/UiKit.luau",
  "examples/HudUi.luau",
  "examples/AbilityHotbarUi.luau",
  "examples/InventoryUi.luau",
  "examples/ShopUi.luau",
  "examples/SettingsUi.luau",
  "examples/MobileControlsUi.luau",
  "examples/ToastUi.luau",
  "examples/PerfMonitor.luau",
  "examples/StatusEffectService.luau",
  "examples/LootService.luau",
  "examples/LeaderboardService.luau",
  "examples/AdaptiveQuality.luau",
  "examples/DialogueUi.luau",
  "examples/LeaderboardUi.luau",
  "examples/CraftingService.luau",
  "examples/DailyRewardService.luau",
  "examples/EnemyAiService.luau",
  "examples/SnapshotDelta.luau",
  "examples/MinimapUi.luau",
  "examples/DailyRewardUi.luau",
  "examples/PlacementService.luau",
  "examples/IntentGateway.luau",
  "examples/SpatialGrid.luau",
  "examples/CraftingUi.luau",
  "examples/BuffBarUi.luau",
  "scripts/selftest.mjs",
  "examples/scaffold/README.md",
  "examples/scaffold/default.project.json",
  "examples/scaffold/src/shared/GameConfig.luau",
  "examples/scaffold/src/server/Main.server.luau",
  "examples/scaffold/src/server/ServerConfig.luau",
  "examples/scaffold/src/server/Services/AbilityService.luau",
  "examples/scaffold/src/server/Services/GameService.luau",
  "examples/scaffold/src/client/Main.client.luau",
  "commands/perf-audit.md",
  "scripts/check-luau.mjs",
  "commands/security-audit.md",
  "commands/quality-gate.md",
  "commands/test-gen.md",
]) {
  if (!existsSync(join(root, rel))) problems.push(`missing ${rel}`);
}

// Scaffold integrity: copy-step sources exist, Rojo tree maps real dirs
for (const rel of [
  "examples/DataService.luau", "examples/CombatService.luau",
  "examples/InventoryService.luau", "examples/ShopService.luau",
  "examples/MatchmakingService.luau", "examples/TradeService.luau",
  "examples/QuestService.luau", "examples/AntiExploitService.luau",
  "examples/UiKit.luau",
  "examples/HudUi.luau", "examples/AbilityHotbarUi.luau",
  "examples/InventoryUi.luau", "examples/ShopUi.luau",
  "examples/SettingsUi.luau", "examples/MobileControlsUi.luau",
  "examples/ToastUi.luau", "examples/TradeUi.luau",
  "examples/QuestUi.luau",
]) {
  if (!existsSync(join(root, rel))) problems.push(`scaffold copy source missing ${rel}`);
}
const rojo = readJson("examples/scaffold/default.project.json");
if (rojo) {
  const tree = rojo.tree ?? {};
  const paths = [
    tree.ServerScriptService?.$path,
    tree.ReplicatedStorage?.Shared?.$path,
    tree.StarterPlayer?.StarterPlayerScripts?.$path,
  ];
  for (const rel of paths) {
    if (!rel || !existsSync(join(root, "examples/scaffold", rel))) {
      problems.push(`scaffold Rojo tree maps missing path ${rel}`);
    }
  }
}

// Version consistency between manifests
if (plugin && marketplace) {
  const entry = (marketplace.plugins ?? []).find((p) => p.name === "roblox-dev");
  if (marketplace.metadata?.version && marketplace.metadata.version !== plugin.version) {
    problems.push(
      `version mismatch: plugin.json ${plugin.version} vs marketplace metadata ${marketplace.metadata.version}`,
    );
  }
  if (entry && entry.version !== plugin.version) {
    problems.push(
      `version mismatch: plugin.json ${plugin.version} vs marketplace ${entry.version}`,
    );
  }
}

// Medium-effort robustness: every entry point must carry the execution
// contract (defaults + numbered checklist + anti-skip + gate), README
// must carry effort guidance, CHANGELOG must name the current version.
{
  const markers = [
    "Execution contract (medium-effort proof)",
    "Default parameters",
    "Numbered checklist",
    "Anti-skip rules",
    "GATE:",
  ];
  const entryPoints = [
    ...readdirSync(join(root, "commands")).filter((f) => f.endsWith(".md")).map((f) => `commands/${f}`),
    ...readdirSync(join(root, "agents")).filter((f) => f.endsWith(".md")).map((f) => `agents/${f}`),
    ...readdirSync(join(root, "skills")).map((d) => `skills/${d}/SKILL.md`),
  ];
  for (const rel of entryPoints) {
    if (!existsSync(join(root, rel))) { problems.push(`missing ${rel}`); continue; }
    const text = readFileSync(join(root, rel), "utf8");
    for (const marker of markers) {
      if (!text.includes(marker)) problems.push(`${rel} missing execution-contract marker "${marker}"`);
    }
  }
  const readmeText = readFileSync(join(root, "README.md"), "utf8");
  for (const marker of ["Effort guidance", "Medium", "High", "Max",
    "TradeService.luau", "QuestService.luau", "AntiExploitService.luau",
    "PerfBudget.luau", "TradeUi.luau", "QuestUi.luau",
    "StatusEffectService.luau", "LootService.luau",
    "LeaderboardService.luau", "AdaptiveQuality.luau",
    "DialogueUi.luau", "LeaderboardUi.luau",
    "CraftingService.luau", "DailyRewardService.luau",
    "EnemyAiService.luau", "SnapshotDelta.luau",
    "MinimapUi.luau", "DailyRewardUi.luau",
    "PlacementService.luau", "IntentGateway.luau",
    "SpatialGrid.luau", "CraftingUi.luau", "BuffBarUi.luau"]) {
    if (!readmeText.includes(marker)) problems.push(`README.md missing effort-guidance marker "${marker}"`);
  }
  if (plugin && !readFileSync(join(root, "CHANGELOG.md"), "utf8").includes(plugin.version)) {
    problems.push(`CHANGELOG.md does not mention current version ${plugin.version}`);
  }
}

// --- Report ----------------------------------------------------------------
if (problems.length > 0) {
  console.error(`✗ ${problems.length} problem(s):`);
  for (const problem of problems) console.error(`  - ${problem}`);
  process.exit(1);
}
console.log(
  `✓ roblox-dev plugin valid: manifests OK, ${expectedSkills.length} skills, ` +
    `${readdirSync(join(root, "commands")).filter((f) => f.endsWith(".md")).length} commands, ` +
    `${readdirSync(join(root, "agents")).filter((f) => f.endsWith(".md")).length} agents, frontmatter complete.`,
);
