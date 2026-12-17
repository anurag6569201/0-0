#!/usr/bin/env python3
"""Stage 1 Trainer for AMD Instinct MI300X (PyTorch ROCm, BF16).

Trains MaskedMimic-style MacMotorNet on unified SMPL-22 features + pelvis-local 3D joints
(HumanML3D/AMASS + Mixamo desktop clips), enabling:
  - Free-form text motion ("swim on the ground like you are in water")
  - Spatial window targets (jump to a window ledge, land, climb)
  - Sparse 3D joint inpainting (custom yoga, pointing at exact pixels, grabbing ledges)
"""

from __future__ import annotations

import argparse
import copy
import json
import random
from pathlib import Path
from typing import Dict, List

import numpy as np
import torch
from torch.utils.data import DataLoader, Dataset

from neural_motor import (
    MacMotorNet,
    MotorConfig,
    compute_flow_loss,
    sample_maskedmimic_constraints,
)

SURFACE_MODES = ["floor", "window_top", "window_edge_climb", "airborne_jump"]


def encode_texts_clip(captions: List[str], device: torch.device) -> Dict[str, np.ndarray]:
    unique = sorted(set(captions))
    try:
        import open_clip

        model, _, _ = open_clip.create_model_and_transforms("ViT-B-32", pretrained="openai", device=device)
        tokenizer = open_clip.get_tokenizer("ViT-B-32")
        model.eval()
        out: Dict[str, np.ndarray] = {}
        bs = 256
        with torch.no_grad():
            for i in range(0, len(unique), bs):
                batch = unique[i : i + bs]
                toks = tokenizer(batch).to(device)
                emb = model.encode_text(toks)
                emb = emb / (emb.norm(dim=-1, keepdim=True) + 1e-8)
                arr = emb.float().cpu().numpy()
                for txt, vec in zip(batch, arr):
                    out[txt] = vec.astype(np.float32)
        del model
        if device.type == "cuda":
            torch.cuda.empty_cache()
        print(f"[CLIP] Precomputed {len(out)} unique caption embeddings (ViT-B-32).")
        return out
    except ImportError:
        print("[WARN] open_clip not installed; using deterministic hash embeddings for smoke-testing.")
        out = {}
        for txt in unique:
            rng = np.random.default_rng(abs(hash(txt)) % (2**32))
            v = rng.standard_normal(512).astype(np.float32)
            v /= np.linalg.norm(v) + 1e-8
            out[txt] = v
        return out


class MotionWindowDataset(Dataset):
    def __init__(
        self,
        data_dir: Path,
        text_cache: Dict[str, np.ndarray],
        history_frames: int,
        pred_frames: int,
        samples_per_epoch: int,
    ):
        self.history_frames = history_frames
        self.pred_frames = pred_frames
        self.win_len = history_frames + pred_frames
        self.samples_per_epoch = samples_per_epoch

        stats = np.load(data_dir / "norm_stats.npz")
        self.mean = stats["mean"].astype(np.float32)
        self.std = np.maximum(stats["std"].astype(np.float32), 1e-4)

        self.clips = []
        self.weights = []
        for line in (data_dir / "manifest.jsonl").read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            row = json.loads(line)
            arr = np.load(data_dir / row["feat_rel"]).astype(np.float32)
            jloc = np.load(data_dir / row["joints_local_rel"]).astype(np.float32)
            if arr.shape[0] < self.win_len + 2:
                continue
            norm_arr = (arr - self.mean) / self.std
            mode_idx = SURFACE_MODES.index(row.get("surface_mode", "floor")) if row.get("surface_mode") in SURFACE_MODES else 0
            caps = row.get("captions") or ["a person moves naturally"]
            embs = [text_cache[c] for c in caps if c in text_cache]
            if not embs:
                embs = [next(iter(text_cache.values()))]
            self.clips.append({
                "raw": arr,
                "norm": norm_arr,
                "jloc": jloc,
                "embs": embs,
                "mode_idx": mode_idx,
            })
            self.weights.append(float(row.get("sample_weight", 1)) * max(1.0, arr.shape[0] / 60.0))

        w = np.array(self.weights, dtype=np.float64)
        self.probs = w / w.sum()

    def __len__(self) -> int:
        return self.samples_per_epoch

    def __getitem__(self, idx: int):
        clip_idx = int(np.random.choice(len(self.clips), p=self.probs))
        clip = self.clips[clip_idx]
        norm = clip["norm"]
        raw = clip["raw"]
        jloc = clip["jloc"]
        T = norm.shape[0]

        t0 = random.randint(0, T - self.win_len)
        t_hist_end = t0 + self.history_frames
        t_fut_end = t0 + self.win_len

        history = norm[t0:t_hist_end]
        future = norm[t_hist_end:t_fut_end]
        fut_jloc = jloc[t_hist_end:t_fut_end]
        text_emb = random.choice(clip["embs"])

        horizon = min(T, t_hist_end + 30)
        dx = float(raw[t_hist_end:horizon, 0].sum())
        dz = float(raw[t_hist_end:horizon, 1].sum())
        dy = float(raw[horizon - 1, 2] - raw[t_hist_end - 1, 2])
        dist = float(np.sqrt(dx * dx + dy * dy + dz * dz))
        mode_oh = np.zeros(4, dtype=np.float32)
        mode_oh[clip["mode_idx"]] = 1.0
        goal_vec = np.concatenate([np.array([dx, dy, dz, dist], dtype=np.float32), mode_oh])

        return (
            torch.from_numpy(history),
            torch.from_numpy(future),
            torch.from_numpy(fut_jloc),
            torch.from_numpy(text_emb),
            torch.from_numpy(goal_vec),
        )


