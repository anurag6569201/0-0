#!/usr/bin/env python3
"""Builds shared/skeleton_contract.json and training/physics/mushroom_humanoid.xml
directly from assets/mushroom/character.dae.

Key insight:
Mushroom's character.dae uses a Mixamo 65-joint rig in centimeters (Y_UP) with
arms pointing nearly straight down in bind pose (relaxed A-pose). Standard human
motion datasets (AMASS / HumanML3D / DART) use 22-joint SMPL in meters (Y_UP,
+Z forward) with a horizontal T-pose rest frame.

This script computes:
  1. Exact per-joint bind local & world rotation matrices from character.dae
  2. Exact T-pose world alignment offset per limb so SMPL identity pose maps to
     a clean T-pose on Mushroom, while preserving 100% lossless round-trip
     conversion for Mixamo .dae animations.
  3. A matched 22-joint MuJoCo MJCF physical humanoid (mushroom_humanoid.xml)
     for Stage 2 physics training on MI300X (MuJoCo MJX / Genesis) and 1:1
     deployment on Apple Silicon.
"""

from __future__ import annotations

import json
import math
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Dict, List, Tuple

import numpy as np
from scipy.spatial.transform import Rotation

COLLADA_NS = {"c": "http://www.collada.org/2005/11/COLLADASchema"}

# Exact 1:1 mapping between SMPL-22 body joints and Mushroom's Mixamo rig.
# Format: (smpl_index, smpl_name, mixamo_name, smpl_parent_index, tpose_child_dir_or_None)
SMPL22_SPEC: List[Tuple[int, str, str, int, Tuple[float, float, float] | None]] = [
    (0,  "pelvis",         "mixamorig_Hips",          -1, (0.0,  1.0, 0.0)),
    (1,  "left_hip",       "mixamorig_LeftUpLeg",      0, (0.0, -1.0, 0.0)),
    (2,  "right_hip",      "mixamorig_RightUpLeg",     0, (0.0, -1.0, 0.0)),
    (3,  "spine1",         "mixamorig_Spine",          0, (0.0,  1.0, 0.0)),
    (4,  "left_knee",      "mixamorig_LeftLeg",        1, (0.0, -1.0, 0.0)),
    (5,  "right_knee",     "mixamorig_RightLeg",       2, (0.0, -1.0, 0.0)),
    (6,  "spine2",         "mixamorig_Spine1",         3, (0.0,  1.0, 0.0)),
    (7,  "left_ankle",     "mixamorig_LeftFoot",       4, (0.0,  0.0, 1.0)),
    (8,  "right_ankle",    "mixamorig_RightFoot",      5, (0.0,  0.0, 1.0)),
    (9,  "spine3",         "mixamorig_Spine2",         6, (0.0,  1.0, 0.0)),
    (10, "left_foot",      "mixamorig_LeftToeBase",    7, None),
    (11, "right_foot",     "mixamorig_RightToeBase",   8, None),
    (12, "neck",           "mixamorig_Neck",           9, (0.0,  1.0, 0.0)),
    (13, "left_collar",    "mixamorig_LeftShoulder",   9, (1.0,  0.0, 0.0)),
    (14, "right_collar",   "mixamorig_RightShoulder",  9, (-1.0, 0.0, 0.0)),
    (15, "head",           "mixamorig_Head",          12, (0.0,  1.0, 0.0)),
    (16, "left_shoulder",  "mixamorig_LeftArm",       13, (1.0,  0.0, 0.0)),
    (17, "right_shoulder", "mixamorig_RightArm",      14, (-1.0, 0.0, 0.0)),
    (18, "left_elbow",     "mixamorig_LeftForeArm",   16, (1.0,  0.0, 0.0)),
    (19, "right_elbow",    "mixamorig_RightForeArm",  17, (-1.0, 0.0, 0.0)),
    (20, "left_wrist",     "mixamorig_LeftHand",      18, None),
    (21, "right_wrist",    "mixamorig_RightHand",     19, None),
]

PRIMARY_CHILD_FOR_ALIGN: Dict[str, str] = {
    "mixamorig_LeftArm": "mixamorig_LeftForeArm",
    "mixamorig_LeftForeArm": "mixamorig_LeftHand",
    "mixamorig_RightArm": "mixamorig_RightForeArm",
    "mixamorig_RightForeArm": "mixamorig_RightHand",
}


def _parse_mat4(node: ET.Element) -> np.ndarray:
    m = node.find("c:matrix", COLLADA_NS)
    if m is None or not m.text:
        return np.eye(4, dtype=np.float64)
    return np.array([float(x) for x in m.text.split()], dtype=np.float64).reshape(4, 4)


