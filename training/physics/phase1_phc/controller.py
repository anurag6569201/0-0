"""Meta Motivo + HumEnv SMPL Humanoid Controller for Apple Silicon Mac (MuJoCo 4.2).

Runs Meta FAIR's pretrained Behavioral Foundation Model (`facebook/metamotivo-S-1`)
on the 24-body, 69-DoF SMPL humanoid MJCF with real anatomical human joint limits
at 450 Hz MuJoCo physics / 30 Hz policy / 60 Hz smooth SMPL-22 PoseFrame emission.

High-level embodied human control modes:
- Direct zero-shot skills (`stand`, `walk`, `jog`, `run`, `sprint`, `jump`, `crouch`,
  `sit`, `wave`, `raise_arms`, `stretch`, `balance_one_leg`, `yoga`, `hand_on_head`,
  `point_right`, `lie_down`, `crawl`, `spin`, `turn_left`, `turn_right`, `getup`)
- Closed-loop `goto(x, z, speed, arrive_skill, arrive_yaw)`: smoothly turns, walks/jogs/runs
  to any ground target in SMPL meters, decelerates, turns to face `arrive_yaw` (default 0 = camera),
  and performs `arrive_skill`.
- Closed-loop `face(yaw, arrive_skill)`: smoothly turns in place to face any heading.
- Choreographed `sequence(steps)`: executes multi-step human actions autonomously.
- Structured JSON + plain-text `--control-udp` command dispatcher.
"""

from __future__ import annotations

import json
import math
from collections import deque
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Deque, Dict, List, Optional, Tuple

import mujoco
import numpy as np
import torch
from gymnasium.wrappers import FlattenObservation
from humenv import make_humenv
from humenv.rewards import get_center_of_mass_linvel, get_chest_upright, get_xpos
from metamotivo.fb_cpr.huggingface import FBcprModel
from scipy.spatial.transform import Rotation

from .smpl_kinematics import (
    HumEnvKinematicsCache,
    PoseFrameData,
    extract_smpl22_pose_frame,
)

DEFAULT_REPO_ID = "facebook/metamotivo-S-1"
PHASE1_DIR = Path(__file__).resolve().parent
DEFAULT_XML_PATH = PHASE1_DIR / "smpl_humanoid.xml"
DEFAULT_Z_LIBRARY_PATH = PHASE1_DIR / "z_library.npz"

SKILL_ALIASES: Dict[str, str] = {
    "idle": "stand",
    "calm": "stand",
    "standing": "stand",
    "walking": "walk",
    "jogging": "jog",
    "running": "run",
    "sprinting": "sprint",
    "jumping": "jump",
    "hop": "jump",
    "crouching": "crouch",
    "squat": "crouch",
    "sitting": "sit",
    "waving": "wave",
    "stretching": "stretch",
    "hands_up": "raise_arms",
    "one_leg": "balance_one_leg",
    "crane": "balance_one_leg",
    "think": "hand_on_head",
    "thinking": "hand_on_head",
    "salute": "hand_on_head",
    "point": "point_right",
    "pointing": "point_right",
    "lie": "lie_down",
    "sleep": "lie_down",
    "crawling": "crawl",
    "swim": "crawl",
    "spinning": "spin",
    "turn": "turn_left",
    "recover": "getup",
    "get_up": "getup",
}


def _wrap_pi(angle: float) -> float:
    return (angle + math.pi) % (2.0 * math.pi) - math.pi


def _slerp_z(z_a: torch.Tensor, z_b: torch.Tensor, alpha: float) -> torch.Tensor:
    """Spherical-like normalized blend on Meta Motivo's z-hypersphere (||z|| = sqrt(d))."""
    a = float(np.clip(alpha, 0.0, 1.0))
    if a <= 1e-4:
        return z_a
    if a >= 1.0 - 1e-4:
        return z_b
    blended = (1.0 - a) * z_a + a * z_b
    target_norm = math.sqrt(float(blended.shape[-1]))
    norm = torch.norm(blended, dim=-1, keepdim=True).clamp(min=1e-6)
    return blended * (target_norm / norm)