def pick_device() -> torch.device:
    if torch.cuda.is_available():
        return torch.device("cuda")
    if hasattr(torch.backends, "mps") and torch.backends.mps.is_available():
        return torch.device("mps")
    return torch.device("cpu")


def main() -> None:
    parser = argparse.ArgumentParser(description="Train MaskedMimic MacMotorNet on AMD MI300X (ROCm).")
    parser.add_argument("--data-dir", type=Path, default=Path("datasets/unified"))
    parser.add_argument("--out-dir", type=Path, default=Path("checkpoints/motor_stage1"))
    parser.add_argument("--epochs", type=int, default=80)
    parser.add_argument("--samples-per-epoch", type=int, default=65536)
    parser.add_argument("--batch-size", type=int, default=512)
    parser.add_argument("--lr", type=float, default=3e-4)
    parser.add_argument("--d-model", type=int, default=384)
    parser.add_argument("--n-layers", type=int, default=6)
    parser.add_argument("--resume", type=Path, default=None)
    args = parser.parse_args()

    device = pick_device()
    print(f"[DEVICE] Using {device} ({torch.cuda.get_device_name(0) if device.type == 'cuda' else device.type})")

    all_captions = []
    for line in (args.data_dir / "manifest.jsonl").read_text(encoding="utf-8").splitlines():
        if line.strip():
            all_captions.extend(json.loads(line).get("captions", []))
    text_cache = encode_texts_clip(all_captions, device)

    cfg = MotorConfig(d_model=args.d_model, n_layers=args.n_layers)
    model = MacMotorNet(cfg).to(device)
    if args.resume and args.resume.exists():
        ckpt = torch.load(args.resume, map_location=device)
        model.load_state_dict(ckpt["ema_state_dict"] if "ema_state_dict" in ckpt else ckpt["model_state_dict"])
        print(f"[RESUME] Loaded weights from {args.resume}")

    ema_model = copy.deepcopy(model).eval()
    n_params = sum(p.numel() for p in model.parameters()) / 1e6
    print(f"[MODEL] MaskedMimic MacMotorNet initialized: {n_params:.2f}M parameters")

    dataset = MotionWindowDataset(
        args.data_dir, text_cache, cfg.history_frames, cfg.pred_frames, args.samples_per_epoch
    )
    loader = DataLoader(dataset, batch_size=args.batch_size, shuffle=True, num_workers=4, pin_memory=(device.type == "cuda"))

    opt = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=1e-2)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs, eta_min=1e-5)

    args.out_dir.mkdir(parents=True, exist_ok=True)
    (args.out_dir / "motor_config.json").write_text(json.dumps(cfg.to_dict(), indent=2) + "\n", encoding="utf-8")

    use_bf16 = device.type == "cuda"
    ema_decay = 0.995

    for epoch in range(1, args.epochs + 1):
        model.train()
        running = {"total": 0.0, "flow": 0.0, "vel": 0.0, "boundary": 0.0}
        steps = 0

        for history, future, fut_jloc, text_emb, goal_vec in loader:
            history = history.to(device, non_blocking=True)
            future = future.to(device, non_blocking=True)
            fut_jloc = fut_jloc.to(device, non_blocking=True)
            text_emb = text_emb.to(device, non_blocking=True)
            goal_vec = goal_vec.to(device, non_blocking=True)

            joint_targets, joint_mask = sample_maskedmimic_constraints(fut_jloc)

            opt.zero_grad(set_to_none=True)
            with torch.amp.autocast(device_type=device.type, dtype=torch.bfloat16, enabled=use_bf16):
                loss, m = compute_flow_loss(
                    model, history, future, text_emb, goal_vec, joint_targets, joint_mask
                )
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            opt.step()

            with torch.no_grad():
                for p_ema, p in zip(ema_model.parameters(), model.parameters()):
                    p_ema.mul_(ema_decay).add_(p, alpha=1.0 - ema_decay)

            for k in running:
                running[k] += m[k]
            steps += 1

        sched.step()
        avg = {k: v / max(1, steps) for k, v in running.items()}
        print(
            f"[Epoch {epoch:03d}/{args.epochs:03d}] "
            f"loss={avg['total']:.4f} flow={avg['flow']:.4f} vel={avg['vel']:.4f} "
            f"boundary={avg['boundary']:.4f} lr={sched.get_last_lr()[0]:.2e}"
        )

        if epoch % 10 == 0 or epoch == args.epochs:
            payload = {
                "epoch": epoch,
                "config": cfg.to_dict(),
                "model_state_dict": model.state_dict(),
                "ema_state_dict": ema_model.state_dict(),
            }
            torch.save(payload, args.out_dir / f"motor_ep{epoch:03d}.pt")
            torch.save(payload, args.out_dir / "latest.pt")

    print(f"[DONE] Saved final MaskedMimic checkpoint to {args.out_dir / 'latest.pt'}")


if __name__ == "__main__":
    main()
