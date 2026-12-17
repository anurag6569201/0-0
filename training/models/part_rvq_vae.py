#!/usr/bin/env python3
"""5-Part Body-Aware VQ-VAE Kinematic Tokenizer (PartRVQVAE).

Partitions the canonical 151-dim SMPL-22 motion state into 5 disjoint body parts
(exact 1:1 bijection — 22/22 joints, 151/151 features, zero overlap):
  - torso     (43 dims): root motion (7) + pelvis, spine1, spine2, spine3, neck, head (6x6D)
  - left_arm  (26 dims): left_collar, left_shoulder, left_elbow, left_wrist (4x6D) + wrist h/v (2)
  - right_arm (26 dims): right_collar, right_shoulder, right_elbow, right_wrist (4x6D) + wrist h/v (2)
  - left_leg  (28 dims): left_hip, left_knee, left_ankle, left_foot (4x6D) + contact (2) + h/v (2)
  - right_leg (28 dims): right_hip, right_knee, right_ankle, right_foot (4x6D) + contact (2) + h/v (2)

Why 5 independent part encoders + 1 coupled full-body decoder:
  - Each 0.133s step (30 FPS / stride 4 = 7.5 Hz) becomes 5 discrete LLM tokens:
      <T_xxx> <LA_xxx> <RA_xxx> <LL_xxx> <RL_xxx>
  - At 7.5 steps/sec * 5 tokens = 37.5 tokens/sec (a 4-bit 0.8B LLM on M5 runs ~180-250 tok/s!).
  - Independent encoders let the Motion-LLM freely compose unseen upper/lower/limb combos
    (e.g. "one-leg jump while holding hand on head", "swim on the ground").
  - The coupled full-body decoder fuses all 5 part embeddings smoothly into coherent 30 FPS poses.
"""

from __future__ import annotations

import argparse
import json
import random
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Dict, List, Tuple

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from torch.utils.data import DataLoader, Dataset

PART_NAMES = ["torso", "left_arm", "right_arm", "left_leg", "right_leg"]
PART_PREFIXES = ["T", "LA", "RA", "LL", "RL"]


def build_part_feature_indices() -> Dict[str, List[int]]:
    """Exact partition of the 151-dim unified feature vector into 5 disjoint body parts.
    Feature layout (from prepare_amass_humanml3d.py):
      [0:7]     root (local_dx, local_dz, root_y, yaw_delta, local_vel_xyz)
      [7:139]   22 joints * 6D rotations (joint j occupies [7 + 6*j : 7 + 6*(j+1)])
      [139:143] foot_contact [L_ankle, L_toe, R_ankle, R_toe]
      [143:147] ee_height    [L_foot, R_foot, L_wrist, R_wrist]
      [147:151] ee_speed     [L_foot, R_foot, L_wrist, R_wrist]
    """
    def j6(ids: List[int]) -> List[int]:
        out: List[int] = []
        for j in ids:
            base = 7 + j * 6
            out.extend(range(base, base + 6))
        return out

    parts = {
        "torso": list(range(0, 7)) + j6([0, 3, 6, 9, 12, 15]),               # 43 dims
        "left_arm": j6([13, 16, 18, 20]) + [145, 149],                        # 26 dims
        "right_arm": j6([14, 17, 19, 21]) + [146, 150],                       # 26 dims
        "left_leg": j6([1, 4, 7, 10]) + [139, 140, 143, 147],                 # 28 dims
        "right_leg": j6([2, 5, 8, 11]) + [141, 142, 144, 148],                # 28 dims
    }
    flat = [i for p in PART_NAMES for i in parts[p]]
    assert len(flat) == 151 and len(set(flat)) == 151, "Body-part partition must cover 0..150 exactly once!"
    return parts


PART_INDICES = build_part_feature_indices()
PART_DIMS = {p: len(PART_INDICES[p]) for p in PART_NAMES}


@dataclass
class PartVQConfig:
    feat_dim: int = 151
    codebook_size: int = 256
    code_dim: int = 128
    hidden_dim: int = 256
    stride: int = 4  # 30 FPS -> 7.5 Hz token steps
    commitment_beta: float = 0.25
    ema_decay: float = 0.99

    def to_dict(self) -> dict:
        return asdict(self)


class ResConv1DBlock(nn.Module):
    def __init__(self, ch: int, dilation: int = 1):
        super().__init__()
        self.net = nn.Sequential(
            nn.SiLU(),
            nn.Conv1d(ch, ch, kernel_size=3, padding=dilation, dilation=dilation),
            nn.SiLU(),
            nn.Conv1d(ch, ch, kernel_size=1),
        )

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return x + self.net(x)


