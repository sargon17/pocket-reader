# Adaptive word timing experiment

Run on Apple Silicon with macOS 26 or later and Xcode. From a directory with 20 sentences in
`texts` (one per line) and matching `0.pcm` through `19.pcm` (mono Float32 LE, 24 kHz),
run `/path/to/tools/word-timing/run.sh > adaptive.jsonl`. Apple may download its en-US asset.
This executable does not link TinyASR or change the reader's timing engine.

Use `python3 /path/to/tools/word-timing/score.py mms.out adaptive.jsonl` with the same audio
timed by the MMS Q4_K harness. Each MMS line contains space-separated pass, zero-based clip,
seconds and word:start pairs. Pass zero warms up the models. The script pools passes 1–3,
measures absolute deviation from MMS and reports the nearest-rank 95th percentile.
Only MMS-timed words count. MMS omits numbers. The Apple and blend rows require a matching
recognized word. Compare these with the adaptive matched row. Clips 10–19 include numbers,
abbreviations and short commands. The first 10 are conversational English.

The +80 ms Apple offset comes from the original Michael recordings. Each chunk uses a fresh
SpeechAnalyzer. Total timing includes conversion and finalization but excludes initial asset
installation, synthesis and disk reads. Processing includes silence detection and interpolation.
