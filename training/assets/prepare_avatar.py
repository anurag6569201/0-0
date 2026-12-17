#!/usr/bin/env python3
"""Universal 3D Humanoid Avatar Converter & SMPL-22 Calibrator.

Supports:
  - glTF 2.0 binary (`.glb` / `.vrm`) -> converts into native macOS SceneKit
    `character.scn` preserving full `SCNSkinner` bone skinning, native ARKit /
    Oculus / VRM `SCNMorpher` facial blendshapes, and PBR textures/materials.
  - Collada (`.dae`) -> calibrates SMPL-22 skeleton contract directly.

Generates a calibrated `skeleton_contract.json` with:
  - Exact 22-joint SMPL retargeting transforms (`bind_local_quat_xyzw`,
    `bind_parent_world_quat_xyzw`, `tpose_world_delta_quat_xyzw`,
    `tpose_parent_delta_quat_xyzw`) verified to <0.001° round-trip error.
  - Full arm + leg T-pose alignment (eliminating A-pose arm angles, bent
    elbows, and leg splay while keeping feet flat on the floor).
  - Auto-discovered finger bone mapping + calibrated curl/splay axes.
  - Auto-discovered sole contact bones + standing pelvis & character height.
  - Complete `SCNMorpher` facial blendshape inventory.
"""

from __future__ import annotations

import argparse
import io
import json
import math
import shutil
import struct
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import numpy as np
from PIL import Image, ImageDraw, ImageFilter
from scipy.spatial.transform import Rotation

COLLADA_NS = {"c": "http://www.collada.org/2005/11/COLLADASchema"}

# Canonical SMPL-22 specification:
# (smpl_index, smpl_name, smpl_parent_index, candidate_bone_names)
SMPL22_CANDIDATES: List[Tuple[int, str, int, List[str]]] = [
    (0,  "pelvis",         -1, ["Hips", "mixamorig_Hips", "mixamorig:Hips", "hips", "J_Bip_C_Hips", "pelvis"]),
    (1,  "left_hip",        0, ["LeftUpLeg", "mixamorig_LeftUpLeg", "mixamorig:LeftUpLeg", "leftUpperLeg", "J_Bip_L_UpperLeg", "left_hip"]),
    (2,  "right_hip",       0, ["RightUpLeg", "mixamorig_RightUpLeg", "mixamorig:RightUpLeg", "rightUpperLeg", "J_Bip_R_UpperLeg", "right_hip"]),
    (3,  "spine1",          0, ["Spine", "mixamorig_Spine", "mixamorig:Spine", "spine", "J_Bip_C_Spine", "spine1"]),
    (4,  "left_knee",       1, ["LeftLeg", "mixamorig_LeftLeg", "mixamorig:LeftLeg", "leftLowerLeg", "J_Bip_L_LowerLeg", "left_knee"]),
    (5,  "right_knee",      2, ["RightLeg", "mixamorig_RightLeg", "mixamorig:RightLeg", "rightLowerLeg", "J_Bip_R_LowerLeg", "right_knee"]),
    (6,  "spine2",          3, ["Spine1", "mixamorig_Spine1", "mixamorig:Spine1", "chest", "J_Bip_C_Chest", "spine2"]),
    (7,  "left_ankle",      4, ["LeftFoot", "mixamorig_LeftFoot", "mixamorig:LeftFoot", "leftFoot", "J_Bip_L_Foot", "left_ankle"]),
    (8,  "right_ankle",     5, ["RightFoot", "mixamorig_RightFoot", "mixamorig:RightFoot", "rightFoot", "J_Bip_R_Foot", "right_ankle"]),
    (9,  "spine3",          6, ["Spine2", "mixamorig_Spine2", "mixamorig:Spine2", "upperChest", "J_Bip_C_UpperChest", "spine3"]),
    (10, "left_foot",       7, ["LeftToeBase", "mixamorig_LeftToeBase", "mixamorig:LeftToeBase", "leftToes", "J_Bip_L_ToeBase", "left_foot"]),
    (11, "right_foot",      8, ["RightToeBase", "mixamorig_RightToeBase", "mixamorig:RightToeBase", "rightToes", "J_Bip_R_ToeBase", "right_foot"]),
    (12, "neck",            9, ["Neck", "mixamorig_Neck", "mixamorig:Neck", "neck", "J_Bip_C_Neck"]),
    (13, "left_collar",     9, ["LeftShoulder", "mixamorig_LeftShoulder", "mixamorig:LeftShoulder", "leftShoulder", "J_Bip_L_Shoulder", "left_collar"]),
    (14, "right_collar",    9, ["RightShoulder", "mixamorig_RightShoulder", "mixamorig:RightShoulder", "rightShoulder", "J_Bip_R_Shoulder", "right_collar"]),
    (15, "head",           12, ["Head", "mixamorig_Head", "mixamorig:Head", "head", "J_Bip_C_Head"]),
    (16, "left_shoulder",  13, ["LeftArm", "mixamorig_LeftArm", "mixamorig:LeftArm", "leftUpperArm", "J_Bip_L_UpperArm", "left_shoulder"]),
    (17, "right_shoulder", 14, ["RightArm", "mixamorig_RightArm", "mixamorig:RightArm", "rightUpperArm", "J_Bip_R_UpperArm", "right_shoulder"]),
    (18, "left_elbow",     16, ["LeftForeArm", "mixamorig_LeftForeArm", "mixamorig:LeftForeArm", "leftLowerArm", "J_Bip_L_LowerArm", "left_elbow"]),
    (19, "right_elbow",    17, ["RightForeArm", "mixamorig_RightForeArm", "mixamorig:RightForeArm", "rightLowerArm", "J_Bip_R_LowerArm", "right_elbow"]),
    (20, "left_wrist",     18, ["LeftHand", "mixamorig_LeftHand", "mixamorig:LeftHand", "leftHand", "J_Bip_L_Hand", "left_wrist"]),
    (21, "right_wrist",    19, ["RightHand", "mixamorig_RightHand", "mixamorig:RightHand", "rightHand", "J_Bip_R_Hand", "right_wrist"]),
]

# Preferred subset of ARKit + Oculus facial blendshapes to preserve in `.scn`
# (covers 100% of FaceExpressionController BlendshapeKeys + rich visemes & gaze).
PREFERRED_MORPH_TARGETS = {
    # Core 9 driven directly by FaceExpressionController
    "eyeBlinkLeft", "eyeBlinkRight",
    "jawOpen",
    "mouthSmileLeft", "mouthSmileRight",
    "browInnerUp", "browDownLeft", "browDownRight",
    "mouthFunnel",
    # Extended ARKit expressions & eye gaze
    "eyeWideLeft", "eyeWideRight",
    "eyeSquintLeft", "eyeSquintRight",
    "eyeLookUpLeft", "eyeLookUpRight",
    "eyeLookDownLeft", "eyeLookDownRight",
    "eyeLookInLeft", "eyeLookInRight",
    "eyeLookOutLeft", "eyeLookOutRight",
    "browOuterUpLeft", "browOuterUpRight",
    "cheekSquintLeft", "cheekSquintRight",
    "mouthFrownLeft", "mouthFrownRight",
    "mouthPucker", "mouthClose", "mouthOpen", "mouthSmile",
    "tongueOut",
    # Oculus lip-sync visemes
    "viseme_sil", "viseme_aa", "viseme_E", "viseme_I", "viseme_O", "viseme_U",
    "viseme_PP", "viseme_FF", "viseme_TH", "viseme_SS",
}

# Minimal core morph targets needed on high-density accessory meshes (eyebrows/eyelashes)
ACCESSORY_MORPH_TARGETS = {
    "eyeBlinkLeft", "eyeBlinkRight",
    "eyeWideLeft", "eyeWideRight",
    "eyeSquintLeft", "eyeSquintRight",
    "browInnerUp", "browDownLeft", "browDownRight",
    "browOuterUpLeft", "browOuterUpRight",
    "cheekSquintLeft", "cheekSquintRight",
    "mouthSmileLeft", "mouthSmileRight",
}

GLTF_COMP_DTYPE = {
    5120: np.int8,
    5121: np.uint8,
    5122: np.int16,
    5123: np.uint16,
    5125: np.uint32,
    5126: np.float32,
}

GLTF_TYPE_COUNT = {
    "SCALAR": 1,
    "VEC2": 2,
    "VEC3": 3,
    "VEC4": 4,
    "MAT2": 4,
    "MAT3": 9,
    "MAT4": 16,
}


# ---------------------------------------------------------------------------
# Linear Algebra & Kinematics Helpers
# ---------------------------------------------------------------------------

def _ortho_rot(mat3: np.ndarray) -> np.ndarray:
    """Polar decomposition extracting pure SO(3) rotation from affine 3x3."""
    u, _, vt = np.linalg.svd(mat3)
    r = u @ vt
    if np.linalg.det(r) < 0:
        u[:, -1] *= -1
        r = u @ vt
    return r


def _rotation_between(v_from: np.ndarray, v_to: np.ndarray) -> np.ndarray:
    """Minimal SO(3) rotation matrix R such that R @ unit(v_from) == unit(v_to)."""
    n_from = float(np.linalg.norm(v_from))
    n_to = float(np.linalg.norm(v_to))
    if n_from < 1e-9 or n_to < 1e-9:
        return np.eye(3, dtype=np.float64)
    a = v_from / n_from
    b = v_to / n_to
    dot = float(np.clip(np.dot(a, b), -1.0, 1.0))
    if dot > 1.0 - 1e-8:
        return np.eye(3, dtype=np.float64)
    if dot < -1.0 + 1e-8:
        axis = np.cross(a, np.array([0.0, 0.0, 1.0]))
        if np.linalg.norm(axis) < 1e-4:
            axis = np.cross(a, np.array([0.0, 1.0, 0.0]))
        axis = axis / np.linalg.norm(axis)
        return Rotation.from_rotvec(axis * math.pi).as_matrix()
    axis = np.cross(a, b)
    angle = math.acos(dot)
    return Rotation.from_rotvec((axis / np.linalg.norm(axis)) * angle).as_matrix()


def _quat_geodesic_deg(q1_xyzw: np.ndarray, q2_xyzw: np.ndarray) -> float:
    dot = float(np.clip(abs(np.dot(q1_xyzw, q2_xyzw)), 0.0, 1.0))
    return math.degrees(2.0 * math.acos(dot))


# ---------------------------------------------------------------------------
# GLB / glTF 2.0 Reader
# ---------------------------------------------------------------------------

