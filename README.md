<img src="assets/icon.svg" width="64" height="64" alt="">

# Pocket Reader

A macOS menu-bar app. Select text in any app, press **⌥Esc**, and it is read aloud, on your Mac, by Kyutai
[Pocket TTS](https://github.com/kyutai-labs/pocket-tts) running as a C++/ONNX engine inside the app. Press ⌥Esc again to stop.
Speed goes from 1.0× to 2.0× and the pitch stays the same.

![Menu](docs/images/panel-reading-dark.png)

## Build

The app runs on macOS 26 or later. Building it needs macOS 26+, Apple Silicon, Xcode command-line tools, CMake,
Blood ([install](https://blood-lang.org)) and Rust ([rustup](https://rustup.rs), for the Blue voices). The speech engine
([PocketTTS.cpp](https://github.com/VolgaGerm/PocketTTS.cpp), ONNX Runtime) is built from `third_party/` and
ships inside the app, so there is no Python, uv or server to install.

```bash
scripts/export-models.sh        # once: exports the ONNX models into ~/Library/Caches/PocketReader-build
scripts/build-app.sh            # builds the engine and "build/Pocket Reader.app", signed
open "build/Pocket Reader.app"  # or copy it to /Applications first
```

`swift build` and `swift test` work without the engine; the app then shows an engine error in the menu.

The library window is written in [Blood](https://blood-lang.org) (`ui/`), behind the C interface in
`ui/c/include/pocket_reader_ui.h`. `scripts/build-ui.sh` (run by `build-app.sh`, skips work when `ui/` did not
change) builds it into `build/ui/libpocket_reader_ui.dylib`, and `Package.swift` links it when it is there. Without
it, `swift build` and `swift test` link a stub (`ui/c/stub.c`) and the library window can't open. SwiftPM caches the
manifest's choice, so after `build/ui` appears or goes away, build with `swift build --manifest-cache none`
(`build-app.sh` does). [ui/README.md](ui/README.md) has its tests and how to render it to PNG.
To build a signed, notarized DMG for GitHub Releases, see [docs/RELEASING.md](docs/RELEASING.md).

## Library

**⋯ › Open Library…** in the menu (or opening the app again from Finder or the Dock) shows a window with your texts.
Paste a text (**⌘V**), open a PDF, EPUB, text or Markdown file (**⌘O**, drop it on the window, or **Open With**),
and the app keeps the word where you stopped in each one. Opening the same file again keeps the place. Scanned
PDFs and copy-protected or locked files do not open, and the app says why.

The window has the features of the iPhone app:

- **Books, Articles and Stats.** Books shows the one you are reading and the rest on a shelf. Articles shows saved web
  pages as posters, with filters. Stats shows the minutes and pages of each day, days in a row, a history by week,
  month and year, and the totals.
- **Web articles.** Paste an `https` link (**⌘V**), or choose **Pocket Reader** in the Share menu of Safari and other
  apps (switch it on once in System Settings › General › Login Items & Extensions). The app keeps the text and its
  pictures, so it opens without a connection. An article that fails stays in the list with **Retry**.
- **The page keeps the text's form:** headings, lists, quotes, code, bold and italic, and pictures, also from a PDF.
  A click on a note's number shows the note; a click on a picture shows it large.
- **The reading panel** (the **Aa** button) comes up over the foot of the page, as on the iPhone: **Show**, **Voice**,
  **Speed** and **Text** (typeface, size, line spacing and margins), and the page colour (Auto, Light, Paper, Dark). The
  page above it changes at once. Esc goes back, then closes it; a click on the page closes it too.

- **Sync, if you want it.** The button at the right of the library's header signs in with Apple, on Apple's web page, and
  then this Mac and your iPhone have the same books, places and reading stats. Signed out, the app makes no sync request
  and writes no sync file. The books go to Pocket Reader's server, which can read them. The rules are in `docs/Sync.md`
  of the iPhone app's repository; the client is in `Sources/PocketReader/Sync/`. Without `SyncServer` in
  `Resources/Info.plist` there is no button.

A book saved by an older version stays plain text until you open its file again.

More about the reader:

- **Three views** (⌘1, ⌘2, ⌘3): a page that scrolls up with the voice, with the word being read in the accent
  colour; one word at a time; or the cover. A click on a word reads from there.
- **Voice on or off** (M). Without the voice the words move at a pace you choose, in words a minute.
- **Contents** (⌘T): chapters from the EPUB contents, the PDF outline or Markdown headings, the page you are on, the
  pages read today and the pages an hour. A page is a real PDF page, or 1,500 characters elsewhere.
- **Keys:** Space plays and pauses, ← and → go a sentence back and forward, ⌘[ and ⌘] a chapter, ⌘+ and ⌘− change
  the text size. The media keys and Now Playing work too.
- The speed and the voice are the ones of the menu bar. **Mac Voice**, under **Voice › Pocket** in the
  reading panel, reads with the system voice; the app also falls back to it when Pocket TTS fails. **Credits** there lists the makers of the voices.

A link opens from other apps and scripts too: `open "pocketreader://article?url=https%3A%2F%2Fexample.com%2Fpost"`.

The texts are in `~/Library/Application Support/PocketReader/Library`, in the same format as the iPhone app.
`ReaderCore/` is the text, EPUB, PDF, Markdown, chapter, page and word-timing code shared with the iPhone app
(`swift test --package-path ReaderCore`).

## Voices

**Michael** is bundled. The other voices download on first use (about 3 MB each): pick one in the menu
(**⋯ › Voice**), and the app downloads it, checks its size and SHA-256, and keeps it in
`~/Library/Application Support/PocketReader/voices`. Until it has arrived, reading uses Michael.
**⋯ › Remove Downloaded Voice** deletes one again. The list comes from `Resources/voices.json`.
Voices download from the release `voices-english_2026-10` of this repository; to use another server:

```bash
defaults write dev.pocketreader.PocketReader voiceBaseURL -string "https://example.com/voices/"
```

**Blue** is a second set of 15 English AI voices, the same as in the iPhone app. They come in one download of 86 MB, kept in
`~/Library/Application Support/PocketReader/blue`. The first time you pick one, the app shows the use rules of their licence
(OpenRAIL-M) and downloads nothing before you agree. Say it is AI when you share their speech.

## Word Reader

**⋯ › Word Reader** shows the words one at a time in a floating panel, in step with the voice. One letter of each
word stays in the same place, so the eyes do not move. Drag the panel anywhere; it remembers the place and never takes
the keyboard focus. Its buttons go back one sentence, pause and stop.

Pocket and Blue voices use pauses in the audio to estimate word times immediately. Apple SpeechAnalyzer
refines them on device using the English (US) speech asset. The system may download it on first use.
If it is unavailable, playback continues with pause estimates. The original text stays on screen.

## Permissions

- **Accessibility** (System Settings › Privacy & Security › Accessibility): needed to read the selection and to send ⌘C.
  The app asks on first launch; the menu shows the state and has a **Grant…** button.
- The shortcut itself (Carbon `RegisterEventHotKey`) needs no permission.
- `build-app.sh` signs with your *Apple Development* identity when one exists. Then the Accessibility grant
  survives rebuilds. With ad-hoc signing macOS forgets the grant after each build.

## Use

| Action | How |
| --- | --- |
| Read selection / stop | ⌥Esc, or **Read selection** in the menu |
| Pause / resume | menu |
| Speed | slider or 1×–2× buttons; remembered |
| Voice | **⋯ › Voice** (michael by default; others download on first use) |
| Engine | the panel shows "Loading engine…" at launch, and **Retry** if it fails |
| Launch at login | menu toggle (`SMAppService`) |

From the shell (`scripts/pr.sh`): `toggle`, `read "text"`, `pause`, `stop`, `speed 1.5`, `back`, `words on|off`,
`login on|off`.

Logs: `~/Library/Logs/PocketReader/app.log` (engine load, voice downloads, grab source, chunk timings,
first-audio latency, underruns).

## How it works

1. **Shortcut** – Carbon hotkey; the same key stops playback.
2. **Text grab** – `kAXSelectedTextAttribute` of the focused element first (sets `AXManualAccessibility` for
   Electron apps). If that gives nothing, it posts ⌘C, waits up to 400 ms for the pasteboard `changeCount`,
   reads the text and restores every pasteboard item.
3. **Engine** – `libpocket_tts.dylib` (PocketTTS.cpp + ONNX Runtime, in `Contents/Frameworks`) is loaded with
   `dlopen` at launch, with the models from `Contents/Resources/Engine`. One handle stays loaded, and
   every call runs on one serial queue, so a cancelled reading ends before the next one starts.
   The Blue voices have their own library, `libpocket_blue.dylib` (`third_party/Blue`), on the same ONNX Runtime. It loads
   when a Blue voice is selected.
4. **Chunks** – `NLTokenizer` sentences. The first chunk is ≤ 100 chars so audio starts fast; later chunks
   pack sentences up to 400 chars, because each request has a fixed cost.
5. **Streaming** – one engine stream per chunk (`ptt_stream_start`, then `ptt_stream_read`). The 24 kHz
   float32 samples are scheduled in 250 ms buffers while they arrive (the first block at once), so the next
   chunk generates while the current one plays. At most ~30 s of audio is queued ahead.
6. **Playback** – `AVAudioPlayerNode → AVAudioUnitTimePitch → mixer`. `rate` sets the speed and keeps the pitch;
   the unit is bypassed at 1.0×.
7. **Word times** – Apple times are adjusted by 80 ms and matched in order to source words. Nearby
   silence boundaries anchor the timing. Unmatched words use interpolated pause estimates.
8. **Word on screen** – `WordClock` turns the player's sample time, minus the output latency, into a word 60 times a second.

Measured in the spike on the M3 Pro (2026-10): first audio 40–60 ms after the stream starts.

## Decisions

- **Shortcut ⌥Esc**, fixed for now (no shortcut recorder yet). It was free on this Mac.
- **In-process C++ engine** instead of the Python `pocket-tts serve` sidecar: no uv, venv, port or first-run
  install, and the app can be a self-contained notarized DMG. The engine is loaded with `dlopen`, so the
  Swift package builds and tests without it.
- **Voices as files**: michael in the bundle, the others downloaded on demand and verified (size + SHA-256)
  before they are used.
- **Speed by time-stretch on the client** (`AVAudioUnitTimePitch`, overlap 16). Pocket TTS has no speed
  parameter, and stretching clean 1× speech keeps every word.
- **One stream at a time**, in order. Generation is CPU-bound, so parallel streams would not be faster.
- **Larger later chunks**: each stream has a fixed start cost, so later chunks pack up to 400 chars.
- **Blocking engine reads off the main actor**, on a dedicated queue.
- **SwiftPM + a script** to make the `.app` (no Xcode project). Signed with the Apple Development identity
  so the Accessibility grant persists.
- **No code copied** from the apps in [docs/recon.md](docs/recon.md). Hibiki has no license, so only its ideas
  were used. The ⌘C-with-restore and `AXManualAccessibility` patterns follow Yap and Aloud (MIT).

## Later

- Shortcut recorder.