class EMAVectorQuantizer(nn.Module):
    """EMA VQ codebook with automatic dead-code revival (prevents codebook collapse)."""

    def __init__(self, num_codes: int, code_dim: int, beta: float = 0.25, decay: float = 0.99):
        super().__init__()
        self.num_codes = num_codes
        self.code_dim = code_dim
        self.beta = beta
        self.decay = decay

        embed = torch.randn(num_codes, code_dim) * 0.1
        self.register_buffer("embed", embed)
        self.register_buffer("cluster_size", torch.ones(num_codes))
        self.register_buffer("embed_avg", embed.clone())

    def forward(self, z: torch.Tensor) -> Tuple[torch.Tensor, torch.Tensor, torch.Tensor, float]:
        # z: (B, C, L) -> flat: (N, C)
        B, C, L = z.shape
        flat = z.permute(0, 2, 1).reshape(-1, C)

        # Squared L2 distances to codebook entries
        dists = (
            flat.pow(2).sum(dim=1, keepdim=True)
            - 2.0 * flat @ self.embed.t()
            + self.embed.pow(2).sum(dim=1, keepdim=True).t()
        )
        codes = dists.argmin(dim=1)  # (N,)
        quantized = F.embedding(codes, self.embed)

        if self.training:
            with torch.no_grad():
                onehot = F.one_hot(codes, self.num_codes).to(flat.dtype)
                counts = onehot.sum(dim=0)
                dw = onehot.t() @ flat
                self.cluster_size.mul_(self.decay).add_(counts, alpha=1.0 - self.decay)
                self.embed_avg.mul_(self.decay).add_(dw, alpha=1.0 - self.decay)

                # Laplace smoothing
                n = self.cluster_size.sum()
                smoothed = (self.cluster_size + 1e-5) / (n + self.num_codes * 1e-5) * n
                self.embed.copy_(self.embed_avg / smoothed.unsqueeze(1))

                # Dead-code revival: replace rarely used codes with random encoder vectors
                dead = self.cluster_size < 0.25
                if dead.any() and flat.shape[0] > 0:
                    n_dead = int(dead.sum().item())
                    rand_idx = torch.randint(0, flat.shape[0], (n_dead,), device=flat.device)
                    repl = flat[rand_idx]
                    self.embed[dead] = repl
                    self.embed_avg[dead] = repl
                    self.cluster_size[dead] = 1.0

        commit_loss = self.beta * F.mse_loss(flat, quantized.detach())
        # Straight-through estimator
        q_st = flat + (quantized - flat).detach()
        q_st = q_st.reshape(B, L, C).permute(0, 2, 1)

        # Codebook perplexity (health metric)
        with torch.no_grad():
            probs = torch.bincount(codes, minlength=self.num_codes).float()
            probs = probs / probs.sum().clamp(min=1.0)
            perplexity = float(torch.exp(-(probs * (probs + 1e-10).log()).sum()).item())

        return q_st, codes.reshape(B, L), commit_loss, perplexity

    def lookup(self, codes: torch.Tensor) -> torch.Tensor:
        # codes: (B, L) -> (B, C, L)
        return F.embedding(codes, self.embed).permute(0, 2, 1)


class PartEncoder(nn.Module):
    def __init__(self, in_dim: int, hidden_dim: int, code_dim: int):
        super().__init__()
        # Stride 4 = two stride-2 Conv1d layers (30 FPS -> 7.5 Hz)
        self.net = nn.Sequential(
            nn.Conv1d(in_dim, hidden_dim, kernel_size=3, padding=1),
            ResConv1DBlock(hidden_dim, dilation=1),
            nn.SiLU(),
            nn.Conv1d(hidden_dim, hidden_dim, kernel_size=4, stride=2, padding=1),
            ResConv1DBlock(hidden_dim, dilation=2),
            nn.SiLU(),
            nn.Conv1d(hidden_dim, hidden_dim, kernel_size=4, stride=2, padding=1),
            ResConv1DBlock(hidden_dim, dilation=1),
            nn.SiLU(),
            nn.Conv1d(hidden_dim, code_dim, kernel_size=1),
        )

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.net(x)


