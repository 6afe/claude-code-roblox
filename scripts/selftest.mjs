#!/usr/bin/env node
/**
 * Mutation self-test for the validators: copy the plugin to a temp
 * dir, break one contract at a time, and require the relevant
 * validator to FAIL. A validator that passes broken code is worse
 * than none — it manufactures confidence. Run: node scripts/selftest.mjs
 */
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { spawnSync } from "node:child_process";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const cases = [
  ["check-luau.mjs", "examples/CraftingService.luau",
    (s) => s.replaceAll("ConsumeOnFail", "EatOnFail"), "round-5 marker"],
  ["check-luau.mjs", "examples/EnemyAiService.luau",
    (s) => s.replace("return EnemyAiService",
      "local _r = Instance.new(\"RemoteEvent\")\nreturn EnemyAiService"), "AI remote"],
  ["check-luau.mjs", "examples/SnapshotDelta.luau",
    (s) => s.replace("local SnapshotDelta = {}",
      "local SnapshotDelta = {}\nlocal _p = game:GetService(\"Players\")"), "pure module"],
  ["check-luau.mjs", "examples/MinimapUi.luau",
    (s) => s.replace("return MinimapUi", "wait(1)\nreturn MinimapUi"), "legacy wait"],
  ["check-luau.mjs", "examples/TradeService.luau",
    (s) => s.replaceAll("PlayerRemoving", "PlayerLeft"), "service cleanup"],
  ["check-luau.mjs", "examples/PlacementService.luau",
    (s) => s.replaceAll("not-owner", "not-yours"), "round-6 placement marker"],
  ["check-luau.mjs", "examples/IntentGateway.luau",
    (s) => s.replace("local IntentGateway = {}",
      "local IntentGateway = {}\nlocal _p = game:GetService(\"Players\")"), "gateway purity"],
  ["check-luau.mjs", "examples/CraftingUi.luau",
    (s) => s.replaceAll("materials are lost on failure", "materials may be affected"), "crafting odds disclosure"],
  ["check-luau.mjs", "examples/SpatialGrid.luau",
    (s) => s.replaceAll("QueryRadius", "ScanAll"), "spatial query marker"],
  ["validate.mjs", "README.md",
    (s) => s.replaceAll("CraftingService.luau", "Crafting.luau"), "README marker"],
  ["validate.mjs", ".claude-plugin/plugin.json",
    (s) => s.replace(/"version": "[^"]+"/, '"version": "0.0.0"'), "version mismatch"],
];

let failures = 0;
for (const [script, rel, mutate, label] of cases) {
  const dir = mkdtempSync(join(tmpdir(), "roblox-dev-selftest-"));
  try {
    cpSync(root, dir, { recursive: true,
      filter: (src) => !src.includes("/.git") });
    const path = join(dir, rel);
    writeFileSync(path, mutate(readFileSync(path, "utf8")));
    const run = spawnSync("node", [join(root, "scripts", script)],
      { env: { ...process.env, ROBLOX_DEV_ROOT: dir }, encoding: "utf8" });
    if (run.status === 0) {
      failures += 1;
      console.error(`✗ mutation NOT caught: ${label} (${rel})`);
    } else {
      console.log(`✓ mutation caught: ${label}`);
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
// Positive control: unmutated tree must pass both validators.
for (const script of ["validate.mjs", "check-luau.mjs"]) {
  const run = spawnSync("node", [join(root, "scripts", script)],
    { encoding: "utf8" });
  if (run.status !== 0) {
    failures += 1;
    console.error(`✗ positive control failed: ${script}\n${run.stdout}${run.stderr}`);
  } else {
    console.log(`✓ positive control: ${script}`);
  }
}
if (failures > 0) process.exit(1);
console.log("✓ validator self-test passed (mutations caught, clean tree passes).");
