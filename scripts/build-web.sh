#!/bin/bash
# Fills site/public/read/vendor (not in git) with what the web reader downloads: the converted models, ONNX Runtime
# and the app's article extractor. Run it before `wrangler dev` or `wrangler deploy` in site/.
#
#   scripts/build-web.sh [export folder]     # default: the folder scripts/export-models.sh fills
#
# Needs uv and npm.
set -euo pipefail
cd "$(dirname "$0")/.."
MODELS="$(cd "${1:-$HOME/Library/Caches/PocketReader-build/english_2026-10}" && pwd)"
OUT="site/public/read/vendor"
ORT=1.31.1

(cd "$MODELS" && shasum -a 256 -c - >/dev/null) < models/english_2026-10.sha256
rm -rf "$OUT"
mkdir -p "$OUT/ort" "$OUT/article"
uv run --quiet --no-project --python 3.12 --with onnx==1.24.0 --with onnxruntime==1.32.0 --with sentencepiece==0.2.1 --with "protobuf<7" \
  python tools/web_model.py "$MODELS" "$OUT/models"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
(cd "$TMP" && npm pack --silent "onnxruntime-web@$ORT" >/dev/null && tar xzf "onnxruntime-web-$ORT.tgz")
cp "$TMP"/package/dist/{ort.wasm.min.mjs,ort-wasm-simd-threaded.mjs,ort-wasm-simd-threaded.wasm} "$OUT/ort/"
cp Resources/Article/{ArticleExtract.js,ArticleReadability.js,ArticleReadabilityLicense.txt} "$OUT/article/"
du -sh "$OUT"
