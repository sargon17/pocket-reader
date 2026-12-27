#!/bin/bash
# Builds build/Pocket Reader.app (release config) and signs it.
#
# The bundle holds the C++/ONNX engine: its dylibs in Contents/Frameworks, the models and
# the michael voice in Contents/Resources/Engine. scripts/build-engine.sh builds the dylibs
# and scripts/export-models.sh makes the models. scripts/build-tinyasr.sh builds Word Reader timing.
# scripts/build-blue.sh builds the engine of the Blue voices; scripts/build-ui.sh builds the dylib that draws the
# library window (all skip when nothing changed). scripts/build-share.sh builds the extension
# that puts Pocket Reader in the Share menu, in Contents/PlugIns.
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

[ -f Resources/voices.json ] || { echo "error: Resources/voices.json is missing" >&2; exit 1; }
scripts/build-engine.sh
scripts/build-blue.sh
scripts/build-tinyasr.sh
scripts/build-ui.sh
scripts/build-share.sh
ENGINE_MODELS="$(scripts/export-models.sh | tee /dev/stderr | tail -n 1)"
# The manifest links build/ui only when it is there: evaluate it again rather than trust the cache.
swift build -c release --arch arm64 --manifest-cache none \
  -Xswiftc -I -Xswiftc "$PWD/build/timing/include" \
  -Xlinker "$PWD/build/timing/tinyasr/target/release/libtinyasr.a"
APP="build/Pocket Reader.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$(swift build -c release --arch arm64 --show-bin-path)/PocketReader" "$APP/Contents/MacOS/PocketReader"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Resources/MenuBar "$APP/Contents/Resources/"
cp Resources/voices.json "$APP/Contents/Resources/"
# Finds the article in a web page; the baked layers of a book that lies on the library's page.
cp -R Resources/Article Resources/Stage "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/PlugIns"
cp -R build/Share.appex "$APP/Contents/PlugIns/"

# Licence notices: ours, plus ONNX Runtime's own (MIT licence and its third-party notices).
LIC="$APP/Contents/Resources/Licenses"
mkdir -p "$LIC"
cp THIRD_PARTY_NOTICES.md "$LIC/"
cp build/engine/onnxruntime-LICENSE.txt "$LIC/onnxruntime-LICENSE.txt"
cp build/engine/onnxruntime-ThirdPartyNotices.txt "$LIC/onnxruntime-ThirdPartyNotices.txt"
cp third_party/PocketTTS.cpp/LICENSE "$LIC/PocketTTS.cpp-LICENSE.txt"
cp -R third_party/Blue/Licenses "$LIC/Blue"

cp build/timing/TinyASR-LICENSE.txt "$LIC/"
mkdir -p "$APP/Contents/Resources/TinyASR"
cp build/timing/models/{en-es-it-pt.tzf,vad.onnx} "$APP/Contents/Resources/TinyASR/"

# The window's and the engine's dylibs next to each other in Frameworks; the five models and michael in Resources/Engine.
cp build/ui/libpocket_reader_ui.dylib build/engine/libpocket_tts.dylib build/blue/libpocket_blue.dylib build/engine/libonnxruntime.1.23.2.dylib "$APP/Contents/Frameworks/"
ENGINE="$APP/Contents/Resources/Engine"
mkdir -p "$ENGINE/models" "$ENGINE/voices"
for f in flow_lm_main.onnx flow_lm_flow_int8.onnx mimi_decoder_int8.onnx text_conditioner.onnx tokenizer.model; do
  cp "$ENGINE_MODELS/$f" "$ENGINE/models/"
done
cp "$ENGINE_MODELS/voices/michael.kv" "$ENGINE/voices/"

PLIST="$APP/Contents/Info.plist"
# The extension carries the app's version, as the system asks.
for p in "$PLIST" "$APP/Contents/PlugIns/Share.appex/Contents/Info.plist"; do
  if [ -n "${VERSION:-}" ]; then /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$p"; fi
  if [ -n "${BUILD:-}" ]; then /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$p"; fi
done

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
# Inside-out: the dylibs and the extension (sandboxed, as every extension must be) first, then the app.
# Hardened runtime, no entitlements for the app: it loads the dylibs, which library validation allows because they carry the same signing identity.
# An ad-hoc signature has no identity, so the hardened runtime would refuse them and the app would not start.
HARDENED="--options runtime"
[ "$IDENTITY" = "-" ] && HARDENED=""
for d in "$APP/Contents/Frameworks/"*.dylib; do
  codesign --force $HARDENED $TIMESTAMP --sign "$IDENTITY" "$d"
done
codesign --force $HARDENED $TIMESTAMP --entitlements ShareExtension/Share.entitlements --sign "$IDENTITY" "$APP/Contents/PlugIns/Share.appex"
codesign --force $HARDENED $TIMESTAMP --sign "$IDENTITY" "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"
echo "Built $APP ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST") build $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST"), signed with: $IDENTITY)"