def _ortho_rot(mat3: np.ndarray) -> np.ndarray:
    """Polar decomposition to extract pure SO(3) rotation from an affine 3x3 block."""
    u, _, vt = np.linalg.svd(mat3)
    r = u @ vt
    if np.linalg.det(r) < 0:
        u[:, -1] *= -1
        r = u @ vt
    return r


def _rotation_between(v_from: np.ndarray, v_to: np.ndarray) -> np.ndarray:
    """Minimal rotation matrix R such that R @ v_from == v_to."""
    a = v_from / (np.linalg.norm(v_from) + 1e-12)
    b = v_to / (np.linalg.norm(v_to) + 1e-12)
    dot = float(np.clip(np.dot(a, b), -1.0, 1.0))
    if dot > 1.0 - 1e-8:
        return np.eye(3, dtype=np.float64)
    if dot < -1.0 + 1e-8:
        # 180-degree rotation around an orthogonal axis
        axis = np.cross(a, np.array([0.0, 0.0, 1.0]))
        if np.linalg.norm(axis) < 1e-4:
            axis = np.cross(a, np.array([0.0, 1.0, 0.0]))
        axis = axis / np.linalg.norm(axis)
        return Rotation.from_rotvec(axis * math.pi).as_matrix()
    axis = np.cross(a, b)
    angle = math.acos(dot)
    return Rotation.from_rotvec((axis / np.linalg.norm(axis)) * angle).as_matrix()


def parse_character_bind_pose(dae_path: Path) -> Tuple[float, Dict[str, dict]]:
    tree = ET.parse(dae_path)
    root = tree.getroot()
    unit_el = root.find(".//c:unit", COLLADA_NS)
    unit_to_meters = float(unit_el.attrib.get("meter", "0.01")) if unit_el is not None else 0.01

    nodes: Dict[str, dict] = {}

    def walk(el: ET.Element, parent_name: str | None, parent_world: np.ndarray) -> None:
        local = _parse_mat4(el)
        world = parent_world @ local
        name = el.attrib.get("name", "")
        if name:
            nodes[name] = {
                "parent": parent_name,
                "local_mat": local,
                "world_mat": world,
                "local_rot": _ortho_rot(local[:3, :3]),
                "world_rot": _ortho_rot(world[:3, :3]),
                "local_pos": local[:3, 3].copy(),
                "world_pos": world[:3, 3].copy(),
            }
        for child in el.findall("c:node", COLLADA_NS):
            walk(child, name or parent_name, world)

    for top in root.findall(".//c:visual_scene/c:node", COLLADA_NS):
        walk(top, None, np.eye(4, dtype=np.float64))

    return unit_to_meters, nodes


