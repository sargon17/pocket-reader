#!/bin/bash
# Builds the Rust UI library (ui/, drawn with Rune) into build/ui/libpocket_reader_ui.a, which
# Package.swift links into the app when it is there. Skips cargo when nothing in ui/ changed.
#
# Needs rustup (the toolchain in ui/rust-toolchain.toml installs itself on first use). Without the
# library, `swift build` links a stub and the reader shows the AppKit page instead.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=build/ui/libpocket_reader_ui.a
if [ -f "$OUT" ] && [ -z "$(find ui/Cargo.toml ui/Cargo.lock ui/rust-toolchain.toml ui/src -newer "$OUT" 2>/dev/null | head -n 1)" ]; then
  echo "UI library up to date: $OUT"
  exit 0
fi
command -v cargo >/dev/null || { echo "error: cargo is missing: install Rust with rustup (https://rustup.rs)" >&2; exit 1; }
(cd ui && cargo rustc --lib --release --locked --target aarch64-apple-darwin --crate-type staticlib)
mkdir -p build/ui
cp ui/target/aarch64-apple-darwin/release/libpocket_reader_ui.a "$OUT"
# SwiftPM does not watch the library: a newer stub object makes it link the app again.
touch ui/c/stub.c
echo "Built $OUT ($(du -h "$OUT" | cut -f1))"
