#!/usr/bin/env python3
"""Downloads 30 FPS HumanML3D (lxxiao/272-dim-HumanML3D on Hugging Face) +
official English text captions (EricGuo5513/HumanML3D on GitHub), converts all
~28,000 real human motions into our exact 151-dim SMPL-22 feature format, and
merges them with our 128 extracted Mixamo desktop-pet clips into datasets/unified/.

Careful rotation convention match:
  - 272-dim HumanML3D stores 6D rotations as first two ROWS of the 3x3 matrix
    (PyTorch3D convention: R[..., :2, :]).
  - Our Mac runtime & Mixamo extractor store 6D rotations as first two COLUMNS
    (R[..., :, :2]).
  This script orthonormalizes row-6D -> 3x3 SO(3) -> col-6D so BOTH HumanML3D
  and Mixamo share the exact same SMPL-22 rotation space!
"""

from __future__ import annotations

import argparse
import json
import os
import urllib.request
import zipfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
from typing import Dict, List, Tuple

import numpy as np
from tqdm import tqdm


def row6d_to_mat(r6: np.ndarray) -> np.ndarray:
    """Convert PyTorch3D row-6D (..., 6) -> (..., 3, 3) SO(3) rotation matrices."""
    a1 = r6[..., :3]
    a2 = r6[..., 3:6]
    b1 = a1 / (np.linalg.norm(a1, axis=-1, keepdims=True) + 1e-8)
    b2 = a2 - np.sum(b1 * a2, axis=-1, keepdims=True) * b1
    b2 = b2 / (np.linalg.norm(b2, axis=-1, keepdims=True) + 1e-8)
    b3 = np.cross(b1, b2)
    return np.stack([b1, b2, b3], axis=-2)  # rows!


def mat_to_col6d(R: np.ndarray) -> np.ndarray:
    """Convert (..., 3, 3) -> col-6D (..., 6) matching extract_mixamo_dae.py & Swift SkeletonRetargeter."""
    return np.concatenate([R[..., :, 0], R[..., :, 1]], axis=-1)


def convert_272_to_151(arr272: np.ndarray, fps: float = 30.0) -> np.ndarray | None:
    if arr272.ndim != 2 or arr272.shape[1] != 272 or arr272.shape[0] < 16:
        return None
    if not np.isfinite(arr272).all():
        return None

    T = arr272.shape[0]
    local_dx = arr272[:, 0].astype(np.float32)
    local_dz = arr272[:, 1].astype(np.float32)

    # 2:8 = heading diff rot in row-6D -> recover scalar yaw_delta around +Y
    heading_R = row6d_to_mat(arr272[:, 2:8].astype(np.float64))  # (T, 3, 3)
    # rot_yaw(yaw) has R[0, 2] = sin(yaw), R[2, 2] = cos(yaw) (or -sin depending on sign)
    yaw_delta = np.arctan2(heading_R[:, 0, 2], heading_R[:, 2, 2]).astype(np.float32)
    yaw_delta[0] = 0.0

    # 8:74 = (T, 22, 3) local 3D positions (XZ centered at root, Y = height above floor)
    jpos = arr272[:, 8:74].reshape(T, 22, 3).astype(np.float32)
    # 74:140 = (T, 22, 3) local 3D frame-to-frame deltas
    jvel = arr272[:, 74:140].reshape(T, 22, 3).astype(np.float32) * fps

    root_y = jpos[:, 0, 1]
    root_vy = np.zeros(T, dtype=np.float32)
    root_vy[1:] = (root_y[1:] - root_y[:-1]) * fps
    local_vel = np.stack([local_dx * fps, root_vy, local_dz * fps], axis=-1)

    # 140:272 = (T, 22, 6) local SMPL rotations in row-6D -> col-6D
    rot_mats = row6d_to_mat(arr272[:, 140:272].reshape(T, 22, 6).astype(np.float64))
    col6d = mat_to_col6d(rot_mats).reshape(T, 132).astype(np.float32)

    # Foot contacts: [L_ankle(7), L_toe(10), R_ankle(8), R_toe(11)]
    foot_ids = [7, 10, 8, 11]
    foot_h = jpos[:, foot_ids, 1]
    foot_spd = np.linalg.norm(jvel[:, foot_ids, :], axis=-1)
    foot_contact = ((foot_spd < 0.18) & (foot_h < 0.12)).astype(np.float32)

    # End-effector hints: [L_foot(10), R_foot(11), L_wrist(20), R_wrist(21)]
    ee_ids = [10, 11, 20, 21]
    ee_h = jpos[:, ee_ids, 1]
    ee_v = np.linalg.norm(jvel[:, ee_ids, :], axis=-1)

    feats = np.concatenate([
        local_dx[:, None],
        local_dz[:, None],
        root_y[:, None],
        yaw_delta[:, None],
        local_vel,
        col6d,
        foot_contact,
        ee_h,
        ee_v,
    ], axis=-1).astype(np.float32)
    return feats


