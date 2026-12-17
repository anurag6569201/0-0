#!/usr/bin/env bash
# Launches Mushroom's Phase 4 Local Consciousness Server (Holo-3.1-4B-4bit Vision Grounding + Voice)
# tuned for 16 GB Apple Silicon (M5) unified memory.
#
# Modes:
#   --mode unified    (default when ~/.macpet/local_voice_server.py exists)
#                     Runs Holo-3.1-4B-4bit + /v1/ground + lazy-unloaded Parakeet STT + Chatterbox TTS
#                     in ONE Metal-serialized process with MACPET_DUAL_MODEL=0 (~3.2 GB active VLM,
#                     384 MB Metal cache cap, 8-bit KV cache, auto idle unload for voice models).
#   --mode holo-only  Runs `mlx_vlm.server` directly serving `mlx-community/Holo-3.1-4B-4bit`
#                     with strict 16 GB RAM caps (--kv-bits 8, --vision-cache-size 2, --max-num-seqs 1).
#   --check           Preflight check: verifies Python venv, mlx_vlm, HF cache, and prints launch config.
#   --smoke-test      Runs a live in-process multimodal JSON inference test against cached Holo-3.1-4B-4bit
#                     (with enable_thinking=False) and prints actual JSON output, latency, and Metal RAM.

set -euo pipefail

MLX_PY="${MLX_PY:-$HOME/.macpet/mlx_env/bin/python}"
MODEL="${HOLO_MODEL:-mlx-community/Holo-3.1-4B-4bit}"
HOST="${HOLO_HOST:-127.0.0.1}"
UNIFIED_SERVER="${MACPET_VOICE_SERVER:-$HOME/.macpet/local_voice_server.py}"
MODE=""
PORT=""
CHECK_ONLY=0
SMOKE_TEST=0
DUAL_MODEL="${MACPET_DUAL_MODEL:-0}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      MODE="${2:-}"
      shift 2
      ;;
    --port)
      PORT="${2:-}"
      shift 2
      ;;
    --host)
      HOST="${2:-}"
      shift 2
      ;;
    --model)
      MODEL="${2:-}"
      shift 2
      ;;
    --dual-model)
      DUAL_MODEL="1"
      shift
      ;;
    --check)
      CHECK_ONLY=1
      shift
      ;;
    --smoke-test)
      SMOKE_TEST=1
      shift
      ;;
    -h|--help)
      sed -n '2,16p' "$0"
      exit 0
      ;;
    *)
      echo "[ERROR] Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [[ -z "$MODE" ]]; then
  if [[ -f "$UNIFIED_SERVER" ]]; then
    MODE="unified"
  else
    MODE="holo-only"
  fi
fi

if [[ -z "$PORT" ]]; then
  if [[ "$MODE" == "unified" ]]; then
    PORT="${MACPET_MLX_PORT:-18432}"
  else
    PORT="${HOLO_PORT:-8080}"
  fi
fi

if [[ ! -x "$MLX_PY" ]]; then
  echo "[ERROR] MLX Python interpreter not found at: $MLX_PY" >&2
  echo "        Set MLX_PY=/path/to/python with mlx-vlm installed." >&2
  exit 1
fi

# Verify mlx_vlm is importable
if ! "$MLX_PY" -c "import mlx_vlm" >/dev/null 2>&1; then
  echo "[ERROR] mlx_vlm is not installed in $MLX_PY" >&2
  exit 1
fi

HF_CACHE_DIR="${HF_HOME:-$HOME/.cache/huggingface}/hub"
MODEL_CACHE_SLUG="models--${MODEL//\//--}"
MODEL_CACHE_PATH="$HF_CACHE_DIR/$MODEL_CACHE_SLUG"
if [[ -d "$MODEL_CACHE_PATH" ]]; then
  CACHE_STATUS="cached ($MODEL_CACHE_PATH)"
else
  CACHE_STATUS="not yet in $MODEL_CACHE_PATH (will download on first load)"
fi

echo "=== Mushroom Phase 4 Consciousness Server (16 GB Apple Silicon Tuned) ==="
echo "  Mode         : $MODE"
echo "  Model        : $MODEL [$CACHE_STATUS]"
echo "  Endpoint     : http://${HOST}:${PORT}"
echo "  Python       : $MLX_PY"
echo "  RAM Guards   : KV_BITS=8, METAL_CACHE<=384MB, VISION_CACHE=2, MAX_NUM_SEQS=1, DUAL_MODEL=${DUAL_MODEL}"

if [[ "$CHECK_ONLY" -eq 1 ]]; then
  if [[ "$MODE" == "unified" ]]; then
    echo "  Server Script: $UNIFIED_SERVER"
    echo "[CHECK OK] Ready to run unified Holo-3.1-4B + Parakeet STT + Chatterbox TTS server."
  else
    echo "[CHECK OK] Ready to run standalone mlx_vlm.server for $MODEL."
  fi
  exit 0
fi

if [[ "$SMOKE_TEST" -eq 1 ]]; then
  echo "=== Running Live Holo-3.1-4B-4bit Multimodal JSON Smoke Test ==="
  exec "$MLX_PY" - "$MODEL" <<'PY'
