import Foundation

enum RemoteScript {
    static let scriptVersion = "1.0.0"
    static let scriptName = "FridayStudio"
    static let defaultPort = 9877

    static var installDirectory: URL {
        if let custom = ProcessInfo.processInfo.environment["FRIDAY_ABLETON_SCRIPTS_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
                .appendingPathComponent(scriptName, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Music/Ableton/User Library/Remote Scripts/\(scriptName)", isDirectory: true)
    }

    static func installedVersion() -> String? {
        let marker = installDirectory.appendingPathComponent("VERSION")
        guard let text = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isInstalled() -> Bool {
        FileManager.default.fileExists(atPath: installDirectory.appendingPathComponent("__init__.py").path)
            && FileManager.default.fileExists(atPath: installDirectory.appendingPathComponent("bridge.py").path)
    }

    static func install() throws -> URL {
        let dir = installDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try initPy.write(to: dir.appendingPathComponent("__init__.py"), atomically: true, encoding: .utf8)
        try bridgePy.write(to: dir.appendingPathComponent("bridge.py"), atomically: true, encoding: .utf8)
        try (scriptVersion + "\n").write(to: dir.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        return dir
    }

    static func ensureUpToDate() -> (installed: Bool, updated: Bool, path: String, error: String?) {
        let dir = installDirectory
        if isInstalled(), installedVersion() == scriptVersion {
            return (true, false, dir.path, nil)
        }
        do {
            let written = try install()
            return (true, true, written.path, nil)
        } catch {
            return (isInstalled(), false, dir.path, error.localizedDescription)
        }
    }

    static let initPy: String = #"""
from .bridge import FridayStudioSurface


def create_instance(c_instance):
    return FridayStudioSurface(c_instance)
"""#

    static let bridgePy: String = #"""
import json
import math
import os
import queue
import re
import socket
import threading
import time
import traceback

try:
    import Live
except ImportError:
    Live = None

try:
    from _Framework.ControlSurface import ControlSurface as _BaseSurface
except ImportError:
    try:
        from ableton.v2.control_surface import SimpleControlSurface as _BaseSurface
    except ImportError:
        class _BaseSurface(object):
            def __init__(self, c_instance):
                self._c_instance = c_instance
                self._song = c_instance.song() if hasattr(c_instance, "song") else None

            def song(self):
                return self._song

            def application(self):
                return Live.Application.get_application() if Live else None

            def log_message(self, msg):
                if hasattr(self._c_instance, "log_message"):
                    self._c_instance.log_message(msg)

            def show_message(self, msg):
                if hasattr(self._c_instance, "show_message"):
                    self._c_instance.show_message(msg)

            def disconnect(self):
                pass

SCRIPT_VERSION = "1.0.0"
DEFAULT_PORT = int(os.environ.get("FRIDAY_ABLETON_PORT", "9877"))

NOTE_NAMES = {
    "c": 0, "c#": 1, "db": 1, "d": 2, "d#": 3, "eb": 3, "e": 4,
    "f": 5, "f#": 6, "gb": 6, "g": 7, "g#": 8, "ab": 8, "a": 9,
    "a#": 10, "bb": 10, "b": 11,
}

COLOR_PALETTE = {
    "red": 14, "coral": 15, "orange": 16, "amber": 17, "yellow": 19,
    "lime": 20, "green": 21, "mint": 22, "teal": 23, "cyan": 24,
    "blue": 25, "indigo": 26, "purple": 27, "violet": 28, "pink": 29,
    "magenta": 30, "white": 69, "gray": 67, "grey": 67, "dark": 65,
}

QUANTIZE_GRID = {
    "1/4": 1, "quarter": 1,
    "1/8": 2, "eighth": 2,
    "1/8t": 3, "eighth_triplet": 3,
    "1/8_1/8t": 4,
    "1/16": 5, "sixteenth": 5,
    "1/16t": 6, "sixteenth_triplet": 6,
    "1/16_1/16t": 7,
    "1/32": 8, "thirtysecond": 8,
}

WARP_MODES = {
    "beats": 0, "tones": 1, "texture": 2, "repitch": 3, "re-pitch": 3,
    "complex": 4, "complex_pro": 6, "complex pro": 6,
}

MONITOR_MODES = {"in": 0, "auto": 1, "off": 2}


def _norm_text(value):
    return re.sub(r"[^a-z0-9]+", " ", str(value or "").strip().lower()).strip()


def _parse_pitch(value):
    if isinstance(value, (int, float)):
        return max(0, min(127, int(round(value))))
    text = str(value).strip()
    if re.fullmatch(r"-?\d+", text):
        return max(0, min(127, int(text)))
    m = re.fullmatch(r"([A-Ga-g])([#b]?)(-?\d+)", text)
    if not m:
        raise ValueError("Invalid pitch: {}".format(value))
    note = (m.group(1) + m.group(2)).lower()
    octave = int(m.group(3))
    # Live uses C3 = 60 (C-2 = 0)
    midi = (octave + 2) * 12 + NOTE_NAMES[note]
    return max(0, min(127, midi))


def _beats_per_bar(song):
    num = float(getattr(song, "signature_numerator", 4) or 4)
    den = float(getattr(song, "signature_denominator", 4) or 4)
    return num * (4.0 / den)


def _parse_time(song, value, is_length=False):
    if isinstance(value, (int, float)):
        return float(value)
    text = str(value).strip().lower()
    bpb = _beats_per_bar(song)
    if text.endswith("bars") or text.endswith("bar"):
        num = float(re.sub(r"[^0-9.\-]", "", text))
        return num * bpb if is_length else max(0.0, (num - 1.0) * bpb)
    parts = text.split(".")
    if len(parts) in (2, 3) and all(re.fullmatch(r"\d+(\.\d+)?", p) for p in parts):
        bars = float(parts[0])
        beats = float(parts[1])
        sixteenths = float(parts[2]) if len(parts) == 3 else (0.0 if is_length else 1.0)
        if is_length:
            return bars * bpb + beats + sixteenths * 0.25
        return max(0.0, (bars - 1.0) * bpb + (beats - 1.0) + (sixteenths - 1.0) * 0.25)
    return float(text)


def _format_bar_beat(song, beats):
    bpb = _beats_per_bar(song)
    if bpb <= 0:
        bpb = 4.0
    total = max(0.0, float(beats))
    bar = int(total // bpb) + 1
    rem = total - (bar - 1) * bpb
    beat = int(rem) + 1
    sixteenth = int(round((rem - int(rem)) * 4.0)) + 1
    if sixteenth > 4:
        sixteenth = 1
        beat += 1
    return "{}.{}.{}".format(bar, beat, sixteenth)


def _extract_number(text):
    t = str(text or "").strip().lower()
    if "-inf" in t or t in ("inf", "-inf db"):
        return -1000.0
    m = re.search(r"(-?\d+(?:\.\d+)?)\s*(khz|hz|ms|s|db|%|st|ct)?", t)
    if not m:
        return None
    val = float(m.group(1))
    unit = m.group(2) or ""
    if unit == "khz":
        return val * 1000.0
    if unit == "s":
        return val * 1000.0
    return val


def _param_display(param, value=None):
    try:
        v = param.value if value is None else value
        return str(param.str_for_value(v))
    except Exception:
        return str(getattr(param, "value", ""))


def _find_value_for_display(param, target_text):
    target_str = str(target_text).strip()
    target_lower = target_str.lower()
    if getattr(param, "is_quantized", False):
        items = list(getattr(param, "value_items", []) or [])
        if items:
            for idx, item in enumerate(items):
                if str(item).strip().lower() == target_lower:
                    return float(param.min) + idx
            for idx, item in enumerate(items):
                if target_lower in str(item).strip().lower():
                    return float(param.min) + idx
        if target_lower in ("on", "true", "enabled", "yes"):
            return float(param.max)
        if target_lower in ("off", "false", "disabled", "no"):
            return float(param.min)

    target_num = _extract_number(target_str)
    if target_num is None:
        raise ValueError("Could not parse display value '{}' for parameter '{}'".format(target_str, param.name))

    lo = float(param.min)
    hi = float(param.max)
    lo_num = _extract_number(_param_display(param, lo))
    hi_num = _extract_number(_param_display(param, hi))
    if lo_num is None or hi_num is None:
        return max(lo, min(hi, target_num))

    # Handle -inf at bottom (e.g. Track Volume)
    if target_num <= -70.0 and lo_num <= -100.0:
        return lo

    ascending = hi_num >= lo_num
    best_v = lo
    best_err = abs(lo_num - target_num)
    if abs(hi_num - target_num) < best_err:
        best_v = hi
        best_err = abs(hi_num - target_num)

    a, b = lo, hi
    for _ in range(28):
        mid = (a + b) * 0.5
        mid_num = _extract_number(_param_display(param, mid))
        if mid_num is None:
            break
        err = abs(mid_num - target_num)
        if err < best_err:
            best_err = err
            best_v = mid
        if err < 1e-4:
            return mid
        if ascending:
            if mid_num < target_num:
                a = mid
            else:
                b = mid
        else:
            if mid_num > target_num:
                a = mid
            else:
                b = mid
    return max(lo, min(hi, best_v))


def _parse_pan(value):
    if isinstance(value, (int, float)):
        v = float(value)
        if abs(v) > 1.0:
            v = v / 50.0
        return max(-1.0, min(1.0, v))
    t = str(value).strip().upper()
    if t in ("C", "CENTER", "CENTRE", "0"):
        return 0.0
    m = re.fullmatch(r"(\d+(?:\.\d+)?)\s*([LR])", t)
    if m:
        mag = min(50.0, float(m.group(1))) / 50.0
        return -mag if m.group(2) == "L" else mag
    m2 = re.fullmatch(r"([LR])\s*(\d+(?:\.\d+)?)", t)
    if m2:
        mag = min(50.0, float(m2.group(2))) / 50.0
        return -mag if m2.group(1) == "L" else mag
    v = float(t)
    if abs(v) > 1.0:
        v = v / 50.0
    return max(-1.0, min(1.0, v))


def _parse_color(value):
    if isinstance(value, int):
        return max(0, min(69, value))
    t = str(value).strip().lower()
    if t.isdigit():
        return max(0, min(69, int(t)))
    if t in COLOR_PALETTE:
        return COLOR_PALETTE[t]
    for name, idx in COLOR_PALETTE.items():
        if name in t:
            return idx
    return None


class FridayStudioSurface(_BaseSurface):
    def __init__(self, c_instance):
        super(FridayStudioSurface, self).__init__(c_instance)
        self._port = DEFAULT_PORT
        self._queue = queue.Queue()
        self._stop_event = threading.Event()
        self._server_socket = None
        self._thread = None
        self._resample_state = None
        self._browser_cache = {}
        self._start_server()
        self.show_message("Friday Studio connected on port {}".format(self._port))
        self.log_message("FridayStudio v{} listening on 127.0.0.1:{}".format(SCRIPT_VERSION, self._port))

    def _start_server(self):
        try:
            sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind(("127.0.0.1", self._port))
            sock.listen(8)
            sock.settimeout(0.25)
            self._server_socket = sock
            self._thread = threading.Thread(target=self._accept_loop, name="FridayStudioServer", daemon=True)
            self._thread.start()
        except Exception as exc:
            self.log_message("FridayStudio failed to bind port {}: {}".format(self._port, exc))

    def _accept_loop(self):
        while not self._stop_event.is_set() and self._server_socket is not None:
            try:
                conn, _addr = self._server_socket.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            t = threading.Thread(target=self._handle_client, args=(conn,), daemon=True)
            t.start()

    def _handle_client(self, conn):
        conn.settimeout(12.0)
        buf = b""
        try:
            while not self._stop_event.is_set():
                try:
                    chunk = conn.recv(65536)
                except socket.timeout:
                    break
                if not chunk:
                    break
                buf += chunk
                while b"\n" in buf:
                    line, buf = buf.split(b"\n", 1)
                    if not line.strip():
                        continue
                    reply = self._dispatch_from_thread(line)
                    conn.sendall((json.dumps(reply, ensure_ascii=False) + "\n").encode("utf-8"))
        except Exception:
            pass
        finally:
            try:
                conn.close()
            except Exception:
                pass

    def _dispatch_from_thread(self, raw_line):
        try:
            req = json.loads(raw_line.decode("utf-8"))
        except Exception as exc:
            return {"error": "Invalid JSON request: {}".format(exc)}

        done = threading.Event()
        box = {}
        self._queue.put((req, done, box))
        timeout = float(req.get("timeout", 10.0))
        if not done.wait(timeout=max(1.0, min(30.0, timeout))):
            return {"error": "Ableton Live did not respond in time (a modal dialog may be open)."}
        return box.get("reply", {"error": "Empty reply from Ableton Live."})

    def update_display(self):
        try:
            super(FridayStudioSurface, self).update_display()
        except Exception:
            pass
        self.drain_queue()

    def drain_queue(self):
        processed = 0
        while processed < 32:
            try:
                req, done, box = self._queue.get_nowait()
            except queue.Empty:
                break
            try:
                box["reply"] = self._execute(req)
            except Exception as exc:
                self.log_message("FridayStudio error: {}\n{}".format(exc, traceback.format_exc()))
                box["reply"] = {"error": str(exc)}
            finally:
                done.set()
            processed += 1

    def disconnect(self):
        self._stop_event.set()
        if self._server_socket is not None:
            try:
                self._server_socket.close()
            except Exception:
                pass
            self._server_socket = None
        try:
            super(FridayStudioSurface, self).disconnect()
        except Exception:
            pass

    def _app(self):
        if hasattr(self, "application"):
            app = self.application()
            if app is not None:
                return app
        if Live is not None:
            return Live.Application.get_application()
        return None

    def _with_undo(self, fn):
        song = self.song()
        began = False
        try:
            if hasattr(song, "begin_undo_step"):
                song.begin_undo_step()
                began = True
            return fn()
        finally:
            if began and hasattr(song, "end_undo_step"):
                try:
                    song.end_undo_step()
                except Exception:
                    pass

    def _execute(self, req):
        cmd = req.get("cmd", "")
        args = req.get("args") or {}
        handlers = {
            "ping": self._cmd_ping,
            "session": self._cmd_session,
            "transport": self._cmd_transport,
            "track": self._cmd_track,
            "mixer": self._cmd_mixer,
            "device": self._cmd_device,
            "clip": self._cmd_clip,
            "midi": self._cmd_midi,
            "scene": self._cmd_scene,
            "capture_preset": self._cmd_capture_preset,
            "apply_preset": self._cmd_apply_preset,
            "capture_template": self._cmd_capture_template,
            "apply_template": self._cmd_apply_template,
            "clip_audio_path": self._cmd_clip_audio_path,
            "resample_start": self._cmd_resample_start,
            "resample_finish": self._cmd_resample_finish,
        }
        handler = handlers.get(cmd)
        if handler is None:
            return {"error": "Unknown FridayStudio command: {}".format(cmd)}
        return handler(args)

    # ---------- Resolvers ----------

    def _track_kind(self, track, is_return=False, is_master=False):
        if is_master:
            return "master"
        if is_return:
            return "return"
        if getattr(track, "is_foldable", False):
            return "group"
        if getattr(track, "has_midi_input", False):
            return "midi"
        if getattr(track, "has_audio_input", False):
            return "audio"
        return "track"

    def _resolve_track(self, spec):
        song = self.song()
        if spec is None or spec == "" or str(spec).strip().lower() == "selected":
            sel = song.view.selected_track
            tracks = list(song.tracks)
            for i, t in enumerate(tracks):
                if t == sel:
                    return t, "track", i
            returns = list(song.return_tracks)
            for i, t in enumerate(returns):
                if t == sel:
                    return t, "return", i
            return song.master_track, "master", -1

        if isinstance(spec, int):
            tracks = list(song.tracks)
            if 0 <= spec < len(tracks):
                return tracks[spec], "track", spec
            raise ValueError("Track index {} out of range (0..{})".format(spec, len(tracks) - 1))

        text = str(spec).strip()
        low = text.lower()
        if low in ("master", "main", "master track", "main track"):
            return song.master_track, "master", -1

        returns = list(song.return_tracks)
        m_ret = re.fullmatch(r"return\s+([a-z]|\d+)", low)
        if m_ret:
            tok = m_ret.group(1)
            idx = int(tok) if tok.isdigit() else (ord(tok) - ord("a"))
            if 0 <= idx < len(returns):
                return returns[idx], "return", idx
            raise ValueError("Return track {} out of range".format(spec))

        tracks = list(song.tracks)
        if re.fullmatch(r"\d+", text):
            idx = int(text)
            if 0 <= idx < len(tracks):
                return tracks[idx], "track", idx
            raise ValueError("Track index {} out of range".format(idx))

        norm = _norm_text(text)
        # Exact match on regular tracks
        for i, t in enumerate(tracks):
            if _norm_text(t.name) == norm:
                return t, "track", i
        # Exact match on return tracks
        for i, t in enumerate(returns):
            if _norm_text(t.name) == norm:
                return t, "return", i
        # Substring match on regular tracks
        for i, t in enumerate(tracks):
            if norm and norm in _norm_text(t.name):
                return t, "track", i
        # Substring match on return tracks
        for i, t in enumerate(returns):
            if norm and norm in _norm_text(t.name):
                return t, "return", i
        raise ValueError("Track '{}' not found. Available tracks: {}".format(
            spec, ", ".join([t.name for t in tracks] + ["Return: " + r.name for r in returns] + ["Master"])
        ))

    def _resolve_device(self, track, spec):
        devices = list(track.devices)
        if not devices:
            raise ValueError("Track '{}' has no devices.".format(track.name))
        if spec is None or spec == "":
            sel = getattr(track.view, "selected_device", None)
            if sel is not None:
                for i, d in enumerate(devices):
                    if d == sel:
                        return d, i
            return devices[0], 0
        if isinstance(spec, int):
            if 0 <= spec < len(devices):
                return devices[spec], spec
            raise ValueError("Device index {} out of range (0..{})".format(spec, len(devices) - 1))
        text = str(spec).strip()
        if re.fullmatch(r"\d+", text):
            idx = int(text)
            if 0 <= idx < len(devices):
                return devices[idx], idx
            raise ValueError("Device index {} out of range".format(idx))
        norm = _norm_text(text)
        for i, d in enumerate(devices):
            if _norm_text(d.name) == norm or _norm_text(getattr(d, "class_display_name", d.class_name)) == norm:
                return d, i
        for i, d in enumerate(devices):
            if norm and (norm in _norm_text(d.name) or norm in _norm_text(getattr(d, "class_display_name", d.class_name))):
                return d, i
        raise ValueError("Device '{}' not found on '{}'. Devices: {}".format(
            spec, track.name, ", ".join(d.name for d in devices)
        ))

    def _resolve_param(self, device, spec):
        params = list(device.parameters)
        if isinstance(spec, int):
            if 0 <= spec < len(params):
                return params[spec], spec
            raise ValueError("Parameter index {} out of range".format(spec))
        text = str(spec).strip()
        if re.fullmatch(r"\d+", text):
            idx = int(text)
            if 0 <= idx < len(params):
                return params[idx], idx
        norm = _norm_text(text)
        for i, p in enumerate(params):
            if _norm_text(p.name) == norm:
                return p, i
        for i, p in enumerate(params):
            if norm and norm in _norm_text(p.name):
                return p, i
        raise ValueError("Parameter '{}' not found on '{}'. Exposed parameters: {}".format(
            spec, device.name, ", ".join(p.name for p in params[:40])
        ))

    def _resolve_clip(self, track, args):
        slot_index = args.get("slot")
        if slot_index is None:
            slot_index = args.get("scene")
        clip_name = args.get("clip")
        arrangement_index = args.get("arrangement_index")

        if arrangement_index is not None:
            clips = list(getattr(track, "arrangement_clips", []) or [])
            idx = int(arrangement_index)
            if 0 <= idx < len(clips):
                return clips[idx], "arrangement", idx
            raise ValueError("Arrangement clip index {} out of range".format(idx))

        slots = list(track.clip_slots)
        if slot_index is not None:
            idx = int(slot_index)
            if 0 <= idx < len(slots):
                return slots[idx].clip if slots[idx].has_clip else None, "session", idx
            raise ValueError("Clip slot {} out of range".format(idx))

        if clip_name:
            norm = _norm_text(clip_name)
            for i, slot in enumerate(slots):
                if slot.has_clip and (_norm_text(slot.clip.name) == norm or norm in _norm_text(slot.clip.name)):
                    return slot.clip, "session", i
            for i, clip in enumerate(list(getattr(track, "arrangement_clips", []) or [])):
                if _norm_text(clip.name) == norm or norm in _norm_text(clip.name):
                    return clip, "arrangement", i
            raise ValueError("Clip '{}' not found on track '{}'".format(clip_name, track.name))

        # Default to highlighted/playing/first clip
        song = self.song()
        if getattr(song.view, "detail_clip", None) is not None:
            detail = song.view.detail_clip
            for i, slot in enumerate(slots):
                if slot.has_clip and slot.clip == detail:
                    return slot.clip, "session", i
        for i, slot in enumerate(slots):
            if slot.has_clip:
                return slot.clip, "session", i
        arr = list(getattr(track, "arrangement_clips", []) or [])
        if arr:
            return arr[0], "arrangement", 0
        return None, "session", 0

    def _ensure_song_length(self, target_beats):
        song = self.song()
        cur_len = float(getattr(song, "song_length", 0.0) or 0.0)
        if target_beats <= cur_len:
            return False
        saved_start = song.loop_start
        saved_len = song.loop_length
        saved_loop = song.loop
        try:
            steps = 0
            while float(getattr(song, "song_length", 0.0) or 0.0) < target_beats and steps < 128:
                song.loop_start = 0.0
                song.loop_length = max(float(getattr(song, "song_length", 32.0)), 32.0) + 32.0
                steps += 1
        except Exception:
            pass
        finally:
            try:
                song.loop_start = saved_start
                song.loop_length = saved_len
                song.loop = saved_loop
            except Exception:
                pass
        return True

    # ---------- Commands ----------

    def _cmd_ping(self, _args):
        app = self._app()
        song = self.song()
        version = "unknown"
        variant = ""
        if app is not None:
            try:
                version = "{}.{}.{}".format(
                    app.get_major_version(), app.get_minor_version(), app.get_bugfix_version()
                )
            except Exception:
                pass
            if hasattr(app, "get_variant"):
                try:
                    variant = str(app.get_variant())
                except Exception:
                    pass
        return {
            "connected": True,
            "script_version": SCRIPT_VERSION,
            "live_version": version,
            "live_variant": variant,
            "tempo": round(float(song.tempo), 2),
            "is_playing": bool(song.is_playing),
            "track_count": len(list(song.tracks)),
            "return_count": len(list(song.return_tracks)),
            "scene_count": len(list(song.scenes)),
        }

    def _serialize_track_summary(self, track, index, kind, include_meters=False):
        mixer = track.mixer_device
        vol = mixer.volume
        pan = mixer.panning
        info = {
            "index": index,
            "name": track.name,
            "kind": kind,
            "color_index": getattr(track, "color_index", None),
            "volume_db": _param_display(vol),
            "volume_norm": round(float(vol.value), 4),
            "pan": _param_display(pan),
            "pan_value": round(float(pan.value), 4),
            "devices": [
                {
                    "index": di,
                    "name": d.name,
                    "class": getattr(d, "class_display_name", d.class_name),
                    "active": bool(d.parameters[0].value > 0.5) if len(list(d.parameters)) > 0 else bool(getattr(d, "is_active", True)),
                }
                for di, d in enumerate(list(track.devices))
            ],
        }
        if kind != "master":
            info["mute"] = bool(track.mute)
            info["solo"] = bool(track.solo)
            info["sends"] = [
                {"index": si, "name": s.name, "value_db": _param_display(s), "value": round(float(s.value), 4)}
                for si, s in enumerate(list(mixer.sends))
            ]
        if kind in ("audio", "midi", "group"):
            if getattr(track, "can_be_armed", False):
                info["arm"] = bool(track.arm)
            if hasattr(track, "current_monitoring_state"):
                mon_map = {0: "in", 1: "auto", 2: "off"}
                info["monitor"] = mon_map.get(int(track.current_monitoring_state), "auto")
            clips = []
            for ci, slot in enumerate(list(track.clip_slots)):
                if slot.has_clip:
                    c = slot.clip
                    clips.append({
                        "slot": ci,
                        "name": c.name,
                        "length_beats": round(float(c.length), 3),
                        "is_playing": bool(c.is_playing),
                        "is_midi": bool(getattr(c, "is_midi_clip", False)),
                    })
            info["clips"] = clips
            arr_clips = list(getattr(track, "arrangement_clips", []) or [])
            if arr_clips:
                info["arrangement_clips"] = [
                    {
                        "index": ai,
                        "name": c.name,
                        "start_beats": round(float(c.start_time), 3),
                        "end_beats": round(float(c.end_time), 3),
                        "is_midi": bool(getattr(c, "is_midi_clip", False)),
                    }
                    for ai, c in enumerate(arr_clips[:30])
                ]
        if include_meters:
            info["meters"] = {
                "output_level": round(float(getattr(track, "output_meter_level", 0.0) or 0.0), 4),
                "output_left": round(float(getattr(track, "output_meter_left", 0.0) or 0.0), 4),
                "output_right": round(float(getattr(track, "output_meter_right", 0.0) or 0.0), 4),
                "input_level": round(float(getattr(track, "input_meter_level", 0.0) or 0.0), 4),
            }
        return info

    def _cmd_session(self, args):
        song = self.song()
        app = self._app()
        include_meters = bool(args.get("include_meters", False))
        tracks = [
            self._serialize_track_summary(t, i, self._track_kind(t), include_meters=include_meters)
            for i, t in enumerate(list(song.tracks))
        ]
        returns = [
            self._serialize_track_summary(t, i, "return", include_meters=include_meters)
            for i, t in enumerate(list(song.return_tracks))
        ]
        master = self._serialize_track_summary(song.master_track, -1, "master", include_meters=include_meters)
        scenes = [
            {"index": i, "name": s.name, "tempo": float(s.tempo) if getattr(s, "tempo_enabled", False) else None}
            for i, s in enumerate(list(song.scenes))
        ]
        cues = sorted(
            [{"name": c.name, "time_beats": round(float(c.time), 3), "bar": _format_bar_beat(song, c.time)} for c in list(song.cue_points)],
            key=lambda x: x["time_beats"],
        )
        sel_track = getattr(song.view, "selected_track", None)
        result = {
            "tempo": round(float(song.tempo), 2),
            "signature": "{}/{}".format(song.signature_numerator, song.signature_denominator),
            "is_playing": bool(song.is_playing),
            "position_beats": round(float(song.current_song_time), 3),
            "position_bar": _format_bar_beat(song, song.current_song_time),
            "loop": bool(song.loop),
            "loop_start_beats": round(float(song.loop_start), 3),
            "loop_start_bar": _format_bar_beat(song, song.loop_start),
            "loop_length_beats": round(float(song.loop_length), 3),
            "metronome": bool(song.metronome),
            "record_mode": bool(song.record_mode),
            "session_record": bool(getattr(song, "session_record", False)),
            "overdub": bool(getattr(song, "arrangement_overdub", False)),
            "punch_in": bool(song.punch_in),
            "punch_out": bool(song.punch_out),
            "selected_track": sel_track.name if sel_track is not None else None,
            "tracks": tracks,
            "return_tracks": returns,
            "master": master,
            "scenes": scenes,
            "locators": cues,
        }
        if hasattr(song, "scale_name"):
            result["scale"] = {
                "root_note": int(getattr(song, "root_note", 0)),
                "scale_name": str(getattr(song, "scale_name", "")),
                "scale_mode": bool(getattr(song, "scale_mode", False)),
            }
        if include_meters and app is not None:
            result["cpu"] = {
                "average": round(float(getattr(app, "average_process_usage", 0.0) or 0.0) * 100.0, 1),
                "peak": round(float(getattr(app, "peak_process_usage", 0.0) or 0.0) * 100.0, 1),
            }
        return result

    def _cmd_transport(self, args):
        song = self.song()
        action = str(args.get("action", "set")).strip().lower()

        def run():
            if action == "play":
                if args.get("position") is not None or args.get("bar") is not None:
                    pos = _parse_time(song, args["position"]) if args.get("position") is not None else max(0.0, (float(args["bar"]) - 1.0) * _beats_per_bar(song))
                    self._ensure_song_length(pos + 4.0)
                    song.current_song_time = pos
                song.start_playing()
            elif action == "stop":
                song.stop_playing()
            elif action == "continue":
                song.continue_playing()
            elif action == "record":
                if args.get("position") is not None or args.get("bar") is not None:
                    pos = _parse_time(song, args["position"]) if args.get("position") is not None else max(0.0, (float(args["bar"]) - 1.0) * _beats_per_bar(song))
                    self._ensure_song_length(pos + 4.0)
                    song.current_song_time = pos
                song.record_mode = True
                if not song.is_playing:
                    song.start_playing()
            elif action == "stop_record":
                song.record_mode = False
                if hasattr(song, "session_record"):
                    song.session_record = False
                if args.get("stop_playback", True):
                    song.stop_playing()
            elif action == "session_record":
                if hasattr(song, "trigger_session_record"):
                    song.trigger_session_record()
                else:
                    song.session_record = not bool(song.session_record)
            elif action == "capture_midi":
                song.capture_midi()
            elif action == "stop_all_clips":
                song.stop_all_clips()
            elif action == "undo":
                if not song.can_undo:
                    return {"ok": False, "message": "Nothing to undo."}
                song.undo()
            elif action == "redo":
                if not song.can_redo:
                    return {"ok": False, "message": "Nothing to redo."}
                song.redo()
            elif action == "tap_tempo":
                song.tap_tempo()
            elif action == "jump_next_cue":
                song.jump_to_next_cue()
            elif action == "jump_prev_cue":
                song.jump_to_prev_cue()
            elif action == "jump_to_cue":
                name = _norm_text(args.get("name", ""))
                for cue in list(song.cue_points):
                    if _norm_text(cue.name) == name or (name and name in _norm_text(cue.name)):
                        cue.jump()
                        return {"ok": True, "jumped_to": cue.name, "position_bar": _format_bar_beat(song, cue.time)}
                raise ValueError("Locator '{}' not found.".format(args.get("name", "")))
            elif action == "add_cue":
                if args.get("position") is not None or args.get("bar") is not None:
                    pos = _parse_time(song, args["position"]) if args.get("position") is not None else max(0.0, (float(args["bar"]) - 1.0) * _beats_per_bar(song))
                    self._ensure_song_length(pos + 4.0)
                    song.current_song_time = pos
                existing = set(list(song.cue_points))
                song.set_or_delete_cue()
                new_name = args.get("name")
                if new_name:
                    for cue in list(song.cue_points):
                        if cue not in existing:
                            cue.name = str(new_name)
                            break
            elif action == "delete_cue":
                name = _norm_text(args.get("name", ""))
                for cue in list(song.cue_points):
                    if _norm_text(cue.name) == name or (name and name in _norm_text(cue.name)):
                        song.current_song_time = cue.time
                        song.set_or_delete_cue()
                        return {"ok": True, "deleted": cue.name}
                raise ValueError("Locator '{}' not found.".format(args.get("name", "")))
            elif action == "rename_cue":
                old = _norm_text(args.get("name", ""))
                new_name = str(args.get("new_name", "")).strip()
                for cue in list(song.cue_points):
                    if _norm_text(cue.name) == old or (old and old in _norm_text(cue.name)):
                        cue.name = new_name
                        return {"ok": True, "renamed_to": new_name}
                raise ValueError("Locator '{}' not found.".format(args.get("name", "")))

            # Apply any settings passed along with set or play/record
            if args.get("tempo") is not None:
                song.tempo = max(20.0, min(999.0, float(args["tempo"])))
            if args.get("signature_numerator") is not None:
                song.signature_numerator = int(args["signature_numerator"])
            if args.get("signature_denominator") is not None:
                song.signature_denominator = int(args["signature_denominator"])
            if args.get("metronome") is not None:
                song.metronome = bool(args["metronome"])
            if args.get("overdub") is not None:
                song.arrangement_overdub = bool(args["overdub"])
            if args.get("punch_in") is not None:
                song.punch_in = bool(args["punch_in"])
            if args.get("punch_out") is not None:
                song.punch_out = bool(args["punch_out"])
            if args.get("position") is not None and action == "set":
                pos = _parse_time(song, args["position"])
                self._ensure_song_length(pos + 4.0)
                song.current_song_time = pos
            elif args.get("bar") is not None and action == "set":
                pos = max(0.0, (float(args["bar"]) - 1.0) * _beats_per_bar(song))
                self._ensure_song_length(pos + 4.0)
                song.current_song_time = pos
            if args.get("loop_start") is not None or args.get("loop_start_bar") is not None:
                ls = _parse_time(song, args["loop_start"]) if args.get("loop_start") is not None else max(0.0, (float(args["loop_start_bar"]) - 1.0) * _beats_per_bar(song))
                ll = None
                if args.get("loop_end_bar") is not None:
                    le = max(ls + 1.0, (float(args["loop_end_bar"]) - 1.0) * _beats_per_bar(song))
                    ll = le - ls
                elif args.get("loop_length") is not None:
                    ll = _parse_time(song, args["loop_length"], is_length=True)
                elif args.get("loop_bars") is not None:
                    ll = float(args["loop_bars"]) * _beats_per_bar(song)
                self._ensure_song_length(ls + (ll or song.loop_length) + 4.0)
                song.loop_start = ls
                if ll is not None and ll > 0:
                    song.loop_length = ll
                if args.get("loop") is None:
                    song.loop = True
            elif args.get("loop_length") is not None or args.get("loop_bars") is not None:
                ll = _parse_time(song, args["loop_length"], is_length=True) if args.get("loop_length") is not None else float(args["loop_bars"]) * _beats_per_bar(song)
                self._ensure_song_length(song.loop_start + ll + 4.0)
                song.loop_length = max(0.25, ll)
            if args.get("loop") is not None:
                song.loop = bool(args["loop"])
            if args.get("scale_name") is not None and hasattr(song, "scale_name"):
                song.scale_name = str(args["scale_name"])
            if args.get("root_note") is not None and hasattr(song, "root_note"):
                rn = args["root_note"]
                song.root_note = NOTE_NAMES[str(rn).strip().lower()] if isinstance(rn, str) and str(rn).strip().lower() in NOTE_NAMES else int(rn) % 12
            if args.get("scale_mode") is not None and hasattr(song, "scale_mode"):
                song.scale_mode = bool(args["scale_mode"])

            return {
                "ok": True,
                "action": action,
                "tempo": round(float(song.tempo), 2),
                "is_playing": bool(song.is_playing),
                "position_bar": _format_bar_beat(song, song.current_song_time),
                "loop": bool(song.loop),
                "loop_start_bar": _format_bar_beat(song, song.loop_start),
                "loop_length_beats": round(float(song.loop_length), 3),
                "metronome": bool(song.metronome),
                "record_mode": bool(song.record_mode),
            }

        if action in ("undo", "redo"):
            return run()
        return self._with_undo(run)

    def _cmd_track(self, args):
        song = self.song()
        action = str(args.get("action", "info")).strip().lower()

        if action == "routing_options":
            track, kind, idx = self._resolve_track(args.get("track"))
            return {
                "track": track.name,
                "kind": kind,
                "input_types": [r.display_name for r in list(getattr(track, "available_input_routing_types", []) or [])],
                "input_channels": [r.display_name for r in list(getattr(track, "available_input_routing_channels", []) or [])],
                "output_types": [r.display_name for r in list(getattr(track, "available_output_routing_types", []) or [])],
                "output_channels": [r.display_name for r in list(getattr(track, "available_output_routing_channels", []) or [])],
                "current_input_type": getattr(getattr(track, "input_routing_type", None), "display_name", None),
                "current_input_channel": getattr(getattr(track, "input_routing_channel", None), "display_name", None),
                "current_output_type": getattr(getattr(track, "output_routing_type", None), "display_name", None),
                "current_output_channel": getattr(getattr(track, "output_routing_channel", None), "display_name", None),
            }

        def run():
            if action in ("create_audio", "create_midi", "create_return"):
                index = int(args.get("index", -1))
                if action == "create_audio":
                    track = song.create_audio_track(index)
                elif action == "create_midi":
                    track = song.create_midi_track(index)
                else:
                    track = song.create_return_track()
                if args.get("name"):
                    track.name = str(args["name"])
                if args.get("color") is not None:
                    ci = _parse_color(args["color"])
                    if ci is not None:
                        track.color_index = ci
                if args.get("arm") is not None and getattr(track, "can_be_armed", False):
                    track.arm = bool(args["arm"])
                if args.get("monitor") is not None and hasattr(track, "current_monitoring_state"):
                    mode = MONITOR_MODES.get(str(args["monitor"]).lower())
                    if mode is not None:
                        track.current_monitoring_state = mode
                song.view.selected_track = track
                tracks = list(song.return_tracks if action == "create_return" else song.tracks)
                new_idx = next((i for i, t in enumerate(tracks) if t == track), len(tracks) - 1)
                return {"ok": True, "track": track.name, "index": new_idx, "kind": self._track_kind(track, is_return=(action == "create_return"))}

            track, kind, idx = self._resolve_track(args.get("track"))

            if action == "delete":
                name = track.name
                if kind == "return":
                    song.delete_return_track(idx)
                elif kind == "track":
                    song.delete_track(idx)
                else:
                    raise ValueError("Cannot delete the Master track.")
                return {"ok": True, "deleted": name}

            if action == "duplicate":
                if kind != "track":
                    raise ValueError("Can only duplicate regular audio/MIDI tracks.")
                song.duplicate_track(idx)
                new_track = list(song.tracks)[idx + 1]
                if args.get("name"):
                    new_track.name = str(args["name"])
                return {"ok": True, "track": new_track.name, "index": idx + 1}

            if action == "select":
                song.view.selected_track = track
                return {"ok": True, "selected": track.name}

            if action in ("rename", "set", "configure"):
                if args.get("name"):
                    track.name = str(args["name"])
                if args.get("color") is not None:
                    ci = _parse_color(args["color"])
                    if ci is not None:
                        track.color_index = ci
                if args.get("arm") is not None:
                    if not getattr(track, "can_be_armed", False):
                        raise ValueError("Track '{}' cannot be armed.".format(track.name))
                    track.arm = bool(args["arm"])
                if args.get("monitor") is not None and hasattr(track, "current_monitoring_state"):
                    mode = MONITOR_MODES.get(str(args["monitor"]).lower())
                    if mode is None:
                        raise ValueError("Monitor must be in, auto, or off.")
                    track.current_monitoring_state = mode
                if args.get("fold") is not None and getattr(track, "is_foldable", False):
                    track.fold_state = bool(args["fold"])
                if args.get("input_type"):
                    target = _norm_text(args["input_type"])
                    match = next((r for r in list(track.available_input_routing_types) if target == _norm_text(r.display_name) or target in _norm_text(r.display_name)), None)
                    if not match:
                        raise ValueError("Input routing type '{}' not available.".format(args["input_type"]))
                    track.input_routing_type = match
                if args.get("input_channel"):
                    target = _norm_text(args["input_channel"])
                    match = next((r for r in list(track.available_input_routing_channels) if target == _norm_text(r.display_name) or target in _norm_text(r.display_name)), None)
                    if not match:
                        raise ValueError("Input routing channel '{}' not available.".format(args["input_channel"]))
                    track.input_routing_channel = match
                if args.get("output_type"):
                    target = _norm_text(args["output_type"])
                    match = next((r for r in list(track.available_output_routing_types) if target == _norm_text(r.display_name) or target in _norm_text(r.display_name)), None)
                    if not match:
                        raise ValueError("Output routing type '{}' not available.".format(args["output_type"]))
                    track.output_routing_type = match
                if args.get("output_channel"):
                    target = _norm_text(args["output_channel"])
                    match = next((r for r in list(track.available_output_routing_channels) if target == _norm_text(r.display_name) or target in _norm_text(r.display_name)), None)
                    if not match:
                        raise ValueError("Output routing channel '{}' not available.".format(args["output_channel"]))
                    track.output_routing_channel = match
                return {"ok": True, "track": self._serialize_track_summary(track, idx, kind)}

            raise ValueError("Unknown track action: {}".format(action))

        return self._with_undo(run)

    def _apply_mixer_change(self, item):
        track, kind, _idx = self._resolve_track(item.get("track"))
        mixer = track.mixer_device

        if item.get("volume_db") is not None or item.get("relative_db") is not None:
            vol = mixer.volume
            if item.get("relative_db") is not None:
                cur_db = _extract_number(_param_display(vol))
                if cur_db is None or cur_db <= -900:
                    cur_db = -60.0
                target_db = cur_db + float(item["relative_db"])
                vol.value = _find_value_for_display(vol, "{} dB".format(target_db))
            else:
                vdb = item["volume_db"]
                text = vdb if isinstance(vdb, str) else "{} dB".format(float(vdb))
                vol.value = _find_value_for_display(vol, text)
        elif item.get("volume_norm") is not None:
            mixer.volume.value = max(0.0, min(1.0, float(item["volume_norm"])))

        if item.get("pan") is not None:
            mixer.panning.value = _parse_pan(item["pan"])

        if kind != "master":
            if item.get("mute") is not None:
                track.mute = bool(item["mute"])
            if item.get("solo") is not None:
                track.solo = bool(item["solo"])
            if item.get("arm") is not None and getattr(track, "can_be_armed", False):
                track.arm = bool(item["arm"])

            # Single send shorthand or dict/list of sends
            sends = list(mixer.sends)
            send_updates = []
            if item.get("send") is not None and (item.get("send_db") is not None or item.get("send_value") is not None):
                send_updates.append({"send": item["send"], "db": item.get("send_db"), "value": item.get("send_value")})
            if isinstance(item.get("sends"), list):
                send_updates.extend(item["sends"])
            for su in send_updates:
                sref = su.get("send", 0)
                sidx = None
                if isinstance(sref, int):
                    sidx = sref
                else:
                    st = str(sref).strip().lower()
                    if len(st) == 1 and "a" <= st <= "z":
                        sidx = ord(st) - ord("a")
                    elif st.isdigit():
                        sidx = int(st)
                    else:
                        sn = _norm_text(st)
                        for i, sp in enumerate(sends):
                            if sn in _norm_text(sp.name):
                                sidx = i
                                break
                if sidx is None or not (0 <= sidx < len(sends)):
                    raise ValueError("Send '{}' not found on '{}'".format(sref, track.name))
                sp = sends[sidx]
                if su.get("db") is not None:
                    sp.value = _find_value_for_display(sp, "{} dB".format(su["db"]) if not isinstance(su["db"], str) else su["db"])
                elif su.get("value") is not None:
                    v = float(su["value"])
                    if v > 1.0:
                        v = v / 100.0
                    sp.value = max(0.0, min(1.0, v))
        else:
            if item.get("crossfader") is not None and hasattr(mixer, "crossfader"):
                mixer.crossfader.value = max(-1.0, min(1.0, float(item["crossfader"])))
            if item.get("cue_volume_db") is not None and hasattr(mixer, "cue_volume"):
                cv = mixer.cue_volume
                vdb = item["cue_volume_db"]
                cv.value = _find_value_for_display(cv, vdb if isinstance(vdb, str) else "{} dB".format(float(vdb)))

        return {
            "track": track.name,
            "volume_db": _param_display(mixer.volume),
            "pan": _param_display(mixer.panning),
            "mute": bool(track.mute) if kind != "master" else False,
            "solo": bool(track.solo) if kind != "master" else False,
        }

    def _cmd_mixer(self, args):
        song = self.song()
        action = str(args.get("action", "set")).strip().lower()

        if action == "meters":
            app = self._app()
            tracks = []
            for i, t in enumerate(list(song.tracks)):
                tracks.append({
                    "index": i,
                    "name": t.name,
                    "volume_db": _param_display(t.mixer_device.volume),
                    "mute": bool(t.mute),
                    "solo": bool(t.solo),
                    "arm": bool(t.arm) if getattr(t, "can_be_armed", False) else False,
                    "output_level": round(float(getattr(t, "output_meter_level", 0.0) or 0.0), 4),
                    "output_left": round(float(getattr(t, "output_meter_left", 0.0) or 0.0), 4),
                    "output_right": round(float(getattr(t, "output_meter_right", 0.0) or 0.0), 4),
                    "input_level": round(float(getattr(t, "input_meter_level", 0.0) or 0.0), 4),
                })
            master = song.master_track
            return {
                "is_playing": bool(song.is_playing),
                "master": {
                    "volume_db": _param_display(master.mixer_device.volume),
                    "output_level": round(float(getattr(master, "output_meter_level", 0.0) or 0.0), 4),
                    "output_left": round(float(getattr(master, "output_meter_left", 0.0) or 0.0), 4),
                    "output_right": round(float(getattr(master, "output_meter_right", 0.0) or 0.0), 4),
                },
                "tracks": tracks,
                "cpu_average_pct": round(float(getattr(app, "average_process_usage", 0.0) or 0.0) * 100.0, 1) if app else 0.0,
                "cpu_peak_pct": round(float(getattr(app, "peak_process_usage", 0.0) or 0.0) * 100.0, 1) if app else 0.0,
            }

        if action == "unsolo_all":
            def run_unsolo():
                for t in list(song.tracks) + list(song.return_tracks):
                    t.solo = False
                return {"ok": True, "message": "All tracks unsoloed."}
            return self._with_undo(run_unsolo)

        def run():
            changes = args.get("changes")
            if isinstance(changes, list) and changes:
                results = [self._apply_mixer_change(item) for item in changes]
                return {"ok": True, "updated": results}
            return {"ok": True, "updated": [self._apply_mixer_change(args)]}

        return self._with_undo(run)

    # ---------- Browser & Devices ----------

    def _browser_roots(self, category=None):
        app = self._app()
        if app is None or not hasattr(app, "browser"):
            return []
        browser = app.browser
        mapping = {
            "audio_effects": "audio_effects",
            "effects": "audio_effects",
            "fx": "audio_effects",
            "instruments": "instruments",
            "midi_effects": "midi_effects",
            "drums": "drums",
            "sounds": "sounds",
            "plugins": "plugins",
            "presets": "user_library",
            "user_library": "user_library",
            "packs": "packs",
            "samples": "samples",
            "clips": "clips",
            "max_for_live": "max_for_live",
        }
        if category and str(category).lower() in mapping:
            attr = mapping[str(category).lower()]
            root = getattr(browser, attr, None)
            return [(attr, root)] if root is not None else []
        order = ["audio_effects", "instruments", "plugins", "midi_effects", "drums", "sounds", "user_library", "max_for_live", "packs"]
        roots = []
        for name in order:
            r = getattr(browser, name, None)
            if r is not None:
                roots.append((name, r))
        return roots

    def _search_browser(self, query, category=None, max_results=20, max_depth=4, budget_sec=2.0):
        q = _norm_text(query)
        roots = self._browser_roots(category)
        exact = []
        partial = []
        deadline = time.time() + budget_sec

        def walk(item, root_name, path, depth):
            if time.time() > deadline or len(exact) >= max_results:
                return
            try:
                children = list(item.children)
            except Exception:
                return
            for child in children:
                if time.time() > deadline:
                    return
                cname = str(getattr(child, "name", ""))
                cnorm = _norm_text(cname)
                cpath = path + "/" + cname if path else cname
                is_loadable = bool(getattr(child, "is_loadable", False))
                is_folder = bool(getattr(child, "is_folder", False))
                if is_loadable and q:
                    if cnorm == q:
                        exact.append((child, root_name, cpath))
                    elif q in cnorm and len(partial) < max_results * 2:
                        partial.append((child, root_name, cpath))
                if is_folder and depth < max_depth:
                    walk(child, root_name, cpath, depth + 1)

        for rname, root in roots:
            walk(root, rname, rname, 0)
            if exact and category:
                break
        return (exact + partial)[:max_results]

    def _load_device_on_track(self, track, name, category=None, index=None):
        song = self.song()
        # Try native insert_device first (Live 12.3+) if not explicitly searching plugins/presets
        if hasattr(track, "insert_device") and (category is None or str(category).lower() not in ("plugins", "presets", "user_library")):
            try:
                before = len(list(track.devices))
                if index is not None:
                    dev = track.insert_device(str(name), int(index))
                else:
                    dev = track.insert_device(str(name))
                if dev is not None:
                    return dev, "native"
                if len(list(track.devices)) > before:
                    return list(track.devices)[-1], "native"
            except Exception:
                pass

        # Fallback: Ableton Browser
        app = self._app()
        if app is None or not hasattr(app, "browser"):
            raise ValueError("Cannot load '{}' because Ableton Browser is unavailable.".format(name))
        matches = self._search_browser(name, category=category, max_results=10)
        if not matches:
            raise ValueError("Device or plugin '{}' not found in Ableton Browser.".format(name))
        item, root_name, cpath = matches[0]
        song.view.selected_track = track
        before_devices = list(track.devices)
        app.browser.load_item(item)
        after_devices = list(track.devices)
        loaded = next((d for d in after_devices if d not in before_devices), after_devices[-1] if after_devices else None)
        return loaded, "browser:{}".format(cpath)

    def _set_device_parameters(self, device, param_specs):
        applied = []
        skipped = []
        for spec in param_specs:
            pname = spec.get("name", spec.get("parameter", spec.get("index")))
            if pname is None:
                continue
            try:
                param, pidx = self._resolve_param(device, pname)
            except ValueError as exc:
                skipped.append({"parameter": str(pname), "reason": str(exc)})
                continue
            if not getattr(param, "is_enabled", True):
                skipped.append({"parameter": param.name, "reason": "Parameter is disabled."})
                continue
            lo = float(param.min)
            hi = float(param.max)
            if spec.get("display") is not None:
                new_val = _find_value_for_display(param, spec["display"])
            elif isinstance(spec.get("value"), str):
                new_val = _find_value_for_display(param, spec["value"])
            elif spec.get("normalized") is not None:
                n = max(0.0, min(1.0, float(spec["normalized"])))
                new_val = lo + n * (hi - lo)
            elif spec.get("delta") is not None:
                new_val = max(lo, min(hi, float(param.value) + float(spec["delta"])))
            elif spec.get("value") is not None:
                new_val = max(lo, min(hi, float(spec["value"])))
            else:
                skipped.append({"parameter": param.name, "reason": "No value provided."})
                continue
            if getattr(param, "is_quantized", False):
                new_val = round(new_val)
            param.value = max(lo, min(hi, new_val))
            applied.append({
                "index": pidx,
                "name": param.name,
                "value": round(float(param.value), 5),
                "display": _param_display(param),
            })
        return applied, skipped

    def _cmd_device(self, args):
        action = str(args.get("action", "list")).strip().lower()

        if action == "browser_search":
            query = str(args.get("query", args.get("name", ""))).strip()
            matches = self._search_browser(query, category=args.get("category"), max_results=int(args.get("limit", 20)))
            return {
                "query": query,
                "results": [{"name": item.name, "category": root, "path": path} for item, root, path in matches],
            }

        track, _kind, _tidx = self._resolve_track(args.get("track"))

        if action == "list":
            devices = []
            for i, d in enumerate(list(track.devices)):
                params = list(d.parameters)
                devices.append({
                    "index": i,
                    "name": d.name,
                    "class": getattr(d, "class_display_name", d.class_name),
                    "active": bool(params[0].value > 0.5) if params else bool(getattr(d, "is_active", True)),
                    "parameter_count": len(params),
                    "is_plugin": hasattr(d, "get_parameter_names") or hasattr(d, "is_editor_open"),
                    "editor_open": bool(getattr(d, "is_editor_open", False)) if hasattr(d, "is_editor_open") else None,
                })
            return {"track": track.name, "devices": devices}

        if action == "inspect":
            device, didx = self._resolve_device(track, args.get("device"))
            filter_q = _norm_text(args.get("filter", ""))
            params = []
            for i, p in enumerate(list(device.parameters)):
                if filter_q and filter_q not in _norm_text(p.name):
                    continue
                item = {
                    "index": i,
                    "name": p.name,
                    "value": round(float(p.value), 5),
                    "min": round(float(p.min), 5),
                    "max": round(float(p.max), 5),
                    "display": _param_display(p),
                    "quantized": bool(getattr(p, "is_quantized", False)),
                }
                if item["quantized"] and hasattr(p, "value_items"):
                    item["items"] = [str(x) for x in list(p.value_items)]
                params.append(item)
            res = {
                "track": track.name,
                "device_index": didx,
                "device": device.name,
                "class": getattr(device, "class_display_name", device.class_name),
                "parameters": params[:120],
                "total_exposed_parameters": len(list(device.parameters)),
            }
            if hasattr(device, "presets"):
                try:
                    res["presets"] = [str(x) for x in list(device.presets)[:60]]
                    res["selected_preset_index"] = int(getattr(device, "selected_preset_index", -1))
                except Exception:
                    pass
            if hasattr(device, "is_editor_open"):
                res["editor_open"] = bool(device.is_editor_open)
            if hasattr(device, "get_parameter_names") and len(list(device.parameters)) <= 2:
                try:
                    all_names = list(device.get_parameter_names())
                    res["unconfigured_plugin_parameter_count"] = len(all_names)
                    res["note"] = "This third-party plugin has few parameters in Ableton's Configure list. Click Configure on the plugin device in Ableton to expose specific knobs to automation."
                except Exception:
                    pass
            return res

        def run():
            if action == "load":
                name = str(args.get("name", args.get("device", ""))).strip()
                if not name:
                    raise ValueError("Provide the device or plugin name to load.")
                dev, source = self._load_device_on_track(track, name, category=args.get("category"), index=args.get("index"))
                applied, skipped = [], []
                if dev is not None and isinstance(args.get("parameters"), list) and args["parameters"]:
                    applied, skipped = self._set_device_parameters(dev, args["parameters"])
                return {
                    "ok": True,
                    "track": track.name,
                    "device": dev.name if dev is not None else name,
                    "source": source,
                    "applied_parameters": applied,
                    "skipped_parameters": skipped,
                }

            device, didx = self._resolve_device(track, args.get("device"))

            if action == "set_params":
                specs = args.get("parameters")
                if not isinstance(specs, list) or not specs:
                    if args.get("parameter") is not None:
                        specs = [{
                            "name": args["parameter"],
                            "value": args.get("value"),
                            "display": args.get("display"),
                            "normalized": args.get("normalized"),
                            "delta": args.get("delta"),
                        }]
                    else:
                        raise ValueError("Provide 'parameters' list or 'parameter' + 'value'/'display'.")
                applied, skipped = self._set_device_parameters(device, specs)
                return {
                    "ok": True,
                    "track": track.name,
                    "device": device.name,
                    "applied": applied,
                    "skipped": skipped,
                }

            if action in ("enable", "disable", "toggle"):
                params = list(device.parameters)
                if not params:
                    raise ValueError("Device '{}' has no Device On parameter.".format(device.name))
                p0 = params[0]
                if action == "enable":
                    p0.value = p0.max
                elif action == "disable":
                    p0.value = p0.min
                else:
                    p0.value = p0.min if p0.value > 0.5 else p0.max
                return {"ok": True, "device": device.name, "active": bool(p0.value > 0.5)}

            if action == "delete":
                dname = device.name
                track.delete_device(didx)
                return {"ok": True, "track": track.name, "deleted": dname}

            if action == "move":
                song = self.song()
                if not hasattr(song, "move_device"):
                    raise ValueError("Moving devices requires Ableton Live 12.")
                target_track, _, _ = self._resolve_track(args.get("target_track", args.get("track")))
                pos = int(args.get("position", len(list(target_track.devices))))
                song.move_device(device, target_track, pos)
                return {"ok": True, "moved": device.name, "to_track": target_track.name, "position": pos}

            if action == "editor":
                if not hasattr(device, "is_editor_open"):
                    raise ValueError("'{}' does not have a floating plugin editor window.".format(device.name))
                open_flag = args.get("open")
                device.is_editor_open = (not bool(device.is_editor_open)) if open_flag is None else bool(open_flag)
                return {"ok": True, "device": device.name, "editor_open": bool(device.is_editor_open)}

            if action == "set_preset":
                if not hasattr(device, "presets"):
                    raise ValueError("'{}' does not expose built-in plugin presets.".format(device.name))
                presets = [str(x) for x in list(device.presets)]
                target = args.get("preset", args.get("preset_index"))
                idx = None
                if isinstance(target, int):
                    idx = target
                else:
                    norm = _norm_text(target)
                    for i, pn in enumerate(presets):
                        if _norm_text(pn) == norm or (norm and norm in _norm_text(pn)):
                            idx = i
                            break
                if idx is None or not (0 <= idx < len(presets)):
                    raise ValueError("Preset '{}' not found. Available: {}".format(target, ", ".join(presets[:30])))
                device.selected_preset_index = idx
                return {"ok": True, "device": device.name, "preset": presets[idx], "index": idx}

            raise ValueError("Unknown device action: {}".format(action))

        return self._with_undo(run)

    # ---------- Clips ----------

    def _serialize_clip(self, clip, loc, idx):
        info = {
            "location": loc,
            "index": idx,
            "name": clip.name,
            "color_index": getattr(clip, "color_index", None),
            "length_beats": round(float(clip.length), 3),
            "looping": bool(clip.looping),
            "loop_start": round(float(clip.loop_start), 3),
            "loop_end": round(float(clip.loop_end), 3),
            "muted": bool(clip.muted),
            "is_playing": bool(clip.is_playing),
            "is_midi": bool(getattr(clip, "is_midi_clip", False)),
            "is_audio": bool(getattr(clip, "is_audio_clip", False)),
        }
        if info["is_audio"]:
            info["file_path"] = str(getattr(clip, "file_path", "") or "")
            info["warping"] = bool(getattr(clip, "warping", False))
            info["gain"] = round(float(getattr(clip, "gain", 0.4)), 4)
            info["pitch_coarse"] = int(getattr(clip, "pitch_coarse", 0))
            info["pitch_fine"] = int(getattr(clip, "pitch_fine", 0))
        return info

    def _cmd_clip(self, args):
        song = self.song()
        track, kind, _tidx = self._resolve_track(args.get("track"))
        if kind not in ("track",):
            raise ValueError("Clips belong to audio or MIDI tracks.")
        action = str(args.get("action", "list")).strip().lower()

        if action == "list":
            session_clips = [
                self._serialize_clip(slot.clip, "session", i)
                for i, slot in enumerate(list(track.clip_slots)) if slot.has_clip
            ]
            arr_clips = [
                self._serialize_clip(c, "arrangement", i)
                for i, c in enumerate(list(getattr(track, "arrangement_clips", []) or []))
            ]
            return {"track": track.name, "session_clips": session_clips, "arrangement_clips": arr_clips}

        if action == "info":
            clip, loc, idx = self._resolve_clip(track, args)
            if clip is None:
                return {"track": track.name, "has_clip": False, "slot": idx}
            return self._serialize_clip(clip, loc, idx)

        def run():
            if action == "create_midi":
                length = _parse_time(song, args.get("length", 4.0), is_length=True)
                if args.get("arrangement_bar") is not None or args.get("arrangement_position") is not None:
                    pos = _parse_time(song, args["arrangement_position"]) if args.get("arrangement_position") is not None else max(0.0, (float(args["arrangement_bar"]) - 1.0) * _beats_per_bar(song))
                    self._ensure_song_length(pos + length + 4.0)
                    clip = track.create_midi_clip(pos, length)
                    if args.get("name"):
                        clip.name = str(args["name"])
                    if args.get("color") is not None:
                        ci = _parse_color(args["color"])
                        if ci is not None:
                            clip.color_index = ci
                    return {"ok": True, "clip": self._serialize_clip(clip, "arrangement", -1)}
                slot_idx = int(args.get("slot", 0))
                slots = list(track.clip_slots)
                if not (0 <= slot_idx < len(slots)):
                    raise ValueError("Clip slot {} out of range".format(slot_idx))
                slot = slots[slot_idx]
                if slot.has_clip:
                    slot.delete_clip()
                slot.create_clip(length)
                clip = slot.clip
                if args.get("name"):
                    clip.name = str(args["name"])
                if args.get("color") is not None:
                    ci = _parse_color(args["color"])
                    if ci is not None:
                        clip.color_index = ci
                return {"ok": True, "clip": self._serialize_clip(clip, "session", slot_idx)}

            if action == "create_audio":
                path = os.path.expanduser(str(args.get("path", "")).strip())
                if not path or not os.path.isfile(path):
                    raise ValueError("Audio file not found: {}".format(path))
                if args.get("arrangement_bar") is not None or args.get("arrangement_position") is not None:
                    pos = _parse_time(song, args["arrangement_position"]) if args.get("arrangement_position") is not None else max(0.0, (float(args["arrangement_bar"]) - 1.0) * _beats_per_bar(song))
                    self._ensure_song_length(pos + 16.0)
                    clip = track.create_audio_clip(path, pos)
                    if args.get("name"):
                        clip.name = str(args["name"])
                    return {"ok": True, "clip": self._serialize_clip(clip, "arrangement", -1)}
                slot_idx = int(args.get("slot", 0))
                slot = list(track.clip_slots)[slot_idx]
                if hasattr(slot, "create_audio_clip"):
                    if slot.has_clip:
                        slot.delete_clip()
                    slot.create_audio_clip(path)
                    clip = slot.clip
                    if args.get("name") and clip is not None:
                        clip.name = str(args["name"])
                    return {"ok": True, "clip": self._serialize_clip(clip, "session", slot_idx) if clip else {"slot": slot_idx, "path": path}}
                # Fallback to arrangement clip at bar 1
                clip = track.create_audio_clip(path, 0.0)
                return {"ok": True, "clip": self._serialize_clip(clip, "arrangement", -1)}

            if action == "fire":
                slot_idx = int(args.get("slot", 0))
                slot = list(track.clip_slots)[slot_idx]
                slot.fire()
                return {"ok": True, "fired": {"track": track.name, "slot": slot_idx}}

            if action == "stop":
                if args.get("slot") is not None:
                    list(track.clip_slots)[int(args["slot"])].stop()
                else:
                    track.stop_all_clips()
                return {"ok": True, "stopped": track.name}

            clip, loc, idx = self._resolve_clip(track, args)
            if clip is None:
                raise ValueError("No clip found on track '{}'.".format(track.name))

            if action == "delete":
                cname = clip.name
                if loc == "session":
                    list(track.clip_slots)[idx].delete_clip()
                else:
                    track.delete_clip(clip)
                return {"ok": True, "deleted": cname}

            if action == "duplicate":
                if args.get("to_arrangement_bar") is not None or args.get("to_arrangement_position") is not None:
                    pos = _parse_time(song, args["to_arrangement_position"]) if args.get("to_arrangement_position") is not None else max(0.0, (float(args["to_arrangement_bar"]) - 1.0) * _beats_per_bar(song))
                    self._ensure_song_length(pos + clip.length + 4.0)
                    new_clip = track.duplicate_clip_to_arrangement(clip, pos)
                    return {"ok": True, "clip": self._serialize_clip(new_clip, "arrangement", -1)}
                target_slot = int(args.get("to_slot", idx + 1))
                target_track = track
                if args.get("to_track") is not None:
                    target_track, _, _ = self._resolve_track(args["to_track"])
                list(track.clip_slots)[idx].duplicate_clip_to(list(target_track.clip_slots)[target_slot])
                return {"ok": True, "duplicated_to": {"track": target_track.name, "slot": target_slot}}

            if action == "quantize":
                grid_name = str(args.get("grid", "1/16")).lower()
                grid = QUANTIZE_GRID.get(grid_name, 5)
                amount = max(0.0, min(1.0, float(args.get("amount", 1.0))))
                clip.quantize(grid, amount)
                return {"ok": True, "quantized": clip.name, "grid": grid_name, "amount": amount}

            if action == "crop":
                clip.crop()
                return {"ok": True, "clip": self._serialize_clip(clip, loc, idx)}

            if action == "duplicate_loop":
                clip.duplicate_loop()
                return {"ok": True, "clip": self._serialize_clip(clip, loc, idx)}

            if action == "set":
                if args.get("name") is not None:
                    clip.name = str(args["name"])
                if args.get("color") is not None:
                    ci = _parse_color(args["color"])
                    if ci is not None:
                        clip.color_index = ci
                if args.get("muted") is not None:
                    clip.muted = bool(args["muted"])
                if args.get("looping") is not None:
                    clip.looping = bool(args["looping"])
                if args.get("loop_start") is not None:
                    clip.loop_start = float(args["loop_start"])
                if args.get("loop_end") is not None:
                    clip.loop_end = float(args["loop_end"])
                if getattr(clip, "is_audio_clip", False):
                    if args.get("warping") is not None:
                        clip.warping = bool(args["warping"])
                    if args.get("warp_mode") is not None:
                        wm = WARP_MODES.get(str(args["warp_mode"]).lower())
                        if wm is not None:
                            clip.warp_mode = wm
                    if args.get("gain") is not None:
                        clip.gain = max(0.0, min(1.0, float(args["gain"])))
                    if args.get("pitch_coarse") is not None:
                        clip.pitch_coarse = max(-48, min(48, int(args["pitch_coarse"])))
                    if args.get("pitch_fine") is not None:
                        clip.pitch_fine = max(-50, min(50, int(args["pitch_fine"])))
                return {"ok": True, "clip": self._serialize_clip(clip, loc, idx)}

            raise ValueError("Unknown clip action: {}".format(action))

        return self._with_undo(run)

    # ---------- MIDI Notes ----------

    def _read_clip_notes(self, clip):
        if hasattr(clip, "get_notes_extended"):
            raw = clip.get_notes_extended(0, 128, 0.0, max(float(clip.length) + 16.0, 1024.0))
            notes = []
            for n in raw:
                notes.append({
                    "pitch": int(n.pitch),
                    "start": round(float(n.start_time), 4),
                    "duration": round(float(n.duration), 4),
                    "velocity": int(round(float(n.velocity))),
                    "mute": bool(getattr(n, "mute", False)),
                })
            return notes
        raw = clip.get_notes(0.0, 0, max(float(clip.length) + 16.0, 1024.0), 128)
        return [
            {"pitch": int(n[0]), "start": round(float(n[1]), 4), "duration": round(float(n[2]), 4), "velocity": int(round(float(n[3]))), "mute": bool(n[4])}
            for n in raw
        ]

    def _write_clip_notes(self, clip, notes, replace=False):
        if replace:
            if hasattr(clip, "remove_notes_extended"):
                clip.remove_notes_extended(0, 128, 0.0, max(float(clip.length) + 64.0, 2048.0))
            else:
                clip.remove_notes(0.0, 0, max(float(clip.length) + 64.0, 2048.0), 128)
        if not notes:
            return
        if hasattr(clip, "add_new_notes") and Live is not None and hasattr(Live.Clip, "MidiNoteSpecification"):
            specs = []
            for n in notes:
                specs.append(Live.Clip.MidiNoteSpecification(
                    pitch=_parse_pitch(n["pitch"]),
                    start_time=max(0.0, float(n.get("start", n.get("start_time", 0.0)))),
                    duration=max(0.015625, float(n.get("duration", 0.5))),
                    velocity=max(1, min(127, int(round(float(n.get("velocity", 100)))))),
                    mute=bool(n.get("mute", False)),
                ))
            clip.add_new_notes(tuple(specs))
        else:
            existing = [] if replace else self._read_clip_notes(clip)
            merged = existing + notes
            tuples = tuple(
                (
                    _parse_pitch(n["pitch"]),
                    max(0.0, float(n.get("start", n.get("start_time", 0.0)))),
                    max(0.015625, float(n.get("duration", 0.5))),
                    max(1, min(127, int(round(float(n.get("velocity", 100)))))),
                    bool(n.get("mute", False)),
                )
                for n in merged
            )
            clip.set_notes(tuples)

    def _cmd_midi(self, args):
        song = self.song()
        track, kind, _ = self._resolve_track(args.get("track"))
        if kind != "track":
            raise ValueError("MIDI operations require a MIDI track.")
        action = str(args.get("action", "get_notes")).strip().lower()
        clip, loc, idx = self._resolve_clip(track, args)

        if action == "get_notes":
            if clip is None:
                raise ValueError("No MIDI clip found on track '{}'.".format(track.name))
            notes = self._read_clip_notes(clip)
            return {
                "track": track.name,
                "clip": clip.name,
                "slot": idx,
                "length_beats": round(float(clip.length), 3),
                "tempo": round(float(song.tempo), 2),
                "signature_numerator": int(song.signature_numerator),
                "signature_denominator": int(song.signature_denominator),
                "note_count": len(notes),
                "notes": notes,
            }

        def run():
            nonlocal clip, loc, idx
            if clip is None and action in ("add_notes", "replace_notes"):
                length = _parse_time(song, args.get("length", 4.0), is_length=True)
                slot_idx = int(args.get("slot", 0))
                slot = list(track.clip_slots)[slot_idx]
                slot.create_clip(length)
                clip = slot.clip
                if args.get("name"):
                    clip.name = str(args["name"])
                loc, idx = "session", slot_idx

            if clip is None:
                raise ValueError("No MIDI clip found on track '{}'.".format(track.name))

            if action == "add_notes":
                notes = args.get("notes") or []
                self._write_clip_notes(clip, notes, replace=False)
                return {"ok": True, "clip": clip.name, "added": len(notes), "total_notes": len(self._read_clip_notes(clip))}

            if action == "replace_notes":
                notes = args.get("notes") or []
                self._write_clip_notes(clip, notes, replace=True)
                return {"ok": True, "clip": clip.name, "total_notes": len(notes)}

            if action == "clear_notes":
                self._write_clip_notes(clip, [], replace=True)
                return {"ok": True, "clip": clip.name, "total_notes": 0}

            if action == "transpose":
                semitones = int(args.get("semitones", 0))
                notes = self._read_clip_notes(clip)
                for n in notes:
                    n["pitch"] = max(0, min(127, int(n["pitch"]) + semitones))
                self._write_clip_notes(clip, notes, replace=True)
                return {"ok": True, "clip": clip.name, "transposed_semitones": semitones, "note_count": len(notes)}

            if action == "quantize":
                grid_name = str(args.get("grid", "1/16")).lower()
                grid = QUANTIZE_GRID.get(grid_name, 5)
                amount = max(0.0, min(1.0, float(args.get("amount", 1.0))))
                clip.quantize(grid, amount)
                return {"ok": True, "clip": clip.name, "grid": grid_name, "amount": amount}

            if action == "humanize":
                import random
                timing = float(args.get("timing_beats", 0.015))
                vel_range = int(args.get("velocity_range", 8))
                notes = self._read_clip_notes(clip)
                for n in notes:
                    n["start"] = max(0.0, float(n["start"]) + random.uniform(-timing, timing))
                    n["velocity"] = max(1, min(127, int(n["velocity"]) + random.randint(-vel_range, vel_range)))
                self._write_clip_notes(clip, notes, replace=True)
                return {"ok": True, "clip": clip.name, "humanized": len(notes)}

            raise ValueError("Unknown midi action: {}".format(action))

        return self._with_undo(run)

    # ---------- Scenes ----------

    def _resolve_scene(self, spec):
        scenes = list(self.song().scenes)
        if spec is None or spec == "":
            sel = self.song().view.selected_scene
            for i, s in enumerate(scenes):
                if s == sel:
                    return s, i
            return scenes[0], 0
        if isinstance(spec, int):
            if 0 <= spec < len(scenes):
                return scenes[spec], spec
            raise ValueError("Scene index {} out of range".format(spec))
        text = str(spec).strip()
        if re.fullmatch(r"\d+", text):
            idx = int(text)
            if 0 <= idx < len(scenes):
                return scenes[idx], idx
        norm = _norm_text(text)
        for i, s in enumerate(scenes):
            if _norm_text(s.name) == norm or (norm and norm in _norm_text(s.name)):
                return s, i
        raise ValueError("Scene '{}' not found.".format(spec))

    def _cmd_scene(self, args):
        song = self.song()
        action = str(args.get("action", "list")).strip().lower()

        if action == "list":
            return {
                "scenes": [
                    {
                        "index": i,
                        "name": s.name,
                        "color_index": getattr(s, "color_index", None),
                        "tempo": float(s.tempo) if getattr(s, "tempo_enabled", False) else None,
                    }
                    for i, s in enumerate(list(song.scenes))
                ]
            }

        def run():
            if action == "create":
                idx = int(args.get("index", -1))
                scene = song.create_scene(idx)
                if args.get("name"):
                    scene.name = str(args["name"])
                if args.get("color") is not None:
                    ci = _parse_color(args["color"])
                    if ci is not None:
                        scene.color_index = ci
                if args.get("tempo") is not None and hasattr(scene, "tempo_enabled"):
                    scene.tempo_enabled = True
                    scene.tempo = float(args["tempo"])
                return {"ok": True, "scene": scene.name, "index": len(list(song.scenes)) - 1 if idx < 0 else idx}

            if action == "capture_and_insert":
                song.capture_and_insert_scene()
                return {"ok": True, "scene_count": len(list(song.scenes))}

            scene, idx = self._resolve_scene(args.get("scene"))
            if action == "fire":
                scene.fire()
                return {"ok": True, "fired": scene.name, "index": idx}
            if action == "duplicate":
                song.duplicate_scene(idx)
                new_scene = list(song.scenes)[idx + 1]
                if args.get("name"):
                    new_scene.name = str(args["name"])
                return {"ok": True, "scene": new_scene.name, "index": idx + 1}
            if action == "delete":
                sname = scene.name
                song.delete_scene(idx)
                return {"ok": True, "deleted": sname}
            if action == "set":
                if args.get("name") is not None:
                    scene.name = str(args["name"])
                if args.get("color") is not None:
                    ci = _parse_color(args["color"])
                    if ci is not None:
                        scene.color_index = ci
                if args.get("tempo") is not None and hasattr(scene, "tempo_enabled"):
                    scene.tempo_enabled = True
                    scene.tempo = float(args["tempo"])
                return {"ok": True, "scene": scene.name, "index": idx}

            raise ValueError("Unknown scene action: {}".format(action))

        return self._with_undo(run)

    # ---------- Presets & Templates ----------

    def _snapshot_device(self, device):
        params = []
        for p in list(device.parameters):
            params.append({
                "name": p.name,
                "value": round(float(p.value), 6),
                "min": round(float(p.min), 6),
                "max": round(float(p.max), 6),
                "display": _param_display(p),
                "quantized": bool(getattr(p, "is_quantized", False)),
            })
        snap = {
            "name": device.name,
            "class_name": getattr(device, "class_display_name", device.class_name),
            "is_plugin": hasattr(device, "get_parameter_names") or hasattr(device, "is_editor_open"),
            "parameters": params,
        }
        if hasattr(device, "selected_preset_index"):
            try:
                snap["selected_preset_index"] = int(device.selected_preset_index)
            except Exception:
                pass
        return snap

    def _cmd_capture_preset(self, args):
        track, _kind, _ = self._resolve_track(args.get("track"))
        if args.get("device") is not None and str(args.get("device")).strip() != "":
            dev, _ = self._resolve_device(track, args["device"])
            devices = [self._snapshot_device(dev)]
            scope = "device"
        else:
            devices = [self._snapshot_device(d) for d in list(track.devices)]
            scope = "chain"
        return {
            "scope": scope,
            "source_track": track.name,
            "devices": devices,
        }

    def _cmd_apply_preset(self, args):
        track, _kind, _ = self._resolve_track(args.get("track"))
        preset = args.get("preset") or {}
        devices_data = preset.get("devices") or []
        replace_chain = bool(args.get("replace", False))
        target_device_spec = args.get("device")

        def run():
            if replace_chain:
                while len(list(track.devices)) > 0:
                    track.delete_device(0)

            applied_devices = []
            for idx, dspec in enumerate(devices_data):
                dev = None
                if target_device_spec is not None and len(devices_data) == 1:
                    try:
                        dev, _ = self._resolve_device(track, target_device_spec)
                    except ValueError:
                        dev = None
                if dev is None and not replace_chain:
                    # Reuse existing device of matching name/class if requested
                    if bool(args.get("reuse_existing", False)):
                        try:
                            dev, _ = self._resolve_device(track, dspec.get("name") or dspec.get("class_name"))
                        except ValueError:
                            dev = None
                if dev is None:
                    load_name = dspec.get("class_name") or dspec.get("name")
                    category = "plugins" if dspec.get("is_plugin") else None
                    try:
                        dev, _ = self._load_device_on_track(track, load_name, category=category)
                    except ValueError:
                        dev, _ = self._load_device_on_track(track, dspec.get("name") or load_name)

                if dev is None:
                    applied_devices.append({"device": dspec.get("name"), "status": "load_failed"})
                    continue

                if dspec.get("selected_preset_index") is not None and hasattr(dev, "selected_preset_index"):
                    try:
                        dev.selected_preset_index = int(dspec["selected_preset_index"])
                    except Exception:
                        pass

                param_list = [{"name": p["name"], "value": p["value"]} for p in (dspec.get("parameters") or [])]
                applied, skipped = self._set_device_parameters(dev, param_list)
                applied_devices.append({
                    "device": dev.name,
                    "applied_count": len(applied),
                    "skipped_count": len(skipped),
                })
            return {"ok": True, "track": track.name, "devices": applied_devices}

        return self._with_undo(run)

    def _cmd_capture_template(self, _args):
        song = self.song()
        tracks_data = []
        for t in list(song.tracks):
            kind = self._track_kind(t)
            if kind == "group":
                continue
            mixer = t.mixer_device
            tracks_data.append({
                "name": t.name,
                "kind": kind,
                "color_index": getattr(t, "color_index", None),
                "volume_db": _param_display(mixer.volume),
                "pan": round(float(mixer.panning.value), 4),
                "mute": bool(t.mute),
                "solo": bool(t.solo),
                "sends_db": [_param_display(s) for s in list(mixer.sends)],
                "devices": [self._snapshot_device(d) for d in list(t.devices)],
            })
        returns_data = []
        for r in list(song.return_tracks):
            mixer = r.mixer_device
            returns_data.append({
                "name": r.name,
                "color_index": getattr(r, "color_index", None),
                "volume_db": _param_display(mixer.volume),
                "pan": round(float(mixer.panning.value), 4),
                "devices": [self._snapshot_device(d) for d in list(r.devices)],
            })
        master = song.master_track
        return {
            "tempo": round(float(song.tempo), 2),
            "signature_numerator": int(song.signature_numerator),
            "signature_denominator": int(song.signature_denominator),
            "return_tracks": returns_data,
            "tracks": tracks_data,
            "master_devices": [self._snapshot_device(d) for d in list(master.devices)],
            "scenes": [{"name": s.name, "color_index": getattr(s, "color_index", None)} for s in list(song.scenes)],
        }

    def _cmd_apply_template(self, args):
        song = self.song()
        tpl = args.get("template") or {}

        def run():
            if tpl.get("tempo") is not None:
                song.tempo = max(20.0, min(999.0, float(tpl["tempo"])))
            if tpl.get("signature_numerator") is not None:
                song.signature_numerator = int(tpl["signature_numerator"])
            if tpl.get("signature_denominator") is not None:
                song.signature_denominator = int(tpl["signature_denominator"])

            created_returns = []
            for rspec in (tpl.get("return_tracks") or []):
                r = song.create_return_track()
                if rspec.get("name"):
                    r.name = str(rspec["name"])
                if rspec.get("color_index") is not None:
                    r.color_index = int(rspec["color_index"])
                elif rspec.get("color") is not None:
                    ci = _parse_color(rspec["color"])
                    if ci is not None:
                        r.color_index = ci
                if rspec.get("volume_db") is not None:
                    v = rspec["volume_db"]
                    r.mixer_device.volume.value = _find_value_for_display(r.mixer_device.volume, v if isinstance(v, str) else "{} dB".format(v))
                if rspec.get("pan") is not None:
                    r.mixer_device.panning.value = _parse_pan(rspec["pan"])
                for dspec in (rspec.get("devices") or []):
                    try:
                        dev, _ = self._load_device_on_track(r, dspec.get("class_name") or dspec.get("name"), category="plugins" if dspec.get("is_plugin") else None)
                        if dev is not None and dspec.get("parameters"):
                            self._set_device_parameters(dev, dspec["parameters"])
                    except Exception:
                        pass
                created_returns.append(r.name)

            created_tracks = []
            for tspec in (tpl.get("tracks") or []):
                kind = str(tspec.get("kind", "audio")).lower()
                t = song.create_midi_track(-1) if kind == "midi" else song.create_audio_track(-1)
                if tspec.get("name"):
                    t.name = str(tspec["name"])
                if tspec.get("color_index") is not None:
                    t.color_index = int(tspec["color_index"])
                elif tspec.get("color") is not None:
                    ci = _parse_color(tspec["color"])
                    if ci is not None:
                        t.color_index = ci
                if tspec.get("volume_db") is not None:
                    v = tspec["volume_db"]
                    t.mixer_device.volume.value = _find_value_for_display(t.mixer_device.volume, v if isinstance(v, str) else "{} dB".format(v))
                if tspec.get("pan") is not None:
                    t.mixer_device.panning.value = _parse_pan(tspec["pan"])
                sends = list(t.mixer_device.sends)
                for si, sdb in enumerate(tspec.get("sends_db") or []):
                    if si < len(sends) and sdb is not None:
                        try:
                            sends[si].value = _find_value_for_display(sends[si], sdb if isinstance(sdb, str) else "{} dB".format(sdb))
                        except Exception:
                            pass
                for dspec in (tspec.get("devices") or []):
                    try:
                        dev, _ = self._load_device_on_track(t, dspec.get("class_name") or dspec.get("name"), category="plugins" if dspec.get("is_plugin") else None)
                        if dev is not None and dspec.get("parameters"):
                            self._set_device_parameters(dev, dspec["parameters"])
                    except Exception:
                        pass
                created_tracks.append(t.name)

            master = song.master_track
            for dspec in (tpl.get("master_devices") or []):
                try:
                    dev, _ = self._load_device_on_track(master, dspec.get("class_name") or dspec.get("name"), category="plugins" if dspec.get("is_plugin") else None)
                    if dev is not None and dspec.get("parameters"):
                        self._set_device_parameters(dev, dspec["parameters"])
                except Exception:
                    pass

            return {
                "ok": True,
                "tempo": round(float(song.tempo), 2),
                "created_tracks": created_tracks,
                "created_returns": created_returns,
            }

        return self._with_undo(run)

    # ---------- Audio File & Resampling ----------

    def _cmd_clip_audio_path(self, args):
        track, kind, _ = self._resolve_track(args.get("track"))
        if kind != "track":
            raise ValueError("Audio clips live on audio tracks.")
        clip, loc, idx = self._resolve_clip(track, args)
        if clip is None:
            raise ValueError("No clip found on track '{}'.".format(track.name))
        if not getattr(clip, "is_audio_clip", False):
            raise ValueError("Clip '{}' is a MIDI clip, not an audio clip.".format(clip.name))
        path = str(getattr(clip, "file_path", "") or "")
        if not path:
            raise ValueError("Audio clip '{}' has no backing file path yet.".format(clip.name))
        return {"track": track.name, "clip": clip.name, "location": loc, "index": idx, "file_path": path}

    def _cmd_resample_start(self, args):
        song = self.song()
        source = str(args.get("source", "Resampling")).strip()
        start_bar = float(args.get("start_bar", 1.0))
        bars = float(args.get("bars", 4.0))
        bpb = _beats_per_bar(song)
        start_beats = max(0.0, (start_bar - 1.0) * bpb)
        length_beats = max(bpb * 0.25, bars * bpb)

        def run():
            saved = {
                "loop": bool(song.loop),
                "loop_start": float(song.loop_start),
                "loop_length": float(song.loop_length),
                "punch_in": bool(song.punch_in),
                "punch_out": bool(song.punch_out),
                "armed": [i for i, t in enumerate(list(song.tracks)) if getattr(t, "can_be_armed", False) and t.arm],
            }
            for t in list(song.tracks):
                if getattr(t, "can_be_armed", False):
                    t.arm = False
            rec_track = song.create_audio_track(-1)
            rec_track.name = str(args.get("track_name", "Friday Bounce"))
            target_norm = _norm_text("Resampling" if source.lower() in ("master", "main", "resampling") else source)
            match = next((r for r in list(rec_track.available_input_routing_types) if target_norm == _norm_text(r.display_name) or target_norm in _norm_text(r.display_name)), None)
            if match is not None:
                rec_track.input_routing_type = match
            if hasattr(rec_track, "current_monitoring_state"):
                rec_track.current_monitoring_state = 2  # Off
            rec_track.arm = True
            self._ensure_song_length(start_beats + length_beats + 4.0)
            song.loop_start = start_beats
            song.loop_length = length_beats
            song.loop = False
            song.punch_in = True
            song.punch_out = True
            song.current_song_time = start_beats
            song.record_mode = True
            song.start_playing()
            self._resample_state = {"saved": saved, "track_name": rec_track.name, "end_beats": start_beats + length_beats}
            duration_sec = (length_beats / max(20.0, float(song.tempo))) * 60.0
            return {
                "ok": True,
                "recording": True,
                "bounce_track": rec_track.name,
                "start_bar": start_bar,
                "bars": bars,
                "estimated_seconds": round(duration_sec, 2),
            }

        return self._with_undo(run)

    def _cmd_resample_finish(self, args):
        song = self.song()
        state = self._resample_state or {}
        track_name = args.get("bounce_track") or state.get("track_name") or "Friday Bounce"

        def run():
            song.record_mode = False
            song.stop_playing()
            saved = state.get("saved") or {}
            if saved:
                song.loop = saved.get("loop", False)
                song.loop_start = saved.get("loop_start", 0.0)
                song.loop_length = saved.get("loop_length", 16.0)
                song.punch_in = saved.get("punch_in", False)
                song.punch_out = saved.get("punch_out", False)
            file_path = ""
            try:
                t, _, tidx = self._resolve_track(track_name)
                if getattr(t, "can_be_armed", False):
                    t.arm = False
                arr = list(getattr(t, "arrangement_clips", []) or [])
                if arr:
                    file_path = str(getattr(arr[-1], "file_path", "") or "")
                if bool(args.get("delete_bounce_track", False)) and tidx >= 0:
                    song.delete_track(tidx)
            except Exception:
                pass
            for idx in saved.get("armed", []):
                tracks = list(song.tracks)
                if 0 <= idx < len(tracks) and getattr(tracks[idx], "can_be_armed", False):
                    tracks[idx].arm = True
            self._resample_state = None
            return {"ok": True, "bounce_track": track_name, "file_path": file_path}

        return self._with_undo(run)
"""#
}
