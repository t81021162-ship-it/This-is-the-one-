#!/usr/bin/env python3
"""Evaluate a trained model on held-out episodes.

For every bot turn in a test episode we feed the *gold* history, let the model
answer greedily, and check:
  * reply type: SCORE / TRUTH / DARE / greeting / help
  * for SCORE replies: exact score and within +-1
  * every SCORE reply ends with the "Truth or Dare?" prompt
"""
import argparse
import json
import pathlib
import re
import time

import torch
from transformers import AutoModelForCausalLM, AutoTokenizer

HERE = pathlib.Path(__file__).resolve().parent
SCORE_RE = re.compile(r"SCORE: (\d+)/10")


def kind(text):
    if text.startswith("SCORE:"):
        return "score"
    if text.startswith("TRUTH:"):
        return "truth"
    if text.startswith("DARE:"):
        return "dare"
    if text.startswith("Pick Truth"):
        return "help"
    if text.startswith("Welcome"):
        return "start"
    return "other"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--episodes", type=int, default=40)
    ap.add_argument("--max_new", type=int, default=80)
    args = ap.parse_args()

    torch.set_num_threads(4)
    tok = AutoTokenizer.from_pretrained(args.model)
    model = AutoModelForCausalLM.from_pretrained(args.model, dtype=torch.float32).eval()

    rows = [json.loads(l) for l in open(HERE / "data" / "test.jsonl", encoding="utf-8")][: args.episodes]
    total = kind_ok = score_n = score_exact = score_pm1 = fmt_ok = score_total = 0
    per_kind = {}
    bad = []
    t0 = time.time()
    for r in rows:
        msgs = r["messages"]
        for i in range(2, len(msgs)):
            if msgs[i]["role"] != "assistant":
                continue
            gold = msgs[i]["content"]
            prompt = tok.apply_chat_template(msgs[:i], tokenize=False, add_generation_prompt=True)
            ids = tok(prompt, return_tensors="pt", add_special_tokens=False)
            with torch.no_grad():
                out = model.generate(**ids, max_new_tokens=args.max_new, do_sample=False,
                                     pad_token_id=tok.pad_token_id, eos_token_id=tok.convert_tokens_to_ids("<|im_end|>"))
            pred = tok.decode(out[0, ids["input_ids"].shape[1]:], skip_special_tokens=True).strip()
            total += 1
            k_gold, k_pred = kind(gold), kind(pred)
            per_kind.setdefault(k_gold, [0, 0])
            per_kind[k_gold][1] += 1
            if k_gold == k_pred:
                kind_ok += 1
                per_kind[k_gold][0] += 1
            if k_gold == "score":
                score_total += 1
                if pred.endswith("Truth or Dare?"):
                    fmt_ok += 1
                gm, pm = SCORE_RE.search(gold), SCORE_RE.search(pred)
                if gm and pm:
                    score_n += 1
                    g, p = int(gm.group(1)), int(pm.group(1))
                    score_exact += g == p
                    score_pm1 += abs(g - p) <= 1
                if not (gm and pm and int(gm.group(1)) == int(pm.group(1))):
                    bad.append((msgs[i - 1]["content"], gold, pred))
    dt = time.time() - t0
    print(f"turns={total} in {dt/60:.1f} min")
    print(f"reply-type accuracy: {kind_ok/total:.1%}")
    for k, (ok, n) in sorted(per_kind.items()):
        print(f"  {k:6s} {ok}/{n}")
    if score_total:
        print(f"score replies ending with 'Truth or Dare?': {fmt_ok}/{score_total}")
    if score_n:
        print(f"score exact match: {score_exact}/{score_n} = {score_exact/score_n:.1%}")
        print(f"score within +-1: {score_pm1}/{score_n} = {score_pm1/score_n:.1%}")
    print("\nsample misses (player text | gold | predicted):")
    for u, g, p in bad[:6]:
        print(f"- {u!r}\n  gold: {g!r}\n  pred: {p!r}")


if __name__ == "__main__":
    main()
