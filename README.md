# Mac Character

An end-to-end **Body-Part Kinematic Motion-LLM** embodied 3D desktop character for Apple Silicon macOS — replacing `mac-pet`'s 129 stitched `.dae` animation clips with a neural kinematic brain that composes arbitrary human movements from natural language.

---

## Locked Architecture (AMD MI300X Training → 16 GB M5 Mac Runtime)

1. **Eyes + UI Grounding (`Holo3.1-4B`, on-demand):** Sees live macOS screenshots, locates UI elements in `[0, 1000]` coordinates, and dispatches multi-beat plans via native function calling ([HoloVisionPlanner.swift](macos/Sources/MacCharacterCore/HoloVisionPlanner.swift)).
2. **60 Hz Window Anchor (`WindowWorldModel`):** Locks Holo3.1 targets onto live `CGWindowID` frames so dragging a window updates the 3D goal at 60 FPS without re-running the 4B VLM.
3. **5-Part Body RVQ-VAE Kinematic Tokenizer ([part_rvq_vae.py](training/models/part_rvq_vae.py)):**
   - Partitions Mushroom's 22 SMPL joints (151 features) into **5 disjoint body-part codebooks** (`Torso`, `L-Arm`, `R-Arm`, `L-Leg`, `R-Leg`, 256 codes each) at 7.5 Hz (`37.5 tokens/sec` real-time).
   - Coupled full-body decoder exports to **CoreML FP16 (`~6 MB`, `<0.5 ms`)** for smooth 30 FPS reconstruction on M5.
4. **0.8B Kinematic Motion-LLM ([train_motion_llm_rocm.py](training/models/train_motion_llm_rocm.py)):**
   - Fine-tuned from a pretrained `0.8B` LLM on AMD MI300X (ROCm BF16) with a **4-task compositional curriculum** (Text→Kinematics, synthetic Upper+Lower limb mixing, smooth transitions, Kinematics→Text).
   - Quantizes to **~550 MB 4-bit MLX** running at **150–250 tok/s** on a 16 GB M5 Mac (**5× faster than real-time**) via [MotionLLMBackend.swift](macos/Sources/MacCharacterCore/MotionLLMBackend.swift).
5. **Zero-Clip SceneKit Renderer ([CharacterRuntime.swift](macos/Sources/MacCharacterCore/CharacterRuntime.swift)):**
   - Drives Mushroom's 22 `mixamorig_*` bones directly via exact `SMPL-22 ↔ Mixamo` quaternion retargeting ([skeleton_contract.json](shared/skeleton_contract.json), `0.000003°` round-trip error).

---

## Quick Verification on Mac

```bash
cd macos
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run MacCharacterApp --verify
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run MacCharacterApp
```

---

## One-Command Training on AMD Instinct MI300X (ROCm)

After syncing this repo (and optionally placing **HumanML3D / Motion-X** in `datasets/humanml3d_smpl22/`) to your MI300X VM:

```bash
./training/scripts/setup_mi300x_rocm.sh
BASE_MODEL="Qwen/Qwen3-0.6B" ./training/scripts/run_motion_llm_mi300x.sh
# (Or set BASE_MODEL="Hcompany/Holo3.1-0.8B" / "Qwen/Qwen3.5-0.8B")
```

Then pull `checkpoints/part_rvq_vae/mac_export/` (~6 MB) + `checkpoints/motion_llm/merged_hf/` to your M5 Mac and quantize to 4-bit MLX:

```bash
mlx_lm.convert \
  --hf-path checkpoints/motion_llm/merged_hf \
  --mlx-path macos/Resources/Models/MotionLLM-4bit \
  -q --q-bits 4
```
# 0-0
