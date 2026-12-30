// node --test site/test/*.test.mjs   (the speech test needs scripts/build-web.sh, and is skipped without it)
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import test from "node:test";
import { Engine, prepare, readVoice } from "../public/read/js/engine.js";
import { findGraphics } from "../public/read/js/graphics.js";
import { makeTokenizer } from "../public/read/js/tokenizer.js";
import { chunks, focusIndex, sentences, silences, tokens, wordStarts } from "../public/read/js/words.js";
import { askedLink, cleanLink, readerPath, xPost, xStatus } from "../public/read/js/links.js";
import { canDraw, cardSvg, pagePreview, xPreview } from "../src/preview.js";
import { checked } from "../src/speech.js";
import { serverPieces } from "../public/read/js/player.js";
import worker, { publicAddress } from "../src/worker.js";

const texts = text => tokens(text).map(token => token.text);

test("words split as in ReaderCore", () => {
  assert.deepEqual(texts("One two — three"), ["One", "two —", "three"]);
  assert.deepEqual(texts("yes—no"), ["yes—", "no"]);
  assert.deepEqual(texts("a state-of-the-art thing"), ["a", "state-", "of-the-", "art", "thing"]);
  assert.deepEqual(texts("well-known"), ["well-known"]);
  for (const token of tokens("  An  “odd”   line — here. ")) assert.equal("  An  “odd”   line — here. ".slice(token.start, token.end), token.text);
});

test("sentences keep abbreviations and decimals whole", () => {
  const text = "Dr. Moore paid 4.50 to J. Smith. Was it true? Yes.";
  assert.deepEqual(sentences(text).map(at => text.slice(at, at + 3)), ["Dr.", "Was", "Yes"]);
});

test("pieces cover the text, in order, within the limit", () => {
  const text = "A short one. " + "This sentence has a clause, and then another clause, and it goes on for quite a while without any end in sight, ".repeat(3) + "until here. Done.";
  const list = chunks(text, 0, 180, 100);
  assert.equal(list.map(c => text.slice(c.start, c.end)).join(""), text);
  assert.ok(list[1].end <= 240 && list.every(c => c.end - c.start <= 216));
  assert.equal(chunks(text, 13)[0].start, 13);
  assert.ok(chunks("x".repeat(1000)).length > 1);
});

test("the focus letter", () => assert.deepEqual(["a", "word", "“reading”", "extraordinary"].map(focusIndex), [0, 1, 3, 3]));

test("silences pin the words after them", () => {
  const samples = Float32Array.from({ length: 48000 }, (_, i) => i > 19200 && i < 28800 ? 0 : Math.sin(i / 5));
  const [pause] = silences(samples);
  assert.ok(Math.abs(pause.start - 0.8) < 0.02 && Math.abs(pause.end - 1.2) < 0.02);
  const starts = wordStarts(["Hello", "there.", "Good", "morning."], 2, [pause]);
  assert.equal(starts[2], pause.end);
  assert.ok(starts.every((at, i) => !i || at > starts[i - 1]));
});

test("text is prepared as in pocket_tts.cpp", () => {
  assert.equal(prepare("hello there").text, "Hello there.");
  assert.equal(prepare("“Is it?”, she  said,").text, "“Is it?”, she said.");
  assert.equal(prepare("Really?, yes!").text, "Really? yes!");
  assert.equal(prepare("(an aside,)").text, "(an aside.)");
  assert.deepEqual([prepare("One two").tail, prepare("One two three four five").tail], [5, 3]);
});

test("only public https addresses", () => {
  assert.equal(publicAddress("https://example.com/a?b=c").href, "https://example.com/a?b=c");
  for (const bad of ["http://example.com", "https://127.0.0.1/", "https://[::1]/", "https://localhost/", "https://a.internal/",
    "https://example.com:8080/", "https://me:pw@example.com/", "https://0x7f000001/", "file:///etc/passwd", "nonsense"]) {
    assert.throws(() => publicAddress(bad), { message: "address" }, bad);
  }
  assert.match(readFileSync(new URL("../public/_headers", import.meta.url), "utf8"), new RegExp("connect-src [^;]*" + new URL(xPost("1")).origin));
  assert.equal(xStatus(new URL("https://x.com/someone/status/123")), "123");
  assert.equal(xStatus(new URL("https://notx.com/someone/status/123")), null);
});

