let renderScript = #"""
#!/bin/bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"

RUNTIME="${FRIDAY_MANIM_RUNTIME:-$HOME/.friday-manim}"
PYTHON="$RUNTIME/.venv/bin/python"
CMD="${1:-check}"

CHILD_PID=""
WORK_DIR=""
cleanup() {
    if [ -n "$CHILD_PID" ] && kill -0 "$CHILD_PID" 2>/dev/null; then
        kill -TERM "$CHILD_PID" 2>/dev/null || true
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            kill -0 "$CHILD_PID" 2>/dev/null || break
            sleep 0.1
        done
        kill -KILL "$CHILD_PID" 2>/dev/null || true
        wait "$CHILD_PID" 2>/dev/null || true
    fi
    if [ -n "$WORK_DIR" ]; then rm -rf "$WORK_DIR"; fi
}
trap cleanup EXIT
trap 'exit 143' TERM INT

run_child() {
    local status=0
    "$@" &
    CHILD_PID=$!
    wait "$CHILD_PID" || status=$?
    CHILD_PID=""
    return "$status"
}

has_cmd() {
    command -v "$1" >/dev/null 2>&1
}

check_deps() {
    local missing=()
    has_cmd uv || missing+=("uv")
    has_cmd ffmpeg || missing+=("ffmpeg")
    if [ "${#missing[@]}" -gt 0 ]; then
        echo "Missing required tools: ${missing[*]}. Install with: brew install ${missing[*]}" >&2
        return 1
    fi
    return 0
}

write_prelude() {
    local target="$1/friday_manim.py"
    cat > "$target" <<'PYEOF'
import os
import tempfile
import typst
from manimlib import *

Create = ShowCreation


def _compile_typst_svg(src: str, color=WHITE, height=None):
    svg_bytes = typst.compile(src.encode("utf-8"), format="svg")
    fd, path = tempfile.mkstemp(suffix=".svg")
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(svg_bytes)
        mob = SVGMobject(path)
        mob.set_color(color)
        if height is not None:
            mob.set_height(height)
        return mob
    finally:
        try:
            os.unlink(path)
        except OSError:
            pass


def MathTypst(expr: str, font_size: float = 52, color=WHITE, height=None, **kwargs):
    pt = max(12.0, float(font_size) * 0.58)
    src = f"#set page(width: auto, height: auto, margin: 4pt, fill: none)\n#set text(fill: white, size: {pt}pt)\n$ {expr} $"
    target_h = height if height is not None else max(0.32, float(font_size) / 88.0)
    return _compile_typst_svg(src, color=color, height=target_h)


def Typst(markup: str, font_size: float = 44, color=WHITE, height=None, **kwargs):
    pt = max(12.0, float(font_size) * 0.58)
    src = f"#set page(width: auto, height: auto, margin: 4pt, fill: none)\n#set text(fill: white, size: {pt}pt)\n{markup}"
    target_h = height if height is not None else max(0.30, float(font_size) / 96.0)
    return _compile_typst_svg(src, color=color, height=target_h)
PYEOF
}

case "$CMD" in
    check)
        if [ -x "$PYTHON" ] && "$PYTHON" -W ignore -c "import manimlib, typst" >/dev/null 2>&1 && has_cmd ffmpeg; then
            VERSION=$("$PYTHON" -W ignore -c "import importlib.metadata; print(importlib.metadata.version('manimgl'))" 2>/dev/null || echo "gl")
            echo "ready:gl-$VERSION"
            exit 0
        fi
        check_deps || exit 2
        echo "missing"
        exit 1
        ;;

    setup)
        check_deps
        mkdir -p "$RUNTIME"
        if [ ! -x "$PYTHON" ]; then
            run_child uv venv --python 3.12 "$RUNTIME/.venv"
        fi
        run_child uv pip install --python "$PYTHON" manimgl typst "setuptools<81"
        VERSION=$("$PYTHON" -W ignore -c "import manimlib, typst, importlib.metadata; print(importlib.metadata.version('manimgl'))")
        echo "ready:gl-$VERSION"
        ;;

    render)
        SCENE_PY="${2:?scene.py path required}"
        SCENE_CLASS="${3:?Scene class name required}"
        OUT_MOV="${4:?output .mov path required}"
        QUALITY="${5:-m}"

        if [ ! -x "$PYTHON" ]; then
            echo "ManimGL runtime is not installed in $RUNTIME. Retry the Animations extension to install it." >&2
            exit 10
        fi
        has_cmd ffmpeg || { echo "ffmpeg is required: brew install ffmpeg" >&2; exit 11; }

        WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/friday-manim.XXXXXX")
        write_prelude "$WORK_DIR"
        WRAPPED_PY="$WORK_DIR/scene_run.py"
        {
            echo "from manimlib import *"
            echo "from friday_manim import *"
            sed -e 's/^from manim import \*/from manimlib import */' "$SCENE_PY"
        } > "$WRAPPED_PY"

        case "$QUALITY" in
            l) QFLAG="-l" ;;
            h) QFLAG="--hd" ;;
            *) QFLAG="-m" ;;
        esac

        mkdir -p "$WORK_DIR/out"
        PYTHONPATH="$WORK_DIR:${PYTHONPATH:-}" run_child "$PYTHON" -W ignore -m manimlib \
            "$WRAPPED_PY" "$SCENE_CLASS" -w -t "$QFLAG" --video_dir "$WORK_DIR/out"
        RAW_MOV=$(find "$WORK_DIR/out" -type f -name "*.mov" | head -n 1 || true)
        if [ -z "$RAW_MOV" ] || [ ! -f "$RAW_MOV" ]; then
            echo "ManimGL finished but produced no transparent .mov for scene $SCENE_CLASS" >&2
            exit 12
        fi

        mkdir -p "$(dirname "$OUT_MOV")"
        if ! run_child ffmpeg -y -v error -i "$RAW_MOV" \
            -c:v hevc_videotoolbox -alpha_quality 0.80 -vtag hvc1 -pix_fmt bgra \
            "$OUT_MOV" 2>/dev/null; then
            cp "$RAW_MOV" "$OUT_MOV"
        fi

        DURATION=$(ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 "$OUT_MOV" 2>/dev/null || echo "0")
        echo "rendered:${DURATION}:${OUT_MOV}"
        ;;

    *)
        echo "Usage: $0 {check|setup|render <scene.py> <SceneClass> <output.mov> [l|m|h]}" >&2
        exit 2
        ;;
esac
"""#
