#!/bin/bash
# bench-sherpa.sh <sherpa bin dir> <fp32 model dir> <int8 model dir> <reference wav> <out dir> <runs>
# One CLI process per take: load + reference encoding + generation. Prints one JSON line per take.
set -euo pipefail
BIN=$1; F=$2; I=$3; REF=$4; OUT=$5; RUNS=$6
TXT=$(cd "$(dirname "$0")/../bench" && pwd)
mkdir -p "$OUT"
for prec in int8 mixed fp32; do
  case $prec in
    int8)  MAIN=$I/lm_main.int8.onnx; FLOW=$I/lm_flow.int8.onnx; DEC=$I/decoder.int8.onnx ;;
    mixed) MAIN=$F/lm_main.onnx;      FLOW=$I/lm_flow.int8.onnx; DEC=$I/decoder.int8.onnx ;;
    fp32)  MAIN=$F/lm_main.onnx;      FLOW=$F/lm_flow.onnx;      DEC=$F/decoder.onnx ;;
  esac
  for th in 5 2; do for t in short paragraph five; do for r in $(seq 1 "$RUNS"); do
    wav=$OUT/sherpa-$prec-t$th-$t-$r.wav
    log=$( { /usr/bin/time -l "$BIN/sherpa-onnx-offline-tts" --num-threads=$th \
      --pocket-lm-main=$MAIN --pocket-lm-flow=$FLOW --pocket-decoder=$DEC \
      --pocket-encoder=$I/encoder.onnx --pocket-text-conditioner=$I/text_conditioner.onnx \
      --pocket-vocab-json=$I/vocab.json --pocket-token-scores-json=$I/token_scores.json \
      --reference-audio="$REF" --output-filename="$wav" "$(cat "$TXT/$t.txt")" ; } 2>&1 )
    el=$(grep -o 'Elapsed seconds: [0-9.]*' <<<"$log" | awk '{print $3}')
    du=$(grep -o 'Audio duration: [0-9.]*' <<<"$log" | awk '{print $3}')
    real=$(grep -E '^\s+[0-9.]+ real' <<<"$log" | awk '{print $1}')
    rss=$(grep 'maximum resident set size' <<<"$log" | awk '{print int($1/1048576)}')
    echo "{\"label\":\"sherpa-$prec\",\"threads\":$th,\"text\":\"$t\",\"run\":$r,\"process_s\":$real,\"generate_s\":$el,\"audio_s\":$du,\"rtf_x\":$(echo "scale=2;$du/$el"|bc),\"peak_rss_mb\":$rss}"
  done; done; done
done
