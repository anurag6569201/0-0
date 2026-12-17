#!/usr/bin/env python3
"""Stage B Trainer: 5-Part Body-Part Kinematic Motion-LLM on AMD Instinct MI300X (ROCm BF16).

Teaches a pretrained LLM (e.g. Qwen3.5-0.8B / Holo3.1-0.8B / Qwen3-0.6B) to speak
5-part body kinematic tokens (<T_xxx><LA_xxx><RA_xxx><LL_xxx><RL_xxx>) directly
alongside English text.

Built-in 4-task compositional curriculum:
  1. Text -> Kinematics (50%): direct English -> 5-part kinematic token stream
  2. Compositional Upper+Lower Synthesis (25%): splices upper-body arm tokens onto
     lower-body/torso tokens ("<lower> while <upper>") so the LLM learns true
     zero-shot body-part composition!
  3. Continuation / Transition (15%): given current motion prefix + new command,
     emit smooth transition tokens (zero stitching!)
  4. Kinematics -> Text (10%): reverse alignment (MotionGPT trick for stronger semantics)

Outputs a merged Hugging Face checkpoint ready for 4-bit MLX quantization (~550 MB)
running at 150-250 tok/s on a 16 GB M5 Mac!
"""

from __future__ import annotations

import argparse
import json
import random
from pathlib import Path
from typing import Dict, List

import torch
from torch.utils.data import Dataset

PART_PREFIXES = ["T", "LA", "RA", "LL", "RL"]
SPECIAL_MOTION_TOKENS = ["<MOT_START>", "<MOT_END>", "<HOLD>"]

UPPER_HINTS = ("wave", "point", "phone", "text", "stretch", "yawn", "nod", "angry", "surprise", "clap", "raise", "head")
LOWER_HINTS = ("walk", "run", "jog", "sprint", "jump", "sit", "stand", "idle", "strafe", "turn", "climb")


def build_motion_vocab(codebook_size: int = 256) -> List[str]:
    tokens = list(SPECIAL_MOTION_TOKENS)
    for pref in PART_PREFIXES:
        for i in range(codebook_size):
            tokens.append(f"<{pref}_{i:03d}>")
    return tokens


def codes_to_token_str(codes_5: List[List[int]]) -> str:
    parts = ["<MOT_START>"]
    for step in codes_5:
        for i, pref in enumerate(PART_PREFIXES):
            parts.append(f"<{pref}_{int(step[i]):03d}>")
    parts.append("<MOT_END>")
    return "".join(parts)


def synthesize_compositional_codes(
    lower_codes: List[List[int]],
    upper_codes: List[List[int]],
) -> List[List[int]]:
    """Splices left_arm (idx 1) + right_arm (idx 2) from upper_codes onto
    torso (0) + left_leg (3) + right_leg (4) from lower_codes."""
    L = min(len(lower_codes), len(upper_codes), 64)
    out = []
    for t in range(L):
        lo = lower_codes[t]
        up = upper_codes[t % len(upper_codes)]
        out.append([lo[0], up[1], up[2], lo[3], lo[4]])
    return out