def build_contract(dae_path: Path) -> dict:
    unit_to_meters, nodes = parse_character_bind_pose(dae_path)

    # Verify all 22 joints exist
    for _, smpl_name, mix_name, _, _ in SMPL22_SPEC:
        if mix_name not in nodes:
            raise KeyError(f"Missing expected Mixamo joint '{mix_name}' for SMPL '{smpl_name}' in {dae_path}")

    # Compute world-space T-pose delta rotations for arm joints whose bind pose is A-pose.
    # For non-arm joints, Mushroom's bind pose is already upright/aligned, so tpose_delta = I.
    tpose_world_delta: Dict[str, np.ndarray] = {m: np.eye(3, dtype=np.float64) for _, _, m, _, _ in SMPL22_SPEC}
    spec_by_mix = {m: item for item in SMPL22_SPEC for m in [item[2]]}

    # Propagate arm alignment down LeftArm -> LeftForeArm and RightArm -> RightForeArm
    for arm_root, forearm in [("mixamorig_LeftArm", "mixamorig_LeftForeArm"),
                              ("mixamorig_RightArm", "mixamorig_RightForeArm")]:
        target_dir = np.array(spec_by_mix[arm_root][4], dtype=np.float64)
        p_arm = nodes[arm_root]["world_pos"]
        p_fore = nodes[forearm]["world_pos"]
        r_arm = _rotation_between(p_fore - p_arm, target_dir)
        tpose_world_delta[arm_root] = r_arm
        # Also align forearm (accounting for upper arm rotation)
        hand = PRIMARY_CHILD_FOR_ALIGN[forearm]
        p_hand = nodes[hand]["world_pos"]
        rotated_fore_dir = r_arm @ (p_hand - p_fore)
        r_fore = _rotation_between(rotated_fore_dir, target_dir)
        tpose_world_delta[forearm] = r_fore @ r_arm
        tpose_world_delta[hand] = tpose_world_delta[forearm]

    # Build per-joint contract entries
    # Convention:
    #   Let L0_j = bind_local_rot[j], W0_p = bind_world_rot[parent(j)] (I for root).
    #   For canonical SMPL local rotation Q_j (in Y-up, Z-forward world-aligned frame),
    #   the exact Mushroom local rotation matrix is:
    #       L_j = W0_p^T @ (T_p^T @ Q_j @ T_j) @ W0_p @ L0_j
    #   where T_j = tpose_world_delta[j] maps Mushroom's A-pose bone into SMPL T-pose.
    #   Check: when Q_j = I for all j, Mushroom's posed world rotation becomes
    #       W_j = T_j @ W0_j  (exact horizontal T-pose!).
    #   And for inverse extraction from Mixamo DAE local rotation L_j:
    #       Q_j = T_p @ W0_p @ (L_j @ L0_j^T) @ W0_p^T @ T_j^T
    #   Notice: round-trip L -> Q -> L is mathematically exact to machine precision!
    joints_out = []
    hip_pos_m = nodes["mixamorig_Hips"]["world_pos"] * unit_to_meters
    foot_y_m = min(
        nodes["mixamorig_LeftToeBase"]["world_pos"][1],
        nodes["mixamorig_RightToeBase"]["world_pos"][1],
    ) * unit_to_meters
    head_y_m = nodes["mixamorig_Head"]["world_pos"][1] * unit_to_meters

    for idx, smpl_name, mix_name, parent_idx, _ in SMPL22_SPEC:
        info = nodes[mix_name]
        parent_mix = SMPL22_SPEC[parent_idx][2] if parent_idx >= 0 else None
        w0_parent = nodes[parent_mix]["world_rot"] if parent_mix is not None else np.eye(3, dtype=np.float64)
        l0 = info["local_rot"]
        t_j = tpose_world_delta[mix_name]
        t_p = tpose_world_delta[parent_mix] if parent_mix is not None else np.eye(3, dtype=np.float64)

        # World offset in canonical T-pose (meters) for FK and MuJoCo body generation
        if parent_mix is None:
            tpose_offset_m = np.array([0.0, float(hip_pos_m[1] - foot_y_m), 0.0], dtype=np.float64)
        else:
            raw_vec_m = (info["world_pos"] - nodes[parent_mix]["world_pos"]) * unit_to_meters
            tpose_offset_m = t_p @ raw_vec_m

        joints_out.append({
            "index": idx,
            "smpl_name": smpl_name,
            "mixamo_name": mix_name,
            "parent_index": parent_idx,
            "bind_local_pos_cm": [round(float(x), 6) for x in info["local_pos"]],
            "tpose_offset_m": [round(float(x), 6) for x in tpose_offset_m],
            # Quaternions stored as [x, y, z, w] (SciPy & SceneKit SCNQuaternion convention!)
            "bind_local_quat_xyzw": [round(float(x), 7) for x in Rotation.from_matrix(l0).as_quat()],
            "bind_parent_world_quat_xyzw": [round(float(x), 7) for x in Rotation.from_matrix(w0_parent).as_quat()],
            "tpose_world_delta_quat_xyzw": [round(float(x), 7) for x in Rotation.from_matrix(t_j).as_quat()],
            "tpose_parent_delta_quat_xyzw": [round(float(x), 7) for x in Rotation.from_matrix(t_p).as_quat()],
        })

    return {
        "version": 1,
        "character": "mushroom",
        "source_dae": "assets/mushroom/character.dae",
        "up_axis": "Y_UP",
        "forward_axis": "+Z",
        "unit_to_meters": unit_to_meters,
        "standing_pelvis_height_m": round(float(hip_pos_m[1] - foot_y_m), 5),
        "character_height_m": round(float(head_y_m - foot_y_m + 0.14), 5),
        "fps_canonical": 30,
        "num_joints": len(joints_out),
        "quaternion_order": "xyzw",
        "joints": joints_out,
    }


