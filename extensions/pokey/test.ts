import { dlopen, CString } from "bun:ffi";
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const root = new URL("../..", import.meta.url).pathname;
const dylibPath = join(root, "build/pokey-1.0.0.dylib");

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(`ASSERTION FAILED: ${msg}`);
}

if (!process.env.FRIDAY_POKEY_TEST_CHILD) {
  const workDir = mkdtempSync(join(tmpdir(), "friday-pokey-test-"));
  const previewOut = process.env.FRIDAY_POKEY_PREVIEW_PNG || join(workDir, "preview.png");
  const child = Bun.spawn(["bun", new URL(import.meta.url).pathname], {
    env: {
      ...process.env,
      FRIDAY_POKEY_TEST_CHILD: "1",
      FRIDAY_POKEY_HEADLESS: "1",
      FRIDAY_POKEY_CONFIG: join(workDir, "pokey.json"),
      FRIDAY_POKEY_PREVIEW_PNG: previewOut,
    },
    stdout: "inherit",
    stderr: "inherit",
  });
  const code = await child.exited;
  rmSync(workDir, { recursive: true, force: true });
  process.exit(code);
}

const configPath = process.env.FRIDAY_POKEY_CONFIG!;
const previewPath = process.env.FRIDAY_POKEY_PREVIEW_PNG!;
const lib = dlopen(dylibPath, { friday_plugin: { args: ["cstring"], returns: "ptr" } });

function callPlugin(payload: Record<string, unknown>): Record<string, unknown> {
  const ptr = lib.symbols.friday_plugin(Buffer.from(JSON.stringify(payload) + "\0"));
  assert(ptr, "friday_plugin returned null");
  return JSON.parse(new CString(ptr).toString());
}

function sendEvent(name: string, payload: Record<string, unknown> = {}): Record<string, unknown> {
  return callPlugin({ op: "event", name, payload });
}

const described = callPlugin({ op: "describe", friday: 1 });
const tools = (described.tools as unknown[]) ?? [];
assert(tools.length === 0, `Pokey should expose no LLM tools, got ${tools.length}`);
assert(!described.instructions, "Pokey should not add LLM instructions");

const loaded = callPlugin({ op: "load", lease: "test-lease" });
assert(loaded.ok === true && loaded.enabled === false, `unexpected load reply: ${JSON.stringify(loaded)}`);

const initial = sendEvent("pokey_status");
assert(initial.enabled === false && initial.presentation_mode === false, "expected disabled initially");

const turnedOn = sendEvent("pokey_toggle", { enabled: true });
assert(turnedOn.enabled === true, "expected enabled after toggle on");

const presOn = sendEvent("pokey_toggle", { presentation_mode: true });
assert(presOn.enabled === true && presOn.presentation_mode === true, "expected presentation mode active");

const configured = sendEvent("pokey_configure", {
  style: "friday",
  color: "mint",
  size: "loud",
  mood: "in_your_face",
  flashes: true,
  sound: "boop",
  volume: 0.9,
  muted: false,
  hotkey: "ctrl+option+k",
  presentation_hotkey: "ctrl+option+m",
  render_preview_path: previewPath,
});
const cfg = configured.config as Record<string, unknown>;
assert(cfg.style === "friday", `expected friday style, got ${cfg.style}`);
assert(cfg.color === "#34D399", `expected mint hex, got ${cfg.color}`);
assert(cfg.size === 2.1, `expected loud size 2.1, got ${cfg.size}`);
assert(cfg.mood === 1, `expected in_your_face mood 1.0, got ${cfg.mood}`);
assert(cfg.sound === "boop", `expected boop sound, got ${cfg.sound}`);
assert(existsSync(configPath), "config file should be persisted");
const saved = JSON.parse(readFileSync(configPath, "utf8"));
assert(saved.style === "friday" && saved.colorHex === "#34D399", "persisted JSON mismatch");

assert(existsSync(previewPath) && statSync(previewPath).size > 2000, "preview PNG should be rendered");
const pngHeader = readFileSync(previewPath).subarray(0, 8);
assert(
  pngHeader.equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])),
  "preview file must be a valid PNG",
);

const badStyle = sendEvent("pokey_configure", { style: "laser" });
assert(typeof badStyle.error === "string", "invalid style must return error");
const badColor = sendEvent("pokey_configure", { color: "not-a-color" });
assert(typeof badColor.error === "string", "invalid color must return error");
const badSound = sendEvent("pokey_configure", { sound: "nonexistent-sound" });
assert(typeof badSound.error === "string", "invalid sound must return error");
const badHotkey = sendEvent("pokey_configure", { hotkey: "ctrl+nonexistent" });
assert(typeof badHotkey.error === "string", "invalid hotkey must return error");

const pokeBurst = sendEvent("pokey_poke", { count: 4, x: 400, y: 300 });
assert(pokeBurst.ok === true && pokeBurst.count === 4 && pokeBurst.level === "mega", `unexpected burst: ${JSON.stringify(pokeBurst)}`);

const forcedJab = sendEvent("pokey_poke", { intensity: "jab", count: 1 });
assert(forcedJab.ok === true && forcedJab.level === "jab", `unexpected forced poke: ${JSON.stringify(forcedJab)}`);

const badIntensity = sendEvent("pokey_poke", { intensity: "nuclear" });
assert(typeof badIntensity.error === "string", "invalid intensity must return error");

const ignored = sendEvent("voice_state", { active: true });
assert(Object.keys(ignored).length === 0, "unrelated broadcast events should return empty object");

const unloaded = callPlugin({ op: "unload" });
assert(Object.keys(unloaded).length === 0, "unload should return empty object");
const afterUnload = sendEvent("pokey_status");
assert(afterUnload.enabled === false && afterUnload.presentation_mode === false, "unload must disable Pokey");

lib.close();
console.log("pokey macOS FFI test: ALL PASSED");
