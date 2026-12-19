# Pocket Reader download page

Static page for https://pocket-reader.tymofyeyev.com, served by Cloudflare Workers (static assets only).

- `public/index.html`: the whole page (inline CSS and JS). Copy: see the plan in `CONTENT.md`.
- `public/assets/demo.m4a`: the demo sentence, rendered by the app's own engine with michael (CLI, `--precision mixed`), leading silence trimmed.
- `public/assets/og.png`: share image (1200×630).

Deploy (needs `wrangler login` to the Cloudflare account that holds tymofyeyev.com):

```bash
cd site && npx wrangler@latest deploy
```

When you release a new version, update the version, size and DMG links in `public/index.html`.
