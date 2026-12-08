import Foundation

private let instructions = "Control Ableton Live like a studio engineer with the ableton_* tools. Start with ableton_status if Live isn't connected (action='setup' installs the FridayStudio Remote Script). Use ableton_session to inspect tracks, devices, scenes, locators, and meters; ableton_transport for playback, tempo, loop, recording, undo, and locators; ableton_track and ableton_mixer for tracks, routing, dB levels, pan, sends, solo, and mute; ableton_device to load stock devices or VST/AU plugins and inspect or change specific plugin parameters by name; ableton_clip, ableton_midi, and ableton_scene for clips, MIDI notes, and scenes; ableton_preset and ableton_template to create, save, list, and apply device/plugin presets and full session templates; and ableton_files to create studio folders, export or import MIDI files, and save or bounce audio into specific folders."

private let toolSchemas: [JSON] = [
    [
        "name": "ableton_status",
        "description": "Check whether Ableton Live is connected via the bundled FridayStudio Remote Script, or install/update the Remote Script into Ableton's User Library.",
        "parameters": [
            "type": "object",
            "properties": [
                "action": ["type": "string", "enum": ["status", "setup"], "description": "Use 'status' (default) to check Live connection and script status, or 'setup' to install/update the FridayStudio Remote Script."],
            ],
        ],
    ],
    [
        "name": "ableton_session",
        "description": "Inspect the open Ableton Live session: tempo, time signature, play state, playhead bar, loop, scale, tracks (mixer, devices, clips), return tracks, master track, scenes, locators, and optional track/master meters.",
        "parameters": [
            "type": "object",
            "properties": [
                "include_meters": ["type": "boolean", "description": "Include track/master output meters and CPU load."],
            ],
        ],
    ],
    [
        "name": "ableton_transport",
        "description": "Control Ableton Live transport, recording, tempo, time signature, metronome, loop braces, punch-in/out, undo/redo, scale, and arrangement locators.",
        "parameters": [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "enum": ["play", "stop", "continue", "record", "stop_record", "session_record", "capture_midi", "stop_all_clips", "undo", "redo", "tap_tempo", "set", "jump_next_cue", "jump_prev_cue", "jump_to_cue", "add_cue", "delete_cue", "rename_cue"],
                    "description": "Transport or locator action.",
                ],
                "tempo": ["type": "number", "description": "Song tempo in BPM (20-999)."],
                "signature_numerator": ["type": "integer", "description": "Time signature numerator (e.g. 4, 3, 6)."],
                "signature_denominator": ["type": "integer", "description": "Time signature denominator (e.g. 4, 8)."],
                "bar": ["type": "number", "description": "1-based bar number to jump to or place a locator."],
                "position": ["type": "string", "description": "Position in beats or 'bar.beat.sixteenth' (e.g. '17.1.1')."],
                "metronome": ["type": "boolean", "description": "Turn metronome on or off."],
                "overdub": ["type": "boolean", "description": "Turn arrangement overdub on or off."],
                "loop": ["type": "boolean", "description": "Turn arrangement loop on or off."],
                "loop_start_bar": ["type": "number", "description": "1-based bar where loop starts."],
                "loop_end_bar": ["type": "number", "description": "1-based bar where loop ends."],
                "loop_bars": ["type": "number", "description": "Loop length in bars."],
                "punch_in": ["type": "boolean", "description": "Enable/disable punch-in."],
                "punch_out": ["type": "boolean", "description": "Enable/disable punch-out."],
                "name": ["type": "string", "description": "Locator name for jump_to_cue, add_cue, delete_cue, or rename_cue."],
                "new_name": ["type": "string", "description": "New locator name for rename_cue."],
                "scale_name": ["type": "string", "description": "Live 12 scale name (e.g. 'Minor', 'Major')."],
                "root_note": ["type": "string", "description": "Live 12 root note (e.g. 'C', 'F#', 'A')."],
                "scale_mode": ["type": "boolean", "description": "Enable/disable Live 12 scale mode."],
            ],
        ],
    ],
    [
        "name": "ableton_track",
        "description": "Create, delete, duplicate, rename, color, select, arm, set monitoring, fold groups, or inspect/set input and output routing on Ableton tracks.",
        "parameters": [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "enum": ["create_audio", "create_midi", "create_return", "delete", "duplicate", "rename", "set", "select", "routing_options"],
                    "description": "Track operation.",
                ],
                "track": ["type": "string", "description": "Target track name, 0-based index, 'selected', 'master', or 'return A'."],
                "name": ["type": "string", "description": "Name for the track."],
                "index": ["type": "integer", "description": "Insert position (-1 appends to end)."],
                "color": ["type": "string", "description": "Color name (e.g. 'red', 'blue', 'mint') or Ableton palette index 0-69."],
                "arm": ["type": "boolean", "description": "Arm or disarm track for recording."],
                "monitor": ["type": "string", "enum": ["in", "auto", "off"], "description": "Track monitoring mode."],
                "fold": ["type": "boolean", "description": "Fold or unfold a group track."],
                "input_type": ["type": "string", "description": "Input routing type display name (e.g. 'Ext. In', 'Resampling')."],
                "input_channel": ["type": "string", "description": "Input routing channel display name (e.g. '1', '1/2')."],
                "output_type": ["type": "string", "description": "Output routing type display name (e.g. 'Master', 'Ext. Out')."],
                "output_channel": ["type": "string", "description": "Output routing channel display name."],
            ],
            "required": ["action"],
        ],
    ],
    [
        "name": "ableton_mixer",
        "description": "Adjust track, return, and master mixer controls (exact or relative dB volume, pan, sends, mute, solo, crossfader) for one track or a batch of tracks, or read Ableton's live output/input meters and CPU load.",
        "parameters": [
            "type": "object",
            "properties": [
                "action": ["type": "string", "enum": ["set", "meters", "unsolo_all"], "description": "Use 'set' (default) to change mixer settings, 'meters' to read live Ableton track/master meters, or 'unsolo_all' to clear all solos."],
                "track": ["type": "string", "description": "Track name, index, 'selected', 'master', or 'return A'."],
                "volume_db": ["type": "number", "description": "Exact track volume in dB (e.g. -6, 0, -12)."],
                "relative_db": ["type": "number", "description": "Relative volume move in dB (e.g. -2 to pull down 2 dB, +1.5 to boost)."],
                "pan": ["type": "string", "description": "Panning value (-1 to 1, 'C', '30L', '50R')."],
                "mute": ["type": "boolean", "description": "Mute or unmute track."],
                "solo": ["type": "boolean", "description": "Solo or unsolo track."],
                "send": ["type": "string", "description": "Send letter ('A'), index, or return track name (e.g. 'Reverb')."],
                "send_db": ["type": "number", "description": "Send level in dB."],
                "send_value": ["type": "number", "description": "Send level as 0-1 or 0-100 percent."],
                "crossfader": ["type": "number", "description": "Master crossfader (-1 to 1)."],
                "changes": [
                    "type": "array",
                    "description": "Batch of mixer adjustments applied in one undo step.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "track": ["type": "string"],
                            "volume_db": ["type": "number"],
                            "relative_db": ["type": "number"],
                            "pan": ["type": "string"],
                            "mute": ["type": "boolean"],
                            "solo": ["type": "boolean"],
                            "send": ["type": "string"],
                            "send_db": ["type": "number"],
                            "send_value": ["type": "number"],
                        ],
                    ],
                ],
            ],
        ],
    ],
    [
        "name": "ableton_device",
        "description": "Control Ableton stock devices and third-party VST/AU plugins: list devices, inspect a plugin's parameters and presets, search/load devices or plugins, toggle bypass, open/close plugin UI, switch built-in presets, and set one or many parameters by name (in Hz, dB, ms, ratio, or raw values).",
        "parameters": [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "enum": ["list", "inspect", "load", "set_params", "enable", "disable", "toggle", "delete", "move", "editor", "set_preset", "browser_search"],
                    "description": "Device or plugin operation.",
                ],
                "track": ["type": "string", "description": "Track name, index, 'selected', 'master', or 'return A'."],
                "device": ["type": "string", "description": "Device or plugin name or 0-based index on the track."],
                "name": ["type": "string", "description": "Device, effect, instrument, or VST/AU plugin name to load or search."],
                "category": ["type": "string", "description": "Optional browser category ('audio_effects', 'instruments', 'midi_effects', 'plugins', 'drums', 'sounds', 'user_library', 'packs')."],
                "query": ["type": "string", "description": "Search query for browser_search."],
                "filter": ["type": "string", "description": "Filter parameter names during inspect (e.g. 'freq', 'threshold', 'mix')."],
                "parameter": ["type": "string", "description": "Single parameter name or index to set (shorthand for parameters array)."],
                "value": ["type": "number", "description": "Numeric parameter value (raw in min..max)."],
                "display": ["type": "string", "description": "Human display value for parameter (e.g. '80 Hz', '-18 dB', '250 ms', '4:1', 'On')."],
                "normalized": ["type": "number", "description": "Normalized 0..1 parameter value."],
                "delta": ["type": "number", "description": "Relative delta to add to current raw parameter value."],
                "parameters": [
                    "type": "array",
                    "description": "Multiple parameter changes on the device/plugin applied in one undo step.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string", "description": "Parameter name or index."],
                            "display": ["type": "string", "description": "Target display text (e.g. '100 Hz', '-6 dB', 'On')."],
                            "value": ["type": "number", "description": "Raw parameter value."],
                            "normalized": ["type": "number", "description": "Normalized 0..1 value."],
                            "delta": ["type": "number", "description": "Relative raw delta."],
                        ],
                    ],
                ],
                "open": ["type": "boolean", "description": "Open or close plugin floating editor window."],
                "preset": ["type": "string", "description": "Built-in plugin preset name or index for set_preset."],
                "target_track": ["type": "string", "description": "Destination track for move."],
                "position": ["type": "integer", "description": "Destination device index for move or load."],
            ],
            "required": ["action"],
        ],
    ],
    [
        "name": "ableton_clip",
        "description": "List, inspect, create, fire, stop, delete, duplicate, quantize, crop, or edit Session and Arrangement clips (including audio warp, gain, and pitch).",
        "parameters": [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "enum": ["list", "info", "create_midi", "create_audio", "fire", "stop", "delete", "duplicate", "set", "quantize", "crop", "duplicate_loop"],
                    "description": "Clip operation.",
                ],
                "track": ["type": "string", "description": "Track name or index."],
                "slot": ["type": "integer", "description": "0-based Session View clip slot index."],
                "clip": ["type": "string", "description": "Clip name to look up."],
                "arrangement_index": ["type": "integer", "description": "0-based Arrangement clip index."],
                "arrangement_bar": ["type": "number", "description": "1-based Arrangement bar for create_midi or create_audio."],
                "to_arrangement_bar": ["type": "number", "description": "1-based Arrangement bar to duplicate a clip to."],
                "to_track": ["type": "string", "description": "Destination track for duplicate."],
                "to_slot": ["type": "integer", "description": "Destination slot index for duplicate."],
                "name": ["type": "string", "description": "Clip name."],
                "path": ["type": "string", "description": "Audio file path for create_audio."],
                "length": ["type": "string", "description": "Clip length in beats (e.g. '4', '16') or bars ('4 bars')."],
                "color": ["type": "string", "description": "Clip color name or palette index."],
                "muted": ["type": "boolean"],
                "looping": ["type": "boolean"],
                "loop_start": ["type": "number"],
                "loop_end": ["type": "number"],
                "warping": ["type": "boolean"],
                "warp_mode": ["type": "string", "enum": ["beats", "tones", "texture", "repitch", "complex", "complex_pro"]],
                "gain": ["type": "number", "description": "Audio clip gain 0..1 (0.4 is 0 dB)."],
                "pitch_coarse": ["type": "integer", "description": "Audio clip transpose in semitones (-48 to +48)."],
                "pitch_fine": ["type": "integer", "description": "Audio clip detune in cents (-50 to +50)."],
                "grid": ["type": "string", "description": "Quantize grid ('1/4', '1/8', '1/8t', '1/16', '1/16t', '1/32')."],
                "amount": ["type": "number", "description": "Quantize strength 0..1."],
            ],
            "required": ["action"],
        ],
    ],
    [
        "name": "ableton_midi",
        "description": "Read, add, replace, clear, transpose, quantize, or humanize notes inside an Ableton MIDI clip.",
        "parameters": [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "enum": ["get_notes", "add_notes", "replace_notes", "clear_notes", "transpose", "quantize", "humanize"],
                    "description": "MIDI note operation.",
                ],
                "track": ["type": "string", "description": "MIDI track name or index."],
                "slot": ["type": "integer", "description": "0-based clip slot index."],
                "clip": ["type": "string", "description": "Clip name."],
                "name": ["type": "string", "description": "Clip name if auto-creating an empty MIDI clip."],
                "length": ["type": "string", "description": "Length in beats or bars if auto-creating a clip."],
                "semitones": ["type": "integer", "description": "Semitones to transpose (+12 up an octave, -2 down a whole step)."],
                "grid": ["type": "string", "description": "Quantize grid ('1/4', '1/8', '1/16', '1/32')."],
                "amount": ["type": "number", "description": "Quantize strength 0..1."],
                "timing_beats": ["type": "number", "description": "Max humanize timing jitter in beats (default 0.015)."],
                "velocity_range": ["type": "integer", "description": "Max humanize velocity jitter (default 8)."],
                "notes": [
                    "type": "array",
                    "description": "Notes to add or replace. Pitch accepts MIDI int (60=C3) or note name ('C3', 'F#4').",
                    "items": [
                        "type": "object",
                        "properties": [
                            "pitch": ["type": "string", "description": "MIDI note number or name (e.g. 'C3', '60')."],
                            "start": ["type": "number", "description": "Start time in beats (0-based inside clip)."],
                            "duration": ["type": "number", "description": "Duration in beats."],
                            "velocity": ["type": "integer", "description": "Velocity 1-127."],
                            "mute": ["type": "boolean"],
                        ],
                        "required": ["pitch", "start", "duration"],
                    ],
                ],
            ],
            "required": ["action"],
        ],
    ],
    [
        "name": "ableton_scene",
        "description": "List, fire, create, duplicate, delete, rename, set tempo on, or capture playing clips into Session View scenes.",
        "parameters": [
            "type": "object",
            "properties": [
                "action": ["type": "string", "enum": ["list", "fire", "create", "duplicate", "delete", "set", "capture_and_insert"], "description": "Scene operation."],
                "scene": ["type": "string", "description": "Scene name or 0-based index."],
                "name": ["type": "string", "description": "Scene name."],
                "index": ["type": "integer", "description": "Insert index (-1 appends)."],
                "color": ["type": "string", "description": "Scene color name or palette index."],
                "tempo": ["type": "number", "description": "Scene launch tempo in BPM."],
            ],
            "required": ["action"],
        ],
    ],
    [
        "name": "ableton_preset",
        "description": "Make, save, list, inspect, delete, and apply device/plugin or full track-chain presets (stored as reusable JSON presets in a default or custom folder), or load native Ableton browser presets.",
        "parameters": [
            "type": "object",
            "properties": [
                "action": ["type": "string", "enum": ["save", "create", "apply", "load_browser", "list", "inspect", "delete"], "description": "Preset operation."],
                "name": ["type": "string", "description": "Preset name (e.g. 'Lead Vocal Chain', 'Warm FabFilter EQ')."],
                "folder": ["type": "string", "description": "Optional subfolder or full folder path (defaults to ~/Music/Ableton/User Library/Friday Studio/Presets)."],
                "track": ["type": "string", "description": "Source track (for save) or target track (for apply/load_browser)."],
                "device": ["type": "string", "description": "Specific device or plugin name/index (omit on save to capture the whole track chain)."],
                "replace": ["type": "boolean", "description": "When applying, replace the track's existing device chain."],
                "reuse_existing": ["type": "boolean", "description": "When applying, update matching devices already on the track instead of loading duplicates."],
                "devices": [
                    "type": "array",
                    "description": "For action='create': define a preset's devices and parameters directly.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string"],
                            "class_name": ["type": "string"],
                            "is_plugin": ["type": "boolean"],
                            "parameters": [
                                "type": "array",
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "name": ["type": "string"],
                                        "value": ["type": "number"],
                                        "display": ["type": "string"],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
                "apply_now": ["type": "boolean", "description": "For action='create': also apply the new preset to 'track' immediately."],
            ],
            "required": ["action"],
        ],
    ],
    [
        "name": "ableton_template",
        "description": "Make, save, list, inspect, delete, and apply full Ableton studio session templates (tempo, signature, tracks, colors, mixer, sends, device/plugin chains, return tracks, scenes), or copy an .als Live Set into Ableton's Templates folder.",
        "parameters": [
            "type": "object",
            "properties": [
                "action": ["type": "string", "enum": ["save", "create", "apply", "list", "inspect", "delete", "save_als"], "description": "Template operation."],
                "name": ["type": "string", "description": "Template name (e.g. 'Vocal Recording Session', 'Techno Live Set')."],
                "folder": ["type": "string", "description": "Optional subfolder or full folder path (defaults to ~/Music/Ableton/User Library/Friday Studio/Templates)."],
                "tempo": ["type": "number", "description": "For action='create': template BPM."],
                "signature_numerator": ["type": "integer", "description": "For action='create': time signature numerator."],
                "signature_denominator": ["type": "integer", "description": "For action='create': time signature denominator."],
                "tracks": [
                    "type": "array",
                    "description": "For action='create': audio/MIDI tracks to include in the template.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string"],
                            "kind": ["type": "string", "enum": ["audio", "midi"]],
                            "color": ["type": "string"],
                            "volume_db": ["type": "number"],
                            "pan": ["type": "string"],
                            "devices": [
                                "type": "array",
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "name": ["type": "string"],
                                        "class_name": ["type": "string"],
                                        "is_plugin": ["type": "boolean"],
                                        "parameters": [
                                            "type": "array",
                                            "items": [
                                                "type": "object",
                                                "properties": [
                                                    "name": ["type": "string"],
                                                    "value": ["type": "number"],
                                                    "display": ["type": "string"],
                                                ],
                                            ],
                                        ],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
                "return_tracks": [
                    "type": "array",
                    "description": "For action='create': return tracks (e.g. Reverb, Delay) to include.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string"],
                            "color": ["type": "string"],
                            "volume_db": ["type": "number"],
                            "devices": [
                                "type": "array",
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "name": ["type": "string"],
                                        "class_name": ["type": "string"],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
                "apply_now": ["type": "boolean", "description": "For action='create': build the template in the open Live Set immediately."],
                "source_path": ["type": "string", "description": "For action='save_als': path to an existing .als Live Set to save into Ableton's Templates folder."],
            ],
            "required": ["action"],
        ],
    ],
    [
        "name": "ableton_files",
        "description": "Create studio folders, list folders, export Ableton MIDI clips as real .mid files into specific folders, import .mid or audio files into Ableton, and save audio clips or bounce/resample tracks into specific folders.",
        "parameters": [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "enum": ["mkdir", "list", "export_midi", "import_midi", "save_audio", "import_audio", "bounce_start", "bounce_finish"],
                    "description": "Folder, MIDI file, or audio file operation.",
                ],
                "folder": ["type": "string", "description": "Target folder path (e.g. '~/Music/Ableton/Projects/MySong/MIDI' or relative to Friday Studio folder). Created automatically when saving files."],
                "subfolders": ["type": "array", "items": ["type": "string"], "description": "For action='mkdir': optional list of child folders to create inside 'folder' (e.g. ['Stems', 'Vocals', 'MIDI', 'Bounces', 'Presets'])."],
                "filename": ["type": "string", "description": "Output file name (e.g. 'chorus_chords.mid', 'lead_vocal_take1.wav')."],
                "path": ["type": "string", "description": "File path for import_midi, import_audio, or source_path for save_audio."],
                "track": ["type": "string", "description": "Ableton track name or index."],
                "slot": ["type": "integer", "description": "0-based Session clip slot index."],
                "clip": ["type": "string", "description": "Clip name."],
                "arrangement_index": ["type": "integer", "description": "0-based Arrangement clip index."],
                "arrangement_bar": ["type": "number", "description": "1-based Arrangement bar for import_audio."],
                "source": ["type": "string", "description": "For action='bounce_start': 'master'/'Resampling' or a specific track name to bounce."],
                "start_bar": ["type": "number", "description": "For action='bounce_start': 1-based start bar."],
                "bars": ["type": "number", "description": "For action='bounce_start': number of bars to bounce."],
                "bounce_track": ["type": "string", "description": "For action='bounce_finish': bounce track name (defaults to last bounce)."],
                "delete_bounce_track": ["type": "boolean", "description": "For action='bounce_finish': remove the temporary bounce track after saving."],
            ],
            "required": ["action"],
        ],
    ],
]

