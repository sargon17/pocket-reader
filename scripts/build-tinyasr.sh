#!/bin/bash
# Build the pinned TinyASR C API and extract only the default model and VAD.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/timing"
src="$out/tinyasr"
rev=39021c5372df3d311c9968583c60331e03ab097b
mkdir -p "$out/include"
if [[ ! -d "$src" ]]; then
    git init -q "$src"
    git -C "$src" remote add origin https://github.com/dkaraush/tinyasr
    git -C "$src" fetch --filter=blob:none --depth 1 origin "$rev"
    git -C "$src" sparse-checkout set src include
    git -C "$src" checkout --detach FETCH_HEAD
fi
test "$(git -C "$src" rev-parse HEAD)" = "$rev"
(cd "$src" && cargo build --release --features c-api --lib)
cp "$src/include/tinyasr.h" "$out/include/"
echo 'module CTinyASR { header "tinyasr.h" export * }' > "$out/include/module.modulemap"
mkdir -p "$out/models"
git -C "$src" show HEAD:models/en-es-it-pt.tzf.gz | gzip -dc > "$out/models/en-es-it-pt.tzf"
git -C "$src" show HEAD:models/silero_vad.onnx.gz | gzip -dc > "$out/models/vad.onnx"
cp "$src/LICENSE" "$out/TinyASR-LICENSE.txt"
