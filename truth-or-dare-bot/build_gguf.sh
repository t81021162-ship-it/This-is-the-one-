#!/usr/bin/env bash
# Convert the merged HF model to GGUF and quantize it for phone-sized Ollama use.
#   usage: ./build_gguf.sh <merged_hf_dir> <llama.cpp dir> <out dir>
set -euo pipefail
MERGED="$1"; LLAMA="$2"; OUT="$3"
mkdir -p "$OUT"
python3 "$LLAMA/convert_hf_to_gguf.py" "$MERGED" --outfile "$OUT/truth-or-dare-chef-f16.gguf" --outtype f16
"$LLAMA/build/bin/llama-quantize" "$OUT/truth-or-dare-chef-f16.gguf" "$OUT/truth-or-dare-chef-q4_k_m.gguf" Q4_K_M
ls -lh "$OUT"