def infer_surface_mode(captions: List[str]) -> str:
    txt = " ".join(captions).lower()
    if any(k in txt for k in ("climb", "ladder", "wall")):
        return "window_edge_climb"
    if any(k in txt for k in ("jump", "leap", "hop", "fall")):
        return "airborne_jump"
    if any(k in txt for k in ("sit", "chair", "bench", "lie", "lying", "sleep", "kneel")):
        return "window_top"
    return "floor"


def load_humanml3d_captions(texts_dir: Path) -> Dict[str, List[str]]:
    caps: Dict[str, List[str]] = {}
    for txt_file in texts_dir.glob("*.txt"):
        clip_id = txt_file.stem
        lines = []
        for raw in txt_file.read_text(encoding="utf-8", errors="ignore").splitlines():
            clean = raw.split("#")[0].strip()
            if len(clean) >= 3:
                lines.append(clean)
        if lines:
            caps[clip_id] = lines
    return caps


def download_humanml3d(raw_dir: Path) -> Tuple[Path, Path]:
    from huggingface_hub import hf_hub_download

    raw_dir.mkdir(parents=True, exist_ok=True)
    motion_dir = raw_dir / "motion_data"
    texts_dir = raw_dir / "texts"

    if not motion_dir.exists() or len(list(motion_dir.glob("*.npy"))) < 1000:
        print("[DL] Downloading lxxiao/272-dim-HumanML3D motion_data.zip from Hugging Face...")
        zip_path = hf_hub_download(
            repo_id="lxxiao/272-dim-HumanML3D",
            filename="motion_data.zip",
            repo_type="dataset",
            local_dir=str(raw_dir),
        )
        print(f"[UNZIP] Extracting {zip_path}...")
        with zipfile.ZipFile(zip_path, "r") as zf:
            zf.extractall(raw_dir)
        # Find where .npy files landed
        if not motion_dir.exists():
            for p in raw_dir.rglob("*.npy"):
                motion_dir = p.parent
                break

    if not texts_dir.exists() or len(list(texts_dir.glob("*.txt"))) < 1000:
        print("[DL] Downloading HumanML3D English captions (texts.zip) from EricGuo5513/HumanML3D...")
        tz = raw_dir / "texts.zip"
        url = "https://raw.githubusercontent.com/EricGuo5513/HumanML3D/main/HumanML3D/texts.zip"
        urllib.request.urlretrieve(url, tz)
        with zipfile.ZipFile(tz, "r") as zf:
            zf.extractall(raw_dir)
        if not texts_dir.exists():
            for p in raw_dir.rglob("*.txt"):
                if p.stem.isdigit() or p.stem.startswith("M"):
                    texts_dir = p.parent
                    break

    return motion_dir, texts_dir


def _worker_convert(args_tuple):
    npy_path, out_feat_path = args_tuple
    try:
        arr = np.load(npy_path)
        feats = convert_272_to_151(arr)
        if feats is None:
            return None
        np.save(out_feat_path, feats)
        return (
            npy_path.stem,
            out_feat_path.name,
            int(feats.shape[0]),
            feats.sum(axis=0, dtype=np.float64),
            (feats.astype(np.float64) ** 2).sum(axis=0),
        )
    except Exception:
        return None


