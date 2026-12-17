#!/usr/bin/env bash
# One-command launcher for Embodied Mushroom (Phases 1 + 2 + 3 + 4):
#   Phase 1: Pretrained SMPL MuJoCo physics body (Meta Motivo S-1) streaming 60 Hz 408B binary UDP PoseFrames
#   Phase 2: Native Swift 6 Mushroom SceneKit overlay + 60 Hz cursor GazeController + 40-finger HandPoseController
#   Phase 3: Automatic blinking + 7-emotion FaceExpressionController + real-time TTS lip-sync
#   Phase 4: ConsciousnessCoordinator (Holo-3.1-4B grounding + read-only mac-pet memory + voice/lip-sync bridge)
#
# Usage:
#   ./start-embodied-mushroom.sh                       # Realistic human_v2 avatar + MuJoCo + Gaze + Hands + Face + Consciousness
#   ./start-embodied-mushroom.sh --avatar mushroom     # Switch back to anime Mushroom avatar
#   ./start-embodied-mushroom.sh --viewer              # Also open interactive MuJoCo 3D viewer (via mjpython)
#   ./start-embodied-mushroom.sh --demo-cycle          # Auto-cycle stand/walk/run/jump/shove/get-up
#   ./start-embodied-mushroom.sh --with-consciousness  # Also start Holo-3.1-4B + Voice server
#   ./start-embodied-mushroom.sh --check               # Preflight environment & build check only

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")" && pwd)"
VENV_PY="${VENV_PY:-$REPO_ROOT/.venv/bin/python}"
VENV_MJPY="${VENV_MJPY:-$REPO_ROOT/.venv/bin/mjpython}"
PHASE1_SCRIPT="$REPO_ROOT/training/physics/run_phase1_mujoco.py"
CONSCIOUSNESS_SCRIPT="$REPO_ROOT/start-consciousness.sh"

UDP_PORT="${MUJOCO_UDP_PORT:-19870}"
CONTROL_PORT="${MUJOCO_CONTROL_PORT:-19871}"
INITIAL_SKILL="${MUJOCO_SKILL:-stand}"
AVATAR="${MUSHROOM_AVATAR:-human}"
USE_VIEWER=0
DEMO_CYCLE=0
WITH_CONSCIOUSNESS=0
CHECK_ONLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --avatar)
      AVATAR="$2"
      shift 2
      ;;
    --viewer)
      USE_VIEWER=1
      shift
      ;;
    --demo-cycle)
      DEMO_CYCLE=1
      shift
      ;;
    --with-consciousness)
      WITH_CONSCIOUSNESS=1
      shift
      ;;
    --port)
      UDP_PORT="$2"
      shift 2
      ;;
    --control-port)
      CONTROL_PORT="$2"
      shift 2
      ;;
    --skill)
      INITIAL_SKILL="$2"
      shift 2
      ;;
    --check)
      CHECK_ONLY=1
      shift
      ;;
    -h|--help)
      sed -n '2,14p' "$0"
      exit 0
      ;;
    *)
      echo "[ERROR] Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

MUJOCO_RUNNER="$VENV_PY"
if [[ "$USE_VIEWER" -eq 1 ]]; then
  MUJOCO_RUNNER="$VENV_MJPY"
fi

if [[ ! -x "$MUJOCO_RUNNER" ]]; then
  echo "[ERROR] Missing MuJoCo Python runner at $MUJOCO_RUNNER" >&2
  exit 1
fi
if [[ ! -f "$PHASE1_SCRIPT" ]]; then
  echo "[ERROR] Missing Phase 1 script at $PHASE1_SCRIPT" >&2
  exit 1
fi

