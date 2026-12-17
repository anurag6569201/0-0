#!/usr/bin/env bash
# One-command bootstrap for AMD Instinct MI300X (Ubuntu + ROCm 6.x)
set -euo pipefail

echo "=== Checking AMD MI300X / ROCm environment ==="
if command -v rocm-smi >/dev/null 2>&1; then
  rocm-smi --showproductname --showmeminfo vram || true
else
  echo "[WARN] rocm-smi not found; ensure you are on a ROCm-enabled VM."
fi

if ! command -v uv >/dev/null 2>&1; then
  curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="$HOME/.local/bin:$PATH"
fi

uv venv --python 3.12 .venv
source .venv/bin/activate

echo "=== Installing PyTorch (ROCm) + Kinematic Motion-LLM deps ==="
uv pip install --index-url https://download.pytorch.org/whl/rocm6.2 torch torchvision
uv pip install numpy scipy tqdm einops pyyaml safetensors onnx \
  transformers accelerate peft datasets sentencepiece huggingface_hub open-clip-torch

echo "=== Verifying PyTorch HIP/ROCm visibility ==="
python -c "import torch; print('torch:', torch.__version__, 'cuda/hip:', torch.cuda.is_available(), torch.cuda.get_device_name(0) if torch.cuda.is_available() else 'none')"

echo "[DONE] MI300X environment ready for 5-Part RVQ-VAE + Kinematic Motion-LLM training."
