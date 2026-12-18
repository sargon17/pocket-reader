# english_2026-10 in PocketTTS.cpp

Two parts: the exporter (`export_onnx.py`) and the runtime changes (`pocket_tts.cpp.patch`).

## Export

`export_onnx.py` is the exporter of [PocketTTS.cpp](https://github.com/VolgaGerm/PocketTTS.cpp) (e801e7d, MIT),
ported to [pocket-tts](https://github.com/kyutai-labs/pocket-tts) 4.0.1 (a922b91) and its default model
`english` (the same weights as `english_2026-10`). It also converts the michael voice to the runtime's `.kv` format.
It uses only the ungated repo `kyutai/pocket-tts-without-voice-cloning`, and it never sends a token.

### Run

```bash
W=/tmp/ptt-export   # any scratch folder
uv venv $W/venv --python 3.12
uv pip install --python $W/venv/bin/python --torch-backend cpu \
  "pocket-tts @ git+https://github.com/kyutai-labs/pocket-tts.git@a922b91" "tokenizers==0.23.2" \
  torch==2.16.0 onnx==1.24.0 onnxruntime==1.32.0 onnxscript==0.7.2 beartype

HF_HOME=$W/hf $W/venv/bin/python -W ignore spike/cpp-engine/2026-10/export_onnx.py \
  --output-dir $W/models --voices-dir $W/voices --voice michael \
  --validate-text docs/spike/bench/five.txt
```

`tokenizers` 1.x breaks pocket-tts 4.0.1 (`Tokenizer` has no `get_vocab_size`), so keep the pin.
The export takes about 30 s. The validation takes several minutes; `--no-validate` skips it, and `--validate-only`
runs it on existing files. The script exits with 1 if a check fails.

### Output

| File | Content |
|---|---|
| `models/text_conditioner.onnx`, `flow_lm_main.onnx` | FP32 |
| `models/flow_lm_flow{,_int8}.onnx`, `mimi_decoder{,_int8}.onnx` | FP32 and INT8 |
| `models/tokenizer.model` | tokenizer |
| `voices/michael.kv` | FlowLM KV state after `[BOS, michael prompt]`, 145 positions, fp16 |

There is no Mimi encoder (its weights are gated) and no INT8 `flow_lm_main` (it drops words; `--int8-main`
builds it for a comparison).

### What changed against the port's exporter

- pocket-tts 4.x API, and the GELU of the transformer is now the tanh approximation (the port exports the exact GELU).
- BOS before voice is already in Kyutai's `michael.safetensors`, which is a KV cache and not audio. The
  exporter only changes its layout and casts it to fp16.
- The Mimi decoder cache has 512 positions (was 250). With 250, calls lost part of the attention context.
  The runtime must decode at most 16 frames per call.
- Validation also runs whole `generate_audio()` calls of unmodified pocket-tts against the ONNX files.

## Runtime

`pocket_tts.cpp.patch` changes only `pocket_tts.cpp` of PocketTTS.cpp e801e7d. [INTERFACE.md](INTERFACE.md) is its spec.

### Build

It needs CMake, Ninja or Make, a C++17 compiler and, on Linux, `patchelf`. CMake downloads ONNX Runtime,
SentencePiece and dr_libs.

```bash
REPO=$PWD   # this repository
git clone https://github.com/VolgaGerm/PocketTTS.cpp /tmp/PocketTTS.cpp
cd /tmp/PocketTTS.cpp
git checkout e801e7d
git apply $REPO/spike/cpp-engine/2026-10/pocket_tts.cpp.patch
cmake -S . -B .build -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIB=ON
cmake --build .build -j 8   # -> pocket-tts, libpocket_tts.so, libonnxruntime.so
```

On Linux, `patchelf` must be on PATH at configure time. Without it, nothing can link `libpocket_tts.so`
(this is the stock CMake). The patch was built and run on Linux x86-64 only. On macOS,
`../PocketTTS.cpp-macos-dylib.patch` is a separate CMake change; it was not tried with this patch.

### Run

`$W` is the export folder from above.

```bash
./pocket-tts --models-dir $W/models --voices-dir $W/voices --tokenizer $W/models/tokenizer.model \
  "Text to speak." michael out.wav
```

`--server --port 8080` serves `/health`, `/tts` and `/v1/audio/speech`. The server takes voice names only
(`A-Z a-z 0-9 _ -`), looked up in `--voices-dir`. The CLI and the C API also take paths.

The C API has the same functions as e801e7d. `ptt_create` takes the temperature from the caller: pass 0.3.
`ptt_stream_read` returns -1 when generation failed and 0 only on a clean end. One instance generates one text
at a time, so a second stream waits. Do not call `ptt_stream_end` while another thread is inside
`ptt_stream_read` on the same stream.

`--precision` (also the `precision` argument of `ptt_create`):

| Value | flow_lm_main | flow head | Mimi decoder |
|---|---|---|---|
| `mixed` (default) | FP32 | INT8 | INT8 |
| `fp32` | FP32 | FP32 | FP32 |

Another value is an error; `int8` says to use `mixed`. A voice is `<voices-dir>/<name>.kv`, or a path to a `.kv`
file. The generation defaults are built in, so this build is for the 2026-10 models, not for older exports.

### What changed

- No encoder and no sample audio are needed. `mimi_encoder.onnx` loads only to encode a WAV voice; without the
  file, a WAV voice is an error.
- A `.kv` file is checked in full before it changes any state. Voice, text and frames must fit the 1000
  positions of flow_lm_main; the frame limit shrinks to what is left.
- A failed generation is an error to the caller, not a process exit.
- Defaults of pocket-tts 4.0.1: temperature 0.3, no EOS on the first 6 frames, a frame limit from the token count,
  5 ms fade-in per chunk, no cross-fade.
- At most 16 frames per decoder call, also after EOS.
- Text preparation and 50-token chunks as in `models/text_chunking.py`. Chunk text, token ids and frames after
  EOS matched pocket-tts 4.0.1 on 435 test inputs (877 chunks).
- One difference: the flow_lm_main cache holds 1000 positions and does not grow. A sentence, or a part of it
  between `, ; :`, that is over 150 tokens is also cut between words.
- `/tts` sends the 200 header with the first audio, so an unknown voice gives HTTP 400.
- `--cache-dir` sets where voice caches are written.
