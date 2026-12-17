#!/usr/bin/env python3
"""Builds a rich cached behavioral latent library (z_library.npz) from
Meta Motivo's pretrained FB-CPR model (`facebook/metamotivo-S-1`) and its
inference buffer (`data/buffer_inference_500000.hdf5`).

Includes:
- Core locomotion & acrobatics: stand, walk, jog, run, sprint, jump, jump_high
- Turning & directional steering compass: turn_left, turn_right, spin,
  turn_walk_left, turn_walk_right, walk_a{-90,-60,-30,0,30,60,90,180}
- Rich human behaviors (built-in + custom zero-shot HumEnv rewards):
  crouch, sit, wave, raise_arms, stretch, balance_one_leg (yoga),
  hand_on_head, point_right, lie_down, lie_up, crawl, getup.

Once generated (~40 KB), runtime inference on Mac needs ONLY the 98 MB
`model.safetensors` and `z_library.npz` — zero 2.7 GB HDF5 loading at startup!
"""

from __future__ import annotations

import argparse
import time
from concurrent.futures import ProcessPoolExecutor
from functools import partial
from pathlib import Path
from typing import Callable, Dict, List, Tuple

import h5py
import mujoco
import numpy as np
import torch
import torch.nn.functional as F
from dm_control.utils import rewards as dmc_rewards
from gymnasium.wrappers import FlattenObservation
from huggingface_hub import hf_hub_download
from humenv import make_humenv
from humenv.env import make_from_name
from humenv.rewards import (
    get_center_of_mass_linvel,
    get_chest_upright,
    get_sensor_data,
    get_xmat,
    get_xpos,
)
from metamotivo.fb_cpr.huggingface import FBcprModel

# Built-in HumEnv reward specifications
BUILTIN_SKILL_REWARDS: Dict[str, str] = {
    "stand": "move-ego-0-0",
    "walk": "move-ego-0-1.5",
    "jog": "move-ego-0-2.5",
    "run": "move-ego-0-4.0",
    "sprint": "move-ego-0-5.0",
    "jump": "jump-1.6",
    "jump_high": "jump-1.8",
    "crouch": "crouch-0.6",
    "sit": "sitonground",
    "raise_arms": "raisearms-h-h",
    "wave": "raisearms-l-h",
    "crawl": "crawl-0.3-1-d",
    "lie_up": "lieonground-up",
    "lie_down": "lieonground-down",
    "spin": "rotate-y-4.0-0.8",
    # Egocentric steering compass ring (degrees CCW from forward)
    "walk_a0": "move-ego-0-1.5",
    "walk_a30": "move-ego-30-1.5",
    "walk_a-30": "move-ego--30-1.5",
    "walk_a60": "move-ego-60-1.5",
    "walk_a-60": "move-ego--60-1.5",
    "walk_a90": "move-ego-90-1.5",
    "walk_a-90": "move-ego--90-1.5",
    "walk_a180": "move-ego-180-1.5",
    "walk_left": "move-ego-90-1.5",
    "walk_right": "move-ego--90-1.5",
    "walk_back": "move-ego-180-1.5",
}


def _standing_base(m: mujoco.MjModel, d: mujoco.MjData, head_min: float = 1.38) -> float:
    head_z = float(get_xpos(m, d, "Head")[2])
    upright = float(get_chest_upright(m, d))
    h_r = dmc_rewards.tolerance(head_z, bounds=(head_min, float("inf")), margin=head_min, value_at_margin=0.01, sigmoid="linear")
    u_r = dmc_rewards.tolerance(upright, bounds=(0.9, float("inf")), margin=1.9, value_at_margin=0.0, sigmoid="linear")
    ctrl_r = (4.0 + float(dmc_rewards.tolerance(d.ctrl, margin=1.0, value_at_margin=0.0, sigmoid="quadratic").mean())) / 5.0
    return float(h_r * u_r * ctrl_r)


def _reward_balance_one_leg(m: mujoco.MjModel, d: mujoco.MjData) -> float:
    """Stand calmly upright on left leg with right foot lifted >= 0.30m (yoga/crane balance)."""
    base = _standing_base(m, d, head_min=1.36)
    vel = get_center_of_mass_linvel(m, d)[:2]
    still = float(dmc_rewards.tolerance(vel, margin=0.6).mean())
    r_foot_z = float(get_xpos(m, d, "R_Ankle")[2])
    l_foot_z = float(get_xpos(m, d, "L_Ankle")[2])
    lift_r = dmc_rewards.tolerance(r_foot_z, bounds=(0.32, 0.90), margin=0.25, value_at_margin=0.01, sigmoid="gaussian")
    plant_l = dmc_rewards.tolerance(l_foot_z, bounds=(0.0, 0.14), margin=0.15, value_at_margin=0.01, sigmoid="linear")
    return float(base * still * lift_r * plant_l)