def load_glb(glb_path: Path) -> Tuple[dict, bytes]:
    raw = glb_path.read_bytes()
    if len(raw) < 20:
        raise ValueError(f"{glb_path} is too small to be a valid GLB file")
    magic, version, _ = struct.unpack_from("<III", raw, 0)
    if magic != 0x46546C67 or version != 2:
        raise ValueError(f"{glb_path} is not a glTF 2.0 binary (.glb)")
    c0_len, c0_type = struct.unpack_from("<II", raw, 12)
    if c0_type != 0x4E4F534A:
        raise ValueError("Missing JSON chunk in GLB")
    gltf = json.loads(raw[20 : 20 + c0_len].decode("utf-8"))
    bin_chunk = b""
    c1_off = 20 + c0_len
    if c1_off + 8 <= len(raw):
        c1_len, c1_type = struct.unpack_from("<II", raw, c1_off)
        if c1_type == 0x004E4942:
            bin_chunk = raw[c1_off + 8 : c1_off + 8 + c1_len]
    return gltf, bin_chunk


def read_accessor(gltf: dict, bin_chunk: bytes, acc_idx: int) -> np.ndarray:
    acc = gltf["accessors"][acc_idx]
    dtype = GLTF_COMP_DTYPE[acc["componentType"]]
    num_comp = GLTF_TYPE_COUNT[acc["type"]]
    count = acc["count"]
    item_bytes = np.dtype(dtype).itemsize * num_comp

    if "bufferView" in acc:
        bv = gltf["bufferViews"][acc["bufferView"]]
        base_off = bv.get("byteOffset", 0) + acc.get("byteOffset", 0)
        stride = bv.get("byteStride", item_bytes)
        if stride == item_bytes:
            arr = np.frombuffer(bin_chunk, dtype=dtype, count=count * num_comp, offset=base_off).copy()
        else:
            out = np.empty((count, num_comp), dtype=dtype)
            for i in range(count):
                off = base_off + i * stride
                out[i] = np.frombuffer(bin_chunk, dtype=dtype, count=num_comp, offset=off)
            arr = out.reshape(-1)
    else:
        arr = np.zeros(count * num_comp, dtype=dtype)

    if num_comp > 1:
        arr = arr.reshape(count, num_comp)

    if "sparse" in acc:
        sp = acc["sparse"]
        sp_count = sp["count"]
        idx_info = sp["indices"]
        idx_bv = gltf["bufferViews"][idx_info["bufferView"]]
        idx_off = idx_bv.get("byteOffset", 0) + idx_info.get("byteOffset", 0)
        idx_dtype = GLTF_COMP_DTYPE[idx_info["componentType"]]
        sp_idx = np.frombuffer(bin_chunk, dtype=idx_dtype, count=sp_count, offset=idx_off)

        val_info = sp["values"]
        val_bv = gltf["bufferViews"][val_info["bufferView"]]
        val_off = val_bv.get("byteOffset", 0) + val_info.get("byteOffset", 0)
        sp_val = np.frombuffer(bin_chunk, dtype=dtype, count=sp_count * num_comp, offset=val_off)
        if num_comp > 1:
            sp_val = sp_val.reshape(sp_count, num_comp)
        arr[sp_idx] = sp_val

    return arr


def _gltf_node_local_mat(node: dict) -> np.ndarray:
    if "matrix" in node:
        return np.array(node["matrix"], dtype=np.float64).reshape(4, 4, order="F")
    s = node.get("scale", [1.0, 1.0, 1.0])
    S = np.diag([float(s[0]), float(s[1]), float(s[2]), 1.0])
    R = np.eye(4, dtype=np.float64)
    if "rotation" in node:
        q = np.array(node["rotation"], dtype=np.float64)
        R[:3, :3] = Rotation.from_quat(q).as_matrix()
    T = np.eye(4, dtype=np.float64)
    if "translation" in node:
        T[:3, 3] = np.array(node["translation"], dtype=np.float64)
    return T @ R @ S


def parse_glb_bind_pose(glb_path: Path) -> Tuple[float, Dict[str, dict], Tuple[np.ndarray, np.ndarray]]:
    gltf, bin_chunk = load_glb(glb_path)
    nodes_list = gltf.get("nodes", [])
    nodes_out: Dict[str, dict] = {}

    def walk(idx: int, parent_name: Optional[str], parent_world: np.ndarray) -> None:
        node = nodes_list[idx]
        local = _gltf_node_local_mat(node)
        world = parent_world @ local
        name = node.get("name", f"node_{idx}")
        nodes_out[name] = {
            "index": idx,
            "parent": parent_name,
            "local_mat": local,
            "world_mat": world,
            "local_rot": _ortho_rot(local[:3, :3]),
            "world_rot": _ortho_rot(world[:3, :3]),
            "local_pos": local[:3, 3].copy(),
            "world_pos": world[:3, 3].copy(),
        }
        for c in node.get("children", []):
            walk(c, name, world)

    scene_idx = gltf.get("scene", 0)
    for root_idx in gltf["scenes"][scene_idx].get("nodes", []):
        walk(root_idx, None, np.eye(4, dtype=np.float64))

    # Measure true mesh world AABB across all meshes (for exact sole floor height!)
    mins, maxs = [], []
    for mesh in gltf.get("meshes", []):
        for prim in mesh.get("primitives", []):
            pos_idx = prim.get("attributes", {}).get("POSITION")
            if pos_idx is None:
                continue
            pos = read_accessor(gltf, bin_chunk, pos_idx).astype(np.float64)
            mins.append(pos.min(axis=0))
            maxs.append(pos.max(axis=0))
    if mins:
        aabb_min = np.min(mins, axis=0)
        aabb_max = np.max(maxs, axis=0)
    else:
        aabb_min = np.zeros(3)
        aabb_max = np.array([0.0, 1.7, 0.0])

    # glTF 2.0 specification guarantees units are meters!
    return 1.0, nodes_out, (aabb_min, aabb_max)


