import { $ } from "bun";
import { root } from "./lib";

const [id, zip] = process.argv.slice(2);
if (!id || !zip) throw new Error("usage: bun scripts/publish-app.ts <id> <signed app .zip>");
const team = process.env.FRIDAY_TEAM_ID ?? "CVJWS3US42";
const repo = process.env.GITHUB_REPOSITORY ?? "kristianvast/friday-extensions";
const m = await Bun.file(`${root}apps/${id}/app.json`).json();
const work = (await $`mktemp -d`.text()).trim();
await $`ditto -x -k ${zip} ${work}`;
const app = `${work}/${m.app}`;
await $`codesign --verify --deep --strict ${app}`;
const signer = await $`codesign -dvv ${app} 2>&1`.nothrow().text();
if (!signer.includes(`TeamIdentifier=${team}`)) throw new Error(`${m.app} is not signed by team ${team}`);
await $`spctl --assess --type execute ${app}`;
const version = (await $`defaults read ${app}/Contents/Info.plist CFBundleShortVersionString`.text()).trim();
const indexPath = `${root}index.json`;
const index: { extensions: Record<string, unknown>[] } = await Bun.file(indexPath).json();
if (index.extensions.some((e) => e.id === id && e.version === version)) { console.log(`${id} ${version}: already published`); process.exit(0); }
const asset = `${id}-${version}.zip`;
await $`cp ${zip} ${work}/${asset}`;
const tag = `${id}-${version}`;
await $`gh release create ${tag} ${work}/${asset} --repo ${repo} --title ${`${m.name} ${version}`} --notes ${m.summary}`;
const sha256 = new Bun.CryptoHasher("sha256").update(await Bun.file(zip).arrayBuffer()).digest("hex");
const entry = { ...m, version, tools: [], url: `https://github.com/${repo}/releases/download/${tag}/${asset}`, sha256 };
index.extensions = [...index.extensions.filter((e) => e.id !== id), entry].sort((a, b) => String(a.id).localeCompare(String(b.id)));
await Bun.write(indexPath, JSON.stringify(index, null, 2) + "\n");
console.log(`${id} ${version}: published`);
