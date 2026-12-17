#!/usr/bin/env python3
"""Interactive MuJoCo 3D Viewer for Mushroom on Apple Silicon Mac.

Run with mjpython (included with mujoco on macOS!):
  .venv/bin/mjpython training/physics/view_mushroom_mujoco.py --mode policy --ckpt checkpoints/mujoco_ppo/policy.pt
  .venv/bin/mjpython training/physics/view_mushroom_mujoco.py --mode replay --feat datasets/unified/features/mixamo_desktop_running_normal-walking.npy

Interactive hotkeys inside the MuJoCo 3D window:
  1 = Stand still & balance (indefinite!)
  2 = Walk forward
  3 = Stay on ONE leg + put right hand on head!
  4 = Jump / One-leg hop!
  5 = Sit / crouch low
  6 = Swim on ground (prone)
  R = Reset standing
  (Ctrl + Right-Drag on Mushroom's torso to SHOVE him and watch him catch his balance!)
"""

from __future__ import annotations

import argparse
import time
from pathlib import Path

import mujoco
import mujoco.viewer
import numpy as np

from smpl_to_mujoco import feats151_to_mujoco_qpos_seq

TASK_NAMES = {
    0: "1: STAND STILL & BALANCE",
    1: "2: WALK FORWARD",
    2: "3: ONE LEG + HAND ON HEAD",
    3: "4: JUMP / HOP",
    4: "5: CROUCH / SIT LOW",
    5: "6: PRONE SWIM ON GROUND",
}


def build_obs_np(model: mujoco.MjModel, data: mujoco.MjData, task_id: int, phase: float,
                 site_ids: dict) -> np.ndarray:
    """Matches train_mujoco_ppo_rocm.py observation vector 1:1."""
    # Root height + root orientation + root velocities + joint pos + joint vel
    root_z = np.array([data.qpos[2]], dtype=np.float32)
    root_quat = data.qpos[3:7].astype(np.float32)
    root_vel = np.clip(data.qvel[:6], -10.0, 10.0).astype(np.float32)
    j_pos = data.qpos[7:].astype(np.float32)
    j_vel = np.clip(data.qvel[6:], -20.0, 20.0).astype(np.float32)

    # Key site relative vectors (head, hands, feet relative to pelvis)
    pelvis = data.site_xpos[site_ids["pelvis"]]
    rel_sites = np.concatenate([
        (data.site_xpos[site_ids[k]] - pelvis).astype(np.float32)
        for k in ("head", "left_wrist", "right_wrist", "left_ankle", "right_ankle")
    ])
    foot_z = np.array([
        data.site_xpos[site_ids["left_ankle"]][2],
        data.site_xpos[site_ids["right_ankle"]][2],
    ], dtype=np.float32)

    task_oh = np.zeros(6, dtype=np.float32)
    task_oh[task_id] = 1.0
    phase_vec = np.array([np.sin(phase), np.cos(phase)], dtype=np.float32)

    return np.concatenate([root_z, root_quat, root_vel, j_pos, j_vel, rel_sites, foot_z, task_oh, phase_vec])


