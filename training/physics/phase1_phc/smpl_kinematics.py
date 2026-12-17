"""Exact HumEnv MuJoCo SMPL-24 -> Canonical SMPL-22 PoseFrame extraction & UDP streaming.

Coordinate frame contract (matches shared/skeleton_contract.json & PoseStreamProtocol.swift):
- Canonical SMPL-22 world frame: Y-up, +Z forward, +X left.
- HumEnv MuJoCo world frame: Z-up, -Y forward, +X left.
- HumEnv body local frames at rest (qpos[7:] == 0) are ALREADY aligned with canonical SMPL
  (+X left, +Y up, +Z forward), because Pelvis default quat is [w=cos(45°), x=sin(45°), 0, 0].
- Therefore:
    R_smpl_from_mj = [[1,  0, 0],
                      [0,  0, 1],
                      [0, -1, 0]]   (det = +1)
    root_pos_smpl   = R_smpl_from_mj @ pelvis_pos_mj = (x_mj, z_mj, -y_mj)
    R_pelvis_smpl   = R_smpl_from_mj @ R_pelvis_mj
    R_local_smpl[j] = R_parent_mj.T @ R_body_mj      for j = 1..21
"""

from __future__ import annotations

import json
import math
import socket
import struct
import time
from dataclasses import dataclass
from typing import Dict, List, Optional, Tuple

import mujoco
import numpy as np
from scipy.spatial.transform import Rotation

# Exact canonical SMPL-22 joint order from shared/skeleton_contract.json
SMPL22_NAMES: Tuple[str, ...] = (
    "pelvis",         # 0
    "left_hip",       # 1
    "right_hip",      # 2
    "spine1",         # 3
    "left_knee",      # 4
    "right_knee",     # 5
    "spine2",         # 6
    "left_ankle",     # 7
    "right_ankle",    # 8
    "spine3",         # 9
    "left_foot",      # 10
    "right_foot",     # 11
    "neck",           # 12
    "left_collar",    # 13
    "right_collar",   # 14
    "head",           # 15
    "left_shoulder",  # 16
    "right_shoulder", # 17
    "left_elbow",     # 18
    "right_elbow",    # 19
    "left_wrist",     # 20
    "right_wrist",    # 21
)

# Exact 1-to-1 mapping from canonical SMPL-22 order to HumEnv robot.xml body names
HUMENV_TO_SMPL22_BODIES: Tuple[str, ...] = (
    "Pelvis",      # 0:  pelvis
    "L_Hip",       # 1:  left_hip
    "R_Hip",       # 2:  right_hip
    "Torso",       # 3:  spine1
    "L_Knee",      # 4:  left_knee
    "R_Knee",      # 5:  right_knee
    "Spine",       # 6:  spine2
    "L_Ankle",     # 7:  left_ankle
    "R_Ankle",     # 8:  right_ankle
    "Chest",       # 9:  spine3
    "L_Toe",       # 10: left_foot
    "R_Toe",       # 11: right_foot
    "Neck",        # 12: neck
    "L_Thorax",    # 13: left_collar
    "R_Thorax",    # 14: right_collar
    "Head",        # 15: head
    "L_Shoulder",  # 16: left_shoulder
    "R_Shoulder",  # 17: right_shoulder
    "L_Elbow",     # 18: left_elbow
    "R_Elbow",     # 19: right_elbow
    "L_Wrist",     # 20: left_wrist
    "R_Wrist",     # 21: right_wrist
)

# Foot contact body names matching PoseFrame.footContacts: [L_ankle, L_toe, R_ankle, R_toe]
FOOT_CONTACT_BODIES: Tuple[str, ...] = ("L_Ankle", "L_Toe", "R_Ankle", "R_Toe")

# SO(3) rotation from HumEnv MuJoCo Z-up (-Y fwd) world -> SMPL Y-up (+Z fwd) world
R_SMPL_FROM_MJ = np.array(
    [
        [1.0,  0.0, 0.0],
        [0.0,  0.0, 1.0],
        [0.0, -1.0, 0.0],
    ],
    dtype=np.float64,
)