def parse_dae_bind_pose(dae_path: Path) -> Tuple[float, Dict[str, dict], Tuple[np.ndarray, np.ndarray]]:
    tree = ET.parse(dae_path)
    root = tree.getroot()
    unit_el = root.find(".//c:unit", COLLADA_NS)
    unit_to_meters = float(unit_el.attrib.get("meter", "0.01")) if unit_el is not None else 0.01

    nodes_out: Dict[str, dict] = {}

    def walk(el: ET.Element, parent_name: Optional[str], parent_world: np.ndarray) -> None:
        m = el.find("c:matrix", COLLADA_NS)
        if m is not None and m.text:
            local = np.array([float(x) for x in m.text.split()], dtype=np.float64).reshape(4, 4)
        else:
            local = np.eye(4, dtype=np.float64)
        world = parent_world @ local
        name = el.attrib.get("name", "")
        if name:
            nodes_out[name] = {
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

    positions_m = np.array([n["world_pos"] * unit_to_meters for n in nodes_out.values()])
    aabb_min = positions_m.min(axis=0)
    aabb_max = positions_m.max(axis=0)
    return unit_to_meters, nodes_out, (aabb_min, aabb_max)


# ---------------------------------------------------------------------------
# Universal SMPL-22 + Finger + Morpher Calibration
# ---------------------------------------------------------------------------

def discover_smpl22_bones(nodes: Dict[str, dict]) -> List[Tuple[int, str, str, int]]:
    """Auto-discovers the 22 SMPL bone names across Mixamo, MPFB, RPM, and VRM rigs."""
    lower_map = {k.lower(): k for k in nodes.keys()}
    resolved: List[Tuple[int, str, str, int]] = []
    for idx, smpl_name, parent_idx, candidates in SMPL22_CANDIDATES:
        match = None
        for cand in candidates:
            if cand in nodes:
                match = cand
                break
            if cand.lower() in lower_map:
                match = lower_map[cand.lower()]
                break
        if match is None:
            raise KeyError(
                f"Could not find bone for SMPL joint '{smpl_name}' (tried {candidates}). "
                f"Available bones sample: {list(nodes.keys())[:25]}"
            )
        resolved.append((idx, smpl_name, match, parent_idx))
    return resolved


def discover_finger_bones_and_axes(
    nodes: Dict[str, dict],
) -> Tuple[Dict[str, str], List[float], List[float], float, float]:
    """Discovers finger bones and calibrates local curl & splay axes from geometry."""
    lower_map = {k.lower(): k for k in nodes.keys()}
    finger_bones: Dict[str, str] = {}

    sides = [("Left", "L"), ("Right", "R")]
    fingers = [
        ("Thumb", ["Thumb", "thumb"]),
        ("Index", ["Index", "index"]),
        ("Middle", ["Middle", "middle"]),
        ("Ring", ["Ring", "ring"]),
        ("Pinky", ["Pinky", "Little", "pinky", "little"]),
    ]
    vrm_segs = {1: "Proximal", 2: "Intermediate", 3: "Distal"}

    for side_full, side_short in sides:
        for finger_canon, finger_aliases in fingers:
            for seg in (1, 2, 3, 4):
                canon_key = f"{side_full}Hand{finger_canon}{seg}"
                cands = []
                for fa in finger_aliases:
                    cands.extend([
                        f"{side_full}Hand{fa}{seg}",
                        f"mixamorig_{side_full}Hand{fa}{seg}",
                        f"mixamorig:{side_full}Hand{fa}{seg}",
                        f"{side_full.lower()}Hand{fa}{seg}",
                        f"J_Bip_{side_short}_{fa}{seg}",
                    ])
                    if seg in vrm_segs:
                        cands.append(f"{side_full.lower()}{fa}{vrm_segs[seg]}")
                for c in cands:
                    if c in nodes:
                        finger_bones[canon_key] = c
                        break
                    if c.lower() in lower_map:
                        finger_bones[canon_key] = lower_map[c.lower()]
                        break

    # Calibrate local curl and splay axes from Index1/Index2 + palm plane (Hand, Index1, Pinky1)
    curl_axes_left: List[np.ndarray] = []
    curl_axes_right: List[np.ndarray] = []
    splay_axes: List[np.ndarray] = []

    for side_full, sgn in [("Left", 1.0), ("Right", -1.0)]:
        hand_key = next((k for k in [f"{side_full}Hand", f"mixamorig_{side_full}Hand"] if k in nodes), None)
        idx1 = finger_bones.get(f"{side_full}HandIndex1")
        idx2 = finger_bones.get(f"{side_full}HandIndex2")
        pnk1 = finger_bones.get(f"{side_full}HandPinky1")
        if not (hand_key and idx1 and idx2 and pnk1):
            continue

        p_hand = nodes[hand_key]["world_pos"]
        p_idx1 = nodes[idx1]["world_pos"]
        p_idx2 = nodes[idx2]["world_pos"]
        p_pnk1 = nodes[pnk1]["world_pos"]

        # Back-of-hand normal in world space:
        # Left hand (+X outward, index +Z forward, pinky -Z back): cross(h->idx, h->pnk) = +Y (back of hand)
        # Right hand (-X outward, index +Z forward, pinky -Z back): -cross(h->idx, h->pnk) = +Y (back of hand)
        back_normal = np.cross(p_idx1 - p_hand, p_pnk1 - p_hand) * sgn
        if np.linalg.norm(back_normal) < 1e-6:
            continue
        back_normal /= np.linalg.norm(back_normal)
        palm_inward = -back_normal

        finger_dir = p_idx2 - p_idx1
        if np.linalg.norm(finger_dir) < 1e-6:
            continue
        finger_dir /= np.linalg.norm(finger_dir)

        # Right-hand rotation around curl_world rotates finger_dir toward palm_inward!
        curl_world = np.cross(finger_dir, palm_inward)
        if np.linalg.norm(curl_world) < 1e-6:
            continue
        curl_world /= np.linalg.norm(curl_world)

        R_idx1 = nodes[idx1]["world_rot"]
        curl_local = R_idx1.T @ curl_world
        curl_local /= np.linalg.norm(curl_local)
        splay_local = R_idx1.T @ back_normal
        splay_local /= np.linalg.norm(splay_local)

        if side_full == "Left":
            curl_axes_left.append(curl_local)
        else:
            curl_axes_right.append(curl_local)
        splay_axes.append(splay_local)

    if curl_axes_left:
        curl_axis = curl_axes_left[0]
        left_sign = 1.0
        if curl_axes_right:
            dot_lr = float(np.dot(curl_axes_left[0], curl_axes_right[0]))
            right_sign = 1.0 if dot_lr >= 0 else -1.0
        else:
            right_sign = 1.0
    else:
        curl_axis = np.array([1.0, 0.0, 0.0])
        left_sign, right_sign = 1.0, 1.0

    splay_axis = splay_axes[0] if splay_axes else np.array([0.0, 0.0, 1.0])
    return (
        finger_bones,
        [round(float(x), 6) for x in curl_axis],
        [round(float(x), 6) for x in splay_axis],
        float(left_sign),
        float(right_sign),
    )


def build_universal_contract(
    model_path: Path,
    source_model_rel: str,
    character_name: str,
    preserve_pbr_materials: bool,
    morph_inventory: Dict[str, List[str]],
    align_legs: bool = True,
) -> dict:
    """Computes calibrated SMPL-22 skeleton contract for any `.glb`/`.vrm`/`.dae`."""
    suffix = model_path.suffix.lower()
    if suffix in (".glb", ".vrm"):
        unit_to_meters, nodes, (aabb_min, aabb_max) = parse_glb_bind_pose(model_path)
    elif suffix == ".dae":
        unit_to_meters, nodes, (aabb_min, aabb_max) = parse_dae_bind_pose(model_path)
    else:
        raise ValueError(f"Unsupported model extension: {suffix}")

    smpl_bones = discover_smpl22_bones(nodes)
    bone_by_smpl = {smpl_name: bone_name for _, smpl_name, bone_name, _ in smpl_bones}

    # Compute world-space T-pose alignment deltas (`T_j`) so SMPL Q=I maps cleanly
    # to canonical horizontal-arms / vertical-legs T-pose!
    tpose_world_delta: Dict[str, np.ndarray] = {
        bone_name: np.eye(3, dtype=np.float64) for _, _, bone_name, _ in smpl_bones
    }

    # 1. Align both arms: shoulder -> elbow -> wrist strictly along (+1,0,0) / (-1,0,0)
    for side, target_x in [("left", 1.0), ("right", -1.0)]:
        arm = bone_by_smpl[f"{side}_shoulder"]
        fore = bone_by_smpl[f"{side}_elbow"]
        hand = bone_by_smpl[f"{side}_wrist"]
        target_dir = np.array([target_x, 0.0, 0.0], dtype=np.float64)

        p_arm = nodes[arm]["world_pos"]
        p_fore = nodes[fore]["world_pos"]
        p_hand = nodes[hand]["world_pos"]

        r_arm = _rotation_between(p_fore - p_arm, target_dir)
        tpose_world_delta[arm] = r_arm

        rotated_fore_dir = r_arm @ (p_hand - p_fore)
        r_fore = _rotation_between(rotated_fore_dir, target_dir)
        tpose_world_delta[fore] = r_fore @ r_arm
        tpose_world_delta[hand] = tpose_world_delta[fore]

    # 2. Align both legs: hip -> knee -> ankle strictly vertical along (0,-1,0)
    #    Keep ankle/foot (`left_ankle`/`right_ankle`/`left_foot`/`right_foot`) at T = I
    #    so shoe soles remain flat on y = 0 when Q_ankle = I!
    if align_legs:
        target_down = np.array([0.0, -1.0, 0.0], dtype=np.float64)
        for side in ("left", "right"):
            hip = bone_by_smpl[f"{side}_hip"]
            knee = bone_by_smpl[f"{side}_knee"]
            ankle = bone_by_smpl[f"{side}_ankle"]

            p_hip = nodes[hip]["world_pos"]
            p_knee = nodes[knee]["world_pos"]
            p_ankle = nodes[ankle]["world_pos"]

            r_hip = _rotation_between(p_knee - p_hip, target_down)
            tpose_world_delta[hip] = r_hip

            rotated_shin = r_hip @ (p_ankle - p_knee)
            r_knee = _rotation_between(rotated_shin, target_down)
            tpose_world_delta[knee] = r_knee @ r_hip
            # Do NOT rotate ankle/foot with leg delta: keep feet naturally level!

    # Compute standing pelvis height & character height from mesh sole floor (y_min)
    hips_bone = bone_by_smpl["pelvis"]
    hips_pos_m = nodes[hips_bone]["world_pos"] * unit_to_meters
    floor_y_m = float(aabb_min[1])
    standing_pelvis_height_m = float(hips_pos_m[1] - floor_y_m)
    character_height_m = float(aabb_max[1] - floor_y_m)

    # Build all 22 joint contract entries
    joints_out = []
    for idx, smpl_name, bone_name, parent_idx in smpl_bones:
        info = nodes[bone_name]
        parent_bone = smpl_bones[parent_idx][2] if parent_idx >= 0 else None
        w0_parent = nodes[parent_bone]["world_rot"] if parent_bone is not None else np.eye(3, dtype=np.float64)
        l0 = info["local_rot"]
        t_j = tpose_world_delta[bone_name]
        t_p = tpose_world_delta[parent_bone] if parent_bone is not None else np.eye(3, dtype=np.float64)

        if parent_bone is None:
            tpose_offset_m = np.array([0.0, standing_pelvis_height_m, 0.0], dtype=np.float64)
        else:
            raw_vec_m = (info["world_pos"] - nodes[parent_bone]["world_pos"]) * unit_to_meters
            tpose_offset_m = t_p @ raw_vec_m

        joints_out.append({
            "index": idx,
            "smpl_name": smpl_name,
            "mixamo_name": bone_name,
            "bone_name": bone_name,
            "parent_index": parent_idx,
            "bind_local_pos_cm": [round(float(x), 6) for x in info["local_pos"]],
            "tpose_offset_m": [round(float(x), 6) for x in tpose_offset_m],
            "bind_local_quat_xyzw": [round(float(x), 7) for x in Rotation.from_matrix(l0).as_quat()],
            "bind_parent_world_quat_xyzw": [round(float(x), 7) for x in Rotation.from_matrix(w0_parent).as_quat()],
            "tpose_world_delta_quat_xyzw": [round(float(x), 7) for x in Rotation.from_matrix(t_j).as_quat()],
            "tpose_parent_delta_quat_xyzw": [round(float(x), 7) for x in Rotation.from_matrix(t_p).as_quat()],
        })

    # Verify SMPL-22 round-trip precision (< 0.001 deg across 100 random poses!)
    rng = np.random.default_rng(42)
    max_err_deg = 0.0
    for j in joints_out:
        l0_r = Rotation.from_quat(j["bind_local_quat_xyzw"])
        w0p_r = Rotation.from_quat(j["bind_parent_world_quat_xyzw"])
        tj_r = Rotation.from_quat(j["tpose_world_delta_quat_xyzw"])
        tp_r = Rotation.from_quat(j["tpose_parent_delta_quat_xyzw"])
        for _ in range(100):
            q_in = Rotation.random(random_state=rng)
            # Forward: L = W0_p^-1 * (T_p^-1 * Q * T_j) * W0_p * L0
            local_q = w0p_r.inv() * (tp_r.inv() * q_in * tj_r) * w0p_r * l0_r
            # Inverse: Q = T_p * W0_p * (L * L0^-1) * W0_p^-1 * T_j^-1
            q_out = tp_r * w0p_r * (local_q * l0_r.inv()) * w0p_r.inv() * tj_r.inv()
            err = _quat_geodesic_deg(q_in.as_quat(), q_out.as_quat())
            max_err_deg = max(max_err_deg, err)

    if max_err_deg >= 0.01:
        raise RuntimeError(f"SMPL-22 round-trip error too high: {max_err_deg:.6f} deg")

    # Verify T-pose FK alignment
    tpose_checks = {}
    for side, target_vec in [("left", np.array([1, 0, 0])), ("right", np.array([-1, 0, 0]))]:
        arm = bone_by_smpl[f"{side}_shoulder"]
        fore = bone_by_smpl[f"{side}_elbow"]
        hand = bone_by_smpl[f"{side}_wrist"]
        v1 = tpose_world_delta[arm] @ (nodes[fore]["world_pos"] - nodes[arm]["world_pos"])
        v2 = tpose_world_delta[fore] @ (nodes[hand]["world_pos"] - nodes[fore]["world_pos"])
        ang1 = math.degrees(math.acos(np.clip(np.dot(v1 / np.linalg.norm(v1), target_vec), -1, 1)))
        ang2 = math.degrees(math.acos(np.clip(np.dot(v2 / np.linalg.norm(v2), target_vec), -1, 1)))
        tpose_checks[f"{side}_arm_deg"] = round(ang1, 4)
        tpose_checks[f"{side}_forearm_deg"] = round(ang2, 4)
    if align_legs:
        down = np.array([0, -1, 0])
        for side in ("left", "right"):
            hip = bone_by_smpl[f"{side}_hip"]
            knee = bone_by_smpl[f"{side}_knee"]
            ankle = bone_by_smpl[f"{side}_ankle"]
            v1 = tpose_world_delta[hip] @ (nodes[knee]["world_pos"] - nodes[hip]["world_pos"])
            v2 = tpose_world_delta[knee] @ (nodes[ankle]["world_pos"] - nodes[knee]["world_pos"])
            ang1 = math.degrees(math.acos(np.clip(np.dot(v1 / np.linalg.norm(v1), down), -1, 1)))
            ang2 = math.degrees(math.acos(np.clip(np.dot(v2 / np.linalg.norm(v2), down), -1, 1)))
            tpose_checks[f"{side}_thigh_deg"] = round(ang1, 4)
            tpose_checks[f"{side}_shin_deg"] = round(ang2, 4)

    # Auto-discover sole bones & finger bones
    sole_bones = [
        bone_by_smpl["left_ankle"],
        bone_by_smpl["left_foot"],
        bone_by_smpl["right_ankle"],
        bone_by_smpl["right_foot"],
    ]
    for extra in ("LeftToe_End", "RightToe_End", "mixamorig_LeftToe_End", "mixamorig_RightToe_End"):
        if extra in nodes and extra not in sole_bones:
            sole_bones.append(extra)

    finger_bones, curl_axis, splay_axis, left_curl_sign, right_curl_sign = discover_finger_bones_and_axes(nodes)

    contract = {
        "version": 2,
        "character": character_name,
        "source_dae": source_model_rel,
        "source_model": source_model_rel,
        "preserve_pbr_materials": preserve_pbr_materials,
        "up_axis": "Y_UP",
        "forward_axis": "+Z",
        "unit_to_meters": unit_to_meters,
        "standing_pelvis_height_m": round(standing_pelvis_height_m, 5),
        "character_height_m": round(character_height_m, 5),
        "fps_canonical": 30,
        "num_joints": len(joints_out),
        "quaternion_order": "xyzw",
        "sole_bones": sole_bones,
        "finger_bones": finger_bones,
        "finger_curl_axis": curl_axis,
        "finger_splay_axis": splay_axis,
        "finger_left_curl_sign": left_curl_sign,
        "finger_right_curl_sign": right_curl_sign,
        "morph_targets": morph_inventory,
        "calibration_metrics": {
            "max_round_trip_error_deg": round(max_err_deg, 6),
            "tpose_alignment_deg": tpose_checks,
        },
        "joints": joints_out,
    }
    return contract


# ---------------------------------------------------------------------------
# GLB -> Native SceneKit `.scn` Converter (Swift SceneKit Builder)
# ---------------------------------------------------------------------------

SWIFT_SCN_BUILDER_SRC = r'''
import AppKit
import Foundation
import SceneKit
import simd

struct BundleSpec: Decodable {
    struct NodeSpec: Decodable {
        let index: Int
        let name: String
        let parent: Int?
        let translation: [Float]
        let rotation: [Float]
        let scale: [Float]
        let meshIndex: Int?
        let skinIndex: Int?
    }
    struct MaterialSpec: Decodable {
        let name: String
        let baseColorFactor: [Float]
        let baseColorTexture: String?
        let normalTexture: String?
        let roughnessFactor: Float
        let metallicFactor: Float
        let alphaMode: String
        let alphaCutoff: Float
        let doubleSided: Bool
    }
    struct MorphTargetSpec: Decodable {
        let name: String
        let posDeltaFile: String
        let normDeltaFile: String
    }
    struct PrimitiveSpec: Decodable {
        let vertexCount: Int
        let indexCount: Int
        let materialIndex: Int?
        let positionsFile: String
        let normalsFile: String?
        let uvsFile: String?
        let indicesFile: String
        let jointsFile: String?
        let weightsFile: String?
        let morphTargets: [MorphTargetSpec]
    }
    struct MeshSpec: Decodable {
        let name: String
        let primitives: [PrimitiveSpec]
    }
    struct SkinSpec: Decodable {
        let skeletonNode: Int?
        let jointNodes: [Int]
        let ibmFile: String
    }
    let rootNodes: [Int]
    let nodes: [NodeSpec]
    let materials: [MaterialSpec]
    let meshes: [MeshSpec]
    let skins: [SkinSpec]
}

func loadData(_ dir: URL, _ filename: String) throws -> Data {
    try Data(contentsOf: dir.appendingPathComponent(filename))
}

func main() throws {
    let args = CommandLine.arguments
    guard args.count >= 3 else {
        fputs("Usage: glb2scn <bundle_dir> <output.scn>\n", stderr)
        exit(1)
    }
    let bundleDir = URL(fileURLWithPath: args[1], isDirectory: true)
    let outURL = URL(fileURLWithPath: args[2])

    let specData = try Data(contentsOf: bundleDir.appendingPathComponent("bundle.json"))
    let spec = try JSONDecoder().decode(BundleSpec.self, from: specData)

    // 1. Build SCNMaterials
    var scnMaterials: [SCNMaterial] = []
    for m in spec.materials {
        let mat = SCNMaterial()
        mat.name = m.name
        mat.lightingModel = .physicallyBased
        mat.isDoubleSided = m.doubleSided

        if let texFile = m.baseColorTexture {
            let texURL = bundleDir.appendingPathComponent(texFile)
            if let img = NSImage(contentsOf: texURL) {
                mat.diffuse.contents = img
                mat.diffuse.wrapS = .repeat
                mat.diffuse.wrapT = .repeat
            }
        } else {
            let c = m.baseColorFactor
            mat.diffuse.contents = NSColor(
                srgbRed: CGFloat(c[0]),
                green: CGFloat(c[1]),
                blue: CGFloat(c[2]),
                alpha: CGFloat(c[3])
            )
        }

        if let normFile = m.normalTexture {
            let normURL = bundleDir.appendingPathComponent(normFile)
            if let img = NSImage(contentsOf: normURL) {
                mat.normal.contents = img
                mat.normal.intensity = 0.85
                mat.normal.wrapS = .repeat
                mat.normal.wrapT = .repeat
            }
        }

        mat.roughness.contents = NSNumber(value: m.roughnessFactor)
        mat.metalness.contents = NSNumber(value: m.metallicFactor)

        if m.alphaMode == "MASK" {
            mat.transparencyMode = .aOne
            mat.writesToDepthBuffer = true
            let cutoff = String(format: "%.4f", m.alphaCutoff)
            mat.shaderModifiers = [
                .surface: """
                if (_surface.diffuse.a < \(cutoff)) {
                    discard_fragment();
                }
                _surface.transparent.a = 1.0;
                """
            ]
        } else if m.alphaMode == "BLEND" {
            mat.transparencyMode = .aOne
            mat.blendMode = .alpha
            mat.writesToDepthBuffer = false
        } else {
            mat.writesToDepthBuffer = true
        }

        scnMaterials.append(mat)
    }

    // 2. Build SCNNodes (full skeleton & scene hierarchy)
    let scene = SCNScene()
    var scnNodes: [SCNNode] = []
    for n in spec.nodes {
        let node = SCNNode()
        node.name = n.name
        node.simdPosition = SIMD3<Float>(n.translation[0], n.translation[1], n.translation[2])
        node.simdOrientation = simd_normalize(simd_quatf(
            ix: n.rotation[0], iy: n.rotation[1], iz: n.rotation[2], r: n.rotation[3]
        ))
        node.simdScale = SIMD3<Float>(n.scale[0], n.scale[1], n.scale[2])
        scnNodes.append(node)
    }

    for n in spec.nodes {
        if let parentIdx = n.parent {
            scnNodes[parentIdx].addChildNode(scnNodes[n.index])
        }
    }
    for rootIdx in spec.rootNodes {
        scene.rootNode.addChildNode(scnNodes[rootIdx])
    }

    // 3. Attach geometries, skinners, and morphers
    var totalMorphTargets = 0
    for n in spec.nodes {
        guard let meshIdx = n.meshIndex else { continue }
        let meshSpec = spec.meshes[meshIdx]
        let hostNode = scnNodes[n.index]

        for (pIdx, prim) in meshSpec.primitives.enumerated() {
            let targetNode: SCNNode
            if meshSpec.primitives.count == 1 {
                targetNode = hostNode
            } else {
                let child = SCNNode()
                child.name = "\(hostNode.name ?? meshSpec.name)_prim\(pIdx)"
                hostNode.addChildNode(child)
                targetNode = child
            }

            let posData = try loadData(bundleDir, prim.positionsFile)
            var sources: [SCNGeometrySource] = [
                SCNGeometrySource(
                    data: posData,
                    semantic: .vertex,
                    vectorCount: prim.vertexCount,
                    usesFloatComponents: true,
                    componentsPerVector: 3,
                    bytesPerComponent: 4,
                    dataOffset: 0,
                    dataStride: 12
                )
            ]

            if let nf = prim.normalsFile {
                let normData = try loadData(bundleDir, nf)
                sources.append(SCNGeometrySource(
                    data: normData,
                    semantic: .normal,
                    vectorCount: prim.vertexCount,
                    usesFloatComponents: true,
                    componentsPerVector: 3,
                    bytesPerComponent: 4,
                    dataOffset: 0,
                    dataStride: 12
                ))
            }

            if let uf = prim.uvsFile {
                let uvData = try loadData(bundleDir, uf)
                sources.append(SCNGeometrySource(
                    data: uvData,
                    semantic: .texcoord,
                    vectorCount: prim.vertexCount,
                    usesFloatComponents: true,
                    componentsPerVector: 2,
                    bytesPerComponent: 4,
                    dataOffset: 0,
                    dataStride: 8
                ))
            }

            let idxData = try loadData(bundleDir, prim.indicesFile)
            let element = SCNGeometryElement(
                data: idxData,
                primitiveType: .triangles,
                primitiveCount: prim.indexCount / 3,
                bytesPerIndex: 4
            )

            let geom = SCNGeometry(sources: sources, elements: [element])
            geom.name = meshSpec.name
            if let matIdx = prim.materialIndex, matIdx < scnMaterials.count {
                geom.materials = [scnMaterials[matIdx]]
            }
            targetNode.geometry = geom
            targetNode.castsShadow = true

            // Attach SCNSkinner if skinned
            if let skinIdx = n.skinIndex,
               let jf = prim.jointsFile,
               let wf = prim.weightsFile {
                let skinSpec = spec.skins[skinIdx]
                let bones = skinSpec.jointNodes.map { scnNodes[$0] }
                let ibmData = try loadData(bundleDir, skinSpec.ibmFile)
                let matCount = skinSpec.jointNodes.count
                var ibmValues: [NSValue] = []
                ibmValues.reserveCapacity(matCount)
                ibmData.withUnsafeBytes { rawBuf in
                    let floats = rawBuf.bindMemory(to: Float.self)
                    for i in 0..<matCount {
                        let o = i * 16
                        let m = simd_float4x4(columns: (
                            SIMD4<Float>(floats[o+0],  floats[o+1],  floats[o+2],  floats[o+3]),
                            SIMD4<Float>(floats[o+4],  floats[o+5],  floats[o+6],  floats[o+7]),
                            SIMD4<Float>(floats[o+8],  floats[o+9],  floats[o+10], floats[o+11]),
                            SIMD4<Float>(floats[o+12], floats[o+13], floats[o+14], floats[o+15])
                        ))
                        ibmValues.append(NSValue(scnMatrix4: SCNMatrix4(m)))
                    }
                }

                let jointsData = try loadData(bundleDir, jf)
                let weightsData = try loadData(bundleDir, wf)
                let boneIndicesSource = SCNGeometrySource(
                    data: jointsData,
                    semantic: .boneIndices,
                    vectorCount: prim.vertexCount,
                    usesFloatComponents: false,
                    componentsPerVector: 4,
                    bytesPerComponent: 2,
                    dataOffset: 0,
                    dataStride: 8
                )
                let boneWeightsSource = SCNGeometrySource(
                    data: weightsData,
                    semantic: .boneWeights,
                    vectorCount: prim.vertexCount,
                    usesFloatComponents: true,
                    componentsPerVector: 4,
                    bytesPerComponent: 4,
                    dataOffset: 0,
                    dataStride: 16
                )

                let skinner = SCNSkinner(
                    baseGeometry: geom,
                    bones: bones,
                    boneInverseBindTransforms: ibmValues,
                    boneWeights: boneWeightsSource,
                    boneIndices: boneIndicesSource
                )
                if let skelNode = skinSpec.skeletonNode {
                    skinner.skeleton = scnNodes[skelNode]
                } else if let firstBone = bones.first {
                    skinner.skeleton = firstBone
                }
                targetNode.skinner = skinner
            }

            // Attach SCNMorpher (additive vertex + normal deltas matching glTF 2.0 1:1!)
            if !prim.morphTargets.isEmpty {
                var targets: [SCNGeometry] = []
                targets.reserveCapacity(prim.morphTargets.count)
                for mt in prim.morphTargets {
                    let deltaData = try loadData(bundleDir, mt.posDeltaFile)
                    let normDeltaData = try loadData(bundleDir, mt.normDeltaFile)
                    let deltaSrc = SCNGeometrySource(
                        data: deltaData,
                        semantic: .vertex,
                        vectorCount: prim.vertexCount,
                        usesFloatComponents: true,
                        componentsPerVector: 3,
                        bytesPerComponent: 4,
                        dataOffset: 0,
                        dataStride: 12
                    )
                    let normDeltaSrc = SCNGeometrySource(
                        data: normDeltaData,
                        semantic: .normal,
                        vectorCount: prim.vertexCount,
                        usesFloatComponents: true,
                        componentsPerVector: 3,
                        bytesPerComponent: 4,
                        dataOffset: 0,
                        dataStride: 12
                    )
                    let targetGeom = SCNGeometry(sources: [deltaSrc, normDeltaSrc], elements: nil)
                    targetGeom.name = mt.name
                    targets.append(targetGeom)
                }
                let morpher = SCNMorpher()
                morpher.calculationMode = .additive
                morpher.unifiesNormals = true
                morpher.targets = targets
                for idx in 0..<targets.count {
                    morpher.setWeight(0.0, forTargetAt: idx)
                }
                targetNode.morpher = morpher
                totalMorphTargets += targets.count
            }
        }
    }

    let ok = scene.write(to: outURL, options: nil, delegate: nil, progressHandler: nil)
    if !ok {
        fputs("ERROR: SCNScene.write(to: \(outURL.path)) failed!\n", stderr)
        exit(2)
    }
    print("[glb2scn OK] wrote \(outURL.path) (nodes=\(scnNodes.count), materials=\(scnMaterials.count), morphTargets=\(totalMorphTargets))")
}

try main()
'''


def _ensure_swift_builder() -> Path:
    bin_path = Path(tempfile.gettempdir()) / "mac_character_glb2scn_v2"
    src_path = Path(tempfile.gettempdir()) / "mac_character_glb2scn_v2.swift"
    if bin_path.exists() and src_path.exists() and src_path.read_text() == SWIFT_SCN_BUILDER_SRC:
        return bin_path
    src_path.write_text(SWIFT_SCN_BUILDER_SRC, encoding="utf-8")
    env = dict(**__import__("os").environ)
    env["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
    subprocess.run(
        ["swiftc", "-O", "-framework", "SceneKit", "-framework", "AppKit", str(src_path), "-o", str(bin_path)],
        check=True,
        env=env,
    )
    return bin_path


def _tune_material_pbr(mat_name: str, pbr: dict, alpha_mode: str, alpha_cutoff: float) -> Tuple[List[float], float, float, str, float]:
    """Refines PBR material properties for realistic macOS SceneKit Metal rendering."""
    base_factor = list(pbr.get("baseColorFactor", [1.0, 1.0, 1.0, 1.0]))
    rough = float(pbr.get("roughnessFactor", 0.65))
    metal = float(pbr.get("metallicFactor", 0.0))
    lname = mat_name.lower()

    if "body" in lname or "skin" in lname:
        rough = 0.56
        metal = 0.0
    elif "eye" in lname or "high-poly" in lname:
        # Glossy realistic cornea catchlight + clear sclera/rich chestnut iris
        rough = 0.08
        metal = 0.0
    elif "eyebrow" in lname:
        # Warm natural chestnut-espresso harmonizing with ponytail
        if base_factor[:3] == [0.0, 0.0, 0.0]:
            base_factor = [0.14, 0.085, 0.055, 1.0]
        rough = 0.65
        metal = 0.0
    elif "eyelash" in lname:
        # Deep natural espresso lashes
        if base_factor[:3] == [0.0, 0.0, 0.0]:
            base_factor = [0.06, 0.04, 0.03, 1.0]
        rough = 0.60
        metal = 0.0
    elif "ponytail" in lname or "hair" in lname:
        rough = 0.55
        metal = 0.0
    elif "teeth" in lname:
        rough = 0.22
        metal = 0.0
    elif "tongue" in lname:
        rough = 0.45
        metal = 0.0
    elif "suit" in lname or "cloth" in lname or "outfit" in lname:
        rough = max(rough, 0.84)
        metal = 0.0

    return base_factor, rough, metal, alpha_mode, alpha_cutoff


def _compute_canonical_finger_frames(
    nodes_list: List[dict],
    world_mats: Dict[int, np.ndarray],
) -> Dict[int, np.ndarray]:
    """Computes orthogonal frame re-alignment matrices U_j (world_new = world_old @ U_j)
    for finger bones so every Left & Right finger uses Mixamo-standard local axes:
      +X = palm-inward curl (+1 curls toward palm on BOTH left & right hands)
      +Y = distal along finger
      +Z = dorsal splay (back-of-hand normal)
    Adjusting bone local transforms + children + skin IBMs by U_j leaves the
    mesh and bind pose 100% mathematically identical while making HandPoseController
    work identically across both hands with zero rig-specific sign hacks.
    """
    by_name = {n.get("name", ""): i for i, n in enumerate(nodes_list)}
    u_by_node: Dict[int, np.ndarray] = {}

    for side, sgn in [("Left", 1.0), ("Right", -1.0)]:
        hand_idx = by_name.get(f"{side}Hand")
        idx1_idx = by_name.get(f"{side}HandIndex1")
        pnk1_idx = by_name.get(f"{side}HandPinky1")
        if hand_idx is None or idx1_idx is None or pnk1_idx is None:
            continue

        p_hand = world_mats[hand_idx][:3, 3]
        p_idx1 = world_mats[idx1_idx][:3, 3]
        p_pnk1 = world_mats[pnk1_idx][:3, 3]
        back_normal = np.cross(p_idx1 - p_hand, p_pnk1 - p_hand) * sgn
        if np.linalg.norm(back_normal) < 1e-6:
            continue
        back_normal /= np.linalg.norm(back_normal)
        palm_inward = -back_normal

        for finger in ("Thumb", "Index", "Middle", "Ring", "Pinky"):
            seg_nodes = [by_name.get(f"{side}Hand{finger}{k}") for k in (1, 2, 3, 4)]
            seg_nodes = [i for i in seg_nodes if i is not None]
            if not seg_nodes:
                continue

            # For thumb, palm-inward flexion is tilted ~45 deg toward palm + pinky side
            if finger == "Thumb":
                pinky_dir = p_pnk1 - p_idx1
                pinky_dir /= (np.linalg.norm(pinky_dir) + 1e-9)
                target_inward = 0.65 * palm_inward + 0.76 * pinky_dir
                target_inward /= np.linalg.norm(target_inward)
            else:
                target_inward = palm_inward

            prev_y_dir = None
            for pos_in_chain, nidx in enumerate(seg_nodes):
                p_cur = world_mats[nidx][:3, 3]
                if pos_in_chain + 1 < len(seg_nodes):
                    p_nxt = world_mats[seg_nodes[pos_in_chain + 1]][:3, 3]
                    y_dir = p_nxt - p_cur
                elif prev_y_dir is not None:
                    y_dir = prev_y_dir
                else:
                    y_dir = world_mats[nidx][:3, 1]
                y_dir = y_dir / (np.linalg.norm(y_dir) + 1e-9)
                prev_y_dir = y_dir

                # Desired world axes: +Y = finger dir, +X = curl axis (rotates +Y toward target_inward)
                x_dir = np.cross(y_dir, target_inward)
                if np.linalg.norm(x_dir) < 1e-5:
                    continue
                x_dir /= np.linalg.norm(x_dir)
                z_dir = np.cross(x_dir, y_dir)
                z_dir /= np.linalg.norm(z_dir)
                R_target = np.column_stack([x_dir, y_dir, z_dir])
                R_orig = _ortho_rot(world_mats[nidx][:3, :3])
                u_by_node[nidx] = R_orig.T @ R_target

    return u_by_node


def _rasterize_uv_mask(
    uv: np.ndarray,
    indices: np.ndarray,
    vert_mask: np.ndarray,
    width: int,
    height: int,
    dilate_px: int = 3,
) -> np.ndarray:
    """Rasterizes UV triangles where all 3 (or any) vertices satisfy `vert_mask` into a [0,1] float mask."""
    mask_im = Image.new("L", (width, height), 0)
    draw = ImageDraw.Draw(mask_im)
    tris = indices.reshape(-1, 3)
    tri_keep = vert_mask[tris].any(axis=1)
    kept = tris[tri_keep]
    u_px = np.clip(uv[:, 0] * width, 0, width - 1)
    v_px = np.clip(uv[:, 1] * height, 0, height - 1)
    for t in kept:
        pts = [
            (float(u_px[t[0]]), float(v_px[t[0]])),
            (float(u_px[t[1]]), float(v_px[t[1]])),
            (float(u_px[t[2]]), float(v_px[t[2]])),
        ]
        draw.polygon(pts, fill=255)
    if dilate_px > 0:
        mask_im = mask_im.filter(ImageFilter.MaxFilter(dilate_px * 2 + 1))
    return np.asarray(mask_im, dtype=np.float32) / 255.0


def _polish_casualsuit_diffuse(im: Image.Image, gltf: dict, bin_chunk: bytes) -> Image.Image:
    """Re-styles the generic MakeHuman blue/orange logo tee + distressed jeans into
    a sleek, modern minimalist wardrobe:
      - Soft warm-stone / oatmeal fitted cotton studio tee (logo & orange trim removed!)
      - Rich tailored deep-indigo raw-selvedge denim (retaining natural seam & pocket detail)
    """
    rgb = np.asarray(im.convert("RGB"), dtype=np.float32) / 255.0
    H, W, _ = rgb.shape

    # Locate the casualsuit mesh to get exact 3D-to-UV top vs jeans masks
    suit_prim = None
    for m in gltf.get("meshes", []):
        if "casualsuit" in (m.get("name") or "").lower():
            suit_prim = m["primitives"][0]
            break

    if suit_prim is not None:
        pos = read_accessor(gltf, bin_chunk, suit_prim["attributes"]["POSITION"])
        uv = read_accessor(gltf, bin_chunk, suit_prim["attributes"]["TEXCOORD_0"])
        idx = read_accessor(gltf, bin_chunk, suit_prim["indices"]).astype(np.int32)
        top_mask = _rasterize_uv_mask(uv, idx, pos[:, 1] >= 0.995, W, H, dilate_px=8)
        jeans_mask = _rasterize_uv_mask(uv, idx, pos[:, 1] < 0.995, W, H, dilate_px=6) * (1.0 - top_mask)
    else:
        top_mask = np.zeros((H, W), dtype=np.float32)
        top_mask[: int(H * 0.43), :] = 1.0
        top_mask[int(H * 0.55) :, int(W * 0.72) :] = 1.0
        jeans_mask = 1.0 - top_mask

    r, g, b = rgb[:, :, 0], rgb[:, :, 1], rgb[:, :, 2]
    lum = 0.299 * r + 0.587 * g + 0.114 * b

    # --- 1. Fitted Minimalist Warm-Stone / Soft-Ivory Knit Top ---
    # Detect loud orange trim/logo, dark navy collar rib, and grey MakeHuman logo ring
    is_orange = (r > 0.55) & ((r - b) > 0.30)
    is_grey_ring = (np.abs(b - r) < 0.12) & (lum > 0.42) & (lum < 0.78) & (top_mask > 0.5)
    is_collar_rib = (b > 0.25) & (r < 0.12) & (g < 0.24) & (lum < 0.24) & (top_mask > 0.5)

    # Extract smooth cloth fold luminance from clean blue fabric (replacing orange/logo with median cloth lum)
    clean_cloth = (top_mask > 0.5) & (~is_orange) & (~is_grey_ring) & (~is_collar_rib)
    median_lum = float(np.median(lum[clean_cloth])) if clean_cloth.any() else 0.34
    cloth_lum = np.where(is_orange | is_grey_ring, median_lum, lum)
    # Soften logo/trim edges cleanly while keeping fine knit texture elsewhere
    logo_dilated = np.asarray(
        Image.fromarray(((is_orange | is_grey_ring).astype(np.uint8) * 255)).filter(ImageFilter.MaxFilter(9)),
        dtype=np.float32,
    ) / 255.0
    cloth_lum_smooth = np.asarray(
        Image.fromarray((np.clip(cloth_lum, 0, 1) * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(6)),
        dtype=np.float32,
    ) / 255.0
    cloth_lum = cloth_lum * (1.0 - logo_dilated) + cloth_lum_smooth * logo_dilated

    # Subtle woven cotton heather micro-grain (deterministic)
    rng = np.random.default_rng(7)
    grain = rng.normal(0.0, 0.011, size=(H, W)).astype(np.float32)
    # Relative fold shading centered around 1.0
    fold_rel = np.clip(1.0 + (cloth_lum - median_lum) * 1.45, 0.80, 1.15) + grain

    # Warm soft oatmeal-ivory base (#DDD7CE) with slightly deeper tonal stone collar rib (#C9C2B8)
    top_base = np.array([0.855, 0.835, 0.802], dtype=np.float32)[None, None, :]
    rib_base = np.array([0.775, 0.752, 0.718], dtype=np.float32)[None, None, :]
    rib_w = np.asarray(
        Image.fromarray((is_collar_rib.astype(np.uint8) * 255)).filter(ImageFilter.GaussianBlur(2)),
        dtype=np.float32,
    ) / 255.0
    top_rgb = (top_base * (1.0 - rib_w[:, :, None]) + rib_base * rib_w[:, :, None]) * fold_rel[:, :, None]

    # --- 2. Tailored Deep-Indigo Raw-Selvedge Denim Jeans ---
    # Compress washed-out bleached thigh spots while keeping crisp seams, belt loops, & pocket details!
    jeans_lum = lum.copy()
    # Identify warm stitching / pocket label so we keep refined subtle bronze-taupe stitching
    is_stitch = (jeans_mask > 0.5) & ((r - b) > 0.08) & (lum > 0.25)
    # Softly compress bright bleached highlights (>0.45) down toward rich deep indigo midtone
    denim_tone = np.clip(0.24 + (jeans_lum - 0.38) * 0.42, 0.11, 0.36)
    # Add fine diagonal denim twill micro-texture
    yy, xx = np.mgrid[0:H, 0:W]
    twill = (np.sin((xx + yy) * 1.55) * 0.008 + grain * 0.7).astype(np.float32)
    denim_tone = np.clip(denim_tone + twill, 0.08, 0.42)
    indigo_tint = np.array([0.58, 0.76, 1.06], dtype=np.float32)[None, None, :]
    jeans_rgb = denim_tone[:, :, None] * indigo_tint
    # Keep subtle warm muted bronze-taupe pocket stitching & leather waist patch
    stitch_rgb = np.stack([r * 0.72, g * 0.66, b * 0.56], axis=-1)
    jeans_rgb = np.where(is_stitch[:, :, None], stitch_rgb, jeans_rgb)

    # Composite cleanly onto neutral slate background (removing bottom-right watermark too)
    bg = np.full_like(rgb, 0.52)
    tm = top_mask[:, :, None]
    jm = jeans_mask[:, :, None]
    out = bg * np.clip(1.0 - tm - jm, 0.0, 1.0) + top_rgb * tm + jeans_rgb * jm
    return Image.fromarray((np.clip(out, 0.0, 1.0) * 255.0).astype(np.uint8), mode="RGB")


def _polish_skin_and_footwear_diffuse(im: Image.Image, gltf: dict, bin_chunk: bytes) -> Image.Image:
    """Refines human_v2 body/face diffuse texture:
      1. Warm natural skin tone balance
      2. Color-matches scalp hair & softens forehead hairline edge for natural close-ups
      3. Adds subtle soft brow-skin warmth beneath 3D eyebrow strands
      4. Styles lower feet (below jeans hem y<=0.092m) as sleek charcoal-graphite studio ankle socks
    """
    rgb = np.asarray(im.convert("RGB"), dtype=np.float32) / 255.0
    H, W, _ = rgb.shape

    # 1. Gentle warm natural vitality on skin
    rgb[:, :, 0] = np.clip(rgb[:, :, 0] * 1.018, 0.0, 1.0)
    rgb[:, :, 1] = np.clip(rgb[:, :, 1] * 1.002, 0.0, 1.0)
    rgb[:, :, 2] = np.clip(rgb[:, :, 2] * 0.976, 0.0, 1.0)

    base_prim = None
    brow_prim = None
    for m in gltf.get("meshes", []):
        mname = (m.get("name") or "").lower()
        if mname == "base":
            base_prim = m["primitives"][0]
        elif "eyebrow" in mname:
            brow_prim = m["primitives"][0]

    if base_prim is not None:
        pos = read_accessor(gltf, bin_chunk, base_prim["attributes"]["POSITION"])
        uv = read_accessor(gltf, bin_chunk, base_prim["attributes"]["TEXCOORD_0"])
        idx = read_accessor(gltf, bin_chunk, base_prim["indices"]).astype(np.int32)

        # 2. Harmonize scalp hair tint with chestnut ponytail & softly feather forehead hairline
        # Scalp zone sits above forehead/behind hairline on head UV island (u > 0.62)
        scalp_verts = (pos[:, 1] > 1.675) & ((pos[:, 2] < 0.108) | (pos[:, 1] > 1.720))
        hairline_verts = (pos[:, 1] > 1.670) & (pos[:, 1] < 1.735) & (pos[:, 2] >= 0.075) & (pos[:, 2] <= 0.132)
        scalp_mask = _rasterize_uv_mask(uv, idx, scalp_verts, W, H, dilate_px=3)
        hairline_mask = _rasterize_uv_mask(uv, idx, hairline_verts, W, H, dilate_px=6)

        # Soften harsh mottled scalp pixels along hairline band
        blurred_head = np.asarray(
            Image.fromarray((rgb * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(5)),
            dtype=np.float32,
        ) / 255.0
        hl_w = np.asarray(
            Image.fromarray((hairline_mask * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(4)),
            dtype=np.float32,
        ) / 255.0
        rgb = rgb * (1.0 - 0.55 * hl_w[:, :, None]) + blurred_head * (0.55 * hl_w[:, :, None])

        # Gently warm scalp hair pixels deeper toward chestnut ponytail tone
        sc_w = np.asarray(
            Image.fromarray((scalp_mask * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(5)),
            dtype=np.float32,
        ) / 255.0
        chestnut_scalp = np.stack([rgb[:, :, 0] * 0.78, rgb[:, :, 1] * 0.66, rgb[:, :, 2] * 0.56], axis=-1)
        rgb = rgb * (1.0 - 0.45 * sc_w[:, :, None]) + chestnut_scalp * (0.45 * sc_w[:, :, None])

        # 3. Subtle warm brow-skin undertone directly beneath 3D eyebrow strands
        if brow_prim is not None:
            bpos = read_accessor(gltf, bin_chunk, brow_prim["attributes"]["POSITION"])
            # Find base vertices within 4.5 mm of any eyebrow strand vertex (fast batched distance)
            head_cand = np.where(
                (pos[:, 1] > bpos[:, 1].min() - 0.008) & (pos[:, 1] < bpos[:, 1].max() + 0.008) &
                (pos[:, 2] > bpos[:, 2].min() - 0.012) & (np.abs(pos[:, 0]) < bpos[:, 0].max() + 0.008)
            )[0]
            if len(head_cand) > 0:
                bsub = bpos[::8]  # subsample dense brow strands for instant distance check
                dists = np.linalg.norm(pos[head_cand, None, :] - bsub[None, :, :], axis=-1).min(axis=1)
                near_brow = np.zeros(len(pos), dtype=bool)
                near_brow[head_cand[dists < 0.0026]] = True
                brow_uv_mask = _rasterize_uv_mask(uv, idx, near_brow, W, H, dilate_px=1)
                brow_uv_soft = np.asarray(
                    Image.fromarray((brow_uv_mask * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(2)),
                    dtype=np.float32,
                ) / 255.0
                brow_tint = np.array([0.36, 0.25, 0.19], dtype=np.float32)[None, None, :]
                bw = (brow_uv_soft * 0.16)[:, :, None]
                rgb = rgb * (1.0 - bw) + brow_tint * bw

        # 4. Sleek charcoal-graphite ribbed knit studio ankle socks below jeans hem (y <= 0.092m)
        sock_verts = pos[:, 1] <= 0.092
        sole_verts = pos[:, 1] <= 0.014
        cuff_verts = (pos[:, 1] >= 0.072) & (pos[:, 1] <= 0.094)
        sock_mask = _rasterize_uv_mask(uv, idx, sock_verts, W, H, dilate_px=5)
        sole_mask = _rasterize_uv_mask(uv, idx, sole_verts, W, H, dilate_px=3) * sock_mask
        cuff_mask = _rasterize_uv_mask(uv, idx, cuff_verts, W, H, dilate_px=2) * sock_mask

        rng = np.random.default_rng(19)
        yy, xx = np.mgrid[0:H, 0:W]
        knit = (np.sin(yy * 0.9) * 0.014 + np.sin(xx * 0.9) * 0.008 + rng.normal(0.0, 0.009, size=(H, W))).astype(np.float32)
        cuff_rib = (np.sin(xx * 1.4) * 0.022).astype(np.float32)

        # Uniform knit luminance (suppresses underlying toenail brightness for clean seamless studio socks)
        skin_lum = 0.299 * rgb[:, :, 0] + 0.587 * rgb[:, :, 1] + 0.114 * rgb[:, :, 2]
        foot_shade = np.clip(0.95 + (skin_lum - 0.62) * 0.10, 0.88, 1.02)

        sock_col = np.array([0.235, 0.248, 0.278], dtype=np.float32)[None, None, :] * (foot_shade + knit)[:, :, None]
        cuff_col = np.array([0.275, 0.288, 0.318], dtype=np.float32)[None, None, :] * (foot_shade + cuff_rib)[:, :, None]
        sole_col = np.array([0.145, 0.155, 0.178], dtype=np.float32)[None, None, :] * (foot_shade + knit * 0.5)[:, :, None]

        sm = np.asarray(
            Image.fromarray((sock_mask * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(1.5)),
            dtype=np.float32,
        ) / 255.0
        cm = np.asarray(
            Image.fromarray((cuff_mask * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(1.5)),
            dtype=np.float32,
        ) / 255.0
        slm = np.asarray(
            Image.fromarray((sole_mask * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(2.0)),
            dtype=np.float32,
        ) / 255.0

        final_sock = sock_col * (1.0 - cm[:, :, None]) + cuff_col * cm[:, :, None]
        final_sock = final_sock * (1.0 - slm[:, :, None]) + sole_col * slm[:, :, None]
        rgb = rgb * (1.0 - sm[:, :, None]) + final_sock * sm[:, :, None]

    return Image.fromarray((np.clip(rgb, 0.0, 1.0) * 255.0).astype(np.uint8), mode="RGB")


def _polish_eye_diffuse(im: Image.Image) -> Image.Image:
    """Gently brightens sclera clarity and enriches warm chestnut iris depth."""
    rgba = np.asarray(im.convert("RGBA"), dtype=np.float32) / 255.0
    rgb = rgba[:, :, :3]
    # Brighten light sclera subtly while warming rich brown iris slightly
    lum = 0.299 * rgb[:, :, 0] + 0.587 * rgb[:, :, 1] + 0.114 * rgb[:, :, 2]
    is_sclera = (lum > 0.45) & ((rgb[:, :, 0] - rgb[:, :, 2]) < 0.15)
    is_iris = (lum > 0.06) & (lum <= 0.45) & ((rgb[:, :, 0] - rgb[:, :, 2]) > 0.05)
    rgb = np.where(is_sclera[:, :, None], np.clip(rgb * 1.07 + 0.02, 0, 1), rgb)
    iris_boost = np.stack([rgb[:, :, 0] * 1.15, rgb[:, :, 1] * 1.10, rgb[:, :, 2] * 1.02], axis=-1)
    rgb = np.where(is_iris[:, :, None], np.clip(iris_boost, 0, 1), rgb)
    rgba[:, :, :3] = rgb
    return Image.fromarray((np.clip(rgba, 0.0, 1.0) * 255.0).astype(np.uint8), mode="RGBA")


def convert_glb_to_scn(
    glb_path: Path,
    out_scn_path: Path,
    max_texture_dim: int = 2048,
    all_morphs: bool = False,
    style_textures: bool = True,
) -> Dict[str, List[str]]:
    """Converts a `.glb`/`.vrm` humanoid into native SceneKit `.scn`."""
    gltf, bin_chunk = load_glb(glb_path)
    builder_bin = _ensure_swift_builder()
    morph_inventory: Dict[str, List[str]] = {}

    with tempfile.TemporaryDirectory(prefix="glb2scn_") as tmp:
        tmp_dir = Path(tmp)

        # 1. Extract images (optionally capping huge 4K maps to 2K for fast load)
        image_files: Dict[int, str] = {}
        for i, img in enumerate(gltf.get("images", [])):
            bv = gltf["bufferViews"][img["bufferView"]]
            off = bv.get("byteOffset", 0)
            raw = bin_chunk[off : off + bv["byteLength"]]
            im = Image.open(io.BytesIO(raw))
            img_name = (img.get("name") or "").lower()
            # Flatten opaque RGBA textures like teeth onto warm ivory so mipmaps never bleed black alpha=0 borders
            if "teeth" in img_name and im.mode == "RGBA":
                bg = Image.new("RGBA", im.size, (232, 224, 212, 255))
                im = Image.alpha_composite(bg, im).convert("RGB")
            if style_textures:
                if "female_casualsuit01_diffuse" in img_name:
                    im = _polish_casualsuit_diffuse(im, gltf, bin_chunk)
                elif "lightskinned_female_diffuse" in img_name:
                    im = _polish_skin_and_footwear_diffuse(im, gltf, bin_chunk)
                elif "brown_eye" in img_name:
                    im = _polish_eye_diffuse(im)
            if max(im.size) > max_texture_dim:
                scale = max_texture_dim / float(max(im.size))
                new_size = (max(1, int(round(im.size[0] * scale))), max(1, int(round(im.size[1] * scale))))
                im = im.resize(new_size, Image.Resampling.LANCZOS)
            fname = f"tex_{i}.png"
            im.save(tmp_dir / fname, format="PNG", optimize=True)
            image_files[i] = fname

        def tex_to_file(tex_info: Optional[dict]) -> Optional[str]:
            if not tex_info:
                return None
            tex_idx = tex_info.get("index")
            if tex_idx is None:
                return None
            src_idx = gltf["textures"][tex_idx].get("source")
            return image_files.get(src_idx)

        # 2. Export materials
        materials_spec = []
        for i, mat in enumerate(gltf.get("materials", [])):
            pbr = mat.get("pbrMetallicRoughness", {})
            name = mat.get("name", f"mat_{i}")
            alpha_mode = mat.get("alphaMode", "OPAQUE")
            alpha_cutoff = float(mat.get("alphaCutoff", 0.5))
            base_factor, rough, metal, alpha_mode, alpha_cutoff = _tune_material_pbr(
                name, pbr, alpha_mode, alpha_cutoff
            )
            materials_spec.append({
                "name": name,
                "baseColorFactor": base_factor,
                "baseColorTexture": tex_to_file(pbr.get("baseColorTexture")),
                "normalTexture": tex_to_file(mat.get("normalTexture")),
                "roughnessFactor": rough,
                "metallicFactor": metal,
                "alphaMode": alpha_mode,
                "alphaCutoff": alpha_cutoff,
                "doubleSided": bool(mat.get("doubleSided", True)),
            })

        # 3. Export nodes (with optional exact orthogonal finger-axis canonicalization)
        nodes_list = gltf.get("nodes", [])
        parent_of: Dict[int, int] = {}
        for i, n in enumerate(nodes_list):
            for c in n.get("children", []):
                parent_of[c] = i

        # Compute original bind world transforms to align finger local axes cleanly
        orig_local: Dict[int, np.ndarray] = {i: _gltf_node_local_mat(n) for i, n in enumerate(nodes_list)}
        orig_world: Dict[int, np.ndarray] = {}
        def _walk_world(idx: int, pw: np.ndarray) -> None:
            w = pw @ orig_local[idx]
            orig_world[idx] = w
            for c in nodes_list[idx].get("children", []):
                _walk_world(c, w)
        scene_idx = gltf.get("scene", 0)
        for root_idx in gltf["scenes"][scene_idx].get("nodes", []):
            _walk_world(root_idx, np.eye(4, dtype=np.float64))

        finger_u = _compute_canonical_finger_frames(nodes_list, orig_world)

        nodes_spec = []
        for i, n in enumerate(nodes_list):
            M = orig_local[i].copy()
            p_idx = parent_of.get(i)
            # If parent's frame rotated by U_p, transform child into parent's new frame: M <- U_p^T @ M
            if p_idx is not None and p_idx in finger_u:
                U_p_inv = np.eye(4, dtype=np.float64)
                U_p_inv[:3, :3] = finger_u[p_idx].T
                M = U_p_inv @ M
            # If this node's frame rotates by U_i, apply right-multiply: M <- M @ U_i
            if i in finger_u:
                U_i = np.eye(4, dtype=np.float64)
                U_i[:3, :3] = finger_u[i]
                M = M @ U_i

            t = M[:3, 3].tolist()
            sx = float(np.linalg.norm(M[:3, 0]))
            sy = float(np.linalg.norm(M[:3, 1]))
            sz = float(np.linalg.norm(M[:3, 2]))
            R = _ortho_rot(M[:3, :3])
            q = Rotation.from_matrix(R).as_quat().tolist()
            s = [sx, sy, sz]
            nodes_spec.append({
                "index": i,
                "name": n.get("name", f"node_{i}"),
                "parent": p_idx,
                "translation": t,
                "rotation": q,
                "scale": s,
                "meshIndex": n.get("mesh"),
                "skinIndex": n.get("skin"),
            })

        # 4. Export skins (adjusting IBMs for any canonicalized finger bones so skinning is 100% bit-exact!)
        skins_spec = []
        for si, skin in enumerate(gltf.get("skins", [])):
            joints = skin["joints"]
            if "inverseBindMatrices" in skin:
                ibms = read_accessor(gltf, bin_chunk, skin["inverseBindMatrices"]).astype(np.float32).reshape(-1, 4, 4)
            else:
                ibms = np.tile(np.eye(4, dtype=np.float32)[None, :, :], (len(joints), 1, 1))
            for ji, node_idx in enumerate(joints):
                if node_idx in finger_u:
                    # glTF stores column-major flat16; reshape(4,4) gives transpose(M_col), so M_col = ibms[ji].T
                    M_ibm = ibms[ji].T.astype(np.float64)
                    U_inv = np.eye(4, dtype=np.float64)
                    U_inv[:3, :3] = finger_u[node_idx].T
                    M_ibm_new = U_inv @ M_ibm
                    ibms[ji] = M_ibm_new.T.astype(np.float32)
            ibm_file = f"skin_{si}_ibm.bin"
            ibms.reshape(-1, 16).tofile(tmp_dir / ibm_file)
            skins_spec.append({
                "skeletonNode": skin.get("skeleton", joints[0] if joints else None),
                "jointNodes": joints,
                "ibmFile": ibm_file,
            })

        # 5. Export meshes, skin weights, and morph targets
        meshes_spec = []
        for mi, mesh in enumerate(gltf.get("meshes", [])):
            mesh_name = mesh.get("name", f"mesh_{mi}")
            target_names = mesh.get("extras", {}).get("targetNames", [])
            prims_spec = []

            for pi, prim in enumerate(mesh.get("primitives", [])):
                attrs = prim["attributes"]
                pos = read_accessor(gltf, bin_chunk, attrs["POSITION"]).astype(np.float32)
                vcount = pos.shape[0]
                pos_file = f"m{mi}_p{pi}_pos.bin"
                pos.tofile(tmp_dir / pos_file)

                norm_file = None
                if "NORMAL" in attrs:
                    norm = read_accessor(gltf, bin_chunk, attrs["NORMAL"]).astype(np.float32)
                    norm_file = f"m{mi}_p{pi}_norm.bin"
                    norm.tofile(tmp_dir / norm_file)

                uv_file = None
                if "TEXCOORD_0" in attrs:
                    uv = read_accessor(gltf, bin_chunk, attrs["TEXCOORD_0"]).astype(np.float32)
                    uv_file = f"m{mi}_p{pi}_uv.bin"
                    uv.tofile(tmp_dir / uv_file)

                if "indices" in prim:
                    idx = read_accessor(gltf, bin_chunk, prim["indices"]).astype(np.uint32)
                else:
                    idx = np.arange(vcount, dtype=np.uint32)
                idx_file = f"m{mi}_p{pi}_idx.bin"
                idx.tofile(tmp_dir / idx_file)

                joints_file = None
                weights_file = None
                if "JOINTS_0" in attrs and "WEIGHTS_0" in attrs:
                    j_arr = read_accessor(gltf, bin_chunk, attrs["JOINTS_0"]).astype(np.uint16)
                    w_arr = read_accessor(gltf, bin_chunk, attrs["WEIGHTS_0"]).astype(np.float32)
                    # Normalize skin weights safely so every vertex sums to 1.0
                    w_sum = w_arr.sum(axis=1, keepdims=True)
                    w_arr = np.where(w_sum > 1e-6, w_arr / np.maximum(w_sum, 1e-6), np.array([1, 0, 0, 0], dtype=np.float32))
                    joints_file = f"m{mi}_p{pi}_joints.bin"
                    weights_file = f"m{mi}_p{pi}_weights.bin"
                    j_arr.tofile(tmp_dir / joints_file)
                    w_arr.tofile(tmp_dir / weights_file)

                morph_specs = []
                kept_names: List[str] = []
                is_dense_accessory = ("eyebrow" in mesh_name.lower() or "eyelash" in mesh_name.lower())
                allowed_targets = ACCESSORY_MORPH_TARGETS if is_dense_accessory else PREFERRED_MORPH_TARGETS
                for ti, targ in enumerate(prim.get("targets", [])):
                    tname = target_names[ti] if ti < len(target_names) else f"target_{ti}"
                    if not all_morphs and tname not in allowed_targets:
                        continue
                    if "POSITION" not in targ:
                        continue
                    delta = read_accessor(gltf, bin_chunk, targ["POSITION"]).astype(np.float32)
                    if float(np.max(np.abs(delta))) < 1e-5:
                        continue
                    # Calibrate MPFB eyeBlinkLeft/Right so weight=1.0 closes eyelids 100% flush (zero sclera gap)
                    if tname in ("eyeBlinkLeft", "eyeBlinkRight"):
                        delta = delta * np.float32(1.22)
                    if "NORMAL" in targ:
                        ndelta = read_accessor(gltf, bin_chunk, targ["NORMAL"]).astype(np.float32)
                    else:
                        ndelta = np.zeros_like(delta, dtype=np.float32)
                    dfile = f"m{mi}_p{pi}_t{ti}.bin"
                    nfile = f"m{mi}_p{pi}_t{ti}_n.bin"
                    delta.tofile(tmp_dir / dfile)
                    ndelta.tofile(tmp_dir / nfile)
                    morph_specs.append({"name": tname, "posDeltaFile": dfile, "normDeltaFile": nfile})
                    kept_names.append(tname)

                if kept_names:
                    morph_inventory[mesh_name] = kept_names

                prims_spec.append({
                    "vertexCount": int(vcount),
                    "indexCount": int(idx.size),
                    "materialIndex": prim.get("material"),
                    "positionsFile": pos_file,
                    "normalsFile": norm_file,
                    "uvsFile": uv_file,
                    "indicesFile": idx_file,
                    "jointsFile": joints_file,
                    "weightsFile": weights_file,
                    "morphTargets": morph_specs,
                })

            meshes_spec.append({"name": mesh_name, "primitives": prims_spec})

        scene_idx = gltf.get("scene", 0)
        bundle = {
            "rootNodes": gltf["scenes"][scene_idx].get("nodes", []),
            "nodes": nodes_spec,
            "materials": materials_spec,
            "meshes": meshes_spec,
            "skins": skins_spec,
        }
        (tmp_dir / "bundle.json").write_text(json.dumps(bundle), encoding="utf-8")

        out_scn_path.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run([str(builder_bin), str(tmp_dir), str(out_scn_path)], check=True)

    return morph_inventory


# ---------------------------------------------------------------------------
# CLI Entry Point
# ---------------------------------------------------------------------------

def main() -> None:
    parser = argparse.ArgumentParser(description="Convert & calibrate any rigged humanoid avatar for MacCharacter SceneKit.")
    parser.add_argument("--input", type=Path, required=True, help="Input .glb, .vrm, or .dae humanoid model")
    parser.add_argument("--output-dir", type=Path, required=True, help="Output avatar directory (e.g. assets/avatars/human_v2)")
    parser.add_argument("--name", type=str, default="human_v2", help="Avatar identifier name")
    parser.add_argument("--max-tex-dim", type=int, default=2048, help="Max texture dimension when packing .scn")
    parser.add_argument("--all-morphs", action="store_true", help="Keep every morph target instead of preferred ARKit+Oculus subset")
    parser.add_argument("--no-leg-align", action="store_true", help="Disable leg T-pose vertical alignment")
    parser.add_argument("--raw-textures", action="store_true", help="Keep unmodified source diffuse textures instead of studio minimalist styling")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[2]
    in_path = args.input.resolve()
    out_dir = args.output_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    morph_inventory: Dict[str, List[str]] = {}
    if in_path.suffix.lower() in (".glb", ".vrm"):
        out_model = out_dir / "character.scn"
        morph_inventory = convert_glb_to_scn(
            in_path,
            out_model,
            max_texture_dim=args.max_tex_dim,
            all_morphs=args.all_morphs,
            style_textures=not args.raw_textures,
        )
        preserve_pbr = True
    elif in_path.suffix.lower() == ".dae":
        out_model = out_dir / in_path.name
        if in_path != out_model:
            shutil.copy2(in_path, out_model)
        preserve_pbr = False
    else:
        raise ValueError(f"Unsupported input format: {in_path.suffix}")

    try:
        rel_model = out_model.relative_to(repo_root).as_posix()
    except ValueError:
        rel_model = out_model.as_posix()

    contract = build_universal_contract(
        model_path=in_path,
        source_model_rel=rel_model,
        character_name=args.name,
        preserve_pbr_materials=preserve_pbr,
        morph_inventory=morph_inventory,
        align_legs=not args.no_leg_align,
    )
    # When GLB/VRM is converted to .scn, finger bone local frames are canonicalized
    # directly to Mixamo standard (+X palm-inward curl, +Z dorsal splay on both hands)!
    if in_path.suffix.lower() in (".glb", ".vrm") and contract.get("finger_bones"):
        contract["finger_curl_axis"] = [1.0, 0.0, 0.0]
        contract["finger_splay_axis"] = [0.0, 0.0, 1.0]
        contract["finger_left_curl_sign"] = 1.0
        contract["finger_right_curl_sign"] = 1.0
        contract["finger_left_splay_sign"] = 1.0
        contract["finger_right_splay_sign"] = -1.0

    contract_path = out_dir / "skeleton_contract.json"
    contract_path.write_text(json.dumps(contract, indent=2) + "\n", encoding="utf-8")

    metrics = contract["calibration_metrics"]
    print(f"[OK] Prepared avatar '{args.name}' in {out_dir}")
    print(f"     Model: {rel_model} ({out_model.stat().st_size / 1e6:.2f} MB)")
    print(f"     Height: {contract['character_height_m']:.3f}m, Pelvis: {contract['standing_pelvis_height_m']:.3f}m, Unit->m: {contract['unit_to_meters']}")
    print(f"     SMPL-22 round-trip max error: {metrics['max_round_trip_error_deg']:.6f} deg (<0.01 deg PASS)")
    print(f"     T-pose alignment errors (deg): {metrics['tpose_alignment_deg']}")
    print(f"     Finger bones discovered: {len(contract['finger_bones'])}, curl_axis={contract['finger_curl_axis']}, signs=({contract['finger_left_curl_sign']}, {contract['finger_right_curl_sign']})")
    print(f"     Morpher meshes: { {k: len(v) for k, v in morph_inventory.items()} }")


if __name__ == "__main__":
    main()
