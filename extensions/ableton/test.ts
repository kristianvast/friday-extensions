import { dlopen, CString } from "bun:ffi";
import { mkdtempSync, rmSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createServer } from "node:net";

const root = new URL("../..", import.meta.url).pathname;
const dylibPath = join(root, "build/ableton-1.0.0.dylib");

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(`ASSERTION FAILED: ${msg}`);
}

async function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const srv = createServer();
    srv.listen(0, "127.0.0.1", () => {
      const addr = srv.address();
      if (!addr || typeof addr === "string") return reject(new Error("no port"));
      const p = addr.port;
      srv.close(() => resolve(p));
    });
  });
}

if (!process.env.FRIDAY_ABLETON_TEST_CHILD) {
  const workDir = mkdtempSync(join(tmpdir(), "friday-ableton-test-"));
  const port = await freePort();
  const child = Bun.spawn(["bun", new URL(import.meta.url).pathname], {
    env: {
      ...process.env,
      FRIDAY_ABLETON_TEST_CHILD: "1",
      FRIDAY_ABLETON_WORK_DIR: workDir,
      FRIDAY_ABLETON_PORT: String(port),
      FRIDAY_ABLETON_SCRIPTS_DIR: join(workDir, "Remote Scripts"),
      FRIDAY_ABLETON_STUDIO_DIR: join(workDir, "Friday Studio"),
    },
    stdout: "inherit",
    stderr: "inherit",
  });
  const code = await child.exited;
  rmSync(workDir, { recursive: true, force: true });
  process.exit(code);
}

const workDir = process.env.FRIDAY_ABLETON_WORK_DIR!;
const scriptsDir = process.env.FRIDAY_ABLETON_SCRIPTS_DIR!;
const port = Number(process.env.FRIDAY_ABLETON_PORT!);
const sampleWav = join(workDir, "vocal_take.wav");
const bounceWav = join(workDir, "bounce_recorded.wav");
const sampleAls = join(workDir, "MySession.als");
writeFileSync(sampleWav, Buffer.from("RIFF\x24\x00\x00\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x44\xac\x00\x00\x88\x58\x01\x00\x02\x00\x10\x00data\x00\x00\x00\x00", "binary"));
writeFileSync(bounceWav, Buffer.from("RIFF\x24\x00\x00\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x44\xac\x00\x00\x88\x58\x01\x00\x02\x00\x10\x00data\x00\x00\x00\x00", "binary"));
writeFileSync(sampleAls, Buffer.from("fake-als-template-data"));

const lib = dlopen(dylibPath, { friday_plugin: { args: ["cstring"], returns: "ptr" } });

function callPlugin(payload: Record<string, unknown>): Record<string, unknown> {
  const ptr = lib.symbols.friday_plugin(Buffer.from(JSON.stringify(payload) + "\0"));
  assert(ptr, "friday_plugin returned null");
  return JSON.parse(new CString(ptr).toString());
}

function callTool(tool: string, args: Record<string, unknown> = {}): Record<string, unknown> {
  return callPlugin({ op: "call", tool, arguments: args });
}

