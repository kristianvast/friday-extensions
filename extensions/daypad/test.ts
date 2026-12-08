import { dlopen, CString } from "bun:ffi";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const root = new URL("../..", import.meta.url).pathname;
const dylibPath = join(root, "build/daypad-1.0.0.dylib");

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(`ASSERTION FAILED: ${msg}`);
}

if (!process.env.FRIDAY_DAYPAD_TEST_CHILD) {
  const workDir = mkdtempSync(join(tmpdir(), "friday-daypad-test-"));
  const outDir = process.env.FRIDAY_DAYPAD_PREVIEW_DIR || workDir;
  const child = Bun.spawn(["bun", new URL(import.meta.url).pathname], {
    env: {
      ...process.env,
      FRIDAY_DAYPAD_TEST_CHILD: "1",
      FRIDAY_DAYPAD_HEADLESS: "1",
      FRIDAY_DAYPAD_OFFLINE: "1",
      FRIDAY_HOME: workDir,
      FRIDAY_DAYPAD_CONFIG: join(workDir, "daypad.json"),
      FRIDAY_DAYPAD_PREVIEW_DIR: outDir,
    },
    stdout: "inherit",
    stderr: "inherit",
  });
  const code = await child.exited;
  rmSync(workDir, { recursive: true, force: true });
  process.exit(code);
}

const fridayHome = process.env.FRIDAY_HOME!;
const configPath = process.env.FRIDAY_DAYPAD_CONFIG!;
const previewDir = process.env.FRIDAY_DAYPAD_PREVIEW_DIR!;

const notesDir = join(fridayHome, "memory/notes");
mkdirSync(notesDir, { recursive: true });
writeFileSync(
  join(notesDir, "kyoto-tea.md"),
  [
    "---",
    "kind: saved",
    "title: Kyoto tea house",
    "collection: Travel",
    "source: https://example.com/kyoto",
    "---",
    "Quiet matcha garden near Philosopher's Path.",
  ].join("\n"),
);

const targetTimestamp = new Date("2026-12-08T14:30:00Z");
const cocoaRef = Date.UTC(2001, 0, 1, 0, 0, 0) / 1000;
const cocoaSec = (d: Date) => d.getTime() / 1000 - cocoaRef;

writeFileSync(
  join(fridayHome, "proactive.json"),
  JSON.stringify({
    reminders: [
      {
        id: "rem-1",
        text: "Send the signed lease to Sara",
        at: cocoaSec(targetTimestamp),
        repeat: "none",
        prompt: false,
      },
      {
        id: "rem-2",
        text: "Review weekly priorities",
        at: cocoaSec(new Date("2026-12-01T09:00:00Z")),
        repeat: "daily",
        prompt: false,
      },
    ],
    settings: {
      nudges: true,
      morningBrief: true,
      morningTime: "08:45",
      eveningWrap: false,
      eveningTime: "16:45",
    },
    lastBrief: { morning: "2026-12-08" },
    history: [
      {
        at: cocoaSec(new Date("2026-12-08T08:45:00Z")),
        kind: "morning",
        text: "Two reminders today and a quiet afternoon for deep focus.",
      },
    ],
  }),
);

const lib = dlopen(dylibPath, { friday_plugin: { args: ["cstring"], returns: "ptr" } });

function callPlugin(payload: Record<string, unknown>): Record<string, unknown> {
  const ptr = lib.symbols.friday_plugin(Buffer.from(JSON.stringify(payload) + "\0"));
  assert(ptr, "friday_plugin returned null");
  return JSON.parse(new CString(ptr).toString());
}

function callTool(tool: string, args: Record<string, unknown> = {}): Record<string, unknown> {
  return callPlugin({ op: "call", tool, arguments: args });
}

function assertValidPng(filePath: string) {
  assert(existsSync(filePath) && statSync(filePath).size > 4000, `PNG missing or too small: ${filePath}`);
  const hdr = readFileSync(filePath).subarray(0, 8);
  assert(
    hdr.equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])),
    `Invalid PNG header: ${filePath}`,
  );
}

const described = callPlugin({ op: "describe", friday: 1 });
const toolNames = ((described.tools as Array<{ name: string }>) ?? []).map((t) => t.name).sort();
assert(
  toolNames.join(",") === "daypad_agenda,daypad_configure,daypad_show,daypad_status,daypad_turn",
  `unexpected tool names: ${toolNames.join(",")}`,
);
assert(Number(described.tick) >= 60, "tick should be >= 60");

const loaded = callPlugin({ op: "load", lease: "test-lease" });
assert(loaded.loaded === true, "load should mark loaded=true");

