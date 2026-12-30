// Generates the speech off the main thread. In: { load }, { speak: { job, index, text } }, { stop }.
// Out: { progress, total }, { ready }, { spoken: { job, index, samples, starts } }, { failed }.
import * as ort from "../vendor/ort/ort.wasm.min.mjs";
import { Engine, readVoice } from "./engine.js";
import { findGraphics, Graphics } from "./graphics.js";
import { makeTokenizer } from "./tokenizer.js";
import { silences, tokens, wordStarts } from "./words.js";

const VENDOR = new URL("../vendor/", import.meta.url);
const CACHE = "pocket-voice", REFUSED = ".refused"; // an empty note next to weights this graphics chip could not use
const PROCESSOR = ["tokenizer", "voice", "flow", "text", "main", "decoder"], GRAPHICS = ["tokenizer", "graphics"];
let engine, waiting = [], running = [], busy = false, current = 0, losses = 0;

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

const readManifest = async () => (await fetch(new URL("models/manifest.json", VENDOR))).json();
const openCache = async () => self.caches?.open(CACHE).catch(() => undefined);

/** The files `names` of the voice. */
async function download(names) {
  const manifest = await readManifest(), cache = await openCache();
  const files = names.map(name => [name, manifest[name]]), total = files.reduce((sum, [, file]) => sum + file.bytes, 0);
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
  const kept = new Set(files.flatMap(([, file]) => file.parts));
  for (const old of await cache?.keys() ?? []) if (!old.url.endsWith(REFUSED) && !kept.has(old.url.split("/").at(-1))) await cache.delete(old);
  data.encode = makeTokenizer(JSON.parse(new TextDecoder().decode(data.tokenizer)));
  return data;
}

async function load() {
  if (!await loadGraphics()) await loadProcessor();
  postMessage({ ready: true });
}

/** False when this browser has no graphics chip that can do it. */
async function loadGraphics() {
  const device = await findGraphics(), cache = await openCache();
  const note = new URL("models/" + (await readManifest()).graphics.parts[0] + REFUSED, VENDOR).href;
  if (!device || await cache?.match(note)) return false;
  let lost = false;
  device.lost.then(() => { lost = true; });
  const data = await download(GRAPHICS);
  try {
    engine = await Graphics.load(device, data.graphics, data.encode);
    return true;
  } catch (error) {
    console.warn(error);
    if (!lost) await cache?.put(note, new Response()).catch(() => {});
    device.destroy();
    return false;
  }
}

async function loadProcessor() {
  const data = await download(PROCESSOR);
  ort.env.wasm.wasmPaths = new URL("ort/", VENDOR).href;
  // Threads need cross-origin isolation (site/public/_headers). More than 4 did not help.
  ort.env.wasm.numThreads = self.crossOriginIsolated ? Math.min(4, Math.max(1, navigator.hardwareConcurrency - 1)) : 1;
  engine = await Engine.load(ort, data, readVoice(data.voice.buffer), data.encode);
}

// A turn of the event loop between frames, so a { stop } message is heard. setTimeout would wait 4 ms each time.
const channel = new MessageChannel(), turns = [];
channel.port1.onmessage = () => turns.shift()();
const turn = () => new Promise(done => { turns.push(done); channel.port2.postMessage(0); });

/** Starts as many pieces as the engine takes at once, and sends them in order. */
function start() {
  while (waiting.length && running.length < engine.together) {
    const piece = waiting.shift(), by = engine;
    const alive = () => piece.job === current;
    const sound = by.speak(piece.text, by instanceof Graphics ? alive : async () => { await turn(); return alive(); });
    sound.catch(() => {}); // work() hears of it
    running.push({ piece, by, sound });
  }
}

async function work() {
  start();
  if (busy) return;
  busy = true;
  while (running.length) {
    const { piece: { job, index, text }, by, sound } = running[0];
    let samples;
    try { samples = await sound; } catch (error) {
      if (!(by instanceof Graphics)) throw error;
      console.warn(error); // the system took the graphics chip away, as phones do with a page in the background
      waiting.unshift(...running.map(({ piece }) => piece).filter(piece => piece.job === current));
      running = [];
      if (++losses > 2 || !await loadGraphics()) await loadProcessor();
      start();
      continue;
    }
    running.shift();
    start();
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
