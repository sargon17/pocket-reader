<img src="assets/icon.svg" width="64" height="64" alt="">

# Pocket Reader

A macOS menu-bar app. Select text in any app, press **⌥Esc**, and it is read aloud by Kyutai
[Pocket TTS](https://github.com/kyutai-labs/pocket-tts) with the **michael** voice. Press ⌥Esc again to stop.
Speed goes from 1.0× to 2.0× and the pitch stays the same.

![Menu](docs/images/panel-reading-dark.png)

## Install

Needs macOS 14+, Apple Silicon, Xcode command-line tools and [uv](https://github.com/astral-sh/uv) (`brew install uv`).

```bash
scripts/build-app.sh            # builds and signs "build/Pocket Reader.app"
open "build/Pocket Reader.app"  # or copy it to /Applications first
```

On first launch the app creates a Python venv in `~/Library/Application Support/PocketReader/venv`
(`pocket-tts==4.0.1`, `tokenizers<1`) and downloads the model from Hugging Face. That takes a few minutes once.
To set it up by hand instead:

```bash
D="$HOME/Library/Application Support/PocketReader"; mkdir -p "$D"
uv venv --python 3.11 "$D/venv"
uv pip install --python "$D/venv/bin/python" "pocket-tts==4.0.1" "tokenizers<1"
```

To build a signed, notarized DMG for GitHub Releases, see [docs/RELEASING.md](docs/RELEASING.md).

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
| Voice | menu picker (michael by default; other voices download on first use) |
| Server | status dot + **Restart** |
| Launch at login | menu toggle (`SMAppService`) |

From the shell (`scripts/pr.sh`): `toggle`, `read "text"`, `pause`, `stop`, `speed 1.5`, `login on|off`.

Logs: `~/Library/Logs/PocketReader/app.log` (grab source, chunk timings, first-audio latency, underruns) and
`server.log` (pocket-tts output and request log).

## How it works

1. **Shortcut** – Carbon hotkey; the same key stops playback.
2. **Text grab** – `kAXSelectedTextAttribute` of the focused element first (sets `AXManualAccessibility` for
   Electron apps). If that gives nothing, it posts ⌘C, waits up to 400 ms for the pasteboard `changeCount`,
   reads the text and restores every pasteboard item.
3. **Server** – `pocket-tts serve --host 127.0.0.1 --port 8765`, started and watched by the app: it adopts a
   server that already answers `/health`, restarts a crashed one with 2 → 60 s backoff, and stops it on quit.
   The model stays loaded, so only app launch pays the ~6–18 s load.
4. **Chunks** – `NLTokenizer` sentences. The first chunk is ≤ 100 chars so audio starts fast; later chunks
   pack sentences up to 400 chars, because each request has a fixed cost.
5. **Streaming** – one `POST /tts` per chunk (`text`, `voice_url=michael`). The WAV header is stripped and the
   16-bit 24 kHz PCM is scheduled in 250 ms buffers while it arrives, so the next chunk generates while
   the current one plays.
6. **Playback** – `AVAudioPlayerNode → AVAudioUnitTimePitch → mixer`. `rate` sets the speed and keeps the pitch;
   the unit is bypassed at 1.0×.

Measured on the M3 Pro (2026-12-18): first audio 0.17–0.5 s after the key press; generation ~5× real time
for long chunks, so 2× playback does not run dry (the log reports any underrun).

## Decisions

- **Shortcut ⌥Esc**, fixed for now (no shortcut recorder yet). It was free on this Mac.
- **Upstream `pocket-tts serve`** as the sidecar, not a custom Python server and not T3 Code's files.
  The app starts it as a child process (no LaunchAgent), so it lives and dies with the app.
- **Port 8765**, bound to 127.0.0.1 only (8000 is a common dev port). Override: `defaults write dev.pocketreader.PocketReader port -int <n>`.
- **Venv in Application Support**, made with `uv`, pinned to `pocket-tts==4.0.1` and `tokenizers<1`
  (tokenizers 1.0 breaks pocket-tts 4.0.1).
- **Speed by time-stretch on the client** (`AVAudioUnitTimePitch`, overlap 16). Pocket TTS has no speed
  parameter, and stretching clean 1× speech keeps every word.
- **One request at a time**, in order. Generation is CPU-bound, so parallel requests would not be faster.
- **Larger later chunks**: short requests ran ~2× real time and long ones ~5×.
- **Stream reading off the main actor** (`URLSessionDataDelegate`): `URLSession.AsyncBytes` read on the
  main actor capped the stream at 2.3× real time.
- **SwiftPM + a script** to make the `.app` (no Xcode project). Signed with the Apple Development identity
  so the Accessibility grant persists.
- **No code copied** from the apps in [docs/recon.md](docs/recon.md). Hibiki has no license, so only its ideas
  were used. The ⌘C-with-restore and `AXManualAccessibility` patterns follow Yap and Aloud (MIT).

## Later

- Shortcut recorder; a C++ backend ([PocketTTS.cpp](https://github.com/VolgaGerm/PocketTTS.cpp)) to drop Python;
  notarized build.
