#!/usr/bin/env python3
"""Extracts Mixamo .dae animation clips (e.g. from mac-pet's Assets.scnassets) into
canonical 30 FPS SMPL-22 motion sequences (.npz + manifest.jsonl) ready for
Stage 1 neural motor fine-tuning and Stage 2 MuJoCo physics tracking.

Output per clip (.npz):
  - root_pos:        (T, 3) float32 meters (Y-up, starts at X=0, Z=0)
  - smpl_quat_xyzw:  (T, 22, 4) float32 canonical SMPL T-pose local quaternions
  - smpl_rot6d:      (T, 22, 6) float32 continuous 6D rotation representation
  - joint_pos_m:     (T, 22, 3) float32 FK 3D joint positions in meters
  - foot_contact:    (T, 4) float32 [L_ankle, L_toe, R_ankle, R_toe] contact labels
  - fps:             int32 (30)

Zero runtime dependency on .dae clips after extraction!
"""

from __future__ import annotations

import argparse
import json
import re
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Dict, List, Tuple

import numpy as np
from scipy.spatial.transform import Rotation, Slerp
from tqdm import tqdm

COLLADA_NS = {"c": "http://www.collada.org/2005/11/COLLADASchema"}

# Rich domain captions for mac-pet's desktop-pet behaviors so CLIP + the motor model
# learn both general human movement (from AMASS/HumanML3D) and desktop-specific moves.
CAPTION_RULES: List[Tuple[str, List[str], str]] = [
    ("climbing-start", ["a person grabs a vertical edge and starts climbing up", "start climbing a window"], "window_edge_climb"),
    ("climbing-mid", ["a person climbs steadily upward along a vertical wall", "climbing up a window edge"], "window_edge_climb"),
    ("climbing-end", ["a person pulls themselves up over the top of a ledge", "finish climbing onto a window top"], "window_edge_climb"),
    ("climbing-rope", ["a person climbs up a vertical rope hand over hand", "rope climbing upward"], "window_edge_climb"),
    ("fast-run", ["a person sprints quickly forward", "fast run across the floor"], "floor"),
    ("slow-run", ["a person jogs forward at a relaxed pace", "slow run", "light jog"], "floor"),
    ("normal-walking", ["a person walks forward naturally", "normal walk"], "floor"),
    ("walking", ["a person walks forward steadily", "casual walking"], "floor"),
    ("left strafe", ["a person strafes walking to the left", "sidestep left"], "floor"),
    ("right strafe", ["a person strafes walking to the right", "sidestep right"], "floor"),
    ("left turn", ["a person turns 90 degrees to the left", "turn left"], "in_place"),
    ("right turn", ["a person turns 90 degrees to the right", "turn right"], "in_place"),
    ("jump-over", ["a person jumps forward over an obstacle", "leap over a ledge"], "airborne_jump"),
    ("jump", ["a person jumps up into the air and lands", "jump"], "airborne_jump"),
    ("falling-flat", ["a person falls through the air and lands on the ground", "falling"], "airborne_jump"),
    ("after-falling", ["a person recovers and stands back up after falling", "get up from landing"], "floor"),
    ("stand-to-sit-in-wall", ["a person sits down on the edge of a high ledge", "sit down on window top"], "window_top"),
    ("sit-to-stand-in-wall", ["a person stands up from sitting on a ledge", "stand up on window top"], "window_top"),
    ("enjoying-while-sitting", ["a person sits happily on a ledge swinging their legs", "perched sitting relaxed on a window"], "window_top"),
    ("sit-position", ["a person sits calmly in place", "sitting idle"], "window_top"),
    ("standing-up-down", ["a person transitions between sitting and standing", "sit to stand"], "floor"),
    ("lying-down", ["a person lies down to rest", "lie down"], "window_top"),
    ("laying-sleeping", ["a person lies curled up fast asleep breathing softly", "sleeping"], "window_top"),
    ("laying-idle", ["a person lies relaxed on their side idling", "resting lying down"], "window_top"),
    ("laying-nodding", ["a person nods gently while lying down", "sleepy nod"], "window_top"),
    ("bring-phone-to-hands", ["a person pulls a phone out of their pocket and holds it", "take out phone"], "in_place"),
    ("bring-phone-to-pocket", ["a person puts their phone back into their pocket", "put phone away"], "in_place"),
    ("texting-while-walking", ["a person walks forward while texting on a phone", "walk and text"], "floor"),
    ("texting", ["a person stands and texts on a phone with both hands", "texting on phone"], "in_place"),
    ("doublehand-wave", ["a person waves excitedly with both hands", "double hand wave hello"], "in_place"),
    ("onehand-wave", ["a person waves hello cheerfully with one hand", "wave hello"], "in_place"),
    ("pointing-gesture", ["a person points forward with one arm to show something", "point at target"], "in_place"),
    ("surprise", ["a person jumps back slightly in surprise", "surprised reaction"], "in_place"),
    ("angry", ["a person reacts angrily with frustrated gestures", "angry emotion"], "in_place"),
    ("thoughtful-head-nod", ["a person nods thoughtfully in agreement", "nod head"], "in_place"),
    ("yawn", ["a person stretches and yawns sleepily", "yawn"], "in_place"),
    ("arm-stretching", ["a person stretches their arms wide to relax", "arm stretch"], "in_place"),
    ("neck-stretching", ["a person rolls and stretches their neck", "neck stretch"], "in_place"),
    ("bored", ["a person shifts their weight looking bored", "bored idle"], "in_place"),
    ("thinking", ["a person pauses in deep thought", "thinking pose"], "in_place"),
    ("look-around", ["a person looks around curiously from side to side", "look around"], "in_place"),
    ("idle-looking", ["a person stands idling and glances around", "idle look"], "in_place"),
    ("neutral-idle", ["a person stands calmly breathing in neutral idle", "neutral idle"], "in_place"),
    ("standard-idle", ["a person stands relaxed in idle posture", "idle breathing"], "in_place"),
    ("breakdance", ["a person performs an energetic breakdance move", "breakdance"], "floor"),
    ("capoeira", ["a person performs a fluid capoeira martial arts dance move", "capoeira"], "floor"),
    ("samba", ["a person dances joyfully to samba rhythm", "samba dance"], "floor"),
    ("gangnam", ["a person dances enthusiastically in gangnam style", "fun dance"], "floor"),
]


