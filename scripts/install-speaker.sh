#!/bin/bash
# Installs the web reader's voice (speaker/) on this Linux computer as a user service, and starts it.
#
#   scripts/install-speaker.sh          # again after a change in speaker/, site/public/read/js/ or the models
#
# Needs Node 22, FFmpeg, and site/public/read/vendor (scripts/build-web.sh). The key is in ~/.config/pocket-reader/speaker.env,
# and the site must have the same one: cut -d= -f2- ~/.config/pocket-reader/speaker.env | (cd site && npx wrangler@latest secret put SPEAKER_KEY)
set -euo pipefail
cd "$(dirname "$0")/.."
HOME_DIR="$HOME/.local/share/pocket-reader-speaker"
KEY="$HOME/.config/pocket-reader/speaker.env"
UNIT="$HOME/.config/systemd/user/pocket-reader-speaker.service"
command -v ffmpeg >/dev/null || { echo "FFmpeg is missing" >&2; exit 1; }
[ -f site/public/read/vendor/models/manifest.json ] || { echo "Run scripts/build-web.sh first" >&2; exit 1; }

mkdir -p "$HOME_DIR/read/vendor" "$(dirname "$KEY")" "$(dirname "$UNIT")"
if [ ! -f "$KEY" ]; then (umask 077; echo "SPEAKER_KEY=$(openssl rand -hex 32)" > "$KEY"); echo "New key in $KEY: give it to the site too"; fi
cp speaker/*.mjs speaker/package.json speaker/package-lock.json "$HOME_DIR/"
rsync -a --delete site/public/read/js "$HOME_DIR/read/"
rsync -a --delete site/public/read/vendor/models "$HOME_DIR/read/vendor/"
echo '{ "type": "module" }' > "$HOME_DIR/read/package.json"
(cd "$HOME_DIR" && npm ci --silent)

cat > "$UNIT" <<UNIT
[Unit]
Description=Pocket Reader voice for the web reader
After=network-online.target

[Service]
Environment=READER=$HOME_DIR/read
EnvironmentFile=$KEY
ExecStart=$(command -v node) $HOME_DIR/speaker.mjs
Restart=always
RestartSec=5
Nice=5
MemoryMax=3G

[Install]
WantedBy=default.target
UNIT
systemctl --user daemon-reload
systemctl --user enable --quiet pocket-reader-speaker
systemctl --user restart pocket-reader-speaker
echo "Running. Log: journalctl --user -u pocket-reader-speaker -f"
