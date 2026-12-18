# Export english_2026-10 for PocketTTS.cpp

`export_onnx.py` is the exporter of [PocketTTS.cpp](https://github.com/VolgaGerm/PocketTTS.cpp) (e801e7d, MIT),
ported to [pocket-tts](https://github.com/kyutai-labs/pocket-tts) 4.0.1 (a922b91) and its default model
`english` (the same weights as `english_2026-10`). It also converts the michael voice to the runtime's `.kv` format.
It uses only the ungated repo `kyutai/pocket-tts-without-voice-cloning`, and it never sends a token.

## Run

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

## Output

| File | Content |
|---|---|
| `models/text_conditioner.onnx`, `flow_lm_main.onnx` | FP32 |
| `models/flow_lm_flow{,_int8}.onnx`, `mimi_decoder{,_int8}.onnx` | FP32 and INT8 |
| `models/tokenizer.model`, `models/model.cfg` | tokenizer, generation defaults |
| `voices/michael.kv` | FlowLM KV state after `[BOS, michael prompt]`, 145 positions, fp16 |

There is no Mimi encoder (its weights are gated) and no INT8 `flow_lm_main` (it drops words; `--int8-main`
builds it for a comparison).

## What changed against the port's exporter

- pocket-tts 4.x API, and the GELU of the transformer is now the tanh approximation (the port exports the exact GELU).
- BOS before voice is already in Kyutai's `michael.safetensors`, which is a KV cache and not audio. The
  exporter only changes its layout and casts it to fp16.
- The Mimi decoder cache has 512 positions (was 250). With 250, calls lost part of the attention context.
  The runtime must decode at most 16 frames per call.
- Validation also runs whole `generate_audio()` calls of unmodified pocket-tts against the ONNX files.
