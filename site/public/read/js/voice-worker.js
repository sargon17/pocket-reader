// Generates the speech off the main thread. In: { probe }, { load: way }, { speak: { id, text, urgency } }, { urge: { id, urgency } }.
// Out: { able, why }, { progress, total }, { ready }, { spoken: { id, samples, starts } }, { failed, why }.
// A way is "graphics", "processor", or "any": the first of the two that works. The lowest urgency goes first.
import * as ort from "../vendor/ort/ort.wasm.min.mjs";
import { Engine, readVoice } from "./engine.js";
import { findGraphics, Graphics } from "./graphics.js";
import { makeTokenizer } from "./tokenizer.js";
import { silences, tokens, wordStarts } from "./words.js";

const VENDOR = new URL("../vendor/", import.meta.url);
const CACHE = "pocket-voice", REFUSED = ".refused-2"; // an empty note next to weights this graphics chip could not use. Change it with graphics.js
const PROCESSOR = ["tokenizer", "voice", "flow", "text", "main", "decoder"], GRAPHICS = ["tokenizer", "graphics"];
const BACKGROUND = 100; // from this urgency on, nobody waits for a piece
let engine, way, trouble = "", waiting = [], running = [], reloading = null, losses = 0;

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

const refusal = async () => new URL("models/" + (await readManifest()).graphics.parts[0] + REFUSED, VENDOR).href;

/** Whether this browser can make speech, without downloading the voice: "graphics", "processor" or null. */
async function probe({ phone }) {
  let why = "no WebGPU with half precision";
  const device = await findGraphics();
  if (device) try {
    if (await (await openCache())?.match(await refusal())) throw new Error("it failed on an earlier visit");
    await Graphics.probe(device);
    return { able: "graphics" };
  } catch (error) { why = "graphics: " + error.message; } finally { device.destroy(); }
  // The memory ONNX Runtime asks for. Phones that give it are still too slow, and end pages that use much of it.
  try { new WebAssembly.Memory({ initial: 256, maximum: 65536, shared: true }); } catch (error) { return { able: null, why: `${why}; processor: ${error.message}` }; }
  const able = !phone && self.crossOriginIsolated && navigator.hardwareConcurrency >= 4;
  return { able: able ? "processor" : null, why: `${why}; ${able ? "" : "no "}computer with four cores` };
}

async function load(wanted) {
  way = wanted;
  if (way === "processor" || !await loadGraphics()) await loadProcessor();
  postMessage({ ready: true });
}

/** False when this browser has no graphics chip that can do it. */
async function loadGraphics() {
  const device = await findGraphics(), cache = await openCache();
  const note = await refusal();
  if (!device || await cache?.match(note)) return false;
  let lost = false;
  device.lost.then(() => { lost = true; });
  const data = await download(GRAPHICS);
  try {
    engine = await Graphics.load(device, data.graphics, data.encode);
    return true;
  } catch (error) {
    console.warn(error);
    trouble = "graphics: " + error.message;
    if (!lost && !error.slow) await cache?.put(note, new Response()).catch(() => {});
    device.destroy();
    return false;
  }
}

async function loadProcessor() {
  if (way === "graphics") throw new Error(trouble || "graphics");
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

/** Starts as many pieces as the engine takes at once. */
function start() {
  if (!engine || reloading) return;
  waiting.sort((a, b) => a.urgency - b.urgency);
  while (waiting.length && running.length < engine.together) {
    const piece = waiting.shift();
    running.push(piece);
    say(piece, engine).catch(fail);
  }
}

async function say(piece, by) {
  // A piece for later makes room for one that somebody waits for.
  const alive = () => piece.urgency < BACKGROUND || !waiting.some(other => other.urgency < BACKGROUND);
  let samples;
  try {
    samples = await by.speak(piece.text, by instanceof Graphics ? alive : async () => { await turn(); return alive(); });
  } catch (error) {
    if (!(by instanceof Graphics)) throw error;
    if (engine === by) { // the system took the graphics chip away, as phones do with a page in the background
      console.warn(error);
      trouble = "graphics, while speaking: " + error.message;
      engine = null;
      reloading = (async () => { if (++losses > 2 || !await loadGraphics()) await loadProcessor(); })();
    }
    await reloading;
    reloading = null;
  }
  running.splice(running.indexOf(piece), 1);
  if (samples) {
    const starts = wordStarts(tokens(piece.text).map(token => token.text), samples.length / 24000, silences(samples));
    postMessage({ spoken: { id: piece.id, samples, starts } }, [samples.buffer]);
  } else waiting.push(piece);
  start();
}

const fail = error => {
  console.error(error);
  postMessage({ failed: error.message === "download" ? "download" : "voice", why: [trouble, error.message].filter(Boolean).join("; ") });
};

onmessage = ({ data }) => {
  if (data.probe) probe(data.probe).catch(error => ({ able: null, why: error.message })).then(answer => postMessage(answer));
  if (data.load) load(data.load).catch(fail);
  if (data.speak) waiting.push(data.speak);
  if (data.urge) for (const piece of [...waiting, ...running]) if (piece.id === data.urge.id) piece.urgency = data.urge.urgency;
  if (data.speak || data.urge) start();
};