import json, resource, sys, time
from PIL import Image, ImageDraw
import mlx.core as mx
from mlx_vlm import generate as vlm_generate, load as vlm_load

model_id = sys.argv[1]
mx.set_cache_limit(384 * 1024 * 1024)
t0 = time.time()
model, processor = vlm_load(model_id)
load_s = time.time() - t0

img = Image.new("RGB", (1024, 640), (24, 28, 38))
d = ImageDraw.Draw(img)
d.rectangle([540, 60, 980, 560], fill=(245, 247, 250), outline=(80, 140, 255), width=4)
d.rectangle([540, 60, 980, 105], fill=(45, 52, 68))
d.text((565, 75), "Chrome - GitHub mac-character", fill=(255, 255, 255))
d.text((575, 165), "mac-character: Embodied Mushroom AI", fill=(20, 30, 60))

sys_prompt = (
    "You are Mushroom, a living 3D physical character on macOS. "
    "Respond ONLY with a single valid JSON object (no markdown fences) with keys: "
    "thought, reply, emotion (neutral|happy|curious|surprised|sleepy|focused|proud), "
    "left_hand, right_hand (relaxed|point|grabLedge|wave|fist|peace|openPalm), "
    "beats (array of 1-3 objects with motion_prompt, surface_mode, mujoco_skill "
    "[stand|walk|jog|run|jump|crouch|sit|wave|stretch|balance_one_leg|yoga|point_right|getup], "
    "target_norm_xy [x,y] integers 0..1000 or null, duration_sec, face_user)."
)
user_prompt = (
    "User request: walk over to my browser, sit down, and tell me what I'm looking at\n\n"
    "Open desktop windows:\n- Google Chrome @ [760, 310]\n\n"
    "Personal memory:\n[fact] user:name: Anurag builds mac-character on an M5 MacBook."
)
msgs = [
    {"role": "system", "content": sys_prompt},
    {"role": "user", "content": [{"type": "image"}, {"type": "text", "text": user_prompt}]},
]
prompt = processor.apply_chat_template(msgs, tokenize=False, add_generation_prompt=True, enable_thinking=False)
t1 = time.time()
res = vlm_generate(model, processor, prompt, image=[img], max_tokens=320, temperature=0.1, verbose=False)
gen_s = time.time() - t1
raw = (res.text if hasattr(res, "text") else str(res)).strip()
if "</think>" in raw:
    raw = raw.split("</think>", 1)[1].strip()
raw = raw.replace("```json", "").replace("```", "").strip()
obj, _ = json.JSONDecoder().raw_decode(raw[raw.index("{"):])
active_mb = mx.get_active_memory() / (1024 * 1024)
cache_mb = mx.get_cache_memory() / (1024 * 1024)
rss_mb = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / (1024 * 1024)
print(f"[SMOKE OK] load={load_s:.2f}s gen={gen_s:.2f}s metal={active_mb:.0f}+{cache_mb:.0f}MB rss={rss_mb:.0f}MB")
print(json.dumps(obj, indent=2))
PY
fi

# Strict 16 GB Apple Silicon unified-memory hygiene environment variables
export MACPET_DUAL_MODEL="$DUAL_MODEL"
export MACPET_GROUNDER_MODEL="$MODEL"
export MACPET_MLX_MODEL="$MODEL"
export MACPET_HOST="$HOST"
export MACPET_MLX_PORT="$PORT"
export MACPET_METAL_CACHE_LIMIT_MB="${MACPET_METAL_CACHE_LIMIT_MB:-384}"
export MACPET_METAL_TRIM_MB="${MACPET_METAL_TRIM_MB:-4600}"
export MACPET_KV_BITS="${MACPET_KV_BITS:-8}"
export MACPET_APC_MAX_GB="${MACPET_APC_MAX_GB:-0.65}"
export MACPET_APC_RESERVE_GB="${MACPET_APC_RESERVE_GB:-1.5}"
export MACPET_VOICE_IDLE_UNLOAD_SEC="${MACPET_VOICE_IDLE_UNLOAD_SEC:-90}"
export MACPET_VLM_IDLE_UNLOAD_SEC="${MACPET_VLM_IDLE_UNLOAD_SEC:-180}"
export MLX_VLM_MAX_NUM_SEQS="1"

if [[ "$MODE" == "unified" ]]; then
  if [[ ! -f "$UNIFIED_SERVER" ]]; then
    echo "[ERROR] Unified server script not found at: $UNIFIED_SERVER" >&2
    exit 1
  fi
  echo "  Routes       : /health, /v1/chat/completions, /v1/ground, /v1/stt, /v1/tts"
  exec "$MLX_PY" "$UNIFIED_SERVER"
elif [[ "$MODE" == "holo-only" ]]; then
  echo "  Routes       : /health, /v1/models, /v1/chat/completions"
  exec "$MLX_PY" -m mlx_vlm.server \
    --model "$MODEL" \
    --host "$HOST" \
    --port "$PORT" \
    --kv-bits 8 \
    --vision-cache-size 2 \
    --max-num-seqs 1 \
    --max-pixels 1003520 \
    --prefill-step-size 512 \
    --max-tokens 512 \
    --log-level INFO
else
  echo "[ERROR] Unsupported --mode '$MODE' (use 'unified' or 'holo-only')." >&2
  exit 2
fi
