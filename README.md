# Friday extensions

Reviewed community extensions for [Friday](https://friday.vastveit.dev). Friday lists every entry in `index.json` on its dashboard's **Extensions** page; installing one shows what it adds and asks first.

## What an extension can do

- **Tools**: functions Friday can call by voice or in chat.
- **Instructions**: a line added to Friday's prompt telling her when to use them.
- **Background tick**: runs every `tick` seconds (at least 60) and may return a note that Friday shows by her eyes.
- **Use parts of Friday**: see the screen, act on it, call the model and speak progress lines. The listing names them in `uses`, and the install card shows them.
- **Need macOS permissions**: name them in `permissions` (`system_audio`, `calendar`, `input_monitoring`, `automation:<bundle id>`). Friday's onboarding asks for each one in its permission step, and extensions load only after it, so their own prompts never come first.

## Apps

The store also lists whole apps signed with Friday's Developer ID, such as Friday Chat. Friday installs them in one click: it downloads the zip, checks its SHA-256 against the index, checks the signing team, moves the app to /Applications and opens it. Each app has an `apps/<id>/app.json` (id, name, author, summary, app bundle name, source); publish a signed, notarized build with `bun scripts/publish-app.ts <id> <app.zip>`. An app can also ship an extension: `extensions/<id>/` with the same id is published into the app's index entry as `plugin` and `pluginSha256`, and Friday installs it right after the app (`extensions/friday-agents` gives Friday her tools for the jobs she hands to Friday Chat).

## Writing one

An extension is a Swift dynamic library that exports one C function:

```swift
@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
```

The request and the reply are JSON strings; return the reply with `strdup` (Friday frees it). Requests:

| `op` | Request | Reply |
|---|---|---|
| `describe` | `{"op":"describe","friday":1}` | `{"tools":[{"name","description","parameters"}],"instructions":"...","tick":60}` |
| `call` | `{"op":"call","tool":"...","arguments":{...}}` | any JSON object; `error` for failures, `note` for a line Friday says |
| `tick` | `{"op":"tick"}` | `{"note":"..."}` or `{}` |

| `load` | `{"op":"load","lease":"..."}`, for `uses` containing `provider` | `{"note":"..."}`, `{"error":"..."}`, or `{}`; called once when the plugin is enabled/loaded with a revocable lease token |
| `settings` | `{"op":"settings"}` | `{"settings":[Item, ...]}` with current values for Friday's dashboard and menu bar |
| `set` | `{"op":"set","key":"...","value":...}` (`value` omitted for buttons) | `{"settings":[...]}` with refreshed values; add `"error":"..."` on failure |
| `stop` | `{"op":"stop","reason":"..."}`, only with `uses` | `{}`; stop what you are doing, the user started talking |
| `unload` | `{"op":"unload"}` | `{}`; called when the plugin is disabled, uninstalled, updated, or Friday quits; stop child processes and clear resources |

Any op the extension does not recognize must reply `{}` (never an error). `load`, `settings`, and `set` are called on a background thread; dispatch AppKit/UI work to the main queue.

Each `settings` item has: `key` (unique string), `label` (short plain label), `type` (`"toggle"`, `"slider"`, `"choice"`, `"text"`, `"button"`, or `"status"`), `value` (bool for toggle, number for slider, string for choice/text/status; omitted for button), plus optional `section` (groups consecutive items) and `detail` (caption line; for buttons, shown on the left). Sliders add `min`, `max`, positive `step`, and optional `unit` (e.g. `"%"`, `" ms"`). Choices add `options: [{"value":"id","label":"Name"}]`.

`parameters` is standard JSON Schema. Tool names must start with your id, dashes as underscores (`my-notes` -> `my_notes_search`). Calls can arrive on any thread, so guard shared state with a lock.

## Calling Friday

An extension whose `describe` reply and `extension.json` both list `uses` also exports

```swift
@_cdecl("friday_plugin_host")
public func fridayPluginHost(_ callback: @escaping @convention(c) (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?)
```

Friday calls it once at load. The callback takes a JSON request and returns a JSON reply that you `free`. Call it from a background thread, never the main thread (`cancel` is the exception).

| `uses` | `op` | Request | Reply |
|---|---|---|---|
| `screen` | `capture` | `maxWidth`, `quality` | `{"jpeg": base64}` |
| `screen` | `settle` | | `{}` once the screen stops changing |
| `input` | `act` | `name` (`click`, `double_click`, `right_click`, `move`, `drag_and_drop`, `type`, `hotkey`, `scroll`, `wait`), `arguments` with coordinates 0 to 1000 | the action's result |
| `model` | `provider` | | `{"available", "local", "openAI"}` |
| `model` | `generate` | `body` (a generateContent body) | `{"turn": content}` on Friday's screen-driving model |
| `model` | `cancel` | | `{}`; ends a `generate` in flight |
| `voice` | `say` | `text` | `{}`; spoken when the tool was called by voice |
| `voice` | `status` | `text`, empty to clear | `{}`; the line by Friday's eyes |
| `provider` | `model` | `lease`, plus `url` (HTTP loopback), `model`, optional `visionURL` and `visionModel` to set; omit them (just `op` and `lease`) to clear | `{}` or `{"error":"..."}`; routes Friday's model calls locally while set and clears on unload |
| `provider` | `status` | `lease`, `text` (empty to clear) | `{}`; shows loading/ready/error status by Friday's eyes |
| `tasks` | `tasks` | | `{"tasks": [{id, title, agent, folder, stage, asked, summary, questions?}]}`, the jobs Friday handed to Friday Chat |
| `tasks` | `read` | `id`, `limit` | `{"messages": [...]}`, that job's latest turns |
| `tasks` | `reply` | `id`, `text` | `{"sent": true}`; steers a working job or starts its next turn |
| `tasks` | `handoff` | `runner` (your id), `goal`, `folder`, `agent` | `{"started": true}`; Friday keeps the job, its head and cards, and asks you for each turn with the `turn` op |
| `account` | `account` | | `{"gateway", "token"}`: the Friday Cloud gateway and a fresh sign-in token |

An extension that starts hand-offs answers `{"op":"turn","arguments":[...],"folder":"..."}` with `{"turn": {"threadId", "status", "reply", "error", "pendingRequests"}}` or `{"error"}`; `arguments` are Friday Chat's `thread start|send|answer` arguments (`extensions/cloud-handoff` is the example).
| `tasks` | `answer` | `id`, `answers` (`[{question_id, selected, text}]`) | `{"answered": true}` |
| any | `log` | `text` | `{}` |

A tool with `"voice": true` is offered only in voice conversations, never in text chat. A tool with `"narrates": true` in `describe` runs without blocking the voice conversation: Friday speaks each `say` line as it arrives and the tool's `summary` at the end. Its `call` request carries `"spoken": true` then. An extension that acts on the screen owns its own safety: holding the user's input, a way to stop, and asking first when nobody is talking to Friday.

## Install a local build

Build, sign with Friday's team identity, and install one or more local extensions into Friday's plugins folder:

```bash
bun scripts/install.ts friday-keys pokey
```

It validates and builds each extension, signs the `.dylib` for hardened runtime, copies it to `~/Library/Application Support/Friday/plugins/` (or `$FRIDAY_HOME/plugins/`) with a content-hashed filename, removes older builds of that extension, and updates `plugins.json`. Restart Friday from its menu to load the change.

## Submitting

1. Add `extensions/<id>/` with your `.swift` files, an `extension.json` (id, name, author, summary, version, tools, instructions, tick, uses) that matches what `describe` returns, and a `LICENSE` with the MIT License text and your name.
2. Run `bun scripts/check.ts`; it builds every extension and compares `describe` with `extension.json`.
3. Open a pull request. After review and merge, the publish job builds it, signs it with Friday's Developer ID, notarizes it, attaches it to a release and adds it to `index.json` with its SHA-256. Friday refuses a download whose hash or declared tools, instructions or tick differ from the index.

To ship an update, bump `version`.

## License

- **First-party extensions** (author Kristian Vastveit: `animations`, `cloud-handoff`, `friday-agents`; `local-models` by David Remenyik (@DavidRemenyik)), the app listings and the scripts are licensed under the [GNU AGPL v3.0](LICENSE), like [Friday](https://github.com/kristianvast/friday) itself.
- **Community extensions** are MIT: each one carries its own `extensions/<id>/LICENSE` with the MIT License and its author's name, which overrides the repository license for that folder.

Friday Chat lives in [kristianvast/friday-chat](https://github.com/kristianvast/friday-chat) under MIT.