if [[ "$CHECK_ONLY" -eq 1 ]]; then
  echo "[CHECK] Python runner: $MUJOCO_RUNNER"
  "$VENV_PY" -c "import mujoco, torch; print(f'[CHECK OK] MuJoCo {mujoco.__version__}, PyTorch {torch.__version__}')"
  if [[ "$WITH_CONSCIOUSNESS" -eq 1 && -x "$CONSCIOUSNESS_SCRIPT" ]]; then
    "$CONSCIOUSNESS_SCRIPT" --check
  fi
  echo "[CHECK] Running headless MacCharacterApp --verify --mujoco --avatar human ..."
  (cd "$REPO_ROOT/macos" && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run -c release MacCharacterApp --verify --mujoco --avatar human)
  echo "[CHECK] Running headless MacCharacterApp --verify --mujoco --avatar mushroom ..."
  (cd "$REPO_ROOT/macos" && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run -c release MacCharacterApp --verify --mujoco --avatar mushroom)
  echo "[CHECK OK] Embodied Mushroom ready (avatar=${AVATAR}, UDP 127.0.0.1:${UDP_PORT}, control 127.0.0.1:${CONTROL_PORT})."
  exit 0
fi

MUJOCO_PID=""
CONSCIOUSNESS_PID=""

cleanup() {
  local rc=$?
  if [[ -n "$MUJOCO_PID" ]]; then
    echo "Stopping Phase 1 MuJoCo physics server ($MUJOCO_PID)..."
    kill "$MUJOCO_PID" 2>/dev/null || true
    wait "$MUJOCO_PID" 2>/dev/null || true
  fi
  if [[ -n "$CONSCIOUSNESS_PID" ]]; then
    echo "Stopping Phase 4 Consciousness server ($CONSCIOUSNESS_PID)..."
    kill "$CONSCIOUSNESS_PID" 2>/dev/null || true
    wait "$CONSCIOUSNESS_PID" 2>/dev/null || true
  fi
  exit "$rc"
}
trap cleanup EXIT INT TERM

if [[ "$WITH_CONSCIOUSNESS" -eq 1 && -x "$CONSCIOUSNESS_SCRIPT" ]]; then
  echo "=== Starting Phase 4 Consciousness Server (Holo-3.1-4B + Voice) ==="
  "$CONSCIOUSNESS_SCRIPT" >/tmp/mac_character_consciousness.log 2>&1 &
  CONSCIOUSNESS_PID=$!
fi

MUJOCO_ARGS=(
  "$PHASE1_SCRIPT"
  --stream-udp "127.0.0.1:${UDP_PORT}"
  --udp-format binary
  --control-udp "127.0.0.1:${CONTROL_PORT}"
  --skill "$INITIAL_SKILL"
)
if [[ "$USE_VIEWER" -eq 1 ]]; then
  MUJOCO_ARGS+=(--viewer)
fi
if [[ "$DEMO_CYCLE" -eq 1 ]]; then
  MUJOCO_ARGS+=(--demo-cycle)
fi

echo "=== Starting Phase 1 MuJoCo SMPL Body (60 Hz 408B binary UDP -> 127.0.0.1:${UDP_PORT}, ctrl -> 127.0.0.1:${CONTROL_PORT}) ==="
PYTHONUNBUFFERED=1 "$MUJOCO_RUNNER" "${MUJOCO_ARGS[@]}" >/tmp/mac_character_mujoco.log 2>&1 &
MUJOCO_PID=$!

# Give MuJoCo + Meta Motivo a moment to initialize and confirm it stays alive
for _ in $(seq 1 20); do
  if ! kill -0 "$MUJOCO_PID" 2>/dev/null; then
    echo "[ERROR] Phase 1 MuJoCo exited early. Log tail:" >&2
    tail -n 30 /tmp/mac_character_mujoco.log >&2 || true
    exit 1
  fi
  if grep -qE '^\[(STREAM|VIEWER)\]' /tmp/mac_character_mujoco.log 2>/dev/null; then
    echo "[OK] Phase 1 MuJoCo streaming live on udp://127.0.0.1:${UDP_PORT}"
    break
  fi
  sleep 0.5
done

echo "=== Launching Embodied Character (MacCharacterApp --mujoco --avatar ${AVATAR}) ==="
cd "$REPO_ROOT/macos"
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run -c release MacCharacterApp \
  --mujoco \
  --avatar "$AVATAR" \
  --mujoco-port "$UDP_PORT" \
  --mujoco-control-port "$CONTROL_PORT"
