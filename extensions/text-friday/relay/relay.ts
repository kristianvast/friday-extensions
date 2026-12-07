import { Database } from "bun:sqlite";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

type JSON = Record<string, unknown>;
type Link = { uid: string; email: string; context: string };
type Part = { text?: string; functionCall?: { name: string; args?: JSON }; functionResponse?: unknown };
type Content = { role: "user" | "model"; parts: Part[] };
type Incoming = { id: number; handle: string; text: string };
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

  const answer = async (handle: string, link: Link, text: string) => {
    const now = deps.now();
    const known = histories.get(handle);
    const contents: Content[] = known && now - known.at < freshFor ? known.contents : [];
    contents.push({ role: "user", parts: [{ text }] });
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
        histories.set(handle, { contents: contents.slice(-keepTurns), at: now });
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

  const handle = async ({ handle, text }: Incoming) => {
    const link = deps.links.get(handle);
    const trimmed = text.trim();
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
    if (!trimmed) return;
    return deps.send(handle, await answer(handle, link, trimmed));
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
  let last = Number(read("state.json", {}).last ?? db.query<{ last: number }, []>("SELECT COALESCE(MAX(ROWID), 0) AS last FROM message").get()!.last);
  console.log(`Friday relay: ${links.size} linked, reading after message ${last}`);
  setInterval(() => {
    const rows = newer.all(last);
    for (const row of rows) {
      last = row.id;
      void service.receive({ id: row.id, handle: row.handle, text: row.text ?? decodeBody(row.body) });
    }
    if (rows.length) write("state.json", { last });
  }, 1500);
}
