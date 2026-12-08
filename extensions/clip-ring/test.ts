import { dlopen, CString, JSCallback, ptr } from "bun:ffi";
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const root = new URL("../..", import.meta.url).pathname;
const dylibPath = join(root, "build/clip-ring-1.0.0.dylib");

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(`ASSERTION FAILED: ${msg}`);
}

if (!process.env.FRIDAY_CLIP_RING_TEST_CHILD) {
  const workDir = mkdtempSync(join(tmpdir(), "friday-clip-ring-test-"));
  const previewOut = process.env.FRIDAY_CLIP_RING_PREVIEW_PNG || join(workDir, "clip-ring-preview.png");
  const child = Bun.spawn(["bun", new URL(import.meta.url).pathname], {
    env: {
      ...process.env,
      FRIDAY_CLIP_RING_TEST_CHILD: "1",
      FRIDAY_CLIP_RING_HEADLESS: "1",
      FRIDAY_CLIP_RING_DIR: workDir,
      FRIDAY_CLIP_RING_PREVIEW_PNG: previewOut,
    },
    stdout: "inherit",
    stderr: "inherit",
  });
  const code = await child.exited;
  rmSync(workDir, { recursive: true, force: true });
  process.exit(code);
}

const workDir = process.env.FRIDAY_CLIP_RING_DIR!;
const previewPath = process.env.FRIDAY_CLIP_RING_PREVIEW_PNG!;

const lib = dlopen(dylibPath, {
  friday_plugin: { args: ["cstring"], returns: "ptr" },
  friday_plugin_host: { args: ["ptr"], returns: "void" },
});

const libc = dlopen("/usr/lib/libSystem.B.dylib", {
  strdup: { args: ["cstring"], returns: "ptr" },
});

let hostGenerateCalls = 0;
const hostCallback = new JSCallback(
  (reqPtr) => {
    const req = JSON.parse(new CString(reqPtr).toString()) as Record<string, unknown>;
    let reply: Record<string, unknown> = {};
    if (req.op === "generate") {
      hostGenerateCalls += 1;
      reply = {
        turn: {
          parts: [
            {
              text: JSON.stringify({
                description: "Flight confirmation snippet for Oslo to Stavanger.",
                fields: [
                  { key: "booking_ref", value: "SK8841" },
                  { key: "departure", value: "07:40" },
                  { key: "route", value: "OSL-SVG" },
                ],
              }),
            },
          ],
        },
      };
    }
    return libc.symbols.strdup(Buffer.from(JSON.stringify(reply) + "\0"));
  },
  { args: ["ptr"], returns: "ptr" },
);

lib.symbols.friday_plugin_host(hostCallback.ptr);

function callPlugin(payload: Record<string, unknown>): Record<string, unknown> {
  const resPtr = lib.symbols.friday_plugin(Buffer.from(JSON.stringify(payload) + "\0"));
  assert(resPtr, "friday_plugin returned null");
  return JSON.parse(new CString(resPtr).toString());
}

function callTool(tool: string, args: Record<string, unknown> = {}): Record<string, unknown> {
  return callPlugin({ op: "call", tool, arguments: args });
}

const described = callPlugin({ op: "describe", friday: 1 });
const toolNames = ((described.tools as Array<{ name: string }>) ?? []).map((t) => t.name).sort();
assert(
  toolNames.join(",") ===
    "clip_ring_configure,clip_ring_details,clip_ring_history,clip_ring_manage,clip_ring_paste,clip_ring_status",
  `unexpected tools: ${toolNames.join(",")}`,
);
assert(
  JSON.stringify(described.uses) === JSON.stringify(["model"]),
  `expected uses:["model"], got ${JSON.stringify(described.uses)}`,
);

const loaded = callPlugin({ op: "load", lease: "test-lease" });
assert(loaded.ok === true && loaded.loaded === true, `load failed: ${JSON.stringify(loaded)}`);

const concealed = callTool("clip_ring_manage", {
  action: "add_item",
  text: "super-secret-password",
  pasteboard_types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"],
});
assert(concealed.ignored === true, "concealed pasteboard item must be ignored");