class CoupledFullBodyDecoder(nn.Module):
    """Fuses all 5 body-part quantized embeddings -> smooth coherent 30 FPS 151-dim pose."""

    def __init__(self, code_dim: int, hidden_dim: int, out_dim: int):
        super().__init__()
        in_ch = code_dim * 5
        dec_ch = hidden_dim * 2
        self.net = nn.Sequential(
            nn.Conv1d(in_ch, dec_ch, kernel_size=3, padding=1),
            ResConv1DBlock(dec_ch, dilation=1),
            ResConv1DBlock(dec_ch, dilation=2),
            nn.SiLU(),
            nn.ConvTranspose1d(dec_ch, hidden_dim, kernel_size=4, stride=2, padding=1),
            ResConv1DBlock(hidden_dim, dilation=1),
            nn.SiLU(),
            nn.ConvTranspose1d(hidden_dim, hidden_dim, kernel_size=4, stride=2, padding=1),
            ResConv1DBlock(hidden_dim, dilation=1),
            nn.SiLU(),
            nn.Conv1d(hidden_dim, out_dim, kernel_size=3, padding=1),
        )

    def forward(self, z_cat: torch.Tensor) -> torch.Tensor:
        return self.net(z_cat)


class PartRVQVAE(nn.Module):
    def __init__(self, cfg: PartVQConfig):
        super().__init__()
        self.cfg = cfg
        self.encoders = nn.ModuleDict({
            p: PartEncoder(PART_DIMS[p], cfg.hidden_dim, cfg.code_dim) for p in PART_NAMES
        })
        self.quantizers = nn.ModuleDict({
            p: EMAVectorQuantizer(cfg.codebook_size, cfg.code_dim, cfg.commitment_beta, cfg.ema_decay)
            for p in PART_NAMES
        })
        self.decoder = CoupledFullBodyDecoder(cfg.code_dim, cfg.hidden_dim, cfg.feat_dim)

        for p in PART_NAMES:
            self.register_buffer(f"idx_{p}", torch.tensor(PART_INDICES[p], dtype=torch.long), persistent=False)

    def encode_to_codes(self, x: torch.Tensor) -> Dict[str, torch.Tensor]:
        """x: (B, T, 151) -> dict of {part: (B, T//4) int64 token ids}."""
        # Truncate T to multiple of stride
        T = (x.shape[1] // self.cfg.stride) * self.cfg.stride
        x = x[:, :T, :]
        out: Dict[str, torch.Tensor] = {}
        for p in PART_NAMES:
            idx = getattr(self, f"idx_{p}")
            xp = x.index_select(-1, idx).permute(0, 2, 1)  # (B, Dp, T)
            zp = self.encoders[p](xp)
            _, codes, _, _ = self.quantizers[p](zp)
            out[p] = codes
        return out

    def decode_from_codes(self, codes_5: torch.Tensor) -> torch.Tensor:
        """codes_5: (B, L, 5) int64 in PART_NAMES order -> (B, L*4, 151)."""
        z_parts = []
        for i, p in enumerate(PART_NAMES):
            z_parts.append(self.quantizers[p].lookup(codes_5[:, :, i]))
        z_cat = torch.cat(z_parts, dim=1)  # (B, 5*code_dim, L)
        recon = self.decoder(z_cat).permute(0, 2, 1)  # (B, L*4, 151)
        return recon

    def forward(self, x: torch.Tensor) -> Tuple[torch.Tensor, torch.Tensor, dict]:
        T = (x.shape[1] // self.cfg.stride) * self.cfg.stride
        x = x[:, :T, :]

        z_parts = []
        commit_total = torch.tensor(0.0, device=x.device, dtype=x.dtype)
        perps: Dict[str, float] = {}
        for p in PART_NAMES:
            idx = getattr(self, f"idx_{p}")
            xp = x.index_select(-1, idx).permute(0, 2, 1)
            zp = self.encoders[p](xp)
            qp, _, c_loss, perp = self.quantizers[p](zp)
            z_parts.append(qp)
            commit_total = commit_total + c_loss
            perps[p] = perp

        z_cat = torch.cat(z_parts, dim=1)
        recon = self.decoder(z_cat).permute(0, 2, 1)

        # Weighted reconstruction + velocity smoothness loss
        w = torch.ones(x.shape[-1], device=x.device, dtype=x.dtype)
        w[:7] = 2.5        # root motion
        w[139:143] = 2.0   # foot contact
        recon_loss = (((recon - x) ** 2) * w[None, None, :]).mean()
        vel_loss = F.mse_loss(recon[:, 1:] - recon[:, :-1], x[:, 1:] - x[:, :-1])

        loss = recon_loss + 0.5 * vel_loss + commit_total / len(PART_NAMES)
        metrics = {
            "total": float(loss.detach().item()),
            "recon": float(recon_loss.detach().item()),
            "vel": float(vel_loss.detach().item()),
            "commit": float((commit_total / len(PART_NAMES)).detach().item()),
            "avg_perp": sum(perps.values()) / len(perps),
        }
        return recon, loss, metrics


class VQClipDataset(Dataset):
    def __init__(self, data_dir: Path, window_frames: int = 64, samples_per_epoch: int = 32768):
        self.window_frames = window_frames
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
            if arr.shape[0] < 16:
                continue
            self.clips.append((arr - self.mean) / self.std)
            self.weights.append(float(row.get("sample_weight", 1)) * max(1.0, arr.shape[0] / 60.0))

        w = np.array(self.weights, dtype=np.float64)
        self.probs = w / w.sum()

    def __len__(self) -> int:
        return self.samples_per_epoch

    def __getitem__(self, idx: int) -> torch.Tensor:
        arr = self.clips[int(np.random.choice(len(self.clips), p=self.probs))]
        T = arr.shape[0]
        if T >= self.window_frames:
            t0 = random.randint(0, T - self.window_frames)
            chunk = arr[t0 : t0 + self.window_frames]
        else:
            pad = np.repeat(arr[-1:], self.window_frames - T, axis=0)
            chunk = np.concatenate([arr, pad], axis=0)
        return torch.from_numpy(chunk)


class PartDecoderExportWrapper(nn.Module):
    """Static-shape decoder wrapper for CoreML FP16 / ONNX deployment on M5 Mac."""

    def __init__(self, vae: PartRVQVAE):
        super().__init__()
        self.vae = vae

    def forward(self, codes_5: torch.Tensor) -> torch.Tensor:
        # codes_5: (1, L, 5) int32/int64 -> (1, L*4, 151) float32
        return self.vae.decode_from_codes(codes_5.long())


def format_token_sequence(codes_5: np.ndarray) -> str:
    """Formats (L, 5) integer codes into LLM kinematic token string."""
    parts = ["<MOT_START>"]
    for step in codes_5:
        for i, pref in enumerate(PART_PREFIXES):
            parts.append(f"<{pref}_{int(step[i]):03d}>")
    parts.append("<MOT_END>")
    return "".join(parts)


def export_tokenized_corpus(vae: PartRVQVAE, data_dir: Path, out_jsonl: Path, device: torch.device) -> None:
    """Encodes every clip in datasets/unified into 5-part discrete token strings for Motion-LLM training."""
    stats = np.load(data_dir / "norm_stats.npz")
    mean = stats["mean"].astype(np.float32)
    std = np.maximum(stats["std"].astype(np.float32), 1e-4)

    vae.eval()
    rows_out = []
    with torch.no_grad():
        for line in (data_dir / "manifest.jsonl").read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            row = json.loads(line)
            arr = np.load(data_dir / row["feat_rel"]).astype(np.float32)
            if arr.shape[0] < vae.cfg.stride * 2:
                continue
            norm = (arr - mean) / std
            x = torch.from_numpy(norm)[None].to(device)
            code_dict = vae.encode_to_codes(x)
            codes_5 = np.stack([code_dict[p][0].cpu().numpy() for p in PART_NAMES], axis=-1)  # (L, 5)
            rows_out.append({
                "clip_id": row["clip_id"],
                "dataset": row.get("dataset", "unknown"),
                "surface_mode": row.get("surface_mode", "floor"),
                "captions": row.get("captions", ["a person moves naturally"]),
                "num_steps": int(codes_5.shape[0]),
                "codes": codes_5.tolist(),
                "token_text": format_token_sequence(codes_5),
            })

    out_jsonl.parent.mkdir(parents=True, exist_ok=True)
    with out_jsonl.open("w", encoding="utf-8") as f:
        for r in rows_out:
            f.write(json.dumps(r) + "\n")
    print(f"[OK] Tokenized {len(rows_out)} clips into 5-part kinematic tokens → {out_jsonl}")


def export_decoder_for_mac(vae: PartRVQVAE, norm_stats_path: Path, out_dir: Path, seq_steps: int = 8) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    vae_cpu = vae.cpu().eval()
    wrapper = PartDecoderExportWrapper(vae_cpu).eval()
    ex_codes = torch.zeros((1, seq_steps, 5), dtype=torch.int32)

    if norm_stats_path.exists():
        ns = np.load(norm_stats_path)
        (out_dir / "part_vq_meta.json").write_text(
            json.dumps({
                "config": vae_cpu.cfg.to_dict(),
                "part_names": PART_NAMES,
                "part_prefixes": PART_PREFIXES,
                "seq_steps": seq_steps,
                "mean": [float(x) for x in ns["mean"]],
                "std": [float(x) for x in ns["std"]],
            }),
            encoding="utf-8",
        )

    onnx_path = out_dir / "PartRVQDecoder.onnx"
    torch.onnx.export(
        wrapper,
        (ex_codes,),
        str(onnx_path),
        input_names=["codes_5"],
        output_names=["pose_frames"],
        opset_version=17,
    )
    print(f"[OK] Exported {onnx_path}")

    try:
        import coremltools as ct

        traced = torch.jit.trace(wrapper, (ex_codes,))
        mlmodel = ct.convert(
            traced,
            inputs=[ct.TensorType(name="codes_5", shape=ex_codes.shape, dtype=np.int32)],
            outputs=[ct.TensorType(name="pose_frames")],
            compute_precision=ct.precision.FLOAT16,
            minimum_deployment_target=ct.target.macOS15,
        )
        ml_path = out_dir / "PartRVQDecoder.mlpackage"
        mlmodel.save(str(ml_path))
        print(f"[OK] Exported CoreML FP16 decoder → {ml_path}")
    except ImportError:
        print("[INFO] coremltools not installed here; run export on Mac to build PartRVQDecoder.mlpackage.")


def main() -> None:
    parser = argparse.ArgumentParser(description="Train 5-Part Body RVQ-VAE Kinematic Tokenizer on MI300X ROCm.")
    parser.add_argument("--data-dir", type=Path, default=Path("datasets/unified"))
    parser.add_argument("--out-dir", type=Path, default=Path("checkpoints/part_rvq_vae"))
    parser.add_argument("--epochs", type=int, default=60)
    parser.add_argument("--samples-per-epoch", type=int, default=32768)
    parser.add_argument("--batch-size", type=int, default=256)
    parser.add_argument("--window-frames", type=int, default=64)
    parser.add_argument("--codebook-size", type=int, default=256)
    parser.add_argument("--lr", type=float, default=3e-4)
    parser.add_argument("--export-only", type=Path, default=None, help="Path to existing .pt checkpoint to tokenize & export.")
    args = parser.parse_args()

    device = torch.device("cuda" if torch.cuda.is_available() else ("mps" if hasattr(torch.backends, "mps") and torch.backends.mps.is_available() else "cpu"))
    print(f"[DEVICE] {device}")

    if args.export_only:
        ckpt = torch.load(args.export_only, map_location="cpu")
        vae = PartRVQVAE(PartVQConfig(**ckpt["config"])).to(device)
        vae.load_state_dict(ckpt["state_dict"])
        export_tokenized_corpus(vae, args.data_dir, args.out_dir / "tokenized_corpus.jsonl", device)
        export_decoder_for_mac(vae, args.data_dir / "norm_stats.npz", args.out_dir / "mac_export")
        return

    cfg = PartVQConfig(codebook_size=args.codebook_size)
    vae = PartRVQVAE(cfg).to(device)
    print(f"[MODEL] PartRVQVAE: {sum(p.numel() for p in vae.parameters()) / 1e6:.2f}M params, 5x{cfg.codebook_size} tokens")

    ds = VQClipDataset(args.data_dir, window_frames=args.window_frames, samples_per_epoch=args.samples_per_epoch)
    dl = DataLoader(ds, batch_size=args.batch_size, shuffle=True, num_workers=4, pin_memory=(device.type == "cuda"))

    opt = torch.optim.AdamW(vae.parameters(), lr=args.lr, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs, eta_min=1e-5)

    args.out_dir.mkdir(parents=True, exist_ok=True)
    for ep in range(1, args.epochs + 1):
        vae.train()
        agg = {"total": 0.0, "recon": 0.0, "vel": 0.0, "commit": 0.0, "avg_perp": 0.0}
        steps = 0
        for batch in dl:
            batch = batch.to(device, non_blocking=True)
            opt.zero_grad(set_to_none=True)
            _, loss, m = vae(batch)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(vae.parameters(), 1.0)
            opt.step()
            for k in agg:
                agg[k] += m[k]
            steps += 1
        sched.step()
        avg = {k: v / max(1, steps) for k, v in agg.items()}
        print(
            f"[Epoch {ep:03d}/{args.epochs:03d}] loss={avg['total']:.4f} recon={avg['recon']:.4f} "
            f"vel={avg['vel']:.4f} perp={avg['avg_perp']:.1f}/{cfg.codebook_size}"
        )
        if ep % 15 == 0 or ep == args.epochs:
            torch.save({"epoch": ep, "config": cfg.to_dict(), "state_dict": vae.state_dict()}, args.out_dir / "latest.pt")

    export_tokenized_corpus(vae, args.data_dir, args.out_dir / "tokenized_corpus.jsonl", device)
    export_decoder_for_mac(vae, args.data_dir / "norm_stats.npz", args.out_dir / "mac_export")


if __name__ == "__main__":
    main()
