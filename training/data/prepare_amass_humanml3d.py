#!/usr/bin/env python3
"""Unified dataset merger for MI300X training (MaskedMimic-style sparse pose + text).

Combines:
  1. Extracted Mixamo desktop-pet clips (datasets/mixamo_desktop/manifest.jsonl)
  2. Optional HumanML3D / AMASS SMPL-22 .npz motions (downloaded on the MI300X VM)

Saves per clip:
  - features/<id>.npy       (T, 151) heading-invariant motor state features
  - joints_local/<id>.npy   (T, 22, 3) pelvis-local, heading-aligned 3D joint positions
                            used for MaskedMimic-style random sparse joint inpainting!
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import List, Tuple

import numpy as np
from scipy.spatial.transform import Rotation
from tqdm import tqdm


def extract_yaw(quat_xyzw: np.ndarray) -> np.ndarray:
    rots = Rotation.from_quat(quat_xyzw).as_matrix()
    fwd = rots[:, :, 2]
    return np.arctan2(fwd[:, 0], fwd[:, 2])


def clip_to_motor_and_local_joints(npz_path: Path) -> Tuple[np.ndarray, np.ndarray]:
    """Converts a canonical SMPL-22 .npz clip into:
      - feats:        (T, 151) heading-invariant motor features
      - joints_local: (T, 22, 3) pelvis-centered, heading-aligned 3D joint positions (meters)
    """
    d = np.load(npz_path)
    root_pos = d["root_pos"].astype(np.float32)       # (T, 3)
    quats = d["smpl_quat_xyzw"].astype(np.float32)    # (T, 22, 4)
    rot6d = d["smpl_rot6d"].astype(np.float32)        # (T, 22, 6)
    jpos = d["joint_pos_m"].astype(np.float32)        # (T, 22, 3)
    contact = d["foot_contact"].astype(np.float32)    # (T, 4)
    fps = float(d["fps"])

    T = root_pos.shape[0]
    yaw = extract_yaw(quats[:, 0])
    yaw_delta = np.zeros(T, dtype=np.float32)
    yaw_delta[1:] = np.arctan2(np.sin(yaw[1:] - yaw[:-1]), np.cos(yaw[1:] - yaw[:-1]))

    pos_delta = np.zeros((T, 3), dtype=np.float32)
    pos_delta[1:] = root_pos[1:] - root_pos[:-1]
    cos_y = np.cos(-yaw)
    sin_y = np.sin(-yaw)
    local_dx = cos_y * pos_delta[:, 0] - sin_y * pos_delta[:, 2]
    local_dz = sin_y * pos_delta[:, 0] + cos_y * pos_delta[:, 2]
    local_vel = np.stack([local_dx * fps, pos_delta[:, 1] * fps, local_dz * fps], axis=-1)

    # Pelvis-centered, heading-aligned 3D joint positions (T, 22, 3) for MaskedMimic conditioning
    rel = jpos - root_pos[:, None, :]
    lx = cos_y[:, None] * rel[:, :, 0] - sin_y[:, None] * rel[:, :, 2]
    lz = sin_y[:, None] * rel[:, :, 0] + cos_y[:, None] * rel[:, :, 2]
    joints_local = np.stack([lx, rel[:, :, 1], lz], axis=-1).astype(np.float32)

    # End-effector hints: heights + speeds of [L_foot, R_foot, L_wrist, R_wrist]
    ee_ids = [10, 11, 20, 21]
    ee_pos = jpos[:, ee_ids, :]
    ee_h = ee_pos[:, :, 1]
    ee_v = np.zeros((T, 4), dtype=np.float32)
    ee_v[1:] = np.linalg.norm((ee_pos[1:] - ee_pos[:-1]) * fps, axis=-1)

    feats = np.concatenate([
        local_dx[:, None],
        local_dz[:, None],
        root_pos[:, 1:2],
        yaw_delta[:, None],
        local_vel,
        rot6d.reshape(T, 132),
        contact,
        ee_h,
        ee_v,
    ], axis=-1).astype(np.float32)
    assert feats.shape == (T, 151), f"Unexpected feature shape {feats.shape}"
    return feats, joints_local


def ingest_humanml3d_npz(humanml3d_dir: Path) -> List[dict]:
    manifest_file = humanml3d_dir / "manifest.jsonl"
    if not manifest_file.exists():
        return []
    rows = []
    for line in manifest_file.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        row = json.loads(line)
        src = humanml3d_dir / row["npz_rel"]
        if src.exists():
            row["abs_npz"] = str(src.resolve())
            row["dataset"] = "humanml3d"
            rows.append(row)
    return rows


def main() -> None:
    parser = argparse.ArgumentParser(description="Build unified motor + sparse-joint dataset & norm stats.")
    parser.add_argument("--mixamo-dir", type=Path, default=Path("datasets/mixamo_desktop"))
    parser.add_argument("--humanml3d-dir", type=Path, default=Path("datasets/humanml3d_smpl22"))
    parser.add_argument("--out-dir", type=Path, default=Path("datasets/unified"))
    parser.add_argument("--mixamo-upsample", type=int, default=4)
    args = parser.parse_args()

    args.out_dir.mkdir(parents=True, exist_ok=True)
    feat_dir = args.out_dir / "features"
    jloc_dir = args.out_dir / "joints_local"
    feat_dir.mkdir(parents=True, exist_ok=True)
    jloc_dir.mkdir(parents=True, exist_ok=True)

    sources: List[dict] = []
    mix_manifest = args.mixamo_dir / "manifest.jsonl"
    if mix_manifest.exists():
        for line in mix_manifest.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            row = json.loads(line)
            row["abs_npz"] = str((args.mixamo_dir / row["npz_rel"]).resolve())
            row["dataset"] = "mixamo_desktop"
            row["sample_weight"] = args.mixamo_upsample
            sources.append(row)

    for row in ingest_humanml3d_npz(args.humanml3d_dir):
        row["sample_weight"] = 1
        sources.append(row)

    if not sources:
        raise RuntimeError("No datasets found. Run extract_mixamo_dae.py first.")

    sum_x = np.zeros(151, dtype=np.float64)
    sum_x2 = np.zeros(151, dtype=np.float64)
    count = 0
    out_rows = []

    for row in tqdm(sources, desc="Computing 151-dim motor + 22x3 local joints"):
        feats, jloc = clip_to_motor_and_local_joints(Path(row["abs_npz"]))
        stem = f"{row['dataset']}_{row['clip_id']}"
        feat_file = feat_dir / f"{stem}.npy"
        jloc_file = jloc_dir / f"{stem}.npy"
        np.save(feat_file, feats)
        np.save(jloc_file, jloc)

        sum_x += feats.sum(axis=0, dtype=np.float64)
        sum_x2 += (feats.astype(np.float64) ** 2).sum(axis=0)
        count += feats.shape[0]
        out_rows.append({
            **row,
            "feat_rel": f"features/{feat_file.name}",
            "joints_local_rel": f"joints_local/{jloc_file.name}",
            "feat_dim": 151,
        })

    mean = (sum_x / max(1, count)).astype(np.float32)
    var = np.maximum(sum_x2 / max(1, count) - mean.astype(np.float64) ** 2, 1e-6)
    std = np.sqrt(var).astype(np.float32)
    np.savez(args.out_dir / "norm_stats.npz", mean=mean, std=std, count=np.int64(count))

    with (args.out_dir / "manifest.jsonl").open("w", encoding="utf-8") as f:
        for r in out_rows:
            f.write(json.dumps(r) + "\n")

    print(f"[OK] Unified dataset (MaskedMimic-ready): {len(out_rows)} clips, {count} frames → {args.out_dir}")


if __name__ == "__main__":
    main()