const excludedApp = callTool("clip_ring_manage", {
  action: "add_item",
  text: "1password-secret",
  source_bundle_id: "com.1password.1password",
});
assert(excludedApp.ignored === true, "excluded app item must be ignored");

const invoiceRes = callTool("clip_ring_manage", {
  action: "add_item",
  text: "Invoice INV-2291 from Rendersoft LLC\nTotal: $1,240.00\nDue Date: Sep 14, 2026\nEmail: billing@rendersoft.io",
  source_app: "Mail",
  source_bundle_id: "com.apple.mail",
});
const invoiceId = (invoiceRes.item as Record<string, unknown>).id as string;

const colorRes = callTool("clip_ring_manage", {
  action: "add_item",
  text: "#34D399",
  source_app: "Figma",
  source_bundle_id: "com.figma.Desktop",
});
const colorItem = colorRes.item as Record<string, unknown>;
assert(colorItem.tag === "color" && colorItem.color === "#34D399", `color tag failed: ${JSON.stringify(colorItem)}`);
const colorId = colorItem.id as string;

const jsonRes = callTool("clip_ring_manage", {
  action: "add_item",
  text: '{"z":1,"a":"hello"}',
  source_app: "Zed",
  source_bundle_id: "dev.zed.Zed",
});
const jsonItem = jsonRes.item as Record<string, unknown>;
assert(jsonItem.tag === "json", `json tag failed: ${JSON.stringify(jsonItem)}`);
const jsonId = jsonItem.id as string;

const codeRes = callTool("clip_ring_manage", {
  action: "add_item",
  text: "func commitPaste() async throws { return true }",
  source_app: "Zed",
  source_bundle_id: "dev.zed.Zed",
});
const codeItem = codeRes.item as Record<string, unknown>;
assert(codeItem.tag === "code", `code tag failed: ${JSON.stringify(codeItem)}`);
const codeId = codeItem.id as string;

const urlRes = callTool("clip_ring_manage", {
  action: "add_item",
  text: "https://friday.vastveit.dev/extensions",
  source_app: "Safari",
  source_bundle_id: "com.apple.Safari",
});
const urlItem = urlRes.item as Record<string, unknown>;
assert(urlItem.tag === "url", `url tag failed: ${JSON.stringify(urlItem)}`);
const urlId = urlItem.id as string;

const rgbOut = callTool("clip_ring_paste", { item_id: colorId, transform: "color.rgb", stage_only: true });
assert(rgbOut.text === "rgb(52, 211, 153)", `color.rgb failed: ${JSON.stringify(rgbOut)}`);

const swiftColorOut = callTool("clip_ring_paste", { item_id: colorId, transform: "color.swiftui", stage_only: true });
assert(String(swiftColorOut.text).startsWith("Color(red: 0.204"), `color.swiftui failed: ${JSON.stringify(swiftColorOut)}`);

const prettyOut = callTool("clip_ring_paste", { item_id: jsonId, transform: "text.json-pretty", stage_only: true });
assert(String(prettyOut.text).includes('\n  "a" : "hello"'), `json-pretty failed: ${JSON.stringify(prettyOut)}`);

const b64Enc = callTool("clip_ring_paste", { item_id: urlId, transform: "text.base64-encode", stage_only: true });
assert(b64Enc.text === Buffer.from("https://friday.vastveit.dev/extensions").toString("base64"), "base64-encode failed");

const snakeRes = callTool("clip_ring_manage", { action: "add_item", text: "Hello World ClipRing" });
const snakeId = (snakeRes.item as Record<string, unknown>).id as string;
const snakeOut = callTool("clip_ring_paste", { item_id: snakeId, transform: "text.snake-case", stage_only: true });
assert(snakeOut.text === "hello_world_clip_ring", `snake-case failed: ${JSON.stringify(snakeOut)}`);
const camelOut = callTool("clip_ring_paste", { item_id: snakeId, transform: "text.camel-case", stage_only: true });
assert(camelOut.text === "helloWorldClipRing", `camel-case failed: ${JSON.stringify(camelOut)}`);