const mockPython = `
import math, os, sys, time

scripts_parent = sys.argv[1]
bounce_wav = sys.argv[2]
sys.path.insert(0, scripts_parent)

class Param:
    def __init__(self, name, value=0.0, lo=0.0, hi=1.0, fmt="raw", quantized=False, items=None):
        self.name = name
        self.value = float(value)
        self.min = float(lo)
        self.max = float(hi)
        self._fmt = fmt
        self.is_quantized = quantized
        self.value_items = items or []
        self.is_enabled = True

    def str_for_value(self, v):
        if self.is_quantized and self.value_items:
            idx = max(0, min(len(self.value_items) - 1, int(round(v - self.min))))
            return self.value_items[idx]
        if self._fmt == "db_fader":
            if v <= 0.0001:
                return "-inf dB"
            db = (v - 0.85) * 40.0
            return f"{db:.2f} dB"
        if self._fmt == "db":
            return f"{v:.2f} dB"
        if self._fmt == "hz":
            hz = 20.0 * (1000.0 ** max(0.0, min(1.0, v)))
            return f"{hz/1000.0:.2f} kHz" if hz >= 1000.0 else f"{hz:.1f} Hz"
        if self._fmt == "pan":
            if abs(v) < 0.01:
                return "C"
            return f"{int(round(abs(v)*50))}{'L' if v < 0 else 'R'}"
        return f"{v:.2f}"

class Routing:
    def __init__(self, name):
        self.display_name = name

class Device:
    def __init__(self, name, class_name=None, plugin=False):
        self.name = name
        self.class_name = class_name or name
        self.class_display_name = name
        self.is_active = True
        self.parameters = [Param("Device On", 1.0, 0.0, 1.0, quantized=True, items=["Off", "On"])]
        if "EQ" in name or "Pro-Q" in name:
            self.parameters.extend([
                Param("1 Frequency A", 0.3, 0.0, 1.0, fmt="hz"),
                Param("1 Gain A", 0.0, -15.0, 15.0, fmt="db"),
                Param("1 Filter On A", 1.0, 0.0, 1.0, quantized=True, items=["Off", "On"]),
            ])
        elif "Compressor" in name:
            self.parameters.extend([
                Param("Threshold", -12.0, -40.0, 0.0, fmt="db"),
                Param("Output Gain", 0.0, -12.0, 24.0, fmt="db"),
            ])
        if plugin:
            self.is_editor_open = False
            self.presets = ["Default", "Warm Vocal", "Tight Bus"]
            self.selected_preset_index = 0
            self._all_names = [p.name for p in self.parameters] + ["Band 2 Freq", "Band 2 Gain"]
            self.get_parameter_names = lambda: list(self._all_names)

class Clip:
    def __init__(self, name, length=4.0, midi=True, file_path=""):
        self.name = name
        self.length = float(length)
        self.color_index = 14
        self.looping = True
        self.loop_start = 0.0
        self.loop_end = float(length)
        self.muted = False
        self.is_playing = False
        self.is_midi_clip = midi
        self.is_audio_clip = not midi
        self.file_path = file_path
        self.warping = True
        self.warp_mode = 0
        self.gain = 0.4
        self.pitch_coarse = 0
        self.pitch_fine = 0
        self.start_time = 0.0
        self.end_time = float(length)
        self._notes = []

    def get_notes(self, _st, _p, _ts, _ps):
        return tuple((n[0], n[1], n[2], n[3], n[4]) for n in self._notes)

    def set_notes(self, notes):
        self._notes = list(notes)

    def remove_notes(self, *_a):
        self._notes = []

    def quantize(self, grid, amount):
        self._last_quantize = (grid, amount)

    def crop(self):
        pass

    def duplicate_loop(self):
        self.length *= 2.0

class ClipSlot:
    def __init__(self):
        self.clip = None

    @property
    def has_clip(self):
        return self.clip is not None

    def create_clip(self, length):
        self.clip = Clip("MIDI Clip", length=length, midi=True)

    def create_audio_clip(self, path):
        self.clip = Clip(os.path.basename(path), length=8.0, midi=False, file_path=path)

    def delete_clip(self):
        self.clip = None

    def duplicate_clip_to(self, other):
        other.clip = Clip(self.clip.name, length=self.clip.length, midi=self.clip.is_midi_clip, file_path=self.clip.file_path)
        other.clip._notes = list(self.clip._notes)

    def fire(self):
        if self.clip:
            self.clip.is_playing = True

    def stop(self):
        if self.clip:
            self.clip.is_playing = False

class Mixer:
    def __init__(self, num_sends=1, master=False):
        self.volume = Param("Track Volume", 0.85, 0.0, 1.0, fmt="db_fader")
        self.panning = Param("Track Panning", 0.0, -1.0, 1.0, fmt="pan")
        self.sends = [Param(f"{chr(65+i)}-Reverb", 0.0, 0.0, 1.0, fmt="db_fader") for i in range(num_sends)]
        if master:
            self.crossfader = Param("Crossfader", 0.0, -1.0, 1.0)
            self.cue_volume = Param("Preview Volume", 0.7, 0.0, 1.0, fmt="db_fader")

class TrackView:
    def __init__(self):
        self.selected_device = None

class Track:
    def __init__(self, name, kind="audio", num_sends=1):
        self.name = name
        self.color_index = 21
        self.has_audio_input = kind == "audio"
        self.has_midi_input = kind == "midi"
        self.is_foldable = False
        self.can_be_armed = kind in ("audio", "midi")
        self.arm = False
        self.mute = False
        self.solo = False
        self.current_monitoring_state = 1
        self.mixer_device = Mixer(num_sends=num_sends, master=(kind == "master"))
        self.devices = []
        self.clip_slots = [ClipSlot() for _ in range(8)]
        self.arrangement_clips = []
        self.output_meter_level = 0.62
        self.output_meter_left = 0.61
        self.output_meter_right = 0.63
        self.input_meter_level = 0.12
        self.view = TrackView()
        self.available_input_routing_types = [Routing("Ext. In"), Routing("Resampling"), Routing("Vocals")]
        self.available_input_routing_channels = [Routing("1"), Routing("1/2")]
        self.available_output_routing_types = [Routing("Master"), Routing("Ext. Out")]
        self.available_output_routing_channels = [Routing("1/2")]
        self.input_routing_type = self.available_input_routing_types[0]
        self.input_routing_channel = self.available_input_routing_channels[0]
        self.output_routing_type = self.available_output_routing_types[0]
        self.output_routing_channel = self.available_output_routing_channels[0]

    def insert_device(self, name, index=None):
        if "Pro-Q" in name:
            raise ValueError("Not a native device")
        dev = Device(name)
        if index is None:
            self.devices.append(dev)
        else:
            self.devices.insert(index, dev)
        return dev

    def delete_device(self, idx):
        self.devices.pop(idx)

    def create_midi_clip(self, pos, length):
        c = Clip("Arr MIDI", length=length, midi=True)
        c.start_time = pos
        c.end_time = pos + length
        self.arrangement_clips.append(c)
        return c

    def create_audio_clip(self, path, pos):
        c = Clip(os.path.basename(path), length=8.0, midi=False, file_path=path)
        c.start_time = pos
        c.end_time = pos + 8.0
        self.arrangement_clips.append(c)
        return c

    def duplicate_clip_to_arrangement(self, clip, pos):
        c = Clip(clip.name, length=clip.length, midi=clip.is_midi_clip, file_path=clip.file_path)
        c.start_time = pos
        c.end_time = pos + clip.length
        self.arrangement_clips.append(c)
        return c

    def delete_clip(self, clip):
        self.arrangement_clips = [c for c in self.arrangement_clips if c != clip]

    def stop_all_clips(self):
        for s in self.clip_slots:
            s.stop()

class Scene:
    def __init__(self, name):
        self.name = name
        self.color_index = 25
        self.tempo = 120.0
        self.tempo_enabled = False

    def fire(self):
        pass

class CuePoint:
    def __init__(self, name, t, song):
        self.name = name
        self.time = float(t)
        self._song = song

    def jump(self):
        self._song.current_song_time = self.time

class BrowserItem:
    def __init__(self, name, loadable=True, children=None, plugin=False):
        self.name = name
        self.is_loadable = loadable
        self.is_folder = bool(children)
        self.children = children or []
        self._plugin = plugin

class Browser:
    def __init__(self, song):
        self._song = song
        self.audio_effects = BrowserItem("Audio Effects", False, [BrowserItem("EQ Eight"), BrowserItem("Compressor"), BrowserItem("Reverb")])
        self.instruments = BrowserItem("Instruments", False, [BrowserItem("Wavetable")])
        self.plugins = BrowserItem("Plug-Ins", False, [BrowserItem("FabFilter Pro-Q 3", True, plugin=True)])
        self.midi_effects = BrowserItem("MIDI Effects", False, [])
        self.drums = BrowserItem("Drums", False, [])
        self.sounds = BrowserItem("Sounds", False, [BrowserItem("Warm Pad")])
        self.user_library = BrowserItem("User Library", False, [BrowserItem("Vocal Magic.adv")])
        self.max_for_live = BrowserItem("Max for Live", False, [])
        self.packs = BrowserItem("Packs", False, [])

    def load_item(self, item):
        t = self._song.view.selected_track
        t.devices.append(Device(item.name, plugin=item._plugin))

class SongView:
    def __init__(self, song):
        self.selected_track = song.tracks[0]
        self.selected_scene = song.scenes[0]
        self.detail_clip = None

class Song:
    def __init__(self):
        self.tempo = 120.0
        self.signature_numerator = 4
        self.signature_denominator = 4
        self.is_playing = False
        self.current_song_time = 0.0
        self.song_length = 64.0
        self.loop = False
        self.loop_start = 0.0
        self.loop_length = 16.0
        self.metronome = False
        self.record_mode = False
        self.session_record = False
        self.arrangement_overdub = False
        self.punch_in = False
        self.punch_out = False
        self.can_undo = True
        self.can_redo = True
        self.scale_name = "Minor"
        self.root_note = 0
        self.scale_mode = True
        self.return_tracks = [Track("A-Reverb", kind="return", num_sends=0)]
        self.tracks = [Track("Vocals", kind="audio", num_sends=1), Track("Keys", kind="midi", num_sends=1)]
        self.master_track = Track("Master", kind="master", num_sends=0)
        self.scenes = [Scene("Intro"), Scene("Chorus")]
        self.cue_points = []
        self.view = SongView(self)

    def begin_undo_step(self): pass
    def end_undo_step(self): pass
    def start_playing(self):
        self.is_playing = True
        if self.record_mode:
            for t in self.tracks:
                if t.arm and t.name == "Friday Bounce":
                    t.create_audio_clip(bounce_wav, self.current_song_time)
    def stop_playing(self): self.is_playing = False
    def continue_playing(self): self.is_playing = True
    def stop_all_clips(self):
        for t in self.tracks:
            t.stop_all_clips()
    def undo(self): pass
    def redo(self): pass
    def tap_tempo(self): pass
    def capture_midi(self): pass
    def jump_to_next_cue(self): pass
    def jump_to_prev_cue(self): pass
    def set_or_delete_cue(self):
        for i, c in enumerate(self.cue_points):
            if abs(c.time - self.current_song_time) < 0.01:
                self.cue_points.pop(i)
                return
        self.cue_points.append(CuePoint("Cue", self.current_song_time, self))
    def create_audio_track(self, idx=-1):
        t = Track(f"Audio {len(self.tracks)+1}", kind="audio", num_sends=len(self.return_tracks))
        if idx < 0: self.tracks.append(t)
        else: self.tracks.insert(idx, t)
        return t
    def create_midi_track(self, idx=-1):
        t = Track(f"MIDI {len(self.tracks)+1}", kind="midi", num_sends=len(self.return_tracks))
        if idx < 0: self.tracks.append(t)
        else: self.tracks.insert(idx, t)
        return t
    def create_return_track(self):
        r = Track(f"{chr(65+len(self.return_tracks))}-Return", kind="return", num_sends=0)
        self.return_tracks.append(r)
        for t in self.tracks:
            t.mixer_device.sends.append(Param(r.name, 0.0, 0.0, 1.0, fmt="db_fader"))
        return r
    def delete_track(self, idx): self.tracks.pop(idx)
    def delete_return_track(self, idx): self.return_tracks.pop(idx)
    def duplicate_track(self, idx):
        src = self.tracks[idx]
        self.tracks.insert(idx + 1, Track(src.name + " Copy", kind="midi" if src.has_midi_input else "audio", num_sends=len(self.return_tracks)))
    def create_scene(self, idx=-1):
        s = Scene(f"Scene {len(self.scenes)+1}")
        if idx < 0: self.scenes.append(s)
        else: self.scenes.insert(idx, s)
        return s
    def duplicate_scene(self, idx): self.scenes.insert(idx + 1, Scene(self.scenes[idx].name + " Copy"))
    def delete_scene(self, idx): self.scenes.pop(idx)
    def capture_and_insert_scene(self): self.scenes.append(Scene("Captured"))
    def move_device(self, dev, target_track, pos):
        for t in self.tracks + self.return_tracks + [self.master_track]:
            if dev in t.devices:
                t.devices.remove(dev)
                break
        target_track.devices.insert(min(pos, len(target_track.devices)), dev)

class App:
    def __init__(self, song):
        self.browser = Browser(song)
        self.average_process_usage = 0.14
        self.peak_process_usage = 0.22
    def get_major_version(self): return 12
    def get_minor_version(self): return 4
    def get_bugfix_version(self): return 5
    def get_variant(self): return "Suite"

class CInstance:
    def __init__(self, song):
        self._song = song
    def song(self): return self._song
    def log_message(self, _m): pass
    def show_message(self, _m): pass

song = Song()
app = App(song)
import FridayStudio
surface = FridayStudio.create_instance(CInstance(song))
surface.application = lambda: app
print("MOCK_READY", flush=True)
try:
    while True:
        surface.update_display()
        time.sleep(0.01)
except KeyboardInterrupt:
    surface.disconnect()
`;

