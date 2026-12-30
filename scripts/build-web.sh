#!/bin/bash
# Fills site/public/read/vendor (not in git) with what the web reader downloads: the converted models, ONNX Runtime
# and the app's article extractor. Run it before `wrangler dev` or `wrangler deploy` in site/.
#
#   scripts/build-web.sh [export folder]     # default: the folder scripts/export-models.sh fills
#
# Needs uv and npm. The first time it also downloads the original model, for the weights the graphics chip reads.
set -euo pipefail
cd "$(dirname "$0")/.."
MODELS="$(cd "${1:-$HOME/Library/Caches/PocketReader-build/english_2026-10}" && pwd)"
OUT="site/public/read/vendor"
ORT=1.31.1

CACHE="$HOME/Library/Caches/PocketReader-build"
WEIGHTS="$CACHE/voice-$(shasum -a 256 tools/voice_weights.py | cut -c1-12).bin" # again when the tool changes

(cd "$MODELS" && shasum -a 256 -c - >/dev/null) < models/english_2026-10.sha256
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
if [ ! -f "$WEIGHTS" ]; then
  uv venv --quiet --python 3.12 "$TMP/venv"
  uv pip install --quiet --python "$TMP/venv/bin/python" --torch-backend cpu "pocket-tts==4.0.1" "tokenizers<1" "torch==2.16.0"
  "$TMP/venv/bin/python" -W ignore tools/voice_weights.py michael "$WEIGHTS.new"
  mv "$WEIGHTS.new" "$WEIGHTS"
fi
rm -rf "$OUT"
mkdir -p "$OUT/ort" "$OUT/article"
uv run --quiet --no-project --python 3.12 --with onnx==1.24.0 --with onnxruntime==1.32.0 --with sentencepiece==0.2.1 --with "protobuf<7" \
  python tools/web_model.py "$MODELS" "$WEIGHTS" "$OUT/models"

(cd "$TMP" && npm pack --silent "onnxruntime-web@$ORT" >/dev/null && tar xzf "onnxruntime-web-$ORT.tgz")
cp "$TMP"/package/dist/{ort.wasm.min.mjs,ort-wasm-simd-threaded.mjs,ort-wasm-simd-threaded.wasm} "$OUT/ort/"
cp Resources/Article/{ArticleExtract.js,ArticleReadability.js,ArticleReadabilityLicense.txt} "$OUT/article/"
du -sh "$OUT"