def infer_captions_and_surface(rel_path: Path) -> Tuple[List[str], str]:
    low = rel_path.as_posix().lower()
    for needle, caps, mode in CAPTION_RULES:
        if needle in low:
            return caps, mode
    stem = re.sub(r"[^a-z0-9]+", " ", rel_path.stem.lower()).strip()
    return [f"a person performs {stem}", stem], "floor"


def rot_to_6d(R: np.ndarray) -> np.ndarray:
    """Convert (..., 3, 3) rotation matrices to continuous 6D (first two columns flattened)."""
    return np.concatenate([R[..., :, 0], R[..., :, 1]], axis=-1)


def rot6d_to_mat(r6: np.ndarray) -> np.ndarray:
    """Gram-Schmidt orthonormalization from (..., 6) to (..., 3, 3)."""
    a1 = r6[..., :3]
    a2 = r6[..., 3:6]
    b1 = a1 / (np.linalg.norm(a1, axis=-1, keepdims=True) + 1e-8)
    proj = np.sum(b1 * a2, axis=-1, keepdims=True) * b1
    b2 = a2 - proj
    b2 = b2 / (np.linalg.norm(b2, axis=-1, keepdims=True) + 1e-8)
    b3 = np.cross(b1, b2)
    return np.stack([b1, b2, b3], axis=-1)


def _ortho_rot_batch(m3: np.ndarray) -> np.ndarray:
    u, _, vt = np.linalg.svd(m3)
    r = u @ vt
    det = np.linalg.det(r)
    neg = det < 0
    if np.any(neg):
        u[neg, :, -1] *= -1
        r[neg] = u[neg] @ vt[neg]
    return r


def normalize_joint_name(raw: str) -> str:
    # Handle Mixamo prefixes like "mixamorig1_Hips", "mixamorig2_Spine", etc.
    return re.sub(r"mixamorig\d+_", "mixamorig_", raw)


