#!/bin/bash
# Builds the engine of the Blue voices (third_party/Blue, arm64 only) into build/blue/libpocket_blue.dylib.
# It is Blue.cpp, which runs the models on the ONNX Runtime of build/engine, and polyg2p (Rust), which turns
# English text into sounds. Skips the work when nothing changed. The voices are not here: the app downloads them.
#
# Needs: Xcode command line tools and Rust (https://rustup.rs). Run scripts/build-engine.sh first.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
export PATH="$PATH:$HOME/.cargo/bin"

SRC="third_party/Blue"
OUT="build/blue"
ORT="build/engine/libonnxruntime.1.23.2.dylib"
HEADERS="build/engine-cmake/_deps/onnxruntime-src/include"
STAMP="$OUT/.inputs.sha256"
HASH="$(cat "$SRC"/Blue.* "$SRC/blue.rs" scripts/build-blue.sh "$ORT" | shasum -a 256 | cut -d' ' -f1)"
if [ -f "$OUT/libpocket_blue.dylib" ] && [ "$(cat "$STAMP" 2>/dev/null)" = "$HASH" ]; then
  echo "Blue is up to date ($OUT)"
  exit 0
fi
command -v cargo >/dev/null || { echo "error: Rust is missing: install it from https://rustup.rs" >&2; exit 1; }

export MACOSX_DEPLOYMENT_TARGET=14.4
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
curl -fsSL https://files.pythonhosted.org/packages/d6/d2/2cccb816329fa7b9a12ad9b21903f3e5c5196421d6f41d85e11ece911b0a/polyg2p-0.1.0.tar.gz -o "$TMP/poly.tar.gz"
echo "ff0e775e47548272b2ee62d4c79632fe0afbc8d6eddc63578d4b3c5085e65aad  $TMP/poly.tar.gz" | shasum -a 256 -c - >/dev/null
tar xf "$TMP/poly.tar.gz" -C "$TMP"
cd "$TMP/polyg2p-0.1.0"
# The app reads English only. With the language fixed where words are read, the linker drops the other languages.
sed -i.orig -E 's/^    fn (phonemize_plain|push_word)\(.*\{$/&\
        let lang = Lang::En;/' src/lib.rs
[ "$(grep -c '^        let lang = Lang::En;$' src/lib.rs)" = 2 ]
cat "$ROOT/$SRC/blue.rs" >> src/lib.rs
printf '\n[lib]\ncrate-type = ["staticlib"]\n' >> Cargo.toml
CARGO_PROFILE_RELEASE_OPT_LEVEL=s cargo build --quiet --locked --release --lib --target aarch64-apple-darwin
cd "$ROOT"

rm -rf "$OUT"; mkdir -p "$OUT"
# @loader_path: the app has the ONNX Runtime next to this library.
clang++ -std=c++17 -O2 -arch arm64 -dynamiclib -I "$HEADERS" "$SRC/Blue.cpp" \
  "$TMP/polyg2p-0.1.0/target/aarch64-apple-darwin/release/libpolyg2p.a" "$ORT" \
  -Wl,-exported_symbol,_blue_prepare -Wl,-exported_symbol,_blue_tokens -Wl,-exported_symbol,_blue_render \
  -Wl,-dead_strip -Wl,-x -Wl,-rpath,@loader_path -install_name @rpath/libpocket_blue.dylib -o "$OUT/libpocket_blue.dylib"
[ "$(vtool -show-build "$OUT/libpocket_blue.dylib" | awk '/minos/ {print $2}')" = 14.4 ] || { echo "error: not built for macOS 14.4" >&2; exit 1; }
echo "$HASH" > "$STAMP"
echo "Built $OUT ($(du -h "$OUT/libpocket_blue.dylib" | cut -f1 | tr -d ' '))"
