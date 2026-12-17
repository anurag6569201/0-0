#!/usr/bin/env python3
"""Exports a trained MaskedMimic MacMotorNet checkpoint to Apple CoreML (.mlpackage, FP16)
+ ONNX + motor_norm_stats.json for Apple Silicon M5 macOS.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn

from neural_motor import MacMotorNet, MotorConfig


class MotorStepWrapper(nn.Module):
    """Unrolls the 4-step Rectified Flow ODE with MaskedMimic sparse joint inputs."""

    def __init__(self, motor: MacMotorNet, steps: int = 4, cfg_scale: float = 2.0):
        super().__init__()
        self.motor = motor
        self.steps = steps
        self.cfg_scale = cfg_scale

    def forward(
        self,
        history: torch.Tensor,        # (1, 4, 151)
        text_emb: torch.Tensor,       # (1, 512)
        goal_vec: torch.Tensor,       # (1, 8)
        joint_targets: torch.Tensor,  # (1, 22, 3)
        joint_mask: torch.Tensor,     # (1, 22, 1)
        noise: torch.Tensor,          # (1, 8, 151)
    ) -> torch.Tensor:
        return self.motor.sample_chunk(
            history=history,
            text_emb=text_emb,
            goal_vec=goal_vec,
            joint_targets=joint_targets,
            joint_mask=joint_mask,
            noise=noise,
            steps=self.steps,
            cfg_scale=self.cfg_scale,
        )


def main() -> None:
    parser = argparse.ArgumentParser(description="Export MaskedMimic MacMotorNet for macOS.")
    parser.add_argument("--checkpoint", type=Path, required=True)
    parser.add_argument("--norm-stats", type=Path, default=Path("datasets/unified/norm_stats.npz"))
    parser.add_argument("--out-dir", type=Path, default=Path("macos/Resources/Models"))
    parser.add_argument("--steps", type=int, default=4)
    parser.add_argument("--cfg-scale", type=float, default=2.0)
    args = parser.parse_args()

    ckpt = torch.load(args.checkpoint, map_location="cpu")
    cfg = MotorConfig(**ckpt["config"])
    motor = MacMotorNet(cfg).eval()
    motor.load_state_dict(ckpt.get("ema_state_dict", ckpt["model_state_dict"]))

    wrapper = MotorStepWrapper(motor, steps=args.steps, cfg_scale=args.cfg_scale).eval()

    ex_hist = torch.zeros(1, cfg.history_frames, cfg.feat_dim)
    ex_text = torch.zeros(1, cfg.text_dim)
    ex_goal = torch.zeros(1, cfg.goal_dim)
    ex_jtar = torch.zeros(1, cfg.num_joints, 3)
    ex_jmsk = torch.zeros(1, cfg.num_joints, 1)
    ex_noise = torch.randn(1, cfg.pred_frames, cfg.feat_dim)

    args.out_dir.mkdir(parents=True, exist_ok=True)

    if args.norm_stats.exists():
        ns = np.load(args.norm_stats)
        (args.out_dir / "motor_norm_stats.json").write_text(
            json.dumps({
                "feat_dim": cfg.feat_dim,
                "num_joints": cfg.num_joints,
                "history_frames": cfg.history_frames,
                "pred_frames": cfg.pred_frames,
                "mean": [float(x) for x in ns["mean"]],
                "std": [float(x) for x in ns["std"]],
            }),
            encoding="utf-8",
        )
        print(f"[OK] Wrote {args.out_dir / 'motor_norm_stats.json'}")

    onnx_path = args.out_dir / "MacMotorNet.onnx"
    torch.onnx.export(
        wrapper,
        (ex_hist, ex_text, ex_goal, ex_jtar, ex_jmsk, ex_noise),
        str(onnx_path),
        input_names=["history", "text_emb", "goal_vec", "joint_targets", "joint_mask", "noise"],
        output_names=["future_chunk"],
        opset_version=17,
    )
    print(f"[OK] Exported {onnx_path}")

    try:
        import coremltools as ct

        traced = torch.jit.trace(wrapper, (ex_hist, ex_text, ex_goal, ex_jtar, ex_jmsk, ex_noise))
        mlmodel = ct.convert(
            traced,
            inputs=[
                ct.TensorType(name="history", shape=ex_hist.shape),
                ct.TensorType(name="text_emb", shape=ex_text.shape),
                ct.TensorType(name="goal_vec", shape=ex_goal.shape),
                ct.TensorType(name="joint_targets", shape=ex_jtar.shape),
                ct.TensorType(name="joint_mask", shape=ex_jmsk.shape),
                ct.TensorType(name="noise", shape=ex_noise.shape),
            ],
            outputs=[ct.TensorType(name="future_chunk")],
            compute_precision=ct.precision.FLOAT16,
            minimum_deployment_target=ct.target.macOS15,
        )
        ml_path = args.out_dir / "MacMotorNet.mlpackage"
        mlmodel.save(str(ml_path))
        print(f"[OK] Exported CoreML FP16 MaskedMimic model → {ml_path}")
    except ImportError:
        print("[INFO] coremltools not installed here; run export_for_mac.py on Mac to build .mlpackage.")


if __name__ == "__main__":
    main()