private func handleStatus(_ args: JSON) -> JSON {
    let action = (args["action"] as? String ?? "status").lowercased()
    var scriptUpdated = false
    var scriptError: String? = nil

    if action == "setup" {
        let res = RemoteScript.ensureUpToDate()
        scriptUpdated = res.updated
        scriptError = res.error
    }

    let installed = RemoteScript.isInstalled()
    let installedVer = RemoteScript.installedVersion()
    let ping = BridgeClient.send("ping", timeout: 2.0)
    let connected = ping["connected"] as? Bool == true

    var reply: JSON = [
        "connected": connected,
        "port": Int(BridgeClient.port),
        "script_installed": installed,
        "script_version": installedVer ?? RemoteScript.scriptVersion,
        "script_path": RemoteScript.installDirectory.path,
        "studio_folder": StudioFiles.baseDir.path,
    ]
    if scriptUpdated { reply["script_updated"] = true }
    if let scriptError { reply["setup_warning"] = scriptError }

    if connected {
        reply["live_version"] = ping["live_version"] ?? "unknown"
        reply["live_variant"] = ping["live_variant"] ?? ""
        reply["tempo"] = ping["tempo"] ?? 120
        reply["is_playing"] = ping["is_playing"] ?? false
        reply["track_count"] = ping["track_count"] ?? 0
        reply["message"] = "Connected to Ableton Live \(ping["live_version"] ?? "")."
    } else if !installed {
        reply["message"] = "Ableton Live is not connected and the FridayStudio Remote Script is not installed yet. Call ableton_status with action='setup' to install it."
    } else {
        reply["message"] = "FridayStudio Remote Script is installed at \(RemoteScript.installDirectory.path), but Ableton Live is not responding on port \(BridgeClient.port). Open Ableton Live and select 'FridayStudio' in Settings -> Link, Tempo & MIDI -> Control Surface (restart Live once after first install)."
    }
    return reply
}