def _quat_mul_xyzw(q1: np.ndarray, q2: np.ndarray) -> np.ndarray:
    """Hamilton product of two [x, y, z, w] quaternions."""
    x1, y1, z1, w1 = float(q1[0]), float(q1[1]), float(q1[2]), float(q1[3])
    x2, y2, z2, w2 = float(q2[0]), float(q2[1]), float(q2[2]), float(q2[3])
    out = np.array(
        [
            w1 * x2 + x1 * w2 + y1 * z2 - z1 * y2,
            w1 * y2 - x1 * z2 + y1 * w2 + z1 * x2,
            w1 * z2 + x1 * y2 - y1 * x2 + z1 * w2,
            w1 * w2 - x1 * x2 - y1 * y2 - z1 * z2,
        ],
        dtype=np.float32,
    )
    if out[3] < 0.0:
        out = -out
    n = float(np.linalg.norm(out))
    return out / n if n > 1e-12 else np.array([0.0, 0.0, 0.0, 1.0], dtype=np.float32)


def _quat_slerp_xyzw(q0: np.ndarray, q1: np.ndarray, t: float) -> np.ndarray:
    """Shortest-path SLERP between two unit [x, y, z, w] quaternions."""
    a = float(np.clip(t, 0.0, 1.0))
    if a <= 1e-5:
        return q0.astype(np.float32, copy=True)
    if a >= 1.0 - 1e-5:
        return q1.astype(np.float32, copy=True)
    q0 = q0.astype(np.float64)
    q1 = q1.astype(np.float64)
    dot = float(np.dot(q0, q1))
    if dot < 0.0:
        q1 = -q1
        dot = -dot
    if dot > 0.9995:
        out = q0 + a * (q1 - q0)
    else:
        theta = math.acos(max(-1.0, min(1.0, dot)))
        sin_t = math.sin(theta)
        out = (math.sin((1.0 - a) * theta) / sin_t) * q0 + (math.sin(a * theta) / sin_t) * q1
    if out[3] < 0.0:
        out = -out
    n = float(np.linalg.norm(out))
    return (out / n if n > 1e-12 else np.array([0.0, 0.0, 0.0, 1.0])).astype(np.float32)


def _euler_xyz_deg_to_quat_xyzw(rx: float, ry: float, rz: float) -> np.ndarray:
    q = Rotation.from_euler("xyz", [rx, ry, rz], degrees=True).as_quat()
    if q[3] < 0.0:
        q = -q
    return q.astype(np.float32)


@dataclass(slots=True)
class BodyMetrics:
    sim_time_s: float
    pelvis_z: float
    head_z: float
    chest_upright: float
    planar_xy: Tuple[float, float]
    smpl_xz: Tuple[float, float]
    root_yaw: float
    planar_speed: float
    com_vel_z: float
    min_foot_z: float
    foot_contacts: Tuple[float, float, float, float]
    is_airborne: bool


@dataclass
class _DirectiveState:
    mode: str = "skill"  # "skill" | "goto" | "face"
    target_x: float = 0.0
    target_z: float = 0.0
    speed: str = "walk"
    target_yaw: float = 0.0
    arrive_skill: str = "stand"
    arrive_yaw: Optional[float] = 0.0
    skill_remaining_s: float = 0.0  # > 0 means auto-advance or return to stand when timer hits 0
    timeout_s: float = 0.0
    elapsed_s: float = 0.0


