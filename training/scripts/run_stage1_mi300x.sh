#!/usr/bin/env bash
# Runs Stage 1 neural motor training on MI300X and exports ONNX + norm stats for Mac.
set -euo pipefail

source .venv/bin/activate

echo "=== 1. Building unified feature dataset ==="
python training/data/prepare_amass_humanml3d.py \
  --mixamo-dir datasets/mixamo_desktop \
  --humanml3d-dir datasets/humanml3d_smpl22 \
  --out-dir datasets/unified

echo "=== 2. Training MacMotorNet (BF16 on MI300X) ==="
python training/models/train_motor_rocm.py \
  --data-dir datasets/unified \
  --out-dir checkpoints/motor_stage1 \
  --epochs "${EPOCHS:-120}" \
  --samples-per-epoch "${SAMPLES_PER_EPOCH:-131072}" \
  --batch-size "${BATCH_SIZE:-1024}" \
  --d-model "${D_MODEL:-384}" \
  --n-layers "${N_LAYERS:-6}"

echo "=== 3. Exporting checkpoint for Mac ==="
python training/models/export_for_mac.py \
  --checkpoint checkpoints/motor_stage1/latest.pt \
  --norm-stats datasets/unified/norm_stats.npz \
  --out-dir checkpoints/mac_export

echo "[DONE] Pull checkpoints/mac_export/ back to your Mac and run export_for_mac.py (or load directly)!"
