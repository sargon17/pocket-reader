#!/bin/bash
# Builds the library window (ui/, written in Blood) into build/ui/libpocket_reader_ui.dylib, which
# Package.swift links into the app when it is there and build-app.sh puts in the bundle. Skips the
# build when nothing in ui/ changed.
#
# Needs Blood (https://blood-lang.org); it fetches the version ui/package.blood pins by itself.
# Without the library, `swift build` links a stub and the library window can't open.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PATH:$HOME/.blood/bin"

OUT=build/ui/libpocket_reader_ui.dylib
if [ -f "$OUT" ] && [ -z "$(find ui/package.blood ui/package.lock ui/src ui/native scripts/build-ui.sh -newer "$OUT" 2>/dev/null | head -n 1)" ]; then
  echo "UI library up to date: $OUT"
  exit 0
fi
command -v blood >/dev/null || { echo "error: blood is missing: install it from https://blood-lang.org" >&2; exit 1; }
mkdir -p build/ui
# 14.4 is the oldest macOS Blood builds for; Resources/Info.plist and Package.swift say the same.
(cd ui && blood pkg fetch >/dev/null && MACOSX_DEPLOYMENT_TARGET=14.4 blood build pr --release --emit cdylib -o "../$OUT")
[ "$(vtool -show-build "$OUT" | awk '/minos/ {print $2}')" = 14.4 ] || { echo "error: $OUT is not built for macOS 14.4" >&2; exit 1; }
# SwiftPM does not watch the library: a newer stub object makes it link the app again.
touch ui/c/stub.c
echo "Built $OUT ($(du -h "$OUT" | cut -f1 | tr -d ' '))"
