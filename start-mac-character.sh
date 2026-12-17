#!/usr/bin/env bash
# Launches Mushroom's local 4-bit MLX Kinematic Motion-LLM server (localhost:8081, ~438 MB RAM, ~255 tok/s)
# + the native Swift macOS transparent 3D overlay (CoreML FP16 5-Part RVQ-VAE Decoder, 9 MB).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")" && pwd)"
MLX_PY="${MLX_PY:-$HOME/.macpet/mlx_env/bin/python}"
MODEL_DIR="$REPO_ROOT/macos/Resources/Models/MotionLLM-4bit"
PORT="${MOTION_LLM_PORT:-8081}"

if [ ! -d "$MODEL_DIR" ]; then
  echo "[ERROR] Missing $MODEL_DIR"
  exit 1
fi

echo "=== Starting Kinematic Motion-LLM Server (port $PORT, ~438 MB RAM) ==="
"$MLX_PY" -m mlx_lm server \
  --model "$MODEL_DIR" \
  --host 127.0.0.1 \
  --port "$PORT" \
  --temp 0.88 \
  --top-p 0.92 \
  >/tmp/mac_character_llm.log 2>&1 &
LLM_PID=$!

cleanup() {
  echo "Stopping Kinematic Motion-LLM server ($LLM_PID)..."
  kill "$LLM_PID" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

for _ in $(seq 1 30); do
  if curl -s "http://127.0.0.1:${PORT}/v1/models" >/dev/null 2>&1; then
    echo "[OK] Kinematic Motion-LLM ready on http://127.0.0.1:${PORT}"
    break
  fi
  sleep 0.5
done

echo "=== Launching MacCharacterApp (22-joint SMPL→Mixamo, zero .dae clips) ==="
cd "$REPO_ROOT/macos"
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run -c release MacCharacterApp
