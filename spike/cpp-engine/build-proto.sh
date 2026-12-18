#!/bin/bash
# Builds PocketTTSProto.app: the Swift FFI prototype, the two dylibs in
# Contents/Frameworks and the models in Contents/Resources/models, then signs
# it with the hardened runtime the same way a notarized release would be signed.
#
#   build-proto.sh <PocketTTS.cpp build dir> <models dir> <voices dir> <out dir> [signing identity]
#
# Without an identity it signs ad hoc ("-"). It does not notarize.
set -euo pipefail
CPP=$1; MODELS=$2; VOICES=$3; OUT=$4; ID=${5:--}
HERE=$(cd "$(dirname "$0")" && pwd)
APP=$OUT/PocketTTSProto.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources/models"

swiftc -O -target arm64-apple-macos14 -o "$APP/Contents/MacOS/PocketTTSProto" "$HERE/Prototype/main.swift"

# arm64 slice only: the universal ORT dylib is 75 MB, the arm64 slice 35 MB.
lipo "$CPP/libonnxruntime.dylib" -thin arm64 -output "$APP/Contents/Frameworks/libonnxruntime.1.23.2.dylib"
cp "$CPP/libpocket_tts.dylib" "$APP/Contents/Frameworks/"

# english_2026-10, "mixed" precision: FP32 flow_lm_main (INT8 drops words), INT8 flow + decoder.
# No Mimi encoder: the voice is a precomputed state (voices/michael.kv), read-only.
for f in flow_lm_main.onnx flow_lm_flow_int8.onnx mimi_decoder_int8.onnx text_conditioner.onnx tokenizer.model; do
  cp -L "$MODELS/$f" "$APP/Contents/Resources/models/"
done
mkdir -p "$APP/Contents/Resources/voices"
cp -L "$VOICES/michael.kv" "$APP/Contents/Resources/voices/"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.spike.PocketTTSProto</string>
  <key>CFBundleName</key><string>PocketTTSProto</string>
  <key>CFBundleExecutable</key><string>PocketTTSProto</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
EOF

# Sign inside-out: dylibs first, then the bundle. Hardened runtime, no entitlements:
# ONNX Runtime's CPU provider needs no JIT or unsigned-memory exceptions.
for d in "$APP/Contents/Frameworks/"*.dylib; do
  codesign --force --options runtime --timestamp=none --sign "$ID" "$d"
done
codesign --force --options runtime --timestamp=none --sign "$ID" "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"
du -sh "$APP"
