"""Stage 2 MuJoCo MJX (JAX on ROCm) Desktop Humanoid Environment.

Simulates Mushroom's 22-joint physical body (mushroom_humanoid.xml) across
thousands of parallel environments on AMD Instinct MI300X using JAX + MJX.

The RL policy receives:
  - Proprioception: joint angles (qpos), joint velocities (qvel), root orientation & gravity vector
  - Target reference pose from Stage 1 (MacMotorNet / AMASS / Mixamo): target joint angles + root height
  - Local virtual desktop window ledge position/extent
And outputs 63 joint torque commands (21 non-root joints * 3 DoF).
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Tuple

import jax
import jax.numpy as jnp
import mujoco
from mujoco import mjx


@dataclass
class DesktopPhysicsConfig:
    xml_path: str = "training/physics/mushroom_humanoid.xml"
    control_substeps: int = 8  # 8 * 0.004s = 32ms (~31 Hz policy rate, 250 Hz physics)
    action_scale: float = 1.0
    fall_height_threshold: float = 0.35


class MushroomDesktopMJXEnv:
    """Vectorized JAX/MJX humanoid tracking environment for MI300X."""

    def __init__(self, cfg: DesktopPhysicsConfig):
        self.cfg = cfg
        xml_file = Path(cfg.xml_path)
        self.mj_model = mujoco.MjModel.from_xml_path(str(xml_file))
        self.mjx_model = mjx.put_model(self.mj_model)
        self.nq = self.mj_model.nq
        self.nv = self.mj_model.nv
        self.nu = self.mj_model.nu

    def reset(self, rng: jax.Array, ref_qpos: jax.Array) -> Tuple[mjx.Data, jax.Array]:
        data = mjx.make_data(self.mjx_model)
        # Initialize close to reference pose with tiny noise for robust balance recovery
        noise_q = jax.random.normal(rng, (self.nq,)) * 0.02
        qpos = ref_qpos + noise_q.at[:7].set(0.0)
        data = data.replace(qpos=qpos, qvel=jnp.zeros(self.nv))
        data = mjx.forward(self.mjx_model, data)
        return data, self.get_obs(data, ref_qpos)

    def get_obs(self, data: mjx.Data, ref_qpos: jax.Array) -> jax.Array:
        # Compact proprioceptive + reference-tracking observation vector
        joint_q = data.qpos[7:]
        joint_dq = jnp.clip(data.qvel[6:], -20.0, 20.0)
        root_h = data.qpos[2:3]
        root_quat = data.qpos[3:7]
        root_vel = jnp.clip(data.qvel[:6], -10.0, 10.0)
        ref_delta = ref_qpos[7:] - joint_q
        ref_h_err = ref_qpos[2:3] - root_h
        return jnp.concatenate([root_h, root_quat, root_vel, joint_q, joint_dq, ref_delta, ref_h_err])

    def step(
        self,
        data: mjx.Data,
        action: jax.Array,
        ref_qpos: jax.Array,
    ) -> Tuple[mjx.Data, jax.Array, jax.Array, jax.Array]:
        ctrl = jnp.clip(action * self.cfg.action_scale, -1.0, 1.0)
        data = data.replace(ctrl=ctrl)

        def substep(d, _):
            return mjx.step(self.mjx_model, d), None

        data, _ = jax.lax.scan(substep, data, None, length=self.cfg.control_substeps)

        # PHC/AMP-style tracking reward: pose + pelvis height + uprightness + torque smoothness
        q_err = jnp.mean((data.qpos[7:] - ref_qpos[7:]) ** 2)
        h_err = (data.qpos[2] - ref_qpos[2]) ** 2
        torque_pen = 0.005 * jnp.mean(ctrl ** 2)

        r_pose = jnp.exp(-4.0 * q_err)
        r_height = jnp.exp(-8.0 * h_err)
        alive = (data.qpos[2] > self.cfg.fall_height_threshold).astype(jnp.float32)

        reward = (0.65 * r_pose + 0.25 * r_height + 0.10 * alive) - torque_pen
        done = data.qpos[2] < self.cfg.fall_height_threshold
        obs = self.get_obs(data, ref_qpos)
        return data, obs, reward, done