const sqlOut = callTool("clip_ring_paste", {
  item_ids: [colorId, urlId],
  transform: "marked.quote-join",
  stage_only: true,
});
assert(sqlOut.text === "'#34D399', 'https://friday.vastveit.dev/extensions'", `marked.quote-join failed: ${JSON.stringify(sqlOut)}`);

const jsonArrOut = callTool("clip_ring_paste", {
  item_ids: [colorId, urlId],
  transform: "marked.json-array",
  stage_only: true,
});
assert(JSON.parse(String(jsonArrOut.text)).length === 2, `marked.json-array failed: ${JSON.stringify(jsonArrOut)}`);

const f1 = join(workDir, "alpha.txt");
const f2 = join(workDir, "beta.txt");
writeFileSync(f1, "alpha contents");
writeFileSync(f2, "beta contents");
const fileRes1 = callTool("clip_ring_manage", { action: "add_item", file_paths: [f1] });
const fileRes2 = callTool("clip_ring_manage", { action: "add_item", file_paths: [f2] });
const fileId1 = (fileRes1.item as Record<string, unknown>).id as string;
const fileId2 = (fileRes2.item as Record<string, unknown>).id as string;
const fileContents = callTool("clip_ring_paste", { item_id: fileId1, transform: "file.paste-contents", stage_only: true });
assert(fileContents.text === "alpha contents", `file.paste-contents failed: ${JSON.stringify(fileContents)}`);
const zipped = callTool("clip_ring_paste", { item_ids: [fileId1, fileId2], transform: "marked.zip-files", stage_only: true });
const zipPaths = (zipped.paths as string[]) ?? [];
assert(zipPaths.length === 1 && existsSync(zipPaths[0]), `marked.zip-files failed: ${JSON.stringify(zipped)}`);

const invDetails = callTool("clip_ring_details", { item_id: invoiceId, use_ai: false });
const invFields = (invDetails.fields as Array<{ key: string; value: string }>) ?? [];
const invKeys = invFields.map((f) => f.key.toLowerCase());
assert(invKeys.includes("total") || invKeys.includes("amount"), `expected amount/total in ${JSON.stringify(invFields)}`);
assert(invKeys.includes("email"), `expected email in ${JSON.stringify(invFields)}`);
assert(invKeys.includes("reference_code"), `expected reference_code INV-2291 in ${JSON.stringify(invFields)}`);

const pasteField = callTool("clip_ring_paste", { item_id: invoiceId, detail_field: "email", stage_only: true });
assert(pasteField.text === "billing@rendersoft.io", `detail_field paste failed: ${JSON.stringify(pasteField)}`);

const flightRes = callTool("clip_ring_manage", {
  action: "add_item",
  text: "Remember our flight leaves tomorrow morning, check in early!",
});
const flightId = (flightRes.item as Record<string, unknown>).id as string;
const aiDetails = callTool("clip_ring_details", { item_id: flightId, use_ai: true, force_ai: true });
assert(hostGenerateCalls === 1, `expected 1 Friday AI generate call, got ${hostGenerateCalls}`);
const aiFields = (aiDetails.fields as Array<{ key: string; value: string; source: string }>) ?? [];
assert(
  aiFields.some((f) => f.key === "booking_ref" && f.value === "SK8841" && f.source === "ai"),
  `AI Details field missing: ${JSON.stringify(aiDetails)}`,
);

const colCreate = callTool("clip_ring_manage", { action: "create_collection", name: "Work" });
assert(colCreate.ok === true && colCreate.number === 2, `create_collection failed: ${JSON.stringify(colCreate)}`);

const sw2 = callTool("clip_ring_manage", { action: "switch_collection", number: 2 });
assert(sw2.active_collection === "Work", `switch_collection 2 failed: ${JSON.stringify(sw2)}`);
const workClip = callTool("clip_ring_manage", { action: "add_item", text: "Work-only sprint note" });
assert(((workClip.item as Record<string, unknown>).collections as string[]).includes("Work"), "new clip must auto-file in active collection");

const sw1 = callTool("clip_ring_manage", { action: "switch_collection", number: 1 });
assert(sw1.active_collection === "All", "slot 1 must return to All");

const pinRes = callTool("clip_ring_manage", { action: "pin", item_id: invoiceId });
assert(pinRes.pinned === true, "pin failed");