try {
  const offline = callTool("ableton_status", {});
  assert(offline.error === undefined, `ableton_status({}) returned error: ${JSON.stringify(offline)}`);
  assert(offline.connected === false, "Expected connected=false before mock starts");
  assert(offline.script_installed === false, "Expected script_installed=false in fresh temp dir");

  const setup = callTool("ableton_status", { action: "setup" });
  assert(setup.script_installed === true, `Setup failed: ${JSON.stringify(setup)}`);
  assert(existsSync(join(scriptsDir, "FridayStudio/bridge.py")), "bridge.py missing after setup");
  assert(existsSync(join(scriptsDir, "FridayStudio/__init__.py")), "__init__.py missing after setup");

  const pyScript = join(workDir, "mock_live.py");
  writeFileSync(pyScript, mockPython);
  const proc = Bun.spawn(["python3", pyScript, scriptsDir, bounceWav], {
    env: { ...process.env, FRIDAY_ABLETON_PORT: String(port) },
    stdout: "pipe",
    stderr: "pipe",
  });

  const reader = proc.stdout.getReader();
  let readyBuf = "";
  const deadline = Date.now() + 5000;
  while (Date.now() < deadline) {
    const { value, done } = await reader.read();
    if (done) break;
    readyBuf += new TextDecoder().decode(value);
    if (readyBuf.includes("MOCK_READY")) break;
  }
  assert(readyBuf.includes("MOCK_READY"), "Mock Live server failed to start");

  try {
    const st = callTool("ableton_status", {});
    assert(st.connected === true, `Expected connected=true, got ${JSON.stringify(st)}`);
    assert(st.live_version === "12.4.5", `Unexpected live_version: ${st.live_version}`);

    const sess = callTool("ableton_session", { include_meters: true });
    assert(sess.tempo === 120, "Expected 120 BPM");
    assert(Array.isArray(sess.tracks) && sess.tracks.length === 2, "Expected 2 initial tracks");
    assert((sess.cpu as Record<string, unknown>)?.average === 14, "Expected CPU average 14%");

    const tr = callTool("ableton_transport", { action: "set", tempo: 128, loop_start_bar: 5, loop_end_bar: 9, metronome: true });
    assert(tr.tempo === 128 && tr.loop === true && tr.metronome === true, `Transport set failed: ${JSON.stringify(tr)}`);
    assert(callTool("ableton_transport", { action: "add_cue", bar: 9, name: "Chorus" }).ok === true, "add_cue failed");
    assert(callTool("ableton_transport", { action: "jump_to_cue", name: "Chorus" }).jumped_to === "Chorus", "jump_to_cue failed");
    assert(callTool("ableton_transport", { action: "play" }).is_playing === true, "play failed");
    assert(callTool("ableton_transport", { action: "stop" }).is_playing === false, "stop failed");
    assert(callTool("ableton_transport", { action: "undo" }).ok === true, "undo failed");

    const newTr = callTool("ableton_track", { action: "create_audio", name: "Backing Vox", color: "mint", arm: true, monitor: "auto" });
    assert(newTr.ok === true && newTr.track === "Backing Vox", `create_audio failed: ${JSON.stringify(newTr)}`);
    const routing = callTool("ableton_track", { action: "routing_options", track: "Backing Vox" });
    assert(Array.isArray(routing.input_types) && routing.input_types.includes("Ext. In"), "routing_options failed");

    const mix = callTool("ableton_mixer", {
      changes: [
        { track: "Vocals", volume_db: -6, pan: "25L", send: "A", send_db: -12 },
        { track: "Keys", solo: true },
      ],
    });
    assert(mix.ok === true, `mixer batch failed: ${JSON.stringify(mix)}`);
    const mixRel = callTool("ableton_mixer", { track: "Vocals", relative_db: -2 });
    assert(String((mixRel.updated as Record<string, unknown>[])[0].volume_db).includes("-8"), `relative_db failed: ${JSON.stringify(mixRel)}`);
    const meters = callTool("ableton_mixer", { action: "meters" });
    assert((meters.master as Record<string, unknown>)?.output_level === 0.62, "meters failed");
    assert(callTool("ableton_mixer", { action: "unsolo_all" }).ok === true, "unsolo_all failed");

    const eqLoad = callTool("ableton_device", {
      action: "load",
      track: "Vocals",
      name: "EQ Eight",
      parameters: [{ name: "1 Frequency A", display: "80 Hz" }, { name: "1 Gain A", display: "-3 dB" }],
    });
    assert(eqLoad.ok === true && eqLoad.device === "EQ Eight", `load EQ Eight failed: ${JSON.stringify(eqLoad)}`);

    const vstLoad = callTool("ableton_device", { action: "load", track: "Vocals", name: "FabFilter Pro-Q 3", category: "plugins" });
    assert(vstLoad.ok === true && vstLoad.device === "FabFilter Pro-Q 3", `load VST failed: ${JSON.stringify(vstLoad)}`);
    const vstInspect = callTool("ableton_device", { action: "inspect", track: "Vocals", device: "Pro-Q" });
    assert(Array.isArray(vstInspect.presets) && vstInspect.presets.includes("Warm Vocal"), `inspect VST failed: ${JSON.stringify(vstInspect)}`);
    const vstSet = callTool("ableton_device", {
      action: "set_params",
      track: "Vocals",
      device: "Pro-Q",
      parameters: [{ name: "1 Frequency A", display: "1.2 kHz" }, { name: "1 Gain A", display: "+2.5 dB" }],
    });
    assert(vstSet.ok === true && (vstSet.applied as unknown[]).length === 2, `set_params on VST failed: ${JSON.stringify(vstSet)}`);
    assert(callTool("ableton_device", { action: "set_preset", track: "Vocals", device: "Pro-Q", preset: "Warm Vocal" }).preset === "Warm Vocal", "set_preset failed");
    assert(callTool("ableton_device", { action: "editor", track: "Vocals", device: "Pro-Q", open: true }).editor_open === true, "editor failed");

    const pSave = callTool("ableton_preset", { action: "save", name: "Lead Vocal Pro-Q", folder: "Vocals", track: "Vocals", device: "Pro-Q" });
    assert(pSave.ok === true && existsSync(String(pSave.path)), `preset save failed: ${JSON.stringify(pSave)}`);
    const pChain = callTool("ableton_preset", { action: "save", name: "Full Vocal Chain", folder: "Vocals", track: "Vocals" });
    assert(pChain.ok === true && pChain.device_count === 2, `chain preset save failed: ${JSON.stringify(pChain)}`);
    const pApply = callTool("ableton_preset", { action: "apply", name: "Full Vocal Chain", folder: "Vocals", track: "Backing Vox" });
    assert(pApply.ok === true && (pApply.devices as unknown[]).length === 2, `preset apply failed: ${JSON.stringify(pApply)}`);
    const pList = callTool("ableton_preset", { action: "list" });
    assert(pList.count === 2, `preset list failed: ${JSON.stringify(pList)}`);

    assert(callTool("ableton_clip", { action: "create_midi", track: "Keys", slot: 0, length: "4 bars", name: "Main Chords" }).ok === true, "create_midi failed");
    const midiAdd = callTool("ableton_midi", {
      action: "add_notes",
      track: "Keys",
      slot: 0,
      notes: [
        { pitch: "C3", start: 0, duration: 2, velocity: 100 },
        { pitch: "E3", start: 0, duration: 2, velocity: 95 },
        { pitch: "G3", start: 0, duration: 2, velocity: 92 },
      ],
    });
    assert(midiAdd.ok === true && midiAdd.total_notes === 3, `add_notes failed: ${JSON.stringify(midiAdd)}`);
    assert(callTool("ableton_midi", { action: "transpose", track: "Keys", slot: 0, semitones: 2 }).transposed_semitones === 2, "transpose failed");
    assert(callTool("ableton_scene", { action: "create", name: "Bridge", tempo: 130 }).ok === true, "scene create failed");

    const tSave = callTool("ableton_template", { action: "save", name: "Studio Mix Template", folder: "Mix" });
    assert(tSave.ok === true && existsSync(String(tSave.path)), `template save failed: ${JSON.stringify(tSave)}`);
    const tCreate = callTool("ableton_template", {
      action: "create",
      name: "Quick Beat Starter",
      tempo: 140,
      apply_now: true,
      return_tracks: [{ name: "Delay", color: "blue", devices: [{ name: "Reverb" }] }],
      tracks: [{ name: "Drums", kind: "midi", color: "red", volume_db: -3, devices: [{ name: "Compressor" }] }],
    });
    assert(tCreate.ok === true && (tCreate.applied as Record<string, unknown>)?.tempo === 140, `template create failed: ${JSON.stringify(tCreate)}`);
    const alsSaved = callTool("ableton_template", { action: "save_als", name: "MySessionTemplate", folder: join(workDir, "LiveTemplates"), source_path: sampleAls });
    assert(alsSaved.ok === true && existsSync(String(alsSaved.path)), `save_als failed: ${JSON.stringify(alsSaved)}`);

    const songFolder = join(workDir, "Songs/Midnight");
    const mk = callTool("ableton_files", { action: "mkdir", folder: songFolder, subfolders: ["MIDI", "Audio", "Bounces", "Presets"] });
    assert(mk.ok === true && existsSync(join(songFolder, "MIDI")) && existsSync(join(songFolder, "Bounces")), `mkdir failed: ${JSON.stringify(mk)}`);

    const exportedMidi = callTool("ableton_files", { action: "export_midi", track: "Keys", slot: 0, folder: join(songFolder, "MIDI"), filename: "main_chords.mid" });
    assert(exportedMidi.ok === true && existsSync(String(exportedMidi.path)), `export_midi failed: ${JSON.stringify(exportedMidi)}`);
    const midHeader = readFileSync(String(exportedMidi.path)).subarray(0, 4).toString("ascii");
    assert(midHeader === "MThd", `Invalid SMF header: ${midHeader}`);

    const importedMidi = callTool("ableton_files", { action: "import_midi", path: String(exportedMidi.path), track: "Keys", slot: 1 });
    assert(importedMidi.ok === true && importedMidi.total_notes === 3, `import_midi failed: ${JSON.stringify(importedMidi)}`);

    const importedAudio = callTool("ableton_files", { action: "import_audio", path: sampleWav, track: "Vocals", slot: 0, filename: "Lead Take 1" });
    assert(importedAudio.ok === true, `import_audio failed: ${JSON.stringify(importedAudio)}`);
    const savedAudio = callTool("ableton_files", { action: "save_audio", track: "Vocals", slot: 0, folder: join(songFolder, "Audio"), filename: "lead_take_1" });
    assert(savedAudio.ok === true && String(savedAudio.path).endsWith("lead_take_1.wav") && existsSync(String(savedAudio.path)), `save_audio failed: ${JSON.stringify(savedAudio)}`);

    const bStart = callTool("ableton_files", { action: "bounce_start", source: "master", start_bar: 1, bars: 4 });
    assert(bStart.ok === true && bStart.recording === true, `bounce_start failed: ${JSON.stringify(bStart)}`);
    const bFinish = callTool("ableton_files", { action: "bounce_finish", folder: join(songFolder, "Bounces"), filename: "master_4bars", delete_bounce_track: true });
    assert(bFinish.ok === true && existsSync(String((bFinish.saved as Record<string, unknown>)?.path)), `bounce_finish failed: ${JSON.stringify(bFinish)}`);

    console.log("ALL 12 ABLETON STUDIO EXTENSION TOOLS PASSED END-TO-END!");
  } finally {
    proc.kill();
    await proc.exited;
  }
} finally {
  lib.close();
}
