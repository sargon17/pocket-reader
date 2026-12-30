// node --test site/test/*.test.mjs   (the speech test needs scripts/build-web.sh, and is skipped without it)
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import test from "node:test";
import { Engine, prepare, readVoice } from "../public/read/js/engine.js";
import { makeTokenizer } from "../public/read/js/tokenizer.js";
import { chunks, focusIndex, sentences, silences, tokens, wordStarts } from "../public/read/js/words.js";
import worker, { publicAddress, xStatus } from "../src/worker.js";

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
