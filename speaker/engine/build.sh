#!/bin/bash
# Builds the engine: speaker/engine/build.sh <output>. Needs GCC, glslc (package shaderc) and the Vulkan loader.
set -euo pipefail
OUT="$(realpath -m "$1")"
cd "$(dirname "$0")"
HEADERS="${XDG_CACHE_HOME:-$HOME/.cache}/pocket-reader/vulkan-headers"
if [ -f /usr/include/vulkan/vulkan.h ]; then INCLUDE=(); else
  [ -d "$HEADERS" ] || git -c advice.detachedHead=false clone --quiet --depth 1 --branch v1.4.363 https://github.com/KhronosGroup/Vulkan-Headers "$HEADERS"
  INCLUDE=(-isystem "$HEADERS/include")
fi
for shader in *.comp; do glslc -O --target-env=vulkan1.2 -mfmt=c "$shader" -o "${shader%.comp}.inc"; done
g++ -std=c++20 -O3 -march=x86-64-v3 -ffast-math -fno-finite-math-only -Wall -Wextra -Wno-missing-field-initializers -pthread "${INCLUDE[@]}" engine.cpp -o "$OUT.new" -lvulkan
mv "$OUT.new" "$OUT"