def _reward_hand_on_head(m: mujoco.MjModel, d: mujoco.MjData) -> float:
    """Stand upright with right hand touching/near head (thinking/salute pose)."""
    base = _standing_base(m, d, head_min=1.38)
    vel = get_center_of_mass_linvel(m, d)[:2]
    still = float(dmc_rewards.tolerance(vel, margin=0.5).mean())
    head_p = get_xpos(m, d, "Head")
    r_hand_p = get_xpos(m, d, "R_Hand")
    l_hand_z = float(get_xpos(m, d, "L_Hand")[2])
    dist_rh = float(np.linalg.norm(r_hand_p - (head_p + np.array([0.0, 0.0, 0.08]))))
    near = dmc_rewards.tolerance(dist_rh, bounds=(0.0, 0.18), margin=0.35, value_at_margin=0.01, sigmoid="gaussian")
    l_low = dmc_rewards.tolerance(l_hand_z, bounds=(0.0, 1.05), margin=0.30, value_at_margin=0.05, sigmoid="linear")
    return float(base * still * near * l_low)


def _reward_point_right(m: mujoco.MjModel, d: mujoco.MjData) -> float:
    """Stand upright with right arm extended forward at chest/shoulder height to point."""
    base = _standing_base(m, d, head_min=1.38)
    vel = get_center_of_mass_linvel(m, d)[:2]
    still = float(dmc_rewards.tolerance(vel, margin=0.5).mean())
    chest_p = get_xpos(m, d, "Chest")
    chest_R = get_xmat(m, d, "Chest")
    # Chest local +Z is forward in HumEnv SMPL frame!
    fwd_world = chest_R[:, 2]
    r_hand_rel = get_xpos(m, d, "R_Hand") - chest_p
    fwd_proj = float(np.dot(r_hand_rel, fwd_world))
    r_hand_z = float(get_xpos(m, d, "R_Hand")[2])
    l_hand_z = float(get_xpos(m, d, "L_Hand")[2])
    ext_r = dmc_rewards.tolerance(fwd_proj, bounds=(0.42, 0.85), margin=0.30, value_at_margin=0.01, sigmoid="gaussian")
    h_r = dmc_rewards.tolerance(r_hand_z, bounds=(1.18, 1.52), margin=0.25, value_at_margin=0.01, sigmoid="gaussian")
    l_low = dmc_rewards.tolerance(l_hand_z, bounds=(0.0, 1.05), margin=0.30, value_at_margin=0.05, sigmoid="linear")
    return float(base * still * ext_r * h_r * l_low)


def _reward_turn_walk(m: mujoco.MjModel, d: mujoco.MjData, yaw_sign: float) -> float:
    """Natural human curving walk: walk forward (~1.4 m/s) while smoothly yawing left (+1) or right (-1)."""
    base = _standing_base(m, d, head_min=1.35)
    chest_R = get_xmat(m, d, "Chest")
    fwd_xy = chest_R[:2, 2]
    fwd_xy = fwd_xy / (np.linalg.norm(fwd_xy) + 1e-6)
    vel_xy = get_center_of_mass_linvel(m, d)[:2]
    fwd_spd = float(np.dot(vel_xy, fwd_xy))
    spd_r = dmc_rewards.tolerance(fwd_spd, bounds=(1.1, 1.9), margin=1.0, value_at_margin=0.05, sigmoid="gaussian")
    gyro = get_sensor_data(m, d, "Pelvis_gyro")
    # Pelvis local +Y is vertical up -> positive gyro[1] = turning left (CCW)
    yaw_rate = float(yaw_sign * gyro[1])
    yaw_r = dmc_rewards.tolerance(yaw_rate, bounds=(1.2, 3.2), margin=1.2, value_at_margin=0.05, sigmoid="gaussian")
    return float(base * spd_r * yaw_r)