def run_viewer(args: argparse.Namespace) -> None:
    model = mujoco.MjModel.from_xml_path(str(args.xml))
    data = mujoco.MjData(model)

    site_ids = {
        k: mujoco.mj_name2id(model, mujoco.mjtObj.mjOBJ_SITE, f"site_{k}")
        for k in ("pelvis", "head", "left_wrist", "right_wrist", "left_ankle", "right_ankle")
    }

    policy = None
    obs_mean = obs_std = None
    if args.mode == "policy" and args.ckpt and args.ckpt.exists():
        import torch
        ckpt = torch.load(args.ckpt, map_location="cpu", weights_only=False)
        from train_mujoco_ppo_rocm import ActorCritic
        policy = ActorCritic(ckpt["obs_dim"], ckpt["act_dim"], hidden=ckpt.get("hidden", 512))
        policy.load_state_dict(ckpt["state_dict"])
        policy.eval()
        obs_mean = ckpt["obs_mean"].astype(np.float32)
        obs_std = np.maximum(ckpt["obs_std"].astype(np.float32), 1e-4)
        print(f"[POLICY] Loaded trained MuJoCo physics brain from {args.ckpt}")

    qpos_seq = None
    if args.mode == "replay":
        feats = np.load(args.feat)
        qpos_seq = feats151_to_mujoco_qpos_seq(feats, model)
        print(f"[REPLAY] Loaded {len(qpos_seq)} frames from {args.feat}")

    state = {"task": args.task, "reset": False, "paused": False}

    def key_cb(keycode: int) -> None:
        if ord("1") <= keycode <= ord("6"):
            state["task"] = keycode - ord("1")
            print(f"[TASK] Switched -> {TASK_NAMES[state['task']]}")
        elif keycode in (ord("R"), ord("r")):
            state["reset"] = True
        elif keycode == 32:
            state["paused"] = not state["paused"]

    print(f"[VIEWER] Starting MuJoCo 3D viewer in '{args.mode}' mode. Press 1-6 to switch skills, R to reset!")
    print("[VIEWER] Tip: Hold Ctrl + Right-Drag on Mushroom to shove him physically!")

    with mujoco.viewer.launch_passive(model, data, key_callback=key_cb) as viewer:
        viewer.cam.distance = 3.2
        viewer.cam.elevation = -14
        viewer.cam.azimuth = 140

        frame_idx = 0
        phase = 0.0
        substeps = 8  # 8 * 0.004s = 32ms (~31 Hz control rate)

        while viewer.is_running():
            t0 = time.perf_counter()

            if state["reset"]:
                mujoco.mj_resetData(model, data)
                phase = 0.0
                state["reset"] = False

            if not state["paused"]:
                if args.mode == "replay" and qpos_seq is not None:
                    data.qpos[:] = qpos_seq[frame_idx % len(qpos_seq)]
                    data.qvel[:] = 0
                    mujoco.mj_forward(model, data)
                    frame_idx += 1
                    dt_target = 1.0 / 30.0
                else:
                    if policy is not None:
                        import torch
                        obs = build_obs_np(model, data, state["task"], phase, site_ids)
                        obs_n = np.clip((obs - obs_mean) / obs_std, -8.0, 8.0)
                        with torch.no_grad():
                            act = policy.act_deterministic(torch.from_numpy(obs_n)[None])[0].numpy()
                        ctrl_low = model.actuator_ctrlrange[:, 0]
                        ctrl_high = model.actuator_ctrlrange[:, 1]
                        ctrl_mid = 0.5 * (ctrl_low + ctrl_high)
                        ctrl_half = 0.5 * (ctrl_high - ctrl_low)
                        data.ctrl[:] = np.clip(ctrl_mid + act * ctrl_half, ctrl_low, ctrl_high)
                    else:
                        # Clean standing PD hold (arms relaxed down)
                        data.ctrl[:] = 0.0
                    for _ in range(substeps):
                        mujoco.mj_step(model, data)
                    phase = (phase + 0.20) % (2.0 * np.pi)
                    dt_target = substeps * model.opt.timestep

                # Smooth camera tracking on Mushroom's pelvis
                viewer.cam.lookat[:] = [data.qpos[0], data.qpos[1], max(0.55, data.qpos[2])]

            viewer.sync()
            elapsed = time.perf_counter() - t0
            sleep_s = (1.0 / 30.0 if args.mode == "replay" else substeps * model.opt.timestep) - elapsed
            if sleep_s > 0:
                time.sleep(sleep_s)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--xml", type=Path, default=Path("training/physics/mushroom_humanoid.xml"))
    parser.add_argument("--mode", choices=["stand", "replay", "policy"], default="stand")
    parser.add_argument("--feat", type=Path, default=Path("datasets/unified/features/mixamo_desktop_running_normal-walking.npy"))
    parser.add_argument("--ckpt", type=Path, default=Path("checkpoints/mujoco_ppo/policy.pt"))
    parser.add_argument("--task", type=int, default=0)
    args = parser.parse_args()
    run_viewer(args)


if __name__ == "__main__":
    main()
