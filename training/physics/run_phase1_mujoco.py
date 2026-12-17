#!/usr/bin/env python3
"""Phase 1: Pretrained SMPL Humanoid Physics Body in MuJoCo (Meta Motivo + HumEnv).

Usage examples:
  # 1. Headless quantitative verification (all 9 physics/steering/skill/UDP checks):
  .venv/bin/python training/physics/run_phase1_mujoco.py --verify

  # 2. Interactive 3D MuJoCo viewer on Apple Silicon Mac (use mjpython!):
  .venv/bin/mjpython training/physics/run_phase1_mujoco.py --viewer

  # 3. Interactive viewer + live 60 Hz UDP streaming to Phase 2 (Mushroom SceneKit):
  .venv/bin/mjpython training/physics/run_phase1_mujoco.py --viewer --stream-udp 127.0.0.1:19870 --control-udp 127.0.0.1:19871

  # 4. Headless 60 Hz UDP streaming + structured JSON control listener:
  .venv/bin/python training/physics/run_phase1_mujoco.py --stream-udp 127.0.0.1:19870 --udp-format binary --control-udp 127.0.0.1:19871
"""

from __future__ import annotations

import argparse
import json
import math
import socket
import sys
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import mujoco
import numpy as np
from humenv.rewards import get_xmat, get_xpos

# Ensure local package imports work whether invoked from repo root or training/physics
THIS_DIR = Path(__file__).resolve().parent
if str(THIS_DIR) not in sys.path:
    sys.path.insert(0, str(THIS_DIR))

from phase1_phc.controller import (
    DEFAULT_REPO_ID,
    DEFAULT_XML_PATH,
    DEFAULT_Z_LIBRARY_PATH,
    MetaMotivoController,
)
from phase1_phc.smpl_kinematics import (
    BINARY_STRUCT,
    UDPPoseStreamer,
    decode_pose_frame_binary,
)

VIEWER_HOTKEYS: Dict[str, str] = {
    "1": "stand",
    "2": "walk",
    "3": "run",
    "4": "jump",
    "5": "crouch",
    "6": "wave",
    "7": "sit",
    "8": "spin",
    "9": "balance_one_leg",
    "0": "hand_on_head",
}


