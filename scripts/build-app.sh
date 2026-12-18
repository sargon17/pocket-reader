#!/bin/bash
# Builds build/Pocket Reader.app (release) and signs it.
# A stable signing identity keeps the Accessibility grant across rebuilds;
# an ad-hoc signature changes every build and macOS then forgets the grant.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --arch arm64
APP="build/Pocket Reader.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --arch arm64 --show-bin-path)/PocketReader" "$APP/Contents/MacOS/PocketReader"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Resources/MenuBar "$APP/Contents/Resources/"
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -p codesigning -v | awk -F'"' '/Apple Development/ {print $2; exit}')}"
if [ -z "$IDENTITY" ]; then IDENTITY="-"; echo "No Apple Development identity: ad-hoc signing (Accessibility grant resets each build)"; fi
codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP"
echo "Built $APP (signed with: $IDENTITY)"