def load_contract(contract_path: Path) -> dict:
    data = json.loads(contract_path.read_text(encoding="utf-8"))
    for j in data["joints"]:
        j["L0"] = Rotation.from_quat(j["bind_local_quat_xyzw"]).as_matrix()
        j["W0_p"] = Rotation.from_quat(j["bind_parent_world_quat_xyzw"]).as_matrix()
        j["T_j"] = Rotation.from_quat(j["tpose_world_delta_quat_xyzw"]).as_matrix()
        j["T_p"] = Rotation.from_quat(j["tpose_parent_delta_quat_xyzw"]).as_matrix()
        j["tpose_offset"] = np.array(j["tpose_offset_m"], dtype=np.float64)
    return data


def mixamo_local_to_smpl_local(L_j: np.ndarray, j_meta: dict) -> np.ndarray:
    """Exact inverse: Q_j = T_p @ W0_p @ (L_j @ L0^T) @ W0_p^T @ T_j^T."""
    delta_local = L_j @ j_meta["L0"].T
    world_delta = j_meta["W0_p"] @ delta_local @ j_meta["W0_p"].T
    return j_meta["T_p"] @ world_delta @ j_meta["T_j"].T


def smpl_local_to_mixamo_local(Q_j: np.ndarray, j_meta: dict) -> np.ndarray:
    """Exact forward retargeting: L_j = W0_p^T @ (T_p^T @ Q_j @ T_j) @ W0_p @ L0."""
    world_delta = j_meta["T_p"].T @ Q_j @ j_meta["T_j"]
    return (j_meta["W0_p"].T @ world_delta @ j_meta["W0_p"]) @ j_meta["L0"]


def smpl_fk(root_pos: np.ndarray, smpl_rot_mats: np.ndarray, contract: dict) -> np.ndarray:
    """Forward kinematics in canonical SMPL T-pose space -> (T, 22, 3) meters."""
    T = root_pos.shape[0]
    joints = contract["joints"]
    world_rot = np.zeros((T, 22, 3, 3), dtype=np.float64)
    world_pos = np.zeros((T, 22, 3), dtype=np.float64)
    for j in joints:
        idx = j["index"]
        p = j["parent_index"]
        if p < 0:
            world_rot[:, idx] = smpl_rot_mats[:, idx]
            world_pos[:, idx] = root_pos
        else:
            world_rot[:, idx] = world_rot[:, p] @ smpl_rot_mats[:, idx]
            off = j["tpose_offset"]
            world_pos[:, idx] = world_pos[:, p] + np.einsum("tij,j->ti", world_rot[:, p], off)
    return world_pos


def parse_dae_animation(dae_path: Path) -> Tuple[float, Dict[str, Tuple[np.ndarray, np.ndarray]]]:
    """Parses Collada <library_animations> -> unit_to_meters, {normalized_joint: (times, mats (K,4,4))}."""
    tree = ET.parse(dae_path)
    root = tree.getroot()
    unit_el = root.find(".//c:unit", COLLADA_NS)
    unit_to_meters = float(unit_el.attrib.get("meter", "0.01")) if unit_el is not None else 0.01

    tracks: Dict[str, Tuple[np.ndarray, np.ndarray]] = {}

    for anim in root.findall(".//c:library_animations//c:animation", COLLADA_NS):
        channel = anim.find("c:channel", COLLADA_NS)
        if channel is None:
            continue
        target = channel.attrib.get("target", "")
        if "/matrix" not in target and "/transform" not in target:
            continue
        raw_joint = target.split("/")[0]
        joint_name = normalize_joint_name(raw_joint)

        sources: Dict[str, np.ndarray] = {}
        for src in anim.findall("c:source", COLLADA_NS):
            fa = src.find("c:float_array", COLLADA_NS)
            if fa is not None and fa.text:
                sources[src.attrib["id"]] = np.fromstring(fa.text, sep=" ", dtype=np.float64)

        sampler = anim.find("c:sampler", COLLADA_NS)
        if sampler is None:
            continue
        in_id = out_id = None
        for inp in sampler.findall("c:input", COLLADA_NS):
            sem = inp.attrib.get("semantic", "")
            src_ref = inp.attrib.get("source", "").lstrip("#")
            if sem == "INPUT":
                in_id = src_ref
            elif sem == "OUTPUT":
                out_id = src_ref

        if in_id not in sources or out_id not in sources:
            continue
        times = sources[in_id]
        raw_mats = sources[out_id]
        if len(times) < 2 or len(raw_mats) != len(times) * 16:
            continue
        mats = raw_mats.reshape(len(times), 4, 4)
        tracks[joint_name] = (times, mats)

    return unit_to_meters, tracks