def run_verify(ctrl: MetaMotivoController) -> bool:
    """Runs headless quantitative verification of all Phase 1 physics, steering & UDP checks."""
    print("=" * 82)
    print("PHASE 1 VERIFICATION — Pretrained SMPL Humanoid (Meta Motivo S-1 + HumEnv)")
    print(
        f"MuJoCo {mujoco.__version__} | nq={ctrl.mj_model.nq}, nv={ctrl.mj_model.nv}, "
        f"nu={ctrl.mj_model.nu}, bodies={ctrl.mj_model.nbody - 1}, skills={len(ctrl.available_skills)}"
    )
    print("=" * 82)

    results: List[Tuple[str, bool, str]] = []

    # ------------------------------------------------------------------
    # 1. Standing Balance >= 5.0s (Zero Fall)
    # ------------------------------------------------------------------
    ctrl.reset_standing(seed=1)
    ctrl.set_skill("stand", immediate=True)
    t0 = time.perf_counter()
    pelvis_zs, head_zs, uprights = [], [], []
    for _ in range(360):  # 6.0s @ 60 Hz
        ctrl.step_60hz()
        m = ctrl.get_metrics()
        pelvis_zs.append(m.pelvis_z)
        head_zs.append(m.head_z)
        uprights.append(m.chest_upright)
    wall = time.perf_counter() - t0
    ok_stand = (
        min(pelvis_zs) >= 0.78
        and min(head_zs) >= 1.30
        and min(uprights) >= 0.85
        and all(np.isfinite(pelvis_zs))
    )
    results.append((
        "1. Standing Balance (6.0s)",
        ok_stand,
        f"min_pelvis_z={min(pelvis_zs):.3f}m, min_head_z={min(head_zs):.3f}m, "
        f"min_upright={min(uprights):.3f}, rt={6.0 / wall:.1f}x",
    ))

    # ------------------------------------------------------------------
    # 2. Walking Forward
    # ------------------------------------------------------------------
    ctrl.reset_standing(seed=2)
    ctrl.set_skill("walk", immediate=True)
    start_xy = np.array(ctrl.get_metrics().planar_xy)
    pelvis_zs, speeds = [], []
    for _ in range(240):  # 4.0s @ 60 Hz
        ctrl.step_60hz()
        m = ctrl.get_metrics()
        pelvis_zs.append(m.pelvis_z)
        speeds.append(m.planar_speed)
    end_xy = np.array(ctrl.get_metrics().planar_xy)
    walk_dist = float(np.linalg.norm(end_xy - start_xy))
    walk_mean_spd = float(np.mean(speeds[30:]))
    ok_walk = (walk_dist >= 3.0) and (0.7 <= walk_mean_spd <= 3.0) and (min(pelvis_zs) >= 0.70)
    results.append((
        "2. Walking Forward (4.0s)",
        ok_walk,
        f"dist={walk_dist:.2f}m, mean_speed={walk_mean_spd:.2f}m/s, min_pelvis_z={min(pelvis_zs):.3f}m",
    ))

    # ------------------------------------------------------------------
    # 3. Running Forward
    # ------------------------------------------------------------------
    ctrl.reset_standing(seed=3)
    ctrl.set_skill("run", immediate=True)
    start_xy = np.array(ctrl.get_metrics().planar_xy)
    pelvis_zs, speeds = [], []
    for _ in range(240):  # 4.0s @ 60 Hz
        ctrl.step_60hz()
        m = ctrl.get_metrics()
        pelvis_zs.append(m.pelvis_z)
        speeds.append(m.planar_speed)
    end_xy = np.array(ctrl.get_metrics().planar_xy)
    run_dist = float(np.linalg.norm(end_xy - start_xy))
    run_mean_spd = float(np.mean(speeds[30:]))
    run_peak_spd = float(np.max(speeds))
    ok_run = (run_dist >= 7.5) and (run_mean_spd >= 2.2) and (min(pelvis_zs) >= 0.65)
    results.append((
        "3. Running Forward (4.0s)",
        ok_run,
        f"dist={run_dist:.2f}m, mean_speed={run_mean_spd:.2f}m/s, "
        f"peak_speed={run_peak_spd:.2f}m/s, min_pelvis_z={min(pelvis_zs):.3f}m",
    ))

    # ------------------------------------------------------------------
    # 4. Jumping (Airborne + Clean Landing)
    # ------------------------------------------------------------------
    ctrl.reset_standing(seed=4)
    ctrl.set_skill("stand", immediate=True)
    for _ in range(30):
        ctrl.step_60hz()
    base_head_z = ctrl.get_metrics().head_z
    ctrl.set_skill("jump", immediate=True)
    peak_head_z = base_head_z
    peak_foot_z = 0.0
    airborne_frames = 0
    for _ in range(180):
        ctrl.step_60hz()
        m = ctrl.get_metrics()
        peak_head_z = max(peak_head_z, m.head_z)
        peak_foot_z = max(peak_foot_z, m.min_foot_z)
        if m.is_airborne:
            airborne_frames += 1
    ctrl.set_skill("stand")
    for _ in range(90):
        ctrl.step_60hz()
    land_m = ctrl.get_metrics()
    ok_jump = (
        airborne_frames >= 3
        and peak_head_z >= 1.62
        and peak_foot_z >= 0.12
        and land_m.pelvis_z >= 0.75
        and land_m.chest_upright >= 0.80
    )
    results.append((
        "4. Jumping + Landing",
        ok_jump,
        f"peak_head_z={peak_head_z:.3f}m (+{peak_head_z - base_head_z:.2f}m), "
        f"peak_foot_z={peak_foot_z:.3f}m, airborne={airborne_frames}f, "
        f"land_pelvis_z={land_m.pelvis_z:.3f}m",
    ))

    # ------------------------------------------------------------------
    # 5. Lateral Shove Survival
    # ------------------------------------------------------------------
    ctrl.reset_standing(seed=5)
    ctrl.set_skill("stand", immediate=True)
    for _ in range(60):
        ctrl.step_60hz()
    pre_xy = np.array(ctrl.get_metrics().planar_xy)
    ctrl.apply_lateral_shove(force_newtons=400.0, duration_s=0.15, direction_xy=(1.0, 0.0), body_name="Chest")
    min_pz, max_disp = 9.9, 0.0
    for _ in range(210):
        ctrl.step_60hz()
        m = ctrl.get_metrics()
        min_pz = min(min_pz, m.pelvis_z)
        max_disp = max(max_disp, float(np.linalg.norm(np.array(m.planar_xy) - pre_xy)))
    final_m = ctrl.get_metrics()
    ok_shove = (
        max_disp >= 0.10
        and min_pz >= 0.65
        and final_m.pelvis_z >= 0.78
        and final_m.chest_upright >= 0.85
    )
    results.append((
        "5. Lateral Shove Survival (60 N·s)",
        ok_shove,
        f"max_disp={max_disp:.2f}m, min_pelvis_z={min_pz:.3f}m, "
        f"final_pelvis_z={final_m.pelvis_z:.3f}m, final_upright={final_m.chest_upright:.3f}",
    ))

    # ------------------------------------------------------------------
    # 6. Get-Up From Floor (Supine + Prone)
    # ------------------------------------------------------------------
    getup_details = []
    ok_getup_all = True
    for posture in ("supine", "prone"):
        ctrl.place_on_floor(posture=posture, settle_steps=200)
        start_m = ctrl.get_metrics()
        ctrl.set_skill("getup", immediate=True)
        recovered_time = None
        for step_idx in range(360):
            ctrl.step_60hz()
            m = ctrl.get_metrics()
            if recovered_time is None and m.pelvis_z >= 0.78 and m.head_z >= 1.30 and m.chest_upright >= 0.80:
                recovered_time = (step_idx + 1) / 60.0
        end_m = ctrl.get_metrics()
        ok_p = (
            start_m.pelvis_z <= 0.35
            and end_m.pelvis_z >= 0.78
            and end_m.head_z >= 1.30
            and end_m.chest_upright >= 0.80
        )
        ok_getup_all = ok_getup_all and ok_p
        t_str = f"{recovered_time:.2f}s" if recovered_time is not None else "FAIL"
        getup_details.append(
            f"{posture}: {start_m.pelvis_z:.2f}m->{end_m.pelvis_z:.2f}m (head={end_m.head_z:.2f}m, t={t_str})"
        )
    results.append((
        "6. Get-Up From Floor",
        ok_getup_all,
        " | ".join(getup_details),
    ))

    # ------------------------------------------------------------------
    # 7. Closed-Loop Steering (`goto` + `face` via JSON control command)
    # ------------------------------------------------------------------
    ctrl.reset_standing(seed=7)
    target_x, target_z = 2.0, 1.5
    ctrl.handle_control_command(
        json.dumps({"cmd": "goto", "x": target_x, "y": target_z, "speed": "walk", "arrive_yaw": 0.0})
    )
    min_pz = 9.9
    min_dist = 99.0
    for _ in range(480):  # up to 8.0s @ 60 Hz
        ctrl.step_60hz()
        m = ctrl.get_metrics()
        min_pz = min(min_pz, m.pelvis_z)
        dist = math.hypot(m.smpl_xz[0] - target_x, m.smpl_xz[1] - target_z)
        min_dist = min(min_dist, dist)
    end_m = ctrl.get_metrics()
    end_dist = math.hypot(end_m.smpl_xz[0] - target_x, end_m.smpl_xz[1] - target_z)
    ok_steer = (min_dist <= 0.55) and (end_dist <= 0.70) and (abs(end_m.root_yaw) <= 0.45) and (min_pz >= 0.70)
    results.append((
        "7. Closed-Loop Goto + Face Camera",
        ok_steer,
        f"target=({target_x},{target_z}) -> final=({end_m.smpl_xz[0]:.2f},{end_m.smpl_xz[1]:.2f}), "
        f"err={end_dist:.2f}m (min={min_dist:.2f}m), yaw={math.degrees(end_m.root_yaw):+.1f}deg",
    ))

    # ------------------------------------------------------------------
    # 8. Rich Zero-Shot Human Skills (One-Leg Yoga, Hand-on-Head, Point, Sit)
    # ------------------------------------------------------------------
    ctrl.reset_standing(seed=8)
    ctrl.set_skill("balance_one_leg")
    max_r_ankle_z = 0.0
    min_pz_yoga = 9.9
    for _ in range(150):
        ctrl.step_60hz()
        max_r_ankle_z = max(max_r_ankle_z, float(get_xpos(ctrl.mj_model, ctrl.mj_data, "R_Ankle")[2]))
        min_pz_yoga = min(min_pz_yoga, ctrl.get_metrics().pelvis_z)

    ctrl.reset_standing(seed=8)
    ctrl.set_skill("hand_on_head")
    min_rh_head_dist = 9.9
    for _ in range(120):
        ctrl.step_60hz()
        rh = get_xpos(ctrl.mj_model, ctrl.mj_data, "R_Hand")
        hd = get_xpos(ctrl.mj_model, ctrl.mj_data, "Head")
        min_rh_head_dist = min(min_rh_head_dist, float(np.linalg.norm(rh - hd)))

    ctrl.reset_standing(seed=8)
    ctrl.set_skill("point_right")
    max_rh_fwd = -9.9
    for _ in range(120):
        ctrl.step_60hz()
        chest_p = get_xpos(ctrl.mj_model, ctrl.mj_data, "Chest")
        fwd = get_xmat(ctrl.mj_model, ctrl.mj_data, "Chest")[:, 2]
        max_rh_fwd = max(max_rh_fwd, float(np.dot(get_xpos(ctrl.mj_model, ctrl.mj_data, "R_Hand") - chest_p, fwd)))

    ok_skills = (max_r_ankle_z >= 0.25 and min_pz_yoga >= 0.72 and min_rh_head_dist <= 0.35 and max_rh_fwd >= 0.32)
    results.append((
        "8. Rich Human Skills (Zero-Shot)",
        ok_skills,
        f"one_leg_foot_z={max_r_ankle_z:.2f}m, hand_head_dist={min_rh_head_dist:.2f}m, "
        f"point_fwd={max_rh_fwd:.2f}m",
    ))

    # ------------------------------------------------------------------
    # 9. UDP PoseFrame Loopback & SMPL-22 Schema Verification
    # ------------------------------------------------------------------
    ctrl.reset_standing(seed=9)
    rx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rx.bind(("127.0.0.1", 0))
    rx.settimeout(1.0)
    port = rx.getsockname()[1]
    frame = ctrl.get_pose_frame()
    js_tx = UDPPoseStreamer(f"127.0.0.1:{port}", fmt="json")
    js_tx.send(frame)
    js_raw, _ = rx.recvfrom(8192)
    js_obj = json.loads(js_raw.decode("utf-8"))

    bin_tx = UDPPoseStreamer(f"127.0.0.1:{port}", fmt="binary")
    bin_tx.send(frame)
    bin_raw, _ = rx.recvfrom(8192)
    bin_dec = decode_pose_frame_binary(bin_raw)

    js_tx.close()
    bin_tx.close()
    rx.close()

    q_norms = np.linalg.norm(frame.smpl_quats_xyzw, axis=-1)
    max_norm_err = float(np.max(np.abs(q_norms - 1.0)))
    max_bin_err = float(np.max(np.abs(bin_dec.smpl_quats_xyzw - frame.smpl_quats_xyzw)))
    ok_udp = (
        set(["root_pos_m", "root_yaw", "smpl_quats_xyzw", "foot_contacts"]).issubset(js_obj.keys())
        and len(js_obj["smpl_quats_xyzw"]) == 22
        and len(js_obj["foot_contacts"]) == 4
        and len(bin_raw) == BINARY_STRUCT.size == 408
        and max_norm_err < 1e-4
        and max_bin_err < 1e-6
    )
    results.append((
        "9. UDP PoseFrame (JSON + 408B MCPF)",
        ok_udp,
        f"json={len(js_raw)}B, binary={len(bin_raw)}B, max_quat_err={max_norm_err:.1e}",
    ))

    # Print summary
    print()
    all_pass = True
    for name, ok, detail in results:
        tag = "PASS" if ok else "FAIL"
        all_pass = all_pass and ok
        print(f"[{tag}] {name:36s} | {detail}")
    print("=" * 82)
    passed_cnt = sum(1 for _, ok, _ in results if ok)
    print(f"OVERALL PHASE 1 RESULT: {'ALL ' + str(passed_cnt) + '/' + str(len(results)) + ' CHECKS PASSED' if all_pass else f'FAILED ({passed_cnt}/{len(results)})'}")
    print("=" * 82)
    return all_pass


