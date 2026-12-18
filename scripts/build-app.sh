#!/bin/bash
# Builds build/Pocket Reader.app (release config) and signs it.
#
# Development (default): signs with the "Apple Development" identity, so the
# Accessibility grant survives rebuilds (an ad-hoc signature changes every build
# and macOS then forgets the grant).
#
# Distribution: DISTRIBUTION=1 signs with "Developer ID Application", hardened
# runtime and a secure timestamp, as notarization requires. scripts/release.sh
# sets this for you.
#
# Optional env: VERSION (CFBundleShortVersionString), BUILD (CFBundleVersion),
# SIGN_IDENTITY (overrides the identity lookup).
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

PLIST="$APP/Contents/Info.plist"
[ -n "${VERSION:-}" ] && /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
[ -n "${BUILD:-}" ] && /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$PLIST"

if [ "${DISTRIBUTION:-0}" = "1" ]; then
  KIND="Developer ID Application"
  TIMESTAMP="--timestamp"
else
  KIND="Apple Development"
  TIMESTAMP="--timestamp=none"
fi
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -p codesigning -v | awk -F'"' -v k="$KIND" '$2 ~ "^"k {print $2; exit}')}"
if [ -z "$IDENTITY" ]; then
  if [ "${DISTRIBUTION:-0}" = "1" ]; then echo "error: no \"$KIND\" identity in the keychain" >&2; exit 1; fi
  IDENTITY="-"; echo "No $KIND identity: ad-hoc signing (Accessibility grant resets each build)"
fi
codesign --force --options runtime $TIMESTAMP --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"
echo "Built $APP ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST") build $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST"), signed with: $IDENTITY)"