def main() -> None:
    parser = argparse.ArgumentParser(description="Download 30FPS HumanML3D + merge with Mixamo into datasets/unified.")
    parser.add_argument("--raw-dir", type=Path, default=Path("datasets/raw_humanml3d_272"))
    parser.add_argument("--mixamo-dir", type=Path, default=Path("datasets/mixamo_desktop"))
    parser.add_argument("--out-dir", type=Path, default=Path("datasets/unified"))
    parser.add_argument("--mixamo-upsample", type=int, default=8)
    parser.add_argument("--max-clips", type=int, default=0, help="0 = all clips")
    args = parser.parse_args()

    motion_dir, texts_dir = download_humanml3d(args.raw_dir)
    captions_map = load_humanml3d_captions(texts_dir)
    print(f"[OK] Loaded {len(captions_map)} caption files from {texts_dir}")

    args.out_dir.mkdir(parents=True, exist_ok=True)
    feat_dir = args.out_dir / "features"
    feat_dir.mkdir(parents=True, exist_ok=True)

    npy_files = sorted(motion_dir.glob("*.npy"))
    # Keep clips that have English text captions
    paired = [(p, feat_dir / f"humanml3d_{p.stem}.npy") for p in npy_files if p.stem in captions_map]
    if args.max_clips > 0:
        paired = paired[: args.max_clips]
    print(f"[CONVERT] Converting {len(paired)} 30FPS HumanML3D clips using {os.cpu_count()} CPUs...")

    sum_x = np.zeros(151, dtype=np.float64)
    sum_x2 = np.zeros(151, dtype=np.float64)
    total_frames = 0
    manifest_rows = []

    with ProcessPoolExecutor(max_workers=min(16, os.cpu_count() or 4)) as ex:
        for res in tqdm(ex.map(_worker_convert, paired, chunksize=64), total=len(paired), desc="HumanML3D -> 151-dim"):
            if res is None:
                continue
            cid, fname, nframes, sx, sx2 = res
            caps = captions_map[cid]
            sum_x += sx
            sum_x2 += sx2
            total_frames += nframes
            manifest_rows.append({
                "clip_id": cid,
                "dataset": "humanml3d",
                "feat_rel": f"features/{fname}",
                "feat_dim": 151,
                "num_frames": nframes,
                "fps": 30,
                "surface_mode": infer_surface_mode(caps),
                "captions": caps,
                "sample_weight": 1,
            })

    # Merge our 128 extracted Mixamo desktop-pet clips!
    from prepare_amass_humanml3d import clip_to_motor_and_local_joints

    mix_manifest = args.mixamo_dir / "manifest.jsonl"
    mix_count = 0
    if mix_manifest.exists():
        for line in mix_manifest.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            row = json.loads(line)
            npz_path = args.mixamo_dir / row["npz_rel"]
            if not npz_path.exists():
                continue
            feats, _ = clip_to_motor_and_local_joints(npz_path)
            fname = f"mixamo_desktop_{row['clip_id']}.npy"
            np.save(feat_dir / fname, feats)
            sum_x += feats.sum(axis=0, dtype=np.float64)
            sum_x2 += (feats.astype(np.float64) ** 2).sum(axis=0)
            total_frames += int(feats.shape[0])
            manifest_rows.append({
                "clip_id": row["clip_id"],
                "dataset": "mixamo_desktop",
                "feat_rel": f"features/{fname}",
                "feat_dim": 151,
                "num_frames": int(feats.shape[0]),
                "fps": 30,
                "surface_mode": row.get("surface_mode", "floor"),
                "captions": row.get("captions", ["a person moves naturally"]),
                "sample_weight": args.mixamo_upsample,
            })
            mix_count += 1

    mean = (sum_x / max(1, total_frames)).astype(np.float32)
    var = np.maximum(sum_x2 / max(1, total_frames) - mean.astype(np.float64) ** 2, 1e-6)
    std = np.sqrt(var).astype(np.float32)
    np.savez(args.out_dir / "norm_stats.npz", mean=mean, std=std, count=np.int64(total_frames))

    with (args.out_dir / "manifest.jsonl").open("w", encoding="utf-8") as f:
        for r in manifest_rows:
            f.write(json.dumps(r) + "\n")

    print(
        f"[DONE] Unified dataset ready: {len(manifest_rows)} clips "
        f"(HumanML3D={len(manifest_rows)-mix_count}, Mixamo={mix_count}), "
        f"{total_frames:,} frames ({total_frames/30/3600:.2f} hours of 30FPS motion!) -> {args.out_dir}"
    )


if __name__ == "__main__":
    main()
