#!/bin/bash
# Builds the Share extension ("Pocket Reader" in the Share menu of Safari and other apps) into
# build/Share.appex, unsigned: scripts/build-app.sh puts it in the app and signs it.
# SwiftPM can't make an app extension, so this calls the compiler: the entry point of an
# extension is Foundation's NSExtensionMain, not a main of ours.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=build/Share.appex
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS"
swiftc -O -parse-as-library -application-extension -module-name Share -target arm64-apple-macos14.4 \
  -framework AppKit -Xlinker -e -Xlinker _NSExtensionMain \
  ShareExtension/ShareViewController.swift -o "$OUT/Contents/MacOS/Share"
cp ShareExtension/Info.plist "$OUT/Contents/Info.plist"
echo "Built $OUT"