def extract_clip(
    dae_path: Path,
    contract: dict,
    target_fps: int = 30,
    verify_roundtrip: bool = False,
) -> Tuple[dict | None, float]:
    unit_m, tracks = parse_dae_animation(dae_path)
    if "mixamorig_Hips" not in tracks:
        return None, 0.0

    # Determine clip time span
    all_t0 = [t[0] for t, _ in tracks.values()]
    all_t1 = [t[-1] for t, _ in tracks.values()]
    t_start = max(0.0, float(min(all_t0)))
    t_end = float(max(all_t1))
    duration = t_end - t_start
    if duration < 0.05:
        return None, 0.0

    num_frames = max(2, int(round(duration * target_fps)) + 1)
    sample_times = np.linspace(t_start, t_end, num_frames, dtype=np.float64)

    smpl_mats = np.zeros((num_frames, 22, 3, 3), dtype=np.float64)
    smpl_quats = np.zeros((num_frames, 22, 4), dtype=np.float64)
    root_pos = np.zeros((num_frames, 3), dtype=np.float64)
    max_roundtrip_deg = 0.0

    for j in contract["joints"]:
        idx = j["index"]
        mix_name = j["mixamo_name"]
        if mix_name in tracks:
            times, mats = tracks[mix_name]
            # Deduplicate strictly increasing timestamps for SciPy Slerp
            _, uniq_idx = np.unique(times, return_index=True)
            times = times[uniq_idx]
            mats = mats[uniq_idx]
            clamped = np.clip(sample_times, times[0], times[-1])
            rots = Rotation.from_matrix(_ortho_rot_batch(mats[:, :3, :3]))
            if len(times) >= 2:
                interp_rots = Slerp(times, rots)(clamped).as_matrix()
            else:
                interp_rots = np.repeat(rots.as_matrix(), num_frames, axis=0)

            if idx == 0:
                pos_m = mats[:, :3, 3] * unit_m
                for c in range(3):
                    root_pos[:, c] = np.interp(clamped, times, pos_m[:, c])
        else:
            interp_rots = np.repeat(j["L0"][None, :, :], num_frames, axis=0)
            if idx == 0:
                root_pos[:, 1] = contract["standing_pelvis_height_m"]

        q_mats = mixamo_local_to_smpl_local(interp_rots, j)
        smpl_mats[:, idx] = q_mats
        smpl_quats[:, idx] = Rotation.from_matrix(q_mats).as_quat()

        if verify_roundtrip:
            reconstructed = smpl_local_to_mixamo_local(q_mats, j)
            diff = np.einsum("tij,tik->tjk", interp_rots, reconstructed)
            trace = np.clip(np.trace(diff, axis1=1, axis2=2), -1.0, 3.0)
            angles_deg = np.degrees(np.arccos(np.clip((trace - 1.0) * 0.5, -1.0, 1.0)))
            max_roundtrip_deg = max(max_roundtrip_deg, float(np.max(angles_deg)))

    # Center starting horizontal root at (0, 0) while preserving vertical motion
    root_pos[:, 0] -= root_pos[0, 0]
    root_pos[:, 2] -= root_pos[0, 2]

    joint_pos = smpl_fk(root_pos, smpl_mats, contract)

    # Shift Y so lowest foot touches Y = 0 on ground-based clips
    min_foot_y = float(np.percentile(joint_pos[:, [7, 8, 10, 11], 1], 5))
    if -0.35 < min_foot_y < 0.35:
        root_pos[:, 1] -= min_foot_y
        joint_pos[:, :, 1] -= min_foot_y

    # Foot contact detection: speed < 0.12 m/s AND height < 0.08 m
    foot_ids = [7, 10, 8, 11]  # L_ankle, L_toe, R_ankle, R_toe
    foot_pos = joint_pos[:, foot_ids, :]
    foot_vel = np.zeros_like(foot_pos)
    foot_vel[1:] = (foot_pos[1:] - foot_pos[:-1]) * target_fps
    foot_vel[0] = foot_vel[1]
    speed = np.linalg.norm(foot_vel, axis=-1)
    height = foot_pos[:, :, 1]
    foot_contact = ((speed < 0.12) & (height < 0.09)).astype(np.float32)

    clip_data = {
        "root_pos": root_pos.astype(np.float32),
        "smpl_quat_xyzw": smpl_quats.astype(np.float32),
        "smpl_rot6d": rot_to_6d(smpl_mats).astype(np.float32),
        "joint_pos_m": joint_pos.astype(np.float32),
        "foot_contact": foot_contact,
        "fps": np.int32(target_fps),
    }
    return clip_data, max_roundtrip_deg


