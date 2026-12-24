# Releasing Pocket Reader

Pocket Reader ships as a free, notarized DMG on GitHub Releases. It is not on the
Mac App Store: the app reads other apps' selections through Accessibility, posts
a ⌘C key event, which the App Store sandbox does not allow.

## One-time setup

1. **Developer ID certificate.** The "Developer ID Application" certificate for
   team `9G3JW3N8UH` must be in the login keychain. Check with:

   ```bash
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```

2. **Notary credentials.** Store them once in the keychain as the profile
   `pocket-reader-notary`. Use either an App Store Connect API key (preferred):

   ```bash
   xcrun notarytool store-credentials pocket-reader-notary \
     --key /path/to/AuthKey_XXXXXXXXXX.p8 --key-id XXXXXXXXXX --issuer <issuer-uuid>
   ```

   or an Apple ID with an app-specific password from https://account.apple.com:

   ```bash
   xcrun notarytool store-credentials pocket-reader-notary \
     --apple-id <apple-id> --team-id 9G3JW3N8UH
   ```

   Check it with `xcrun notarytool history --keychain-profile pocket-reader-notary`.

## Build the engine and the models

The app speaks with the C++/ONNX engine inside the app bundle (no Python, no `uv` for users).
Four build steps feed `scripts/build-app.sh`; it runs them for you, and each skips when nothing changed.

1. **Engine**, `scripts/build-engine.sh`: builds `third_party/PocketTTS.cpp` (Release, arm64) into
   `build/engine/libpocket_tts.dylib` and `libonnxruntime.1.23.2.dylib`. It needs Xcode's command line tools and
   CMake (from `PATH`, or `uvx cmake` as a fallback). It downloads ONNX Runtime, SentencePiece and dr_libs as
   tarballs with pinned SHA-256 sums. A cold build takes about 20 s; with no change it takes under 1 s.
2. **Models**, `scripts/export-models.sh`: needs `uv` once. It makes its own venv (pocket-tts 4.0.1, CPU torch)
   in `~/Library/Caches/PocketReader-build/` and runs `tools/export_onnx.py` from the ungated Kyutai weights. The
   export goes to `~/Library/Caches/PocketReader-build/english_2026-10/`: five model files and `voices/michael.kv`.
   `models/english_2026-10.sha256` pins them. A different checksum fails the script. The first export takes about
   1 minute. Run it once per machine. `scripts/export-models.sh <voice-id>...` also exports other voices.
   Models are not in git.
3. **Word aligner**, `scripts/build-aligner.sh`: builds audio.cpp (pinned commit, only the MMS forced aligner) into
   `build/aligner/libaudiocpp.dylib`. A cold build fetches the source with git and takes about 80 s. Its model is not
   part of the app: Word Reader downloads it.
4. **Blue voices**, `scripts/build-blue.sh`: builds `third_party/Blue` and polyg2p (Rust, pinned SHA-256) into
   `build/blue/libpocket_blue.dylib`. It needs Rust ([rustup](https://rustup.rs)). The voices are not part of the app: it
   downloads them from the release `voice-blue-v3-en_2026-12`.
5. **Library window**, `scripts/build-ui.sh`: builds `ui/` into `build/ui/libpocket_reader_ui.dylib` with Blood, in the
   version `ui/package.blood` pins. It takes about 10 s.

The bundle then holds the dylibs in `Contents/Frameworks` and the models and michael in
`Contents/Resources/Engine`. Everything is signed inside-out (dylibs, then the app) with the hardened runtime and no
entitlements. The app is about 375 MB and the DMG about 178 MB.

## Release

```bash
scripts/release.sh 0.2.0 --skip-notarize   # local dry run: build, sign, DMG
scripts/release.sh 0.2.0                   # + notarize, staple, Gatekeeper check
scripts/release.sh 0.2.0 --publish         # + tag v0.2.0, push it, draft GitHub release
```

The script:

1. Builds the app with `scripts/build-app.sh` in distribution mode: Developer ID,
   hardened runtime, secure timestamp. `CFBundleShortVersionString` is the version
   you pass. `CFBundleVersion` is the commit count, or `BUILD=<n>` to override.
2. Makes `build/PocketReader-<version>.dmg` (the app plus an Applications link,
   lzfse-compressed) and signs it. On macOS 27 it uses `diskutil image create`,
   because `hdiutil create` is deprecated there and fails with "resource busy".
3. Submits the DMG to the notary service, waits, prints the log if Apple
   rejects it, then staples the ticket and runs `spctl --assess`.
4. Writes `PocketReader-<version>.dmg.sha256`.
5. With `--publish`: requires a clean tree, tags `v<version>`, pushes the tag
   and creates a **draft** release with the DMG and checksum. Review the
   notes on GitHub, then publish by hand.

## Downloadable voices

The app ships michael only. The other voices download on first use from the GitHub release tag
`voices-english_2026-10`. Uploading them is a separate, manual step. It is not part of `scripts/release.sh`.
Make the voice files with `scripts/export-models.sh <voice-id>...`, then upload them to the tag's release
(`gh release create voices-english_2026-10 <files>` the first time, `gh release upload` later). Their SHA-256 sums
must match `Resources/voices.json`.

## Before the first public release

- [x] ~~Remove the `uv` requirement.~~ Done: the C++/ONNX engine runs in the app.
- [ ] Upload the downloadable voices to the `voices-english_2026-10` release (see above).
- [x] ~~Check the licences of the Pocket TTS weights and the voices.~~ Done: `docs/voices.md`, `THIRD_PARTY_NOTICES.md`
      (CC BY-NC voices cosette and jean are excluded).
- [ ] Add auto-updates (Sparkle 2 with an appcast on GitHub Releases).
- [x] ~~Decide arm64-only vs universal.~~ arm64-only (Apple Silicon), `LSMinimumSystemVersion` 14.4 (the oldest macOS Blood builds for).
