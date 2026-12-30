# Pocket Reader download page and web reader

https://pocket-reader.tymofyeyev.com, served by Cloudflare Workers: static files, and one small Worker for the web reader.

- `public/index.html`: the whole page (inline CSS and JS), including the live interactive Word Reader demo. Copy and creative brief: see `CONTENT.md`.
- `demo.txt`: the script for the voice and Word Reader demo.
- `public/assets/demo.m4a`: the demo recording, rendered by the app's own engine with Michael (CLI, `--precision mixed`), leading silence trimmed.
- `public/assets/og.png`: share image (1200×630).

## Web reader (`/read/`)

Paste a link to an article and it is read aloud, with the word being spoken in the accent colour. `/read/` followed by
the article's address (`/read/paulgraham.com/writing44.html`) opens it directly, so that is what people share. `js/links.js` makes
and reads these addresses; `/read/?url=<link>` works too.

- **Speech comes from our own computer** (`speaker/`), a piece of one or two sentences at a time, and is kept in the R2 bucket
  `pocket-reader-speech` for 30 days. A piece is stored under a hash of its text, so the sound always matches the page. The computer
  holds a WebSocket open to the Durable Object in `src/speaker.js`: it needs no open port, and any computer that runs
  `speaker/speaker.mjs` can take over. The page gets the first pieces before Play; "Copy link to listen" prepares the whole article.
- **Without that computer the visitor's browser makes the speech**, with the same model on ONNX Runtime's WebAssembly build.
  `js/engine.js` is the generation loop of `third_party/PocketTTS.cpp` and runs in both places; `js/words.js` has the word rules of `ReaderCore`.
- **`src/worker.js`** fetches the article and its pictures, because browsers may not read other sites' pages. It answers only
  requests from our own page, with the address rules of `ArticleNetwork.swift` and a limit for each visitor.
- **Link previews.** Chat apps get the article's title and summary in the page's head, and a picture drawn from the title
  (`src/preview.js`, `src/draw.js`), cached for a week. Teams shows only the middle square, so the title stays inside it. The font
  is Inter (OFL), cut by `tools/card_fonts.py`; titles in other scripts use the article's own picture.
- **Threads** need the two `Cross-Origin-…` headers in `public/_headers`. Without them the voice uses one thread.
- **`public/read/vendor/`** is not in git. `scripts/build-web.sh` makes it from the exported models (`scripts/export-models.sh`):
  113 MB in parts under Cloudflare's 25 MiB limit. `tools/web_model.py` says what it changes in the models, and why.

```bash
scripts/build-web.sh                         # once, and after a model change
node --test site/test/*.test.mjs             # rules, proxy, and one spoken sentence
cd site && npm ci && npx wrangler@latest dev           # http://localhost:8787/read/
```

The voice on this computer (Linux, Node 22, FFmpeg):

```bash
scripts/install-speaker.sh                                                    # installs and starts the service
journalctl --user -u pocket-reader-speaker -f                                 # what it makes, and how fast
# To try changes without the live site: put SPEAKER_KEY=x in site/.dev.vars, run `wrangler dev`, and
(cd speaker && npm ci && SPEAKER_KEY=x SITE=ws://localhost:8787/read/api/speaker node speaker.mjs)
```

A listener who asks for a new sentence waits about a second on a Ryzen 4650GE: 0.6 s for a short one, 1.1 s for the longest.
It needs about 1 GB of memory, so it cannot run in a Worker (128 MB). A Cloudflare Container could run it.

## Swapping the demo recording

Only two things need to change:

1. Replace `public/assets/demo.m4a` with the new recording.
2. Update the `DEMO_WORDS` array (`[word, startSeconds]` pairs from Pocket Reader's aligner) in `public/index.html`.

The first word and the sentences for "Back one sentence" come from `DEMO_WORDS`.

## Deploy

Needs `wrangler login` to the Cloudflare account that holds `tymofyeyev.com`:

```bash
scripts/build-web.sh   # the web reader has no voice without it
cd site && npm ci && npx wrangler@latest deploy
```

When you release a new version, update the download size and the DMG links in `public/index.html`.