def _reward_turn_in_place(m: mujoco.MjModel, d: mujoco.MjData, yaw_sign: float) -> float:
    """Symmetric upright in-place human turn: +1 = left (CCW, +yaw), -1 = right (CW, -yaw)."""
    base = _standing_base(m, d, head_min=1.34)
    vel_xy = get_center_of_mass_linvel(m, d)[:2]
    still = float(dmc_rewards.tolerance(vel_xy, margin=1.5).mean())
    gyro = get_sensor_data(m, d, "Pelvis_gyro")
    yaw_rate = float(yaw_sign * gyro[1])
    yaw_r = dmc_rewards.tolerance(yaw_rate, bounds=(2.8, 7.0), margin=1.8, value_at_margin=0.01, sigmoid="linear")
    return float(base * (0.25 + 0.75 * still) * yaw_r)


def _reward_stand_calm(m: mujoco.MjModel, d: mujoco.MjData) -> float:
    """Natural relaxed human idle stance: contrapposto weight shift, dropped shoulders,
    arms close to sides with gentle ~12 deg forward elbow bend, and palms facing inward."""
    base = _standing_base(m, d, head_min=1.43)
    vel_xy = get_center_of_mass_linvel(m, d)[:2]
    still = float(dmc_rewards.tolerance(vel_xy, margin=0.35).mean())

    pelvis_p = get_xpos(m, d, "Pelvis")
    pelvis_R = get_xmat(m, d, "Pelvis")

    # Express elbows, hands, and ankles in Pelvis local frame (+X left, +Y up, +Z fwd)
    l_el = pelvis_R.T @ (get_xpos(m, d, "L_Elbow") - pelvis_p)
    r_el = pelvis_R.T @ (get_xpos(m, d, "R_Elbow") - pelvis_p)
    l_ha = pelvis_R.T @ (get_xpos(m, d, "L_Hand") - pelvis_p)
    r_ha = pelvis_R.T @ (get_xpos(m, d, "R_Hand") - pelvis_p)
    l_an = pelvis_R.T @ (get_xpos(m, d, "L_Ankle") - pelvis_p)
    r_an = pelvis_R.T @ (get_xpos(m, d, "R_Ankle") - pelvis_p)

    # 1. Arms close to sides (eliminate outward A-frame flare) + soft forward elbow drape
    arms_close = (
        dmc_rewards.tolerance(abs(float(l_el[0])), bounds=(0.14, 0.21), margin=0.12, value_at_margin=0.05, sigmoid="gaussian")
        * dmc_rewards.tolerance(abs(float(r_el[0])), bounds=(0.14, 0.21), margin=0.12, value_at_margin=0.05, sigmoid="gaussian")
        * dmc_rewards.tolerance(abs(float(l_ha[0])), bounds=(0.15, 0.23), margin=0.12, value_at_margin=0.05, sigmoid="gaussian")
        * dmc_rewards.tolerance(abs(float(r_ha[0])), bounds=(0.15, 0.23), margin=0.12, value_at_margin=0.05, sigmoid="gaussian")
    )
    hands_drape = (
        dmc_rewards.tolerance(float(l_ha[1]), bounds=(-0.22, -0.05), margin=0.20, value_at_margin=0.05, sigmoid="gaussian")
        * dmc_rewards.tolerance(float(r_ha[1]), bounds=(-0.22, -0.05), margin=0.20, value_at_margin=0.05, sigmoid="gaussian")
        * dmc_rewards.tolerance(float(l_ha[2]), bounds=(0.03, 0.14), margin=0.15, value_at_margin=0.05, sigmoid="gaussian")
        * dmc_rewards.tolerance(float(r_ha[2]), bounds=(0.03, 0.14), margin=0.15, value_at_margin=0.05, sigmoid="gaussian")
    )

    # 2. Palms facing naturally INWARD toward thighs (-Y_hand -> -X_pelvis left, +X_pelvis right)
    #    and thumbs pointing naturally FORWARD (+Z_hand -> +Z_pelvis)
    R_lh = pelvis_R.T @ get_xmat(m, d, "L_Hand")
    R_rh = pelvis_R.T @ get_xmat(m, d, "R_Hand")
    l_palm_in = float(-R_lh[0, 1])   # want < -0.80 -> negate so > +0.80
    r_palm_in = float(-R_rh[0, 1])   # want > +0.80
    l_thumb_fwd = float(R_lh[2, 2])  # want > +0.75
    r_thumb_fwd = float(R_rh[2, 2])  # want > +0.75
    palms_natural = (
        dmc_rewards.tolerance(-l_palm_in, bounds=(0.80, 1.0), margin=0.50, value_at_margin=0.05, sigmoid="linear")
        * dmc_rewards.tolerance(r_palm_in, bounds=(0.80, 1.0), margin=0.50, value_at_margin=0.05, sigmoid="linear")
        * dmc_rewards.tolerance(l_thumb_fwd, bounds=(0.75, 1.0), margin=0.50, value_at_margin=0.05, sigmoid="linear")
        * dmc_rewards.tolerance(r_thumb_fwd, bounds=(0.75, 1.0), margin=0.50, value_at_margin=0.05, sigmoid="linear")
    )

    # 3. Subtle natural human contrapposto stance (comfortable foot width + slight front-back stagger)
    stance_w = abs(float(l_an[0] - r_an[0]))
    stagger = abs(float(l_an[2] - r_an[2]))
    contrapposto = (
        dmc_rewards.tolerance(stance_w, bounds=(0.17, 0.30), margin=0.15, value_at_margin=0.1, sigmoid="gaussian")
        * dmc_rewards.tolerance(stagger, bounds=(0.03, 0.14), margin=0.10, value_at_margin=0.25, sigmoid="gaussian")
    )

    return float(base * still * (0.25 + 0.75 * arms_close * hands_drape * palms_natural * contrapposto))