def _maybe_poll_control_socket(ctrl_sock: Optional[socket.socket], ctrl: MetaMotivoController) -> None:
    if ctrl_sock is None:
        return
    try:
        while True:
            raw, _ = ctrl_sock.recvfrom(4096)
            msg = raw.decode("utf-8", errors="ignore").strip()
            if not msg:
                continue
            status = ctrl.handle_control_command(msg)
            print(f"[CTRL-UDP] {status}", flush=True)
    except BlockingIOError:
        return
    except Exception as exc:
        print(f"[CTRL-UDP] error: {exc}", flush=True)
        return


def run_viewer(
    ctrl: MetaMotivoController,
    streamer: Optional[UDPPoseStreamer],
    ctrl_sock: Optional[socket.socket],
    initial_skill: str,
) -> None:
    """Interactive 3D MuJoCo viewer on Apple Silicon Mac (launch with mjpython)."""
    import mujoco.viewer

    ctrl.set_skill(initial_skill)
    state = {"paused": False, "reset": False, "shove": False, "floor_getup": False, "skill": initial_skill}

    def key_cb(keycode: int) -> None:
        ch = chr(keycode) if 32 <= keycode < 127 else ""
        if ch in VIEWER_HOTKEYS:
            state["skill"] = VIEWER_HOTKEYS[ch]
            ctrl.set_skill(state["skill"])
            print(f"[SKILL] -> {state['skill']}", flush=True)
        elif ch in ("p", "P"):
            ctrl.set_skill("point_right")
            print("[SKILL] -> point_right", flush=True)
        elif ch in ("t", "T"):
            ctrl.set_face(0.0)
            print("[ACTION] Turning to face camera (yaw=0)", flush=True)
        elif ch in ("s", "S"):
            state["shove"] = True
        elif ch in ("g", "G"):
            state["floor_getup"] = True
        elif ch in ("r", "R"):
            state["reset"] = True
        elif keycode == 32:
            state["paused"] = not state["paused"]

    print("[VIEWER] Interactive MuJoCo 3D SMPL Humanoid (Meta Motivo S-1)", flush=True)
    print("  Hotkeys: 1=Stand 2=Walk 3=Run 4=Jump 5=Crouch 6=Wave 7=Sit 8=Spin 9=OneLeg 0=HandOnHead", flush=True)
    print("           P=Point | T=Face Camera | S=Shove | G=Floor+GetUp | R=Reset | Space=Pause", flush=True)
    print("           Ctrl + Right-Drag on torso to physically shove him!", flush=True)
    if streamer:
        print(f"  Streaming 60 Hz SMPL-22 PoseFrames ({streamer.fmt}) -> udp://{streamer.host}:{streamer.port}", flush=True)

    dt_target = 1.0 / 60.0
    with mujoco.viewer.launch_passive(ctrl.mj_model, ctrl.mj_data, key_callback=key_cb) as viewer:
        viewer.cam.distance = 3.2
        viewer.cam.elevation = -15.0
        viewer.cam.azimuth = -60.0

        while viewer.is_running():
            t0 = time.perf_counter()
            _maybe_poll_control_socket(ctrl_sock, ctrl)

            if state["reset"]:
                ctrl.reset_standing()
                ctrl.set_skill(state["skill"])
                state["reset"] = False
            elif state["floor_getup"]:
                ctrl.place_on_floor("supine", settle_steps=160)
                ctrl.set_skill("getup", immediate=True)
                state["skill"] = "getup"
                state["floor_getup"] = False
                print("[ACTION] Dropped to floor -> getting back up!", flush=True)
            elif state["shove"]:
                ctrl.apply_lateral_shove(force_newtons=400.0, duration_s=0.15)
                state["shove"] = False
                print("[ACTION] Applied 60 N·s lateral torso shove!", flush=True)

            if not state["paused"]:
                frame = ctrl.step_60hz()
                if streamer is not None:
                    streamer.send(frame)
                pelvis = ctrl.mj_data.xpos[ctrl.kin_cache.body_ids[0]]
                viewer.cam.lookat[:] = [pelvis[0], pelvis[1], max(0.55, pelvis[2])]

            viewer.sync()
            sleep_s = dt_target - (time.perf_counter() - t0)
            if sleep_s > 0:
                time.sleep(sleep_s)