const jumped = callTool("daypad_turn", { date: "2026-12-08" });
assert(jumped.date === "2026-12-08", `expected 2026-12-08, got ${jumped.date}`);
assert(jumped.day_of_year === 342, `expected day_of_year 342, got ${jumped.day_of_year}`);
assert(jumped.week_of_year === 50, `expected week_of_year 50, got ${jumped.week_of_year}`);
assert(typeof jumped.moon_phase === "string" && (jumped.moon_phase as string).length > 0, "moon_phase missing");

const agenda = callTool("daypad_agenda", { date: "2026-12-08", note: "Ship Daypad v1!" });
assert(agenda.note === "Ship Daypad v1!", `expected red-pen note, got ${agenda.note}`);
assert(
  agenda.morning_brief === "Two reminders today and a quiet afternoon for deep focus.",
  `unexpected morning brief: ${agenda.morning_brief}`,
);
const reminders = (agenda.reminders as Array<Record<string, unknown>>) ?? [];
assert(reminders.length === 2, `expected 2 reminders, got ${reminders.length}`);
const savedItem = agenda.saved_item as Record<string, unknown>;
assert(savedItem?.title === "Kyoto tea house", `expected saved gem, got ${JSON.stringify(savedItem)}`);

const lightPng = join(previewDir, "daypad-light-agenda.png");
const darkPng = join(previewDir, "daypad-dark-agenda.png");
const coverPng = join(previewDir, "daypad-cover.png");
const tornPng = join(previewDir, "daypad-torn.png");

const rLight = callTool("daypad_show", { render_preview_path: lightPng, dark: false, cover: false });
assert(rLight.preview_path === lightPng, "light preview failed");
assertValidPng(lightPng);

const rDark = callTool("daypad_show", { render_preview_path: darkPng, dark: true, cover: false });
assert(rDark.preview_path === darkPng, "dark preview failed");
assertValidPng(darkPng);

const rCover = callTool("daypad_show", { render_preview_path: coverPng, dark: false, cover: true });
assert(rCover.preview_path === coverPng, "cover preview failed");
assertValidPng(coverPng);

const rTorn = callTool("daypad_show", {
  render_preview_path: tornPng,
  dark: false,
  cover: false,
  ripped_left: true,
});
assert(rTorn.preview_path === tornPng, "torn preview failed");
assertValidPng(tornPng);

const configured = callTool("daypad_configure", {
  appearance: "dark",
  size: "small",
  always_on_top: true,
  auto_turn_midnight: true,
  sound: false,
  show_agenda: true,
  show_saved: true,
  language: "nb",
});
const cfg = configured.config as Record<string, unknown>;
assert(cfg.appearance === "dark" && cfg.size === "small" && cfg.always_on_top === true, "configure mismatch");
assert(cfg.auto_turn_midnight === true && cfg.sound === false && cfg.language === "nb", "configure fields mismatch");
assert(existsSync(configPath), "config file should be persisted");

const next = callTool("daypad_turn", { direction: "next" });
assert(next.date === "2026-12-09", `expected 2026-12-09 after next, got ${next.date}`);

const prev = callTool("daypad_turn", { direction: "prev" });
assert(prev.date === "2026-12-08", `expected 2026-12-08 after prev, got ${prev.date}`);

const torn = callTool("daypad_turn", { direction: "tear" });
assert(torn.torn === true && torn.date === "2026-12-09", `unexpected tear result: ${JSON.stringify(torn)}`);
assert(((torn.config as Record<string, unknown>).torn_count as number) === 1, "torn_count should increment");

const badDir = callTool("daypad_turn", { direction: "diagonal" });
assert(typeof badDir.error === "string", "invalid direction must error");
const badDate = callTool("daypad_turn", { date: "2026-02-30" });
assert(typeof badDate.error === "string", "invalid date must error");
const badApp = callTool("daypad_configure", { appearance: "rainbow" });
assert(typeof badApp.error === "string", "invalid appearance must error");
const badSize = callTool("daypad_configure", { size: "gigantic" });
assert(typeof badSize.error === "string", "invalid size must error");
const badLang = callTool("daypad_configure", { language: "klingon" });
assert(typeof badLang.error === "string", "invalid language must error");

const cleared = callTool("daypad_agenda", { date: "2026-12-08", clear_note: true });
assert(cleared.note === undefined, "clear_note must remove note");

const ev = callPlugin({ op: "event", name: "reminder_fired", payload: {} });
assert(ev.ok === true, "event should succeed");

const ticked = callPlugin({ op: "tick" });
assert(typeof ticked === "object" && ticked !== null, "tick must return object");

const unloaded = callPlugin({ op: "unload" });
assert(Object.keys(unloaded).length === 0, "unload must return {}");

lib.close();
console.log("daypad macOS FFI + Friday integration + PNG render test: ALL PASSED");
