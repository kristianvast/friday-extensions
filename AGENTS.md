# friday-extensions

Friday's extension index and first-party extensions: native dylibs under `extensions/<id>/`, listed in `index.json`. How extensions work and how one gets published: README.md. The host side is `../FRIDAY/Sources/Friday/Plugins.swift` and `PluginHost.swift`.

## Commands
```bash
bun scripts/check.ts             # builds every extension and compares `describe` with `extension.json`
bun scripts/install.ts <id> ...  # build, sign and install into Friday on this Mac
```

## Finishing a change
After each verified change, small ones included (user decision 2026-12-09):
- Commit it here, staging only your own files.
- Run `bun scripts/install.ts <id>` for each extension you changed.
- Tell the user to press **Restart Friday** to load it. Never restart Friday yourself, and push or publish only when asked.

If a step cannot be done, say which and why in your final message.