class MotionLLMDataset(Dataset):
    def __init__(
        self,
        corpus_jsonl: Path,
        tokenizer,
        max_len: int = 512,
        samples_per_epoch: int = 40000,
    ):
        self.tokenizer = tokenizer
        self.max_len = max_len
        self.samples_per_epoch = samples_per_epoch

        self.clips: List[dict] = []
        self.upper_pool: List[dict] = []
        self.lower_pool: List[dict] = []

        for line in corpus_jsonl.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            row = json.loads(line)
            if len(row.get("codes", [])) < 4:
                continue
            self.clips.append(row)
            joined = " ".join(row.get("captions", [])).lower()
            if any(h in joined for h in UPPER_HINTS):
                self.upper_pool.append(row)
            if any(h in joined for h in LOWER_HINTS):
                self.lower_pool.append(row)

        if not self.upper_pool:
            self.upper_pool = self.clips
        if not self.lower_pool:
            self.lower_pool = self.clips
        print(
            f"[DATA] Loaded {len(self.clips)} tokenized clips "
            f"(upper_pool={len(self.upper_pool)}, lower_pool={len(self.lower_pool)})"
        )

    def __len__(self) -> int:
        return self.samples_per_epoch

    def _build_example(self) -> tuple[str, str]:
        r = random.random()
        if r < 0.50:
            # Task 1: Direct Text -> 5-Part Kinematics
            c = random.choice(self.clips)
            cap = random.choice(c["captions"])
            codes = c["codes"][:64]
            prompt = f"System: You are Mushroom's kinematic motor brain. Output 5-part body tokens.\nUser: {cap} [surface={c.get('surface_mode', 'floor')}]\nAssistant: "
            target = codes_to_token_str(codes)
            return prompt, target

        elif r < 0.75:
            # Task 2: Compositional Upper + Lower Body Synthesis
            lo = random.choice(self.lower_pool)
            up = random.choice(self.upper_pool)
            lo_cap = random.choice(lo["captions"])
            up_cap = random.choice(up["captions"])
            mixed = synthesize_compositional_codes(lo["codes"], up["codes"])
            prompt = f"System: You are Mushroom's kinematic motor brain. Output 5-part body tokens.\nUser: {lo_cap} while {up_cap}\nAssistant: "
            target = codes_to_token_str(mixed)
            return prompt, target

        elif r < 0.90:
            # Task 3: Smooth Continuation / Transition
            c = random.choice(self.clips)
            codes = c["codes"][:64]
            split = max(2, min(len(codes) - 2, len(codes) // 3))
            prefix_str = codes_to_token_str(codes[:split]).replace("<MOT_END>", "")
            suffix_str = codes_to_token_str(codes[split:]).replace("<MOT_START>", "")
            cap = random.choice(c["captions"])
            prompt = f"System: Continue smoothly from current motion.\nUser: {cap}\nContext: {prefix_str}\nAssistant: "
            return prompt, suffix_str

        else:
            # Task 4: Reverse Alignment (Kinematics -> English description)
            c = random.choice(self.clips)
            cap = random.choice(c["captions"])
            toks = codes_to_token_str(c["codes"][:48])
            prompt = f"System: Describe the human body movement shown in these kinematic tokens.\nUser: {toks}\nAssistant: "
            return prompt, cap

    def __getitem__(self, idx: int) -> Dict[str, torch.Tensor]:
        prompt, target = self._build_example()
        eos = self.tokenizer.eos_token or ""
        p_ids = self.tokenizer(prompt, add_special_tokens=True)["input_ids"]
        t_ids = self.tokenizer(target + eos, add_special_tokens=False)["input_ids"]

        input_ids = (p_ids + t_ids)[: self.max_len]
        # Mask loss on prompt tokens so gradients focus 100% on kinematic generation
        labels = ([-100] * len(p_ids) + t_ids)[: self.max_len]
        attn_mask = [1] * len(input_ids)

        pad_len = self.max_len - len(input_ids)
        pad_id = self.tokenizer.pad_token_id if self.tokenizer.pad_token_id is not None else 0
        if pad_len > 0:
            input_ids += [pad_id] * pad_len
            labels += [-100] * pad_len
            attn_mask += [0] * pad_len

        return {
            "input_ids": torch.tensor(input_ids, dtype=torch.long),
            "attention_mask": torch.tensor(attn_mask, dtype=torch.long),
            "labels": torch.tensor(labels, dtype=torch.long),
        }


def main() -> None:
    parser = argparse.ArgumentParser(description="Fine-tune 0.8B Kinematic Motion-LLM on AMD MI300X (ROCm).")
    parser.add_argument("--base-model", type=str, default="Qwen/Qwen3-0.6B", help="HF model ID (e.g. Hcompany/Holo3.1-0.8B, Qwen/Qwen3.5-0.8B, Qwen/Qwen3-0.6B)")
    parser.add_argument("--corpus", type=Path, default=Path("checkpoints/part_rvq_vae/tokenized_corpus.jsonl"))
    parser.add_argument("--out-dir", type=Path, default=Path("checkpoints/motion_llm_0.8b"))
    parser.add_argument("--codebook-size", type=int, default=256)
    parser.add_argument("--max-len", type=int, default=512)
    parser.add_argument("--epochs", type=int, default=3)
    parser.add_argument("--samples-per-epoch", type=int, default=40000)
    parser.add_argument("--batch-size", type=int, default=32)
    parser.add_argument("--grad-accum", type=int, default=2)
    parser.add_argument("--lr", type=float, default=2e-4)
    parser.add_argument("--lora-r", type=int, default=32)
    parser.add_argument("--full-ft", action="store_true", help="Full parameter fine-tune (easy on 192GB MI300X for 0.8B!).")
    args = parser.parse_args()

    from peft import LoraConfig, get_peft_model
    from transformers import AutoModelForCausalLM, AutoTokenizer, Trainer, TrainingArguments

    print(f"[INIT] Loading base LLM: {args.base_model}")
    tokenizer = AutoTokenizer.from_pretrained(args.base_model, trust_remote_code=True)
    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token

    new_tokens = build_motion_vocab(args.codebook_size)
    added = tokenizer.add_special_tokens({"additional_special_tokens": new_tokens})
    print(f"[VOCAB] Added {added} 5-part kinematic tokens (total vocab={len(tokenizer)})")

    model = AutoModelForCausalLM.from_pretrained(
        args.base_model,
        dtype=torch.bfloat16,
        trust_remote_code=True,
    )
    model.resize_token_embeddings(len(tokenizer))

    if not args.full_ft:
        lora_cfg = LoraConfig(
            r=args.lora_r,
            lora_alpha=args.lora_r * 2,
            lora_dropout=0.05,
            target_modules=["q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj"],
            # CRITICAL: train new kinematic token embeddings & lm_head!
            modules_to_save=["embed_tokens", "lm_head"],
            bias="none",
            task_type="CAUSAL_LM",
        )
        model = get_peft_model(model, lora_cfg)
        model.print_trainable_parameters()

    dataset = MotionLLMDataset(
        corpus_jsonl=args.corpus,
        tokenizer=tokenizer,
        max_len=args.max_len,
        samples_per_epoch=args.samples_per_epoch,
    )

    args.out_dir.mkdir(parents=True, exist_ok=True)
    train_args = TrainingArguments(
        output_dir=str(args.out_dir / "trainer_runs"),
        num_train_epochs=args.epochs,
        per_device_train_batch_size=args.batch_size,
        gradient_accumulation_steps=args.grad_accum,
        learning_rate=args.lr,
        bf16=torch.cuda.is_available(),
        logging_steps=20,
        save_strategy="epoch",
        warmup_steps=100,
        lr_scheduler_type="cosine",
        dataloader_num_workers=4,
        report_to="none",
    )

    trainer = Trainer(model=model, args=train_args, train_dataset=dataset)
    trainer.train()

    # Merge LoRA into standalone Hugging Face weights ready for 4-bit MLX export on M5 Mac
    merged_dir = args.out_dir / "merged_hf"
    if not args.full_ft:
        merged = model.merge_and_unload()
    else:
        merged = model
    merged.save_pretrained(merged_dir)
    tokenizer.save_pretrained(merged_dir)
    print(f"[DONE] Saved merged Motion-LLM checkpoint → {merged_dir}")
    print("[NEXT ON MAC] Quantize to 4-bit MLX (~550 MB, ~200 tok/s on M5):")
    print(f"  mlx_lm.convert --hf-path {merged_dir} --mlx-path macos/Resources/Models/MotionLLM-4bit -q --q-bits 4")


if __name__ == "__main__":
    main()
