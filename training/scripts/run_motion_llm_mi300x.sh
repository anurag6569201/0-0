#!/usr/bin/env bash
# End-to-end MI300X ROCm pipeline for our Body-Part Kinematic Motion-LLM:
#   1. Build unified 151-dim SMPL-22 features (Mixamo desktop + HumanML3D/Motion-X)
#   2. Train 5-Part Body RVQ-VAE Tokenizer -> tokenize all clips + export Mac decoder
#   3. Fine-tune 0.8B Kinematic Motion-LLM with 4-task compositional curriculum
set -euo pipefail

source .venv/bin/activate

BASE_MODEL="${BASE_MODEL:-Qwen/Qwen3-0.6B}"
VQ_EPOCHS="${VQ_EPOCHS:-60}"
LLM_EPOCHS="${LLM_EPOCHS:-3}"

echo "=== Step 1/3: Building unified SMPL-22 dataset ==="
python training/data/prepare_amass_humanml3d.py \
  --mixamo-dir datasets/mixamo_desktop \
  --humanml3d-dir datasets/humanml3d_smpl22 \
  --out-dir datasets/unified

echo "=== Step 2/3: Training 5-Part Body RVQ-VAE Tokenizer ==="
python training/models/part_rvq_vae.py \
  --data-dir datasets/unified \
  --out-dir checkpoints/part_rvq_vae \
  --epochs "$VQ_EPOCHS" \
  --batch-size "${VQ_BATCH_SIZE:-512}" \
  --samples-per-epoch "${VQ_SAMPLES:-65536}"

echo "=== Step 3/3: Fine-tuning Kinematic Motion-LLM ($BASE_MODEL) ==="
python training/models/train_motion_llm_rocm.py \
  --base-model "$BASE_MODEL" \
  --corpus checkpoints/part_rvq_vae/tokenized_corpus.jsonl \
  --out-dir checkpoints/motion_llm \
  --epochs "$LLM_EPOCHS" \
  --batch-size "${LLM_BATCH_SIZE:-32}" \
  --samples-per-epoch "${LLM_SAMPLES:-60000}"

echo "=== DONE! Pull these two lightweight folders back to your M5 Mac: ==="
echo "  1. checkpoints/part_rvq_vae/mac_export/  (~6 MB RVQ-VAE decoder + meta)"
echo "  2. checkpoints/motion_llm/merged_hf/     (quantize to ~550 MB 4-bit MLX on Mac)"
