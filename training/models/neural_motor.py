"""MacMotorNet: MaskedMimic-Style Autoregressive Rectified-Flow Motor Transformer (~11M params).

Unifies THREE control modalities in ONE tiny real-time model (~2 ms/chunk on Apple Silicon M5):
  1. Natural language intent (512-dim CLIP embedding: "walk calmly", "yoga tree pose")
  2. Spatial desktop goal (8-dim local target + surface mode: floor / window_top / climb / jump)
  3. Sparse 3D body-part constraints (MaskedMimic inpainting: joint_targets [22, 3] + joint_mask [22, 1])
     -> Allows inventing brand-new poses (e.g. custom yoga, touching head while waving,
        grabbing exact macOS window edges, or reacting to mouse drags on a hand/head)!
"""

from __future__ import annotations

import math
from dataclasses import asdict, dataclass
from typing import Tuple

import torch
import torch.nn as nn
import torch.nn.functional as F


@dataclass
class MotorConfig:
    feat_dim: int = 151
    num_joints: int = 22
    history_frames: int = 4
    pred_frames: int = 8
    text_dim: int = 512
    goal_dim: int = 8
    d_model: int = 384
    n_heads: int = 6
    n_layers: int = 6
    dropout: float = 0.1
    default_ode_steps: int = 4

    def to_dict(self) -> dict:
        return asdict(self)


class SinusoidalTimeEmb(nn.Module):
    def __init__(self, dim: int):
        super().__init__()
        self.dim = dim

    def forward(self, t: torch.Tensor) -> torch.Tensor:
        half = self.dim // 2
        freqs = torch.exp(
            -math.log(10000.0) * torch.arange(half, device=t.device, dtype=t.dtype) / max(1, half - 1)
        )
        args = t[:, None] * freqs[None, :] * 100.0
        return torch.cat([torch.sin(args), torch.cos(args)], dim=-1)


class AdaLNBlock(nn.Module):
    """Pre-norm Transformer block modulated by (flow_time + text + goal + sparse_pose) condition."""

    def __init__(self, d_model: int, n_heads: int, dropout: float):
        super().__init__()
        self.norm1 = nn.LayerNorm(d_model, elementwise_affine=False)
        self.attn = nn.MultiheadAttention(d_model, n_heads, dropout=dropout, batch_first=True)
        self.norm2 = nn.LayerNorm(d_model, elementwise_affine=False)
        self.mlp = nn.Sequential(
            nn.Linear(d_model, d_model * 4),
            nn.GELU(),
            nn.Dropout(dropout),
            nn.Linear(d_model * 4, d_model),
            nn.Dropout(dropout),
        )
        self.ada = nn.Sequential(
            nn.SiLU(),
            nn.Linear(d_model, d_model * 6),
        )
        nn.init.zeros_(self.ada[-1].weight)
        nn.init.zeros_(self.ada[-1].bias)

    def forward(self, x: torch.Tensor, cond: torch.Tensor) -> torch.Tensor:
        s1, b1, g1, s2, b2, g2 = self.ada(cond).chunk(6, dim=-1)
        h = self.norm1(x) * (1.0 + s1[:, None, :]) + b1[:, None, :]
        attn_out, _ = self.attn(h, h, h, need_weights=False)
        x = x + g1[:, None, :] * attn_out
        h2 = self.norm2(x) * (1.0 + s2[:, None, :]) + b2[:, None, :]
        x = x + g2[:, None, :] * self.mlp(h2)
        return x