test("the proxy answers only its own page, follows safe redirects and guards what it returns", async t => {
  const ask = (url, site = "same-origin") => worker.fetch(new Request("https://reader.example/read/api/article?url=" + encodeURIComponent(url), { headers: { "Sec-Fetch-Site": site } }), {});
  const pages = {
    "https://a.example.com/": () => new Response("<p>hi</p>", { headers: { "Content-Type": "text/html; charset=utf-8" } }),
    "https://a.example.com/moved": () => new Response(null, { status: 301, headers: { Location: "/" } }),
    "https://a.example.com/inside": () => new Response(null, { status: 302, headers: { Location: "https://10.0.0.1/" } }),
    "https://a.example.com/pdf": () => new Response("x", { headers: { "Content-Type": "application/pdf" } }),
    "https://a.example.com/huge": () => new Response(new Uint8Array(4_000_001), { headers: { "Content-Type": "text/html" } })
  };
  t.mock.method(globalThis, "fetch", async url => pages[url]());
  const moved = await ask("https://a.example.com/moved");
  assert.equal(moved.headers.get("X-Source-Url"), "https://a.example.com/");
  assert.equal(moved.headers.get("Content-Type"), "application/octet-stream");
  assert.match(moved.headers.get("Content-Security-Policy"), /sandbox/);
  assert.equal((await ask("https://a.example.com/", "cross-site")).status, 403);
  assert.equal((await ask("https://a.example.com/inside")).status, 400);
  assert.equal((await ask("https://reader.example/read/")).status, 400);
  assert.equal((await (await ask("https://a.example.com/pdf")).json()).error, "type");
  assert.equal((await ask("https://a.example.com/huge")).status, 413);
});

test("article addresses are short, and lead back to the same article", () => {
  assert.equal(readerPath("https://x.com/bholmesdev/status/2138010573598032078?s=46&t=2Ht7_n"), "/read/x.com/bholmesdev/status/2138010573598032078");
  assert.equal(readerPath("https://a.com/p?id=5&utm_source=x&s=1#part"), "/read/a.com/p?id=5&s=1");
  for (const link of ["https://a.com/", "https://a.com/b/?q=a%20b&c", "https://en.wikipedia.org/wiki/Caf%C3%A9_(film)", "https://web.archive.org/web/2020/https://a.com/b",
    "https://a.com/b%2Fc", "https://a.com/?url=https://b.com/", "https://a.com/read/", "https://a.com/x?u=//b"]) {
    assert.equal(askedLink("https://reader.example" + readerPath(link)), cleanLink(link), link);
  }
  assert.equal(askedLink("https://reader.example/read/https:/a.com/b?c=d"), "https://a.com/b?c=d");
  assert.equal(askedLink("https://reader.example/read/"), null);
  assert.equal(askedLink("https://reader.example/read/nothing"), null);
});

test("a page's own title, author and picture", () => {
  const page = pagePreview(`<head><!-- <meta property="og:title" content="No"> --><title>T</title><meta content='Lighthouse &amp; sea &#8211; Wikipedia' property="og:title">
    <meta name=author content="A > B"><meta name="description" content="One
    two"><meta property="og:image" content="/i.png"></head>`, "https://en.wikipedia.org/wiki/L");
  assert.deepEqual(page, { title: "Lighthouse & sea", author: "A > B", site: "en.wikipedia.org", summary: "One two", image: "https://en.wikipedia.org/i.png" });
  assert.equal(pagePreview("<title>Well - known</title>", "https://a.com/").title, "Well - known");
  assert.equal(pagePreview("<title>Web Vitals | Articles | web.dev</title>", "https://web.dev/").title, "Web Vitals");
  assert.equal(pagePreview("<p>nothing</p>", "https://a.com/"), null);
  assert.equal(xPreview('{"tweet":{"text":"only a post"}}'), null);
});

