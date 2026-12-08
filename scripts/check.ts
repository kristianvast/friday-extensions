import { build, describe, ids, manifest, root, validate } from "./lib";

function compareSemver(a: string, b: string): number {
  const pa = a.split(".").map((n) => Number(n));
  const pb = b.split(".").map((n) => Number(n));
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const diff = (pa[i] ?? 0) - (pb[i] ?? 0);
    if (diff !== 0) return diff;
  }
  return 0;
}

const allIds = ids();
const manifests = new Map<string, Awaited<ReturnType<typeof manifest>>>();
let failed = false;

for (const id of allIds) {
  const m = await manifest(id);
  manifests.set(id, m);
  let problems = validate(id, m);
  if (!problems.length) problems = describe(await build(m), m);
  for (const p of problems) console.error(`${id}: ${p}`);
  if (problems.length) failed = true;
  else console.log(`${id}: ok`);
}

type IndexEntry = {
  id: string;
  version?: string;
  tools?: string[];
  instructions?: string;
  tick?: boolean;
  uses?: string[];
  app?: string;
};
const index: { extensions: IndexEntry[] } = await Bun.file(`${root}index.json`).json();
const indexedIds = new Set(index.extensions.map((e) => e.id));

for (const entry of index.extensions) {
  const m = manifests.get(entry.id);
  if (!m) continue;
  if (!entry.app && entry.version && compareSemver(entry.version, m.version) < 0) {
    console.log(`note: ${entry.id} ${m.version} is not published yet (index.json has ${entry.version})`);
    continue;
  }
  const problems: string[] = [];
  if ([...(entry.tools ?? [])].sort().join() !== [...m.tools].sort().join()) {
    problems.push(`index tools [${entry.tools ?? []}] differ from extension.json [${m.tools}]`);
  }
  if ((entry.instructions ?? "") !== (m.instructions ?? "")) {
    problems.push("index instructions differ from extension.json");
  }
  if (Boolean(entry.tick) !== Boolean(m.tick)) {
    problems.push("index tick differs from extension.json");
  }
  if ([...(entry.uses ?? [])].sort().join() !== [...(m.uses ?? [])].sort().join()) {
    problems.push(`index uses [${entry.uses ?? []}] differ from extension.json [${m.uses ?? []}]`);
  }
  if (!entry.app && entry.version && compareSemver(entry.version, m.version) > 0) {
    problems.push(`index version ${entry.version} is higher than extension.json ${m.version}`);
  }
  for (const p of problems) console.error(`${entry.id} (index.json): ${p}`);
  if (problems.length) failed = true;
}

const unlisted = allIds.filter((id) => !indexedIds.has(id)).sort();
if (unlisted.length) {
  console.log(`note: not listed in index.json: ${unlisted.join(", ")}`);
}

process.exitCode = failed ? 1 : 0;