private func handlePreset(_ args: JSON) -> JSON {
    let action = (args["action"] as? String ?? "list").lowercased()
    let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let folder = args["folder"] as? String

    switch action {
    case "list":
        return StudioFiles.listJSONLibrary(root: StudioFiles.presetsDir, folder: folder)

    case "inspect":
        guard !name.isEmpty else { return ["error": "Provide the preset name to inspect."] }
        do {
            let loaded = try StudioFiles.loadPresetFile(name: name, folder: folder)
            return ["path": loaded.url.path, "preset": loaded.data]
        } catch {
            return ["error": error.localizedDescription]
        }

    case "delete":
        guard !name.isEmpty else { return ["error": "Provide the preset name to delete."] }
        return StudioFiles.deleteLibraryFile(name: name, folder: folder, root: StudioFiles.presetsDir)

    case "save":
        guard !name.isEmpty else { return ["error": "Provide a name for the preset."] }
        var captureArgs: JSON = [:]
        if let track = args["track"] { captureArgs["track"] = track }
        if let device = args["device"] { captureArgs["device"] = device }
        let snap = BridgeClient.send("capture_preset", args: captureArgs)
        if snap["error"] != nil { return snap }
        return StudioFiles.savePreset(name: name, folder: folder, data: snap)

    case "create":
        guard !name.isEmpty else { return ["error": "Provide a name for the new preset."] }
        guard let devices = args["devices"] as? [JSON], !devices.isEmpty else {
            return ["error": "Provide a non-empty 'devices' array to create a preset."]
        }
        let presetData: JSON = [
            "scope": devices.count == 1 ? "device" : "chain",
            "devices": devices,
        ]
        var saved = StudioFiles.savePreset(name: name, folder: folder, data: presetData)
        if saved["error"] != nil { return saved }
        if args["apply_now"] as? Bool == true {
            var applyArgs: JSON = ["preset": presetData]
            if let track = args["track"] { applyArgs["track"] = track }
            if let device = args["device"] { applyArgs["device"] = device }
            if let replace = args["replace"] { applyArgs["replace"] = replace }
            if let reuse = args["reuse_existing"] { applyArgs["reuse_existing"] = reuse }
            saved["applied"] = BridgeClient.send("apply_preset", args: applyArgs)
        }
        return saved

    case "apply":
        guard !name.isEmpty else { return ["error": "Provide the preset name to apply."] }
        do {
            let loaded = try StudioFiles.loadPresetFile(name: name, folder: folder)
            var applyArgs: JSON = ["preset": loaded.data]
            if let track = args["track"] { applyArgs["track"] = track }
            if let device = args["device"] { applyArgs["device"] = device }
            if let replace = args["replace"] { applyArgs["replace"] = replace }
            if let reuse = args["reuse_existing"] { applyArgs["reuse_existing"] = reuse }
            var res = BridgeClient.send("apply_preset", args: applyArgs, timeout: 15.0)
            res["preset_path"] = loaded.url.path
            return res
        } catch {
            return ["error": error.localizedDescription]
        }

    case "load_browser":
        guard !name.isEmpty else { return ["error": "Provide the Ableton browser preset name to load."] }
        var devArgs: JSON = ["action": "load", "name": name, "category": "user_library"]
        if let track = args["track"] { devArgs["track"] = track }
        let res = BridgeClient.send("device", args: devArgs)
        if res["error"] != nil {
            devArgs["category"] = "sounds"
            return BridgeClient.send("device", args: devArgs)
        }
        return res

    default:
        return ["error": "Unknown preset action '\(action)'."]
    }
}

