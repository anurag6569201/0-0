#!/usr/bin/env python3
"""Stage 2 Physics Tracker Trainer (MuJoCo MJX + JAX on AMD MI300X ROCm).

Trains a tiny 2-layer MLP (~1.5 MB) that physically tracks Stage 1 / AMASS / Mixamo
poses inside MuJoCo, then exports the raw MLP weights to JSON/float32 so our
macOS Swift + MuJoCo C runtime executes it in <0.5 ms per frame on Apple Silicon.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import jax
import jax.numpy as jnp
import optax

from desktop_env_mjx import DesktopPhysicsConfig, MushroomDesktopMJXEnv


def init_mlp(rng: jax.Array, in_dim: int, hidden: int, out_dim: int) -> dict:
    k1, k2, k3 = jax.random.split(rng, 3)
    return {
        "w1": jax.random.normal(k1, (in_dim, hidden)) * (1.0 / jnp.sqrt(in_dim)),
        "b1": jnp.zeros((hidden,)),
        "w2": jax.random.normal(k2, (hidden, hidden)) * (1.0 / jnp.sqrt(hidden)),
        "b2": jnp.zeros((hidden,)),
        "w3": jax.random.normal(k3, (hidden, out_dim)) * 0.01,
        "b3": jnp.zeros((out_dim,)),
        "log_std": jnp.full((out_dim,), -1.2),
    }


def apply_policy(params: dict, obs: jax.Array) -> jax.Array:
    h = jnp.tanh(obs @ params["w1"] + params["b1"])
    h = jnp.tanh(h @ params["w2"] + params["b2"])
    return jnp.tanh(h @ params["w3"] + params["b3"])


def export_policy_for_mac(params: dict, out_path: Path, in_dim: int, hidden: int, out_dim: int) -> None:
    payload = {
        "architecture": "mlp_tanh_2x",
        "in_dim": in_dim,
        "hidden_dim": hidden,
        "out_dim": out_dim,
        "weights": {k: jax.device_get(v).tolist() for k, v in params.items() if k != "log_std"},
    }
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(payload), encoding="utf-8")
    print(f"[OK] Exported Mac physics policy ({out_path.stat().st_size / 1e6:.2f} MB) → {out_path}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Train MuJoCo MJX physics tracker on MI300X ROCm.")
    parser.add_argument("--num-envs", type=int, default=2048)
    parser.add_argument("--iterations", type=int, default=500)
    parser.add_argument("--horizon", type=int, default=32)
    parser.add_argument("--hidden", type=int, default=512)
    parser.add_argument("--lr", type=float, default=3e-4)
    parser.add_argument("--out-dir", type=Path, default=Path("checkpoints/physics_stage2"))
    args = parser.parse_args()

    print(f"[JAX] Devices: {jax.devices()}")
    env = MushroomDesktopMJXEnv(DesktopPhysicsConfig())

    rng = jax.random.PRNGKey(42)
    ref_stand = jnp.zeros(env.nq).at[2].set(0.95).at[3].set(1.0)

    rng, k_init = jax.random.split(rng)
    _, sample_obs = env.reset(k_init, ref_stand)
    obs_dim = int(sample_obs.shape[0])
    act_dim = env.nu
    print(f"[ENV] Mushroom MJX ready: obs_dim={obs_dim}, act_dim={act_dim}, parallel_envs={args.num_envs}")

    rng, k_net = jax.random.split(rng)
    params = init_mlp(k_net, obs_dim, args.hidden, act_dim)
    opt = optax.adam(args.lr)
    opt_state = opt.init(params)

    v_reset = jax.vmap(env.reset, in_axes=(0, None))
    v_step = jax.vmap(env.step, in_axes=(0, 0, None))

    @jax.jit
    def rollout_and_update(params, opt_state, rng):
        keys = jax.random.split(rng, args.num_envs + 1)
        next_rng, env_keys = keys[0], keys[1:]
        data, obs = v_reset(env_keys, ref_stand)

        def loss_fn(p):
            def scan_step(carry, step_key):
                d, o = carry
                mean_act = apply_policy(p, o)
                noise = jax.random.normal(step_key, mean_act.shape) * jnp.exp(p["log_std"])
                act = jnp.clip(mean_act + noise, -1.0, 1.0)
                nd, no, rew, done = v_step(d, act, ref_stand)
                return (nd, no), (rew, done)

            step_keys = jax.random.split(next_rng, args.horizon)
            _, (rews, dones) = jax.lax.scan(scan_step, (data, obs), step_keys)
            # Differentiable surrogate objective (replace/extend with full PPO/GAE on large mocap bank)
            return -jnp.mean(rews), jnp.mean(rews)

        (loss, mean_rew), grads = jax.value_and_grad(loss_fn, has_aux=True)(params)
        updates, new_opt_state = opt.update(grads, opt_state, params)
        new_params = optax.apply_updates(params, updates)
        return new_params, new_opt_state, next_rng, mean_rew

    for it in range(1, args.iterations + 1):
        params, opt_state, rng, mean_rew = rollout_and_update(params, opt_state, rng)
        if it % 25 == 0 or it == 1:
            print(f"[Iter {it:04d}/{args.iterations:04d}] mean_reward={float(mean_rew):.4f}")

    export_policy_for_mac(params, args.out_dir / "mushroom_physics_mlp.json", obs_dim, args.hidden, act_dim)


if __name__ == "__main__":
    main()