# Binary UDP PoseFrame packet format locked with Phase 2 (MuJoCoStreamBackend.swift):
# <4sHHQd3ff88f4f = 408 bytes little-endian:
#   magic (4s = b"MCPF"), version (H = 1), flags (H = 0), seq (Q), timestamp_s (d),
#   root_pos_m (3f), root_yaw (f), smpl_quats_xyzw (88f), foot_contacts (4f)
BINARY_MAGIC = b"MCPF"
BINARY_VERSION = 1
BINARY_STRUCT = struct.Struct("<4sHHQd3ff88f4f")
assert BINARY_STRUCT.size == 408


@dataclass(slots=True)
class PoseFrameData:
    seq: int
    timestamp_s: float
    root_pos_m: np.ndarray        # shape (3,) float32 — SMPL Y-up meters
    root_yaw: float               # radians around +Y
    smpl_quats_xyzw: np.ndarray   # shape (22, 4) float32 — unit quaternions [x, y, z, w]
    foot_contacts: np.ndarray     # shape (4,) float32 — [L_ankle, L_toe, R_ankle, R_toe] in [0, 1]


class HumEnvKinematicsCache:
    """Precomputed MuJoCo body/geom IDs for fast zero-allocation 60+ Hz extraction."""

    def __init__(self, model: mujoco.MjModel) -> None:
        self.body_ids: List[int] = []
        self.parent_ids: List[int] = []
        for bname in HUMENV_TO_SMPL22_BODIES:
            bid = mujoco.mj_name2id(model, mujoco.mjtObj.mjOBJ_BODY, bname)
            if bid < 0:
                raise ValueError(f"Body '{bname}' not found in MuJoCo model.")
            self.body_ids.append(int(bid))
            self.parent_ids.append(int(model.body_parentid[bid]))

        self.floor_geom_id = mujoco.mj_name2id(model, mujoco.mjtObj.mjOBJ_GEOM, "floor")
        self.foot_geom_to_slot: Dict[int, int] = {}
        self.foot_body_ids: List[int] = []
        for slot, bname in enumerate(FOOT_CONTACT_BODIES):
            bid = mujoco.mj_name2id(model, mujoco.mjtObj.mjOBJ_BODY, bname)
            self.foot_body_ids.append(int(bid))
            for gid in range(model.ngeom):
                if int(model.geom_bodyid[gid]) == int(bid):
                    self.foot_geom_to_slot[gid] = slot


def _mat_to_quat_xyzw(R: np.ndarray) -> np.ndarray:
    """Convert 3x3 rotation matrix to unit quaternion [x, y, z, w] with canonical w >= 0."""
    q = Rotation.from_matrix(R).as_quat()  # scipy returns [x, y, z, w]
    if q[3] < 0.0:
        q = -q
    norm = float(np.linalg.norm(q))
    if norm > 1e-12:
        q = q / norm
    return q.astype(np.float32)


def extract_smpl22_pose_frame(
    model: mujoco.MjModel,
    data: mujoco.MjData,
    cache: Optional[HumEnvKinematicsCache] = None,
    seq: int = 0,
    timestamp_s: Optional[float] = None,
) -> PoseFrameData:
    """Extracts a canonical SMPL-22 PoseFrame directly from HumEnv MuJoCo state."""
    if cache is None:
        cache = HumEnvKinematicsCache(model)

    pelvis_id = cache.body_ids[0]
    pelvis_pos_mj = data.xpos[pelvis_id]
    root_pos_smpl = (R_SMPL_FROM_MJ @ pelvis_pos_mj).astype(np.float32)

    R_pelvis_mj = data.xmat[pelvis_id].reshape(3, 3)
    R_pelvis_smpl = R_SMPL_FROM_MJ @ R_pelvis_mj

    # Forward direction (+Z in pelvis local frame) projected onto SMPL XZ ground plane
    fwd_smpl = R_pelvis_smpl[:, 2]
    root_yaw = float(math.atan2(float(fwd_smpl[0]), float(fwd_smpl[2])))

    quats = np.zeros((22, 4), dtype=np.float32)
    quats[0] = _mat_to_quat_xyzw(R_pelvis_smpl)

    for j in range(1, 22):
        bid = cache.body_ids[j]
        pid = cache.parent_ids[j]
        R_body = data.xmat[bid].reshape(3, 3)
        R_parent = data.xmat[pid].reshape(3, 3)
        R_local = R_parent.T @ R_body
        quats[j] = _mat_to_quat_xyzw(R_local)

    # Real MuJoCo floor contacts for [L_Ankle, L_Toe, R_Ankle, R_Toe]
    contacts = np.zeros(4, dtype=np.float32)
    for c_idx in range(data.ncon):
        con = data.contact[c_idx]
        g1, g2 = int(con.geom1), int(con.geom2)
        if g1 == cache.floor_geom_id and g2 in cache.foot_geom_to_slot:
            contacts[cache.foot_geom_to_slot[g2]] = 1.0
        elif g2 == cache.floor_geom_id and g1 in cache.foot_geom_to_slot:
            contacts[cache.foot_geom_to_slot[g1]] = 1.0

    ts = time.time() if timestamp_s is None else float(timestamp_s)
    return PoseFrameData(
        seq=seq,
        timestamp_s=ts,
        root_pos_m=root_pos_smpl,
        root_yaw=root_yaw,
        smpl_quats_xyzw=quats,
        foot_contacts=contacts,
    )