private func handleTemplate(_ args: JSON) -> JSON {
    let action = (args["action"] as? String ?? "list").lowercased()
    let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let folder = args["folder"] as? String

    switch action {
    case "list":
        return StudioFiles.listJSONLibrary(root: StudioFiles.templatesDir, folder: folder)

    case "inspect":
        guard !name.isEmpty else { return ["error": "Provide the template name to inspect."] }
        do {
            let loaded = try StudioFiles.loadTemplateFile(name: name, folder: folder)
            return ["path": loaded.url.path, "template": loaded.data]
        } catch {
            return ["error": error.localizedDescription]
        }

    case "delete":
        guard !name.isEmpty else { return ["error": "Provide the template name to delete."] }
        return StudioFiles.deleteLibraryFile(name: name, folder: folder, root: StudioFiles.templatesDir)

    case "save":
        guard !name.isEmpty else { return ["error": "Provide a name for the template."] }
        let snap = BridgeClient.send("capture_template", args: [:], timeout: 15.0)
        if snap["error"] != nil { return snap }
        return StudioFiles.saveTemplate(name: name, folder: folder, data: snap)

    case "create":
        guard !name.isEmpty else { return ["error": "Provide a name for the new template."] }
        var tpl: JSON = [
            "tempo": (args["tempo"] as? NSNumber)?.doubleValue ?? 120.0,
            "signature_numerator": (args["signature_numerator"] as? NSNumber)?.intValue ?? 4,
            "signature_denominator": (args["signature_denominator"] as? NSNumber)?.intValue ?? 4,
            "tracks": args["tracks"] as? [JSON] ?? [],
            "return_tracks": args["return_tracks"] as? [JSON] ?? [],
        ]
        if let master = args["master_devices"] { tpl["master_devices"] = master }
        var saved = StudioFiles.saveTemplate(name: name, folder: folder, data: tpl)
        if saved["error"] != nil { return saved }
        if args["apply_now"] as? Bool == true {
            saved["applied"] = BridgeClient.send("apply_template", args: ["template": tpl], timeout: 25.0)
        }
        return saved

    case "apply":
        guard !name.isEmpty else { return ["error": "Provide the template name to apply."] }
        do {
            let loaded = try StudioFiles.loadTemplateFile(name: name, folder: folder)
            var res = BridgeClient.send("apply_template", args: ["template": loaded.data], timeout: 25.0)
            res["template_path"] = loaded.url.path
            return res
        } catch {
            return ["error": error.localizedDescription]
        }

    case "save_als":
        guard let src = args["source_path"] as? String, !src.isEmpty else {
            return ["error": "Provide source_path pointing to an .als Live Set file."]
        }
        let targetName = name.isEmpty ? nil : (name.lowercased().hasSuffix(".als") ? name : name + ".als")
        return StudioFiles.copyFileToFolder(
            sourcePath: src,
            folder: folder,
            filename: targetName,
            defaultDir: StudioFiles.abletonTemplatesDir
        )

    default:
        return ["error": "Unknown template action '\(action)'."]
    }
}

