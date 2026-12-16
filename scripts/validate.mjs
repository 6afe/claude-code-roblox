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

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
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

// --- Required docs ---------------------------------------------------------
for (const rel of ["README.md", "LICENSE", "CHANGELOG.md", "CONTRIBUTING.md"]) {
  if (!existsSync(join(root, rel))) problems.push(`missing ${rel}`);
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
