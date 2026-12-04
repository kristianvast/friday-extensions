# Friday extensions

Reviewed community extensions for [Friday](https://friday.vastveit.dev). Friday lists every entry in `index.json` on its dashboard's **Extensions** page; installing one shows what it adds and asks first.

## What an extension can do

- **Tools**: functions Friday can call by voice or in chat.
- **Instructions**: a line added to Friday's prompt telling her when to use them.
- **Background tick**: runs every `tick` seconds (at least 60) and may return a note that Friday shows by her eyes.

## Apps

The store also lists whole apps signed with Friday's Developer ID, such as Friday Desktop. Friday installs them in one click: it downloads the zip, checks its SHA-256 against the index, checks the signing team, moves the app to /Applications and opens it. Each app has an `apps/<id>/app.json` (id, name, author, summary, app bundle name, source); publish a signed, notarized build with `bun scripts/publish-app.ts <id> <app.zip>`.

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

`parameters` is standard JSON Schema. Tool names must start with your id, dashes as underscores (`focus-timer` -> `focus_timer_start`). Calls can arrive on any thread, so guard shared state with a lock. See `extensions/focus-timer`.

## Submitting

1. Add `extensions/<id>/` with your `.swift` files and an `extension.json` (id, name, author, summary, version, tools, instructions, tick) that matches what `describe` returns.
2. Run `bun scripts/check.ts`; it builds every extension and compares `describe` with `extension.json`.
3. Open a pull request. After review and merge, the publish job builds it, signs it with Friday's Developer ID, notarizes it, attaches it to a release and adds it to `index.json` with its SHA-256. Friday refuses a download whose hash or declared tools, instructions or tick differ from the index.

To ship an update, bump `version`.
