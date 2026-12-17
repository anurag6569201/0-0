"""Exact conversion between canonical SMPL-22 151-dim features (Y-up, +Z forward)
and MuJoCo 70-dim qpos (Z-up, +X forward, +Y left) for mushroom_humanoid.xml.
"""

from __future__ import annotations

import numpy as np
from scipy.spatial.transform import Rotation

# Basis change matrix P mapping SMPL vector v_smpl = (x_left, y_up, z_fwd)
# into MuJoCo vector v_mj = (z_fwd, x_left, y_up):
#   v_mj = P @ v_smpl
P_SMPL_TO_MJ = np.array([
    [0.0, 0.0, 1.0],
    [1.0, 0.0, 0.0],
    [0.0, 1.0, 0.0],
], dtype=np.float64)


def col6d_to_mat(r6: np.ndarray) -> np.ndarray:
    a1 = r6[..., :3]
    a2 = r6[..., 3:6]
    b1 = a1 / (np.linalg.norm(a1, axis=-1, keepdims=True) + 1e-8)
    b2 = a2 - np.sum(b1 * a2, axis=-1, keepdims=True) * b1
    b2 = b2 / (np.linalg.norm(b2, axis=-1, keepdims=True) + 1e-8)
    b3 = np.cross(b1, b2)
    return np.stack([b1, b2, b3], axis=-1)


def smpl_rot_to_mj_rot(R_smpl: np.ndarray) -> np.ndarray:
    """Conjugate SMPL rotation matrix into MuJoCo basis: R_mj = P @ R_smpl @ P^T."""
    return P_SMPL_TO_MJ @ R_smpl @ P_SMPL_TO_MJ.T


def feats151_to_mujoco_qpos_seq(feats: np.ndarray, mj_model) -> np.ndarray:
    """Converts (T, 151) canonical SMPL-22 features into (T, nq) MuJoCo qpos sequence."""
    T = feats.shape[0]
    qpos_seq = np.zeros((T, mj_model.nq), dtype=np.float64)

    # Map body names -> qpos start indices for the 3 hinge joints (x, y, z)
    joint_qadr = {}
    for j_id in range(mj_model.njnt):
        jname = mj_model.joint(j_id).name
        if jname != "root":
            joint_qadr[jname] = int(mj_model.jnt_qposadr[j_id])

    smpl_names = [
        "pelvis", "left_hip", "right_hip", "spine1", "left_knee", "right_knee",
        "spine2", "left_ankle", "right_ankle", "spine3", "left_foot", "right_foot",
        "neck", "left_collar", "right_collar", "head",
        "left_shoulder", "right_shoulder", "left_elbow", "right_elbow",
        "left_wrist", "right_wrist",
    ]

    rot_mats_smpl = col6d_to_mat(feats[:, 7:139].reshape(T, 22, 6).astype(np.float64))

    # Integrate root world position and yaw
    wx, wz, wyaw = 0.0, 0.0, 0.0
    for t in range(T):
        wyaw += float(feats[t, 3])
        cy, sy = np.cos(wyaw), np.sin(wyaw)
        ldx, ldz = float(feats[t, 0]), float(feats[t, 1])
        wx += cy * ldx - sy * ldz
        wz += sy * ldx + cy * ldz
        ry = float(feats[t, 2])

        # SMPL (wx, ry, wz) -> MuJoCo (wz, wx, ry)
        qpos_seq[t, 0] = wz
        qpos_seq[t, 1] = wx
        qpos_seq[t, 2] = max(0.15, ry + 0.04)

        # Root orientation = yaw_rot * local_pelvis_rot
        r_yaw = Rotation.from_euler("y", wyaw).as_matrix()
        r_root_mj = smpl_rot_to_mj_rot(r_yaw @ rot_mats_smpl[t, 0])
        q_xyzw = Rotation.from_matrix(r_root_mj).as_quat()
        # MuJoCo freejoint quaternion order is [w, x, y, z]!
        qpos_seq[t, 3:7] = [q_xyzw[3], q_xyzw[0], q_xyzw[1], q_xyzw[2]]

        # 21 non-root joints -> intrinsic XYZ Euler angles matching x, y, z hinge order!
        for j in range(1, 22):
            r_mj = smpl_rot_to_mj_rot(rot_mats_smpl[t, j])
            eul = Rotation.from_matrix(r_mj).as_euler("XYZ", degrees=False)
            bname = smpl_names[j]
            qpos_seq[t, joint_qadr[f"{bname}_x"]] = np.clip(eul[0], -2.2, 2.2)
            qpos_seq[t, joint_qadr[f"{bname}_y"]] = np.clip(eul[1], -2.2, 2.2)
            qpos_seq[t, joint_qadr[f"{bname}_z"]] = np.clip(eul[2], -2.2, 2.2)

    return qpos_seq
