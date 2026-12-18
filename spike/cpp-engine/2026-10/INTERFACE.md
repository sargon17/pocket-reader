# Interface: english_2026-10 for PocketTTS.cpp (agent A -> agent B)

Status: **FINAL**. Validated: `models/VALIDATION.txt`.

Changelog
- 2026-12-18 22:50: final. The files are the same as the 22:44 candidates. Added section 8 and the test of
  the reference patch in section 7.
- 2026-12-18 22:44: candidate models and `michael.kv` published (P = 145). Formats unchanged.
- 2026-12-18 22:20: first version.

Paths: `models/`, `voices/` in `/home/mykha/swarm/ptt-2026-10/`.

## 1. Summary of what the runtime must change

| # | Change | Why |
|---|---|---|
| 1 | Do not open `mimi_encoder.onnx` in the constructor. It does not exist. | Encoder weights are gated; no cloning in this spike |
| 2 | Load the voice from `voices/<name>.kv` directly: no WAV, no `.emb`, no mtime check | Section 3 |
| 3 | Always load `flow_lm_main.onnx` (FP32), also when flow + decoder are INT8 | INT8 main drops words. There is no `flow_lm_main_int8.onnx` in `models/` |
| 4 | Defaults: temperature 0.3, noise clamp off | Section 5 |
| 5 | Ignore EOS on generation steps 0..5 | Section 5 |
| 6 | Text preparation and chunking as in 4.0.1 | Section 6 |
| 7 | Cap frames per decoder call at 16, **also after the generator is done** | Section 4 |
| 8 | Fade in the first 5 ms of every text chunk; no cross-fade between chunks | Section 5 |

## 2. Models

`models/` (ONNX opset 17; names, types and order are the same as e801e7d unless marked NEW):

| File | Use |
|---|---|
| `tokenizer.model` | SentencePiece, vocab 4000, unchanged |
| `text_conditioner.onnx` | FP32 |
| `flow_lm_main.onnx` | FP32. Use it in every configuration |
| `flow_lm_flow.onnx`, `flow_lm_flow_int8.onnx` | flow head |
| `mimi_decoder.onnx`, `mimi_decoder_int8.onnx` | decoder |
| `model.cfg` | NEW. Optional `key=value` copy of the defaults in section 5 |

**Recommended ("mixed"):** `flow_lm_main.onnx` + `flow_lm_flow_int8.onnx` + `mimi_decoder_int8.onnx`.

### text_conditioner
- in `token_ids` int64 [1, T]; out `embeddings` f32 [1, T, 1024]

### flow_lm_main
- in `sequence` f32 [1, S, 32]: normalized latents. **All-NaN frame = audio BOS** (the graph replaces it)
- in `text_embeddings` f32 [1, T, 1024]
- in `state_0..17`, 3 per layer, 6 layers: K f16 [1, 1000, 16, 64], V f16 [1, 1000, 16, 64], step i64 [1]
- out `conditioning` f32 [1024], `eos_logit` f32 [1], `out_state_0..17`
- Call with S=0 for a text pass, T=0 for a generation step. `conditioning` is the last position.
- Linear cache, capacity 1000. voice + text + generated frames must stay <= 1000. With section 6 the
  maximum is far below that.

### flow_lm_flow
- in `c` f32 [1024], `s` f32 [1,1], `t` f32 [1,1], `x` f32 [1,32]; out `flow_dir` f32 [1,32]
- 1 LSD step: s=0, t=1, `latent = noise + flow_dir`

### mimi_decoder
- in `latent` f32 [1, N, 32]: the raw flow output. De-normalization is **inside** the graph
- in `state_*`, out `audio_frame` f32 [1, 1, N*1920], `out_state_*`. Same order and types as before.
- NEW: the attention caches are f16 [1, **512**, 8, 64] (was 250). See section 4. Read the shape from the model.
- Initial state: all zero, as `reset_state()` does now. Reset it for each text chunk.

`inner_dim: 32` (was 512) changes only the Mimi **encoder** output, so nothing in this table changes.

## 3. Voice state: `voices/michael.kv`

Existing e801e7d `DiskSnapshot` format, unchanged; `load_from_disk` + `restore_from_disk` read it as it is.
Little-endian, no padding:

```
u32 magic = 0x3143564B ("KVC1")
u64 blob_size
blob:
  i32 current_buf = 0
  i32 num_states  = 18
  18 x state, in flow_lm_main input order (K, V, step for layers 0..5):
    i32 ndims
    i64 shape[ndims]     K/V: [1, P, 16, 64]   step: [1]
    i32 onnx_type        K/V: 10 (float16)     step: 7 (int64)
    i64 data_bytes
    u8  data[data_bytes]
```

`P` = number of voice positions (equal to the `step` value); 145 for michael. K/V are cut to P positions; `restore_from_disk`
expands them to 1000.

**BOS before voice: already inside.** Upstream `michael.safetensors` is not audio and not an embedding. It is the
FlowLM KV cache (`transformer.layers.N.self_attn/cache` f32 [2,1,P,16,64] and `/offset`) after the pass over
`[bos_before_voice, voice prompt]`. The `.kv` is the same data in f16. The runtime must not add a BOS.
pocket-tts does nothing else with BOS-before-voice at generation time.

