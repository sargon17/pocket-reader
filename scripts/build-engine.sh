#!/bin/bash
# Builds the C++/ONNX engine (third_party/PocketTTS.cpp, Release, arm64 only) into
#   build/engine/libpocket_tts.dylib
#   build/engine/libonnxruntime.1.23.2.dylib
#   build/engine/onnxruntime-LICENSE.txt, onnxruntime-ThirdPartyNotices.txt (shipped in the app)
# Skips the work when third_party/PocketTTS.cpp and this script did not change.
#
# Needs: Xcode command line tools and CMake (from PATH, or `uvx cmake` as a fallback).
# The first build downloads ONNX Runtime, SentencePiece and dr_libs as tarballs with a
# pinned SHA-256 (they are cached in build/engine-cmake/_deps).
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="third_party/PocketTTS.cpp"
OUT="build/engine"
CMAKE_DIR="build/engine-cmake"
ORT_DYLIB="libonnxruntime.1.23.2.dylib"
STAMP="$OUT/.inputs.sha256"

inputs_hash() { shasum -a 256 "$SRC"/* scripts/build-engine.sh | shasum -a 256 | cut -d' ' -f1; }
HASH="$(inputs_hash)"
if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$HASH" ] && [ -f "$OUT/libpocket_tts.dylib" ] && [ -f "$OUT/$ORT_DYLIB" ] \
   && [ -f "$OUT/onnxruntime-LICENSE.txt" ] && [ -f "$OUT/onnxruntime-ThirdPartyNotices.txt" ]; then
  echo "Engine is up to date ($OUT)"
  exit 0
fi

if command -v cmake >/dev/null 2>&1; then
  CMAKE=(cmake)
elif command -v uvx >/dev/null 2>&1; then
  CMAKE=(uvx --from cmake cmake)
else
  echo "error: CMake not found. Install it (brew install cmake) or uv (brew install uv)." >&2; exit 1
fi
GENERATOR=()
command -v ninja >/dev/null 2>&1 && GENERATOR=(-G Ninja)

"${CMAKE[@]}" -S "$SRC" -B "$CMAKE_DIR" ${GENERATOR[@]+"${GENERATOR[@]}"} \
  -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIB=ON \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DFETCHCONTENT_QUIET=ON
"${CMAKE[@]}" --build "$CMAKE_DIR" --target pocket-tts-lib -j "$(sysctl -n hw.ncpu)"

rm -rf "$OUT"; mkdir -p "$OUT"
cp "$CMAKE_DIR/libpocket_tts.dylib" "$OUT/"
# The ONNX Runtime archive is universal2 (75 MB); the arm64 slice is 35 MB.
lipo "$CMAKE_DIR/_deps/onnxruntime-src/lib/$ORT_DYLIB" -thin arm64 -output "$OUT/$ORT_DYLIB"
cp "$CMAKE_DIR/_deps/onnxruntime-src/LICENSE" "$OUT/onnxruntime-LICENSE.txt"
cp "$CMAKE_DIR/_deps/onnxruntime-src/ThirdPartyNotices.txt" "$OUT/onnxruntime-ThirdPartyNotices.txt"
for f in "$OUT"/*.dylib; do lipo -archs "$f" | grep -qx arm64 || { echo "error: $f is not arm64-only" >&2; exit 1; }; done
echo "$HASH" > "$STAMP"
echo "Built $OUT: $(du -sh "$OUT" | cut -f1)"
