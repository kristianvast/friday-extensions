import { $ } from "bun";
import { dlopen, CString } from "bun:ffi";
import { existsSync, readdirSync, statSync } from "node:fs";
import { cpus } from "node:os";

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

async function compileNative(extDir: string, id: string): Promise<{ header: string; objects: string[]; extraFlags: string[] } | null> {
  const header = `${extDir}/SonyWearBridge.h`;
  if (!existsSync(header)) return null;
  const vendor = `${extDir}/vendor`;
  const objRoot = `${root}build/obj/${id}`;
  await $`mkdir -p ${objRoot}`;

  const cppFiles = Array.from(new Bun.Glob("**/*.cpp").scanSync(`${vendor}/libmdr/src`)).map((f) => `${vendor}/libmdr/src/${f}`);
  const mmFiles = [`${vendor}/libmdr-bt/src/MacOS/ConnectionMacOS.mm`, `${extDir}/SonyWearBridge.mm`];
  const includes = [`-I${vendor}/libmdr/include`, `-I${vendor}/libmdr/src`, `-I${vendor}/libmdr-bt/include`, `-I${vendor}/libmdr-bt/src`, `-I${vendor}/fmt/include`, `-I${extDir}`];
  const baseFlags = ["-std=c++20", "-O2", "-fPIC", "-target", "arm64-apple-macos14", "-DFMT_HEADER_ONLY", ...includes];

  const jobs = [
    ...cppFiles.map((src) => ({ src, flags: baseFlags })),
    ...mmFiles.map((src) => ({ src, flags: [...baseFlags, "-fobjc-arc"] })),
  ];

  const objects: string[] = [];
  const queue = [...jobs];
  const width = Math.max(1, Math.min(cpus().length, queue.length));
  await Promise.all(
    Array.from({ length: width }, async () => {
      while (queue.length > 0) {
        const job = queue.shift()!;
        const rel = job.src.slice(extDir.length + 1).replaceAll("/", "_") + ".o";
        const obj = `${objRoot}/${rel}`;
        objects.push(obj);
        if (existsSync(obj) && statSync(obj).mtimeMs >= statSync(job.src).mtimeMs && statSync(obj).mtimeMs >= statSync(header).mtimeMs) {
          continue;
        }
        await $`xcrun clang++ ${job.flags} -c ${job.src} -o ${obj}`.quiet();
      }
    }),
  );

  return {
    header,
    objects: objects.sort(),
    extraFlags: ["-Xlinker", "-lc++", "-framework", "IOBluetooth"],
  };
}

export async function build(m: Manifest): Promise<string> {
  const out = `${root}build/${dylibName(m)}`;
  const module = m.id.split("-").map((w) => w[0].toUpperCase() + w.slice(1)).join("");
  const extDir = `${root}extensions/${m.id}`;
  const sources = Array.from(new Bun.Glob("*.swift").scanSync(extDir)).map((f) => `${extDir}/${f}`);
  await $`mkdir -p ${root}build`;
  const native = await compileNative(extDir, m.id);
  if (native) {
    await $`xcrun swiftc -emit-library -O -target arm64-apple-macos14 -module-name ${module} -import-objc-header ${native.header} -Xlinker -install_name -Xlinker @rpath/${dylibName(m)} ${sources} ${native.objects} ${native.extraFlags} -o ${out}`;
  } else {
    await $`xcrun swiftc -emit-library -O -target arm64-apple-macos14 -module-name ${module} -Xlinker -install_name -Xlinker @rpath/${dylibName(m)} ${sources} -o ${out}`;
  }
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
