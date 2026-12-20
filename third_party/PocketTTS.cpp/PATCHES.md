# PocketTTS.cpp as vendored

Upstream: <https://github.com/VolgaGerm/PocketTTS.cpp> at commit `e801e7d`
("fix: detect and fix ORT ScatterElements buffer mismatch for fp16 KV caches"). MIT licence, see `LICENSE`.
No submodule: this folder holds the three files we build (`pocket_tts.cpp`, `CMakeLists.txt`, `LICENSE`).

## What we changed

### `pocket_tts.cpp`: spike patch for Kyutai `english_2026-10`

The patch is `spike/cpp-engine/2026-10/pocket_tts.cpp.patch` on branch `spike/cpp-engine-2026-10`
(spike PR #6). The C API is unchanged (`ptt_create`, `ptt_stream_start/read/end`, `ptt_destroy`,
`ptt_free_audio`). In short:

- Voices are precomputed `.kv` states. No Mimi encoder, no WAV voices (the encoder weights are gated).
- `flow_lm_main.onnx` is loaded as it is; the app ships it with 8-bit weights in blocks of 32 (`tools/shrink_model.py`;
  plain INT8 dropped words). Precision `mixed` (the default) adds the INT8 flow head and INT8 Mimi decoder; `fp32`
  takes the FP32 ones. `ptt_create` takes the temperature from the caller: pass 0.3.
- The 4.0.1 generation defaults: no EOS on the first 6 frames, a frame limit from the token count, 5 ms fade-in per
  chunk, no cross-fade.
- At most 16 frames per Mimi decoder call (the decoder cache holds 512 positions), also after EOS.
- Text preparation and 50-token chunking as in pocket-tts 4.0.1.
- A `.kv` file is checked in full before it changes any state. A failed generation is an error to the caller,
  not a process exit. `ptt_stream_read` returns -1 on failure.

### `CMakeLists.txt`

- macOS dylib fix (`spike/cpp-engine/PocketTTS.cpp-macos-dylib.patch`): link ONNX Runtime by path and set the rpath
  to `@loader_path`, so `libpocket_tts.dylib` finds `libonnxruntime.1.23.2.dylib` next to itself.
- Dependencies are pinned and fetched as tarballs with a SHA-256 (no `git clone`, which was very slow here):
  ONNX Runtime 1.23.2 (macOS universal2), SentencePiece v0.2.1, dr_libs at `dfbebc3`.
- Outputs go to the CMake build directory, not into this source folder.

`scripts/build-engine.sh` builds it. To refresh from upstream, apply the same changes to a new upstream commit.