class MetaMotivoController:
    """Self-contained pretrained SMPL Humanoid physics controller in MuJoCo."""

    def __init__(
        self,
        repo_id: str = DEFAULT_REPO_ID,
        xml_path: Path = DEFAULT_XML_PATH,
        z_library_path: Path = DEFAULT_Z_LIBRARY_PATH,
        device: str = "cpu",
    ) -> None:
        self.repo_id = repo_id
        self.xml_path = Path(xml_path)
        self.z_library_path = Path(z_library_path)
        self.device = device

        if not self.xml_path.exists():
            raise FileNotFoundError(f"SMPL humanoid MJCF not found: {self.xml_path}")
        if not self.z_library_path.exists():
            raise FileNotFoundError(
                f"Cached z_library.npz not found at {self.z_library_path}. "
                f"Run training/physics/phase1_phc/build_z_library.py first."
            )

        self.env, _ = make_humenv(
            num_envs=1,
            xml=str(self.xml_path),
            wrappers=[FlattenObservation],
            state_init="Default",
            render_mode=None,
        )
        self.mj_model: mujoco.MjModel = self.env.unwrapped.model
        self.mj_data: mujoco.MjData = self.env.unwrapped.data
        self.kin_cache = HumEnvKinematicsCache(self.mj_model)

        self.policy = FBcprModel.from_pretrained(self.repo_id)
        self.policy.to(self.device)
        self.policy.cfg.device = self.device
        self.policy.eval()

        raw_z = np.load(self.z_library_path)
        self.z_library: Dict[str, torch.Tensor] = {
            k: torch.from_numpy(raw_z[k].astype(np.float32)).reshape(1, -1).to(self.device)
            for k in raw_z.files
        }
        # Prefer the calmer relaxed-arms idle stance as default "stand" while preserving
        # the athletic ready stance ("stand_ready") for rapid floor get-up recovery.
        if "stand_calm" in self.z_library:
            if "stand_ready" not in self.z_library and "stand" in self.z_library:
                self.z_library["stand_ready"] = self.z_library["stand"]
            self.z_library["stand"] = self.z_library["stand_calm"]

        self.skill: str = "stand"
        self.z_target: torch.Tensor = self.z_library["stand"]
        self.z_current: torch.Tensor = self.z_library["stand"]
        self.z_smooth_rate: float = 0.35  # smooth hypersphere transition per 30 Hz policy tick

        self.directive = _DirectiveState(mode="skill")
        self.command_queue: Deque[Dict[str, Any]] = deque()

        self.obs: np.ndarray = np.zeros(self.env.observation_space.shape, dtype=np.float32)
        self.last_action: np.ndarray = np.zeros(self.mj_model.nu, dtype=np.float64)
        self._half_step_toggle: int = 0
        self.frame_seq: int = 0
        self.sim_time_s: float = 0.0
        self._idle_relax_alpha: float = 0.0
        self._idle_phase_s: float = 0.0

        # Active sustained shove state
        self._shove_body_id: int = mujoco.mj_name2id(self.mj_model, mujoco.mjtObj.mjOBJ_BODY, "Chest")
        self._shove_force: np.ndarray = np.zeros(3, dtype=np.float64)
        self._shove_remaining_steps: int = 0

        self.reset_standing()

    @property
    def available_skills(self) -> List[str]:
        return sorted(self.z_library.keys())

    def resolve_skill_name(self, name: str) -> str:
        key = name.strip().lower().replace("-", "_").replace(" ", "_")
        key = SKILL_ALIASES.get(key, key)
        if key in self.z_library:
            return key
        # Soft substring fallback for natural-language prompts
        for candidate in (
            "balance_one_leg", "hand_on_head", "point_right", "raise_arms",
            "lie_down", "getup", "crouch", "sit", "wave", "stretch",
            "jump", "sprint", "run", "jog", "walk", "crawl", "spin", "stand",
        ):
            if candidate in key and candidate in self.z_library:
                return candidate
        raise KeyError(f"Unknown skill '{name}'. Available: {self.available_skills}")

    def set_skill(self, skill: str, duration_s: float = 0.0, immediate: bool = False) -> None:
        resolved = self.resolve_skill_name(skill)
        self.skill = resolved
        self.z_target = self.z_library[resolved]
        if immediate:
            self.z_current = self.z_target
        self.directive = _DirectiveState(
            mode="skill",
            skill_remaining_s=max(0.0, float(duration_s)),
        )

    def set_goto(
        self,
        x: float,
        z: float,
        speed: str = "walk",
        arrive_skill: str = "stand",
        arrive_yaw: Optional[float] = 0.0,
        timeout_s: float = 15.0,
    ) -> None:
        """Steers the SMPL humanoid smoothly to (x, z) in SMPL world meters."""
        sp = speed.strip().lower()
        if sp not in ("walk", "jog", "run"):
            sp = "run" if "run" in sp or "fast" in sp or "sprint" in sp else ("jog" if "jog" in sp else "walk")
        arr_sk = self.resolve_skill_name(arrive_skill) if arrive_skill else "stand"
        self.directive = _DirectiveState(
            mode="goto",
            target_x=float(x),
            target_z=float(z),
            speed=sp,
            arrive_skill=arr_sk,
            arrive_yaw=None if arrive_yaw is None else float(arrive_yaw),
            timeout_s=float(timeout_s),
        )

    def set_face(
        self,
        yaw_rad: float = 0.0,
        arrive_skill: str = "stand",
        timeout_s: float = 6.0,
    ) -> None:
        """Smoothly turns in place to face `yaw_rad` in SMPL world (0.0 = facing +Z camera)."""
        arr_sk = self.resolve_skill_name(arrive_skill) if arrive_skill else "stand"
        self.directive = _DirectiveState(
            mode="face",
            target_yaw=float(yaw_rad),
            arrive_skill=arr_sk,
            timeout_s=float(timeout_s),
        )

    def handle_control_command(self, payload: str | Dict[str, Any]) -> str:
        """Handles structured JSON or plain-text commands from `--control-udp`."""
        if isinstance(payload, str):
            raw = payload.strip()
            if not raw:
                return "noop"
            if raw.startswith("{"):
                obj = json.loads(raw)
            else:
                low = raw.lower()
                if low == "face_camera":
                    obj = {"cmd": "face", "yaw": 0.0}
                elif low in ("shove", "fall", "reset", "getup"):
                    obj = {"cmd": low}
                else:
                    obj = {"cmd": "skill", "name": low}
        else:
            obj = dict(payload)

        cmd = str(obj.get("cmd") or "").strip().lower()
        if not cmd:
            # Backwards compatibility: {"skill": "walk"} without explicit "cmd"
            if "skill" in obj or "name" in obj:
                cmd = "skill"
            else:
                return "noop"

        if cmd == "sequence":
            steps = obj.get("steps") or []
            if isinstance(steps, list) and steps:
                self.command_queue.clear()
                for st in steps:
                    if isinstance(st, dict):
                        self.command_queue.append(st)
                if self.command_queue:
                    return self._execute_single_command(self.command_queue.popleft())
            return "sequence_empty"

        # Direct non-sequence command clears any stale queued sequence
        self.command_queue.clear()
        return self._execute_single_command(obj)

    def _execute_single_command(self, obj: Dict[str, Any]) -> str:
        cmd = str(obj.get("cmd") or ("skill" if ("skill" in obj or "name" in obj) else "")).strip().lower()
        if cmd == "goto":
            x = float(obj.get("x", 0.0))
            # Support both {"x", "z"} (SMPL XZ) and {"x", "y"} (2D planar convention from #28/#30)
            z = float(obj["z"]) if "z" in obj else float(obj.get("y", 0.0))
            speed = str(obj.get("speed", "walk"))
            arrive_skill = str(obj.get("arrive_skill", "stand"))
            arrive_yaw = obj.get("arrive_yaw", 0.0)
            arrive_yaw_f = None if arrive_yaw is None else float(arrive_yaw)
            self.set_goto(x=x, z=z, speed=speed, arrive_skill=arrive_skill, arrive_yaw=arrive_yaw_f)
            return f"goto({x:.2f},{z:.2f},{speed})"

        if cmd == "face":
            yaw = float(obj.get("yaw", 0.0))
            arrive_skill = str(obj.get("arrive_skill", "stand"))
            self.set_face(yaw_rad=yaw, arrive_skill=arrive_skill)
            return f"face({yaw:.2f})"

        if cmd == "shove":
            force = float(obj.get("force", 400.0))
            dx = float(obj.get("dx", 1.0))
            dy = float(obj.get("dy", 0.0))
            self.apply_lateral_shove(force_newtons=force, duration_s=0.15, direction_xy=(dx, dy))
            return f"shove({force:.0f}N)"

        if cmd == "fall":
            posture = str(obj.get("posture", "supine"))
            self.place_on_floor(posture=posture, settle_steps=160)
            self.set_skill("getup", immediate=True)
            return f"fall_getup({posture})"

        if cmd == "getup":
            if obj.get("fall", False):
                posture = str(obj.get("posture", "supine"))
                self.place_on_floor(posture=posture, settle_steps=160)
            self.set_skill("getup", immediate=True)
            return "getup"

        if cmd == "reset":
            self.reset_standing()
            return "reset"

        if cmd == "skill":
            name = str(obj.get("name") or obj.get("skill") or "stand")
            dur = float(obj.get("duration_s", 0.0))
            try:
                self.set_skill(name, duration_s=dur)
                return f"skill({self.skill})"
            except KeyError:
                self.set_skill("stand")
                return "skill(stand)"

        return f"ignored({cmd})"

    def _update_high_level_directive(self, dt_s: float) -> None:
        """Computes the target latent `z_target` each 30 Hz policy tick for goto/face/skill."""
        d = self.directive
        d.elapsed_s += dt_s

        # Auto-recovery safety: if humanoid is unexpectedly fallen while trying to stand/walk/face,
        # prioritize getting upright cleanly first!
        pelvis_z = float(get_xpos(self.mj_model, self.mj_data, "Pelvis")[2])
        if pelvis_z < 0.48 and self.skill not in ("sit", "crouch", "lie_down", "lie_up", "crawl"):
            self.z_target = self.z_library["getup"]
            return

        if d.mode == "goto":
            frame = self.get_pose_frame()
            cur_x, cur_z = float(frame.root_pos_m[0]), float(frame.root_pos_m[2])
            dx = d.target_x - cur_x
            dz = d.target_z - cur_z
            dist = math.hypot(dx, dz)

            if dist <= 0.38 or (d.timeout_s > 0.0 and d.elapsed_s >= d.timeout_s):
                if d.arrive_yaw is not None:
                    self.directive = _DirectiveState(
                        mode="face",
                        target_yaw=d.arrive_yaw,
                        arrive_skill=d.arrive_skill,
                        timeout_s=6.0,
                    )
                else:
                    self.set_skill(d.arrive_skill)
                    self._maybe_pop_queue()
                return

            desired_yaw = math.atan2(dx, dz)
            err = _wrap_pi(desired_yaw - frame.root_yaw)

            z_left = self.z_library.get("turn_walk_left", self.z_library["walk"])
            z_right = self.z_library.get("turn_walk_right", self.z_library["walk"])
            z_stand = self.z_library.get("stand_calm", self.z_library["stand"])

            if err > 0.45 and "walk_a90" in self.z_library:
                # Sharp left approach: blend turn_walk_left (+50deg) with walk_a90 (+104deg) for tight turn
                sharp = float(np.clip((err - 0.45) / 0.85, 0.0, 0.75))
                z_dir = _slerp_z(z_left, self.z_library["walk_a90"], sharp)
            elif err < -0.85:
                # Sharp right pivot: slow down into stand while turning right so turn radius stays tight
                z_dir = _slerp_z(z_right, z_stand, 0.30)
            else:
                # Smooth proportional steering across symmetric (turn_walk_right <-> turn_walk_left)
                steer = float(np.clip(err / 0.55, -1.0, 1.0))
                z_dir = _slerp_z(z_right, z_left, 0.5 + 0.5 * steer)

                if abs(err) < 0.30:
                    if d.speed == "run" and dist > 1.8:
                        z_dir = _slerp_z(z_dir, self.z_library["run"], 0.80)
                    elif d.speed in ("jog", "run") and dist > 1.0 and "jog" in self.z_library:
                        z_dir = _slerp_z(z_dir, self.z_library["jog"], 0.70)

            # Smooth deceleration as we approach target
            if dist < 0.85:
                alpha_stand = float(np.clip((0.85 - dist) / 0.65, 0.0, 0.45))
                z_dir = _slerp_z(z_dir, z_stand, alpha_stand)

            self.z_target = z_dir
            self.skill = f"goto_{d.speed}"
            return

        if d.mode == "face":
            frame = self.get_pose_frame()
            err = _wrap_pi(d.target_yaw - frame.root_yaw)
            abs_err = abs(err)
            if abs_err <= 0.22 or (d.timeout_s > 0.0 and d.elapsed_s >= d.timeout_s):
                self.set_skill(d.arrive_skill)
                self._maybe_pop_queue()
                return
            turn_key = "turn_left" if err >= 0.0 else "turn_right"
            curve_key = "turn_walk_left" if err >= 0.0 else "turn_walk_right"
            z_stand = self.z_library.get("stand_calm", self.z_library["stand"])
            z_turn = self.z_library.get(turn_key, z_stand)
            if abs_err > 0.55 and curve_key in self.z_library:
                # Subtle 15% step-turn only for large heading errors so the humanoid pivots in place without drifting
                z_turn = _slerp_z(z_turn, self.z_library[curve_key], 0.15)
            strength = float(np.clip(abs_err / 0.35, 0.70, 1.0))
            self.z_target = _slerp_z(z_stand, z_turn, strength)
            self.skill = turn_key
            return

        # Standard timed skill mode
        if d.skill_remaining_s > 0.0:
            d.skill_remaining_s -= dt_s
            if d.skill_remaining_s <= 0.0:
                if self.command_queue:
                    self._execute_single_command(self.command_queue.popleft())
                else:
                    self.set_skill("stand")

    def _maybe_pop_queue(self) -> None:
        if self.command_queue:
            self._execute_single_command(self.command_queue.popleft())

    def reset_standing(self, seed: Optional[int] = None) -> PoseFrameData:
        obs, _ = self.env.reset(seed=seed)
        self.obs = obs.astype(np.float32)
        self.last_action[:] = 0.0
        self._half_step_toggle = 0
        self.sim_time_s = 0.0
        self._idle_relax_alpha = 0.0
        self._idle_phase_s = 0.0
        self._shove_remaining_steps = 0
        self._shove_force[:] = 0.0
        self.mj_data.xfrc_applied[:] = 0.0
        self.command_queue.clear()
        self.set_skill("stand", immediate=True)
        return self.get_pose_frame()

    def place_on_floor(self, posture: str = "supine", settle_steps: int = 200) -> PoseFrameData:
        """Places the SMPL humanoid lying flat on the floor (supine or prone) and settles."""
        self.env.reset()
        qpos = np.zeros_like(self.mj_data.qpos)
        qvel = np.zeros_like(self.mj_data.qvel)

        if posture == "supine":
            qpos[2] = 0.22
            qpos[3:7] = [1.0, 0.0, 0.0, 0.0]
        elif posture == "prone":
            qpos[2] = 0.22
            qpos[3:7] = [0.0, 1.0, 0.0, 0.0]
        else:
            qpos[2] = 0.28
            qpos[3:7] = [0.5, 0.5, 0.5, 0.5]

        self.mj_data.qpos[:] = qpos
        self.mj_data.qvel[:] = qvel
        self.mj_data.ctrl[:] = 0.0
        self.mj_data.xfrc_applied[:] = 0.0
        mujoco.mj_forward(self.mj_model, self.mj_data)

        for _ in range(settle_steps):
            mujoco.mj_step(self.mj_model, self.mj_data)
        mujoco.mj_step1(self.mj_model, self.mj_data)

        self.obs = self._read_flat_obs()
        self.last_action[:] = 0.0
        self._half_step_toggle = 0
        self.sim_time_s = 0.0
        self._idle_relax_alpha = 0.0
        self._idle_phase_s = 0.0
        self._shove_remaining_steps = 0
        return self.get_pose_frame()

    def apply_lateral_shove(
        self,
        force_newtons: float = 420.0,
        duration_s: float = 0.15,
        direction_xy: Tuple[float, float] = (1.0, 0.0),
        body_name: str = "Chest",
    ) -> None:
        """Applies a real physical external force impulse to the humanoid's torso."""
        bid = mujoco.mj_name2id(self.mj_model, mujoco.mjtObj.mjOBJ_BODY, body_name)
        if bid < 0:
            raise ValueError(f"Body '{body_name}' not found.")
        dx, dy = float(direction_xy[0]), float(direction_xy[1])
        norm = max(1e-8, float(np.hypot(dx, dy)))
        self._shove_body_id = int(bid)
        self._shove_force = np.array(
            [force_newtons * dx / norm, force_newtons * dy / norm, 0.0],
            dtype=np.float64,
        )
        self._shove_remaining_steps = max(1, int(round(duration_s / self.mj_model.opt.timestep)))

    def _read_flat_obs(self) -> np.ndarray:
        obs_dict = self.env.unwrapped.get_obs()
        return np.concatenate([obs_dict[k].ravel() for k in sorted(obs_dict.keys())]).astype(np.float32)

    def _query_policy(self) -> np.ndarray:
        self._update_high_level_directive(dt_s=1.0 / 30.0)
        self.z_current = _slerp_z(self.z_current, self.z_target, self.z_smooth_rate)
        obs_t = torch.from_numpy(self.obs[None]).to(self.device)
        with torch.no_grad():
            act = self.policy.act(obs_t, self.z_current, mean=True)
        return act.cpu().numpy().ravel().astype(np.float64)

    def _step_substeps(self, n_substeps: int) -> None:
        self.mj_data.ctrl[:] = self.last_action
        for _ in range(n_substeps):
            if self._shove_remaining_steps > 0:
                self.mj_data.xfrc_applied[self._shove_body_id, :3] = self._shove_force
                self._shove_remaining_steps -= 1
                if self._shove_remaining_steps == 0:
                    self.mj_data.xfrc_applied[self._shove_body_id, :3] = 0.0
            mujoco.mj_step(self.mj_model, self.mj_data)
            self.sim_time_s += float(self.mj_model.opt.timestep)
        mujoco.mj_step1(self.mj_model, self.mj_data)
        self.obs = self._read_flat_obs()

    def _update_idle_relax_gate(self, dt_s: float) -> None:
        """Smoothly gates organic living idle posture (1.0 only during calm standing, 0.0 during any action/shove)."""
        self._idle_phase_s += dt_s
        pelvis_z = float(get_xpos(self.mj_model, self.mj_data, "Pelvis")[2])
        com_vel = get_center_of_mass_linvel(self.mj_model, self.mj_data)
        speed = float(np.hypot(com_vel[0], com_vel[1]))
        is_calm_stand = (
            self.directive.mode == "skill"
            and self.skill in ("stand", "stand_calm")
            and pelvis_z >= 0.85
            and speed <= 0.22
            and self._shove_remaining_steps == 0
        )
        target = 1.0 if is_calm_stand else 0.0
        tau = 0.30 if target > self._idle_relax_alpha else 0.08
        blend = 1.0 - math.exp(-dt_s / max(1e-4, tau))
        self._idle_relax_alpha += (target - self._idle_relax_alpha) * blend

    def _apply_relaxed_idle_posture(self, frame: PoseFrameData) -> PoseFrameData:
        """Refines calm standing idle with real human biomechanics:
        - Dropped relaxed shoulders & arms draped closely alongside the torso (no A-frame flare)
        - Gentle natural ~12 deg forward elbow bend (subtle organic L/R asymmetry)
        - Neutral wrists with palms facing naturally INWARD toward the thighs & thumbs forward
        - Subtle organic 0.22 Hz chest/collar breathing + slow 0.085 Hz contrapposto weight shift.
        Smoothly gated by `_idle_relax_alpha` (0.0 during walk/run/jump/wave/point/yoga/shove/getup).
        """
        alpha = self._idle_relax_alpha
        if alpha <= 1e-4:
            return frame

        t = self._idle_phase_s
        breath = math.sin(2.0 * math.pi * 0.22 * t)
        sway = math.sin(2.0 * math.pi * 0.085 * t)
        contra = 0.40 + 0.60 * sway  # subtle asymmetric contrapposto bias + slow living shift

        quats = frame.smpl_quats_xyzw.copy()

        # 1. Subtle organic breathing & contrapposto micro-motion on spine + serene level head/neck
        q_spine1_delta = _euler_xyz_deg_to_quat_xyzw(
            0.35 * breath * alpha,
            1.1 * contra * alpha,
            1.35 * contra * alpha,
        )
        q_spine2_delta = _euler_xyz_deg_to_quat_xyzw(
            -1.05 * breath * alpha,
            -0.65 * contra * alpha,
            -0.85 * contra * alpha,
        )
        q_spine3_delta = _euler_xyz_deg_to_quat_xyzw(
            -1.35 * breath * alpha,
            -0.45 * contra * alpha,
            -0.45 * contra * alpha,
        )
        quats[3] = _quat_mul_xyzw(quats[3], q_spine1_delta)
        quats[6] = _quat_mul_xyzw(quats[6], q_spine2_delta)
        quats[9] = _quat_mul_xyzw(quats[9], q_spine3_delta)

        # Keep neck & head gracefully level looking forward (eliminating RL downward head slump),
        # while Phase 2 GazeController still layers live cursor tracking cleanly on top!
        q_neck_relaxed = _euler_xyz_deg_to_quat_xyzw(-3.0 + 0.9 * breath, 0.8 * contra, -0.6 * contra)
        q_head_relaxed = _euler_xyz_deg_to_quat_xyzw(-2.5 + 0.5 * breath, 1.2 * sway, 1.0 * contra)
        quats[12] = _quat_slerp_xyzw(quats[12], q_neck_relaxed, 0.78 * alpha)
        quats[15] = _quat_slerp_xyzw(quats[15], q_head_relaxed, 0.78 * alpha)

        # 2. Dropped shoulders & naturally draped upper arms (total ~84 deg down, close to sides)
        #    Subtle natural L/R asymmetry breaks mannequin symmetry.
        q_l_collar = _euler_xyz_deg_to_quat_xyzw(0.0, 2.5, -13.0 + 1.1 * breath)
        q_r_collar = _euler_xyz_deg_to_quat_xyzw(0.0, -2.5, 13.0 - 1.1 * breath)
        q_l_shldr = _euler_xyz_deg_to_quat_xyzw(4.5, -2.5 - 0.8 * sway, -70.5 - 0.8 * breath)
        q_r_shldr = _euler_xyz_deg_to_quat_xyzw(4.5, 3.5 + 0.8 * sway, 71.5 + 0.8 * breath)

        # 3. Gentle natural 12-15 deg forward elbow flexion (SMPL: -Y left, +Y right)
        q_l_elbow = _euler_xyz_deg_to_quat_xyzw(0.0, -13.0 - 1.2 * breath, 0.0)
        q_r_elbow = _euler_xyz_deg_to_quat_xyzw(0.0, 15.0 + 1.2 * breath, 0.0)

        # 4. Relaxed neutral wrists: palms facing naturally INWARD toward thighs, thumbs FORWARD
        #    (eliminates RL wrist supination/ulnar crank noise!)
        q_l_wrist = _euler_xyz_deg_to_quat_xyzw(2.0, -2.5, 3.5)
        q_r_wrist = _euler_xyz_deg_to_quat_xyzw(2.0, 2.5, -3.5)

        quats[13] = _quat_slerp_xyzw(quats[13], q_l_collar, 0.72 * alpha)
        quats[14] = _quat_slerp_xyzw(quats[14], q_r_collar, 0.72 * alpha)
        quats[16] = _quat_slerp_xyzw(quats[16], q_l_shldr, 0.78 * alpha)
        quats[17] = _quat_slerp_xyzw(quats[17], q_r_shldr, 0.78 * alpha)
        quats[18] = _quat_slerp_xyzw(quats[18], q_l_elbow, 0.82 * alpha)
        quats[19] = _quat_slerp_xyzw(quats[19], q_r_elbow, 0.82 * alpha)
        quats[20] = _quat_slerp_xyzw(quats[20], q_l_wrist, 0.92 * alpha)
        quats[21] = _quat_slerp_xyzw(quats[21], q_r_wrist, 0.92 * alpha)

        # Subtle lateral pelvis weight-shift micro-motion (1.0 cm) synced with contrapposto
        root_pos = frame.root_pos_m.copy()
        root_pos[0] += float(0.010 * contra * alpha)

        return PoseFrameData(
            seq=frame.seq,
            timestamp_s=frame.timestamp_s,
            root_pos_m=root_pos,
            root_yaw=frame.root_yaw,
            smpl_quats_xyzw=quats,
            foot_contacts=frame.foot_contacts,
        )

    def step_30hz(self) -> PoseFrameData:
        """Executes one full 30 Hz HumEnv policy tick (15 substeps at 450 Hz = 33.33 ms)."""
        self.last_action = self._query_policy()
        self._step_substeps(15)
        self._update_idle_relax_gate(1.0 / 30.0)
        self.frame_seq += 1
        return self.get_pose_frame()

    def step_60hz(self) -> PoseFrameData:
        """Executes one 60 Hz output frame (policy queried at 30 Hz, 7+8 substeps = 15 @ 450 Hz)."""
        if self._half_step_toggle == 0:
            self.last_action = self._query_policy()
            self._step_substeps(7)
            self._half_step_toggle = 1
        else:
            self._step_substeps(8)
            self._half_step_toggle = 0
        self._update_idle_relax_gate(1.0 / 60.0)
        self.frame_seq += 1
        return self.get_pose_frame()

    def get_pose_frame(self) -> PoseFrameData:
        raw = extract_smpl22_pose_frame(
            self.mj_model,
            self.mj_data,
            cache=self.kin_cache,
            seq=self.frame_seq,
        )
        return self._apply_relaxed_idle_posture(raw)

    def get_metrics(self) -> BodyMetrics:
        pelvis_pos = get_xpos(self.mj_model, self.mj_data, "Pelvis")
        head_pos = get_xpos(self.mj_model, self.mj_data, "Head")
        upright = float(get_chest_upright(self.mj_model, self.mj_data))
        com_vel = get_center_of_mass_linvel(self.mj_model, self.mj_data)
        foot_z = min(
            float(self.mj_data.xpos[bid][2]) for bid in self.kin_cache.foot_body_ids
        )
        frame = self.get_pose_frame()
        fc = tuple(float(c) for c in frame.foot_contacts)
        is_airborne = (sum(fc) == 0.0) and (foot_z > 0.08)
        return BodyMetrics(
            sim_time_s=self.sim_time_s,
            pelvis_z=float(pelvis_pos[2]),
            head_z=float(head_pos[2]),
            chest_upright=upright,
            planar_xy=(float(pelvis_pos[0]), float(pelvis_pos[1])),
            smpl_xz=(float(frame.root_pos_m[0]), float(frame.root_pos_m[2])),
            root_yaw=float(frame.root_yaw),
            planar_speed=float(np.hypot(com_vel[0], com_vel[1])),
            com_vel_z=float(com_vel[2]),
            min_foot_z=foot_z,
            foot_contacts=(fc[0], fc[1], fc[2], fc[3]),
            is_airborne=is_airborne,
        )
