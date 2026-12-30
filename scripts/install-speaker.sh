#!/bin/bash
# Installs the web reader's voice (speaker/) on this Linux computer as a user service, and starts it.
#
#   scripts/install-speaker.sh          # again after a change in speaker/, site/public/read/js/ or the models
#
# Needs Node 22, FFmpeg, GCC, glslc, the Vulkan loader, uv, and site/public/read/vendor (scripts/build-web.sh).
# The key is in ~/.config/pocket-reader/speaker.env,
# and the site must have the same one: cut -d= -f2- ~/.config/pocket-reader/speaker.env | (cd site && npx wrangler@latest secret put SPEAKER_KEY)
set -euo pipefail
cd "$(dirname "$0")/.."
HOME_DIR="$HOME/.local/share/pocket-reader-speaker"
KEY="$HOME/.config/pocket-reader/speaker.env"
UNIT="$HOME/.config/systemd/user/pocket-reader-speaker.service"
for tool in ffmpeg g++ glslc uv; do command -v "$tool" >/dev/null || { echo "$tool is missing" >&2; exit 1; }; done
[ -f site/public/read/vendor/models/manifest.json ] || { echo "Run scripts/build-web.sh first" >&2; exit 1; }

mkdir -p "$HOME_DIR/read/vendor" "$(dirname "$KEY")" "$(dirname "$UNIT")"
if [ ! -f "$KEY" ]; then (umask 077; echo "SPEAKER_KEY=$(openssl rand -hex 32)" > "$KEY"); echo "New key in $KEY: give it to the site too"; fi
if [ ! -f "$HOME_DIR/voice.bin" ]; then
  VENV="$(mktemp -d)"
  trap 'rm -rf "$VENV"' EXIT
  uv venv --quiet --python 3.12 "$VENV"
  uv pip install --quiet --python "$VENV/bin/python" --torch-backend cpu "pocket-tts==4.0.1" "tokenizers<1" "torch==2.16.0"
  "$VENV/bin/python" -W ignore tools/voice_weights.py michael "$HOME_DIR/voice.bin.new"
  mv "$HOME_DIR/voice.bin.new" "$HOME_DIR/voice.bin"
fi
speaker/engine/build.sh "$HOME_DIR/engine"
cp speaker/speaker.mjs "$HOME_DIR/"
rsync -a --delete site/public/read/js "$HOME_DIR/read/"
rsync -a --delete --exclude 'graphics-*' site/public/read/vendor/models "$HOME_DIR/read/vendor/"
echo '{ "type": "module" }' > "$HOME_DIR/read/package.json"
rm -rf "$HOME_DIR"/{node_modules,package.json,package-lock.json,voice.mjs,decoder.mjs} # of the first version

cat > "$UNIT" <<UNIT
[Unit]
Description=Pocket Reader voice for the web reader
After=network-online.target

[Service]
Environment=READER=$HOME_DIR/read ENGINE=$HOME_DIR/engine WEIGHTS=$HOME_DIR/voice.bin
EnvironmentFile=$KEY
ExecStart=$(command -v node) $HOME_DIR/speaker.mjs
Restart=always
RestartSec=5
# Someone is waiting for the sound: it goes before builds and tests on a busy computer. It is idle otherwise.
CPUWeight=5000
MemoryMax=3G

[Install]
WantedBy=default.target
UNIT
systemctl --user daemon-reload
systemctl --user enable --quiet pocket-reader-speaker
systemctl --user restart pocket-reader-speaker
echo "Running. Log: journalctl --user -u pocket-reader-speaker -f"
