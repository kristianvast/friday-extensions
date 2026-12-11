import { $ } from "bun";
import { copyFileSync, existsSync, mkdirSync, readdirSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { build, describe, manifest, root, validate } from "./lib";

const TEAM_ID = "CVJWS3US42";
const repo = process.env.GITHUB_REPOSITORY ?? "kristianvast/friday-extensions";

const args = process.argv.slice(2);
if (!args.length) {
  console.error("Usage: bun scripts/install.ts <id> [<id> ...]");
  process.exit(1);
}

for (const id of args) {
  if (id === "friday-agents") {
    console.error("friday-agents is installed by the Extensions store alongside Friday Agents Chat; skipping local install.");
    process.exit(1);
  }
  if (!existsSync(`${root}extensions/${id}/extension.json`)) {
    console.error(`${id}: extension not found under extensions/${id}`);
    process.exit(1);
  }
}

async function findIdentity(): Promise<string> {
  const out = await $`security find-identity -v -p codesigning`.text();
  const matches = out
    .split("\n")
    .filter((line) => line.includes(`(${TEAM_ID})`))
    .map((line) => line.match(/"([^"]+)"/)?.[1])
    .filter((name): name is string => Boolean(name));
  const devId = matches.find((name) => name.includes("Developer ID Application"));
  const chosen = devId ?? matches[0];
  if (!chosen) {
    throw new Error(`No code-signing identity found for team ${TEAM_ID} in keychain (security find-identity -v -p codesigning).`);
  }
  return chosen;
}

function sortKeys(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(sortKeys);
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const key of Object.keys(value as Record<string, unknown>).sort()) {
      out[key] = sortKeys((value as Record<string, unknown>)[key]);
    }
    return out;
  }
  return value;
}

const identity = await findIdentity();
const baseDir = process.env.FRIDAY_HOME || join(homedir(), "Library", "Application Support", "Friday");
const pluginsDir = join(baseDir, "plugins");
mkdirSync(pluginsDir, { recursive: true });

const pluginsJsonPath = join(pluginsDir, "plugins.json");
type InstalledEntry = { enabled: boolean; listing: Record<string, unknown> };
let installed: InstalledEntry[] = existsSync(pluginsJsonPath) ? await Bun.file(pluginsJsonPath).json() : [];

for (const id of args) {
  const m = await manifest(id);
  const problems = validate(id, m);
  if (problems.length) throw new Error(`${id}: ${problems.join("; ")}`);

  const builtPath = await build(m);
  const descProblems = describe(builtPath, m);
  if (descProblems.length) throw new Error(`${id}: ${descProblems.join("; ")}`);

  await $`codesign --force --options runtime --timestamp=none -s ${identity} ${builtPath}`;

  const sha256 = new Bun.CryptoHasher("sha256").update(await Bun.file(builtPath).arrayBuffer()).digest("hex");
  const filename = `${m.id}-${m.version}-${sha256.slice(0, 8)}.dylib`;
  const destPath = join(pluginsDir, filename);

  if (!existsSync(destPath)) {
    copyFileSync(builtPath, destPath);
  }

  for (const file of readdirSync(pluginsDir)) {
    if (file.startsWith(`${m.id}-`) && file.endsWith(".dylib") && file !== filename) {
      rmSync(join(pluginsDir, file), { force: true });
    }
  }

  const existing = installed.find((e) => e.listing?.id === m.id);
  const enabled = existing ? Boolean(existing.enabled) : true;
  const listing: Record<string, unknown> = {
    id: m.id,
    name: m.name,
    author: m.author,
    summary: m.summary,
    version: m.version,
    tools: m.tools,
    source: `https://github.com/${repo}/tree/main/extensions/${m.id}`,
    url: pathToFileURL(destPath).href,
    sha256,
  };
  if (m.instructions !== undefined) listing.instructions = m.instructions;
  if (m.tick !== undefined) listing.tick = m.tick;
  if (m.uses !== undefined) listing.uses = m.uses;
  if (m.permissions !== undefined) listing.permissions = m.permissions;
  if (existing?.listing?.app !== undefined) listing.app = existing.listing.app;

  const nextEntry: InstalledEntry = { enabled, listing };
  const idx = installed.findIndex((e) => e.listing?.id === m.id);
  if (idx >= 0) installed[idx] = nextEntry;
  else installed.push(nextEntry);

  console.log(`${m.id} ${m.version}: installed ${filename}`);
}

await Bun.write(pluginsJsonPath, JSON.stringify(sortKeys(installed), null, 2) + "\n");
console.log("Restart Friday from its menu to load the change.");
