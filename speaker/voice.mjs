// One voice in its own thread: { key, text, quiet } in, { key, audio, starts } or { key, error } out.
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { parentPort, Worker } from "node:worker_threads";
import * as native from "onnxruntime-node";

// The page's own code and models, so both voices sound the same. READER is site/public/read, or a copy of it.
const reader = process.env.READER ?? new URL("../site/public/read", import.meta.url).pathname;
const [{ Engine, readVoice, SAMPLE_RATE }, { makeTokenizer }, { silences, tokens, wordStarts }] =
  await Promise.all(["engine", "tokenizer", "words"].map(name => import(join(reader, "js", name + ".js"))));

const models = join(reader, "vendor/models"), manifest = JSON.parse(readFileSync(join(models, "manifest.json")));
const load = name => new Uint8Array(Buffer.concat(manifest[name].parts.map(part => readFileSync(join(models, part)))));
// Two threads each for the words and the sound. More do not help: the memory is the limit.
const session = { executionProviders: ["cpu"], intraOpNumThreads: Number(process.env.THREADS ?? 2), interOpNumThreads: 1 };
const decoder = new Worker(new URL("decoder.mjs", import.meta.url), { workerData: { engine: join(reader, "js/engine.js"), model: load("decoder"), session } });
decoder.on("error", error => { throw error; });

class Voice extends Engine {
  decodesApart = true;
  freshDecoder() { return { fresh: true }; }
  /** One call at a time: speak() waits for the last before the next. */
  async decode(latents, state) {
    decoder.postMessage({ latents, fresh: state.fresh });
    state.fresh = false;
    const { samples, error } = await new Promise(done => decoder.once("message", done));
    if (error) throw error;
    return samples;
  }
}
const ort = { Tensor: native.Tensor, InferenceSession: { create: async model => model && native.InferenceSession.create(model, session) } };
const engine = await Voice.load(ort, { main: load("main"), flow: load("flow"), text: load("text"), decoder: null },
  readVoice(load("voice").slice().buffer), makeTokenizer(JSON.parse(new TextDecoder().decode(load("tokenizer")))));
await engine.speak("Ready."); // the first run is slow

const folder = mkdtempSync(join(tmpdir(), "pocket-reader-speaker-"));
process.on("exit", () => rmSync(folder, { recursive: true, force: true }));

/** AAC in an MP4 file, which every browser plays. FFmpeg can finish that format only in a real file. */
async function encode(samples) {
  const file = join(folder, "piece.m4a");
  const ffmpeg = spawn("ffmpeg", ["-v", "error", "-y", "-f", "f32le", "-ar", SAMPLE_RATE, "-ac", "1", "-i", "pipe:0", "-c:a", "aac", "-b:a", "48k", "-movflags", "+faststart", file],
    { stdio: ["pipe", "ignore", "inherit"] });
  ffmpeg.stdin.on("error", () => {}); // its exit code says it
  ffmpeg.stdin.end(Buffer.from(samples.buffer, samples.byteOffset, samples.byteLength));
  const code = await new Promise((done, fail) => ffmpeg.on("close", done).on("error", fail));
  if (code) throw new Error("ffmpeg " + code);
  return new Uint8Array(readFileSync(file));
}

parentPort.on("message", async ({ key, text, quiet }) => {
  try {
    const speech = await engine.speak(text);
    const starts = wordStarts(tokens(text).map(token => token.text), speech.length / SAMPLE_RATE, silences(speech));
    const samples = new Float32Array(speech.length + Math.round(quiet * SAMPLE_RATE));
    samples.set(speech);
    parentPort.postMessage({ key, audio: await encode(samples), starts: starts.map(at => at.toFixed(2)).join(","), seconds: speech.length / SAMPLE_RATE });
  } catch (error) {
    console.error(error);
    parentPort.postMessage({ key, error: "voice" });
  }
});
parentPort.postMessage({ ready: true });
