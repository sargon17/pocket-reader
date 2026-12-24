# Spike: C++/ONNX engine (PocketTTS.cpp) vs the Python sidecar

Date: 2026-12-18. Mac: M3 Pro (5 P + 6 E cores), 18 GB, macOS 27. Branch `spike/cpp-engine`.
The app engine on `main` is not changed.

## Recommendation: switch, with conditions

A C++/ONNX engine removes the real blocker for a public DMG. Today the app needs Homebrew `uv`, builds a
799 MB Python venv on first launch and downloads the model. The C++ engine starts in under 0.5 s, uses about
35 % less RAM, and fits in a self-contained, notarizable app (about 210 MB DMG). On the old model, speed is the
same, not better: the default INT8 build is faster but **drops words**, and the configuration that speaks
correctly runs at Python's speed.

**Update after the port:** on `english_2026-10` (the app's model), the mixed C++ build reads as correctly as Python.
It runs about 1.5× faster (9–12× real time), uses about half the RAM (541 MB) and ships in a 179 MB DMG.

Conditions for the swap:

1. **No INT8 for `flow_lm_main`.** Keep that model in FP32 and quantize only the flow head and the Mimi
   decoder ("mixed"). Full INT8 dropped 1–21 words per take (Whisper WER 1.3–12.5 %). Mixed dropped none.
2. ~~Fork PocketTTS.cpp and port it to `english_2026-10`.~~ **Done in this spike, see
   [Port to english_2026-10](#port-to-english_2026-10).** The ported engine reads as correctly as Python (Whisper
   WER 0–1 %, no dropped words). On the M3 Pro it runs at 9–12× real time, about 1.5× Python's speed, in
   541 MB RAM. We still own the fork: a patch of +432/−250 lines on the port's single source file, plus our exporter.
3. **Ship pre-computed voice states and no Mimi encoder.** This drops 73 MB and the voice-cloning part. Then
   we need no weights from the gated `kyutai/pocket-tts` repo.
4. **arm64 only**, like the app today.
5. ~~Before the fork, spend half a day on sherpa-onnx.~~ **Done, see
   [sherpa-onnx follow-up](#sherpa-onnx-follow-up-2026-12-18): do not use it.** It also ships only
   `english_2026-01`. It is 1.5–2× slower than PocketTTS.cpp and gives first audio after 0.5–1.4 s instead of
   25–60 ms. Its INT8 cuts sentences short after a number. The fork of PocketTTS.cpp stays the plan.

Effort for the real swap: **about 5–7 working days** after the port (breakdown at the end).

## Results

Each engine ran as a local HTTP server, driven by [`bench/bench.py`](bench/bench.py). Each run started the
server cold (OS file cache warm), timed `GET /health`, then sent the three texts in one `/tts` request each:
short (15 words), paragraph (94 words), five paragraphs (380 words). There were 3 runs per engine, and the
table shows medians. Raw data: [`bench/results.jsonl`](bench/results.jsonl).

| Engine | Threads | Cold start → ready | First audio short / para / five | Real-time factor short / para / five | Peak RSS | Words dropped (Whisper) |
|---|---|---|---|---|---|---|
| Python pocket-tts 4.0.1, `english_2026-10` (today) | 1 torch thread | **5.42 s** | 87 / 37 / 44 ms | 7.6× / 7.6× / 6.3× | **1015 MB** | none (WER 0.3–1.0 %) |
| C++ INT8 (port default), `english_2026-01` | 5 (default) | 0.31 s | 39 / 25 / 26 ms | 12.3× / 11.7× / 10.5× | 648 MB | **yes** (WER 1.3–12.5 %) |
| C++ INT8, 2 threads | 2 | 0.35 s | 51 / 41 / 38 ms | 7.9× / 9.4× / 9.4× | 564 MB | yes (same models) |
| C++ FP32 | 5 | 0.53 s | 60 / 59 / 43 ms | 6.1× / 6.1× / 6.4× | 691 MB | none (WER 0–1.0 %) |
| **C++ mixed** (FP32 main, INT8 flow + decoder) | 5 | **0.46 s** | 55 / 58 / 40 ms | 6.1× / 7.3× / 7.2× | **648 MB** | none (WER 0.8–2.1 %, substitutions only) |

Notes:

- "First audio" is the time from the request to the first PCM byte over HTTP. All engines are far below what a
  person notices. The app's 0.2–0.5 s also includes the copy (⌘C) and the chunker.
- Cold start was 4.1–5.5 s for Python here, not the 15 s baseline. That baseline probably had a cold disk
  cache (after reboot); I could not clear the cache (`purge` needs sudo). The C++ start does not depend on
  the cache in the same way: it memory-maps about 400 MB of models instead of importing torch.
- RSS counts the server process tree only, not the Swift app.
- Thread counts differ. Python uses 1 intra-op thread (`torch.set_num_threads(1)`) plus its pipeline. The C++
  port takes half the cores. With 5 threads the correct "mixed" build reaches Python's speed, not better. On
  battery the C++ build uses more cores for the same throughput.
- The C++ CLI alone gave the same picture (INT8 10.98–13.96×, FP32 6.1–7.8×, mixed 7.2–8.8×).

### Disk size of everything that ships

| | Python (today) | C++ INT8 | C++ mixed | C++ FP32 |
|---|---|---|---|---|
| Runtime | venv 799 MB (+ Homebrew `uv`) | ORT arm64 35.1 MB + `libpocket_tts` 1.4 MB | same | same |
| Models | 209.2 MB (HF cache) | 124.9 MB | 351.4 MB | 399.4 MB |
| michael voice | 6.8 MB | 4.2 MB (`.kv` + `.emb`) | 4.2 MB | 4.2 MB |
| **Total** | **≈ 1015 MB, installed on first launch** | **≈ 166 MB** | **≈ 392 MB** | **≈ 440 MB** |

The Mimi encoder (72.7 MB) is needed only to clone a new voice from a WAV. The sizes above leave it out. The
prototype app with the mixed models *and* the encoder is 439 MB on disk and **210 MB as a ULFO DMG**.
ONNX Runtime 1.23.2 comes as a universal2 dylib (74.9 MB). `lipo -thin arm64` takes it to 35.1 MB.
For comparison, T3 Code ships Pocket TTS as a 122 MB q8 GGUF + 7 MB voice + 41 MB runtime (≈ 170 MB). So
a well-quantized single-file engine is possible.

## Audio comparison

The same paragraph ([`bench/paragraph.txt`](bench/paragraph.txt)) from each engine, in [`audio/`](audio/):

| File | Engine / model |
|---|---|
| `python-4.0.1-english_2026-10.wav` | What the app plays today |
| `python-4.0.1-english_2026-01.wav` | Python, older model (isolates model vs engine) |
| `cpp-int8-english_2026-01.wav` | C++ INT8, first server run |
| `cpp-int8-english_2026-01-worst-take.wav` | C++ INT8, the worst of 3 CLI takes (12.5 % WER) |
| `cpp-fp32-english_2026-01.wav` | C++ FP32 |
| `cpp-mixed-english_2026-01.wav` | C++ mixed (the recommended precision) |
| `sherpa-int8-english_2026-01.wav` | sherpa-onnx INT8 (follow-up) |
| `sherpa-int8-five-cut-after-1841.wav` | sherpa-onnx INT8, five paragraphs, the take that stops after "1841" |

**I did not listen to these files.** I have no audio output that I can hear. Instead, I transcribed every take
with Whisper `small.en` and compared the result with the source text ([`bench/asr.py`](bench/asr.py),
[`bench/asr-results.txt`](bench/asr-results.txt); 3 takes per text per engine, 5 more INT8 takes at temperature
0.3). What the transcripts show:

- **INT8 skips phrases.** Examples: "…climbed the hill on ~~summer evenings to watch the beam~~ sweep across the
  water", "~~others said it had~~ never needed anyone at all", "walked ~~down to the rocks at low tide~~ up to
  the house". Lowering the temperature to 0.3 did not fix it (WER 2.1–7.3 %). Keeping `flow_lm_main` in FP32
  fixed it. The exporter's own check agrees: INT8 `flow_lm_main` changes `eos_logit` by 33 % (relative), so the
  model stops some phrases too early.
- FP32 and mixed C++ match Python (the remaining "errors" are "beam" → "beams" and number spelling).
- The voice, timbre and prosody still need a listening check by the user: 2026-01 vs 2026-10, and Python vs C++.
  Mixed takes were about 3 % longer than FP32 (Whisper heard a few more substitutions). That can be a slight
  change in pace.

## The model version gap

- The PocketTTS.cpp exporter loads `tts_b6369a24.safetensors` from the ungated mirror
  [Verylicious/pocket-tts-ungated](https://huggingface.co/Verylicious/pocket-tts-ungated) and uses a
  SentencePiece tokenizer. That is `english_2026-01`.
- It needs pocket-tts at git `ef69ab8` (2026-03-24). With 1.1.1 it fails (`_LinearKVCacheBackend` is missing).
  With 4.0.1 it fails too: `pocket_tts.conditioners` is gone and `DEFAULT_LSD_DECODE_STEPS` was removed.
- `english_2026-10` (the app's model, pocket-tts 4.x default) changes three things that the runtime or
  exporter must follow. It inserts BOS before the voice prompt (`insert_bos_before_voice: true`). Mimi
  `inner_dim` goes from 512 to 32. The default temperature is 0.3 instead of 0.7. The tokenizer is the same: I
  checked that `tokenizer.json` and the port's `tokenizer.model` give identical ids (vocabulary 4000).
- So the newest model does **not** export as-is. Porting the exporter and the BOS handling is the largest part
  of the effort below. Its weights and the michael embedding come from the ungated
  `kyutai/pocket-tts-without-voice-cloning` repo, so this route needs no gated download.

## Shipping plan inside a notarized .app

I checked these points with a real build (`spike/cpp-engine/build-proto.sh`). It signed with a
*Developer ID Application* identity and the hardened runtime, and the app ran and played audio.

- **Layout:** `Contents/Frameworks/libpocket_tts.dylib` + `libonnxruntime.1.23.2.dylib`, models in
  `Contents/Resources/models`. `libpocket_tts` links ORT as `@rpath/…` with rpath `@loader_path`. This needs a
  one-line CMake change, because the port's shared-library target is Linux-only (`-l:libonnxruntime.so`).
  See [`spike/cpp-engine/PocketTTS.cpp-macos-dylib.patch`](../../spike/cpp-engine/PocketTTS.cpp-macos-dylib.patch).
- **Signing:** Microsoft signs the ORT release dylib with its own Developer ID (team UBF8T346G9). With the
  hardened runtime, library validation requires our team ID. So re-sign each dylib with our identity
  (inside-out, then the bundle). ORT's CPU provider needs **no entitlements**: no JIT, no unsigned executable
  memory, no `disable-library-validation`. `codesign --verify --strict --deep` passes, and the signed app loads
  both dylibs.
- **Notarization:** not run, because it uploads the binary to Apple. The release build needs
  `--timestamp` (the spike used `--timestamp=none`), then `notarytool submit` and `stapler staple`. Nothing in
  the bundle is a known notarization problem: all code is signed Mach-O, and the models are data files.
- **arm64 vs universal:** ship arm64 only. The app is already arm64-only (`build-app.sh --arch arm64`), and
  torch 2.16 ships only arm64 macOS wheels, so the Python path does not run on Intel either. A universal build
  is possible (ORT is universal2, and the port builds with `CMAKE_OSX_ARCHITECTURES`). It would add about
  40 MB, and nobody has tested its speed on Intel.
- **Models in the bundle vs download:** put them **in the bundle**. 210 MB is fine for a GitHub release asset
  (limit 2 GB). The app then works offline on first launch, and notarization covers the whole thing. A
  first-launch download needs a host, checksum checks, resume and a UI state for "downloading". Use a download
  only if we add more voices or languages later.
- **Writable cache:** the port writes voice caches to `<voices_dir>/.cache`. A signed bundle is read-only,
  so the voices folder must be `~/Library/Application Support/PocketReader/voices`, seeded on first launch from
  pre-computed `.kv` files in the bundle. The cache is valid only if it is newer than the voice WAV. This needs a
  small runtime patch, and the encoder must load lazily (today the constructor loads `mimi_encoder.onnx`).
- **Integration:** the prototype calls the C FFI in-process (`dlopen` + `ptt_stream_start/read/end`) and feeds
  `AVAudioPlayerNode`, the same graph as `Speaker.swift`. In-process removes `ServerManager`, the port, health
  checks and restarts. Another option is to keep the HTTP shape: `POST /tts` takes JSON and returns float32 PCM
  instead of multipart + int16 WAV. That is a smaller change to `Speaker`, but it keeps a child process.

## Licences

| Part | Licence | Redistribute in a free app? |
|---|---|---|
| PocketTTS.cpp ([repo](https://github.com/VolgaGerm/PocketTTS.cpp)) | MIT | Yes, keep the notice |
| ONNX Runtime ([repo](https://github.com/microsoft/onnxruntime)) | MIT | Yes, keep the notice |
| SentencePiece / dr_libs (statically linked) | Apache-2.0 / public domain or MIT-0 | Yes, keep the notices |
| pocket-tts code ([repo](https://github.com/kyutai-labs/pocket-tts)) | MIT | Yes |
| Pocket TTS weights: [kyutai/pocket-tts](https://huggingface.co/kyutai/pocket-tts) (gated), [kyutai/pocket-tts-without-voice-cloning](https://huggingface.co/kyutai/pocket-tts-without-voice-cloning) (open), [Verylicious/pocket-tts-ungated](https://huggingface.co/Verylicious/pocket-tts-ungated) (mirror) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | Yes, with attribution, a link to the licence, and a note that we converted and quantized them |
| michael voice = `vctk/p360_023_enhanced.wav` in [kyutai/tts-voices](https://huggingface.co/kyutai/tts-voices) (mapping in `pocket_tts/utils/utils.py`) | VCTK, [CC BY 4.0](https://datashare.ed.ac.uk/handle/10283/3443) per the tts-voices README | Yes, with attribution to the CSTR VCTK corpus (University of Edinburgh) |

Notes:

- The gate on `kyutai/pocket-tts` (the voice-cloning weights) is an access form with a "prohibited use"
  statement: no voice cloning without consent, no deception. It does not replace CC BY 4.0. A reader app with
  one fixed voice fits it. Shipping no encoder and using the `without-voice-cloning` weights keeps us away from
  it completely.
- Do not offer the `expresso/` voices (for example cosette): they are CC BY-NC 4.0. The app's voice list has
  `cosette`. Check each voice's source folder before a public release. The `vctk/`, `voice-donations/` (CC0),
  `ears/` and `alba-mackenna/` folders need their own check.
- The DMG needs a "Third-party notices" file: MIT ×3, Apache-2.0, CC BY 4.0 (Kyutai), CC BY 4.0 (VCTK).

## Swift prototype

[`spike/cpp-engine/Prototype/main.swift`](../../spike/cpp-engine/Prototype/main.swift) is about 100 lines. It
`dlopen`s `libpocket_tts.dylib` from `Contents/Frameworks`, streams one sentence through
`ptt_stream_start/read`, and schedules each chunk on `AVAudioPlayerNode → AVAudioUnitTimePitch → mixer` at
24 kHz mono float, the same format as `Speaker`. Built and signed by
[`build-proto.sh`](../../spike/cpp-engine/build-proto.sh) (Developer ID, hardened runtime), 3 runs:

```
loaded 0.45 s, first audio 57 ms, 5.36 s audio generated in 0.68 s (7.8x)
loaded 0.38 s, first audio 42 ms, 5.20 s audio generated in 0.65 s (8.0x)
loaded 0.37 s, first audio 50 ms, 5.52 s audio generated in 0.64 s (8.7x)
played to the end
```

FFI note: `ptt_stream_read` blocks and returns `malloc`'d chunks, which you free with `ptt_free_audio`. Run it off
the main actor. Cancel with `ptt_stream_end`, which joins the generator thread.

## Effort estimate for the real swap

| Step | Days |
|---|---|
| ~~Port exporter and runtime to `english_2026-10`~~ (done in this spike; see [Port to english_2026-10](#port-to-english_2026-10)) | 0 |
| Tidy the fork for maintenance: the deferred review items (voice type, text code in its own header, smaller exporter), a cache fingerprint if WAV voices stay | 1–1.5 |
| Voice states for the other voices we offer (export each `.kv`, 3.6 MB each; drop CC BY-NC voices) | 0.5 |
| Swift: `TTSEngine` over the FFI (actor, cancellation, chunk streaming), remove `ServerManager`/`HTTPStream`/venv install, keep `Chunker`/`Speaker` | 1.5–2 |
| Build: CMake in `build-app.sh` or CI, `lipo`, inside-out signing, notarization, DMG, notices file | 1–1.5 |
| Test: listening pass for all voices, long texts, pause/stop/speed, memory over a long session | 1 |
| **Total** | **≈ 5–7 days** (sherpa-onnx does not shorten this) |

## What I could not measure

- **Listening.** I did not hear any audio. The quality findings come from Whisper transcripts. Timbre and
  prosody need the user's ears.
- **Truly cold start** (cold disk cache after reboot). `purge` needs sudo. All cold starts above had a warm
  OS file cache.
- **Notarization** (not submitted to Apple), Gatekeeper on a second Mac, and **Intel** speed.
- ~~`english_2026-10` through C++.~~ Done, see [Port to english_2026-10](#port-to-english_2026-10).
- **pocket-tts-mlx** as another engine (sherpa-onnx: see the follow-up below).
- The app's full ⌥Esc path with the C++ engine. The prototype is a standalone app, not wired into Pocket Reader.

## Port to english_2026-10

Done on 2026-12-18 by a three-agent team on brick (Linux): exporter, runtime and validation. Then checked on the
Mac. Everything is in [`spike/cpp-engine/2026-10/`](../../spike/cpp-engine/2026-10/):

- `export_onnx.py` exports from pocket-tts 4.0.1 and the ungated `kyutai/pocket-tts-without-voice-cloning` weights;
- `pocket_tts.cpp.patch` (+432/−250 against PocketTTS.cpp e801e7d);
- `INTERFACE.md`, the runtime contract;
- `VALIDATION.txt`;
- `README.md` with the build and export commands.

**What changed**

- **Voice:** Kyutai's `michael.safetensors` is already a KV-cache state that includes the BOS token. The exporter
  writes it in the runtime's own `.kv` format (145 positions, 3.6 MB). The runtime adds no BOS and needs no Mimi
  encoder and no gated weights. It reads the voice read-only, so it can sit inside the signed bundle.
- **Models:** the same five files as before. The Mimi decoder cache grows from 250 to 512 positions, so the
  runtime decodes at most 16 frames per call. Total 351 MB for "mixed": FP32 `flow_lm_main`, INT8 flow head and decoder.
- **Generation rules from pocket-tts 4.0.1:**
  - temperature 0.3, EOS threshold −4;
  - no EOS in the first 6 frames;
  - 3 or 5 frames after EOS;
  - max length `ceil((tokens/3+2)×12.5)`, clamped to the free KV-cache positions;
  - 4.0.1 text preparation and 50-token chunks;
  - a decoder reset per chunk with a 5 ms fade-in.
  On 435 inputs (877 chunks), chunk text, token ids and frames-after-EOS match Python exactly.
- **Hardening after review:**
  - a `.kv` file is fully checked before use;
  - generation errors reach the caller instead of ending the process;
  - FFI streams are serialized, and `ptt_stream_read` returns −1 on failure;
  - the server accepts only plain voice names and returns escaped JSON errors (400 for an unknown voice);
  - precision is `mixed` (default) or `fp32` only.

**Exporter check against stock pocket-tts** (FP32, feeding stock latents back):

- the same EOS step in 21/21 chunks;
- latent error ≤ 1.9e-3;
- audio SNR 50–62 dB.

When the model generates freely, drift grows to 0.89, the same as stock PyTorch against itself with the voice
rounded to fp16. So this is ordinary rounding growth, not an export error.

**Results on the M3 Pro** (medians of 3, same method as [Results](#results). The Mac load was 7–9 from other
apps, so speed varies by about ±15 %.)

| | Python 4.0.1 (today) | C++ english_2026-10, mixed |
|---|---|---|
| Cold start → ready | 5.42 s | **0.42–0.45 s** |
| First audio short / para / five | 87 / 37 / 44 ms | **43 / 36 / 44 ms** |
| Real-time factor para / five | 7.6× / 6.3× | **9.3–11.5× / 9.4–12.0×** (3 sessions) |
| Peak RSS | 1015 MB | **541 MB** |
| Words (Whisper small.en, 3 takes each) | WER 0.3–1.0 %, no deletions | **WER 0.0–1.0 %, no deletions** (2 builds, 12 takes) |

- An FP32 decoder (with the INT8 flow head) was *slower* on the Mac (9.1–10.2×), so mixed stays.
- Whisper scores are in [`bench/asr-results-2026-10-mac.txt`](bench/asr-results-2026-10-mac.txt). Raw timings are
  in [`bench/results.jsonl`](bench/results.jsonl), labels `cpp-2610-*`.
- Listen to [`audio/cpp-mixed-english_2026-10.wav`](audio/cpp-mixed-english_2026-10.wav) next to
  `audio/python-4.0.1-english_2026-10.wav`. Nobody has listened yet.

**Shipping check:** `build-proto.sh` now bundles the 2026-10 models and `voices/michael.kv` without an encoder.
I made the voices folder read-only. The app, signed with Developer ID and the hardened runtime, played the
sentence 3 times: load 0.32–0.40 s, first audio 39–67 ms, 8.2–10× real time. It wrote nothing into the bundle,
and `codesign --verify --strict` still passed afterwards. App size: **373 MB, 179 MB as a ULFO DMG**.

**Code review:** two reviewers checked the change (over-engineering, and strict maintainability/correctness). All
correctness and safety findings were fixed (list above). Deferred to the real swap, on purpose:

- a clearer `Voice` type in the runtime;
- moving the text code into its own header so the patch conflicts less with upstream;
- shrinking the exporter's 570 lines of validators;
- a model fingerprint in `.kv` caches (only matters if WAV voices come back);
- a simpler `split_chunks`.

Not adopted: dropping the `.kv` bounds checks or the deferred HTTP header (they are what make bad input safe),
and dropping the fade-in (Python does the same).

**Linux check (brick):** 3 takes each of paragraph and five, with the build from before the review fixes (920b030).

| Median WER | Python 4.0.1 | C++ mixed | C++ FP32 decoder |
|---|---|---|---|
| paragraph | 1.0 % | 1.0 % | 1.0 % |
| five | 0.8 % | 0.5 % | 1.0 % |

- No deletions in any take, and the 3-word deletion-run check passed for all engines.
- Peak RSS: about 530 MB for C++ and 1013 MB for Python.
- Python ran at 2.9× real time on brick, about 2.5× slower than on the Mac. brick's load reached 8–20 during
  the C++ runs, so the Linux timings are not comparable. The Mac numbers above are the ones that count.

## sherpa-onnx follow-up (2026-12-18)

**Verdict: do not use sherpa-onnx for Pocket Reader.** It does not solve the model-version problem. It is
slower than PocketTTS.cpp, and its first audio comes too late for ⌥Esc.

What I tested:

- [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) v2.0.4 (Apache-2.0, 16.7k★, active daily). I used the
  prebuilt `osx-arm64-shared` libraries (`libsherpa-onnx-c-api` 7.0 MB + its own ONNX Runtime 28.8 MB, arm64,
  ad-hoc signed).
- Models: the only Pocket TTS models in the
  [tts-models release](https://github.com/k2-fsa/sherpa-onnx/releases/tag/tts-models) are
  `sherpa-onnx-pocket-tts{,-int8}-2026-01-26`. That is the same `english_2026-01` as PocketTTS.cpp, exported with
  [KevinAHM/pocket-tts-onnx-export](https://huggingface.co/KevinAHM/pocket-tts-onnx), CC BY 4.0. The repo has
  no exporter for newer models (`scripts/pocket-tts` only converts the tokenizer). **No `english_2026-10`.**
- Voice: the same `p360_023_enhanced.wav` as reference audio. sherpa caches the voice embedding only in
  memory. So the 72.7 MB encoder must ship, and the voice is encoded again on each launch.
- [`sherpa/sherpa_bench.c`](sherpa/sherpa_bench.c) loads the model once and calls
  `SherpaOnnxOfflineTtsGenerateWithConfig` with a progress callback, the API the Swift wrapper
  (`swift-api-examples/SherpaOnnx.swift`) calls. 3 takes per text. Raw data:
  [`sherpa/inprocess.jsonl`](sherpa/inprocess.jsonl). [`sherpa/bench-sherpa.sh`](sherpa/bench-sherpa.sh) runs the
  CLI, one process per take; it gave the same speeds ([`sherpa/results.jsonl`](sherpa/results.jsonl)).

| Engine (in-process, medians) | Threads | Load | First audio short / para / five | Real-time factor short / para / five | Peak RSS |
|---|---|---|---|---|---|
| sherpa INT8 | 2 | 0.33 s | 616 / 554 / 674 ms | 5.2× / 5.7× / 5.3× | 670 MB |
| sherpa INT8 | 5 | 0.40 s | 543 / 652 / 696 ms | 6.8× / 5.5× / 5.5× | 669 MB |
| sherpa mixed (FP32 main) | 2 | 0.49 s | 1036 / 857 / 888 ms | 3.9× / 4.3× / 3.7× | 912 MB |
| sherpa mixed (FP32 main) | 5 | 0.38 s | 996 / 957 / 886 ms | 4.5× / 4.7× / 5.1× | 883 MB |
| sherpa FP32 | 2 | 0.56 s | 1370 / 1172 / 1100 ms | 2.4× / 3.5× / 3.3× | 953 MB |
| sherpa FP32 | 5 | 0.41 s | 1213 / 1184 / 880 ms | 3.6× / 4.3× / 3.0× | 921 MB |
| *for comparison:* PocketTTS.cpp mixed | 5 | 0.46 s | 55 / 58 / 40 ms | 6.1× / 7.3× / 7.2× | 648 MB |
| *for comparison:* Python today | 1 | 5.42 s | 87 / 37 / 44 ms | 7.6× / 7.6× / 6.3× | 1015 MB |

Words (Whisper `small.en`, 36 takes, [`sherpa/asr-results.txt`](sherpa/asr-results.txt)):

- The paragraph is clean in every precision (WER 0–2.1 %, substitutions only).
- Five paragraphs: 1.0–5.7 % WER in every precision, FP32 included. 2 of 12 INT8/mixed takes **cut a sentence
  after a number**: "signed in 1841 and granting the lighthouse to the village forever" became "signed in 18".
  This matches open sherpa-onnx PR [#4513](https://github.com/k2-fsa/sherpa-onnx/pull/4513) ("Fix end-of-speech
  handling … in PocketTTS"). sherpa INT8 does not skip phrases the way PocketTTS.cpp INT8 does. Its quantized
  `lm_main` is from a different exporter.

Why it loses:

- **Model:** the same `english_2026-01`. Moving to `english_2026-10` needs the same exporter work, in an exporter we do
  not own.
- **Latency:** sherpa calls back only after a whole block of audio (≈ 1.2 s, 28 800 samples). First audio is
  0.5–1.4 s against 25–60 ms. The user would hear that delay after ⌥Esc.
- **Speed and RAM:** 1.5–2× slower than PocketTTS.cpp at the same precision, and about 250 MB more RSS for FP32.
- **Size:** about the same (36 MB runtime + 126 MB INT8 models + 73 MB encoder that it requires).
- **For it:** it is maintained, notices are simple (Apache-2.0 + MIT ORT), and there is a ready Swift wrapper.
  If PocketTTS.cpp maintenance ever becomes the problem, sherpa-onnx is the fallback. Then a fix for #4513 and
  streaming in smaller chunks are needed first.

## Reproduce

```bash
S=/tmp/spike   # any scratch folder
git clone https://github.com/VolgaGerm/PocketTTS.cpp $S/PocketTTS.cpp   # e801e7d
git -C $S/PocketTTS.cpp apply "$PWD/spike/cpp-engine/PocketTTS.cpp-macos-dylib.patch"
# SentencePiece/dr_libs: the shallow git clone in FetchContent was very slow here; tarballs work:
#   -DFETCHCONTENT_SOURCE_DIR_SENTENCEPIECE=<sentencepiece-0.2.1> -DFETCHCONTENT_SOURCE_DIR_DR_LIBS=<dr_libs-master>
uvx --from cmake cmake -S $S/PocketTTS.cpp -B $S/PocketTTS.cpp/.build -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIB=ON
uvx --from cmake cmake --build $S/PocketTTS.cpp/.build

uv venv $S/exp --python 3.12
uv pip install --python $S/exp/bin/python torch onnx onnxruntime onnxscript beartype \
  "pocket-tts @ git+https://github.com/kyutai-labs/pocket-tts.git@ef69ab8"
$S/exp/bin/python $S/PocketTTS.cpp/export_onnx.py --output-dir $S/models
curl -L -o $S/voices/michael.wav https://huggingface.co/kyutai/tts-voices/resolve/main/vctk/p360_023_enhanced.wav

# mixed models: same folder, but flow_lm_main_int8.onnx -> the FP32 flow_lm_main.onnx
python3 docs/spike/bench/bench.py --engine cpp --label cpp-mixed --port 8792 --runs 3 --cwd <dir with models/ and voices/> \
  -- $S/PocketTTS.cpp/pocket-tts --server --port 8792 --models-dir <mixed models>
python3 docs/spike/bench/bench.py --engine python --label python --port 8791 --runs 3 \
  -- "$HOME/Library/Application Support/PocketReader/venv/bin/pocket-tts" serve --host 127.0.0.1 --port 8791 --default-voice michael
```