const groupRes = callTool("clip_ring_manage", { action: "group", item_ids: [codeId, urlId] });
const groupId = ((groupRes.group as Record<string, unknown>).id as string);
assert(groupId && (groupRes.group as Record<string, unknown>).group_count === 2, `group failed: ${JSON.stringify(groupRes)}`);
const groupPaste = callTool("clip_ring_paste", { item_id: groupId, stage_only: true });
assert(
  String(groupPaste.text).includes("commitPaste") && String(groupPaste.text).includes("friday.vastveit.dev"),
  `group paste failed: ${JSON.stringify(groupPaste)}`,
);
const ungroupRes = callTool("clip_ring_manage", { action: "ungroup", item_id: groupId });
assert(ungroupRes.ungrouped_count === 2, `ungroup failed: ${JSON.stringify(ungroupRes)}`);

const simTarget = callTool("clip_ring_manage", { action: "add_item", text: "Invoice INV-3000 Rendersoft LLC billing@rendersoft.io" });
const simId = (simTarget.item as Record<string, unknown>).id as string;
const sims = callTool("clip_ring_manage", { action: "similar", item_id: simId });
assert(((sims.similar as Array<{ id: string }>) ?? []).some((s) => s.id === invoiceId), `similar failed: ${JSON.stringify(sims)}`);

let st = callTool("clip_ring_manage", { action: "key_action", key: "v" });
assert(st.ring_open === true && st.selected_index === 0, "first V must open ring at index 0");

st = callTool("clip_ring_manage", { action: "key_action", key: "v" });
assert(st.selected_index === 1, "second V must cycle to index 1");

st = callTool("clip_ring_manage", { action: "key_action", key: "b" });
assert(st.selected_index === 0, "Smart Back B in main list must step back to index 0");

st = callTool("clip_ring_manage", { action: "key_action", key: "x" });
assert(st.side_stage === "transform" && st.last_back_context === "transform", "X must open transform side panel");

st = callTool("clip_ring_manage", { action: "key_action", key: "space" });
assert(st.side_stage === "preview", "Space must open preview panel");

st = callTool("clip_ring_manage", { action: "key_action", key: "space", double_tap: true });
assert(st.ring_open === false && st.reference_count === 1, `Space x2 must pop to Reference and close ring: ${JSON.stringify(st)}`);

st = callTool("clip_ring_manage", { action: "key_action", key: "v", hold: true });
assert(st.ring_open === true && st.pinned_open === true, "Hold V on first press must pin ring open");

st = callTool("clip_ring_manage", { action: "key_action", key: "release_cmd" });
assert(st.ring_open === true, "Releasing Cmd while pinned open must keep ring open");

st = callTool("clip_ring_manage", { action: "key_action", key: "f" });
assert(st.search_active === true, "F must activate search");
st = callTool("clip_ring_manage", { action: "key_action", key: "char", text: "rendersoft" });
assert(st.search_query === "rendersoft" && Number(st.visible_items) >= 1, `Live search failed: ${JSON.stringify(st)}`);
st = callTool("clip_ring_manage", { action: "key_action", key: "escape" });
assert(st.search_active === false && st.ring_open === true, "First Esc clears search");
st = callTool("clip_ring_manage", { action: "key_action", key: "escape" });
assert(st.ring_open === false, "Second Esc closes ring");

const configured = callTool("clip_ring_configure", {
  open_delay_ms: 120,
  interaction_sounds: true,
  show_hints: true,
  render_preview_path: previewPath,
});
assert((configured.settings as Record<string, unknown>).open_delay_ms === 120, "open_delay_ms failed");
assert(existsSync(previewPath) && statSync(previewPath).size > 5000, `preview PNG missing or too small: ${previewPath}`);
const pngHeader = readFileSync(previewPath).subarray(0, 8);
assert(
  pngHeader.equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])),
  "preview file must be valid PNG",
);

const unloaded = callPlugin({ op: "unload" });
assert(Object.keys(unloaded).length === 0, "unload must return {}");

lib.close();
console.log("clip-ring macOS FFI test: ALL PASSED");
