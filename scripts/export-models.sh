#!/bin/bash
# Exports the english_2026-10 ONNX models and voice states with tools/export_onnx.py
# (pocket-tts 4.0.1, ungated weights, no token) into
#   ~/Library/Caches/PocketReader-build/english_2026-10/
#     flow_lm_main.onnx flow_lm_flow_int8.onnx mimi_decoder_int8.onnx text_conditioner.onnx tokenizer.model
#     voices/michael.kv  voices/<id>.kv for every id passed as an argument
#     flow_lm_main_fp32.onnx  the exporter's main model; tools/shrink_model.py makes flow_lm_main.onnx of it
#
#   scripts/export-models.sh                  # models + michael
#   scripts/export-models.sh alba marius      # ...and these voices too
#   VALIDATE=1 scripts/export-models.sh       # also run the exporter's validation (several minutes)
#
# Prints the export folder on the last line. The models are checked against
# models/english_2026-10.sha256 (the files the app ships); if they already match, the export is skipped.
# Needs uv (https://docs.astral.sh/uv/). Models are not in git.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="$PWD"

CACHE="$HOME/Library/Caches/PocketReader-build"
DIR="$CACHE/english_2026-10"
VENV="$CACHE/venv"
SHA="$REPO/models/english_2026-10.sha256"
MODEL_FILES=(flow_lm_main.onnx flow_lm_flow_int8.onnx mimi_decoder_int8.onnx text_conditioner.onnx tokenizer.model)
# The exporter's FP32 main model. Caches from before the 8-bit model hold it as flow_lm_main.onnx.
FP32_MAIN_SHA=c254cd1908636d25ab66045ddb7193daa1fb4cf254a402b6d3169973bca148fc
VOICES=(michael "$@")

for v in "${VOICES[@]}"; do
  [[ "$v" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "error: bad voice id: $v" >&2; exit 2; }
done
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
if [ -f "$DIR/flow_lm_main.onnx" ] && [ ! -f "$DIR/flow_lm_main_fp32.onnx" ] && [ "$(sha "$DIR/flow_lm_main.onnx")" = "$FP32_MAIN_SHA" ]; then
  mv "$DIR/flow_lm_main.onnx" "$DIR/flow_lm_main_fp32.onnx"
fi
checksums_match() { [ -f "$DIR/voices/michael.kv" ] && (cd "$DIR" && shasum -a 256 -c "$SHA" >/dev/null 2>&1); }
MISSING=()
for v in "${VOICES[@]}"; do [ -f "$DIR/voices/$v.kv" ] || MISSING+=("$v"); done

if checksums_match && [ "${#MISSING[@]}" -eq 0 ]; then
  echo "Models in $DIR match models/english_2026-10.sha256: skipping the export"
  echo "$DIR"
  exit 0
fi

command -v uv >/dev/null 2>&1 || { echo "error: uv not found (brew install uv)" >&2; exit 1; }

# Pinned: the checksums depend on the exact torch / onnx versions.
REQUIREMENTS=("pocket-tts==4.0.1" "tokenizers<1" "torch==2.16.0" "onnx==1.24.0" "onnxruntime==1.32.0"
              "onnxscript==0.7.2" "beartype")
REQ_STAMP="$VENV/.requirements"
if [ "$(cat "$REQ_STAMP" 2>/dev/null)" != "${REQUIREMENTS[*]}" ]; then
  echo "Creating the export venv in $VENV"
  rm -rf "$VENV"
  uv venv "$VENV" --python 3.12
  uv pip install --python "$VENV/bin/python" --torch-backend cpu "${REQUIREMENTS[@]}"
  echo "${REQUIREMENTS[*]}" > "$REQ_STAMP"
fi

# Writes the 8-bit main model from the FP32 one.
shrink_main() {
  echo "Storing the main model in 8-bit blocks (tools/shrink_model.py)"
  "$VENV/bin/python" -W ignore "$REPO/tools/shrink_model.py" "$DIR/flow_lm_main_fp32.onnx" "$DIR/flow_lm_main.onnx.tmp" 2>/dev/null
  mv "$DIR/flow_lm_main.onnx.tmp" "$DIR/flow_lm_main.onnx"
}

export HF_HOME="$CACHE/hf"
export PYTHONWARNINGS=ignore
EXPORT=("$VENV/bin/python" -W ignore "$REPO/tools/export_onnx.py")
VALIDATE_FLAGS=(--no-validate)
[ "${VALIDATE:-0}" = "1" ] && VALIDATE_FLAGS=()

if ! checksums_match && [ -f "$DIR/flow_lm_main_fp32.onnx" ] && [ "$(sha "$DIR/flow_lm_main_fp32.onnx")" = "$FP32_MAIN_SHA" ]; then
  shrink_main
fi
if checksums_match; then
  echo "Models in $DIR match models/english_2026-10.sha256: skipping the model export"
else
  echo "Exporting the models into $DIR"
  TMP="$DIR.tmp"
  rm -rf "$TMP"
  "${EXPORT[@]}" --output-dir "$TMP" --voices-dir "$TMP/voices" --voice michael "${VALIDATE_FLAGS[@]}"
  # The app ships five of the files the exporter writes (the FP32 flow head and decoder stay out).
  rm -rf "$DIR"; mkdir -p "$DIR"
  mv "$TMP/flow_lm_main.onnx" "$DIR/flow_lm_main_fp32.onnx"
  for f in "${MODEL_FILES[@]}"; do [ "$f" = flow_lm_main.onnx ] || mv "$TMP/$f" "$DIR/"; done
  mv "$TMP/voices" "$DIR/voices"
  rm -rf "$TMP"
  shrink_main
  if ! (cd "$DIR" && shasum -a 256 -c "$SHA"); then
    echo "error: the export does not match models/english_2026-10.sha256." >&2
    echo "       Same torch/onnx versions? If the exporter changed on purpose, update the checksum file." >&2
    exit 1
  fi
fi

MISSING=()
for v in "${VOICES[@]}"; do [ -f "$DIR/voices/$v.kv" ] || MISSING+=("$v"); done
if [ "${#MISSING[@]}" -gt 0 ]; then
  echo "Exporting voices: ${MISSING[*]}"
  # --validate-only --no-validate: load the model, write the voices, export nothing else.
  "${EXPORT[@]}" --output-dir "$CACHE/voice-scratch" --voices-dir "$DIR/voices" --voice "${MISSING[@]}" \
    --validate-only --no-validate
  rm -rf "$CACHE/voice-scratch"
fi
echo "$DIR"