CUSTOM_SKILL_REWARDS: Dict[str, Callable[[mujoco.MjModel, mujoco.MjData], float]] = {
    "stand_calm": _reward_stand_calm,
    "balance_one_leg": _reward_balance_one_leg,
    "hand_on_head": _reward_hand_on_head,
    "point_right": _reward_point_right,
    "turn_left": partial(_reward_turn_in_place, yaw_sign=1.0),
    "turn_right": partial(_reward_turn_in_place, yaw_sign=-1.0),
    "turn_walk_left": partial(_reward_turn_walk, yaw_sign=1.0),
    "turn_walk_right": partial(_reward_turn_walk, yaw_sign=-1.0),
}


def _relabel_chunk_multi(
    chunk: Tuple[np.ndarray, np.ndarray, np.ndarray],
    xml_path: str,
    sim_dt: float,
    builtin_names: List[str],
    custom_names: List[str],
) -> np.ndarray:
    """Runs ONE mj_forward per transition and evaluates ALL built-in + custom rewards."""
    qpos_c, qvel_c, act_c = chunk
    n = qpos_c.shape[0]
    m = mujoco.MjModel.from_xml_path(xml_path)
    m.opt.timestep = sim_dt
    d = mujoco.MjData(m)
    builtin_fns = [make_from_name(name) for name in builtin_names]
    custom_fns = [CUSTOM_SKILL_REWARDS[name] for name in custom_names]
    total_k = len(builtin_fns) + len(custom_fns)
    out = np.zeros((n, total_k), dtype=np.float32)

    for i in range(n):
        d.qpos[:] = qpos_c[i]
        d.qvel[:] = qvel_c[i]
        d.ctrl[:] = act_c[i]
        mujoco.mj_forward(m, d)
        for k, rfn in enumerate(builtin_fns):
            out[i, k] = float(rfn.compute(m, d))
        offset = len(builtin_fns)
        for k, cfn in enumerate(custom_fns):
            out[i, offset + k] = float(cfn(m, d))
    return out


