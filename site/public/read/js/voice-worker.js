// Generates the speech off the main thread. In: { load }, { speak: { job, index, text } }, { stop }.
// Out: { progress, total }, { ready }, { spoken: { job, index, samples, starts } }, { failed }.
import * as ort from "../vendor/ort/ort.wasm.min.mjs";
import { Engine, readVoice } from "./engine.js";
import { makeTokenizer } from "./tokenizer.js";
import { silences, tokens, wordStarts } from "./words.js";

const VENDOR = new URL("../vendor/", import.meta.url);
const CACHE = "pocket-voice";
let engine, waiting = [], busy = false, current = 0;

/** A part of the voice, from this browser's storage when it is there. */
async function part(cache, name, onBytes) {
  const url = new URL("models/" + name, VENDOR).href;
  const kept = await cache?.match(url);
  const response = kept ?? await fetch(url);
  if (!response.ok) throw new Error("download");
  const chunks = [];
  for (let reader = response.body.getReader(), step; !(step = await reader.read()).done;) {
    chunks.push(step.value);
    onBytes(step.value.length);
  }
  const blob = new Blob(chunks);
  // Without storage (private windows, a full disk) the voice still works; it downloads again next time.
  if (!kept) await cache?.put(url, new Response(blob)).catch(() => {});
  return blob;
}

async function load() {
  const manifest = await (await fetch(new URL("models/manifest.json", VENDOR))).json();
  const cache = await self.caches?.open(CACHE).catch(() => undefined);
  const files = Object.entries(manifest), total = files.reduce((sum, [, file]) => sum + file.bytes, 0);
  let progress = 0, told = 0;
  const onBytes = bytes => {
    progress += bytes;
    if (progress - told > total / 200 || progress === total) postMessage({ progress: told = progress, total });
  };
  const data = {};
  await Promise.all(files.map(async ([name, file]) => {
    const parts = await Promise.all(file.parts.map(p => part(cache, p, onBytes)));
    data[name] = new Uint8Array(await new Blob(parts).arrayBuffer());
    if (data[name].length !== file.bytes) throw new Error("download");
  }));
  const names = new Set(files.flatMap(([, file]) => file.parts));
  for (const old of await cache?.keys() ?? []) if (!names.has(old.url.split("/").at(-1))) await cache.delete(old);

  ort.env.wasm.wasmPaths = new URL("ort/", VENDOR).href;
  // Threads need cross-origin isolation (site/public/_headers). More than 4 did not help.
  ort.env.wasm.numThreads = self.crossOriginIsolated ? Math.min(4, Math.max(1, navigator.hardwareConcurrency - 1)) : 1;
  const encode = makeTokenizer(JSON.parse(new TextDecoder().decode(data.tokenizer)));
  engine = await Engine.load(ort, data, readVoice(data.voice.buffer), encode);
  postMessage({ ready: true });
}

// A turn of the event loop between frames, so a { stop } message is heard. setTimeout would wait 4 ms each time.
const channel = new MessageChannel(), turns = [];
channel.port1.onmessage = () => turns.shift()();
const turn = () => new Promise(done => { turns.push(done); channel.port2.postMessage(0); });

async function work() {
  if (busy) return;
  busy = true;
  for (let next; (next = waiting.shift());) {
    const { job, index, text } = next;
    const samples = await engine.speak(text, async () => { await turn(); return job === current; });
    if (!samples) continue;
    const starts = wordStarts(tokens(text).map(token => token.text), samples.length / 24000, silences(samples));
    postMessage({ spoken: { job, index, samples, starts } }, [samples.buffer]);
  }
  busy = false;
}

const fail = error => { console.error(error); postMessage({ failed: error.message === "download" ? "download" : "voice" }); };

onmessage = ({ data }) => {
  if (data.load) load().catch(fail);
  if (data.stop) { current = 0; waiting = []; }
  if (data.speak) {
    if (data.speak.job !== current) { current = data.speak.job; waiting = []; }
    waiting.push(data.speak);
    work().catch(fail);
  }
};
