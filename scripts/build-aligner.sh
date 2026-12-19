#!/bin/bash
# Builds the word aligner library (audio.cpp, Apache-2.0, Metal + CPU, arm64 only) into
#   build/aligner/libaudiocpp.dylib
#   build/aligner/audio.cpp-LICENSE.txt and the licences of what it links (shipped in the app)
# Skips the work when this script did not change.
#
# Only the MMS forced aligner is compiled in. The release binaries of audio.cpp are not used:
# they also link eSpeak-ng, which is GPL-3.0.
#
# Needs: git, Xcode command line tools and CMake (from PATH, or `uvx cmake` as a fallback).
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="https://github.com/pingdotgg/audio.cpp"
COMMIT="ae2820b0f5cd2e3b78c617d950c0286bb2a79522" # t3-2026.11.30
OUT="build/aligner"
SRC="build/aligner-src"
CMAKE_DIR="build/aligner-cmake"
STAMP="$OUT/.inputs.sha256"

HASH="$(shasum -a 256 scripts/build-aligner.sh | cut -d' ' -f1)"
if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$HASH" ] && [ -f "$OUT/libaudiocpp.dylib" ]; then
  echo "Aligner is up to date ($OUT)"
  exit 0
fi

if command -v cmake >/dev/null 2>&1; then
  CMAKE=(cmake)
elif command -v uvx >/dev/null 2>&1; then
  CMAKE=(uvx --from cmake cmake)
else
  echo "error: CMake not found. Install it (brew install cmake) or uv (brew install uv)." >&2; exit 1
fi

# The commit id pins the source: git checks the content against it.
if [ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null || true)" != "$COMMIT" ]; then
  rm -rf "$SRC"; mkdir -p "$SRC"
  git -C "$SRC" init -q
  git -C "$SRC" fetch -q --depth 1 "$REPO" "$COMMIT"
  git -C "$SRC" -c advice.detachedHead=false checkout -q FETCH_HEAD
fi

"${CMAKE[@]}" -S "$SRC" -B "$CMAKE_DIR" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DAUDIOCPP_BUILD_C_API=ON -DAUDIOCPP_DEPLOYMENT_BUILD=ON -DAUDIOCPP_STATIC_ESPEAK=OFF \
  -DAUDIOCPP_MODEL_SET=custom -DAUDIOCPP_MODELS=mms_forced_aligner \
  -DENGINE_ENABLE_METAL=ON -DENGINE_ENABLE_OPENMP=OFF -DENGINE_ENABLE_NATIVE_CPU=OFF -DENGINE_ENABLE_ANE=OFF
"${CMAKE[@]}" --build "$CMAKE_DIR" --target audiocpp -j "$(sysctl -n hw.ncpu)"

rm -rf "$OUT"; mkdir -p "$OUT"
cp "$CMAKE_DIR/bin/libaudiocpp.0.1.0.dylib" "$OUT/libaudiocpp.dylib"
strip -x "$OUT/libaudiocpp.dylib"
lipo -archs "$OUT/libaudiocpp.dylib" | grep -qx arm64 || { echo "error: the library is not arm64-only" >&2; exit 1; }
cp "$SRC/LICENSE" "$OUT/audio.cpp-LICENSE.txt"
for part in ggml sentencepiece utf8proc lz4 cJSON libyaml llama_tokenizer; do
  for f in "$SRC/external/$part"/LICENSE* "$SRC/external/$part"/License*; do
    [ -f "$f" ] && { printf '===== %s =====\n\n' "$part"; cat "$f"; printf '\n\n'; break; }
  done
done > "$OUT/audio.cpp-ThirdPartyNotices.txt"
echo "$HASH" > "$STAMP"
echo "Built $OUT: $(du -sh "$OUT" | cut -f1)"
