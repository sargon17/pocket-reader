#!/bin/bash
# Headless PNGs of the window: preview/snap.sh OUTDIR [scene...]  (default: the reading fixture at 720, 900, 1400, light and dark).
# Needs a debug build of the preview (cargo build, in this directory): release builds leave out --snap.
set -euo pipefail
cd "$(dirname "$0")"
OUT=${1:?out dir}; shift
SCENES=${*:-reading}
mkdir -p "$OUT"
export PR_BOOK=${PR_BOOK:-$PWD/book.txt} PR_COVER=${PR_COVER:-$PWD/cover.png} PR_AT=${PR_AT:-40000}
for scene in $SCENES; do
  for size in 720x480 900x600 1400x800; do
    for theme in light dark; do
      ./target/debug/pocket_reader_ui_preview --snap "$OUT/$scene-$size-$theme.png" --scene "$scene" --size "$size" --scale 2 --theme "$theme" --settle 2>&1 | grep -v '^font' || true
    done
  done
done
