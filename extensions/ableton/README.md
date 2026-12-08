# Ableton Studio (Friday Extension)

Voice-optimized studio engineer extension for **Ableton Live 11 and 12**. Bundles a zero-dependency Python Remote Script (`FridayStudio`) that runs inside Ableton Live and communicates with Friday over `127.0.0.1:9877`.

## One-time setup

1. Install **Ableton Studio** from Friday's **Extensions** page.
2. Tell Friday *"Set up Ableton"* (runs `ableton_status` with `action="setup"`), which installs `FridayStudio` into `~/Music/Ableton/User Library/Remote Scripts/FridayStudio/`.
3. Restart Ableton Live once, open **Settings -> Link, Tempo & MIDI**, and pick **FridayStudio** in an empty **Control Surface** slot.

## Tools

- `ableton_status` — connection check and Remote Script installer
- `ableton_session` — full Live Set overview + optional Ableton meters & CPU load
- `ableton_transport` — play, stop, record, tempo, time signature, loop, punch, undo/redo, scale, locators
- `ableton_track` — create/delete/duplicate/rename/color/arm/monitor/routing
- `ableton_mixer` — exact or relative dB volume, pan, sends, mute, solo, batch moves, Ableton meters
- `ableton_device` — load stock devices or VST/AU plugins, inspect parameters/presets, set plugin parameters by name (Hz, dB, ms, ratio, or raw), open plugin UI
- `ableton_clip` — Session & Arrangement clip creation, firing, duplication, warping, pitch, gain, quantize
- `ableton_midi` — read, write, transpose, quantize, and humanize MIDI notes
- `ableton_scene` — list, fire, create, duplicate, delete, rename, capture scenes
- `ableton_preset` — save, create, list, inspect, and apply device/plugin or full track-chain presets
- `ableton_template` — save, create, list, inspect, and apply full studio templates, or organize `.als` templates
- `ableton_files` — create studio folders, export/import `.mid` files, and save/bounce audio clips into specific folders