private func handleFiles(_ args: JSON) -> JSON {
    let action = (args["action"] as? String ?? "list").lowercased()
    let folder = args["folder"] as? String
    let filename = args["filename"] as? String

    switch action {
    case "mkdir":
        guard let folder, !folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ["error": "Provide 'folder' path to create."]
        }
        let subfolders = args["subfolders"] as? [String] ?? []
        return StudioFiles.createFolder(path: folder, subfolders: subfolders)

    case "list":
        return StudioFiles.listFolder(path: folder)

    case "export_midi":
        var midiArgs: JSON = ["action": "get_notes"]
        if let track = args["track"] { midiArgs["track"] = track }
        if let slot = args["slot"] { midiArgs["slot"] = slot }
        if let clip = args["clip"] { midiArgs["clip"] = clip }
        if let arr = args["arrangement_index"] { midiArgs["arrangement_index"] = arr }
        let fetched = BridgeClient.send("midi", args: midiArgs)
        if fetched["error"] != nil { return fetched }
        let notes = fetched["notes"] as? [JSON] ?? []
        let tempo = (fetched["tempo"] as? NSNumber)?.doubleValue ?? 120.0
        let num = (fetched["signature_numerator"] as? NSNumber)?.intValue ?? 4
        let den = (fetched["signature_denominator"] as? NSNumber)?.intValue ?? 4
        let clipName = (fetched["clip"] as? String) ?? "midi_clip"
        let outName = (filename?.isEmpty == false ? filename! : clipName)
        var res = StudioFiles.writeMidiFile(
            notes: notes,
            tempo: tempo,
            signatureNumerator: num,
            signatureDenominator: den,
            folder: folder,
            filename: outName
        )
        res["source_track"] = fetched["track"]
        res["source_clip"] = clipName
        return res

    case "import_midi":
        guard let path = args["path"] as? String, !path.isEmpty else {
            return ["error": "Provide 'path' to the .mid file to import."]
        }
        do {
            let fileURL = try StudioFiles.resolveFile(path, defaultDir: StudioFiles.midiDir)
            let data = try Data(contentsOf: fileURL)
            let decoded = try MidiCodec.decode(data)
            let noteDicts: [JSON] = decoded.notes.map { n in
                ["pitch": n.pitch, "start": n.start, "duration": n.duration, "velocity": n.velocity, "mute": n.mute]
            }
            var midiArgs: JSON = [
                "action": "replace_notes",
                "notes": noteDicts,
                "length": decoded.lengthBeats,
                "name": fileURL.deletingPathExtension().lastPathComponent,
            ]
            if let track = args["track"] { midiArgs["track"] = track }
            if let slot = args["slot"] { midiArgs["slot"] = slot }
            if let clip = args["clip"] { midiArgs["clip"] = clip }
            var res = BridgeClient.send("midi", args: midiArgs)
            res["imported_from"] = fileURL.path
            res["length_beats"] = decoded.lengthBeats
            return res
        } catch {
            return ["error": error.localizedDescription]
        }

    case "save_audio":
        if let src = args["path"] as? String, !src.isEmpty {
            return StudioFiles.copyFileToFolder(
                sourcePath: src,
                folder: folder,
                filename: filename,
                defaultDir: StudioFiles.audioDir
            )
        }
        var clipArgs: JSON = [:]
        if let track = args["track"] { clipArgs["track"] = track }
        if let slot = args["slot"] { clipArgs["slot"] = slot }
        if let clip = args["clip"] { clipArgs["clip"] = clip }
        if let arr = args["arrangement_index"] { clipArgs["arrangement_index"] = arr }
        let info = BridgeClient.send("clip_audio_path", args: clipArgs)
        if info["error"] != nil { return info }
        guard let filePath = info["file_path"] as? String, !filePath.isEmpty else {
            return ["error": "Audio clip has no file path."]
        }
        var copied = StudioFiles.copyFileToFolder(
            sourcePath: filePath,
            folder: folder,
            filename: filename ?? (info["clip"] as? String),
            defaultDir: StudioFiles.audioDir
        )
        copied["source_track"] = info["track"]
        copied["source_clip"] = info["clip"]
        return copied

    case "import_audio":
        guard let path = args["path"] as? String, !path.isEmpty else {
            return ["error": "Provide 'path' to the audio file to import."]
        }
        do {
            let fileURL = try StudioFiles.resolveFile(path, defaultDir: StudioFiles.audioDir)
            var clipArgs: JSON = ["action": "create_audio", "path": fileURL.path]
            if let track = args["track"] { clipArgs["track"] = track }
            if let slot = args["slot"] { clipArgs["slot"] = slot }
            if let bar = args["arrangement_bar"] { clipArgs["arrangement_bar"] = bar }
            if let name = filename { clipArgs["name"] = name }
            return BridgeClient.send("clip", args: clipArgs)
        } catch {
            return ["error": error.localizedDescription]
        }

    case "bounce_start":
        return BridgeClient.send("resample_start", args: args)

    case "bounce_finish":
        var res = BridgeClient.send("resample_finish", args: args)
        if res["error"] != nil { return res }
        if let recorded = res["file_path"] as? String, !recorded.isEmpty, (folder != nil || filename != nil) {
            let saved = StudioFiles.copyFileToFolder(
                sourcePath: recorded,
                folder: folder,
                filename: filename,
                defaultDir: StudioFiles.audioDir
            )
            res["saved"] = saved
        }
        return res

    default:
        return ["error": "Unknown files action '\(action)'."]
    }
}

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let args = input["arguments"] as? JSON ?? [:]
    let reply: JSON

    switch input["op"] as? String {
    case "describe":
        reply = [
            "instructions": instructions,
            "tools": toolSchemas,
        ]
    case "call":
        switch input["tool"] as? String {
        case "ableton_status":
            reply = handleStatus(args)
        case "ableton_session":
            reply = BridgeClient.send("session", args: args)
        case "ableton_transport":
            reply = BridgeClient.send("transport", args: args)
        case "ableton_track":
            reply = BridgeClient.send("track", args: args)
        case "ableton_mixer":
            reply = BridgeClient.send("mixer", args: args)
        case "ableton_device":
            reply = BridgeClient.send("device", args: args, timeout: 15.0)
        case "ableton_clip":
            reply = BridgeClient.send("clip", args: args)
        case "ableton_midi":
            reply = BridgeClient.send("midi", args: args)
        case "ableton_scene":
            reply = BridgeClient.send("scene", args: args)
        case "ableton_preset":
            reply = handlePreset(args)
        case "ableton_template":
            reply = handleTemplate(args)
        case "ableton_files":
            reply = handleFiles(args)
        default:
            reply = ["error": "Unknown ableton tool."]
        }
    case "unload", "stop":
        reply = [:]
    default:
        reply = ["error": "Unknown op."]
    }

    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
