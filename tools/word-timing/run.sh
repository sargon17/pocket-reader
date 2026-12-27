#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O -target arm64-apple-macos26.0 "$root"/ReaderCore/Sources/ReaderCore/{Text,Timing}.swift \
    "$root"/Sources/PocketReader/Books/Silences.swift "$root"/tools/word-timing/*.swift -o "$tmp/benchmark"
"$tmp/benchmark"
