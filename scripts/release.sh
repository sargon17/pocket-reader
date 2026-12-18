#!/bin/bash
# Builds a notarized, stapled DMG of Pocket Reader for GitHub Releases.
#
#   scripts/release.sh 0.2.0            # build, sign, DMG, notarize, staple
#   scripts/release.sh 0.2.0 --publish  # ...then create a draft GitHub release
#   scripts/release.sh 0.2.0 --skip-notarize   # local dry run, no Apple upload
#
# Needs: the "Developer ID Application" certificate in the keychain, and a
# notarytool keychain profile (default name: pocket-reader-notary, override with
# NOTARY_PROFILE). See docs/RELEASING.md for the one-time setup.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version> [--publish] [--skip-notarize]}"
shift
PUBLISH=0; NOTARIZE=1
for arg in "$@"; do
  case "$arg" in
    --publish) PUBLISH=1 ;;
    --skip-notarize) NOTARIZE=0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must look like 1.2.3" >&2; exit 2; }
PROFILE="${NOTARY_PROFILE:-pocket-reader-notary}"
BUILD="${BUILD:-$(git rev-list --count HEAD)}"

if [ "$PUBLISH" = 1 ] && [ -n "$(git status --porcelain)" ]; then
  echo "error: working tree is not clean; commit before publishing" >&2; exit 1
fi

# 1. Build and sign the app with Developer ID + hardened runtime.
VERSION="$VERSION" BUILD="$BUILD" DISTRIBUTION=1 scripts/build-app.sh
APP="build/Pocket Reader.app"
SIGNINFO="$(codesign -dvv "$APP" 2>&1)"
IDENTITY="$(awk -F= '/^Authority=Developer ID Application/ {print $2; exit}' <<<"$SIGNINFO")"
[ -n "$IDENTITY" ] || { echo "error: app is not signed with Developer ID" >&2; exit 1; }

# 2. Make the DMG: the app plus an /Applications link, compressed with lzfse.
DMG="build/PocketReader-$VERSION.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
if diskutil image create from --help >/dev/null 2>&1; then
  # macOS 27+: hdiutil create is deprecated and fails with "resource busy".
  diskutil image create from --format ULFO --volumeName "Pocket Reader $VERSION" "$STAGE" "$DMG"
else
  hdiutil create -volname "Pocket Reader $VERSION" -srcfolder "$STAGE" -fs HFS+ -format ULFO -ov "$DMG" >/dev/null
fi
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
codesign --verify --verbose=2 "$DMG"

# 3. Notarize and staple.
if [ "$NOTARIZE" = 1 ]; then
  xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait --output-format json | tee build/notarize.json
  STATUS="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open("build/notarize.json"))["status"])')"
  if [ "$STATUS" != "Accepted" ]; then
    ID="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open("build/notarize.json"))["id"])')"
    xcrun notarytool log "$ID" --keychain-profile "$PROFILE"
    echo "error: notarization status $STATUS" >&2; exit 1
  fi
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
else
  echo "Skipped notarization (--skip-notarize): this DMG will be blocked by Gatekeeper on other Macs."
fi

shasum -a 256 "$DMG" | tee "$DMG.sha256"
echo "Ready: $DMG"

# 4. Optional: draft GitHub release with the DMG and its checksum.
if [ "$PUBLISH" = 1 ]; then
  [ "$NOTARIZE" = 1 ] || { echo "error: refusing to publish a DMG that is not notarized" >&2; exit 1; }
  TAG="v$VERSION"
  git tag -a "$TAG" -m "Pocket Reader $VERSION"
  git push origin "$TAG"
  gh release create "$TAG" "$DMG" "$DMG.sha256" --draft --title "Pocket Reader $VERSION" --generate-notes
  echo "Draft release created for $TAG. Review it on GitHub, then publish."
fi