def main() -> None:
    parser = argparse.ArgumentParser(description="Extract Mixamo .dae clips into SMPL-22 canonical .npz dataset.")
    parser.add_argument(
        "--source-dir",
        type=Path,
        default=Path("/Users/anuragsingh/Documents/GitHub/mac-pet/pet_app/pet_app/Assets.scnassets"),
    )
    parser.add_argument("--contract", type=Path, default=Path("shared/skeleton_contract.json"))
    parser.add_argument("--out-dir", type=Path, default=Path("datasets/mixamo_desktop"))
    parser.add_argument("--fps", type=int, default=30)
    parser.add_argument("--verify-roundtrip", action="store_true")
    args = parser.parse_args()

    contract = load_contract(args.contract)
    args.out_dir.mkdir(parents=True, exist_ok=True)
    clips_dir = args.out_dir / "clips"
    clips_dir.mkdir(parents=True, exist_ok=True)

    dae_files = sorted(p for p in args.source_dir.rglob("*.dae") if p.name != "character.dae")
    manifest_rows = []
    worst_roundtrip_deg = 0.0
    total_frames = 0
    skipped = []

    for dae_path in tqdm(dae_files, desc="Extracting Mixamo DAE → SMPL-22"):
        rel = dae_path.relative_to(args.source_dir)
        clip_id = re.sub(r"[^a-zA-Z0-9_-]+", "_", rel.with_suffix("").as_posix()).strip("_").lower()
        data, rt_err = extract_clip(dae_path, contract, target_fps=args.fps, verify_roundtrip=args.verify_roundtrip)
        if data is None:
            skipped.append(rel.as_posix())
            continue
        worst_roundtrip_deg = max(worst_roundtrip_deg, rt_err)
        out_npz = clips_dir / f"{clip_id}.npz"
        np.savez_compressed(out_npz, **data)

        captions, surface_mode = infer_captions_and_surface(rel)
        num_frames = int(data["root_pos"].shape[0])
        total_frames += num_frames
        manifest_rows.append({
            "clip_id": clip_id,
            "source_rel": rel.as_posix(),
            "npz_rel": f"clips/{clip_id}.npz",
            "num_frames": num_frames,
            "duration_sec": round(num_frames / float(args.fps), 3),
            "fps": args.fps,
            "surface_mode": surface_mode,
            "captions": captions,
        })

    manifest_path = args.out_dir / "manifest.jsonl"
    with manifest_path.open("w", encoding="utf-8") as f:
        for row in manifest_rows:
            f.write(json.dumps(row) + "\n")

    print(f"[OK] Extracted {len(manifest_rows)} clips ({total_frames} frames, {total_frames/args.fps:.1f}s) → {args.out_dir}")
    if skipped:
        print(f"[INFO] Skipped {len(skipped)} non-animated/invalid files: {skipped[:5]}")
    if args.verify_roundtrip:
        print(f"[VERIFY] Max SMPL ↔ Mixamo round-trip rotation error: {worst_roundtrip_deg:.6f} deg")
        assert worst_roundtrip_deg < 1e-2, f"Round-trip error too high: {worst_roundtrip_deg}"


if __name__ == "__main__":
    main()