Load path (replaces Tier 1-3 of `make_gen` for this voice):
1. `load_from_disk(voices/<stem>.kv)`, then `main_runner_->restore_from_disk(ds)`, then `take_snapshot()`. Keep
   the snapshot by voice name. Do not use `voice_hash`, it needs the `.emb` tensor.
2. For each text chunk: the cached `LatentGen` constructor (restore snapshot, text pass).

`take_snapshot()` finds the cache by the literal size 1000. That still holds for flow_lm_main.

## 4. Decoder: at most 16 frames per call

Each latent frame writes 16 positions in the decoder's circular cache before attention reads it. Attention
needs 250 positions of context, so the cache must hold 250 + 16*F - 1 positions for F frames in one call. With
the old size (250), each call lost context. The new size (512) is exact up to F = 16. The default
`max_chunk_frames = 15` is fine, but e801e7d takes the **whole queue** once `gen_done` is set:

```cpp
int take = gen_done ? (int)queue.size() : std::min((int)queue.size(), want);   // can exceed 16: wrong audio
```

Cap it to `max_chunk_frames`, and cap `max_chunk_frames` itself to 16.

## 5. Generation defaults (pocket-tts 4.0.1, `english`)

| Setting | Value | Note |
|---|---|---|
| temperature | 0.3 (was 0.7) | noise std = sqrt(0.3) = 0.5477 |
| noise clamp | none | `0` in the port = off |
| LSD steps | 1 | |
| EOS threshold | -4.0 | `eos_logit > -4.0` |
| min frames before EOS | 6 (NEW) | an EOS on step 0..5 is ignored, not remembered |
| frames after EOS | 5 if the chunk has <= 4 words, else 3 | unchanged; the frame where EOS fires is the first of them |
| max frames per chunk | `ceil((tokens / 3.0 + 2.0) * 12.5)` (NEW) | tokens of this chunk; the port uses a fixed 500 |
| chunk size | 50 tokens | section 6 |
| fade-in | first 120 samples of each chunk x `i / 119` (NEW) | a fresh decoder state clicks |
| cross-fade between chunks | none | Python concatenates chunks |
| sample rate | 24000, 1920 samples per frame | unchanged |

Generation loop for one chunk: restore voice state -> text pass (token embeddings, S=0) -> step 0 with a NaN
latent -> each next step gets the previous latent (the raw flow output).

## 6. Text (english.yaml + `models/text_chunking.py`)

`prepare(text)`, run on the whole input first and then again on each chunk:
1. Strip. Replace `’` and `‘` with `'`. Collapse all whitespace to one space.
2. Regex `([.!?…])\s*[,;:]` -> `\1` (so `Hi?, she` -> `Hi? she`).
3. Count words (for frames after EOS).
4. Upper-case the first character.
5. Terminal punctuation. Closers are `" ' ” ’ ) ] »`. Let `core` = text without trailing closers and spaces.
   - core ends in `. ! ? …`, or is empty: leave the text alone
   - core ends in `, ; : - – —`: strip those and spaces, add `.`, then add the closers again
   - else: append `.` at the very end
6. **Do not** add the 8 spaces for short input (`pad_with_spaces_for_short_inputs: false`). **Do not** strip
   double quotes: 4.0.1 keeps them. The port does both today, and also adds punctuation in `tokenize()`
   (harmless after step 5).

`chunks = split(prepared, 50)`, on token ids, not characters:
1. Sentence-end ids = `encode(".!...?")` without its first id. Comma ids = `encode(",;:")` without its first id.
2. Cut before the first non-boundary token after a run of boundary tokens. Do not cut between
   `<digit>.` and `<digit>` (decimals).
3. A sentence over 50 tokens: encode its decoded, stripped text again and cut it the same way at comma ids (no
   decimal rule). If that gives only one part, keep the sentence whole.
4. Merge greedily: join neighbours with `" "` while the sum of token counts is <= 50. Strip each chunk.

There is no abbreviation rule: 4.0.1 cuts after `Dr.`, and the greedy merge usually joins it again.

## 7. Reference implementation

The earlier solo thread (stopped when this team started) has an uncommitted runtime patch that does all of the above:
`/home/mykha/swarm/ptt-2026-10/ref/prev-runtime.patch` (against e801e7d). It was built, and it logged chunks and
token ids equal to Python on its test cases. I built nothing new, but its existing binary loads these models and `michael.kv` and speaks the
bench paragraph (mixed and FP32). Use it, or parts of it, as you decide.
It can also read `bos_before_voice.bin` for cloning; that file is not shipped, and the patch works without it.

## 8. Precision notes

- FP32 main + flow + decoder match stock pocket-tts: same EOS step in 21 of 21 chunks with forced latents.
- The INT8 decoder has about 21 dB SNR against stock, and on brick (no VNNI) it is **not faster** than FP32 (89 ms vs
  88 ms for 15 frames, 2 threads). It saves 19 MB. Please keep decoder precision selectable apart from the flow head,
  so that C can compare `FP32 main + INT8 flow + FP32 decoder`. ARM speed is not measured.
- The INT8 flow head is about 2x faster (0.8 ms vs 1.75 ms per step).
- With the same noise, frame counts differ between mixed and FP32 by a few frames. That is normal sampling
  variation, not an error.
- pocket-tts 4.0.1 breaks with `tokenizers` 1.x. For a Python reference, pin `tokenizers==0.23.2`.
