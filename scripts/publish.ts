import { $ } from "bun";
import { build, describe, dylibName, ids, manifest, root, validate } from "./lib";

const identity = process.env.FRIDAY_SIGN_IDENTITY ?? "Developer ID Application: Kristian Vastveit (CVJWS3US42)";
const notary = process.env.FRIDAY_NOTARY_KEY
  ? ["--key", process.env.FRIDAY_NOTARY_KEY, "--key-id", process.env.FRIDAY_NOTARY_KEY_ID!, "--issuer", process.env.FRIDAY_NOTARY_ISSUER!]
  : ["--keychain-profile", process.env.FRIDAY_NOTARY_PROFILE ?? "friday-notary"];
const repo = process.env.GITHUB_REPOSITORY ?? "kristianvast/friday-extensions";
const indexPath = `${root}index.json`;
const index: { extensions: Record<string, unknown>[] } = await Bun.file(indexPath).json();

for (const id of process.argv.slice(2).length ? process.argv.slice(2) : ids()) {
  const m = await manifest(id);
  const tag = `${id}-${m.version}`;
  const app = index.extensions.find((e) => e.id === id && e.app);
  if (index.extensions.some((e) => e.id === id && (app ? String(e.plugin ?? "").includes(`/${tag}/`) : e.version === m.version))) { console.log(`${id} ${m.version}: already published`); continue; }
  const problems = validate(id, m);
  const path = await build(m);
  problems.push(...describe(path, m));
  if (problems.length) throw new Error(`${id}: ${problems.join("; ")}`);
  await $`codesign --force --options runtime --timestamp --sign ${identity} ${path}`;
  const zip = `${path}.zip`;
  await $`ditto -c -k ${path} ${zip}`;
  await $`xcrun notarytool submit ${zip} ${notary} --wait`;
  await $`gh release create ${tag} ${path} --repo ${repo} --title ${`${m.name} ${m.version}`} --notes ${m.summary}`;
  const sha256 = new Bun.CryptoHasher("sha256").update(await Bun.file(path).arrayBuffer()).digest("hex");
  const url = `https://github.com/${repo}/releases/download/${tag}/${dylibName(m)}`;
  const entry = app
    ? { ...app, tools: m.tools, instructions: m.instructions, uses: m.uses, permissions: m.permissions, plugin: url, pluginSha256: sha256 }
    : { ...m, url, sha256, source: `https://github.com/${repo}/tree/main/extensions/${id}` };
  index.extensions = [...index.extensions.filter((e) => e.id !== id), entry].sort((a, b) => String(a.id).localeCompare(String(b.id)));
  await Bun.write(indexPath, JSON.stringify(index, null, 2) + "\n");
  console.log(`${id} ${m.version}: published`);
}
