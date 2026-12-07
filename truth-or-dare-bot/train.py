#!/usr/bin/env python3
"""LoRA fine-tune Qwen2.5-0.5B-Instruct on the Truth-or-Dare episodes (CPU).

Loss is computed only on assistant turns, so the model learns to play the bot
and not to imitate the player. After training, the LoRA is merged into the base
weights and saved as a plain HF folder, ready for llama.cpp's GGUF converter.
"""
import argparse
import json
import math
import pathlib
import random
import time

import torch
from peft import LoraConfig, get_peft_model
from transformers import AutoModelForCausalLM, AutoTokenizer

HERE = pathlib.Path(__file__).resolve().parent


def encode(messages, tok, max_len):
    """Tokenize a chat and mark labels only for assistant turns."""
    full = tok.apply_chat_template(messages, tokenize=False)
    spans = []
    for i, m in enumerate(messages):
        if m["role"] != "assistant":
            continue
        start = tok.apply_chat_template(messages[:i], tokenize=False, add_generation_prompt=True)
        end = tok.apply_chat_template(messages[: i + 1], tokenize=False)
        spans.append((len(start), len(end)))
    enc = tok(full, return_offsets_mapping=True, add_special_tokens=False)
    ids = enc["input_ids"][:max_len]
    offs = enc["offset_mapping"][:max_len]
    labels = []
    for (c0, _c1), tid in zip(offs, ids):
        keep = any(s <= c0 < e for s, e in spans)
        labels.append(tid if keep else -100)
    return ids, labels


def batches(rows, bs, rng):
    idx = list(range(len(rows)))
    rng.shuffle(idx)
    for i in range(0, len(idx), bs):
        yield [rows[j] for j in idx[i:i + bs]]


def collate(items, pad_id):
    L = max(len(x[0]) for x in items)
    ids = torch.full((len(items), L), pad_id, dtype=torch.long)
    lab = torch.full((len(items), L), -100, dtype=torch.long)
    att = torch.zeros((len(items), L), dtype=torch.long)
    for k, (i, l) in enumerate(items):
        ids[k, : len(i)] = torch.tensor(i)
        lab[k, : len(l)] = torch.tensor(l)
        att[k, : len(i)] = 1
    return ids, lab, att


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True, help="path to base HF model folder")
    ap.add_argument("--out", required=True, help="output folder (adapter + merged model)")
    ap.add_argument("--epochs", type=float, default=2)
    ap.add_argument("--bs", type=int, default=2, help="micro-batch size (kept small to fit RAM)")
    ap.add_argument("--accum", type=int, default=4, help="micro-batches per optimizer step")
    ap.add_argument("--lr", type=float, default=2e-4)
    ap.add_argument("--rank", type=int, default=16)
    ap.add_argument("--max_len", type=int, default=512)
    ap.add_argument("--max_steps", type=int, default=0, help="for benchmarking; 0 = full run")
    args = ap.parse_args()

    torch.set_num_threads(4)
    torch.manual_seed(0)
    rng = random.Random(0)
    out = pathlib.Path(args.out)
    out.mkdir(parents=True, exist_ok=True)

    tok = AutoTokenizer.from_pretrained(args.base)
    model = AutoModelForCausalLM.from_pretrained(args.base, torch_dtype=torch.float32)
    model.config.use_cache = False
    model.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant": False})

    rows = [json.loads(l) for l in open(HERE / "data" / "train.jsonl", encoding="utf-8")]
    data = [encode(r["messages"], tok, args.max_len) for r in rows]
    lens = [len(d[0]) for d in data]
    print(f"examples={len(data)} tokens/example mean={sum(lens)/len(lens):.0f} max={max(lens)}")

    cfg = LoraConfig(
        r=args.rank, lora_alpha=2 * args.rank, lora_dropout=0.05, bias="none", task_type="CAUSAL_LM",
        target_modules=["q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj"],
    )
    model = get_peft_model(model, cfg)
    model.print_trainable_parameters()

    params = [p for p in model.parameters() if p.requires_grad]
    opt = torch.optim.AdamW(params, lr=args.lr, weight_decay=0.0)
    steps_per_epoch = math.ceil(len(data) / (args.bs * args.accum))
    total = int(steps_per_epoch * args.epochs)
    if args.max_steps:
        total = min(total, args.max_steps)
    warm = max(1, int(0.05 * total))
    sched = torch.optim.lr_scheduler.LambdaLR(
        opt, lambda s: min(1.0, (s + 1) / warm) * max(0.0, 0.5 * (1 + math.cos(math.pi * min(s, total) / total)))
    )

    model.train()
    step, t0, run = 0, time.time(), 0.0
    micro = 0
    done = False
    while not done:
        for batch in batches(data, args.bs, rng):
            ids, lab, att = collate(batch, tok.pad_token_id)
            loss = model(input_ids=ids, attention_mask=att, labels=lab).loss
            (loss / args.accum).backward()
            micro += 1
            if micro % args.accum:
                continue
            torch.nn.utils.clip_grad_norm_(params, 1.0)
            opt.step()
            sched.step()
            opt.zero_grad(set_to_none=True)
            step += 1
            run = loss.item() if step == 1 else 0.9 * run + 0.1 * loss.item()
            if step % 10 == 0 or step == 1:
                el = time.time() - t0
                print(f"step {step}/{total} loss {run:.4f} lr {sched.get_last_lr()[0]:.2e} "
                      f"elapsed {el/60:.1f}m eta {(total-step)*el/step/60:.1f}m", flush=True)
            if step >= total:
                done = True
                break

    model.save_pretrained(out / "adapter")
    print("merging LoRA into base weights ...", flush=True)
    merged = model.merge_and_unload()
    merged = merged.to(torch.float16)
    merged.config.use_cache = True
    merged.save_pretrained(out / "merged", safe_serialization=True)
    tok.save_pretrained(out / "merged")
    print(f"saved merged model to {out / 'merged'} in {(time.time()-t0)/60:.1f} min", flush=True)


if __name__ == "__main__":
    main()
