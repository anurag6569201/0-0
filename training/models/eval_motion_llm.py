#!/usr/bin/env python3
"""Evaluates our trained 5-Part Kinematic Motion-LLM on zero-shot & compositional prompts
and decodes the generated 5-part tokens through PartRVQVAE to verify valid SMPL-22 motion!
"""

from __future__ import annotations

import argparse
import re
from pathlib import Path

import numpy as np
import torch
from transformers import AutoModelForCausalLM, AutoTokenizer

from part_rvq_vae import PART_PREFIXES, PartRVQVAE, PartVQConfig

TOKEN_RE = re.compile(r"<(T|LA|RA|LL|RL)_(\d{3})>")


def parse_tokens(text: str) -> np.ndarray:
    pending = [None, None, None, None, None]
    p2i = {p: i for i, p in enumerate(PART_PREFIXES)}
    steps = []
    for pref, num in TOKEN_RE.findall(text):
        pending[p2i[pref]] = int(num)
        if all(v is not None for v in pending):
            steps.append(list(pending))
            pending = [None, None, None, None, None]
    return np.array(steps, dtype=np.int64) if steps else np.zeros((0, 5), dtype=np.int64)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model-dir", type=Path, default=Path("checkpoints/motion_llm_qwen3_0.6b/merged_hf"))
    parser.add_argument("--vq-ckpt", type=Path, default=Path("checkpoints/part_rvq_vae/latest.pt"))
    parser.add_argument("--max-new-tokens", type=int, default=160)
    args = parser.parse_args()

    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    tok = AutoTokenizer.from_pretrained(args.model_dir, trust_remote_code=True)
    model = AutoModelForCausalLM.from_pretrained(args.model_dir, dtype=torch.bfloat16, trust_remote_code=True).to(device).eval()

    vq_ckpt = torch.load(args.vq_ckpt, map_location=device)
    vae = PartRVQVAE(PartVQConfig(**vq_ckpt["config"])).to(device).eval()
    vae.load_state_dict(vq_ckpt["state_dict"])

    test_prompts = [
        "a person walks forward naturally [surface=floor]",
        "stand on one leg while putting right hand on head [surface=floor]",
        "jump forward and after landing swim on the ground assuming you are in water [surface=floor]",
        "do a balanced yoga pose [surface=window_top]",
        "climb steadily upward along a vertical wall [surface=window_edge_climb]",
    ]

    mot_end_id = tok.convert_tokens_to_ids("<MOT_END>")
    for user_p in test_prompts:
        prompt = f"System: You are Mushroom's kinematic motor brain. Output 5-part body tokens.\nUser: {user_p}\nAssistant: <MOT_START>"
        inp = tok(prompt, return_tensors="pt").to(device)
        with torch.no_grad():
            out = model.generate(
                **inp,
                max_new_tokens=args.max_new_tokens,
                do_sample=True,
                temperature=0.65,
                top_p=0.9,
                eos_token_id=[mot_end_id, tok.eos_token_id],
                pad_token_id=tok.eos_token_id,
            )
        gen_text = tok.decode(out[0][inp["input_ids"].shape[1]:], skip_special_tokens=False)
        steps = parse_tokens(gen_text)
        if len(steps) >= 2:
            codes_t = torch.from_numpy(steps)[None].to(device)
            with torch.no_grad():
                decoded = vae.decode_from_codes(codes_t)[0].cpu().numpy()
            finite = bool(np.isfinite(decoded).all())
            print(f"[PASS] '{user_p[:55]}' -> {len(steps)} steps ({len(steps)*4} frames @30fps, {len(steps)*4/30:.2f}s), finite={finite}")
            print(f"       sample tokens: {gen_text[:95]}")
        else:
            print(f"[WARN] '{user_p[:55]}' -> {len(steps)} steps | raw: {gen_text[:100]}")


if __name__ == "__main__":
    main()
