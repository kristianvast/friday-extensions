let runtimeScript = #"""
set -euo pipefail
exec 3>&1 >>"$LOG" 2>&1
PARENT=$PPID
alive() { kill -0 "$PARENT" 2>/dev/null; }
cleanup() {
    local jobs
    jobs=$(jobs -pr)
    if [ -n "$jobs" ]; then kill $jobs 2>/dev/null || true; fi
    wait || true
}
trap cleanup EXIT
trap 'exit 0' TERM INT
run() {
    "$@" 3>&- &
    local child=$!
    while kill -0 "$child" 2>/dev/null; do alive || exit 0; sleep 1; done
    wait "$child"
}
PYTHON="$RUNTIME/.venv/bin/python"
mkdir -p "$RUNTIME"
if [ ! -x "$PYTHON" ]; then
    command -v uv >/dev/null || { echo 'uv is required: brew install uv' >&2; exit 1; }
    run uv venv --python 3.12 "$RUNTIME/.venv"
fi
if ! "$PYTHON" -c 'import mlx_lm, mlx_vlm' 3>&-; then run uv pip install --python "$PYTHON" mlx-lm mlx-vlm; fi
HF_HUB_DISABLE_XET=1 run "$PYTHON" -c 'import sys; from huggingface_hub import snapshot_download; [snapshot_download(m) for m in sys.argv[1:]]' "$MODEL" "$VISION_MODEL"
"$PYTHON" -m mlx_lm.server --model "$MODEL" --host 127.0.0.1 --port "$PORT" --prompt-cache-size 32 --prefill-step-size 2048 3>&- &
text=$!
"$PYTHON" -m mlx_vlm.server --model "$VISION_MODEL" --host 127.0.0.1 --port "$VISION_PORT" --prefill-step-size 2048 3>&- &
vision=$!
check() { alive || exit 0; kill -0 "$text" && kill -0 "$vision" || exit 1; }
echo warming >&3
for pair in "$PORT:$MODEL" "$VISION_PORT:$VISION_MODEL"; do
    deadline=$((SECONDS+600))
    until curl --noproxy '*' -fsS --max-time 2 "http://127.0.0.1:${pair%%:*}/v1/models" >/dev/null; do
        check; [ "$SECONDS" -lt "$deadline" ] || exit 1; sleep 2
    done
    run curl --noproxy '*' -fsS --max-time 180 -H 'Content-Type: application/json' --data "{\"model\":\"${pair#*:}\",\"messages\":[{\"role\":\"user\",\"content\":\"Hi\"}],\"max_tokens\":1}" "http://127.0.0.1:${pair%%:*}/v1/chat/completions"
done
check
echo ready >&3
while alive; do check; sleep 1; done
"""#
