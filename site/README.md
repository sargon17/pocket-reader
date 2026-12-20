# Pocket Reader download page

Static page for https://pocket-reader.tymofyeyev.com, served by Cloudflare Workers (static assets only).

- `public/index.html`: the whole page (inline CSS and JS), including the live interactive Word Reader demo. Copy and creative brief: see `CONTENT.md`.
- `demo.txt`: the script for the voice and Word Reader demo.
- `public/assets/demo.m4a`: the demo recording, rendered by the app's own engine with Michael (CLI, `--precision mixed`), leading silence trimmed.
- `public/assets/og.png`: share image (1200×630).

## Swapping the demo recording

Only two things need to change:

1. Replace `public/assets/demo.m4a` with the new recording.
2. Update the `DEMO_WORDS` array (`[word, startSeconds]` pairs from Pocket Reader's aligner) in `public/index.html`.

Everything else — the selectable passage, sentence boundaries for "Back one sentence", the initial still word, and the progress bar — is derived automatically from `DEMO_WORDS` and the audio duration.

## Deploy

Needs `wrangler login` to the Cloudflare account that holds `tymofyeyev.com`:

```bash
cd site && npx wrangler@latest deploy
```

When you release a new version, update the version, download size, and DMG links in `public/index.html`.