def encode_pose_frame_json(frame: PoseFrameData) -> bytes:
    """Encodes PoseFrameData into compact UTF-8 JSON matching MuJoCoStreamBackend.swift."""
    payload = {
        "seq": int(frame.seq),
        "timestamp_s": round(float(frame.timestamp_s), 6),
        "root_pos_m": [round(float(v), 5) for v in frame.root_pos_m],
        "root_yaw": round(float(frame.root_yaw), 5),
        "smpl_quats_xyzw": [
            [round(float(c), 5) for c in frame.smpl_quats_xyzw[j]]
            for j in range(22)
        ],
        "foot_contacts": [round(float(c), 3) for c in frame.foot_contacts],
    }
    return json.dumps(payload, separators=(",", ":")).encode("utf-8")


def encode_pose_frame_binary(frame: PoseFrameData, flags: int = 0) -> bytes:
    """Encodes PoseFrameData into 408-byte little-endian MCPF binary packet."""
    flat_quats = frame.smpl_quats_xyzw.reshape(88).astype(np.float32)
    return BINARY_STRUCT.pack(
        BINARY_MAGIC,
        BINARY_VERSION,
        int(flags),
        int(frame.seq),
        float(frame.timestamp_s),
        float(frame.root_pos_m[0]),
        float(frame.root_pos_m[1]),
        float(frame.root_pos_m[2]),
        float(frame.root_yaw),
        *(float(x) for x in flat_quats),
        float(frame.foot_contacts[0]),
        float(frame.foot_contacts[1]),
        float(frame.foot_contacts[2]),
        float(frame.foot_contacts[3]),
    )


def decode_pose_frame_binary(packet: bytes) -> PoseFrameData:
    """Decodes a 408-byte MCPF binary packet back into PoseFrameData (for tests/verification)."""
    if len(packet) != BINARY_STRUCT.size:
        raise ValueError(f"Expected {BINARY_STRUCT.size} bytes, got {len(packet)}")
    unpacked = BINARY_STRUCT.unpack(packet)
    magic, version, _flags, seq, ts = unpacked[0:5]
    if magic != BINARY_MAGIC or version != BINARY_VERSION:
        raise ValueError(f"Invalid header: magic={magic!r}, version={version}")
    root_pos = np.array(unpacked[5:8], dtype=np.float32)
    root_yaw = float(unpacked[8])
    quats = np.array(unpacked[9:97], dtype=np.float32).reshape(22, 4)
    contacts = np.array(unpacked[97:101], dtype=np.float32)
    return PoseFrameData(
        seq=int(seq),
        timestamp_s=float(ts),
        root_pos_m=root_pos,
        root_yaw=root_yaw,
        smpl_quats_xyzw=quats,
        foot_contacts=contacts,
    )


class UDPPoseStreamer:
    """Non-blocking local UDP PoseFrame emitter (default 127.0.0.1:19870)."""

    def __init__(self, target: str = "127.0.0.1:19870", fmt: str = "json") -> None:
        host, port_s = target.rsplit(":", 1)
        self.host = host
        self.port = int(port_s)
        if fmt not in ("json", "binary"):
            raise ValueError(f"Unsupported UDP format: {fmt}")
        self.fmt = fmt
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.packets_sent = 0

    def send(self, frame: PoseFrameData) -> int:
        payload = (
            encode_pose_frame_json(frame)
            if self.fmt == "json"
            else encode_pose_frame_binary(frame)
        )
        sent = self.sock.sendto(payload, (self.host, self.port))
        self.packets_sent += 1
        return sent

    def close(self) -> None:
        self.sock.close()