def write_mujoco_xml(contract: dict, out_path: Path) -> None:
    """Generates a clean 22-joint MuJoCo MJCF humanoid matching Mushroom's exact proportions.
    MuJoCo uses Z-up, so we map SMPL (x, y_up, z_fwd) -> MuJoCo (x, -z_fwd, y_up) or
    (z_fwd, x_left, y_up) so +X is forward and +Z is up (standard MuJoCo humanoid convention).
    """
    joints = contract["joints"]
    children: Dict[int, List[dict]] = {j["index"]: [] for j in joints}
    for j in joints:
        if j["parent_index"] >= 0:
            children[j["parent_index"]].append(j)

    def smpl_to_mj(v: List[float]) -> Tuple[float, float, float]:
        # SMPL (+X left, +Y up, +Z forward) -> MuJoCo (+X forward, +Y left, +Z up)
        return (v[2], v[0], v[1])

    radius_map = {
        "pelvis": 0.085, "spine1": 0.078, "spine2": 0.082, "spine3": 0.085,
        "neck": 0.045, "head": 0.095,
        "left_collar": 0.042, "right_collar": 0.042,
        "left_shoulder": 0.042, "right_shoulder": 0.042,
        "left_elbow": 0.036, "right_elbow": 0.036,
        "left_wrist": 0.032, "right_wrist": 0.032,
        "left_hip": 0.055, "right_hip": 0.055,
        "left_knee": 0.045, "right_knee": 0.045,
        "left_ankle": 0.038, "right_ankle": 0.038,
        "left_foot": 0.032, "right_foot": 0.032,
    }

    actuators: List[str] = []

    def emit_body(j: dict, indent: int) -> List[str]:
        pad = "  " * indent
        name = j["smpl_name"]
        pos = smpl_to_mj(j["tpose_offset_m"])
        lines = [f'{pad}<body name="{name}" pos="{pos[0]:.4f} {pos[1]:.4f} {pos[2]:.4f}">']
        if j["index"] == 0:
            lines.append(f'{pad}  <freejoint name="root"/>')
        else:
            for axis_name, axis_vec in [("x", "1 0 0"), ("y", "0 1 0"), ("z", "0 0 1")]:
                jname = f"{name}_{axis_name}"
                lines.append(
                    f'{pad}  <joint name="{jname}" type="hinge" axis="{axis_vec}" '
                    f'range="-135 135" damping="2.5" armature="0.02"/>'
                )
                actuators.append(f'    <motor name="act_{jname}" joint="{jname}" gear="60"/>')

        r = radius_map.get(name, 0.04)
        kids = children[j["index"]]
        if kids:
            for k in kids:
                kpos = smpl_to_mj(k["tpose_offset_m"])
                dist = math.sqrt(sum(c * c for c in kpos))
                if dist > 0.015:
                    lines.append(
                        f'{pad}  <geom name="geom_{name}_to_{k["smpl_name"]}" type="capsule" '
                        f'fromto="0 0 0 {kpos[0]:.4f} {kpos[1]:.4f} {kpos[2]:.4f}" size="{r:.4f}"/>'
                    )
        else:
            lines.append(f'{pad}  <geom name="geom_{name}" type="sphere" size="{r:.4f}"/>')

        for k in kids:
            lines.extend(emit_body(k, indent + 1))

        lines.append(f"{pad}</body>")
        return lines

    body_lines = emit_body(joints[0], 2)

    xml = "\n".join([
        '<!-- Auto-generated from assets/mushroom/character.dae by build_skeleton_contract.py -->',
        '<mujoco model="mushroom_humanoid">',
        '  <compiler angle="degree" inertiafromgeom="true"/>',
        '  <option timestep="0.004" iterations="4" ls_iterations="8" gravity="0 0 -9.81"/>',
        '  <default>',
        '    <geom condim="3" friction="1.0 0.05 0.01" rgba="0.82 0.45 0.35 1.0" density="1000"/>',
        '    <motor ctrllimited="true" ctrlrange="-1.0 1.0"/>',
        '  </default>',
        '  <worldbody>',
        '    <geom name="desktop_floor" type="plane" size="20 20 0.1" rgba="0.2 0.2 0.25 1"/>',
        '    <!-- Dynamic macOS CGWindow colliders are updated here at runtime -->',
        '    <body name="window_ledge_0" mocap="true" pos="0.8 0.0 0.6">',
        '      <geom name="window_box_0" type="box" size="0.15 0.6 0.6" rgba="0.3 0.5 0.8 0.5"/>',
        '    </body>',
        *body_lines,
        '  </worldbody>',
        '  <actuator>',
        *actuators,
        '  </actuator>',
        '</mujoco>',
        '',
    ])
    out_path.write_text(xml, encoding="utf-8")


def main() -> None:
    repo = Path(__file__).resolve().parents[2]
    dae_path = repo / "assets" / "mushroom" / "character.dae"
    contract_path = repo / "shared" / "skeleton_contract.json"
    mjcf_path = repo / "training" / "physics" / "mushroom_humanoid.xml"

    contract = build_contract(dae_path)
    contract_path.write_text(json.dumps(contract, indent=2) + "\n", encoding="utf-8")
    write_mujoco_xml(contract, mjcf_path)

    print(f"[OK] Wrote {contract_path} ({contract['num_joints']} joints, height={contract['character_height_m']}m)")
    print(f"[OK] Wrote {mjcf_path}")


if __name__ == "__main__":
    main()
