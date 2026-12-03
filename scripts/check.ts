import { build, describe, ids, manifest, validate } from "./lib";

let failed = false;
for (const id of ids()) {
  const m = await manifest(id);
  let problems = validate(id, m);
  if (!problems.length) problems = describe(await build(m), m);
  for (const p of problems) console.error(`${id}: ${p}`);
  if (problems.length) failed = true;
  else console.log(`${id}: ok`);
}
process.exitCode = failed ? 1 : 0;
