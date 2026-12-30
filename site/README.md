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
  `speaker/speaker.mjs` can take over.
- **The voice is a C++ engine of our own** (`speaker/engine`). The model is larger than the processor's cache, so one sentence costs
  almost as much as 64: all sentences of an article share each read of the weights. The language model runs on the processor and the
  sound decoder on the graphics chip (Vulkan), which does the same work for a third of the power; without such a chip the processor
  does both. `tools/check_engine.py` compares it with Kyutai's own code.
- **The page** gets the first pieces before Play; Play and "Copy link to listen" prepare the whole article.
- **Without that computer the visitor's browser makes the speech**, with the same model. `js/words.js` has the word rules of `ReaderCore`.
  - With WebGPU and half precision (`shader-f16`) the graphics chip does all of it: `js/graphics.js`, a port of `speaker/engine`,
    makes four pieces at once. Before it speaks it compares a short example with Kyutai's own code. A chip that gets it wrong is
    not asked again; a chip that the system takes away is tried twice more.
  - Everywhere else ONNX Runtime's WebAssembly build runs it: `js/engine.js` is the generation loop of `third_party/PocketTTS.cpp`.
  - Chromium on Linux has WebGPU only with `--enable-unsafe-webgpu --enable-features=Vulkan --use-angle=vulkan`.
- **`src/worker.js`** fetches the article and its pictures, because browsers may not read other sites' pages. It answers only
  requests from our own page, with the address rules of `ArticleNetwork.swift` and a limit for each visitor.
- **Link previews.** Chat apps get the article's title and summary in the page's head, and a picture drawn from the title
  (`src/preview.js`, `src/draw.js`), cached for a week. Teams shows only the middle square, so the title stays inside it. The font
  is Inter (OFL), cut by `tools/card_fonts.py`; titles in other scripts use the article's own picture.
- **Threads** of the WebAssembly build need the two `Cross-Origin-…` headers in `public/_headers`. Without them the voice uses one thread.
- **`public/read/vendor/`** is not in git. `scripts/build-web.sh` makes it from the exported models (`scripts/export-models.sh`):
  parts under Cloudflare's 25 MiB limit. A browser with WebGPU downloads 118 MB (`tools/web_graphics.py`), the others 113 MB and
  ONNX Runtime. `tools/web_model.py` says what it changes in the models, and why.

```bash
scripts/build-web.sh                         # once, and after a model change
node --test site/test/*.test.mjs             # rules, proxy, and one spoken sentence
cd site && npm ci && npx wrangler@latest dev           # http://localhost:8787/read/
```

The voice on this computer (Linux, Node 22, FFmpeg, GCC, glslc, uv):

```bash
scripts/install-speaker.sh                                                    # installs and starts the service
journalctl --user -u pocket-reader-speaker -f                                 # what it makes, and how fast
# To try changes without the live site: put SPEAKER_KEY=x in site/.dev.vars, run `wrangler dev`, and
D=~/.local/share/pocket-reader-speaker; speaker/engine/build.sh $D/engine-new
SPEAKER_KEY=x SITE=ws://localhost:8787/read/api/speaker ENGINE=$D/engine-new WEIGHTS=$D/voice.bin node speaker/speaker.mjs
```

On a Ryzen 4650GE an article of 4200 words (24 minutes of speech) takes 18 to 26 s, and a new sentence 0.2 to 0.4 s, or about 1 s
while an article is being made on a busy computer. It needs up to 1 GB of memory.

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

A preview with its own address and bucket: `npx wrangler@latest deploy --config wrangler.preview.jsonc`. There speech comes from
the first of these that has it: the pieces the site keeps, the visitor's browser, our computer (through the live site's `Speaker`).
When an article opens, the page asks which pieces are kept, and compiles the shaders to learn whether this browser can make the
rest. After Play it makes the whole article, uploads it as WAV, and the site keeps it 30 days. Why a browser could not do it is in
the log: `npx wrangler@latest tail pocket-reader-preview`. Anyone can upload a sound for a text that has none yet, so
`BROWSERS_SAVE` is not for the live site as it is; without it, our computer goes first there and the browser is the last resort.

When you release a new version, update the download size and the DMG links in `public/index.html`.