test("the card holds any title", () => {
  assert.ok(canDraw("It’s 5 € — “ok” 🚀") && canDraw("Привіт") && !canDraw("日本語") && !canDraw("🚀"));
  for (const title of ["Go", "a".repeat(200), "word ".repeat(60), "<script>&"]) {
    const svg = cardSvg({ title, author: "", site: "a.com" });
    assert.ok(!/NaN|undefined|<script/.test(svg), title);
    assert.ok([...svg.matchAll(/<text x="600" y="([\d.]+)"/g)].every(([, y]) => y > 60 && y < 460), title);
  }
});

test("shared links carry the article's preview, and people do not wait for it", async t => {
  const html = readFileSync(new URL("../public/read/index.html", import.meta.url), "utf8");
  const env = { ASSETS: { fetch: async () => new Response(html, { headers: { "Content-Type": "text/html", "Content-Security-Policy": "x" } }) } };
  let asked = 0;
  t.mock.method(globalThis, "fetch", async () => { asked++; return new Response(`<title>"Hi" <b>$& there</title>`, { headers: { "Content-Type": "text/html" } }); });
  const get = headers => worker.fetch(new Request("https://reader.example/read/a.com/b?utm_source=x", { headers }), env, {});
  assert.equal(await (await get({ "Sec-Fetch-Mode": "navigate", "User-Agent": "Mozilla/5.0 Safari" })).text(), html);
  assert.equal(asked, 0);
  const shared = await get({ "User-Agent": "SkypeUriPreview" }), text = await shared.text();
  assert.equal(shared.headers.get("Content-Security-Policy"), "x");
  assert.match(text, /property="og:title" content="&#34;Hi&#34; &#60;b&#62;\$&#38; there"/);
  assert.match(text, /property="og:image" content="https:\/\/reader.example\/read\/api\/card\?url=https%3A%2F%2Fa.com%2Fb"/);
  assert.match(text, /property="og:url" content="https:\/\/reader.example\/read\/a.com\/b"/);
});

test("everyone asks the server for the same pieces, and every word is in one", () => {
  const make = (kind, text, first) => ({ kind, text, words: tokens(text).map(({ start, end }, i) => ({ start, end, index: first + i })) });
  const heading = make("heading", "A title", 0), body = make("paragraph", "One sentence is here. ".repeat(30).trim(), 2);
  const pieces = [...serverPieces([heading, body])];
  assert.deepEqual(pieces.flatMap(piece => piece.words.map(word => word.index)), [...heading.words, ...body.words].map(word => word.index));
  assert.ok(pieces.every(piece => piece.text.length <= 216 && tokens(piece.text).length === piece.words.length));
  assert.deepEqual([pieces[0].quiet, pieces[1].quiet, pieces.at(-1).quiet], [0.45, 0, 0.3]);
});

test("speech is stored under its text, asked for once, and refused to strangers", async () => {
  const [a, b, c] = await Promise.all([checked({ text: "Hi.", urgency: 0 }), checked({ text: "Hi.", urgency: 99 }), checked({ text: "Hi.", quiet: 0.3 })]);
  assert.ok(a.key === b.key && a.key !== c.key && b.urgency === 9);
  for (const bad of [null, {}, { text: " " }, { text: "x".repeat(301) }, { text: "x", quiet: 9 }]) assert.equal(await checked(bad), null);

  const bucket = new Map(), asked = [];
  const env = { SPEAKER_KEY: "secret", SPEECH: { get: async key => bucket.get(key) }, SPEAKER: { idFromName: name => name, get: () => ({
    speak: async piece => { asked.push(piece.text); return piece.text === "Away." ? { error: "away" } : { audio: new Uint8Array([1]), starts: "0.10" }; },
    prepare: async pieces => asked.push(pieces.length)
  }) } };
  const post = (path, body, site = "same-origin") => worker.fetch(new Request("https://reader.example/read/api/" + path, { method: "POST", headers: { "Sec-Fetch-Site": site }, body: JSON.stringify(body) }), env, {});
  const made = await post("speech", { text: "Hi." });
  assert.deepEqual([made.status, made.headers.get("X-Starts"), made.headers.get("Content-Type")], [200, "0.10", "audio/mp4"]);
  bucket.set(a.key, { body: new Uint8Array([2]), customMetadata: { starts: "0.20" } });
  assert.equal((await post("speech", { text: "Hi." })).headers.get("X-Starts"), "0.20");
  assert.equal((await post("speech", { text: "Away." })).status, 503);
  assert.equal((await post("speech", { text: "Hi." }, "cross-site")).status, 403);
  assert.equal((await post("prepare", [{ text: "One." }, { text: "" }, { text: "Two." }])).status, 202);
  assert.equal((await post("prepare", Array(1501).fill({ text: "x" }))).status, 400);
  assert.deepEqual(asked, ["Hi.", "Away.", 2]);
  for (const key of ["", "Bearer undefined", "Bearer wrong"]) {
    assert.equal((await worker.fetch(new Request("https://reader.example/read/api/speaker", { headers: { Authorization: key, Upgrade: "websocket" } }), env, {})).status, 403);
  }
});