class SparseJointMaskEncoder(nn.Module):
    """Encodes MaskedMimic-style sparse 3D joint targets (B, 22, 3) + mask (B, 22, 1)
    into a dense conditioning vector (B, d_model) + a dedicated cross-attention token."""

    def __init__(self, num_joints: int, d_model: int):
        super().__init__()
        self.joint_id_emb = nn.Parameter(torch.randn(1, num_joints, d_model // 2) * 0.02)
        self.coord_proj = nn.Linear(4, d_model // 2)  # [x, y, z, mask]
        self.fuse = nn.Sequential(
            nn.Linear(d_model, d_model),
            nn.SiLU(),
            nn.Linear(d_model, d_model),
        )
        self.pool_mlp = nn.Sequential(
            nn.Linear(num_joints * 4, d_model),
            nn.SiLU(),
            nn.Linear(d_model, d_model),
        )

    def forward(self, joint_targets: torch.Tensor, joint_mask: torch.Tensor) -> Tuple[torch.Tensor, torch.Tensor]:
        # Zero out unmasked coordinates so the network never sees garbage targets
        masked_xyz = joint_targets * joint_mask
        jm = torch.cat([masked_xyz, joint_mask], dim=-1)  # (B, 22, 4)

        per_joint = torch.cat([self.coord_proj(jm), self.joint_id_emb.expand(jm.shape[0], -1, -1)], dim=-1)
        per_joint = self.fuse(per_joint) * joint_mask  # zero contribution for unmasked joints
        active_count = joint_mask.sum(dim=1).clamp(min=1.0)
        pose_token = (per_joint.sum(dim=1, keepdim=True) / active_count[:, None, :])  # (B, 1, D)

        global_cond = self.pool_mlp(jm.reshape(jm.shape[0], -1))  # (B, D)
        return global_cond, pose_token


class MacMotorNet(nn.Module):
    """MaskedMimic-style Rectified Flow velocity predictor:
    v_theta(x_t, t | history, text_emb, goal_vec, joint_targets, joint_mask).
    """

    def __init__(self, cfg: MotorConfig):
        super().__init__()
        self.cfg = cfg
        # Sequence layout: [H history tokens | 1 sparse-pose token | K future tokens]
        total_len = cfg.history_frames + 1 + cfg.pred_frames

        self.in_proj = nn.Linear(cfg.feat_dim, cfg.d_model)
        self.pos_emb = nn.Parameter(torch.randn(1, total_len, cfg.d_model) * 0.02)
        self.seg_emb = nn.Parameter(torch.randn(1, 3, cfg.d_model) * 0.02)

        self.time_mlp = nn.Sequential(
            SinusoidalTimeEmb(cfg.d_model),
            nn.Linear(cfg.d_model, cfg.d_model),
            nn.SiLU(),
            nn.Linear(cfg.d_model, cfg.d_model),
        )
        self.text_mlp = nn.Sequential(
            nn.Linear(cfg.text_dim, cfg.d_model),
            nn.SiLU(),
            nn.Linear(cfg.d_model, cfg.d_model),
        )
        self.goal_mlp = nn.Sequential(
            nn.Linear(cfg.goal_dim, cfg.d_model),
            nn.SiLU(),
            nn.Linear(cfg.d_model, cfg.d_model),
        )
        self.sparse_encoder = SparseJointMaskEncoder(cfg.num_joints, cfg.d_model)

        self.blocks = nn.ModuleList(
            [AdaLNBlock(cfg.d_model, cfg.n_heads, cfg.dropout) for _ in range(cfg.n_layers)]
        )
        self.final_norm = nn.LayerNorm(cfg.d_model)
        self.out_proj = nn.Linear(cfg.d_model, cfg.feat_dim)

    def forward(
        self,
        noisy_future: torch.Tensor,   # (B, K, F)
        flow_t: torch.Tensor,         # (B,) in [0, 1]
        history: torch.Tensor,        # (B, H, F)
        text_emb: torch.Tensor,       # (B, 512)
        goal_vec: torch.Tensor,       # (B, 8)
        joint_targets: torch.Tensor,  # (B, 22, 3) pelvis-local meters
        joint_mask: torch.Tensor,     # (B, 22, 1) binary mask
    ) -> torch.Tensor:
        H = self.cfg.history_frames
        K = self.cfg.pred_frames

        sparse_cond, pose_tok = self.sparse_encoder(joint_targets, joint_mask)

        h_tok = self.in_proj(history) + self.seg_emb[:, 0:1, :]
        p_tok = pose_tok + self.seg_emb[:, 1:2, :]
        f_tok = self.in_proj(noisy_future) + self.seg_emb[:, 2:3, :]
        tokens = torch.cat([h_tok, p_tok, f_tok], dim=1) + self.pos_emb

        cond = self.time_mlp(flow_t) + self.text_mlp(text_emb) + self.goal_mlp(goal_vec) + sparse_cond
        for blk in self.blocks:
            tokens = blk(tokens, cond)

        pred_tokens = self.final_norm(tokens[:, H + 1 : H + 1 + K, :])
        return self.out_proj(pred_tokens)

    @torch.no_grad()
    def sample_chunk(
        self,
        history: torch.Tensor,
        text_emb: torch.Tensor,
        goal_vec: torch.Tensor,
        joint_targets: torch.Tensor,
        joint_mask: torch.Tensor,
        noise: torch.Tensor,
        steps: int = 4,
        cfg_scale: float = 2.0,
    ) -> torch.Tensor:
        """Rectified Flow ODE integration from z0 (noise) -> x1 (clean future poses)."""
        x = noise
        B = x.shape[0]
        dt = 1.0 / float(steps)
        null_text = torch.zeros_like(text_emb)
        null_mask = torch.zeros_like(joint_mask)

        for i in range(steps):
            t_val = torch.full((B,), (i + 0.5) * dt, device=x.device, dtype=x.dtype)
            if cfg_scale > 1.0:
                v_cond = self.forward(x, t_val, history, text_emb, goal_vec, joint_targets, joint_mask)
                v_uncond = self.forward(x, t_val, history, null_text, goal_vec, joint_targets, null_mask)
                v = v_uncond + cfg_scale * (v_cond - v_uncond)
            else:
                v = self.forward(x, t_val, history, text_emb, goal_vec, joint_targets, joint_mask)
            x = x + dt * v
        return x


def sample_maskedmimic_constraints(
    future_joints_local: torch.Tensor,  # (B, K, 22, 3)
) -> Tuple[torch.Tensor, torch.Tensor]:
    """Randomly samples MaskedMimic-style sparse joint masks for each batch item:
      - 30%: no joint constraints (pure text + goal)
      - 40%: 1–4 end-effector constraints (head, wrists, ankles/feet — climbing, pointing, waving, balance)
      - 30%: 2–8 arbitrary body-part constraints (inventing novel yoga / acrobatic / custom poses!)
    Uses the midpoint/end target pose of the chunk as the sparse goal pose.
    """
    B, K, J, _ = future_joints_local.shape
    device = future_joints_local.device
    dtype = future_joints_local.dtype

    # Target pose at the end of the K-frame horizon
    targets = future_joints_local[:, -1, :, :]  # (B, 22, 3)
    mask = torch.zeros((B, J, 1), device=device, dtype=dtype)
    ee_pool = torch.tensor([10, 11, 15, 18, 19, 20, 21], device=device)  # feet, head, elbows, wrists

    mode_rand = torch.rand(B, device=device)
    for b in range(B):
        r = float(mode_rand[b].item())
        if r < 0.30:
            continue  # pure text/goal mode
        elif r < 0.70:
            k_on = int(torch.randint(1, 5, (1,)).item())
            chosen = ee_pool[torch.randperm(len(ee_pool), device=device)[:k_on]]
            mask[b, chosen, 0] = 1.0
        else:
            k_on = int(torch.randint(2, 9, (1,)).item())
            chosen = torch.randperm(J, device=device)[:k_on]
            mask[b, chosen, 0] = 1.0

    return targets, mask


def compute_flow_loss(
    model: MacMotorNet,
    history: torch.Tensor,
    future: torch.Tensor,
    text_emb: torch.Tensor,
    goal_vec: torch.Tensor,
    joint_targets: torch.Tensor,
    joint_mask: torch.Tensor,
    cfg_drop_prob: float = 0.15,
) -> Tuple[torch.Tensor, dict]:
    """Rectified Flow Matching loss with MaskedMimic joint-mask + text dropout."""
    B = future.shape[0]
    device = future.device

    if cfg_drop_prob > 0.0:
        drop_text = (torch.rand(B, device=device) < cfg_drop_prob).float()[:, None]
        text_in = text_emb * (1.0 - drop_text)
    else:
        text_in = text_emb

    z0 = torch.randn_like(future)
    t = torch.rand(B, device=device, dtype=future.dtype)
    xt = (1.0 - t[:, None, None]) * z0 + t[:, None, None] * future
    target_v = future - z0

    pred_v = model(xt, t, history, text_in, goal_vec, joint_targets, joint_mask)

    weights = torch.ones(future.shape[-1], device=device, dtype=future.dtype)
    weights[:7] = 2.5
    weights[139:143] = 2.0

    # Extra weight on the 6D rotations of joints that are actively constrained by joint_mask!
    joint_boost = 1.0 + 1.5 * joint_mask.squeeze(-1)  # (B, 22)
    rot_weights = joint_boost[:, :, None].expand(B, 22, 6).reshape(B, 132)
    per_sample_w = weights[None, None, :].expand(B, future.shape[1], -1).clone()
    per_sample_w[:, :, 7:139] *= rot_weights[:, None, :]

    flow_loss = (((pred_v - target_v) ** 2) * per_sample_w).mean()

    x1_hat = z0 + pred_v
    vel_loss = F.mse_loss(x1_hat[:, 1:] - x1_hat[:, :-1], future[:, 1:] - future[:, :-1])
    boundary_loss = F.mse_loss(x1_hat[:, 0] - history[:, -1], future[:, 0] - history[:, -1])

    total = flow_loss + 0.5 * vel_loss + 0.5 * boundary_loss
    metrics = {
        "total": float(total.detach().item()),
        "flow": float(flow_loss.detach().item()),
        "vel": float(vel_loss.detach().item()),
        "boundary": float(boundary_loss.detach().item()),
    }
    return total, metrics
