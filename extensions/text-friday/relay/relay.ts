import { Database } from "bun:sqlite";
import { mkdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { extname, join, resolve, sep } from "node:path";

type JSON = Record<string, unknown>;
type Link = { uid: string; email: string; context: string };
export type Attachment = { readonly path?: string; readonly mimeType?: string | null; readonly data?: Uint8Array; readonly name?: string | null };
type Part = {
  text?: string;
  inlineData?: { mimeType: string; data: string };
  functionCall?: { name: string; args?: JSON };
  functionResponse?: unknown;
};
type Content = { role: "user" | "model"; parts: Part[] };
type Incoming = { id: number; handle: string; text: string; attachments?: readonly Attachment[] };
type Config = { gateway: string; context: string; secret: string; model: string };

export type Deps = {
  readonly config: Config;
  readonly links: Map<string, Link>;
  readonly saveLinks: () => void;
  readonly send: (handle: string, text: string) => Promise<void>;
  readonly fetch: typeof fetch;
  readonly now: () => number;
};

const codeShape = /\b([A-HJ-NP-Z2-9]{6})\b/i;
const freshFor = 30 * 60_000;
const introEvery = 24 * 60 * 60_000;
const maxSteps = 6;
const keepTurns = 20;
const maxFileBytes = 20 * 1024 * 1024;
const maxInlineBytes = 2_500_000;
const attachmentsRoot = resolve(join(homedir(), "Library/Messages/Attachments")) + sep;
const mimeByExt: Record<string, string> = {
  ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png", ".webp": "image/webp",
  ".gif": "image/gif", ".heic": "image/heic", ".pdf": "application/pdf",
  ".caf": "audio/x-caf", ".m4a": "audio/mp4", ".mp3": "audio/mpeg", ".wav": "audio/wav", ".aac": "audio/aac",
};

const supportedMime = (mime: string) => mime.startsWith("image/") || mime.startsWith("audio/") || mime === "application/pdf";

export function resolveMime(mime?: string | null, filename?: string | null): string | null {
  const clean = (mime ?? "").split(";")[0]!.trim().toLowerCase();
  if (clean && clean !== "application/octet-stream") return supportedMime(clean) ? clean : null;
  const guessed = filename ? mimeByExt[extname(filename).toLowerCase()] ?? "" : "";
  return supportedMime(guessed) ? guessed : null;
}

function readAttachment(rawPath?: string): Uint8Array | null {
  if (!rawPath) return null;
  const expanded = rawPath.startsWith("~/") ? join(homedir(), rawPath.slice(2)) : rawPath;
  const full = resolve(expanded);
  if (!full.startsWith(attachmentsRoot)) return null;
  try {
    const size = statSync(full).size;
    if (size <= 0 || size > maxFileBytes) return null;
    return new Uint8Array(readFileSync(full));
  } catch {
    return null;
  }
}

export function decodeBody(blob: Uint8Array | null): string {
  if (!blob) return "";
  const bytes = Buffer.from(blob);
  const marker = bytes.indexOf("NSString");
  if (marker < 0) return "";
  let at = bytes.indexOf(0x2b, marker + 8) + 1;
  if (at <= 0) return "";
  let length = bytes[at++]!;
  if (length === 0x81) {
    length = bytes.readUInt16LE(at);
    at += 2;
  } else if (length === 0x82) {
    length = bytes.readUInt32LE(at);
    at += 4;
  }
  return bytes.subarray(at, at + length).toString("utf8");
}

const prompt = (now: number) => `You are Friday, the user's personal AI companion, and you are texting with them over iMessage.
Write like a good text: short, warm, plain text, no markdown, no headings, no bullet symbols.
Use friday_core_memory and friday_recall whenever their life, people, plans or past activity could matter, and save durable new facts about them with friday_remember.
When the user sends a link, image, PDF or voice note, save it with friday_remember (kind "saved", short title and summary in text, source set to the URL for links or "iMessage" for attachments, a short collection like Recipes, Ideas, Reads, Photos or Voice Notes, and file set to the uploaded file:<sha256> id when present), unless it is just a quick question about a screenshot.
You cannot act on their Mac from here; if they ask for that, say they can ask you on the Mac.
Now: ${new Date(now).toISOString()}.`;

export function relay(deps: Deps) {
  const { config } = deps;
  const histories = new Map<string, { contents: Content[]; at: number }>();
  const introduced = new Map<string, number>();
  const queues = new Map<string, Promise<void>>();

  const call = async (path: string, body: JSON) => {
    const reply = await deps.fetch(new URL(path, config.gateway), {
      method: "POST",
      headers: { authorization: `Bearer ${config.secret}`, "content-type": "application/json" },
      body: JSON.stringify(body),
    });
    return { status: reply.status, json: await reply.json().catch(() => ({})) as JSON };
  };
  const mcp = async (link: Link, method: string, params: JSON) => {
    if (!link.context || !config.context) return null;
    const reply = await deps.fetch(new URL("/mcp", config.context), {
      method: "POST",
      headers: { authorization: `Bearer ${link.context}`, "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
    }).catch(() => null);
    const json = await reply?.json().catch(() => null) as JSON | null;
    return (json?.result as JSON | undefined) ?? null;
  };

  const declarations = async (link: Link) => {
    const listed = await mcp(link, "tools/list", {});
    const tools = Array.isArray(listed?.tools) ? listed.tools as JSON[] : [];
    return tools.map((tool) => ({ name: tool.name, description: tool.description, parametersJsonSchema: tool.inputSchema }));
  };
  const runTool = async (link: Link, name: string, args: JSON) => {
    const result = await mcp(link, "tools/call", { name, arguments: args });
    const content = Array.isArray(result?.content) ? result.content as { text?: string }[] : [];
    return content.map((item) => item.text ?? "").join("\n") || "That tool is unavailable right now.";
  };

  const uploadFile = async (link: Link, mimeType: string, bytes: Uint8Array): Promise<string | null> => {
    if (!link.context || !config.context || bytes.byteLength > maxFileBytes) return null;
    const id = `file:${new Bun.CryptoHasher("sha256").update(bytes).digest("hex")}`;
    const reply = await deps.fetch(new URL(`/v1/context/files/${id}`, config.context), {
      method: "PUT",
      headers: { authorization: `Bearer ${link.context}`, "content-type": mimeType },
      body: bytes,
    }).catch(() => null);
    return reply?.status === 200 ? id : null;
  };

  const prepareAttachments = async (link: Link, attachments: readonly Attachment[]) => {
    const parts: Part[] = [];
    const notes: string[] = [];
    let inlineUsed = 0;
    for (const item of attachments) {
      const mimeType = resolveMime(item.mimeType, item.name ?? item.path);
      if (!mimeType) continue;
      const bytes = item.data ?? readAttachment(item.path);
      if (!bytes || bytes.byteLength === 0 || bytes.byteLength > maxFileBytes) continue;
      const fileId = await uploadFile(link, mimeType, bytes);
      const canInline = inlineUsed + bytes.byteLength <= maxInlineBytes;
      if (canInline) {
        parts.push({ inlineData: { mimeType, data: Buffer.from(bytes).toString("base64") } });
        inlineUsed += bytes.byteLength;
      }
      notes.push(`[Attachment: ${mimeType}${fileId ? `, file=${fileId}` : ""}${canInline ? "" : ", too large to attach inline"}]`);
    }
    return { parts, notes };
  };

  const stripInline = (contents: Content[]): Content[] =>
    contents.map((item) => ({
      role: item.role,
      parts: item.parts.filter((part) => !part.inlineData),
    })).filter((item) => item.parts.length > 0);

  const answer = async (handle: string, link: Link, text: string, attachments: readonly Attachment[] = []) => {
    const now = deps.now();
    const known = histories.get(handle);
    const contents: Content[] = known && now - known.at < freshFor ? [...known.contents] : [];
    const prepared = await prepareAttachments(link, attachments);
    const userText = [text, ...prepared.notes].filter(Boolean).join("\n");
    const userParts: Part[] = [...prepared.parts, ...(userText ? [{ text: userText }] : [])];
    if (!userParts.length) return "I couldn't read that attachment.";
    contents.push({ role: "user", parts: userParts });
    const tools = await declarations(link);
    for (let step = 0; step < maxSteps; step++) {
      const body = {
        systemInstruction: { parts: [{ text: prompt(now) }] },
        contents,
        ...(tools.length ? { tools: [{ functionDeclarations: tools }] } : {}),
      };
      const reply = await call("/v1/imessage/generate", { uid: link.uid, email: link.email, model: config.model, body });
      if (reply.status === 429) return "You've used today's Friday Cloud usage. It resets at midnight UTC.";
      if (reply.status === 403) return "Your Friday Cloud access has ended, so I can't answer here anymore.";
      const content = ((reply.json.candidates as JSON[] | undefined)?.[0]?.content ?? null) as Content | null;
      if (reply.status !== 200 || !content?.parts?.length) return "I couldn't think that through just now. Try again in a moment.";
      contents.push({ role: "model", parts: content.parts });
      const calls = content.parts.filter((part) => part.functionCall);
      if (!calls.length) {
        histories.set(handle, { contents: stripInline(contents).slice(-keepTurns), at: now });
        return content.parts.map((part) => part.text ?? "").join("").trim() || "👍";
      }
      const responses: Part[] = [];
      for (const part of calls) {
        const { name, args } = part.functionCall!;
        responses.push({ functionResponse: { name, response: { result: await runTool(link, name, args ?? {}) } } });
      }
      contents.push({ role: "user", parts: responses });
    }
    histories.delete(handle);
    return "That took more steps than I can do over text. Ask me on your Mac.";
  };

  const handle = async ({ handle, text, attachments = [] }: Incoming) => {
    const link = deps.links.get(handle);
    const trimmed = text.replace(/\uFFFC/g, "").trim();
    if (link && trimmed.toUpperCase() === "STOP") {
      deps.links.delete(handle);
      histories.delete(handle);
      deps.saveLinks();
      return deps.send(handle, "Disconnected. Say \"text Friday\" to Friday on your Mac to connect again.");
    }
    const code = codeShape.exec(trimmed)?.[1];
    if (code && (!link || trimmed.length <= 12)) {
      const claimed = await call("/v1/imessage/claim", { code });
      if (claimed.status === 200 && typeof claimed.json.uid === "string" && typeof claimed.json.email === "string") {
        deps.links.set(handle, { uid: claimed.json.uid, email: claimed.json.email, context: String(claimed.json.context ?? "") });
        histories.delete(handle);
        deps.saveLinks();
        return deps.send(handle, "You're connected. It's Friday: text me anything. Text STOP to disconnect.");
      }
      if (!link) return deps.send(handle, "That code didn't work. Codes last 10 minutes: ask Friday on your Mac for a new one.");
    }
    if (!link) {
      if (deps.now() - (introduced.get(handle) ?? 0) < introEvery) return;
      introduced.set(handle, deps.now());
      return deps.send(handle, "Hi, I'm Friday. To text me, say \"text Friday\" to Friday on your Mac and send me the code it gives you.");
    }
    if (!trimmed && !attachments.length) return;
    return deps.send(handle, await answer(handle, link, trimmed, attachments));
  };

  return {
    receive(message: Incoming) {
      const next = (queues.get(message.handle) ?? Promise.resolve())
        .then(() => handle(message))
        .catch((error) => console.error(`relay: message ${message.id} failed: ${error instanceof Error ? error.message : String(error)}`));
      queues.set(message.handle, next);
      return next;
    },
  };
}

const sendScript = `on run argv
  tell application "Messages"
    set friday to 1st account whose service type = iMessage
    send (item 2 of argv) to participant (item 1 of argv) of friday
  end tell
end run`;

async function sendMessage(handle: string, text: string) {
  const child = Bun.spawn(["osascript", "-e", sendScript, handle, text], { stdout: "ignore", stderr: "pipe" });
  if (await child.exited !== 0) throw new Error(`Messages refused to send: ${(await new Response(child.stderr).text()).trim()}`);
}

if (import.meta.main) {
  const home = process.env.FRIDAY_RELAY_HOME ?? join(homedir(), ".friday-relay");
  mkdirSync(home, { recursive: true, mode: 0o700 });
  const read = (name: string, fallback: unknown) => {
    try {
      return JSON.parse(readFileSync(join(home, name), "utf8"));
    } catch {
      return fallback;
    }
  };
  const write = (name: string, value: unknown) => writeFileSync(join(home, name), JSON.stringify(value, null, 2), { mode: 0o600 });
  const file = read("config.json", {}) as Partial<Config>;
  if (!file.gateway || !file.secret) throw new Error(`Write gateway and secret into ${join(home, "config.json")}`);
  const config: Config = {
    gateway: file.gateway,
    secret: file.secret,
    context: file.context ?? file.gateway.replace("://gateway.", "://context."),
    model: file.model ?? "gemini-4-hydrogen",
  };
  const links = new Map(Object.entries(read("links.json", {}) as Record<string, Link>));
  const service = relay({ config, links, saveLinks: () => write("links.json", Object.fromEntries(links)), send: sendMessage, fetch, now: Date.now });

  const db = new Database(join(homedir(), "Library/Messages/chat.db"), { readonly: true });
  const newer = db.query<{ id: number; handle: string; text: string | null; body: Uint8Array | null }, [number]>(`
    SELECT m.ROWID AS id, h.id AS handle, m.text AS text, m.attributedBody AS body
    FROM message m
    JOIN handle h ON h.ROWID = m.handle_id
    JOIN chat_message_join j ON j.message_id = m.ROWID
    JOIN chat c ON c.ROWID = j.chat_id
    WHERE m.ROWID > ? AND m.is_from_me = 0 AND m.item_type = 0 AND c.style = 45
    ORDER BY m.ROWID`);
  const attachmentsOf = db.query<{ filename: string | null; mime: string | null; name: string | null }, [number]>(`
    SELECT a.filename AS filename, a.mime_type AS mime, a.transfer_name AS name
    FROM attachment a
    JOIN message_attachment_join j ON j.attachment_id = a.ROWID
    WHERE j.message_id = ?`);
  let last = Number(read("state.json", {}).last ?? db.query<{ last: number }, []>("SELECT COALESCE(MAX(ROWID), 0) AS last FROM message").get()!.last);
  console.log(`Friday relay: ${links.size} linked, reading after message ${last}`);
  setInterval(() => {
    const rows = newer.all(last);
    for (const row of rows) {
      last = row.id;
      const attachments: Attachment[] = attachmentsOf.all(row.id)
        .filter((item): item is { filename: string; mime: string | null; name: string | null } => typeof item.filename === "string" && item.filename.length > 0)
        .map((item) => ({ path: item.filename, mimeType: item.mime, name: item.name }));
      void service.receive({ id: row.id, handle: row.handle, text: row.text ?? decodeBody(row.body), attachments });
    }
    if (rows.length) write("state.json", { last });
  }, 1500);
}