test("no WebGPU, no graphics chip: the processor speaks", async () => assert.equal(await findGraphics(), null));

test("without our computer, browsers make the speech and the site keeps the first one", async () => {
  const bucket = new Map(), env = { BROWSERS_SAVE: "yes", SPEECH: { get: async key => bucket.get(key), head: async key => bucket.get(key),
    put: async (key, body, about) => bucket.set(key, { body, ...about }) } };
  const send = async (path, body, to = env, extra = {}) => worker.fetch(new Request("https://x.test/read/api/" + path, { method: "POST", body, headers: { "Sec-Fetch-Site": "same-origin", ...extra } }), to);
  const give = (audio, to, starts = "0.10") => {
    const form = new FormData();
    form.set("piece", JSON.stringify({ text: "Hi.", quiet: 0 })), form.set("starts", starts), form.set("audio", new Blob([audio]));
    return send("save", form, to, { "Content-Length": "500" });
  };
  const missing = await send("speech", JSON.stringify({ text: "Hi." }));
  assert.deepEqual([missing.status, await missing.json()], [503, { error: "away" }]);
  assert.equal((await send("speech", JSON.stringify({ text: "Hi.", saved: true }))).status, 404);
  assert.equal((await give("<html>not a sound")).status, 400);
  assert.equal((await give("RIFF0000WAVEfirst", env, "x")).status, 400);
  assert.equal((await give("RIFF0000WAVEfirst", { ...env, BROWSERS_SAVE: undefined })).status, 404);
  assert.equal((await give("RIFF0000WAVEfirst")).status, 204);
  assert.equal((await give("RIFF0000WAVEother")).status, 204);
  const kept = await send("speech", JSON.stringify({ text: "Hi." }));
  assert.deepEqual([kept.headers.get("Content-Type"), kept.headers.get("X-Starts"), await kept.text()], ["audio/wav", "0.10", "RIFF0000WAVEfirst"]);
  const both = JSON.stringify([{ text: "Hi.", quiet: 0 }, { text: "New." }]);
  assert.deepEqual(await (await send("saved", both)).json(), { saves: true, kept: "10" });
  assert.deepEqual(await (await send("saved", both, {})).json(), { saves: false, kept: "" });
});

const vendor = new URL("../public/read/vendor/", import.meta.url);
test("the converted model speaks", { skip: !existsSync(vendor) }, async () => {
  const manifest = JSON.parse(readFileSync(new URL("models/manifest.json", vendor)));
  const bytes = name => new Uint8Array(Buffer.concat(manifest[name].parts.map(part => readFileSync(new URL("models/" + part, vendor)))));
  const ort = await import(new URL("ort/ort.wasm.min.mjs", vendor));
  Object.assign(ort.env.wasm, { numThreads: 1, wasmBinary: readFileSync(new URL("ort/ort-wasm-simd-threaded.wasm", vendor)) });
  const encode = makeTokenizer(JSON.parse(new TextDecoder().decode(bytes("tokenizer"))));
  const models = { main: bytes("main"), flow: bytes("flow"), text: bytes("text"), decoder: bytes("decoder") };
  const engine = await Engine.load(ort, models, readVoice(bytes("voice").slice().buffer), encode);
  const samples = await engine.speak("The last keeper left in 1987.");
  assert.ok(samples.length > 24000 && samples.length < 24000 * 6, samples.length / 24000 + " s");
  assert.ok(samples.reduce((max, v) => Math.max(max, Math.abs(v)), 0) > 0.1);
  assert.equal(await engine.speak("Never heard.", async () => false), null);
});
