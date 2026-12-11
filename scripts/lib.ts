import { $ } from "bun";
import { dlopen, CString } from "bun:ffi";
import { readdirSync } from "node:fs";

export type Manifest = { id: string; name: string; author: string; summary: string; version: string; tools: string[]; instructions?: string; tick?: boolean; uses?: string[]; permissions?: string[] };
export const root = new URL("..", import.meta.url).pathname;

export const ids = () => readdirSync(`${root}extensions`, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name);
export const manifest = async (id: string): Promise<Manifest> => Bun.file(`${root}extensions/${id}/extension.json`).json();
export const dylibName = (m: Manifest) => `${m.id}-${m.version}.dylib`;

export function validate(id: string, m: Manifest): string[] {
  const problems: string[] = [];
  if (m.id !== id) problems.push(`id ${m.id} must match its folder ${id}`);
  if (!/^[a-z0-9]+(-[a-z0-9]+)*$/.test(m.id)) problems.push("id must be lowercase words joined by -");
  if (!/^\d+\.\d+\.\d+$/.test(m.version)) problems.push("version must be x.y.z");
  for (const key of ["name", "author", "summary"] as const) if (!m[key]?.trim()) problems.push(`${key} is missing`);
  const prefix = m.id.replaceAll("-", "_") + "_";
  for (const tool of m.tools ?? []) if (!tool.startsWith(prefix)) problems.push(`tool ${tool} must start with ${prefix}`);
  return problems;
}

export async function build(m: Manifest): Promise<string> {
  const out = `${root}build/${dylibName(m)}`;
  const module = m.id.split("-").map((w) => w[0].toUpperCase() + w.slice(1)).join("");
  const sources = Array.from(new Bun.Glob("*.swift").scanSync(`${root}extensions/${m.id}`)).map((f) => `${root}extensions/${m.id}/${f}`);
  await $`mkdir -p ${root}build`;
  await $`xcrun swiftc -emit-library -O -target arm64-apple-macos14 -module-name ${module} -Xlinker -install_name -Xlinker @rpath/${dylibName(m)} ${sources} -o ${out}`;
  return out;
}

export function describe(path: string, m: Manifest): string[] {
  const lib = dlopen(path, { friday_plugin: { args: ["cstring"], returns: "ptr" } });
  const reply = lib.symbols.friday_plugin(Buffer.from(JSON.stringify({ op: "describe", friday: 1 }) + "\0"));
  const described = JSON.parse(new CString(reply!).toString());
  lib.close();
  const problems: string[] = [];
  const names: string[] = (described.tools ?? []).map((t: { name: string }) => t.name);
  if (names.sort().join() !== [...m.tools].sort().join()) problems.push(`plugin declares tools [${names}] but extension.json lists [${m.tools}]`);
  if ((described.instructions ?? "") !== (m.instructions ?? "")) problems.push("plugin instructions differ from extension.json");
  if (Boolean(described.tick) !== Boolean(m.tick)) problems.push("plugin tick differs from extension.json");
  if ([...(described.uses ?? [])].sort().join() !== [...(m.uses ?? [])].sort().join()) problems.push("plugin uses differ from extension.json");
  return problems;
}