def build_z_library(
    repo_id: str = "facebook/metamotivo-S-1",
    num_samples: int = 125_000,
    max_workers: int = 8,
    out_path: Path = Path("training/physics/phase1_phc/z_library.npz"),
) -> Path:
    t0 = time.perf_counter()
    print(f"[Z-LIB] Loading pretrained Meta Motivo model: {repo_id}")
    model = FBcprModel.from_pretrained(repo_id)
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    model.to(device)
    model.cfg.device = device
    print(f"[Z-LIB] Model ready on {device} in {time.perf_counter() - t0:.2f}s")

    buffer_path = hf_hub_download(
        repo_id=repo_id,
        filename="data/buffer_inference_500000.hdf5",
        repo_type="model",
    )

    with h5py.File(buffer_path, "r") as hf:
        total = hf["next_qpos"].shape[0]
        n = min(num_samples, total)
        stride = max(1, total // n)
        print(f"[Z-LIB] Loading {n:,} / {total:,} transitions (stride={stride}) from inference buffer...")
        next_qpos = hf["next_qpos"][::stride][:n]
        next_qvel = hf["next_qvel"][::stride][:n]
        action = hf["action"][::stride][:n]
        next_obs = hf["next_observation"][::stride][:n].astype(np.float32)

    xml_path = str(Path(__file__).resolve().parent / "smpl_humanoid.xml")
    env, _ = make_humenv(
        num_envs=1,
        xml=xml_path,
        wrappers=[FlattenObservation],
        state_init="Default",
        render_mode=None,
    )
    sim_dt = float(env.unwrapped.model.opt.timestep)

    builtin_keys = list(BUILTIN_SKILL_REWARDS.keys())
    builtin_specs = [BUILTIN_SKILL_REWARDS[k] for k in builtin_keys]
    custom_keys = list(CUSTOM_SKILL_REWARDS.keys())
    all_keys = builtin_keys + custom_keys

    print(
        f"[Z-LIB] Relabeling {n:,} transitions across {len(all_keys)} skills "
        f"({len(builtin_keys)} built-in + {len(custom_keys)} custom) using {max_workers} processes..."
    )
    t_rel = time.perf_counter()
    chunk_size = int(np.ceil(n / max_workers))
    chunks = [
        (next_qpos[i : i + chunk_size], next_qvel[i : i + chunk_size], action[i : i + chunk_size])
        for i in range(0, n, chunk_size)
    ]
    worker_fn = partial(
        _relabel_chunk_multi,
        xml_path=xml_path,
        sim_dt=sim_dt,
        builtin_names=builtin_specs,
        custom_names=custom_keys,
    )
    with ProcessPoolExecutor(max_workers=max_workers) as ex:
        parts = list(ex.map(worker_fn, chunks))
    rewards_mat = np.concatenate(parts, axis=0)
    print(f"[Z-LIB] Relabeled all {len(all_keys)} skills in {time.perf_counter() - t_rel:.2f}s")

    print(f"[Z-LIB] Computing backward_map B(next_obs) on {device}...")
    t_b = time.perf_counter()
    bs = 10_000
    B_chunks = []
    with torch.no_grad():
        for i in range(0, n, bs):
            obs_t = torch.from_numpy(next_obs[i : i + bs]).to(device)
            B_chunks.append(model.backward_map(obs_t).cpu())
    B_all = torch.cat(B_chunks, dim=0)
    print(f"[Z-LIB] Computed B_all {tuple(B_all.shape)} in {time.perf_counter() - t_b:.2f}s")

    z_dict: Dict[str, np.ndarray] = {}
    with torch.no_grad():
        for k, skill in enumerate(all_keys):
            r = torch.from_numpy(rewards_mat[:, k : k + 1])
            # Sharper temperature (15.0) for sparse custom poses so top demonstrations dominate cleanly
            temp = 15.0 if skill in CUSTOM_SKILL_REWARDS else 10.0
            w = F.softmax(temp * r, dim=0)
            wr = r * w
            z_raw = torch.matmul(wr.T, B_all)
            z_proj = model.project_z(z_raw.to(device)).cpu().numpy().reshape(-1).astype(np.float32)
            z_dict[skill] = z_proj
            print(
                f"  - {skill:16s}: r_mean={float(r.mean()):.4f}, r_max={float(r.max()):.3f}, "
                f"||z||={float(np.linalg.norm(z_proj)):.2f}"
            )

        # Clean aliases & goal-inference standing latent
        obs0, _ = env.reset()
        z_goal_stand = (
            model.goal_inference(torch.from_numpy(obs0[None].astype(np.float32)).to(device))
            .cpu()
            .numpy()
            .reshape(-1)
            .astype(np.float32)
        )
        z_dict["stand_goal"] = z_goal_stand
        z_dict["getup"] = z_dict["stand"].copy()
        z_dict["stretch"] = z_dict["raise_arms"].copy()
        z_dict["yoga"] = z_dict["balance_one_leg"].copy()

    out_path.parent.mkdir(parents=True, exist_ok=True)
    np.savez_compressed(out_path, **z_dict)
    print(
        f"[Z-LIB] Saved {len(z_dict)} cached task latents -> {out_path} "
        f"({out_path.stat().st_size / 1024:.1f} KB) in {time.perf_counter() - t0:.1f}s total"
    )
    return out_path


def main() -> None:
    parser = argparse.ArgumentParser(description="Build rich cached Meta Motivo task latent library.")
    parser.add_argument("--repo-id", type=str, default="facebook/metamotivo-S-1")
    parser.add_argument("--num-samples", type=int, default=125_000)
    parser.add_argument("--max-workers", type=int, default=8)
    parser.add_argument(
        "--out",
        type=Path,
        default=Path(__file__).resolve().parent / "z_library.npz",
    )
    args = parser.parse_args()
    build_z_library(
        repo_id=args.repo_id,
        num_samples=args.num_samples,
        max_workers=args.max_workers,
        out_path=args.out,
    )


if __name__ == "__main__":
    main()
