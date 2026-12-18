# Releasing Pocket Reader

Pocket Reader ships as a free, notarized DMG on GitHub Releases. It is not on the
Mac App Store: the app reads other apps' selections through Accessibility, posts
a ⌘C key event and starts a local TTS process, which the App Store sandbox does
not allow.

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

## Before the first public release

- [ ] Remove the `uv` requirement. The Python engine installs `pocket-tts` with
      `uv` on first launch, and most users do not have `uv`. Either the C++/ONNX
      engine (spike in progress on `spike/cpp-engine`) or a bundled `uv` must fix this.
- [ ] Check the licences of the Pocket TTS weights and the voices for redistribution.
- [ ] Add auto-updates (Sparkle 2 with an appcast on GitHub Releases).
- [ ] Decide arm64-only vs universal. Today the build is arm64-only (Apple
      Silicon), and `LSMinimumSystemVersion` is 14.0.