def run_headless_stream(
    ctrl: MetaMotivoController,
    streamer: UDPPoseStreamer,
    ctrl_sock: Optional[socket.socket],
    initial_skill: str,
    duration_s: float,
    demo_cycle: bool,
) -> None:
    """Headless real-time 60 Hz UDP PoseFrame streamer for Phase 2 (Mushroom SceneKit)."""
    ctrl.set_skill(initial_skill)
    print(
        f"[STREAM] Streaming 60 Hz SMPL-22 PoseFrames ({streamer.fmt}) -> "
        f"udp://{streamer.host}:{streamer.port} (skill={initial_skill}, demo_cycle={demo_cycle})",
        flush=True,
    )
    demo_schedule = [
        (0.0, {"cmd": "skill", "name": "stand"}),
        (2.5, {"cmd": "goto", "x": 1.8, "y": 1.2, "speed": "walk", "arrive_yaw": 0.0, "arrive_skill": "wave"}),
        (9.0, {"cmd": "skill", "name": "balance_one_leg"}),
        (12.5, {"cmd": "skill", "name": "jump"}),
        (15.5, {"cmd": "skill", "name": "stand"}),
        (16.5, {"cmd": "shove", "force": 400.0}),
        (19.5, {"cmd": "fall", "posture": "supine"}),
        (24.0, {"cmd": "goto", "x": 0.0, "y": 0.0, "speed": "run", "arrive_yaw": 0.0, "arrive_skill": "stand"}),
    ]
    demo_period = 31.0
    last_stage = -1

    dt_target = 1.0 / 60.0
    t_start = time.perf_counter()
    next_tick = t_start
    last_log = t_start

    try:
        while True:
            now = time.perf_counter()
            elapsed = now - t_start
            if duration_s > 0.0 and elapsed >= duration_s:
                break

            _maybe_poll_control_socket(ctrl_sock, ctrl)

            if demo_cycle:
                phase_t = elapsed % demo_period
                stage_idx = 0
                for idx, (st_t, _) in enumerate(demo_schedule):
                    if phase_t >= st_t:
                        stage_idx = idx
                if stage_idx != last_stage:
                    _, cmd_obj = demo_schedule[stage_idx]
                    st = ctrl.handle_control_command(cmd_obj)
                    print(f"[DEMO t={elapsed:5.1f}s] {st}", flush=True)
                    last_stage = stage_idx

            frame = ctrl.step_60hz()
            streamer.send(frame)

            if now - last_log >= 5.0:
                m = ctrl.get_metrics()
                hz = streamer.packets_sent / max(1e-6, now - t_start)
                print(
                    f"[STREAM] packets={streamer.packets_sent} ({hz:.1f} Hz) | "
                    f"skill={ctrl.skill} | xz=({m.smpl_xz[0]:+.2f},{m.smpl_xz[1]:+.2f}) | "
                    f"yaw={math.degrees(m.root_yaw):+.0f}deg | pelvis_z={m.pelvis_z:.2f}m",
                    flush=True,
                )
                last_log = now

            next_tick += dt_target
            sleep_s = next_tick - time.perf_counter()
            if sleep_s > 0:
                time.sleep(sleep_s)
            elif sleep_s < -0.1:
                next_tick = time.perf_counter()
    except KeyboardInterrupt:
        pass
    finally:
        total_t = max(1e-6, time.perf_counter() - t_start)
        print(
            f"[STREAM] Stopped after {total_t:.2f}s — sent {streamer.packets_sent} packets "
            f"({streamer.packets_sent / total_t:.1f} Hz avg)",
            flush=True,
        )


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Phase 1 Pretrained SMPL Humanoid in MuJoCo (Meta Motivo + HumEnv)."
    )
    parser.add_argument("--verify", action="store_true", help="Run headless quantitative physics & steering verification suite.")
    parser.add_argument("--viewer", action="store_true", help="Launch interactive 3D MuJoCo viewer (use mjpython on macOS).")
    parser.add_argument(
        "--stream-udp",
        type=str,
        default="",
        help="Emit 60 Hz PoseFrame UDP packets to HOST:PORT (e.g. 127.0.0.1:19870).",
    )
    parser.add_argument(
        "--udp-format",
        choices=["json", "binary"],
        default="json",
        help="UDP PoseFrame encoding format (default: json; binary = 408B MCPF).",
    )
    parser.add_argument(
        "--control-udp",
        type=str,
        default="",
        help="Optional local UDP control listener HOST:PORT (e.g. 127.0.0.1:19871) for goto/face/skill/sequence JSON.",
    )
    parser.add_argument("--skill", type=str, default="stand", help="Initial skill (stand, walk, jog, run, jump, crouch, sit, wave, stretch, balance_one_leg, hand_on_head, point_right, crawl, spin, getup).")
    parser.add_argument("--demo-cycle", action="store_true", help="Cycle through steering, yoga, jump, shove, and getup in headless stream mode.")
    parser.add_argument("--duration", type=float, default=0.0, help="Stream duration in seconds (0 = indefinite).")
    parser.add_argument("--repo-id", type=str, default=DEFAULT_REPO_ID, help="HuggingFace Meta Motivo model ID.")
    parser.add_argument("--xml", type=Path, default=DEFAULT_XML_PATH, help="SMPL humanoid MJCF XML path.")
    parser.add_argument("--z-lib", type=Path, default=DEFAULT_Z_LIBRARY_PATH, help="Cached task latent library (.npz).")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    if not (args.verify or args.viewer or args.stream_udp):
        print("Specify at least one mode: --verify, --viewer, or --stream-udp 127.0.0.1:19870")
        sys.exit(2)

    ctrl = MetaMotivoController(
        repo_id=args.repo_id,
        xml_path=args.xml,
        z_library_path=args.z_lib,
        device="cpu",
    )

    if args.verify:
        ok = run_verify(ctrl)
        if not (args.viewer or args.stream_udp):
            sys.exit(0 if ok else 1)

    streamer = UDPPoseStreamer(args.stream_udp, fmt=args.udp_format) if args.stream_udp else None
    ctrl_sock: Optional[socket.socket] = None
    if args.control_udp:
        h, p = args.control_udp.rsplit(":", 1)
        ctrl_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        ctrl_sock.bind((h, int(p)))
        ctrl_sock.setblocking(False)

    try:
        if args.viewer:
            run_viewer(ctrl, streamer, ctrl_sock, initial_skill=args.skill)
        elif streamer is not None:
            run_headless_stream(
                ctrl,
                streamer,
                ctrl_sock,
                initial_skill=args.skill,
                duration_s=args.duration,
                demo_cycle=args.demo_cycle,
            )
    finally:
        if streamer is not None:
            streamer.close()
        if ctrl_sock is not None:
            ctrl_sock.close()


if __name__ == "__main__":
    main()
