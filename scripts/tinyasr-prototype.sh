#!/bin/bash
# Local experiment only. Never linked by build-app.sh or release.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
base="${1:-build/Pocket Reader.app}/Contents"
test -f "$base/Frameworks/libaudiocpp.dylib" || { echo "Pass a built Pocket Reader.app path"; exit 1; }
out="$PWD/build/timing"
src="$out/tinyasr"
rev=39021c5372df3d311c9968583c60331e03ab097b
mkdir -p "$out/include"
if [[ ! -d "$src" ]]; then
    git init -q "$src"
    git -C "$src" remote add origin https://github.com/dkaraush/tinyasr
    git -C "$src" fetch --filter=blob:none --depth 1 origin "$rev"
    git -C "$src" sparse-checkout set src include
    git -C "$src" checkout --detach FETCH_HEAD
fi
test "$(git -C "$src" rev-parse HEAD)" = "$rev"
(cd "$src" && cargo build --release --features c-api --lib)
cp "$src/include/tinyasr.h" "$out/include/"
echo 'module CTinyASR { header "tinyasr.h" export * }' > "$out/include/module.modulemap"
flags=(--scratch-path "$out/swift" -c release -Xswiftc -DTINYASR_PROTOTYPE -Xswiftc -I -Xswiftc "$out/include" -Xlinker "$src/target/release/libtinyasr.a")
swift build "${flags[@]}"
app="$out/Word Reader Timing.app"
dest="$app/Contents"
mkdir -p "$dest/MacOS" "$dest/Frameworks" "$dest/Resources/TinyASR"
cp "$(swift build "${flags[@]}" --show-bin-path)/PocketReader" "$dest/MacOS/"
cp "$base/Frameworks/"*.dylib "$dest/Frameworks/"
cp -R "$base/Resources/Engine" "$base/Resources/Licenses" "$dest/Resources/"
cp Resources/{voices.json,AppIcon.icns} "$dest/Resources/"
cp "$src/LICENSE" "$dest/Resources/TinyASR/"
git -C "$src" show HEAD:models/en-ru-uk.tzf.gz | gzip -dc > "$dest/Resources/TinyASR/en.tzf"
git -C "$src" show HEAD:models/silero_vad.onnx.gz | gzip -dc > "$dest/Resources/TinyASR/vad.onnx"
plist="$dest/Info.plist"
cp Resources/Info.plist "$plist"
for key in LSUIElement CFBundleDocumentTypes CFBundleURLTypes; do plutil -remove "$key" "$plist"; done
plutil -replace CFBundleIdentifier -string dev.pocketreader.TimingPrototype "$plist"
for key in CFBundleName CFBundleDisplayName; do plutil -replace "$key" -string "Word Reader Timing" "$plist"; done
codesign --force --sign - "$app"
echo "$app"
